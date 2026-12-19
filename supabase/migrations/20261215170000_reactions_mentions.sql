-- Reactions and @mentions in expense comments and group chat (specs/reactions-mentions.md).
--
-- * expense_comments.mentions / group_messages.mentions (uuid[]): the mentioned users. Clients send
--   them; a BEFORE trigger normalizes them (accepted members of the group, not the author, not
--   deleted accounts, no duplicates, none in direct groups, at most 20 sent).
-- * A new mention notifies the mentioned user with a notification row (kind 'comment_mention' or
--   'chat_mention', pushed by notifications_send_push like any row). Chat mentions reach people
--   who muted the chat, not people who have it open. Mentioned users are left out of the plain
--   comment notification / batched chat push for the same item. Edits notify only added mentions
--   and remove the notifications of removed ones; deletes remove them all.
-- * expense_comment_reactions / group_message_reactions: one row per (item, user, emoji) from a
--   fixed palette of six. Members add and remove their own; realtime publishes both tables.
-- * get_group_messages returns mentions and reactions (dropped and recreated: new return type).
-- * render_notification renders the two new kinds (otherwise unchanged from 20261214120000).
-- File is pure ASCII (emoji and non-ASCII text are U& escapes).

-- ============================ mentions ============================

alter table public.expense_comments add column if not exists mentions uuid[] not null default '{}';
alter table public.group_messages add column if not exists mentions uuid[] not null default '{}';

-- Spec M5. Order is kept (first occurrence wins). Raises when more than 20 ids were sent.
create or replace function public._normalize_mentions(p_ids uuid[], p_group uuid, p_author uuid)
returns uuid[]
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_out uuid[];
begin
  if p_ids is null or cardinality(p_ids) = 0 then
    return '{}';
  end if;
  if cardinality(p_ids) > 20 then
    raise exception 'You can mention at most 20 people' using errcode = '23514';
  end if;
  if exists (select 1 from public.groups g where g.id = p_group and coalesce(g.is_direct, false)) then
    return '{}';
  end if;
  select coalesce(array_agg(x.id order by x.ord), '{}') into v_out
  from (
    select distinct on (u.id) u.id, u.ord
    from unnest(p_ids) with ordinality as u(id, ord)
    where u.id is not null
      and u.id is distinct from p_author
      and exists (select 1 from public.group_members m
                  where m.group_id = p_group and m.user_id = u.id and m.status = 'accepted')
      and exists (select 1 from auth.users au where au.id = u.id and au.deleted_at is null)
    order by u.id, u.ord
  ) x;
  return v_out;
end;
$function$;

-- BEFORE INSERT OR UPDATE; named to run after expense_comments_before_write (which sets group_id).
create or replace function public.expense_comments_mentions()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  new.mentions := public._normalize_mentions(new.mentions, new.group_id, new.author_id);
  return new;
end;
$function$;

-- BEFORE INSERT OR UPDATE; runs after group_messages_before_write. A soft-deleted message keeps none.
create or replace function public.group_messages_mentions()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if new.deleted_at is not null then
    new.mentions := '{}';
  else
    new.mentions := public._normalize_mentions(new.mentions, new.group_id, new.author_id);
  end if;
  return new;
end;
$function$;

-- Unchanged from 20261208120000 except that mentioned users are skipped (they get
-- 'comment_mention' from notify_expense_comment_mentions instead).
create or replace function public.notify_expense_comment()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_exp public.expenses;
  v_name text;
  v_group_name text;
  v_preview text;
  v_user uuid;
  -- Unicode White_Space (see expense_comments_before_write); zero-width characters are kept so
  -- emoji ZWJ sequences survive.
  v_ws text := (select '[' || string_agg(chr(c), '' order by c) || ']'
                from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                  8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288]) c);
begin
  begin
    select * into v_exp from public.expenses where id = new.expense_id;
    if not found then
      return null;
    end if;
    select full_name into v_name from public.profiles where id = new.author_id;
    select name into v_group_name from public.groups where id = new.group_id;
    v_preview := regexp_replace(new.body, v_ws || '+', ' ', 'g');
    if char_length(v_preview) > 80 then
      v_preview := left(v_preview, 80) || chr(8230);
    end if;

    for v_user in
      select r.uid from (
        select v_exp.paid_by as uid
        union
        select s.user_id from public.expense_splits s
        where s.expenses_id = new.expense_id and s.amount_owed > 0
      ) r
      where r.uid is not null
        and r.uid <> new.author_id
        and not (r.uid = any(coalesce(new.mentions, '{}')))
        and exists (select 1 from public.group_members m
                    where m.group_id = new.group_id and m.user_id = r.uid and m.status = 'accepted')
        and exists (select 1 from auth.users u where u.id = r.uid and u.deleted_at is null)
    loop
      insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
      values (
        v_user, new.author_id, 'comment', 'comment',
        format('%s commented on "%s": %s', coalesce(v_name, 'Someone'), coalesce(v_exp.description, ''), v_preview),
        new.group_id,
        jsonb_build_object(
          'sender', v_name,
          'sender_id', new.author_id,
          'expense_id', new.expense_id,
          'comment_id', new.id,
          'description', v_exp.description,
          'group_id', new.group_id,
          'group_name', v_group_name,
          'preview', v_preview)
      );
    end loop;
  exception when others then
    null;
  end;
  return null;
end;
$function$;

-- AFTER INSERT OR UPDATE OF mentions (spec M6, M9). Never blocks the comment.
create or replace function public.notify_expense_comment_mentions()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_added uuid[];
  v_removed uuid[] := '{}';
  v_exp public.expenses;
  v_name text;
  v_group_name text;
  v_preview text;
begin
  begin
    if tg_op = 'INSERT' then
      v_added := coalesce(new.mentions, '{}');
    else
      v_added := array(select unnest(new.mentions) except select unnest(old.mentions));
      v_removed := array(select unnest(old.mentions) except select unnest(new.mentions));
    end if;
    if cardinality(v_removed) > 0 then
      delete from public.notifications n
      where n.kind = 'comment_mention' and n.group_id = new.group_id
        and n.params ->> 'comment_id' = new.id::text and n.user_id = any(v_removed);
    end if;
    if cardinality(v_added) = 0 then
      return null;
    end if;

    select * into v_exp from public.expenses where id = new.expense_id;
    if not found then
      return null;
    end if;
    select full_name into v_name from public.profiles where id = new.author_id;
    select name into v_group_name from public.groups where id = new.group_id;
    v_preview := public._group_chat_preview(new.body);

    insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
    select u.id, new.author_id, 'comment', 'comment_mention',
           format('%s mentioned you on "%s": %s', coalesce(v_name, 'Someone'), coalesce(v_exp.description, ''), v_preview),
           new.group_id,
           jsonb_build_object(
             'sender', v_name,
             'sender_id', new.author_id,
             'expense_id', new.expense_id,
             'comment_id', new.id,
             'description', v_exp.description,
             'group_id', new.group_id,
             'group_name', v_group_name,
             'preview', v_preview)
    from unnest(v_added) as u(id)
    where u.id is distinct from new.author_id;
  exception when others then
    null;
  end;
  return null;
end;
$function$;

-- Unchanged from 20261208120000 except it also removes 'comment_mention' rows (spec M10).
create or replace function public.cleanup_expense_comment_notifications()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  begin
    delete from public.notifications
    where kind in ('comment', 'comment_mention') and group_id = old.group_id
      and params->>'comment_id' = old.id::text;
  exception when others then
    null;
  end;
  return null;
end;
$function$;

-- Unchanged from 20261208130000 except that users mentioned in the message are skipped (they get
-- a 'chat_mention' notification instead, spec M7).
create or replace function public.group_messages_queue_push()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_name text;
  v_group_name text;
  v_is_direct boolean;
  v_preview text;
begin
  begin
    select full_name into v_name from public.profiles where id = new.author_id;
    select g.name, g.is_direct into v_group_name, v_is_direct from public.groups g where g.id = new.group_id;
    v_preview := public._group_chat_preview(new.body);

    insert into public.group_chat_push_queue as q
      (recipient_id, group_id, message_count, first_message_id, last_message_id, payload)
    select m.user_id, new.group_id, 1, new.id, new.id,
           jsonb_build_object(
             'kind', 'chat_message',
             'group_id', new.group_id,
             'group_name', v_group_name,
             'is_direct', coalesce(v_is_direct, false),
             'sender', v_name,
             'sender_id', new.author_id,
             'message_id', new.id,
             'preview', v_preview,
             'count', 1)
    from public.group_members m
    where m.group_id = new.group_id
      and m.status = 'accepted'
      and m.user_id <> new.author_id
      and not (m.user_id = any(coalesce(new.mentions, '{}')))
      and not exists (select 1 from public.group_chat_reads r
                      where r.group_id = m.group_id and r.user_id = m.user_id
                        and (r.muted or r.chat_open_until > now()))
      and exists (select 1 from auth.users u where u.id = m.user_id and u.deleted_at is null)
    on conflict (recipient_id, group_id) do update
      set message_count = q.message_count + 1,
          last_message_id = excluded.last_message_id,
          payload = jsonb_set(excluded.payload, '{count}', to_jsonb(q.message_count + 1)),
          updated_at = now();
  exception when others then
    null;
  end;
  return null;
end;
$function$;

-- AFTER INSERT OR UPDATE (spec M7, M9, M10, R6). A soft delete removes the message's reactions and
-- its mention notifications; otherwise added mentions notify (unless that person has the chat
-- open) and removed ones lose their notification. Notification problems never block the message.
create or replace function public.group_messages_after_write()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_added uuid[];
  v_removed uuid[] := '{}';
  v_name text;
  v_group_name text;
  v_preview text;
begin
  if tg_op = 'UPDATE' and new.deleted_at is not null then
    if old.deleted_at is null then
      delete from public.group_message_reactions r where r.message_id = new.id;
      begin
        delete from public.notifications n
        where n.kind = 'chat_mention' and n.group_id = new.group_id
          and n.params ->> 'message_id' = new.id::text;
      exception when others then
        null;
      end;
    end if;
    return null;
  end if;

  begin
    if tg_op = 'INSERT' then
      v_added := coalesce(new.mentions, '{}');
    else
      v_added := array(select unnest(new.mentions) except select unnest(old.mentions));
      v_removed := array(select unnest(old.mentions) except select unnest(new.mentions));
    end if;
    if cardinality(v_removed) > 0 then
      delete from public.notifications n
      where n.kind = 'chat_mention' and n.group_id = new.group_id
        and n.params ->> 'message_id' = new.id::text and n.user_id = any(v_removed);
    end if;
    if cardinality(v_added) = 0 then
      return null;
    end if;

    select full_name into v_name from public.profiles where id = new.author_id;
    select name into v_group_name from public.groups where id = new.group_id;
    v_preview := public._group_chat_preview(new.body);

    insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
    select u.id, new.author_id, 'chat_mention', 'chat_mention',
           format('%s mentioned you in %s: %s', coalesce(v_name, 'Someone'), coalesce(v_group_name, ''), v_preview),
           new.group_id,
           jsonb_build_object(
             'sender', v_name,
             'sender_id', new.author_id,
             'group_id', new.group_id,
             'group_name', v_group_name,
             'message_id', new.id,
             'preview', v_preview)
    from unnest(v_added) as u(id)
    where u.id is distinct from new.author_id
      and not exists (select 1 from public.group_chat_reads r
                      where r.group_id = new.group_id and r.user_id = u.id and r.chat_open_until > now());
  exception when others then
    null;
  end;
  return null;
end;
$function$;

revoke execute on function public._normalize_mentions(uuid[], uuid, uuid) from public, anon, authenticated;
revoke execute on function public.expense_comments_mentions() from public, anon, authenticated;
revoke execute on function public.group_messages_mentions() from public, anon, authenticated;
revoke execute on function public.notify_expense_comment_mentions() from public, anon, authenticated;
revoke execute on function public.group_messages_after_write() from public, anon, authenticated;

drop trigger if exists expense_comments_mentions on public.expense_comments;
create trigger expense_comments_mentions before insert or update on public.expense_comments
  for each row execute function public.expense_comments_mentions();
drop trigger if exists expense_comments_notify_mentions on public.expense_comments;
create trigger expense_comments_notify_mentions after insert or update of mentions on public.expense_comments
  for each row execute function public.notify_expense_comment_mentions();
drop trigger if exists group_messages_mentions on public.group_messages;
create trigger group_messages_mentions before insert or update on public.group_messages
  for each row execute function public.group_messages_mentions();
drop trigger if exists group_messages_after_write on public.group_messages;
create trigger group_messages_after_write after insert or update on public.group_messages
  for each row execute function public.group_messages_after_write();

grant update (body, mentions) on public.expense_comments to authenticated;
grant update (body, mentions) on public.group_messages to authenticated;

-- ============================ reactions ============================

-- Palette (spec R1): thumbs up, red heart (with VS16), tears of joy, open mouth, crying, party popper.
create table if not exists public.expense_comment_reactions (
  comment_id bigint not null references public.expense_comments(id) on delete cascade,
  user_id uuid not null default auth.uid()
    constraint expense_comment_reactions_user_id_fkey references public.profiles(id),
  emoji text not null
    constraint expense_comment_reactions_emoji_valid
    check (emoji in (U&'\+01F44D', U&'\2764\FE0F', U&'\+01F602', U&'\+01F62E', U&'\+01F622', U&'\+01F389')),
  group_id uuid not null references public.groups(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (comment_id, user_id, emoji)
);
create index if not exists idx_expense_comment_reactions_group on public.expense_comment_reactions (group_id);
create index if not exists idx_expense_comment_reactions_user on public.expense_comment_reactions (user_id);

create table if not exists public.group_message_reactions (
  message_id bigint not null references public.group_messages(id) on delete cascade,
  user_id uuid not null default auth.uid()
    constraint group_message_reactions_user_id_fkey references public.profiles(id),
  emoji text not null
    constraint group_message_reactions_emoji_valid
    check (emoji in (U&'\+01F44D', U&'\2764\FE0F', U&'\+01F602', U&'\+01F62E', U&'\+01F622', U&'\+01F389')),
  group_id uuid not null references public.groups(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (message_id, user_id, emoji)
);
create index if not exists idx_group_message_reactions_group on public.group_message_reactions (group_id);
create index if not exists idx_group_message_reactions_user on public.group_message_reactions (user_id);

-- BEFORE INSERT: the caller reacts as themself, in a group they are an accepted member of.
create or replace function public.expense_comment_reactions_before_insert()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_group uuid;
begin
  select c.group_id into v_group from public.expense_comments c where c.id = new.comment_id;
  if auth.uid() is null or v_group is null or not exists (
    select 1 from public.group_members m
    where m.group_id = v_group and m.user_id = auth.uid() and m.status = 'accepted'
  ) then
    raise exception 'You can only react in your groups' using errcode = '42501';
  end if;
  new.user_id := auth.uid();
  new.group_id := v_group;
  new.created_at := now();
  return new;
end;
$function$;

create or replace function public.group_message_reactions_before_insert()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_msg public.group_messages;
begin
  select * into v_msg from public.group_messages g where g.id = new.message_id;
  if auth.uid() is null or v_msg.id is null or not exists (
    select 1 from public.group_members m
    where m.group_id = v_msg.group_id and m.user_id = auth.uid() and m.status = 'accepted'
  ) then
    raise exception 'You can only react in your groups' using errcode = '42501';
  end if;
  if v_msg.deleted_at is not null then
    raise exception 'You can''t react to a deleted message' using errcode = '23514';
  end if;
  new.user_id := auth.uid();
  new.group_id := v_msg.group_id;
  new.created_at := now();
  return new;
end;
$function$;

revoke execute on function public.expense_comment_reactions_before_insert() from public, anon, authenticated;
revoke execute on function public.group_message_reactions_before_insert() from public, anon, authenticated;

drop trigger if exists expense_comment_reactions_before_insert on public.expense_comment_reactions;
create trigger expense_comment_reactions_before_insert before insert on public.expense_comment_reactions
  for each row execute function public.expense_comment_reactions_before_insert();
drop trigger if exists group_message_reactions_before_insert on public.group_message_reactions;
create trigger group_message_reactions_before_insert before insert on public.group_message_reactions
  for each row execute function public.group_message_reactions_before_insert();

alter table public.expense_comment_reactions enable row level security;
alter table public.group_message_reactions enable row level security;

drop policy if exists "Members read comment reactions" on public.expense_comment_reactions;
create policy "Members read comment reactions" on public.expense_comment_reactions for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid())));
drop policy if exists "Members add own comment reactions" on public.expense_comment_reactions;
create policy "Members add own comment reactions" on public.expense_comment_reactions for insert to authenticated
  with check (user_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));
drop policy if exists "Members remove own comment reactions" on public.expense_comment_reactions;
create policy "Members remove own comment reactions" on public.expense_comment_reactions for delete to authenticated
  using (user_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));

drop policy if exists "Members read message reactions" on public.group_message_reactions;
create policy "Members read message reactions" on public.group_message_reactions for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid())));
drop policy if exists "Members add own message reactions" on public.group_message_reactions;
create policy "Members add own message reactions" on public.group_message_reactions for insert to authenticated
  with check (user_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));
drop policy if exists "Members remove own message reactions" on public.group_message_reactions;
create policy "Members remove own message reactions" on public.group_message_reactions for delete to authenticated
  using (user_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));

revoke all on public.expense_comment_reactions from anon, authenticated;
grant select, insert, delete on public.expense_comment_reactions to authenticated;
revoke all on public.group_message_reactions from anon, authenticated;
grant select, insert, delete on public.group_message_reactions to authenticated;

do $do$
begin
  if not exists (select 1 from pg_publication_tables
                 where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'expense_comment_reactions') then
    alter publication supabase_realtime add table public.expense_comment_reactions;
  end if;
  if not exists (select 1 from pg_publication_tables
                 where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'group_message_reactions') then
    alter publication supabase_realtime add table public.group_message_reactions;
  end if;
end
$do$;

-- ============================ get_group_messages ============================

-- Unchanged from 20261208130000 except the two new columns: mentions, and reactions as
-- [{"user_id", "emoji"}] oldest first ([] when none).
drop function if exists public.get_group_messages(uuid, bigint, int);
create function public.get_group_messages(
  p_group_id uuid, p_before_id bigint default null, p_limit int default 50)
returns table (id bigint, group_id uuid, author_id uuid, author_name text, body text,
               created_at timestamptz, edited_at timestamptz, deleted_at timestamptz,
               mentions uuid[], reactions jsonb)
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
#variable_conflict use_column
declare
  v_me uuid := auth.uid();
  v_ref_created timestamptz;
  v_ref_id bigint;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if not public._is_group_member(p_group_id, v_me) then
    raise exception 'You can only read your groups'' chats' using errcode = '42501';
  end if;
  if p_before_id is not null then
    select m.created_at, m.id into v_ref_created, v_ref_id
    from public.group_messages m where m.id = p_before_id and m.group_id = p_group_id;
    if not found then
      return;
    end if;
  end if;
  return query
    select m.id, m.group_id, m.author_id, p.full_name, m.body, m.created_at, m.edited_at, m.deleted_at,
           m.mentions,
           coalesce((select jsonb_agg(jsonb_build_object('user_id', r.user_id, 'emoji', r.emoji)
                                      order by r.created_at, r.user_id, r.emoji)
                     from public.group_message_reactions r where r.message_id = m.id), '[]'::jsonb)
    from public.group_messages m
    left join public.profiles p on p.id = m.author_id
    where m.group_id = p_group_id
      and (p_before_id is null or (m.created_at, m.id) < (v_ref_created, v_ref_id))
    order by m.created_at desc, m.id desc
    limit greatest(1, least(coalesce(p_limit, 50), 100));
end;
$function$;

revoke execute on function public.get_group_messages(uuid, bigint, int) from public, anon;
grant execute on function public.get_group_messages(uuid, bigint, int) to authenticated;

-- ============================ push text ============================

-- Unchanged from 20261214120000 except the kinds 'comment_mention' and 'chat_mention'.
create or replace function public.render_notification(
  p_kind text, p_params jsonb, p_locale text, out title text, out body text)
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_loc text := case when p_locale in ('ja', 'zh-Hans', 'zh-Hant') then p_locale else 'en' end;
  -- Unicode White_Space, as in notify_expense_comment.
  v_ws text := (select string_agg(chr(c), '' order by c)
                from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                  8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288]) c);
  v_name text;
  v_who text;
  v_desc text;
  v_preview text;
  v_amount text;
  v_currency text;
  v_old_amount text;
  v_group text;
  v_direct boolean;
  v_key text;
  v_args text[];
begin
  title := null;
  body := null;
  if p_kind is null or p_params is null or jsonb_typeof(p_params) is distinct from 'object'
     or p_kind not in ('expense_added', 'expense_pending_added', 'expense_finalized', 'settlement', 'reminder', 'comment',
                    'comment_mention', 'chat_mention')
     or not (p_params ? 'sender') then
    return;
  end if;

  -- {1}: first word of the sender's name; exactly 'Deleted user' -> localized; null/blank -> Someone.
  if jsonb_typeof(p_params -> 'sender') = 'string' then
    v_name := p_params ->> 'sender';
  end if;
  if v_name = 'Deleted user' then
    v_who := public._l10n('Deleted user', v_loc);
  else
    v_who := substring(v_name from '[^' || v_ws || ']+');
    if v_who is null then
      v_who := public._l10n('Someone', v_loc);
    end if;
  end if;

  if jsonb_typeof(p_params -> 'description') = 'string' then v_desc := p_params ->> 'description'; end if;
  if jsonb_typeof(p_params -> 'preview') = 'string' then v_preview := p_params ->> 'preview'; end if;
  if jsonb_typeof(p_params -> 'group_name') = 'string' then v_group := p_params ->> 'group_name'; end if;
  if jsonb_typeof(p_params -> 'amount') = 'string' and (p_params ->> 'amount') ~ '^-?[0-9]+(\.[0-9]+)?$' then
    v_amount := p_params ->> 'amount';
  end if;
  if jsonb_typeof(p_params -> 'currency') = 'string'
     and (p_params ->> 'currency') in ('USD', 'JPY', 'EUR', 'GBP', 'TWD') then
    v_currency := p_params ->> 'currency';
  end if;
  if jsonb_typeof(p_params -> 'old_amount') = 'string' and (p_params ->> 'old_amount') ~ '^-?[0-9]+(\.[0-9]+)?$' then
    v_old_amount := p_params ->> 'old_amount';
  end if;
  v_direct := coalesce(p_params -> 'is_direct' = 'true'::jsonb, false);

  if p_kind = 'expense_added' then
    if v_desc is null or v_amount is null or v_currency is null then
      return;
    end if;
    title := public._l10n('New Expense', v_loc);
    v_key := '{1} added "{2}" ' || chr(8212) || ' your share is {3}';
    v_args := array[v_who, v_desc, public._money_text(v_amount, v_currency)];
  elsif p_kind = 'expense_pending_added' then
    if v_desc is null or v_amount is null or v_currency is null then
      return;
    end if;
    title := public._l10n('New Expense', v_loc);
    v_key := '{1} added "{2}" (pending) ' || chr(8212) || ' your share will be about {3}';
    v_args := array[v_who, v_desc, public._money_text(v_amount, v_currency)];
  elsif p_kind = 'expense_finalized' then
    if v_desc is null or v_amount is null or v_currency is null then
      return;
    end if;
    title := public._l10n('Expense Finalized', v_loc);
    -- "(quoted ...)" only when the share changed (same rounding as _money_text).
    if v_old_amount is not null and public._money_text(v_old_amount, v_currency) <> public._money_text(v_amount, v_currency) then
      v_key := '{1} finalized "{2}" ' || chr(8212) || ' your share is {3} (quoted {4})';
    else
      v_key := '{1} finalized "{2}" ' || chr(8212) || ' your share is {3}';
    end if;
    v_args := array[v_who, v_desc, public._money_text(v_amount, v_currency),
                    public._money_text(coalesce(v_old_amount, v_amount), v_currency)];
  elsif p_kind in ('settlement', 'reminder') then
    if v_amount is null or v_currency is null or (not v_direct and v_group is null) then
      return;
    end if;
    if p_kind = 'settlement' then
      title := public._l10n('Payment Received', v_loc);
      v_key := case when v_direct then '{1} posted a settlement payment of {2} with you.'
                    else '{1} posted a settlement payment of {2} with you in {3}.' end;
    else
      title := public._l10n('Payment Reminder', v_loc);
      v_key := case when v_direct then '{1} sent a friendly reminder: you owe {2}.'
                    else '{1} sent a friendly reminder: you owe {2} in {3}.' end;
    end if;
    v_args := array[v_who, public._money_text(v_amount, v_currency), coalesce(v_group, '')];
  elsif p_kind = 'comment_mention' then
    if v_desc is null or v_preview is null then
      return;
    end if;
    title := public._l10n('New Mention', v_loc);
    v_key := '{1} mentioned you on "{2}": {3}';
    v_args := array[v_who, v_desc, v_preview];
  elsif p_kind = 'chat_mention' then
    if v_group is null or v_preview is null then
      return;
    end if;
    title := public._l10n('New Mention', v_loc);
    v_key := '{1} mentioned you in {2}: {3}';
    v_args := array[v_who, v_group, v_preview];
  else -- comment
    if v_desc is null or v_preview is null then
      return;
    end if;
    title := public._l10n('New Comment', v_loc);
    v_key := '{1} commented on "{2}": {3}';
    v_args := array[v_who, v_desc, v_preview];
  end if;

  body := public._fill_placeholders(public._l10n(v_key, v_loc), v_args);
end;
$function$;

revoke execute on function public.render_notification(text, jsonb, text) from public, anon, authenticated;

-- ============================ notification strings ============================

-- >>> notification_strings seed (generated by supabase/scripts/gen_notification_strings.py; do not edit) >>>
insert into public.notification_strings (key, locale, value) values
  ('New Expense', 'ja', U&'\65B0\3057\3044\652F\51FA'),
  ('New Expense', 'zh-Hans', U&'\65B0\652F\51FA'),
  ('New Expense', 'zh-Hant', U&'\65B0\652F\51FA'),
  ('Payment Received', 'ja', U&'\652F\6255\3044\3092\53D7\3051\53D6\308A\307E\3057\305F'),
  ('Payment Received', 'zh-Hans', U&'\5DF2\6536\5230\4ED8\6B3E'),
  ('Payment Received', 'zh-Hant', U&'\5DF2\6536\5230\4ED8\6B3E'),
  ('Payment Reminder', 'ja', U&'\652F\6255\3044\306E\30EA\30DE\30A4\30F3\30C9'),
  ('Payment Reminder', 'zh-Hans', U&'\4ED8\6B3E\63D0\9192'),
  ('Payment Reminder', 'zh-Hant', U&'\4ED8\6B3E\63D0\9192'),
  ('New Comment', 'ja', U&'\65B0\3057\3044\30B3\30E1\30F3\30C8'),
  ('New Comment', 'zh-Hans', U&'\65B0\8BC4\8BBA'),
  ('New Comment', 'zh-Hant', U&'\65B0\7559\8A00'),
  ('Expense Finalized', 'ja', U&'\652F\51FA\304C\78BA\5B9A\3057\307E\3057\305F'),
  ('Expense Finalized', 'zh-Hans', U&'\652F\51FA\5DF2\786E\5B9A'),
  ('Expense Finalized', 'zh-Hant', U&'\652F\51FA\5DF2\78BA\5B9A'),
  ('New Mention', 'ja', U&'\65B0\3057\3044\30E1\30F3\30B7\30E7\30F3'),
  ('New Mention', 'zh-Hans', U&'\65B0\63D0\53CA'),
  ('New Mention', 'zh-Hant', U&'\65B0\63D0\53CA'),
  ('Update', 'ja', U&'\304A\77E5\3089\305B'),
  ('Update', 'zh-Hans', U&'\52A8\6001'),
  ('Update', 'zh-Hant', U&'\52D5\614B'),
  ('Someone', 'ja', U&'\8AB0\304B'),
  ('Someone', 'zh-Hans', U&'\67D0\4EBA'),
  ('Someone', 'zh-Hant', U&'\67D0\4EBA'),
  ('Deleted user', 'ja', U&'\524A\9664\3055\308C\305F\30E6\30FC\30B6\30FC'),
  ('Deleted user', 'zh-Hans', U&'\5DF2\5220\9664\7684\7528\6237'),
  ('Deleted user', 'zh-Hant', U&'\5DF2\522A\9664\7684\4F7F\7528\8005'),
  (U&'{1} added "{2}" \2014 your share is {3}', 'ja', U&'{1}\3055\3093\304C\300C{2}\300D\3092\8FFD\52A0\3057\307E\3057\305F \2014 \3042\306A\305F\306E\8CA0\62C5\984D\306F{3}\3067\3059'),
  (U&'{1} added "{2}" \2014 your share is {3}', 'zh-Hans', U&'{1} \6DFB\52A0\4E86\201C{2}\201D\2014 \4F60\7684\5206\644A\91D1\989D\4E3A {3}'),
  (U&'{1} added "{2}" \2014 your share is {3}', 'zh-Hant', U&'{1} \65B0\589E\4E86\300C{2}\300D\2014 \4F60\7684\5206\6524\91D1\984D\70BA {3}'),
  ('{1} posted a settlement payment of {2} with you in {3}.', 'ja', U&'{1}\3055\3093\304C\300C{3}\300D\3067\3042\306A\305F\3068\306E{2}\306E\7CBE\7B97\3092\8A18\9332\3057\307E\3057\305F\3002'),
  ('{1} posted a settlement payment of {2} with you in {3}.', 'zh-Hans', U&'{1} \5728\201C{3}\201D\4E2D\8BB0\5F55\4E86\4E0E\4F60\4E4B\95F4 {2} \7684\7ED3\7B97\4ED8\6B3E\3002'),
  ('{1} posted a settlement payment of {2} with you in {3}.', 'zh-Hant', U&'{1} \5728\300C{3}\300D\4E2D\8A18\9304\4E86\8207\4F60\4E4B\9593 {2} \7684\7D50\6E05\4ED8\6B3E\3002'),
  ('{1} posted a settlement payment of {2} with you.', 'ja', U&'{1}\3055\3093\304C\3042\306A\305F\3068\306E{2}\306E\7CBE\7B97\3092\8A18\9332\3057\307E\3057\305F\3002'),
  ('{1} posted a settlement payment of {2} with you.', 'zh-Hans', U&'{1} \8BB0\5F55\4E86\4E0E\4F60\4E4B\95F4 {2} \7684\7ED3\7B97\4ED8\6B3E\3002'),
  ('{1} posted a settlement payment of {2} with you.', 'zh-Hant', U&'{1} \8A18\9304\4E86\8207\4F60\4E4B\9593 {2} \7684\7D50\6E05\4ED8\6B3E\3002'),
  ('{1} sent a friendly reminder: you owe {2} in {3}.', 'ja', U&'{1}\3055\3093\304B\3089\306E\30EA\30DE\30A4\30F3\30C9\FF1A\300C{3}\300D\3067{2}\306E\652F\6255\3044\304C\6B8B\3063\3066\3044\307E\3059\3002'),
  ('{1} sent a friendly reminder: you owe {2} in {3}.', 'zh-Hans', U&'{1} \63D0\9192\4F60\FF1A\4F60\5728\201C{3}\201D\4E2D\6B20 {2}\3002'),
  ('{1} sent a friendly reminder: you owe {2} in {3}.', 'zh-Hant', U&'{1} \63D0\9192\4F60\FF1A\4F60\5728\300C{3}\300D\4E2D\6B20 {2}\3002'),
  ('{1} sent a friendly reminder: you owe {2}.', 'ja', U&'{1}\3055\3093\304B\3089\306E\30EA\30DE\30A4\30F3\30C9\FF1A{2}\306E\652F\6255\3044\304C\6B8B\3063\3066\3044\307E\3059\3002'),
  ('{1} sent a friendly reminder: you owe {2}.', 'zh-Hans', U&'{1} \63D0\9192\4F60\FF1A\4F60\6B20 {2}\3002'),
  ('{1} sent a friendly reminder: you owe {2}.', 'zh-Hant', U&'{1} \63D0\9192\4F60\FF1A\4F60\6B20 {2}\3002'),
  ('{1} commented on "{2}": {3}', 'ja', U&'{1}\3055\3093\304C\300C{2}\300D\306B\30B3\30E1\30F3\30C8\3057\307E\3057\305F: {3}'),
  ('{1} commented on "{2}": {3}', 'zh-Hans', U&'{1} \8BC4\8BBA\4E86\201C{2}\201D\FF1A{3}'),
  ('{1} commented on "{2}": {3}', 'zh-Hant', U&'{1} \5728\300C{2}\300D\7559\8A00\FF1A{3}'),
  (U&'{1} added "{2}" (pending) \2014 your share will be about {3}', 'ja', U&'{1}\3055\3093\304C\300C{2}\300D(\672A\78BA\5B9A)\3092\8FFD\52A0\3057\307E\3057\305F \2014 \3042\306A\305F\306E\8CA0\62C5\984D\306F\7D04{3}\3067\3059'),
  (U&'{1} added "{2}" (pending) \2014 your share will be about {3}', 'zh-Hans', U&'{1} \6DFB\52A0\4E86\201C{2}\201D\FF08\5F85\5B9A\FF09\2014 \4F60\7684\5206\644A\91D1\989D\7EA6\4E3A {3}'),
  (U&'{1} added "{2}" (pending) \2014 your share will be about {3}', 'zh-Hant', U&'{1} \65B0\589E\4E86\300C{2}\300D\FF08\5F85\5B9A\FF09\2014 \4F60\7684\5206\6524\91D1\984D\7D04\70BA {3}'),
  (U&'{1} finalized "{2}" \2014 your share is {3} (quoted {4})', 'ja', U&'{1}\3055\3093\304C\300C{2}\300D\3092\78BA\5B9A\3057\307E\3057\305F \2014 \3042\306A\305F\306E\8CA0\62C5\984D\306F{3}\3067\3059(\898B\7A4D\3082\308A{4})'),
  (U&'{1} finalized "{2}" \2014 your share is {3} (quoted {4})', 'zh-Hans', U&'{1} \786E\5B9A\4E86\201C{2}\201D\2014 \4F60\7684\5206\644A\91D1\989D\4E3A {3}\FF08\62A5\4EF7 {4}\FF09'),
  (U&'{1} finalized "{2}" \2014 your share is {3} (quoted {4})', 'zh-Hant', U&'{1} \78BA\5B9A\4E86\300C{2}\300D\2014 \4F60\7684\5206\6524\91D1\984D\70BA {3}\FF08\5831\50F9 {4}\FF09'),
  (U&'{1} finalized "{2}" \2014 your share is {3}', 'ja', U&'{1}\3055\3093\304C\300C{2}\300D\3092\78BA\5B9A\3057\307E\3057\305F \2014 \3042\306A\305F\306E\8CA0\62C5\984D\306F{3}\3067\3059'),
  (U&'{1} finalized "{2}" \2014 your share is {3}', 'zh-Hans', U&'{1} \786E\5B9A\4E86\201C{2}\201D\2014 \4F60\7684\5206\644A\91D1\989D\4E3A {3}'),
  (U&'{1} finalized "{2}" \2014 your share is {3}', 'zh-Hant', U&'{1} \78BA\5B9A\4E86\300C{2}\300D\2014 \4F60\7684\5206\6524\91D1\984D\70BA {3}'),
  ('{1} mentioned you on "{2}": {3}', 'ja', U&'{1}\3055\3093\304C\300C{2}\300D\3067\3042\306A\305F\3092\30E1\30F3\30B7\30E7\30F3\3057\307E\3057\305F: {3}'),
  ('{1} mentioned you on "{2}": {3}', 'zh-Hans', U&'{1} \5728\201C{2}\201D\4E2D\63D0\5230\4E86\4F60\FF1A{3}'),
  ('{1} mentioned you on "{2}": {3}', 'zh-Hant', U&'{1} \5728\300C{2}\300D\4E2D\63D0\5230\4E86\4F60\FF1A{3}'),
  ('{1} mentioned you in {2}: {3}', 'ja', U&'{1}\3055\3093\304C{2}\3067\3042\306A\305F\3092\30E1\30F3\30B7\30E7\30F3\3057\307E\3057\305F: {3}'),
  ('{1} mentioned you in {2}: {3}', 'zh-Hans', U&'{1} \5728 {2} \4E2D\63D0\5230\4E86\4F60\FF1A{3}'),
  ('{1} mentioned you in {2}: {3}', 'zh-Hant', U&'{1} \5728 {2} \4E2D\63D0\5230\4E86\4F60\FF1A{3}')
on conflict (key, locale) do update set value = excluded.value;
delete from public.notification_strings s
where not exists (select 1 from (values
  ('New Expense', 'ja'),
  ('New Expense', 'zh-Hans'),
  ('New Expense', 'zh-Hant'),
  ('Payment Received', 'ja'),
  ('Payment Received', 'zh-Hans'),
  ('Payment Received', 'zh-Hant'),
  ('Payment Reminder', 'ja'),
  ('Payment Reminder', 'zh-Hans'),
  ('Payment Reminder', 'zh-Hant'),
  ('New Comment', 'ja'),
  ('New Comment', 'zh-Hans'),
  ('New Comment', 'zh-Hant'),
  ('Expense Finalized', 'ja'),
  ('Expense Finalized', 'zh-Hans'),
  ('Expense Finalized', 'zh-Hant'),
  ('New Mention', 'ja'),
  ('New Mention', 'zh-Hans'),
  ('New Mention', 'zh-Hant'),
  ('Update', 'ja'),
  ('Update', 'zh-Hans'),
  ('Update', 'zh-Hant'),
  ('Someone', 'ja'),
  ('Someone', 'zh-Hans'),
  ('Someone', 'zh-Hant'),
  ('Deleted user', 'ja'),
  ('Deleted user', 'zh-Hans'),
  ('Deleted user', 'zh-Hant'),
  (U&'{1} added "{2}" \2014 your share is {3}', 'ja'),
  (U&'{1} added "{2}" \2014 your share is {3}', 'zh-Hans'),
  (U&'{1} added "{2}" \2014 your share is {3}', 'zh-Hant'),
  ('{1} posted a settlement payment of {2} with you in {3}.', 'ja'),
  ('{1} posted a settlement payment of {2} with you in {3}.', 'zh-Hans'),
  ('{1} posted a settlement payment of {2} with you in {3}.', 'zh-Hant'),
  ('{1} posted a settlement payment of {2} with you.', 'ja'),
  ('{1} posted a settlement payment of {2} with you.', 'zh-Hans'),
  ('{1} posted a settlement payment of {2} with you.', 'zh-Hant'),
  ('{1} sent a friendly reminder: you owe {2} in {3}.', 'ja'),
  ('{1} sent a friendly reminder: you owe {2} in {3}.', 'zh-Hans'),
  ('{1} sent a friendly reminder: you owe {2} in {3}.', 'zh-Hant'),
  ('{1} sent a friendly reminder: you owe {2}.', 'ja'),
  ('{1} sent a friendly reminder: you owe {2}.', 'zh-Hans'),
  ('{1} sent a friendly reminder: you owe {2}.', 'zh-Hant'),
  ('{1} commented on "{2}": {3}', 'ja'),
  ('{1} commented on "{2}": {3}', 'zh-Hans'),
  ('{1} commented on "{2}": {3}', 'zh-Hant'),
  (U&'{1} added "{2}" (pending) \2014 your share will be about {3}', 'ja'),
  (U&'{1} added "{2}" (pending) \2014 your share will be about {3}', 'zh-Hans'),
  (U&'{1} added "{2}" (pending) \2014 your share will be about {3}', 'zh-Hant'),
  (U&'{1} finalized "{2}" \2014 your share is {3} (quoted {4})', 'ja'),
  (U&'{1} finalized "{2}" \2014 your share is {3} (quoted {4})', 'zh-Hans'),
  (U&'{1} finalized "{2}" \2014 your share is {3} (quoted {4})', 'zh-Hant'),
  (U&'{1} finalized "{2}" \2014 your share is {3}', 'ja'),
  (U&'{1} finalized "{2}" \2014 your share is {3}', 'zh-Hans'),
  (U&'{1} finalized "{2}" \2014 your share is {3}', 'zh-Hant'),
  ('{1} mentioned you on "{2}": {3}', 'ja'),
  ('{1} mentioned you on "{2}": {3}', 'zh-Hans'),
  ('{1} mentioned you on "{2}": {3}', 'zh-Hant'),
  ('{1} mentioned you in {2}: {3}', 'ja'),
  ('{1} mentioned you in {2}: {3}', 'zh-Hans'),
  ('{1} mentioned you in {2}: {3}', 'zh-Hant')
) v (key, locale) where v.key = s.key and v.locale = s.locale);
-- <<< notification_strings seed <<<
