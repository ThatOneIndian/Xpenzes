-- Tests for migrations/20261123130000_notification_group_and_anon.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261123130000_notification_group_and_anon.sql' \
--     supabase/tests/notification_group_and_anon_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- Needs 20261123120000_security_hardening.sql already applied.
-- Cast: A and B share G1. C shares G2 with A only.

begin;

-- >>> MIGRATION <<<

create schema ng_test;
create table ng_test.ids (k text primary key, v uuid);
insert into ng_test.ids values ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('C', gen_random_uuid()),
  ('G1', gen_random_uuid()), ('G2', gen_random_uuid());
create function ng_test.id(p text) returns uuid language sql stable as $$ select v from ng_test.ids where k = p $$;
create function ng_test.act_as(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', ng_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', ng_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function ng_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'NOTIFICATION GROUP TEST FAILED: %', what; end if; end $$;
create function ng_test.must_fail(p_sql text, what text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when insufficient_privilege then return 'rls';
            when raise_exception then return sqlerrm;
  end;
  raise exception 'NOTIFICATION GROUP TEST FAILED (expected rejection): %', what;
end $$;
create function ng_test.notify_sql(p_type text, p_from text, p_to text, p_group text) returns text language sql stable as $$
  select format('insert into public.notifications (user_id, sender_id, type, message, group_id) values (%L, %L, %L, %L, %L)',
    ng_test.id(p_to), ng_test.id(p_from), p_type, 'test', case when p_group is null then null else ng_test.id(p_group) end) $$;
grant usage on schema ng_test to authenticated;
grant select on all tables in schema ng_test to authenticated;
grant execute on all functions in schema ng_test to authenticated;

insert into auth.users (id, email)
  select v, lower(k) || '-ng-' || substr(v::text, 1, 8) || '@example.invalid' from ng_test.ids where k in ('A', 'B', 'C');
insert into public.profiles (id, full_name) select v, 'Ng ' || k from ng_test.ids where k in ('A', 'B', 'C');
insert into public.groups (id, name, created_by) select v, k, ng_test.id('A') from ng_test.ids where k in ('G1', 'G2');
insert into public.group_members (group_id, user_id, status) values
  (ng_test.id('G1'), ng_test.id('A'), 'accepted'), (ng_test.id('G1'), ng_test.id('B'), 'accepted'),
  (ng_test.id('G2'), ng_test.id('A'), 'accepted'), (ng_test.id('G2'), ng_test.id('C'), 'accepted');

select ng_test.act_as('A');
-- No group: rejected for both types.
select ng_test.check(ng_test.must_fail(ng_test.notify_sql('reminder', 'A', 'B', null), 'reminder without group') = 'rls', 'reminder needs group');
select ng_test.check(ng_test.must_fail(ng_test.notify_sql('settlement', 'A', 'B', null), 'settlement without group') = 'rls', 'settlement needs group');
-- A group the recipient isn't in: rejected.
select ng_test.check(ng_test.must_fail(ng_test.notify_sql('reminder', 'A', 'B', 'G2'), 'reminder tagged with wrong group') = 'rls', 'recipient must be in group');
-- Proper group: allowed.
do $$ begin execute ng_test.notify_sql('reminder', 'A', 'B', 'G1'); end $$;
do $$ begin execute ng_test.notify_sql('settlement', 'A', 'C', 'G2'); end $$;
-- Other types still can't be inserted by clients.
select ng_test.check(ng_test.must_fail(ng_test.notify_sql('expense', 'A', 'B', 'G1'), 'client-written expense notice') = 'rls', 'type still restricted');
reset role;

-- Signed-out callers can't run the three RPCs; signed-in callers still can.
select ng_test.check(not has_function_privilege('anon', 'public.join_group_by_invite(text)', 'execute'), 'anon join revoked');
select ng_test.check(not has_function_privilege('anon', 'public.get_or_create_direct_group(uuid)', 'execute'), 'anon direct revoked');
select ng_test.check(not has_function_privilege('anon', 'public.register_push_token(text)', 'execute'), 'anon push revoked');
select ng_test.check(has_function_privilege('authenticated', 'public.join_group_by_invite(text)', 'execute'), 'auth join kept');
select ng_test.check(has_function_privilege('authenticated', 'public.get_or_create_direct_group(uuid)', 'execute'), 'auth direct kept');
select ng_test.check(has_function_privilege('authenticated', 'public.register_push_token(text)', 'execute'), 'auth push kept');

select 'ALL NOTIFICATION GROUP TESTS PASSED' as result;
rollback;
