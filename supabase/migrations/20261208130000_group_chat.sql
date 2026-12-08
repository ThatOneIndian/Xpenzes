-- Group chat (specs/group-chat.md).
-- Every group has a chat for its accepted members. New tables public.group_messages (written
-- directly through PostgREST, guarded by RLS plus a BEFORE trigger that trims and validates the
-- body, fills author_id / created_at / edited_at / deleted_at and rate-limits to 20 messages per
-- user per 60 seconds, SQLSTATE GC429), public.group_chat_reads (last_read_at, muted,
-- chat_open_until per user and group; written only by the RPCs) and public.group_chat_push_queue
-- (one pending push per recipient and group, server only; a future send-push drains it).
-- A new message queues pushes for accepted members except the author, muted members, members with
-- the chat open and deleted accounts; a failure in that step never blocks the message. Messages
-- are soft-deleted through delete_group_message (body cleared). Chat messages never create rows in
-- notifications. RPCs: get_group_messages, delete_group_message, get_group_chat_unread,
-- mark_group_chat_read, set_group_chat_muted, set_group_chat_open.
-- group_messages is added to the supabase_realtime publication. File is pure ASCII (ellipsis =
-- chr(8230)).

create table public.group_messages (
  id bigint generated always as identity primary key,
  group_id uuid not null references public.groups(id) on delete cascade,
  author_id uuid not null default auth.uid()
    constraint group_messages_author_id_fkey references public.profiles(id),
  body text not null,
  created_at timestamptz not null default now(),
  edited_at timestamptz,
  deleted_at timestamptz,
  constraint group_messages_body_valid check (
    (deleted_at is null and char_length(body) between 1 and 2000)
    or (deleted_at is not null and body = '')
  )
);

create index idx_group_messages_group_created on public.group_messages (group_id, created_at desc, id desc);
create index idx_group_messages_author_created on public.group_messages (author_id, created_at);

create table public.group_chat_reads (
  group_id uuid not null references public.groups(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  last_read_at timestamptz,
  muted boolean not null default false,
  chat_open_until timestamptz,
  updated_at timestamptz not null default now(),
  primary key (group_id, user_id)
);

create index idx_group_chat_reads_user on public.group_chat_reads (user_id);

create table public.group_chat_push_queue (
  recipient_id uuid not null references public.profiles(id) on delete cascade,
  group_id uuid not null references public.groups(id) on delete cascade,
  message_count int not null default 1,
  first_message_id bigint,
  last_message_id bigint,
  payload jsonb not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (recipient_id, group_id)
);

create index idx_group_chat_push_queue_group on public.group_chat_push_queue (group_id);

-- BEFORE INSERT OR UPDATE. Insert: requires an accepted member, fills the server columns, rate
-- limits, trims and validates the body. Update: keeps the identity columns, refuses changes to a
-- deleted message, turns a delete request into a soft delete, otherwise trims/validates the body
-- and sets edited_at only when the body changed.
create or replace function public.group_messages_before_write()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  -- Trim set (spec rule 2), spelled out so it doesn't depend on the database locale: Unicode
  -- White_Space (TAB LF VT FF CR, space, U+0085, U+00A0, U+1680, U+2000-U+200A, U+2028, U+2029,
  -- U+202F, U+205F, U+3000) plus the invisible U+200B, U+200C, U+200D, U+2060, U+FEFF.
  v_trim text := (select '[' || string_agg(chr(c), '' order by c) || ']'
                  from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                    8197, 8198, 8199, 8200, 8201, 8202, 8203, 8204, 8205, 8232, 8233,
                                    8239, 8287, 8288, 12288, 65279]) c);
begin
  if tg_op = 'INSERT' then
    if auth.uid() is null or not exists (
      select 1 from public.group_members m
      where m.group_id = new.group_id and m.user_id = auth.uid() and m.status = 'accepted'
    ) then
      raise exception 'You can only post in your groups' using errcode = '42501';
    end if;
    new.author_id := auth.uid();
    new.created_at := now();
    new.edited_at := null;
    new.deleted_at := null;

    -- Rate limit: at most 20 messages per user per rolling 60 seconds across all groups
    -- (soft-deleted ones count). The lock serializes concurrent sends of one author.
    perform pg_advisory_xact_lock(hashtextextended('group_messages_rate:' || new.author_id::text, 0));
    if (select count(*) from public.group_messages m
        where m.author_id = new.author_id and m.created_at > now() - interval '60 seconds') >= 20 then
      raise exception 'You''re sending messages too fast' using errcode = 'GC429';
    end if;

    new.body := regexp_replace(coalesce(new.body, ''), '^' || v_trim || '+|' || v_trim || '+$', '', 'g');
    if new.body = '' then
      raise exception 'A message can''t be empty' using errcode = '23514';
    end if;
    if char_length(new.body) > 2000 then
      raise exception 'Messages can be at most 2000 characters' using errcode = '23514';
    end if;
  else
    if old.deleted_at is not null then
      raise exception 'This message was deleted' using errcode = '23514';
    end if;
    new.id := old.id;
    new.group_id := old.group_id;
    new.author_id := old.author_id;
    new.created_at := old.created_at;
    if new.deleted_at is not null then
      new.deleted_at := now();
      new.body := '';
      new.edited_at := old.edited_at;
    else
      new.body := regexp_replace(coalesce(new.body, ''), '^' || v_trim || '+|' || v_trim || '+$', '', 'g');
      if new.body = '' then
        raise exception 'A message can''t be empty' using errcode = '23514';
      end if;
      if char_length(new.body) > 2000 then
        raise exception 'Messages can be at most 2000 characters' using errcode = '23514';
      end if;
      new.edited_at := case when new.body is distinct from old.body then now() else old.edited_at end;
    end if;
  end if;
  return new;
end;
$function$;

-- Push preview: whitespace runs (Unicode White_Space; zero-width characters are kept so emoji ZWJ
-- sequences survive) collapsed to one space, first 80 characters plus an ellipsis if cut.
create or replace function public._group_chat_preview(p_body text)
returns text
language sql
immutable
set search_path to 'public'
as $function$
  select case when char_length(c) > 80 then left(c, 80) || chr(8230) else c end
  from (select regexp_replace(coalesce(p_body, ''),
          (select '[' || string_agg(chr(x), '' order by x) || ']+'
           from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                             8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288]) x),
          ' ', 'g') as c) t;
$function$;

-- AFTER INSERT. Queues one pending push per (recipient, group); a burst collapses into the same
-- row (count + latest preview). Never blocks or fails the message.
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

revoke execute on function public.group_messages_before_write() from public, anon, authenticated;
revoke execute on function public.group_messages_queue_push() from public, anon, authenticated;
revoke execute on function public._group_chat_preview(text) from public, anon, authenticated;

create trigger group_messages_before_write before insert or update on public.group_messages
  for each row execute function public.group_messages_before_write();
create trigger group_messages_queue_push after insert on public.group_messages
  for each row execute function public.group_messages_queue_push();

alter table public.group_messages enable row level security;
alter table public.group_chat_reads enable row level security;
alter table public.group_chat_push_queue enable row level security;

create policy "Members read group messages" on public.group_messages for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid())));
create policy "Members post own group messages" on public.group_messages for insert to authenticated
  with check (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));
create policy "Authors edit own group messages" on public.group_messages for update to authenticated
  using (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())))
  with check (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));

create policy "Users read own chat state" on public.group_chat_reads for select to authenticated
  using (user_id = (select auth.uid()));

revoke all on public.group_messages from anon, authenticated;
grant select, insert on public.group_messages to authenticated;
grant update (body) on public.group_messages to authenticated;
revoke all on public.group_chat_reads from anon, authenticated;
grant select on public.group_chat_reads to authenticated;
revoke all on public.group_chat_push_queue from anon, authenticated;

-- One page of messages, newest first. p_before_id = the oldest message already shown (keyset on
-- created_at, id); an id from another group returns no rows. p_limit is clamped to 1-100.
create or replace function public.get_group_messages(
  p_group_id uuid, p_before_id bigint default null, p_limit int default 50)
returns table (id bigint, group_id uuid, author_id uuid, author_name text, body text,
               created_at timestamptz, edited_at timestamptz, deleted_at timestamptz)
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
    select m.id, m.group_id, m.author_id, p.full_name, m.body, m.created_at, m.edited_at, m.deleted_at
    from public.group_messages m
    left join public.profiles p on p.id = m.author_id
    where m.group_id = p_group_id
      and (p_before_id is null or (m.created_at, m.id) < (v_ref_created, v_ref_id))
    order by m.created_at desc, m.id desc
    limit greatest(1, least(coalesce(p_limit, 50), 100));
end;
$function$;

-- Soft delete: only the author while an accepted member. Idempotent on a deleted message.
create or replace function public.delete_group_message(p_message_id bigint)
returns setof public.group_messages
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_msg public.group_messages;
  v_prev public.group_messages;
  v_q public.group_chat_push_queue;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  select * into v_msg from public.group_messages m where m.id = p_message_id;
  if not found or v_msg.author_id <> v_me or not public._is_group_member(v_msg.group_id, v_me) then
    raise exception 'You can only delete your own messages' using errcode = '42501';
  end if;
  if v_msg.deleted_at is null then
    update public.group_messages set deleted_at = now() where id = p_message_id;
    -- Pending pushes whose preview is this message: drop the ones that announce only it; the
    -- others fall back to the newest earlier message of the burst (someone else's, not deleted),
    -- or are dropped when there is none. Deleted text must never be pushed.
    for v_q in
      select * from public.group_chat_push_queue q
      where q.group_id = v_msg.group_id and q.last_message_id = p_message_id
    loop
      select m.* into v_prev from public.group_messages m
      where m.group_id = v_msg.group_id and m.deleted_at is null
        and m.author_id <> v_q.recipient_id
        and m.id >= v_q.first_message_id and m.id < p_message_id
      order by m.created_at desc, m.id desc
      limit 1;
      if v_q.message_count <= 1 or v_prev.id is null then
        delete from public.group_chat_push_queue q
        where q.recipient_id = v_q.recipient_id and q.group_id = v_q.group_id;
      else
        update public.group_chat_push_queue q
        set message_count = v_q.message_count - 1,
            last_message_id = v_prev.id,
            payload = v_q.payload || jsonb_build_object(
              'sender', (select p.full_name from public.profiles p where p.id = v_prev.author_id),
              'sender_id', v_prev.author_id,
              'message_id', v_prev.id,
              'preview', public._group_chat_preview(v_prev.body),
              'count', v_q.message_count - 1),
            updated_at = now()
        where q.recipient_id = v_q.recipient_id and q.group_id = v_q.group_id;
      end if;
      v_prev := null;
    end loop;
  end if;
  return query select * from public.group_messages m where m.id = p_message_id;
end;
$function$;

-- One row per group where the caller is an accepted member. unread_count counts other people's
-- non-deleted messages newer than last_read_at (never read = all), capped at 100.
create or replace function public.get_group_chat_unread()
returns table (group_id uuid, unread_count int, muted boolean, last_message_at timestamptz)
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
#variable_conflict use_column
declare
  v_me uuid := auth.uid();
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  return query
    select gm.group_id,
           u.cnt,
           coalesce(r.muted, false),
           l.last_at
    from public.group_members gm
    left join public.group_chat_reads r on r.group_id = gm.group_id and r.user_id = v_me
    cross join lateral (
      select count(*)::int as cnt from (
        select 1
        from public.group_messages m
        where m.group_id = gm.group_id
          and m.created_at > coalesce(r.last_read_at, '-infinity'::timestamptz)
          and m.author_id <> v_me
          and m.deleted_at is null
        order by m.created_at desc, m.id desc
        limit 100
      ) c
    ) u
    left join lateral (
      select m.created_at as last_at
      from public.group_messages m
      where m.group_id = gm.group_id and m.deleted_at is null
      order by m.created_at desc, m.id desc
      limit 1
    ) l on true
    where gm.user_id = v_me and gm.status = 'accepted';
end;
$function$;

-- Marks the chat read now (never moves backwards) and drops the caller's pending push.
create or replace function public.mark_group_chat_read(p_group_id uuid)
returns timestamptz
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_at timestamptz;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if not public._is_group_member(p_group_id, v_me) then
    raise exception 'You can only use chats of your groups' using errcode = '42501';
  end if;
  insert into public.group_chat_reads as r (group_id, user_id, last_read_at)
  values (p_group_id, v_me, now())
  on conflict (group_id, user_id) do update
    set last_read_at = greatest(coalesce(r.last_read_at, '-infinity'::timestamptz), excluded.last_read_at),
        updated_at = now()
  returning r.last_read_at into v_at;
  delete from public.group_chat_push_queue q where q.recipient_id = v_me and q.group_id = p_group_id;
  return v_at;
end;
$function$;

-- Stores the mute flag (null counts as false). Muting drops the caller's queued push for the chat.
create or replace function public.set_group_chat_muted(p_group_id uuid, p_muted boolean)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_muted boolean;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if not public._is_group_member(p_group_id, v_me) then
    raise exception 'You can only use chats of your groups' using errcode = '42501';
  end if;
  insert into public.group_chat_reads as r (group_id, user_id, muted)
  values (p_group_id, v_me, coalesce(p_muted, false))
  on conflict (group_id, user_id) do update
    set muted = excluded.muted, updated_at = now()
  returning r.muted into v_muted;
  -- Muting also drops a push that is already queued for this chat.
  if v_muted then
    delete from public.group_chat_push_queue q where q.recipient_id = v_me and q.group_id = p_group_id;
  end if;
  return v_muted;
end;
$function$;

-- The chat counts as open for 60 seconds after the last true; false closes it.
create or replace function public.set_group_chat_open(p_group_id uuid, p_open boolean)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if not public._is_group_member(p_group_id, v_me) then
    raise exception 'You can only use chats of your groups' using errcode = '42501';
  end if;
  insert into public.group_chat_reads as r (group_id, user_id, chat_open_until)
  values (p_group_id, v_me, case when coalesce(p_open, false) then now() + interval '60 seconds' end)
  on conflict (group_id, user_id) do update
    set chat_open_until = excluded.chat_open_until, updated_at = now();
end;
$function$;

revoke execute on function public.get_group_messages(uuid, bigint, int) from public, anon;
revoke execute on function public.delete_group_message(bigint) from public, anon;
revoke execute on function public.get_group_chat_unread() from public, anon;
revoke execute on function public.mark_group_chat_read(uuid) from public, anon;
revoke execute on function public.set_group_chat_muted(uuid, boolean) from public, anon;
revoke execute on function public.set_group_chat_open(uuid, boolean) from public, anon;
grant execute on function public.get_group_messages(uuid, bigint, int) to authenticated;
grant execute on function public.delete_group_message(bigint) to authenticated;
grant execute on function public.get_group_chat_unread() to authenticated;
grant execute on function public.mark_group_chat_read(uuid) to authenticated;
grant execute on function public.set_group_chat_muted(uuid, boolean) to authenticated;
grant execute on function public.set_group_chat_open(uuid, boolean) to authenticated;

do $do$
begin
  if not exists (select 1 from pg_publication_tables
                 where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'group_messages') then
    alter publication supabase_realtime add table public.group_messages;
  end if;
end
$do$;
