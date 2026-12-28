-- Tests for migrations/20261208120000_expense_comments.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261208120000_expense_comments.sql' \
--     supabase/tests/expense_comments_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1

begin;

-- >>> MIGRATION <<<

create schema ec_test;
create table ec_test.ids (k text primary key, v uuid);
insert into ec_test.ids values ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('C', gen_random_uuid()),
  ('D', gen_random_uuid()), ('E', gen_random_uuid()), ('P', gen_random_uuid()), ('X', gen_random_uuid()),
  ('G', gen_random_uuid()), ('H', gen_random_uuid());
create table ec_test.vars (k text primary key, v bigint);
create function ec_test.id(p text) returns uuid language sql stable as $$ select v from ec_test.ids where k = p $$;
create function ec_test.v(p text) returns bigint language sql stable as $$ select v from ec_test.vars where k = p $$;
create function ec_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'EXPENSE COMMENTS TEST FAILED: %', what; end if; end $$;
-- Runs a statement as the current role; returns null on success, else 'SQLSTATE: message'.
create function ec_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlstate || ': ' || sqlerrm; end $$;
-- Rows affected by a statement run as the current role.
create function ec_test.rows(q text) returns int language plpgsql as $$
declare n int; begin execute q; get diagnostics n = row_count; return n; end $$;
-- Become a test user (signed in, role authenticated).
create function ec_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', ec_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', ec_test.id(p)::text, true);
  set local role authenticated;
end $$;
create function ec_test.post(p_expense bigint, p_body text) returns bigint language plpgsql as $$
declare v bigint;
begin insert into public.expense_comments (expense_id, body) values (p_expense, p_body) returning id into v; return v; end $$;
create function ec_test.cn(p_user text, p_comment bigint) returns int language sql stable as $$
  select count(*)::int from public.notifications
  where user_id = ec_test.id(p_user) and kind = 'comment' and (params ->> 'comment_id')::bigint = p_comment $$;
grant usage on schema ec_test to authenticated, anon;
grant select, insert on all tables in schema ec_test to authenticated, anon;
grant execute on all functions in schema ec_test to authenticated, anon;

insert into auth.users (id, email)
  select v, lower(k) || '-ec-' || substr(v::text, 1, 8) || '@example.invalid' from ec_test.ids where k not in ('G', 'H');
insert into public.profiles (id, full_name) select v, 'Ec ' || k from ec_test.ids where k not in ('G', 'H');
insert into public.groups (id, name, created_by) values
  (ec_test.id('G'), 'EC Group G', ec_test.id('A')), (ec_test.id('H'), 'EC Group H', ec_test.id('X'));
insert into public.group_members (group_id, user_id, status)
  select ec_test.id('G'), v, 'accepted' from ec_test.ids where k in ('A', 'B', 'C', 'D', 'E');
insert into public.group_members (group_id, user_id, status) values
  (ec_test.id('G'), ec_test.id('P'), 'pending'), (ec_test.id('H'), ec_test.id('X'), 'accepted');

-- Expenses through the real RPCs.
select ec_test.act('A');
insert into ec_test.vars select 'e1', (public.create_expense_with_splits(
  jsonb_build_object('group_id', ec_test.id('G'), 'paid_by', ec_test.id('A'), 'description', 'Ec Dinner',
                     'amount', 30, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', ec_test.id('B'), 'amount_owed', 10),
                    jsonb_build_object('user_id', ec_test.id('C'), 'amount_owed', 10),
                    jsonb_build_object('user_id', ec_test.id('D'), 'amount_owed', 0),
                    jsonb_build_object('user_id', ec_test.id('E'), 'amount_owed', 10))) ->> 'id')::bigint;
insert into ec_test.vars select 'e2', (public.create_expense_with_splits(
  jsonb_build_object('group_id', ec_test.id('G'), 'paid_by', ec_test.id('A'), 'description', 'Ec Taxi',
                     'amount', 10, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', ec_test.id('B'), 'amount_owed', 10))) ->> 'id')::bigint;
select ec_test.act('X');
insert into ec_test.vars select 'eh', (public.create_expense_with_splits(
  jsonb_build_object('group_id', ec_test.id('H'), 'paid_by', ec_test.id('X'), 'description', 'Ec Solo',
                     'amount', 5, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', ec_test.id('X'), 'amount_owed', 5))) ->> 'id')::bigint;
reset role;
select ec_test.check(ec_test.v('e1') is not null and ec_test.v('e2') is not null and ec_test.v('eh') is not null, 'expenses created');
-- Drop the expense notifications so only comment notifications are counted below.
delete from public.notifications where user_id in (select v from ec_test.ids);

-- ============================ structure ============================
select ec_test.check((select relrowsecurity from pg_class where oid = 'public.expense_comments'::regclass), 'RLS enabled');
select ec_test.check(exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime'
  and schemaname = 'public' and tablename = 'expense_comments'), 'table in realtime publication');
select ec_test.check((select count(*) from information_schema.columns where table_schema = 'public'
  and table_name = 'notifications' and column_name in ('kind', 'params')) = 2, 'notifications has kind and params');
select ec_test.check(exists (select 1 from pg_constraint where conname = 'expense_comments_author_id_fkey'), 'author FK name');
select ec_test.check(not has_function_privilege('authenticated', 'public.expense_comments_before_write()', 'execute')
  and not has_function_privilege('anon', 'public.notify_expense_comment()', 'execute')
  and not has_function_privilege('authenticated', 'public.cleanup_expense_comment_notifications()', 'execute'),
  'trigger functions not executable by clients');

-- ============================ validation ============================
select ec_test.act('A');
select ec_test.check(ec_test.fails($q$insert into public.expense_comments (expense_id, body) values (ec_test.v('e1'), '')$q$) like '23514:%', 'empty rejected');
select ec_test.check(ec_test.fails($q$insert into public.expense_comments (expense_id, body) values (ec_test.v('e1'), E'   \n\t ')$q$) like '23514:%', 'whitespace-only rejected');
select ec_test.check(ec_test.fails($q$insert into public.expense_comments (expense_id, body) values (ec_test.v('e1'), repeat('a', 1001))$q$) like '23514:%Comments can be at most 1000 characters', '1001 chars rejected');
select ec_test.check(ec_test.fails($q$insert into public.expense_comments (expense_id, body) values (ec_test.v('e1'), repeat('a', 1001))$q$) is not null, '1001 rejected (again)');
select ec_test.check(ec_test.fails($q$insert into public.expense_comments (expense_id, body) values (ec_test.v('e1'), E'  \n ')$q$) like '%A comment can''t be empty', 'empty message text');
insert into ec_test.vars select 'c1000', ec_test.post(ec_test.v('e1'), repeat('a', 1000));
insert into ec_test.vars select 'ctrim', ec_test.post(ec_test.v('e1'), '  hi  ');
insert into ec_test.vars select 'cnl', ec_test.post(ec_test.v('e1'), E'line one\n\nline two');
select ec_test.check((select char_length(body) from public.expense_comments where id = ec_test.v('c1000')) = 1000, '1000 chars accepted');
select ec_test.check((select body from public.expense_comments where id = ec_test.v('ctrim')) = 'hi', 'body trimmed');
select ec_test.check((select body from public.expense_comments where id = ec_test.v('cnl')) = E'line one\n\nline two', 'inner newlines kept');
-- (the three comments above notified B, C, E; clear them so later counts are exact)
reset role;
delete from public.notifications where user_id in (select v from ec_test.ids);
select ec_test.act('A');
select ec_test.check(ec_test.fails(format($q$update public.expense_comments set body = E' \n\t ' where id = %s$q$, ec_test.v('ctrim'))) like '23514:%', 'update to whitespace rejected');
select ec_test.check(ec_test.fails(format($q$update public.expense_comments set body = repeat('b', 1001) where id = %s$q$, ec_test.v('ctrim'))) like '23514:%', 'update to 1001 rejected');
select ec_test.check((select body from public.expense_comments where id = ec_test.v('ctrim')) = 'hi', 'body unchanged after rejected updates');

-- ============================ server-filled fields ============================
-- wrong group_id from the client is corrected, created_at / edited_at ignored
with ins as (
  insert into public.expense_comments (expense_id, group_id, created_at, edited_at, body)
  values (ec_test.v('e1'), ec_test.id('H'), '2000-01-01', '2000-01-01', 'filled') returning id)
insert into ec_test.vars select 'cfill', id from ins;
select ec_test.check((select group_id from public.expense_comments where id = ec_test.v('cfill')) = ec_test.id('G'), 'group_id taken from the expense');
select ec_test.check((select created_at from public.expense_comments where id = ec_test.v('cfill')) > now() - interval '1 day', 'client created_at ignored');
select ec_test.check((select edited_at from public.expense_comments where id = ec_test.v('cfill')) is null, 'client edited_at ignored');
select ec_test.check((select author_id from public.expense_comments where id = ec_test.v('cfill')) = ec_test.id('A'), 'author defaults to the caller');
select ec_test.check(ec_test.fails(format($q$insert into public.expense_comments (expense_id, author_id, body) values (%s, %L, 'forged')$q$,
  ec_test.v('e1'), ec_test.id('B'))) is not null, 'cannot post as someone else');

-- ============================ RLS ============================
insert into ec_test.vars select 'ca', ec_test.post(ec_test.v('e1'), 'A says hi');
select ec_test.act('X');
select ec_test.check((select count(*) from public.expense_comments where group_id = ec_test.id('G')) = 0, 'non-member reads 0 rows');
select ec_test.check(ec_test.fails(format($q$insert into public.expense_comments (expense_id, body) values (%s, 'intruder')$q$, ec_test.v('e1'))) like '42501:%only comment on expenses in your groups', 'non-member cannot post on a group expense');
select ec_test.check(ec_test.fails($q$insert into public.expense_comments (expense_id, body) values (-1, 'ghost')$q$) like '42501:%only comment on expenses in your groups', 'missing expense gives the same message');
select ec_test.check(ec_test.fails(format($q$insert into public.expense_comments (expense_id, group_id, body) values (%s, %L, 'sneaky')$q$, ec_test.v('e1'), ec_test.id('H'))) is not null, 'non-member cannot post by claiming own group');
select ec_test.check(ec_test.rows(format($q$update public.expense_comments set body = 'hacked' where id = %s$q$, ec_test.v('ca'))) = 0, 'non-member update touches 0 rows');
select ec_test.check(ec_test.rows(format($q$delete from public.expense_comments where id = %s$q$, ec_test.v('ca'))) = 0, 'non-member delete touches 0 rows');
select ec_test.act('P');
select ec_test.check((select count(*) from public.expense_comments) = 0, 'pending member reads 0 rows');
select ec_test.check(ec_test.fails(format($q$insert into public.expense_comments (expense_id, body) values (%s, 'pending')$q$, ec_test.v('e1'))) like '42501:%', 'pending member cannot post');
select ec_test.act('B');
select ec_test.check((select count(*) from public.expense_comments where expense_id = ec_test.v('e1')) = 5, 'member B reads the 5 comments');
select ec_test.check(ec_test.rows(format($q$update public.expense_comments set body = 'hacked' where id = %s$q$, ec_test.v('ca'))) = 0, 'B cannot update As comment');
select ec_test.check(ec_test.rows(format($q$delete from public.expense_comments where id = %s$q$, ec_test.v('ca'))) = 0, 'B cannot delete As comment');
select ec_test.check((select body from public.expense_comments where id = ec_test.v('ca')) = 'A says hi', 'As comment unchanged');
select ec_test.act('A');
select ec_test.check((select edited_at from public.expense_comments where id = ec_test.v('ca')) is null, 'new comment not edited');
select ec_test.check(ec_test.rows(format($q$update public.expense_comments set body = 'A says hi' where id = %s$q$, ec_test.v('ca'))) = 1, 'A updates own comment (same body)');
select ec_test.check((select edited_at from public.expense_comments where id = ec_test.v('ca')) is null, 'edited_at unchanged when body unchanged');
select ec_test.check(ec_test.rows(format($q$update public.expense_comments set body = '  A edited  ' where id = %s$q$, ec_test.v('ca'))) = 1, 'A edits own comment');
select ec_test.check((select edited_at from public.expense_comments where id = ec_test.v('ca')) is not null, 'edited_at set on change');
select ec_test.check((select body from public.expense_comments where id = ec_test.v('ca')) = 'A edited', 'edited body trimmed');
select ec_test.check(ec_test.fails(format($q$update public.expense_comments set expense_id = %s where id = %s$q$, ec_test.v('e2'), ec_test.v('ca'))) like '42501:%', 'expense_id not updatable (column grant)');
select ec_test.check(ec_test.fails(format($q$update public.expense_comments set author_id = %L where id = %s$q$, ec_test.id('B'), ec_test.v('ca'))) like '42501:%', 'author_id not updatable (column grant)');
select ec_test.check(ec_test.fails(format($q$update public.expense_comments set created_at = '2000-01-01' where id = %s$q$, ec_test.v('ca'))) like '42501:%', 'created_at not updatable (column grant)');
select ec_test.check((select expense_id from public.expense_comments where id = ec_test.v('ca')) = ec_test.v('e1'), 'expense_id unchanged');
select ec_test.act('X');
reset role;
set local role anon;
select ec_test.check(ec_test.fails('select * from public.expense_comments') like '42501:%', 'anon cannot read');
select ec_test.check(ec_test.fails($q$insert into public.expense_comments (expense_id, body) values (1, 'anon')$q$) like '42501:%', 'anon cannot insert');
reset role;

-- ============================ notifications ============================
delete from public.notifications where user_id in (select v from ec_test.ids);
select ec_test.act('A');
insert into ec_test.vars select 'n1', ec_test.post(ec_test.v('e1'), 'hello');
reset role;
select ec_test.check(ec_test.cn('B', ec_test.v('n1')) = 1 and ec_test.cn('C', ec_test.v('n1')) = 1 and ec_test.cn('E', ec_test.v('n1')) = 1, 'B, C and E notified once');
select ec_test.check(ec_test.cn('A', ec_test.v('n1')) = 0, 'author not notified');
select ec_test.check(ec_test.cn('D', ec_test.v('n1')) = 0, 'zero-share member not notified');
select ec_test.check(ec_test.cn('X', ec_test.v('n1')) = 0 and ec_test.cn('P', ec_test.v('n1')) = 0, 'outsiders not notified');
select ec_test.check((select count(*) from public.notifications where kind = 'comment' and user_id in (select v from ec_test.ids)) = 3, 'exactly three comment notifications');
select ec_test.check(exists (select 1 from public.notifications where user_id = ec_test.id('B') and type = 'comment' and kind = 'comment'
  and group_id = ec_test.id('G') and sender_id = ec_test.id('A')), 'type, kind, group, sender');
select ec_test.check((select message from public.notifications where user_id = ec_test.id('B') and (params ->> 'comment_id')::bigint = ec_test.v('n1'))
  = 'Ec A commented on "Ec Dinner": hello', 'English message');
select ec_test.check((select params ?& array['sender', 'sender_id', 'expense_id', 'comment_id', 'description', 'group_id', 'group_name', 'preview']
  from public.notifications where user_id = ec_test.id('B') and (params ->> 'comment_id')::bigint = ec_test.v('n1')), 'params keys present');
select ec_test.check((select params ->> 'sender' = 'Ec A' and params ->> 'sender_id' = ec_test.id('A')::text
  and jsonb_typeof(params -> 'expense_id') = 'number' and (params ->> 'expense_id')::bigint = ec_test.v('e1')
  and jsonb_typeof(params -> 'comment_id') = 'number' and params ->> 'description' = 'Ec Dinner'
  and params ->> 'group_id' = ec_test.id('G')::text and params ->> 'group_name' = 'EC Group G' and params ->> 'preview' = 'hello'
  from public.notifications where user_id = ec_test.id('B') and (params ->> 'comment_id')::bigint = ec_test.v('n1')), 'params values');
-- the payer is notified when someone else comments; the author is not
select ec_test.act('B');
insert into ec_test.vars select 'n2', ec_test.post(ec_test.v('e1'), E'multi\n\n  line   ' || repeat('y', 100));
reset role;
select ec_test.check(ec_test.cn('A', ec_test.v('n2')) = 1 and ec_test.cn('C', ec_test.v('n2')) = 1 and ec_test.cn('E', ec_test.v('n2')) = 1, 'payer and other sharers notified');
select ec_test.check(ec_test.cn('B', ec_test.v('n2')) = 0 and ec_test.cn('D', ec_test.v('n2')) = 0, 'author and zero-share not notified');
select ec_test.check((select params ->> 'preview' from public.notifications where user_id = ec_test.id('A') and (params ->> 'comment_id')::bigint = ec_test.v('n2'))
  = 'multi line ' || repeat('y', 69) || chr(8230), 'preview collapses whitespace, 80 chars + ellipsis');
select ec_test.check((select char_length(params ->> 'preview') from public.notifications where user_id = ec_test.id('A') and (params ->> 'comment_id')::bigint = ec_test.v('n2')) = 81, 'preview length 81');
-- long body, plain
select ec_test.act('A');
insert into ec_test.vars select 'n3', ec_test.post(ec_test.v('e1'), repeat('z', 100));
reset role;
select ec_test.check((select params ->> 'preview' from public.notifications where user_id = ec_test.id('B') and (params ->> 'comment_id')::bigint = ec_test.v('n3'))
  = repeat('z', 80) || chr(8230), 'long preview is 80 chars plus ellipsis');
select ec_test.check((select message from public.notifications where user_id = ec_test.id('B') and (params ->> 'comment_id')::bigint = ec_test.v('n3'))
  = 'Ec A commented on "Ec Dinner": ' || repeat('z', 80) || chr(8230), 'message uses the preview');
-- exactly 80 chars is not cut
select ec_test.act('A');
insert into ec_test.vars select 'n80', ec_test.post(ec_test.v('e1'), repeat('w', 80));
reset role;
select ec_test.check((select params ->> 'preview' from public.notifications where user_id = ec_test.id('B') and (params ->> 'comment_id')::bigint = ec_test.v('n80'))
  = repeat('w', 80), '80 chars not cut');
-- editing does not notify
select ec_test.act('A');
update public.expense_comments set body = 'hello edited' where id = ec_test.v('n1');
reset role;
select ec_test.check((select count(*) from public.notifications where kind = 'comment' and (params ->> 'comment_id')::bigint = ec_test.v('n1')) = 3, 'edit does not notify');
-- deleting a comment removes its notifications (and only its own)
select ec_test.act('A');
delete from public.expense_comments where id = ec_test.v('n1');
reset role;
select ec_test.check(not exists (select 1 from public.notifications where kind = 'comment' and (params ->> 'comment_id')::bigint = ec_test.v('n1')), 'delete removes its notifications');
select ec_test.check(exists (select 1 from public.notifications where kind = 'comment' and (params ->> 'comment_id')::bigint = ec_test.v('n3')), 'other comments notifications stay');
-- someone who left the group is not notified
delete from public.group_members where group_id = ec_test.id('G') and user_id = ec_test.id('E');
select ec_test.act('A');
insert into ec_test.vars select 'nleft', ec_test.post(ec_test.v('e1'), 'after E left');
reset role;
select ec_test.check(ec_test.cn('E', ec_test.v('nleft')) = 0 and ec_test.cn('B', ec_test.v('nleft')) = 1 and ec_test.cn('C', ec_test.v('nleft')) = 1, 'member who left is not notified');
insert into public.group_members (group_id, user_id, status) values (ec_test.id('G'), ec_test.id('E'), 'pending');
select ec_test.act('A');
insert into ec_test.vars select 'npend', ec_test.post(ec_test.v('e1'), 'E is pending');
reset role;
select ec_test.check(ec_test.cn('E', ec_test.v('npend')) = 0, 'pending member is not notified');
-- a settlement-style expense: payer B, share A -> comments still notify
select ec_test.act('B');
insert into ec_test.vars select 'e3', (public.create_expense_with_splits(
  jsonb_build_object('group_id', ec_test.id('G'), 'paid_by', ec_test.id('B'), 'description', 'Ec Settle',
                     'amount', 4, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', ec_test.id('A'), 'amount_owed', 4))) ->> 'id')::bigint;
insert into ec_test.vars select 'n4', ec_test.post(ec_test.v('e3'), 'ok');
reset role;
select ec_test.check(ec_test.cn('A', ec_test.v('n4')) = 1 and ec_test.cn('B', ec_test.v('n4')) = 0, 'payer/sharer of another expense');

-- ============================ injection and format strings ============================
select ec_test.act('A');
insert into ec_test.vars select 'ni', ec_test.post(ec_test.v('e1'), $b$%s %I '); drop table x; --$b$);
reset role;
update public.expenses set description = 'Dinner %s %I "q"' where id = ec_test.v('e2');
select ec_test.act('A');
insert into ec_test.vars select 'ni2', ec_test.post(ec_test.v('e2'), 'plain');
reset role;
select ec_test.check((select params ->> 'preview' from public.notifications where user_id = ec_test.id('B') and (params ->> 'comment_id')::bigint = ec_test.v('ni'))
  = $b$%s %I '); drop table x; --$b$, 'hostile body kept verbatim in preview');
select ec_test.check((select message from public.notifications where user_id = ec_test.id('B') and (params ->> 'comment_id')::bigint = ec_test.v('ni'))
  = $b$Ec A commented on "Ec Dinner": %s %I '); drop table x; --$b$, 'hostile body kept verbatim in message');
select ec_test.check((select params ->> 'description' from public.notifications where user_id = ec_test.id('B') and (params ->> 'comment_id')::bigint = ec_test.v('ni2'))
  = 'Dinner %s %I "q"', 'hostile description kept verbatim in params');
select ec_test.check((select message from public.notifications where user_id = ec_test.id('B') and (params ->> 'comment_id')::bigint = ec_test.v('ni2'))
  = 'Ec A commented on "Dinner %s %I ""q""": plain' or (select message from public.notifications where user_id = ec_test.id('B') and (params ->> 'comment_id')::bigint = ec_test.v('ni2'))
  = 'Ec A commented on "Dinner %s %I "q"": plain', 'hostile description kept verbatim in message');
select ec_test.check(to_regclass('public.x') is null and to_regclass('ec_test.x') is null, 'nothing was executed');

-- ============================ notification failure never blocks ============================
create function ec_test.boom() returns trigger language plpgsql as $$ begin raise exception 'boom'; end $$;
create trigger ec_test_boom before insert on public.notifications
  for each row when (new.kind = 'comment') execute function ec_test.boom();
select ec_test.act('A');
insert into ec_test.vars select 'nf', ec_test.post(ec_test.v('e1'), 'survives a broken notifier');
reset role;
select ec_test.check(exists (select 1 from public.expense_comments where id = ec_test.v('nf')), 'comment saved although notifications failed');
select ec_test.check(not exists (select 1 from public.notifications where kind = 'comment' and (params ->> 'comment_id')::bigint = ec_test.v('nf')), 'no notification when the notifier failed');
drop trigger ec_test_boom on public.notifications;
-- a failing cleanup never blocks a delete either
create function ec_test.boom2() returns trigger language plpgsql as $$ begin raise exception 'boom2'; end $$;
create trigger ec_test_boom2 before delete on public.notifications for each row execute function ec_test.boom2();
select ec_test.act('A');
delete from public.expense_comments where id = ec_test.v('nf');
reset role;
select ec_test.check(not exists (select 1 from public.expense_comments where id = ec_test.v('nf')), 'delete succeeds although cleanup failed');
drop trigger ec_test_boom2 on public.notifications;

-- ============================ deleted account ============================
select ec_test.act('C');
insert into ec_test.vars select 'cc', ec_test.post(ec_test.v('e1'), 'from C before leaving');
select ec_test.check(public.delete_my_account('c-ec-' || substr(ec_test.id('C')::text, 1, 8) || '@example.invalid') = 'deleted', 'C deletes the account');
reset role;
select ec_test.check(exists (select 1 from public.expense_comments where id = ec_test.v('cc')), 'comment of a deleted account stays');
select ec_test.act('A');
select ec_test.check((select p.full_name from public.expense_comments c join public.profiles p on p.id = c.author_id
  where c.id = ec_test.v('cc')) = 'Deleted user', 'author embed shows Deleted user');
select ec_test.check((select body from public.expense_comments where id = ec_test.v('cc')) = 'from C before leaving', 'A can still read it');
insert into ec_test.vars select 'nd', ec_test.post(ec_test.v('e1'), 'after C is gone');
reset role;
select ec_test.check(ec_test.cn('C', ec_test.v('nd')) = 0, 'deleted account not notified');
select ec_test.check(ec_test.cn('B', ec_test.v('nd')) = 1, 'others still notified');

-- ============================ cascades ============================
-- delete_expense removes that expense's comments
select ec_test.act('A');
select ec_test.check((select count(*) from public.expense_comments where expense_id = ec_test.v('e2')) = 1, 'e2 has a comment');
select public.delete_expense(ec_test.v('e2'));
reset role;
select ec_test.check(not exists (select 1 from public.expense_comments where expense_id = ec_test.v('e2')), 'delete_expense removes its comments');
select ec_test.check(not exists (select 1 from public.notifications where kind = 'comment' and (params ->> 'expense_id')::bigint = ec_test.v('e2')), 'and their notifications');
-- delete_group removes the group's comments
select ec_test.act('X');
insert into ec_test.vars select 'ch', ec_test.post(ec_test.v('eh'), 'solo note');
select ec_test.check((select count(*) from public.expense_comments) = 1, 'X sees only the comment of its own group');
select public.delete_group(ec_test.id('H'));
reset role;
-- Its 31 days are over (specs/deleted-groups.md).
update public.groups set deleted_at = now() - interval '31 days' where deleted_at is not null;
select public.purge_deleted_groups();
select ec_test.check(not exists (select 1 from public.expense_comments where group_id = ec_test.id('H') or expense_id = ec_test.v('eh')), 'delete_group removes its comments');
select ec_test.act('A');
select public.delete_group(ec_test.id('G'));
reset role;
-- Its 31 days are over (specs/deleted-groups.md).
update public.groups set deleted_at = now() - interval '31 days' where deleted_at is not null;
select public.purge_deleted_groups();
select ec_test.check(not exists (select 1 from public.expense_comments where group_id = ec_test.id('G')), 'delete_group G removes its comments');
select ec_test.check(not exists (select 1 from public.expense_comments c where not exists (select 1 from public.expenses e where e.id = c.expense_id)
  or not exists (select 1 from public.groups g where g.id = c.group_id)), 'no orphan comments');

-- ============================ adversarial (QA) ============================
reset role;
insert into ec_test.ids values ('Q1', gen_random_uuid()), ('Q2', gen_random_uuid()), ('Q3', gen_random_uuid()),
  ('Q4', gen_random_uuid()), ('QO', gen_random_uuid()), ('QY', gen_random_uuid()), ('K', gen_random_uuid()), ('L', gen_random_uuid());
insert into auth.users (id, email)
  select v, lower(k) || '-ec-' || substr(v::text, 1, 8) || '@example.invalid' from ec_test.ids where k in ('Q1', 'Q2', 'Q3', 'Q4', 'QO', 'QY');
insert into public.profiles (id, full_name) select v, 'Ec ' || k from ec_test.ids where k in ('Q1', 'Q2', 'Q3', 'Q4', 'QO', 'QY');
insert into public.groups (id, name, created_by) values
  (ec_test.id('K'), 'EC Group K', ec_test.id('Q1')), (ec_test.id('L'), 'EC Group L', ec_test.id('QY'));
insert into public.group_members (group_id, user_id, status)
  select ec_test.id('K'), v, 'accepted' from ec_test.ids where k in ('Q1', 'Q2', 'Q3', 'Q4');
insert into public.group_members (group_id, user_id, status) values (ec_test.id('L'), ec_test.id('QY'), 'accepted');
select ec_test.act('Q1');
-- k1: payer Q1 also holds a share; k2: the only share is the payer's
insert into ec_test.vars select 'k1', (public.create_expense_with_splits(
  jsonb_build_object('group_id', ec_test.id('K'), 'paid_by', ec_test.id('Q1'), 'description', 'Ec Lunch',
                     'amount', 30, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', ec_test.id('Q1'), 'amount_owed', 10),
                    jsonb_build_object('user_id', ec_test.id('Q2'), 'amount_owed', 10),
                    jsonb_build_object('user_id', ec_test.id('Q3'), 'amount_owed', 10))) ->> 'id')::bigint;
insert into ec_test.vars select 'k2', (public.create_expense_with_splits(
  jsonb_build_object('group_id', ec_test.id('K'), 'paid_by', ec_test.id('Q1'), 'description', 'Ec Own',
                     'amount', 7, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', ec_test.id('Q1'), 'amount_owed', 7))) ->> 'id')::bigint;
reset role;
delete from public.notifications where user_id in (select v from ec_test.ids);

-- ---- Unicode whitespace: a comment that looks blank is never stored ----
select ec_test.act('Q1');
select ec_test.check(ec_test.fails(format('insert into public.expense_comments (expense_id, body) values (%s, %L)', ec_test.v('k1'), t.body))
  like '23514:%A comment can''t be empty', 'looks-blank rejected: ' || t.label)
from (values
  ('U+3000 x3', repeat(chr(12288), 3)),
  ('U+00A0', chr(160)),
  ('U+200B', chr(8203)),
  ('U+FEFF', chr(65279)),
  ('U+2060 U+200D U+200C', chr(8288) || chr(8205) || chr(8204)),
  ('U+0085 U+2028 U+2029 U+1680', chr(133) || chr(8232) || chr(8233) || chr(5760)),
  ('U+2000..U+200A U+202F U+205F', chr(8192) || chr(8197) || chr(8202) || chr(8239) || chr(8287)),
  ('mixed with newlines', E'\n' || chr(12288) || chr(8203) || E'\r\n' || chr(160) || E'\t\v\f ' || chr(12288))
) t(label, body);
insert into ec_test.vars select 'u1', ec_test.post(ec_test.v('k1'), chr(12288) || chr(8203) || E'\n' || 'hi' || chr(160) || chr(65279) || chr(12288) || E'\r\n');
select ec_test.check((select body from public.expense_comments where id = ec_test.v('u1')) = 'hi', 'unicode edges trimmed');
select ec_test.check(ec_test.fails(format('update public.expense_comments set body = %L where id = %s', chr(12288) || chr(8203) || chr(160), ec_test.v('u1'))) like '23514:%', 'update to looks-blank rejected');
insert into ec_test.vars select 'u2', ec_test.post(ec_test.v('k1'), 'a' || chr(12288) || chr(8203) || 'b');
select ec_test.check((select body from public.expense_comments where id = ec_test.v('u2')) = 'a' || chr(12288) || chr(8203) || 'b', 'inner unicode spaces kept');
insert into ec_test.vars select 'u3', ec_test.post(ec_test.v('k1'), chr(128104) || chr(8205) || chr(128105) || chr(8205) || chr(128103));
select ec_test.check((select body from public.expense_comments where id = ec_test.v('u3')) = chr(128104) || chr(8205) || chr(128105) || chr(8205) || chr(128103), 'ZWJ emoji sequence intact');

-- ---- code-point length ----
insert into ec_test.vars select 'len_emoji', ec_test.post(ec_test.v('k1'), repeat(chr(128512), 1000));
select ec_test.check((select char_length(body) from public.expense_comments where id = ec_test.v('len_emoji')) = 1000, '1000 emoji accepted');
select ec_test.check(ec_test.fails(format('insert into public.expense_comments (expense_id, body) values (%s, %L)', ec_test.v('k1'), repeat(chr(128512), 1001)))
  like '23514:%at most 1000 characters', '1001 emoji rejected');
insert into ec_test.vars select 'len_cjk', ec_test.post(ec_test.v('k1'), repeat(chr(28450), 1000));
select ec_test.check((select char_length(body) from public.expense_comments where id = ec_test.v('len_cjk')) = 1000, '1000 CJK accepted');
select ec_test.check(ec_test.fails(format('insert into public.expense_comments (expense_id, body) values (%s, %L)', ec_test.v('k1'), repeat(chr(28450), 1001)))
  like '23514:%at most 1000 characters', '1001 CJK rejected');
insert into ec_test.vars select 'len_pad', ec_test.post(ec_test.v('k1'), chr(12288) || E'\n ' || repeat('a', 1000) || repeat(chr(160), 50) || E'\n' || chr(8203));
select ec_test.check((select body from public.expense_comments where id = ec_test.v('len_pad')) = repeat('a', 1000), '1000 after trimming (longer before) accepted');
select ec_test.check(ec_test.fails(format('insert into public.expense_comments (expense_id, body) values (%s, %L)', ec_test.v('k1'), repeat('a', 200000)))
  like '23514:%at most 1000 characters', 'huge body rejected');
insert into ec_test.vars select 'len_bigpad', ec_test.post(ec_test.v('k1'), repeat(chr(12288), 100000) || 'x' || repeat(' ', 100000));
select ec_test.check((select body from public.expense_comments where id = ec_test.v('len_bigpad')) = 'x', '100k padding trimmed');
reset role;
select ec_test.check((select params ->> 'preview' from public.notifications where user_id = ec_test.id('Q2') and (params ->> 'comment_id')::bigint = ec_test.v('u2'))
  = 'a ' || chr(8203) || 'b', 'preview collapses unicode spaces, keeps zero-width');
select ec_test.check((select params ->> 'preview' from public.notifications where user_id = ec_test.id('Q2') and (params ->> 'comment_id')::bigint = ec_test.v('u3'))
  = chr(128104) || chr(8205) || chr(128105) || chr(8205) || chr(128103), 'preview keeps ZWJ sequence');

-- ---- identity columns, upsert ----
select ec_test.act('Q2');
insert into ec_test.vars select 'cq2', ec_test.post(ec_test.v('k1'), 'Q2 original');
select ec_test.act('Q1');
insert into ec_test.vars select 'cq1', ec_test.post(ec_test.v('k1'), 'Q1 original');
select ec_test.check(ec_test.fails(format($q$insert into public.expense_comments (id, expense_id, body) values (%s, %s, 'x')$q$, ec_test.v('cq2'), ec_test.v('k1'))) like '428C9:%', 'client id rejected (generated always)');
select ec_test.check(ec_test.fails(format($q$insert into public.expense_comments (id, expense_id, body) values (%s, %s, 'x') on conflict (id) do update set body = excluded.body$q$, ec_test.v('cq2'), ec_test.v('k1'))) like '428C9:%', 'upsert with client id rejected');
select ec_test.check(ec_test.fails(format($q$insert into public.expense_comments (id, expense_id, body) overriding system value values (%s, %s, 'hijack') on conflict (id) do update set body = excluded.body$q$, ec_test.v('cq2'), ec_test.v('k1'))) like '42501:%', 'upsert (overriding) cannot edit someone elses comment');
select ec_test.check(ec_test.fails(format($q$insert into public.expense_comments (id, expense_id, body) overriding system value values (%s, %s, 'x') on conflict (id) do update set expense_id = excluded.expense_id$q$, ec_test.v('cq1'), ec_test.v('k2'))) like '42501:%', 'upsert cannot set expense_id');
select ec_test.check(ec_test.rows(format($q$insert into public.expense_comments (id, expense_id, body) overriding system value values (%s, %s, 'Q1 moved?') on conflict (id) do update set body = excluded.body$q$, ec_test.v('cq1'), ec_test.v('k2'))) = 1, 'upsert of own comment updates the body');
select ec_test.check((select expense_id = ec_test.v('k1') and body = 'Q1 moved?' and group_id = ec_test.id('K') from public.expense_comments where id = ec_test.v('cq1')), 'upsert did not move the comment');
select ec_test.check(ec_test.rows(format('update public.expense_comments set body = body where id = %s', ec_test.v('cq2'))) = 0, 'set body = body on someone elses row: 0 rows');
select ec_test.check(ec_test.rows('update public.expense_comments set body = body') = (select count(*) from public.expense_comments where author_id = ec_test.id('Q1')), 'unfiltered update touches own rows only');
select ec_test.check((select body = 'Q2 original' and edited_at is null from public.expense_comments where id = ec_test.v('cq2')), 'Q2 comment untouched');

-- ---- notifications: recipients ----
reset role;
-- a stale split row for someone outside the group
insert into public.expense_splits (expenses_id, user_id, amount_owed) values (ec_test.v('k1'), ec_test.id('QO'), 5);
select ec_test.act('Q4');
insert into ec_test.vars select 'r1', ec_test.post(ec_test.v('k1'), 'Q4 has no share');
select ec_test.act('Q1');
insert into ec_test.vars select 'r2', ec_test.post(ec_test.v('k2'), 'only my own share');
reset role;
select ec_test.check(ec_test.cn('Q1', ec_test.v('r1')) = 1, 'payer who also holds a share notified exactly once');
select ec_test.check(ec_test.cn('Q2', ec_test.v('r1')) = 1 and ec_test.cn('Q3', ec_test.v('r1')) = 1 and ec_test.cn('Q4', ec_test.v('r1')) = 0, 'sharers notified, author not');
select ec_test.check(ec_test.cn('QO', ec_test.v('r1')) = 0, 'stale split for an outsider not notified');
select ec_test.check((select count(*) from public.notifications where kind = 'comment' and (params ->> 'comment_id')::bigint = ec_test.v('r2')) = 0, 'every share is the author: no notifications');
select ec_test.check((select count(*) from public.notifications where kind = 'comment' and user_id = ec_test.id('QO')) = 0, 'outsider never notified');
-- recent reminder and settlement notices do not block comment notifications
insert into public.notifications (user_id, sender_id, type, message, group_id) values
  (ec_test.id('Q2'), ec_test.id('Q1'), 'reminder', 'r', ec_test.id('K')),
  (ec_test.id('Q2'), ec_test.id('Q1'), 'settlement', 's', ec_test.id('K'));
select ec_test.act('Q1');
insert into ec_test.vars select 'r3', ec_test.post(ec_test.v('k1'), 'after a reminder');
insert into ec_test.vars select 'r4', ec_test.post(ec_test.v('k1'), 'and another');
reset role;
select ec_test.check(ec_test.cn('Q2', ec_test.v('r3')) = 1 and ec_test.cn('Q2', ec_test.v('r4')) = 1, 'comment notifications pass the reminder/settlement limits');

-- ---- notifications: clients cannot forge kind 'comment' ----
select ec_test.act('Q1');
select ec_test.check(ec_test.fails(format($q$insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
  values (%L, %L, 'reminder', 'comment', 'x', %L, '{"sender": "Ec Q2", "description": "d", "preview": "p"}')$q$,
  ec_test.id('Q4'), ec_test.id('Q1'), ec_test.id('K'))) like '42501:%', 'client cannot write kind comment (spoofed sender)');
select ec_test.check(ec_test.fails(format($q$insert into public.notifications (user_id, sender_id, type, kind, message, group_id)
  values (%L, %L, 'comment', 'comment', 'x', %L)$q$, ec_test.id('Q4'), ec_test.id('Q1'), ec_test.id('K'))) like '42501:%', 'client cannot write type comment');
select ec_test.check(ec_test.fails(format($q$insert into public.notifications (user_id, sender_id, type, message, group_id)
  values (%L, %L, 'reminder', 'x', %L)$q$, ec_test.id('QO'), ec_test.id('Q1'), ec_test.id('K'))) like '42501:%', 'client cannot notify someone outside the group');
select ec_test.check(ec_test.fails(format($q$insert into public.notifications (user_id, sender_id, type, message, group_id)
  values (%L, %L, 'reminder', 'x', %L)$q$, ec_test.id('Q4'), ec_test.id('Q1'), ec_test.id('K'))) is null, 'existing reminders (kind null) still allowed');

-- ---- cleanup only removes the deleted comment's own notifications ----
reset role;
insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params) values
  (ec_test.id('Q2'), ec_test.id('Q1'), 'expense', 'expense', 'keep: other kind', ec_test.id('K'), jsonb_build_object('comment_id', ec_test.v('r4'))),
  (ec_test.id('Q2'), ec_test.id('Q1'), 'comment', 'comment', 'keep: other group', ec_test.id('L'), jsonb_build_object('comment_id', ec_test.v('r4'))),
  (ec_test.id('Q2'), ec_test.id('Q1'), 'comment', 'comment', 'keep: other comment', ec_test.id('K'), jsonb_build_object('comment_id', ec_test.v('r4') + 1000000)),
  (ec_test.id('Q2'), ec_test.id('Q1'), 'expense', null, 'keep: no kind', ec_test.id('K'), jsonb_build_object('comment_id', ec_test.v('r4')));
select ec_test.act('Q1');
delete from public.expense_comments where id = ec_test.v('r4');
reset role;
select ec_test.check((select count(*) from public.notifications where message like 'keep:%' and user_id = ec_test.id('Q2')) = 4, 'unrelated notifications kept');
select ec_test.check(not exists (select 1 from public.notifications where kind = 'comment' and group_id = ec_test.id('K')
  and (params ->> 'comment_id')::bigint = ec_test.v('r4')), 'own notifications removed');
select ec_test.check(ec_test.cn('Q2', ec_test.v('r3')) = 1, 'sibling comment notification kept');

-- ---- membership edge cases ----
select ec_test.act('Q3');
insert into ec_test.vars select 'cq3', ec_test.post(ec_test.v('k1'), 'Q3 before leaving');
reset role;
delete from public.group_members where group_id = ec_test.id('K') and user_id = ec_test.id('Q3');
select ec_test.act('Q3');
select ec_test.check((select count(*) from public.expense_comments where id = ec_test.v('cq3')) = 0, 'author who left cannot read own old comment');
select ec_test.check(ec_test.rows(format($q$update public.expense_comments set body = 'edit after leaving' where id = %s$q$, ec_test.v('cq3'))) = 0, 'author who left cannot edit');
select ec_test.check(ec_test.rows(format('delete from public.expense_comments where id = %s', ec_test.v('cq3'))) = 0, 'author who left cannot delete');
select ec_test.check(ec_test.fails(format($q$insert into public.expense_comments (expense_id, body) values (%s, 'back?')$q$, ec_test.v('k1'))) like '42501:%', 'author who left cannot post');
select ec_test.act('Q2');
select ec_test.check((select body from public.expense_comments where id = ec_test.v('cq3')) = 'Q3 before leaving', 'others still see the comment of someone who left');
reset role;
insert into public.group_members (group_id, user_id, status) values (ec_test.id('K'), ec_test.id('Q3'), 'pending');
select ec_test.act('Q3');
select ec_test.check(ec_test.fails(format($q$insert into public.expense_comments (expense_id, body) values (%s, 're-invited')$q$, ec_test.v('k1'))) like '42501:%', 're-invited (pending) cannot post');
select ec_test.check((select count(*) from public.expense_comments) = 0, 're-invited (pending) reads 0 rows');

-- ---- direct (friend) group ----
reset role;
insert into public.friends (user_id, friend_id, status) values
  (ec_test.id('Q1'), ec_test.id('Q4'), 'accepted'), (ec_test.id('Q4'), ec_test.id('Q1'), 'accepted');
select ec_test.act('Q1');
insert into ec_test.ids select 'DG', public.get_or_create_direct_group(ec_test.id('Q4'));
insert into ec_test.vars select 'kd', (public.create_expense_with_splits(
  jsonb_build_object('group_id', ec_test.id('DG'), 'paid_by', ec_test.id('Q1'), 'description', 'Ec Coffee',
                     'amount', 6, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', ec_test.id('Q4'), 'amount_owed', 6))) ->> 'id')::bigint;
insert into ec_test.vars select 'd1', ec_test.post(ec_test.v('kd'), 'friend comment from Q1');
select ec_test.act('Q4');
insert into ec_test.vars select 'd2', ec_test.post(ec_test.v('kd'), 'friend reply from Q4');
select ec_test.check((select count(*) from public.expense_comments where expense_id = ec_test.v('kd')) = 2, 'friend Q4 reads both');
select ec_test.act('Q1');
select ec_test.check((select count(*) from public.expense_comments where expense_id = ec_test.v('kd')) = 2, 'friend Q1 reads both');
reset role;
select ec_test.check((select is_direct from public.groups where id = ec_test.id('DG')), 'direct group used');
select ec_test.check(ec_test.cn('Q4', ec_test.v('d1')) = 1 and ec_test.cn('Q1', ec_test.v('d2')) = 1, 'direct group comments notify the friend');

-- ---- EXPLAIN: (expense_id, created_at) index is usable ----
create table ec_test.plans (k text primary key, plan text);
grant select, insert on ec_test.plans to authenticated;
create function ec_test.plan(p_k text, q text) returns text language plpgsql as $$
declare r record; t text := '';
begin
  set local enable_seqscan = off;
  for r in execute 'explain ' || q loop t := t || r."QUERY PLAN" || E'\n'; end loop;
  set local enable_seqscan = on;
  insert into ec_test.plans values (p_k, t);
  return t;
end $$;
grant execute on function ec_test.plan(text, text) to authenticated;
select ec_test.act('Q1');
select ec_test.check(ec_test.plan('load', format('select id, expense_id, author_id, body, created_at, edited_at from public.expense_comments where expense_id = %s order by created_at, id', ec_test.v('k1')))
  like '%idx_expense_comments_expense%', 'load query can use the (expense_id, created_at) index');
select ec_test.check(ec_test.plan('count', format('select e.id, (select count(*) from public.expense_comments c where c.expense_id = e.id) from public.expenses e where e.group_id = %L', ec_test.id('K')))
  like '%idx_expense_comments_expense%', 'count embed can use the (expense_id, created_at) index');

-- ---- deleted accounts ----
-- Q2 deletes the account; group K keeps other members, so the comment stays as "Deleted user"
select ec_test.act('Q2');
select ec_test.check(public.delete_my_account('q2-ec-' || substr(ec_test.id('Q2')::text, 1, 8) || '@example.invalid') = 'deleted', 'Q2 deletes the account');
select ec_test.act('Q1');
select ec_test.check((select p.full_name from public.expense_comments c left join public.profiles p on p.id = c.author_id
  where c.id = ec_test.v('cq2')) = 'Deleted user', 'left-join embed shows Deleted user');
select ec_test.check((select count(*) from public.expense_comments c left join public.profiles p on p.id = c.author_id where c.expense_id = ec_test.v('k1'))
  = (select count(*) from public.expense_comments where expense_id = ec_test.v('k1')), 'embed drops no rows');
-- QY is alone in L: deleting the account deletes L and its comments
select ec_test.act('QY');
insert into ec_test.vars select 'ky', (public.create_expense_with_splits(
  jsonb_build_object('group_id', ec_test.id('L'), 'paid_by', ec_test.id('QY'), 'description', 'Ec Alone',
                     'amount', 5, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', ec_test.id('QY'), 'amount_owed', 5))) ->> 'id')::bigint;
insert into ec_test.vars select 'cy', ec_test.post(ec_test.v('ky'), 'note to self');
select ec_test.check(public.delete_my_account('qy-ec-' || substr(ec_test.id('QY')::text, 1, 8) || '@example.invalid') = 'deleted', 'QY deletes the account');
reset role;
select ec_test.check(not exists (select 1 from public.groups where id = ec_test.id('L')), 'empty group L deleted');
select ec_test.check(not exists (select 1 from public.expense_comments where id = ec_test.v('cy') or group_id = ec_test.id('L')), 'its comments cascaded');
select ec_test.check(not exists (select 1 from public.notifications where group_id = ec_test.id('L')), 'its notifications cascaded');

select 'ALL EXPENSE COMMENTS TESTS PASSED' as result;
rollback;
