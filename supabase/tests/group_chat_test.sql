-- Tests for migrations/20261208130000_group_chat.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261208130000_group_chat.sql' \
--     supabase/tests/group_chat_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- All inserts of one transaction share now(), so one author is limited to 20 messages here:
-- every section uses its own author, or seeds history as postgres with the triggers disabled.

begin;

-- >>> MIGRATION <<<

create schema gc_test;
create table gc_test.ids (k text primary key, v uuid);
insert into gc_test.ids
  select k, gen_random_uuid() from unnest(array[
    'A', 'B', 'C', 'D', 'E', 'F', 'P', 'X', 'LV', 'Z', 'W', 'Y', 'OW', 'DA', 'DB',
    'R1', 'R2', 'S', 'T1', 'T2',
    'g_main', 'g_other', 'g_page', 'g_unread', 'g_cap', 'g_push', 'g_rate1', 'g_rate2', 'g_rate3',
    'g_cascade', 'g_solo', 'g_direct']) k;
create table gc_test.vars (k text primary key, v bigint);
create function gc_test.id(p text) returns uuid language sql stable as $$ select v from gc_test.ids where k = p $$;
create function gc_test.v(p text) returns bigint language sql stable as $$ select v from gc_test.vars where k = p $$;
create function gc_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'GROUP CHAT TEST FAILED: %', what; end if; end $$;
-- Runs a statement as the current role; returns null on success, else 'SQLSTATE: message'.
create function gc_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlstate || ': ' || sqlerrm; end $$;
-- Rows affected by a statement run as the current role.
create function gc_test.rows(q text) returns int language plpgsql as $$
declare n int; begin execute q; get diagnostics n = row_count; return n; end $$;
-- Become a test user (signed in, role authenticated).
create function gc_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', gc_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', gc_test.id(p)::text, true);
  set local role authenticated;
end $$;
-- Role authenticated but no user in the token.
create function gc_test.act_none() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  set local role authenticated;
end $$;
create function gc_test.post(p_group text, p_body text) returns bigint language plpgsql as $$
declare v bigint;
begin insert into public.group_messages (group_id, body) values (gc_test.id(p_group), p_body) returning id into v; return v; end $$;
-- Seeds history as postgres: bypasses the BEFORE trigger (rate limit, created_at) and the queue trigger.
create function gc_test.seed(p_group text, p_author text, p_body text, p_at timestamptz, p_deleted boolean default false)
returns bigint language plpgsql as $$
declare v bigint;
begin
  alter table public.group_messages disable trigger group_messages_before_write;
  alter table public.group_messages disable trigger group_messages_queue_push;
  insert into public.group_messages (group_id, author_id, body, created_at, deleted_at)
  values (gc_test.id(p_group), gc_test.id(p_author), case when p_deleted then '' else p_body end, p_at,
          case when p_deleted then p_at end)
  returning id into v;
  alter table public.group_messages enable trigger group_messages_before_write;
  alter table public.group_messages enable trigger group_messages_queue_push;
  return v;
end $$;
-- Walks all pages with the given page size, newest first, following the cursor.
create function gc_test.walk(p_group text, p_limit int) returns bigint[] language plpgsql as $$
declare v_all bigint[] := '{}'; v_page bigint[]; v_cursor bigint := null; v_guard int := 0;
begin
  loop
    select array_agg(x.id) into v_page from (select * from public.get_group_messages(gc_test.id(p_group), v_cursor, p_limit)) x;
    exit when v_page is null;
    v_all := v_all || v_page;
    v_cursor := v_page[array_length(v_page, 1)];
    v_guard := v_guard + 1;
    exit when v_guard > 400;
  end loop;
  return v_all;
end $$;
create function gc_test.unread(p_group text) returns int language sql stable as $$
  select unread_count from public.get_group_chat_unread() where group_id = gc_test.id(p_group) $$;
create function gc_test.qrow(p_user text, p_group text) returns public.group_chat_push_queue language sql stable as $$
  select q from public.group_chat_push_queue q where q.recipient_id = gc_test.id(p_user) and q.group_id = gc_test.id(p_group) $$;
grant usage on schema gc_test to authenticated, anon;
grant select, insert on all tables in schema gc_test to authenticated, anon;
grant execute on all functions in schema gc_test to authenticated, anon;

insert into auth.users (id, email)
  select v, lower(k) || '-gc-' || substr(v::text, 1, 8) || '@example.invalid' from gc_test.ids where k not like 'g\_%';
insert into public.profiles (id, full_name) select v, 'Gc ' || k from gc_test.ids where k not like 'g\_%';
-- hostile display name for the push author
update public.profiles set full_name = $n$Gc W %s %I '"$n$ where id = gc_test.id('W');
insert into public.groups (id, name, created_by, is_direct) values
  (gc_test.id('g_main'), 'GC Main', gc_test.id('A'), false),
  (gc_test.id('g_other'), 'GC Other', gc_test.id('X'), false),
  (gc_test.id('g_page'), 'GC Page', gc_test.id('A'), false),
  (gc_test.id('g_unread'), 'GC Unread', gc_test.id('A'), false),
  (gc_test.id('g_cap'), 'GC Cap', gc_test.id('A'), false),
  (gc_test.id('g_push'), $n$GC Push %s %I 'q'$n$, gc_test.id('W'), false),
  (gc_test.id('g_rate1'), 'GC Rate1', gc_test.id('R1'), false),
  (gc_test.id('g_rate2'), 'GC Rate2', gc_test.id('R2'), false),
  (gc_test.id('g_rate3'), 'GC Rate3', gc_test.id('R2'), false),
  (gc_test.id('g_cascade'), 'GC Cascade', gc_test.id('OW'), false),
  (gc_test.id('g_solo'), 'GC Solo', gc_test.id('Y'), false),
  (gc_test.id('g_direct'), 'Direct', gc_test.id('DA'), true);
insert into public.group_members (group_id, user_id, status)
  select gc_test.id('g_main'), v, 'accepted' from gc_test.ids where k in ('A', 'B', 'C', 'D', 'E', 'LV', 'Z');
insert into public.group_members (group_id, user_id, status) values
  (gc_test.id('g_main'), gc_test.id('P'), 'pending'),
  (gc_test.id('g_other'), gc_test.id('X'), 'accepted'),
  (gc_test.id('g_page'), gc_test.id('A'), 'accepted'), (gc_test.id('g_page'), gc_test.id('B'), 'accepted'),
  (gc_test.id('g_unread'), gc_test.id('A'), 'accepted'), (gc_test.id('g_unread'), gc_test.id('B'), 'accepted'),
  (gc_test.id('g_cap'), gc_test.id('A'), 'accepted'), (gc_test.id('g_cap'), gc_test.id('B'), 'accepted'),
  (gc_test.id('g_push'), gc_test.id('W'), 'accepted'), (gc_test.id('g_push'), gc_test.id('B'), 'accepted'),
  (gc_test.id('g_push'), gc_test.id('C'), 'accepted'), (gc_test.id('g_push'), gc_test.id('D'), 'accepted'),
  (gc_test.id('g_push'), gc_test.id('E'), 'accepted'), (gc_test.id('g_push'), gc_test.id('F'), 'accepted'),
  (gc_test.id('g_push'), gc_test.id('P'), 'pending'),
  (gc_test.id('g_rate1'), gc_test.id('R1'), 'accepted'),
  (gc_test.id('g_rate2'), gc_test.id('R2'), 'accepted'), (gc_test.id('g_rate3'), gc_test.id('R2'), 'accepted'),
  (gc_test.id('g_rate1'), gc_test.id('S'), 'accepted'), (gc_test.id('g_rate1'), gc_test.id('T1'), 'accepted'),
  (gc_test.id('g_rate1'), gc_test.id('T2'), 'accepted'),
  (gc_test.id('g_cascade'), gc_test.id('OW'), 'accepted'), (gc_test.id('g_cascade'), gc_test.id('B'), 'accepted'),
  (gc_test.id('g_solo'), gc_test.id('Y'), 'accepted'),
  (gc_test.id('g_direct'), gc_test.id('DA'), 'accepted'), (gc_test.id('g_direct'), gc_test.id('DB'), 'accepted');

-- ============================ structure ============================
select gc_test.check((select count(*) from pg_class where oid in ('public.group_messages'::regclass,
  'public.group_chat_reads'::regclass, 'public.group_chat_push_queue'::regclass) and relrowsecurity) = 3, 'RLS enabled on all three tables');
select gc_test.check(exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime'
  and schemaname = 'public' and tablename = 'group_messages'), 'group_messages in realtime publication');
select gc_test.check(not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime'
  and schemaname = 'public' and tablename in ('group_chat_reads', 'group_chat_push_queue')), 'reads and queue not in realtime');
select gc_test.check(exists (select 1 from pg_constraint where conname = 'group_messages_author_id_fkey'), 'author FK name');
select gc_test.check(exists (select 1 from pg_constraint where conname = 'group_messages_body_valid' and contype = 'c'), 'body check name');
select gc_test.check((select count(*) from pg_indexes where schemaname = 'public' and tablename = 'group_messages'
  and indexname in ('idx_group_messages_group_created', 'idx_group_messages_author_created')) = 2, 'both group_messages indexes');
select gc_test.check(not has_function_privilege('authenticated', 'public.group_messages_before_write()', 'execute')
  and not has_function_privilege('anon', 'public.group_messages_queue_push()', 'execute')
  and not has_function_privilege('authenticated', 'public.group_messages_queue_push()', 'execute'),
  'trigger functions not executable by clients');
select gc_test.check(has_function_privilege('authenticated', 'public.get_group_messages(uuid, bigint, int)', 'execute')
  and has_function_privilege('authenticated', 'public.delete_group_message(bigint)', 'execute')
  and has_function_privilege('authenticated', 'public.get_group_chat_unread()', 'execute')
  and has_function_privilege('authenticated', 'public.mark_group_chat_read(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.set_group_chat_muted(uuid, boolean)', 'execute')
  and has_function_privilege('authenticated', 'public.set_group_chat_open(uuid, boolean)', 'execute'), 'authenticated can call the RPCs');
select gc_test.check(not has_function_privilege('anon', 'public.get_group_messages(uuid, bigint, int)', 'execute')
  and not has_function_privilege('anon', 'public.delete_group_message(bigint)', 'execute')
  and not has_function_privilege('anon', 'public.get_group_chat_unread()', 'execute')
  and not has_function_privilege('anon', 'public.mark_group_chat_read(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.set_group_chat_muted(uuid, boolean)', 'execute')
  and not has_function_privilege('anon', 'public.set_group_chat_open(uuid, boolean)', 'execute'), 'anon cannot call the RPCs');
select gc_test.check(not has_table_privilege('anon', 'public.group_messages', 'select')
  and not has_table_privilege('anon', 'public.group_chat_reads', 'select')
  and not has_table_privilege('anon', 'public.group_chat_push_queue', 'select'), 'anon has no table access');
select gc_test.check(not has_table_privilege('authenticated', 'public.group_chat_push_queue', 'select')
  and not has_table_privilege('authenticated', 'public.group_messages', 'delete')
  and not has_table_privilege('authenticated', 'public.group_chat_reads', 'insert')
  and not has_table_privilege('authenticated', 'public.group_chat_reads', 'update')
  and not has_table_privilege('authenticated', 'public.group_chat_reads', 'delete'), 'authenticated grants are minimal');
select gc_test.check(not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'group_chat_push_queue'), 'queue has no policies');

-- ============================ validation (author A, group main) ============================
select gc_test.act('A');
select gc_test.check(gc_test.fails($q$insert into public.group_messages (group_id, body) values (gc_test.id('g_main'), '')$q$) like '23514:%A message can''t be empty', 'empty rejected');
select gc_test.check(gc_test.fails($q$insert into public.group_messages (group_id, body) values (gc_test.id('g_main'), E'   \n\t ')$q$) like '23514:%A message can''t be empty', 'whitespace-only rejected');
select gc_test.check(gc_test.fails($q$insert into public.group_messages (group_id, body) values (gc_test.id('g_main'), null)$q$) is not null, 'null body rejected');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (gc_test.id(%L), %L)', 'g_main', t.body))
  like '23514:%A message can''t be empty', 'looks-blank rejected: ' || t.label)
from (values
  ('U+3000 x3', repeat(chr(12288), 3)),
  ('U+200B', chr(8203)),
  ('U+00A0', chr(160)),
  ('U+FEFF', chr(65279)),
  ('U+2060 U+200D U+200C', chr(8288) || chr(8205) || chr(8204)),
  ('U+0085 U+2028 U+2029 U+1680', chr(133) || chr(8232) || chr(8233) || chr(5760)),
  ('U+2000..U+200A U+202F U+205F', chr(8192) || chr(8197) || chr(8202) || chr(8239) || chr(8287)),
  ('mixed with newlines', E'\n' || chr(12288) || chr(8203) || E'\r\n' || chr(160) || E'\t\v\f ' || chr(12288))
) t(label, body);
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (gc_test.id(%L), %L)', 'g_main', repeat('a', 2001)))
  like '23514:%Messages can be at most 2000 characters', '2001 chars rejected');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (gc_test.id(%L), %L)', 'g_main', repeat(chr(128512), 2001)))
  like '23514:%at most 2000 characters', '2001 emoji (code points) rejected');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (gc_test.id(%L), %L)', 'g_main', repeat('a', 300000)))
  like '23514:%at most 2000 characters', 'huge body rejected');
insert into gc_test.vars select 'm2000', gc_test.post('g_main', repeat('a', 2000));
insert into gc_test.vars select 'mtrim', gc_test.post('g_main', '  hi  ');
insert into gc_test.vars select 'mnl', gc_test.post('g_main', E'line one\n\nline two');
insert into gc_test.vars select 'medge', gc_test.post('g_main', chr(12288) || chr(8203) || E'\n' || 'hi' || chr(160) || chr(65279) || chr(12288) || E'\r\n');
insert into gc_test.vars select 'minner', gc_test.post('g_main', 'a' || chr(12288) || chr(8203) || 'b');
insert into gc_test.vars select 'memoji', gc_test.post('g_main', repeat(chr(128512), 2000));
select gc_test.check((select char_length(body) from public.group_messages where id = gc_test.v('m2000')) = 2000, '2000 chars accepted');
select gc_test.check((select body from public.group_messages where id = gc_test.v('mtrim')) = 'hi', 'body trimmed');
select gc_test.check((select body from public.group_messages where id = gc_test.v('mnl')) = E'line one\n\nline two', 'inner newlines kept');
select gc_test.check((select body from public.group_messages where id = gc_test.v('medge')) = 'hi', 'unicode edges trimmed');
select gc_test.check((select body from public.group_messages where id = gc_test.v('minner')) = 'a' || chr(12288) || chr(8203) || 'b', 'inner unicode spaces kept');
select gc_test.check((select char_length(body) from public.group_messages where id = gc_test.v('memoji')) = 2000, '2000 emoji accepted');
select gc_test.check(gc_test.fails(format('update public.group_messages set body = %L where id = %s', chr(12288) || chr(8203) || E'\n', gc_test.v('mtrim'))) like '23514:%', 'update to looks-blank rejected');
select gc_test.check(gc_test.fails(format('update public.group_messages set body = repeat(%L, 2001) where id = %s', 'b', gc_test.v('mtrim'))) like '23514:%', 'update to 2001 rejected');
select gc_test.check((select body from public.group_messages where id = gc_test.v('mtrim')) = 'hi', 'body unchanged after rejected updates');
-- A has posted 6 so far

-- ============================ server-filled fields ============================
-- forged author, created_at, edited_at and deleted_at are replaced by the server
with ins as (
  insert into public.group_messages (group_id, author_id, created_at, edited_at, deleted_at, body)
  values (gc_test.id('g_main'), gc_test.id('B'), '2000-01-01', '2000-01-01', '2000-01-01', 'filled') returning id)
insert into gc_test.vars select 'mfill', id from ins;
select gc_test.check((select author_id from public.group_messages where id = gc_test.v('mfill')) = gc_test.id('A'), 'author forced to the caller');
select gc_test.check((select created_at from public.group_messages where id = gc_test.v('mfill')) > now() - interval '1 day', 'client created_at ignored');
select gc_test.check((select edited_at is null and deleted_at is null and body = 'filled' from public.group_messages where id = gc_test.v('mfill')), 'client edited_at / deleted_at ignored');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (id, group_id, body) values (1, %L, %L)', gc_test.id('g_main'), 'x')) like '428C9:%', 'client id rejected (generated always)');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body, deleted_at) values (%L, %L, now())', gc_test.id('g_main'), '')) like '23514:%', 'cannot insert an already deleted message');
-- A has posted 7

-- ============================ RLS ============================
insert into gc_test.vars select 'ma', gc_test.post('g_main', 'A says hi');
select gc_test.check((select count(*) from public.group_messages where group_id = gc_test.id('g_main')) = 8, 'A reads the 8 messages of the group');
select gc_test.act('X');
select gc_test.check((select count(*) from public.group_messages) = 0, 'non-member reads 0 rows');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_main'), 'intruder')) like '42501:%You can only post in your groups', 'non-member cannot post');
select gc_test.check(gc_test.fails($q$insert into public.group_messages (group_id, body) values (gen_random_uuid(), 'x')$q$) like '42501:%', 'unknown group id rejected');
select gc_test.check(gc_test.rows(format('update public.group_messages set body = %L where id = %s', 'hacked', gc_test.v('ma'))) = 0, 'non-member update touches 0 rows');
select gc_test.check(gc_test.fails(format('delete from public.group_messages where id = %s', gc_test.v('ma'))) like '42501:%', 'hard delete not allowed');
select gc_test.check(gc_test.fails(format('select * from public.delete_group_message(%s)', gc_test.v('ma'))) like '42501:%You can only delete your own messages', 'non-member cannot soft-delete');
select gc_test.check(gc_test.fails(format('select * from public.get_group_messages(%L)', gc_test.id('g_main'))) like '42501:%You can only read your groups'' chats', 'non-member cannot page');
select gc_test.check(gc_test.fails(format('select public.mark_group_chat_read(%L)', gc_test.id('g_main'))) like '42501:%You can only use chats of your groups', 'non-member cannot mark read');
select gc_test.check(gc_test.fails(format('select public.set_group_chat_muted(%L, true)', gc_test.id('g_main'))) like '42501:%You can only use chats of your groups', 'non-member cannot mute');
select gc_test.check(gc_test.fails(format('select public.set_group_chat_open(%L, true)', gc_test.id('g_main'))) like '42501:%You can only use chats of your groups', 'non-member cannot open');
select gc_test.act('P');
select gc_test.check((select count(*) from public.group_messages) = 0, 'pending invitee reads 0 rows');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_main'), 'pending')) like '42501:%', 'pending invitee cannot post');
select gc_test.check(gc_test.fails(format('select * from public.get_group_messages(%L)', gc_test.id('g_main'))) like '42501:%', 'pending invitee cannot page');
select gc_test.check(gc_test.fails(format('select public.mark_group_chat_read(%L)', gc_test.id('g_main'))) like '42501:%', 'pending invitee cannot mark read');
select gc_test.check(not exists (select 1 from public.get_group_chat_unread()), 'pending invitee lists no groups');
select gc_test.act_none();
select gc_test.check(gc_test.fails('select * from public.get_group_chat_unread()') like '%You need to be signed in', 'unread needs sign-in');
select gc_test.check(gc_test.fails(format('select * from public.get_group_messages(%L)', gc_test.id('g_main'))) like '%You need to be signed in', 'paging needs sign-in');
select gc_test.check(gc_test.fails(format('select * from public.delete_group_message(%s)', gc_test.v('ma'))) like '%You need to be signed in', 'delete needs sign-in');
select gc_test.check(gc_test.fails(format('select public.mark_group_chat_read(%L)', gc_test.id('g_main'))) like '%You need to be signed in', 'mark read needs sign-in');
select gc_test.check(gc_test.fails(format('select public.set_group_chat_muted(%L, true)', gc_test.id('g_main'))) like '%You need to be signed in', 'mute needs sign-in');
select gc_test.check(gc_test.fails(format('select public.set_group_chat_open(%L, true)', gc_test.id('g_main'))) like '%You need to be signed in', 'open needs sign-in');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_main'), 'x')) like '42501:%', 'token without a user cannot post');
select gc_test.act('B');
select gc_test.check((select count(*) from public.group_messages where group_id = gc_test.id('g_main')) = 8, 'member B reads the messages');
select gc_test.check(gc_test.rows(format('update public.group_messages set body = %L where id = %s', 'hacked', gc_test.v('ma'))) = 0, 'B cannot edit As message');
select gc_test.check(gc_test.fails(format('select * from public.delete_group_message(%s)', gc_test.v('ma'))) like '42501:%You can only delete your own messages', 'B cannot soft-delete As message');
select gc_test.check(gc_test.fails('select * from public.delete_group_message(-5)') like '42501:%You can only delete your own messages', 'unknown id gives the same error');
select gc_test.check((select body from public.group_messages where id = gc_test.v('ma')) = 'A says hi', 'As message unchanged');
select gc_test.check(gc_test.rows('update public.group_messages set body = body') = 0, 'unfiltered update by B touches none of As rows');
-- anon
reset role;
set local role anon;
select gc_test.check(gc_test.fails('select * from public.group_messages') like '42501:%', 'anon cannot read messages');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_main'), 'anon')) like '42501:%', 'anon cannot insert');
select gc_test.check(gc_test.fails('select * from public.group_chat_reads') like '42501:%', 'anon cannot read reads');
select gc_test.check(gc_test.fails('select * from public.group_chat_push_queue') like '42501:%', 'anon cannot read the queue');
select gc_test.check(gc_test.fails('select * from public.get_group_chat_unread()') like '42501:%', 'anon cannot call get_group_chat_unread');
select gc_test.check(gc_test.fails(format('select * from public.get_group_messages(%L)', gc_test.id('g_main'))) like '42501:%', 'anon cannot call get_group_messages');
reset role;

-- ============================ edit and delete (author A) ============================
select gc_test.act('A');
select gc_test.check((select edited_at from public.group_messages where id = gc_test.v('ma')) is null, 'new message not edited');
select gc_test.check(gc_test.rows(format('update public.group_messages set body = %L where id = %s', 'A says hi', gc_test.v('ma'))) = 1, 'A updates own message (same body)');
select gc_test.check((select edited_at from public.group_messages where id = gc_test.v('ma')) is null, 'edited_at unchanged when body unchanged');
select gc_test.check(gc_test.rows(format('update public.group_messages set body = %L where id = %s', '  A says hi  ', gc_test.v('ma'))) = 1, 'A saves the same text with spaces');
select gc_test.check((select edited_at from public.group_messages where id = gc_test.v('ma')) is null, 'edited_at unchanged when the trimmed body is the same');
select gc_test.check(gc_test.rows(format('update public.group_messages set body = %L where id = %s', '  A edited  ', gc_test.v('ma'))) = 1, 'A edits own message');
select gc_test.check((select edited_at is not null and body = 'A edited' from public.group_messages where id = gc_test.v('ma')), 'edited_at set, body trimmed');
select gc_test.check(gc_test.fails(format('update public.group_messages set group_id = %L where id = %s', gc_test.id('g_other'), gc_test.v('ma'))) like '42501:%', 'group_id not updatable (column grant)');
select gc_test.check(gc_test.fails(format('update public.group_messages set author_id = %L where id = %s', gc_test.id('B'), gc_test.v('ma'))) like '42501:%', 'author_id not updatable (column grant)');
select gc_test.check(gc_test.fails(format('update public.group_messages set created_at = %L where id = %s', '2000-01-01', gc_test.v('ma'))) like '42501:%', 'created_at not updatable (column grant)');
select gc_test.check(gc_test.fails(format('update public.group_messages set deleted_at = now() where id = %s', gc_test.v('ma'))) like '42501:%', 'deleted_at not updatable (column grant)');
select gc_test.check(gc_test.fails(format('update public.group_messages set edited_at = null where id = %s', gc_test.v('ma'))) like '42501:%', 'edited_at not updatable (column grant)');
select gc_test.check(gc_test.fails(format('update public.group_messages set id = 1 where id = %s', gc_test.v('ma'))) is not null, 'id not updatable');
select gc_test.check(gc_test.fails(format('delete from public.group_messages where id = %s', gc_test.v('ma'))) like '42501:%', 'author cannot hard-delete either');
-- soft delete: the row stays, body cleared, edited_at kept
insert into gc_test.vars select 'mdel', gc_test.post('g_main', 'to be deleted');
select gc_test.check(gc_test.rows(format('update public.group_messages set body = %L where id = %s', 'to be deleted (edited)', gc_test.v('mdel'))) = 1, 'edit before delete');
reset role;
select gc_test.check((select edited_at is not null from public.group_messages where id = gc_test.v('mdel')), 'edited before delete');
create table gc_test.snap (k text primary key, edited_at timestamptz, ctid_text text);
grant select on gc_test.snap to authenticated;
insert into gc_test.snap select 'mdel', edited_at, ctid::text from public.group_messages where id = gc_test.v('mdel');
select gc_test.act('A');
select gc_test.check((select count(*) from public.delete_group_message(gc_test.v('mdel')) d
  where d.id = gc_test.v('mdel') and d.body = '' and d.deleted_at is not null and d.author_id = gc_test.id('A')) = 1, 'delete_group_message returns the deleted row');
select gc_test.check((select body = '' and deleted_at is not null and group_id = gc_test.id('g_main') from public.group_messages where id = gc_test.v('mdel')), 'row kept, body cleared');
select gc_test.check((select m.edited_at is not distinct from s.edited_at from public.group_messages m, gc_test.snap s where m.id = gc_test.v('mdel') and s.k = 'mdel'), 'edited_at unchanged by delete');
reset role;
update gc_test.snap set ctid_text = (select ctid::text from public.group_messages where id = gc_test.v('mdel')) where k = 'mdel';
select gc_test.act('A');
select gc_test.check((select count(*) from public.delete_group_message(gc_test.v('mdel'))) = 1, 'second delete returns the row (idempotent)');
select gc_test.check((select s.ctid_text from gc_test.snap s where s.k = 'mdel') = (select ctid::text from public.group_messages where id = gc_test.v('mdel')), 'second delete did not touch the row');
select gc_test.check(gc_test.fails(format('update public.group_messages set body = %L where id = %s', 'revive', gc_test.v('mdel'))) like '23514:%This message was deleted', 'editing a deleted message rejected');
select gc_test.check((select body = '' and deleted_at is not null from public.group_messages where id = gc_test.v('mdel')), 'deleted message stays deleted');
select gc_test.check(gc_test.fails(format('update public.group_messages set body = %L where id = %s', '', gc_test.v('mdel'))) like '23514:%', 'empty edit of a deleted message rejected');
-- A has posted 9 so far

-- ============================ leaving the group ============================
select gc_test.act('LV');
insert into gc_test.vars select 'mlv', gc_test.post('g_main', 'LV before leaving');
insert into gc_test.vars select 'mlv2', gc_test.post('g_main', 'LV second');
select gc_test.check((select count(*) from public.group_messages where group_id = gc_test.id('g_main')) = 11, 'LV reads before leaving');
reset role;
delete from public.group_members where group_id = gc_test.id('g_main') and user_id = gc_test.id('LV');
select gc_test.act('LV');
select gc_test.check((select count(*) from public.group_messages) = 0, 'ex-member reads 0 rows (own old message too)');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_main'), 'back?')) like '42501:%', 'ex-member cannot post');
select gc_test.check(gc_test.rows(format('update public.group_messages set body = %L where id = %s', 'edit after leaving', gc_test.v('mlv'))) = 0, 'ex-member cannot edit own old message');
select gc_test.check(gc_test.fails(format('select * from public.delete_group_message(%s)', gc_test.v('mlv'))) like '42501:%You can only delete your own messages', 'ex-member cannot soft-delete own old message');
select gc_test.check(gc_test.fails(format('select * from public.get_group_messages(%L)', gc_test.id('g_main'))) like '42501:%', 'ex-member cannot page');
select gc_test.check(gc_test.fails(format('select public.mark_group_chat_read(%L)', gc_test.id('g_main'))) like '42501:%', 'ex-member cannot mark read');
select gc_test.check(not exists (select 1 from public.get_group_chat_unread() where group_id = gc_test.id('g_main')), 'ex-member sees no unread row for the group');
select gc_test.act('B');
select gc_test.check((select body from public.group_messages where id = gc_test.v('mlv')) = 'LV before leaving', 'others still see the ex-members message');
select gc_test.check((select author_name from public.get_group_messages(gc_test.id('g_main'), null, 100) where id = gc_test.v('mlv')) = 'Gc LV', 'attributed to the ex-member');
reset role;
-- re-invited (pending) still cannot read or post
insert into public.group_members (group_id, user_id, status) values (gc_test.id('g_main'), gc_test.id('LV'), 'pending');
select gc_test.act('LV');
select gc_test.check((select count(*) from public.group_messages) = 0 and gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_main'), 'x')) like '42501:%', 're-invited (pending) cannot read or post');
reset role;

-- ============================ paging ============================
-- 120 messages one second apart, 1 deleted one in between, and 3 oldest ones with the same created_at
select gc_test.seed('g_page', 'B', 'm' || i, now() - interval '2 hours' + i * interval '1 second') from generate_series(1, 120) i order by i;
select gc_test.seed('g_page', 'B', '', now() - interval '2 hours' + interval '60.5 seconds', true);
select gc_test.seed('g_page', 'A', 't1', now() - interval '3 hours');
select gc_test.seed('g_page', 'B', 't2', now() - interval '3 hours');
select gc_test.seed('g_page', 'A', 't3', now() - interval '3 hours');
select gc_test.act('A');
select gc_test.check((select count(*) from public.get_group_messages(gc_test.id('g_page'))) = 50, 'default page is 50');
select gc_test.check((select array_agg(x.id) from (select * from public.get_group_messages(gc_test.id('g_page'))) x)
  = (select array_agg(id order by created_at desc, id desc) from (select id, created_at from public.group_messages where group_id = gc_test.id('g_page') order by created_at desc, id desc limit 50) s),
  'first page is the newest 50, newest first');
select gc_test.check((select body from public.get_group_messages(gc_test.id('g_page'), null, 1)) = 'm120', 'newest message first');
select gc_test.check((select count(*) from public.get_group_messages(gc_test.id('g_page'), null, 0)) = 1, 'limit 0 clamps to 1');
select gc_test.check((select count(*) from public.get_group_messages(gc_test.id('g_page'), null, -7)) = 1, 'negative limit clamps to 1');
select gc_test.check((select count(*) from public.get_group_messages(gc_test.id('g_page'), null, 1000)) = 100, 'limit 1000 clamps to 100');
select gc_test.check((select count(*) from public.get_group_messages(gc_test.id('g_page'), null, null)) = 50, 'null limit gives 50');
select gc_test.check((select count(*) from public.get_group_messages(gc_test.id('g_page'), null, 100) where deleted_at is not null and body = '') = 1, 'deleted messages are listed (body empty)');
select gc_test.check((select author_name from public.get_group_messages(gc_test.id('g_page'), null, 1)) = 'Gc B', 'author_name from the profile');
-- full walk, page size 50 and page size 1 (the oldest three share created_at: ties broken by id)
select gc_test.check(gc_test.walk('g_page', 50) = (select array_agg(id order by created_at desc, id desc) from public.group_messages where group_id = gc_test.id('g_page')), 'walk with pages of 50 equals the full ordering');
select gc_test.check(gc_test.walk('g_page', 1) = (select array_agg(id order by created_at desc, id desc) from public.group_messages where group_id = gc_test.id('g_page')), 'walk one by one equals the full ordering (ties by id)');
select gc_test.check(cardinality(gc_test.walk('g_page', 7)) = 124 and (select count(distinct x) from unnest(gc_test.walk('g_page', 7)) x) = 124, 'walk with pages of 7 visits 124 distinct messages');
-- the cursor is exclusive
select gc_test.check((select count(*) from public.get_group_messages(gc_test.id('g_page'), (select min(id) from public.group_messages where group_id = gc_test.id('g_page') and body = 't2'), 10)) = 1
  and (select body from public.get_group_messages(gc_test.id('g_page'), (select min(id) from public.group_messages where group_id = gc_test.id('g_page') and body = 't2'), 10)) = 't1', 'equal created_at: only the lower id comes after the cursor');
select gc_test.check((select count(*) from public.get_group_messages(gc_test.id('g_page'), (select id from public.group_messages where group_id = gc_test.id('g_page') and body = 't1'), 10)) = 0, 'nothing older than the oldest');
select gc_test.check((select count(*) from public.get_group_messages(gc_test.id('g_page'), (select id from public.group_messages where group_id = gc_test.id('g_page') and body = 'm1'), 10)) = 3, 'three older than m1');
-- another group's id and unknown ids
select gc_test.check((select count(*) from public.get_group_messages(gc_test.id('g_page'), gc_test.v('ma'), 10)) = 0, 'cursor from another group returns no rows');
select gc_test.check((select count(*) from public.get_group_messages(gc_test.id('g_page'), -1, 10)) = 0, 'unknown cursor returns no rows');
select gc_test.act('X');
select gc_test.check(gc_test.fails(format('select * from public.get_group_messages(%L, %s, 10)', gc_test.id('g_page'), gc_test.v('ma'))) like '42501:%', 'non-member with a foreign cursor raises');
reset role;

-- ============================ unread, mark read, mute, open ============================
select gc_test.seed('g_unread', 'B', 'b1', now() - interval '10 minutes');
select gc_test.seed('g_unread', 'B', 'b2', now() - interval '9 minutes');
select gc_test.seed('g_unread', 'B', 'b3', now() - interval '8 minutes');
select gc_test.seed('g_unread', 'A', 'a1', now() - interval '7 minutes');
select gc_test.seed('g_unread', 'B', '', now() - interval '6 minutes', true);
select gc_test.act('A');
select gc_test.check(gc_test.unread('g_unread') = 3, 'never read: counts others non-deleted messages, not own, not deleted');
select gc_test.check((select last_message_at from public.get_group_chat_unread() where group_id = gc_test.id('g_unread')) = now() - interval '7 minutes', 'last_message_at = newest non-deleted message (any author)');
select gc_test.check((select muted from public.get_group_chat_unread() where group_id = gc_test.id('g_unread')) = false, 'not muted by default');
select gc_test.check(not exists (select 1 from public.group_chat_reads where user_id = gc_test.id('A')), 'no reads row before any RPC call');
select gc_test.check(gc_test.unread('g_page') = 100, 'unread is capped at 100 (121 unread messages)');
select gc_test.check(gc_test.unread('g_main') = 2, 'never read g_main: LVs two messages count, own and deleted do not');
select gc_test.check(gc_test.unread('g_cap') = 0 and exists (select 1 from public.get_group_chat_unread() where group_id = gc_test.id('g_cap')), 'groups without messages are listed with 0');
select gc_test.check((select last_message_at from public.get_group_chat_unread() where group_id = gc_test.id('g_cap')) is null, 'empty group: last_message_at null');
select gc_test.check(not exists (select 1 from public.get_group_chat_unread() where group_id in (gc_test.id('g_other'), gc_test.id('g_push'), gc_test.id('g_direct'))), 'groups of others not listed');
select gc_test.check((select count(*) from public.get_group_chat_unread()) = 4, 'one row per accepted group of A');
select gc_test.act('B');
select gc_test.check(gc_test.unread('g_unread') = 1, 'B: only As message counts');
select gc_test.check(gc_test.unread('g_page') = 2, 'B: A wrote t1 and t3 in g_page');
select gc_test.act('A');
-- mark read
insert into gc_test.vars select 'read1', extract(epoch from public.mark_group_chat_read(gc_test.id('g_unread')))::bigint;
select gc_test.check(gc_test.v('read1') = extract(epoch from now())::bigint, 'mark_group_chat_read returns now');
select gc_test.check(gc_test.unread('g_unread') = 0, 'mark read resets the count');
select gc_test.check((select count(*) from public.group_chat_reads) = 1, 'A sees only own reads row');
select gc_test.check((select last_read_at from public.group_chat_reads where group_id = gc_test.id('g_unread')) = now(), 'last_read_at stored');
select gc_test.check(gc_test.unread('g_main') = 2 and gc_test.unread('g_cap') = 0, 'other groups untouched');
reset role;
-- a message that arrives after the read (future-dated so it is newer than now())
select gc_test.seed('g_unread', 'B', 'b4', now() + interval '1 minute');
select gc_test.seed('g_unread', 'B', 'b5', now() + interval '2 minutes');
select gc_test.act('A');
select gc_test.check(gc_test.unread('g_unread') = 2, 'new messages after the read count');
-- soft delete by the author removes it from the count
select gc_test.act('B');
select gc_test.check((select count(*) from public.delete_group_message((select id from public.group_messages where group_id = gc_test.id('g_unread') and body = 'b5'))) = 1, 'B deletes b5');
select gc_test.act('A');
select gc_test.check(gc_test.unread('g_unread') = 1, 'deleted message no longer counts');
-- never moves backwards
reset role;
update public.group_chat_reads set last_read_at = now() + interval '1 hour' where user_id = gc_test.id('A') and group_id = gc_test.id('g_unread');
select gc_test.act('A');
select gc_test.check(public.mark_group_chat_read(gc_test.id('g_unread')) = now() + interval '1 hour', 'mark read never moves backwards');
select gc_test.check(gc_test.unread('g_unread') = 0, 'future read mark hides newer messages');
reset role;
update public.group_chat_reads set last_read_at = now() where user_id = gc_test.id('A') and group_id = gc_test.id('g_unread');
-- cap
select gc_test.seed('g_cap', 'B', 'c' || i, now() - interval '1 hour' + i * interval '1 second') from generate_series(1, 105) i order by i;
select gc_test.act('A');
select gc_test.check(gc_test.unread('g_cap') = 100, '105 unread -> 100');
select gc_test.act('B');
select gc_test.check(gc_test.unread('g_cap') = 0, 'own messages never count (105 own)');
select gc_test.act('A');
select public.mark_group_chat_read(gc_test.id('g_cap'));
select gc_test.check(gc_test.unread('g_cap') = 0, 'cap group read -> 0');
-- mute: unread still counted, toggle stored
select gc_test.check(public.set_group_chat_muted(gc_test.id('g_unread'), true) = true, 'mute returns the stored value');
select gc_test.check((select muted from public.get_group_chat_unread() where group_id = gc_test.id('g_unread')) = true, 'muted state returned by unread');
select gc_test.check((select muted from public.get_group_chat_unread() where group_id = gc_test.id('g_cap')) = false, 'other chats not muted');
reset role;
select gc_test.seed('g_unread', 'B', 'b6', now() + interval '3 minutes');
select gc_test.act('A');
select gc_test.check(gc_test.unread('g_unread') = 2, 'muted chat still counts unread (b4, b6)');
select gc_test.check(public.set_group_chat_muted(gc_test.id('g_unread'), false) = false, 'unmute returns the stored value');
select gc_test.check((select last_read_at is not null from public.group_chat_reads where group_id = gc_test.id('g_unread')), 'mute does not clear last_read_at');
-- muting before ever reading keeps "never read" (counts everything)
select gc_test.act('B');
select gc_test.check(public.set_group_chat_muted(gc_test.id('g_page'), true) = true, 'B mutes g_page');
select gc_test.check((select last_read_at is null from public.group_chat_reads where group_id = gc_test.id('g_page') and user_id = gc_test.id('B')), 'mute row created with last_read_at null');
select gc_test.act('A');
-- chat open
select public.set_group_chat_open(gc_test.id('g_unread'), true);
select gc_test.check((select chat_open_until from public.group_chat_reads where group_id = gc_test.id('g_unread')) = now() + interval '60 seconds', 'open sets chat_open_until to now + 60 s');
select public.set_group_chat_open(gc_test.id('g_unread'), false);
select gc_test.check((select chat_open_until is null from public.group_chat_reads where group_id = gc_test.id('g_unread')), 'close clears chat_open_until');
-- clients cannot write the state tables, only read their own rows
select gc_test.check(gc_test.fails(format('insert into public.group_chat_reads (group_id, user_id) values (%L, %L)', gc_test.id('g_main'), gc_test.id('A'))) like '42501:%', 'client cannot insert reads');
select gc_test.check(gc_test.fails('update public.group_chat_reads set muted = true') like '42501:%', 'client cannot update reads');
select gc_test.check(gc_test.fails('delete from public.group_chat_reads') like '42501:%', 'client cannot delete reads');
select gc_test.check(gc_test.fails('select * from public.group_chat_push_queue') like '42501:%', 'client cannot read the queue');
select gc_test.check(gc_test.fails('insert into public.group_chat_push_queue (recipient_id, group_id, payload) values (gen_random_uuid(), gen_random_uuid(), ''{}'')') like '42501:%', 'client cannot write the queue');
select gc_test.act('B');
select gc_test.check(not exists (select 1 from public.group_chat_reads where user_id = gc_test.id('A')), 'B cannot see As reads rows');
reset role;

-- ============================ rate limit ============================
select gc_test.act('R1');
do $do$
begin
  for i in 1..20 loop
    insert into public.group_messages (group_id, body) values (gc_test.id('g_rate1'), 'r1 #' || i);
  end loop;
end
$do$;
select gc_test.check((select count(*) from public.group_messages where author_id = gc_test.id('R1')) = 20, '20 messages in a minute are accepted');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_rate1'), 'r1 #21')) like 'GC429:%You''re sending messages too fast', 'the 21st fails with GC429');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_rate1'), 'r1 #22')) like 'GC429:%', 'and the 22nd');
select gc_test.check((select count(*) from public.group_messages where author_id = gc_test.id('R1')) = 20, 'rejected messages are not stored');
select gc_test.act('S');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_rate1'), 'S is fine')) is null, 'another user is unaffected');
-- across groups, soft-deleted messages count
select gc_test.act('R2');
do $do$
begin
  for i in 1..10 loop
    insert into public.group_messages (group_id, body) values (gc_test.id('g_rate2'), 'r2 a #' || i);
    insert into public.group_messages (group_id, body) values (gc_test.id('g_rate3'), 'r2 b #' || i);
  end loop;
end
$do$;
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_rate3'), 'one too many')) like 'GC429:%', 'limit counts across groups');
select gc_test.check((select count(*) from public.delete_group_message((select min(id) from public.group_messages where author_id = gc_test.id('R2')))) = 1, 'R2 soft-deletes one message');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_rate2'), 'still too many')) like 'GC429:%', 'soft-deleted messages still count');
-- rolling window: rows older than 60 s do not count, rows inside it do
reset role;
select gc_test.seed('g_rate1', 'T1', 'old ' || i, now() - interval '61 seconds') from generate_series(1, 20) i;
select gc_test.seed('g_rate1', 'T2', 'recent ' || i, now() - interval '59 seconds') from generate_series(1, 20) i;
select gc_test.act('T1');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_rate1'), 'after the window')) is null, '20 messages older than 60 s do not count');
select gc_test.act('T2');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_rate1'), 'inside the window')) like 'GC429:%', '20 messages 59 s old still count');
-- validation errors take no rate-limit slot and do not store anything
select gc_test.act('S');
select gc_test.check(gc_test.fails(format('insert into public.group_messages (group_id, body) values (%L, %L)', gc_test.id('g_rate1'), '')) like '23514:%', 'empty still reported as 23514 below the limit');
reset role;

-- ============================ push queue ============================
-- C mutes, D has the chat open, E had it open but it expired, F's account is deleted, P is pending
select gc_test.act('C');
select public.set_group_chat_muted(gc_test.id('g_push'), true);
select gc_test.act('D');
select public.set_group_chat_open(gc_test.id('g_push'), true);
select gc_test.act('E');
select public.set_group_chat_open(gc_test.id('g_push'), true);
reset role;
update public.group_chat_reads set chat_open_until = now() - interval '1 second' where user_id = gc_test.id('E') and group_id = gc_test.id('g_push');
update auth.users set deleted_at = now() where id = gc_test.id('F');
select gc_test.act('W');
insert into gc_test.vars select 'p1', gc_test.post('g_push', 'hello push');
reset role;
select gc_test.check((select count(*) from public.group_chat_push_queue where group_id = gc_test.id('g_push')) = 2, 'queued for exactly two recipients');
select gc_test.check((select array_agg(recipient_id order by recipient_id) from public.group_chat_push_queue where group_id = gc_test.id('g_push'))
  = (select array_agg(v order by v) from gc_test.ids where k in ('B', 'E')), 'recipients are B and E (not author, muted, open, deleted, pending)');
select gc_test.check((select message_count = 1 and first_message_id = gc_test.v('p1') and last_message_id = gc_test.v('p1') from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_push')), 'first row counters');
select gc_test.check((select payload ? 'kind' and (select count(*) from jsonb_object_keys(payload)) = 9 from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_push')), 'payload has the nine keys');
select gc_test.check((select payload ->> 'kind' = 'chat_message' and payload ->> 'group_id' = gc_test.id('g_push')::text
  and payload ->> 'group_name' = $n$GC Push %s %I 'q'$n$ and jsonb_typeof(payload -> 'is_direct') = 'boolean' and (payload -> 'is_direct') = 'false'::jsonb
  and payload ->> 'sender' = $n$Gc W %s %I '"$n$ and payload ->> 'sender_id' = gc_test.id('W')::text
  and jsonb_typeof(payload -> 'message_id') = 'number' and (payload ->> 'message_id')::bigint = gc_test.v('p1')
  and payload ->> 'preview' = 'hello push' and jsonb_typeof(payload -> 'count') = 'number' and (payload ->> 'count')::int = 1
  from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_push')), 'payload values (hostile names kept verbatim)');
-- a burst collapses into one row per recipient
select gc_test.act('W');
select gc_test.post('g_push', 'burst 2');
select gc_test.post('g_push', 'burst 3');
select gc_test.post('g_push', $b$%s %I '); drop table x; --$b$);
insert into gc_test.vars select 'p5', gc_test.post('g_push', E'multi\n\n  line   ' || repeat('y', 100));
reset role;
select gc_test.check((select count(*) from public.group_chat_push_queue where group_id = gc_test.id('g_push')) = 2, 'a burst keeps one row per recipient');
select gc_test.check((select message_count = 5 and first_message_id = gc_test.v('p1') and last_message_id = gc_test.v('p5') from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_push')), 'burst counters: count 5, first p1, last p5');
select gc_test.check((select (payload ->> 'count')::int = 5 and jsonb_typeof(payload -> 'count') = 'number' and (payload ->> 'message_id')::bigint = gc_test.v('p5')
  and payload ->> 'preview' = 'multi line ' || repeat('y', 69) || chr(8230) from public.group_chat_push_queue where recipient_id = gc_test.id('E') and group_id = gc_test.id('g_push')), 'payload follows the latest message: count, id, collapsed 80-char preview + ellipsis');
select gc_test.check((select payload ->> 'preview' from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_push')) like '%' || chr(8230), 'preview ends in the ellipsis character');
select gc_test.check((select payload ->> 'preview' from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_push')) = (select payload ->> 'preview' from public.group_chat_push_queue where recipient_id = gc_test.id('E') and group_id = gc_test.id('g_push')), 'same preview for both recipients');
select gc_test.check(char_length((select payload ->> 'preview' from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_push'))) = 81, 'preview is 81 characters');
select gc_test.check(not exists (select 1 from public.group_chat_push_queue where group_id = gc_test.id('g_push') and recipient_id in (gc_test.id('W'), gc_test.id('C'), gc_test.id('D'), gc_test.id('F'), gc_test.id('P'))), 'author, muted, open, deleted, pending never queued');
select gc_test.check(to_regclass('public.x') is null, 'hostile text was not executed');
-- D closes the chat, C unmutes: both are queued from the next message on
select gc_test.act('D');
select public.set_group_chat_open(gc_test.id('g_push'), false);
select gc_test.act('C');
select public.set_group_chat_muted(gc_test.id('g_push'), false);
select gc_test.act('W');
insert into gc_test.vars select 'p6', gc_test.post('g_push', 'after close');
reset role;
select gc_test.check((select count(*) from public.group_chat_push_queue where group_id = gc_test.id('g_push')) = 4, 'C and D are queued now');
select gc_test.check((select message_count = 1 and first_message_id = gc_test.v('p6') from public.group_chat_push_queue where recipient_id = gc_test.id('D') and group_id = gc_test.id('g_push'))
  and (select message_count = 6 from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_push')), 'counters: new rows start at 1, B at 6');
-- reading removes only the reader's push
select gc_test.act('B');
select public.mark_group_chat_read(gc_test.id('g_push'));
reset role;
select gc_test.check(not exists (select 1 from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_push'))
  and (select count(*) from public.group_chat_push_queue where group_id = gc_test.id('g_push')) = 3, 'mark read deletes only the readers push');
-- soft-deleting the only queued message removes the push; with more messages queued it stays
select gc_test.act('W');
insert into gc_test.vars select 'p7', gc_test.post('g_push', 'only one for B');
reset role;
select gc_test.check((select message_count = 1 and last_message_id = gc_test.v('p7') from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_push')), 'B queued again with count 1');
select gc_test.act('W');
select public.delete_group_message(gc_test.v('p7'));
reset role;
select gc_test.check(not exists (select 1 from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_push')), 'soft-deleting the only queued message removes the push');
select gc_test.check((select message_count = 2 and last_message_id = gc_test.v('p7') from public.group_chat_push_queue where recipient_id = gc_test.id('D') and group_id = gc_test.id('g_push')), 'D has p6 and p7 queued (count 2)');
select gc_test.act('W');
insert into gc_test.vars select 'p8', gc_test.post('g_push', 'second');
insert into gc_test.vars select 'p9', gc_test.post('g_push', 'third');
select public.delete_group_message(gc_test.v('p9'));
reset role;
select gc_test.check((select message_count = 2 and last_message_id = gc_test.v('p9') from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_push')), 'with two queued messages the push stays after deleting one');
-- a queue failure never blocks the message
create function gc_test.boom() returns trigger language plpgsql as $$ begin raise exception 'boom'; end $$;
create trigger gc_test_boom before insert on public.group_chat_push_queue for each row execute function gc_test.boom();
delete from public.group_chat_push_queue where group_id = gc_test.id('g_push');
select gc_test.act('W');
insert into gc_test.vars select 'p10', gc_test.post('g_push', 'survives a broken queue');
reset role;
select gc_test.check(exists (select 1 from public.group_messages where id = gc_test.v('p10') and body = 'survives a broken queue'), 'message saved although queueing failed');
select gc_test.check(not exists (select 1 from public.group_chat_push_queue where group_id = gc_test.id('g_push')), 'nothing queued when the queue failed');
drop trigger gc_test_boom on public.group_chat_push_queue;
-- ON CONFLICT path failing (a broken update trigger) never blocks either
create trigger gc_test_boom before update on public.group_chat_push_queue for each row execute function gc_test.boom();
select gc_test.act('W');
select gc_test.post('g_push', 'queue row 1');
select gc_test.post('g_push', 'queue row 2 (conflict path breaks)');
reset role;
select gc_test.check((select count(*) from public.group_messages where group_id = gc_test.id('g_push') and body like 'queue row%') = 2, 'both messages saved although the conflict update failed');
drop trigger gc_test_boom on public.group_chat_push_queue;
-- direct groups work the same and are flagged
select gc_test.act('DA');
insert into gc_test.vars select 'pd', gc_test.post('g_direct', 'hi friend');
reset role;
select gc_test.check((select payload -> 'is_direct' = 'true'::jsonb and payload ->> 'group_name' = 'Direct' from public.group_chat_push_queue where recipient_id = gc_test.id('DB') and group_id = gc_test.id('g_direct')), 'direct group push is flagged is_direct');
select gc_test.act('DB');
select gc_test.check((select body from public.get_group_messages(gc_test.id('g_direct'))) = 'hi friend', 'the other side of a direct group reads the chat');
select gc_test.check(public.set_group_chat_muted(gc_test.id('g_direct'), true), 'and can mute it');
reset role;
-- no notification rows from chat
select gc_test.check(not exists (select 1 from public.notifications where group_id in (select v from gc_test.ids where k like 'g\_%')
  or user_id in (select v from gc_test.ids where k not like 'g\_%')), 'chat messages never create notification rows');

-- ============================ cascades and deleted accounts ============================
-- delete_group removes messages, reads and queued pushes
select gc_test.act('OW');
select gc_test.post('g_cascade', 'owner note');
select gc_test.act('B');
select public.set_group_chat_muted(gc_test.id('g_cascade'), true);
reset role;
select gc_test.check(exists (select 1 from public.group_messages where group_id = gc_test.id('g_cascade'))
  and exists (select 1 from public.group_chat_reads where group_id = gc_test.id('g_cascade'))
  and exists (select 1 from public.group_chat_push_queue where group_id = gc_test.id('g_cascade')), 'cascade group has a message, a reads row, a queued push');
select gc_test.act('OW');
select public.delete_group(gc_test.id('g_cascade'));
reset role;
select gc_test.check(not exists (select 1 from public.group_messages where group_id = gc_test.id('g_cascade'))
  and not exists (select 1 from public.group_chat_reads where group_id = gc_test.id('g_cascade'))
  and not exists (select 1 from public.group_chat_push_queue where group_id = gc_test.id('g_cascade')), 'delete_group cascades to messages, reads and queue');
-- an account that is the last one in a group: delete_my_account removes the group and its chat
select gc_test.act('Y');
select gc_test.post('g_solo', 'note to self');
select public.mark_group_chat_read(gc_test.id('g_solo'));
select gc_test.check(public.delete_my_account('y-gc-' || substr(gc_test.id('Y')::text, 1, 8) || '@example.invalid') = 'deleted', 'Y deletes the account');
reset role;
select gc_test.check(not exists (select 1 from public.groups where id = gc_test.id('g_solo'))
  and not exists (select 1 from public.group_messages where group_id = gc_test.id('g_solo'))
  and not exists (select 1 from public.group_chat_reads where group_id = gc_test.id('g_solo')), 'empty group removed with its chat');
-- an account in a group with other members: messages stay, shown as "Deleted user"
select gc_test.act('Z');
insert into gc_test.vars select 'mz', gc_test.post('g_main', 'from Z before leaving');
select gc_test.check(public.delete_my_account('z-gc-' || substr(gc_test.id('Z')::text, 1, 8) || '@example.invalid') = 'deleted', 'Z deletes the account');
reset role;
select gc_test.check(exists (select 1 from public.group_messages where id = gc_test.v('mz') and body = 'from Z before leaving'), 'message of a deleted account stays');
select gc_test.act('A');
select gc_test.check((select author_name from public.get_group_messages(gc_test.id('g_main'), null, 100) where id = gc_test.v('mz')) = 'Deleted user', 'author_name is Deleted user');
select gc_test.check((select count(*) from public.get_group_messages(gc_test.id('g_main'), null, 100)) = 11 + 1, 'paging drops no rows for a deleted author (12 messages)');
reset role;
delete from public.group_chat_push_queue where recipient_id = gc_test.id('Z');
select gc_test.act('A');
insert into gc_test.vars select 'maz', gc_test.post('g_main', 'after Z is gone');
reset role;
select gc_test.check(not exists (select 1 from public.group_chat_push_queue where recipient_id = gc_test.id('Z')), 'deleted account not queued');
select gc_test.check(exists (select 1 from public.group_chat_push_queue where recipient_id = gc_test.id('B') and group_id = gc_test.id('g_main')), 'other members still queued');

-- ============================ EXPLAIN: the paging and unread queries use the index ============================
create table gc_test.plans (k text primary key, plan text);
grant select, insert on gc_test.plans to authenticated;
create function gc_test.plan(p_k text, q text) returns text language plpgsql as $$
declare r record; t text := '';
begin
  set local enable_seqscan = off;
  set local enable_bitmapscan = off;
  for r in execute 'explain ' || q loop t := t || r."QUERY PLAN" || E'\n'; end loop;
  set local enable_seqscan = on;
  set local enable_bitmapscan = on;
  insert into gc_test.plans values (p_k, t);
  return t;
end $$;
grant execute on function gc_test.plan(text, text) to authenticated;
select gc_test.act('A');
select gc_test.plan('page', format('select id, body from public.group_messages where group_id = %L order by created_at desc, id desc limit 50', gc_test.id('g_page')));
select gc_test.check((select plan from gc_test.plans where k = 'page') like '%idx_group_messages_group_created%' and (select plan from gc_test.plans where k = 'page') not like '%Sort%', 'first page uses the (group_id, created_at desc, id desc) index without a sort');
select gc_test.plan('keyset', format('select id, body from public.group_messages where group_id = %L and (created_at, id) < (now(), 1000000) order by created_at desc, id desc limit 50', gc_test.id('g_page')));
select gc_test.check((select plan from gc_test.plans where k = 'keyset') like '%idx_group_messages_group_created%' and (select plan from gc_test.plans where k = 'keyset') not like '%Sort%', 'keyset page uses the index without a sort');
select gc_test.plan('unread', format('select 1 from public.group_messages m where m.group_id = %L and m.created_at > ''-infinity''::timestamptz and m.author_id <> %L and m.deleted_at is null order by m.created_at desc, m.id desc limit 100', gc_test.id('g_page'), gc_test.id('A')));
select gc_test.check((select plan from gc_test.plans where k = 'unread') like '%idx_group_messages_group_created%' and (select plan from gc_test.plans where k = 'unread') not like '%Sort%', 'unread count uses the index without a sort');
select gc_test.check(gc_test.plan('rate', format('select count(*) from public.group_messages where author_id = %L and created_at > now() - interval ''60 seconds''', gc_test.id('A')))
  like '%idx_group_messages_author_created%', 'rate limit count uses the (author_id, created_at) index');
reset role;

select 'ALL GROUP CHAT TESTS PASSED' as result;
rollback;
