-- Chat safety (specs/chat-safety.md): blocking people, reporting content, a word filter and the terms
-- of use people agreed to.
--
-- * user_blocks + block_user / unblock_user / get_blocked_users. The blocker no longer reads the blocked
--   person's chat messages and comments (policies on group_messages / expense_comments, and the chat
--   RPCs), so older app versions hide them too. No chat pushes and no comment, mention or reminder
--   notifications from them; no friend requests, 1:1 chat messages or new 1:1 expenses either way
--   (SQLSTATE BL403). Shared expenses, balances and settlements are untouched.
-- * content_reports + report_content: keeps a copy of what was reported. At most 30 reports per person
--   per 24 hours (RP429); something that is already gone raises RP404. moderators get a notification.
--   resolve_report (server only, supabase/MODERATION.md) dismisses, removes or suspends.
-- * blocked_terms + a trigger on every table that holds text other people see: OC422. Only what a
--   signed-in person writes is checked, never jobs such as recurring expenses.
-- * terms_acceptances + accept_terms.
-- * Closed reports are deleted after one year (daily cron job purge-content-reports).
-- File is pure ASCII.
--
-- Test: tests/chat_safety_test.sql

-- ============================ blocks ============================

create table if not exists public.user_blocks (
  blocker_id uuid not null references public.profiles(id) on delete cascade,
  blocked_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  constraint user_blocks_not_self check (blocker_id <> blocked_id)
);
create index if not exists idx_user_blocks_blocked on public.user_blocks (blocked_id);
alter table public.user_blocks enable row level security;
drop policy if exists "Users read own blocks" on public.user_blocks;
create policy "Users read own blocks" on public.user_blocks for select to authenticated
  using (blocker_id = (select auth.uid()));
revoke all on public.user_blocks from public, anon, authenticated;
grant select on public.user_blocks to authenticated;

create or replace function public.block_user(p_user uuid)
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
  if p_user is null or p_user = v_me or not exists (select 1 from public.profiles p where p.id = p_user) then
    raise exception 'You can''t block this person' using errcode = '22023';
  end if;
  insert into public.user_blocks (blocker_id, blocked_id) values (v_me, p_user) on conflict do nothing;
  delete from public.friends f
  where (f.user_id = v_me and f.friend_id = p_user) or (f.user_id = p_user and f.friend_id = v_me);
  delete from public.notifications n
  where n.user_id = v_me and n.sender_id = p_user
    and coalesce(n.kind, n.type) in ('comment', 'comment_mention', 'chat_mention', 'reminder');
  -- A queued push shows the newest message of a burst.
  delete from public.group_chat_push_queue q
  where q.recipient_id = v_me and q.payload ->> 'sender_id' = p_user::text;
end;
$function$;

create or replace function public.unblock_user(p_user uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is null then
    raise exception 'You need to be signed in';
  end if;
  delete from public.user_blocks b where b.blocker_id = auth.uid() and b.blocked_id = p_user;
end;
$function$;

create or replace function public.get_blocked_users()
returns table (user_id uuid, full_name text, username text)
language sql
stable
security definer
set search_path to 'public'
as $function$
  select p.id, p.full_name, p.username
  from public.user_blocks b join public.profiles p on p.id = b.blocked_id
  where b.blocker_id = auth.uid()
  order by b.created_at desc, p.id;
$function$;

revoke execute on function public.block_user(uuid) from public, anon;
revoke execute on function public.unblock_user(uuid) from public, anon;
revoke execute on function public.get_blocked_users() from public, anon;
grant execute on function public.block_user(uuid) to authenticated;
grant execute on function public.unblock_user(uuid) to authenticated;
grant execute on function public.get_blocked_users() to authenticated;

-- Reading: a blocked author's rows don't exist for the blocker (also applies to realtime).
drop policy if exists "Members read group messages" on public.group_messages;
create policy "Members read group messages" on public.group_messages for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid()))
         and author_id not in (select b.blocked_id from public.user_blocks b where b.blocker_id = (select auth.uid())));
drop policy if exists "Members read comments" on public.expense_comments;
create policy "Members read comments" on public.expense_comments for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid()))
         and author_id not in (select b.blocked_id from public.user_blocks b where b.blocker_id = (select auth.uid())));

create or replace function public.get_group_messages(
  p_group_id uuid, p_before_id bigint default null, p_limit int default 50)
returns table (id bigint, group_id uuid, author_id uuid, author_name text, body text,
               created_at timestamptz, edited_at timestamptz, deleted_at timestamptz,
               mentions uuid[], reactions jsonb,
               photo_path text, photo_width int, photo_height int)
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
                     from public.group_message_reactions r where r.message_id = m.id), '[]'::jsonb),
           m.photo_path, m.photo_width, m.photo_height
    from public.group_messages m
    left join public.profiles p on p.id = m.author_id
    where m.group_id = p_group_id
      and not exists (select 1 from public.user_blocks b
                      where b.blocker_id = v_me and b.blocked_id = m.author_id)  -- specs/chat-safety.md
      and (p_before_id is null or (m.created_at, m.id) < (v_ref_created, v_ref_id))
    order by m.created_at desc, m.id desc
    limit greatest(1, least(coalesce(p_limit, 50), 100));
end;
$function$;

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
          and not exists (select 1 from public.user_blocks b
                          where b.blocker_id = v_me and b.blocked_id = m.author_id)  -- specs/chat-safety.md
        order by m.created_at desc, m.id desc
        limit 100
      ) c
    ) u
    left join lateral (
      select m.created_at as last_at
      from public.group_messages m
      where m.group_id = gm.group_id and m.deleted_at is null
        and not exists (select 1 from public.user_blocks b
                        where b.blocker_id = v_me and b.blocked_id = m.author_id)
      order by m.created_at desc, m.id desc
      limit 1
    ) l on true
    where gm.user_id = v_me and gm.status = 'accepted';
end;
$function$;

-- Unchanged except that a queued push never falls back to a message of someone the recipient blocked.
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
        and not exists (select 1 from public.user_blocks b
                        where b.blocker_id = v_q.recipient_id and b.blocked_id = m.author_id)  -- specs/chat-safety.md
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
              'photo', v_prev.photo_path is not null,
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

-- Notifications: rows from a blocked person are dropped without an error, so the sender can't tell.
-- Expense and settlement notifications stay: they are about shared money.
create or replace function public.notifications_drop_blocked()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if coalesce(new.kind, new.type) in ('comment', 'comment_mention', 'chat_mention', 'reminder')
     and exists (select 1 from public.user_blocks b
                 where b.blocker_id = new.user_id and b.blocked_id = new.sender_id) then
    return null;
  end if;
  return new;
end;
$function$;
drop trigger if exists notifications_drop_blocked on public.notifications;
create trigger notifications_drop_blocked before insert on public.notifications
  for each row execute function notifications_drop_blocked();

create or replace function public.group_chat_push_queue_drop_blocked()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if exists (select 1 from public.user_blocks b
             where b.blocker_id = new.recipient_id and b.blocked_id::text = new.payload ->> 'sender_id') then
    return null;
  end if;
  return new;
end;
$function$;
drop trigger if exists group_chat_push_queue_drop_blocked on public.group_chat_push_queue;
create trigger group_chat_push_queue_drop_blocked before insert on public.group_chat_push_queue
  for each row execute function group_chat_push_queue_drop_blocked();

-- Contact between two people when either blocked the other.
create or replace function public._is_blocked_pair(p_a uuid, p_b uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (select 1 from public.user_blocks b
                 where (b.blocker_id = p_a and b.blocked_id = p_b) or (b.blocker_id = p_b and b.blocked_id = p_a));
$function$;

-- The group is a 1:1 group and its two people have a block between them.
create or replace function public._is_blocked_direct_group(p_group uuid, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (select 1 from public.groups g
                 join public.group_members m on m.group_id = g.id and m.user_id <> p_user
                 where g.id = p_group and g.is_direct and public._is_blocked_pair(p_user, m.user_id));
$function$;

create or replace function public.friends_refuse_blocked()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if public._is_blocked_pair(new.user_id, new.friend_id) then
    raise exception 'You can''t add this person' using errcode = 'BL403';
  end if;
  return new;
end;
$function$;
drop trigger if exists friends_refuse_blocked on public.friends;
create trigger friends_refuse_blocked before insert or update on public.friends
  for each row execute function friends_refuse_blocked();

create or replace function public.group_messages_refuse_blocked()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is not null and public._is_blocked_direct_group(new.group_id, auth.uid()) then
    raise exception 'You can''t message this person' using errcode = 'BL403';
  end if;
  return new;
end;
$function$;
drop trigger if exists group_messages_refuse_blocked on public.group_messages;
create trigger group_messages_refuse_blocked before insert on public.group_messages
  for each row execute function group_messages_refuse_blocked();

-- Settling up stays possible.
create or replace function public.expenses_refuse_blocked()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is not null and new.category is distinct from 'settlement'
     and public._is_blocked_direct_group(new.group_id, auth.uid()) then
    raise exception 'You can''t add an expense with this person' using errcode = 'BL403';
  end if;
  return new;
end;
$function$;
drop trigger if exists expenses_refuse_blocked on public.expenses;
create trigger expenses_refuse_blocked before insert on public.expenses
  for each row execute function expenses_refuse_blocked();

-- ============================ word filter ============================

-- Case-insensitive regular expressions, matched against the normalized text (_has_blocked_term). Keep them narrow:
-- slurs, threats and explicit sexual terms, not ordinary swearing. Add rows in the SQL editor.
create table if not exists public.blocked_terms (
  pattern text primary key,
  category text not null check (category in ('hate', 'threat', 'sexual')),
  created_at timestamptz not null default now()
);
alter table public.blocked_terms enable row level security;
revoke all on public.blocked_terms from public, anon, authenticated;

-- Latin patterns are spelled with their own edges ([^a-z]) because \m and \M depend on the database locale.
insert into public.blocked_terms (pattern, category)
select '(^|[^a-z])(' || w || ')([^a-z]|$)', c from (values
  ('n[i1]gg(er|a)s?', 'hate'), ('f[a4]gg?[o0]ts?', 'hate'), ('kikes', 'hate'), ('chinks', 'hate'),
  ('spics', 'hate'), ('wetbacks?', 'hate'), ('gooks?', 'hate'), ('trann(y|ies)', 'hate'),
  ('(rag|towel)heads?', 'hate'), ('sand ?n[i1]gg(er|a)s?', 'hate'), ('retards?', 'hate'),
  ('heil hitler', 'hate'), ('gas the jews', 'hate'),
  ('kill (yourself|urself|ur self)', 'threat'), ('kys', 'threat'),
  ('(i(''|' || chr(8217) || ')?ll|i will|i(''|' || chr(8217) || ')?m g(onna|oing to)|i am going to|gonna) (kill|murder|rape|shoot|stab) (you|u|ur|your)', 'threat'),
  ('(child|kid|kiddie|underage) ?porn(ography)?', 'sexual'), ('blow ?jobs?', 'sexual'), ('cum ?shots?', 'sexual'),
  ('gang ?bangs?', 'sexual'), ('dick ?pics?', 'sexual'), ('send (me )?nudes', 'sexual')
) t(w, c)
on conflict (pattern) do nothing;

insert into public.blocked_terms (pattern, category) values
  -- Japanese
  (E'\u6b7b\u306d(?![\u306a\u308b\u3070])', 'threat'),                        -- "die" (not "can('t) die", "if ... dies")
  (E'\u6bba\u3059\u305e', 'threat'),
  (E'\u3076\u3063(\u6bba|\u3053\u308d)[\u3055\u3057\u3059\u305b\u305d]', 'threat'),
  (E'\u81ea\u6bba\u3057\u308d', 'threat'),
  (E'\u30ec\u30a4\u30d7(\u3057\u3066\u3084\u308b|\u3059\u308b\u305e)', 'threat'),
  (E'\u30c1\u30e7\u30f3\u516c', 'hate'),
  (E'\u30c1\u30e3\u30f3\u30b3\u30ed', 'hate'),
  (E'\u652f\u90a3(\u4eba|\u732a|\u8c6c)', 'hate'),
  (E'(\u304a\u307e\u3093\u3053|\u30aa\u30de\u30f3\u30b3)', 'sexual'),
  (E'(\u3061\u3093\u307d|\u30c1\u30f3\u30dd)', 'sexual'),
  (E'\u5150\u7ae5\u30dd\u30eb\u30ce', 'sexual'),
  -- Chinese, simplified and traditional
  (E'(?<![\u8fc7\u904e\u5931])\u53bb\u6b7b', 'threat'),                       -- "go die" (not "passed away", "lost")
  (E'(\u6740\u4e86|\u6bba\u4e86)(\u4f60|\u59b3)', 'threat'),
  (E'(\u5f3a\u5978|\u5f37\u59e6|\u5f3a\u59e6)(\u4f60|\u59b3)', 'threat'),
  (E'(\u64cd|\u808f)(\u4f60|\u59b3)(\u5988|\u5abd)', 'hate'),
  (E'\u9ed1\u9b3c', 'hate'),
  (E'(\u7ea6|\u7d04)\u70ae', 'sexual'),
  (E'\u513f\u7ae5\u8272\u60c5', 'sexual'),
  (E'\u5152\u7ae5\u8272\u60c5', 'sexual')
on conflict (pattern) do nothing;

-- NFKC (full-width and half-width forms), lower case, invisible characters out, whitespace runs to one space.
create or replace function public._has_blocked_term(p_text text)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (
    select 1 from public.blocked_terms t
    where regexp_replace(
            regexp_replace(lower(normalize(coalesce(p_text, ''), NFKC)),
                           '[' || chr(173) || chr(8203) || chr(8204) || chr(8205) || chr(8288) || chr(65279) || ']', '', 'g'),
            '\s+', ' ', 'g') ~ t.pattern);
$function$;

-- Arguments: the text columns to check. An update is checked only for columns it changes, so old rows
-- stay editable.
create or replace function public.refuse_offensive_text()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_new jsonb;
  v_old jsonb := '{}'::jsonb;
  v_col text;
begin
  if auth.uid() is null then
    return new;
  end if;
  v_new := to_jsonb(new);
  if tg_op = 'UPDATE' then
    v_old := to_jsonb(old);
  end if;
  foreach v_col in array tg_argv loop
    if (v_new ->> v_col) is distinct from (v_old ->> v_col) and public._has_blocked_term(v_new ->> v_col) then
      raise exception 'This text can''t be posted because it may be offensive. Please change it.' using errcode = 'OC422';
    end if;
  end loop;
  return new;
end;
$function$;

drop trigger if exists group_messages_offensive_text on public.group_messages;
create trigger group_messages_offensive_text before insert or update on public.group_messages
  for each row execute function refuse_offensive_text('body');
drop trigger if exists expense_comments_offensive_text on public.expense_comments;
create trigger expense_comments_offensive_text before insert or update on public.expense_comments
  for each row execute function refuse_offensive_text('body');
drop trigger if exists groups_offensive_text on public.groups;
create trigger groups_offensive_text before insert or update on public.groups
  for each row execute function refuse_offensive_text('name', 'description');
drop trigger if exists profiles_offensive_text on public.profiles;
create trigger profiles_offensive_text before insert or update on public.profiles
  for each row execute function refuse_offensive_text('full_name', 'username');
drop trigger if exists expenses_offensive_text on public.expenses;
create trigger expenses_offensive_text before insert or update on public.expenses
  for each row execute function refuse_offensive_text('description', 'note');
drop trigger if exists recurring_expenses_offensive_text on public.recurring_expenses;
create trigger recurring_expenses_offensive_text before insert or update on public.recurring_expenses
  for each row execute function refuse_offensive_text('description', 'note');

-- ============================ reports ============================

create table if not exists public.content_reports (
  id bigint generated always as identity primary key,
  reporter_id uuid references public.profiles(id) on delete set null,        -- null once the reporter deleted their account
  reported_user_id uuid references public.profiles(id) on delete set null,
  kind text not null check (kind in ('message', 'comment', 'expense', 'person')),
  target_id text not null,                                                   -- no FK: the target may be gone
  group_id uuid,
  reason text not null check (reason in ('spam', 'harassment', 'hate', 'sexual', 'violence', 'other')),
  details text check (char_length(details) between 1 and 1000),
  snapshot jsonb not null,                                                   -- the text, photo path and names when reported
  created_at timestamptz not null default now(),
  status text not null default 'open' check (status in ('open', 'dismissed', 'removed', 'suspended')),
  closed_at timestamptz,
  constraint content_reports_closed check ((status = 'open') = (closed_at is null))
);
create unique index if not exists content_reports_open_key
  on public.content_reports (reporter_id, kind, target_id) where status = 'open';
create index if not exists idx_content_reports_reporter on public.content_reports (reporter_id, created_at);
create index if not exists idx_content_reports_reported on public.content_reports (reported_user_id);
alter table public.content_reports enable row level security;
revoke all on public.content_reports from public, anon, authenticated;

-- Who is told about new reports.
create table if not exists public.moderators (
  user_id uuid primary key references public.profiles(id) on delete cascade
);
alter table public.moderators enable row level security;
revoke all on public.moderators from public, anon, authenticated;

create or replace function public.report_content(p_kind text, p_target text, p_reason text, p_details text default null)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_author uuid;
  v_group uuid;
  v_snapshot jsonb;
  v_id bigint;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if p_kind = 'person' then
    select p.id, jsonb_build_object('full_name', p.full_name, 'username', p.username)
    into v_author, v_snapshot
    from public.profiles p where p.id::text = lower(p_target);
  elsif p_kind = 'message' then
    select m.author_id, m.group_id, jsonb_build_object('body', m.body, 'photo_path', m.photo_path, 'created_at', m.created_at)
    into v_author, v_group, v_snapshot
    from public.group_messages m
    where m.id::text = p_target and m.deleted_at is null and public._is_group_member(m.group_id, v_me);
  elsif p_kind = 'comment' then
    select c.author_id, c.group_id, jsonb_build_object('body', c.body, 'expense_id', c.expense_id, 'created_at', c.created_at)
    into v_author, v_group, v_snapshot
    from public.expense_comments c
    where c.id::text = p_target and public._is_group_member(c.group_id, v_me);
  elsif p_kind = 'expense' then
    select coalesce(e.created_by, e.paid_by), e.group_id,
           jsonb_build_object('description', e.description, 'note', e.note, 'receipt_path', e.receipt_path, 'created_at', e.created_at)
    into v_author, v_group, v_snapshot
    from public.expenses e
    where e.id::text = p_target and public._is_group_member(e.group_id, v_me);
  else
    raise exception 'Unknown report' using errcode = '22023';
  end if;
  if v_snapshot is null then
    raise exception 'This is no longer there' using errcode = 'RP404';
  end if;
  if v_author = v_me then
    raise exception 'You can''t report yourself' using errcode = '22023';
  end if;

  -- The lock serializes one person's reports, so the limit holds.
  perform pg_advisory_xact_lock(hashtextextended('content_reports:' || v_me::text, 0));
  if exists (select 1 from public.content_reports r
             where r.reporter_id = v_me and r.kind = p_kind and r.target_id = lower(p_target) and r.status = 'open') then
    return;  -- already reported and still open
  end if;
  if (select count(*) from public.content_reports r
      where r.reporter_id = v_me and r.created_at > now() - interval '24 hours') >= 30 then
    raise exception 'You''ve sent a lot of reports today. Try again tomorrow.' using errcode = 'RP429';
  end if;
  insert into public.content_reports (reporter_id, reported_user_id, kind, target_id, group_id, reason, details, snapshot)
  values (v_me, v_author, p_kind, lower(p_target), v_group, p_reason,
          nullif(left(btrim(coalesce(p_details, '')), 1000), ''),
          v_snapshot || jsonb_build_object('author_name', (select p.full_name from public.profiles p where p.id = v_author)))
  returning id into v_id;

  -- Never blocks the report. The apps show an unknown kind's message as it is.
  begin
    insert into public.notifications (user_id, sender_id, type, kind, message, params)
    select mo.user_id, v_me, 'report', 'content_report',
           format('New report #%s: %s (%s)', v_id, p_kind, p_reason),
           jsonb_build_object('report_id', v_id)
    from public.moderators mo;
  exception when others then
    null;
  end;
end;
$function$;

revoke execute on function public.report_content(text, text, text, text) from public, anon;
grant execute on function public.report_content(text, text, text, text) to authenticated;

-- Server only (SQL editor): 'dismiss', 'remove' (the content; an expense keeps its amount and loses its text and
-- photo; a person loses their name) or 'suspend' (remove, and the person can't sign in any more).
-- Closes every open report about the same thing.
create or replace function public.resolve_report(p_report_id bigint, p_action text)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_r public.content_reports;
begin
  select * into v_r from public.content_reports where id = p_report_id for update;
  if not found then
    raise exception 'No report %', p_report_id;
  end if;
  if p_action is null or p_action not in ('dismiss', 'remove', 'suspend') then
    raise exception 'Use dismiss, remove or suspend';
  end if;
  if p_action = 'suspend' and v_r.reported_user_id is null then
    raise exception 'Report % has no person to suspend', p_report_id;
  end if;

  if p_action in ('remove', 'suspend') then
    if v_r.kind = 'message' then
      update public.group_messages set deleted_at = now() where id = v_r.target_id::bigint and deleted_at is null;
      delete from public.group_chat_push_queue where last_message_id = v_r.target_id::bigint;
    elsif v_r.kind = 'comment' then
      delete from public.expense_comments where id = v_r.target_id::bigint;
    elsif v_r.kind = 'expense' then
      update public.expenses set description = 'Removed', note = null, receipt_path = null where id = v_r.target_id::bigint;
      update public.group_activity set description = 'Removed',
             old_description = case when old_description is null then null else 'Removed' end
      where expense_id = v_r.target_id::bigint;
      delete from public.notifications
      where group_id = v_r.group_id and params ->> 'expense_id' = v_r.target_id;
    end if;
    if v_r.kind = 'person' or p_action = 'suspend' then
      update public.profiles set full_name = 'Removed name', username = null, profile_pic_url = null
      where id = v_r.reported_user_id and full_name is distinct from 'Deleted user';
    end if;
  end if;
  if p_action = 'suspend' then
    update auth.users set banned_until = 'infinity' where id = v_r.reported_user_id;
    delete from auth.refresh_tokens where user_id = v_r.reported_user_id::text;
    delete from auth.sessions where user_id = v_r.reported_user_id;
  end if;

  update public.content_reports
  set status = case p_action when 'dismiss' then 'dismissed' when 'remove' then 'removed' else 'suspended' end,
      closed_at = now()
  where status = 'open' and kind = v_r.kind and target_id = v_r.target_id;
  return format('Report %s: %s', p_report_id, p_action);
end;
$function$;

create or replace function public.purge_content_reports()
returns void
language sql
security definer
set search_path to 'public'
as $function$
  delete from public.content_reports where closed_at < now() - interval '1 year';
$function$;

-- ============================ terms of use ============================

create table if not exists public.terms_acceptances (
  user_id uuid not null references public.profiles(id) on delete cascade,
  version int not null check (version between 1 and 1000),
  accepted_at timestamptz not null default now(),
  primary key (user_id, version)
);
alter table public.terms_acceptances enable row level security;
drop policy if exists "Users read own terms acceptances" on public.terms_acceptances;
create policy "Users read own terms acceptances" on public.terms_acceptances for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.terms_acceptances from public, anon, authenticated;
grant select on public.terms_acceptances to authenticated;

create or replace function public.accept_terms(p_version int)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is null then
    raise exception 'You need to be signed in';
  end if;
  insert into public.terms_acceptances (user_id, version) values (auth.uid(), p_version) on conflict do nothing;
end;
$function$;
revoke execute on function public.accept_terms(int) from public, anon;
grant execute on function public.accept_terms(int) to authenticated;

-- ============================ account deletion ============================

-- delete_my_account anonymizes the profile, it never deletes it. Reports about this account stay until they
-- are purged: deleting the account must not make a report go away.
create or replace function public._clear_safety_data_on_delete()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  delete from public.user_blocks where blocker_id = new.id or blocked_id = new.id;
  delete from public.terms_acceptances where user_id = new.id;
  delete from public.moderators where user_id = new.id;
  update public.content_reports set reporter_id = null where reporter_id = new.id;
  return new;
end;
$function$;
drop trigger if exists profiles_clear_safety_data on public.profiles;
create trigger profiles_clear_safety_data after update of full_name, username on public.profiles
  for each row when (new.full_name = 'Deleted user' and new.username is null
    and (old.full_name is distinct from new.full_name or old.username is not null))
  execute function _clear_safety_data_on_delete();

-- ============================ grants and cron ============================

revoke execute on function public._is_blocked_pair(uuid, uuid) from public, anon, authenticated;
revoke execute on function public._is_blocked_direct_group(uuid, uuid) from public, anon, authenticated;
revoke execute on function public._has_blocked_term(text) from public, anon, authenticated;
revoke execute on function public.notifications_drop_blocked() from public, anon, authenticated;
revoke execute on function public.group_chat_push_queue_drop_blocked() from public, anon, authenticated;
revoke execute on function public.friends_refuse_blocked() from public, anon, authenticated;
revoke execute on function public.group_messages_refuse_blocked() from public, anon, authenticated;
revoke execute on function public.expenses_refuse_blocked() from public, anon, authenticated;
revoke execute on function public.refuse_offensive_text() from public, anon, authenticated;
revoke execute on function public.resolve_report(bigint, text) from public, anon, authenticated;
revoke execute on function public.purge_content_reports() from public, anon, authenticated;
revoke execute on function public._clear_safety_data_on_delete() from public, anon, authenticated;

-- No pg_cron in the throwaway test database.
do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    if exists (select 1 from cron.job where jobname = 'purge-content-reports') then
      perform cron.unschedule('purge-content-reports');
    end if;
    perform cron.schedule('purge-content-reports', '20 6 * * *', 'select public.purge_content_reports()');
  end if;
end;
$do$;
