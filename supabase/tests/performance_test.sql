-- Tests for migrations/20261128130000_performance.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261128130000_performance.sql' \
--     supabase/tests/performance_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- The policies must behave exactly as before: own rows only.

begin;

-- >>> MIGRATION <<<

create schema pf_test;
create table pf_test.ids (k text primary key, v uuid);
insert into pf_test.ids values ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('N', gen_random_uuid());
create function pf_test.id(p text) returns uuid language sql stable as $$ select v from pf_test.ids where k = p $$;
create function pf_test.act_as(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pf_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', pf_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function pf_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'PERFORMANCE TEST FAILED: %', what; end if; end $$;
create function pf_test.denied(p_sql text) returns boolean language plpgsql as $$
begin
  begin execute p_sql; exception when insufficient_privilege then return true; end;
  return false;
end $$;
grant usage on schema pf_test to authenticated, anon;
grant select on all tables in schema pf_test to authenticated, anon;
grant execute on all functions in schema pf_test to authenticated, anon;

insert into auth.users (id, email) select v, lower(k) || '-pf-' || substr(v::text, 1, 8) || '@example.invalid' from pf_test.ids;
insert into public.profiles (id, full_name) select v, 'Pf ' || k from pf_test.ids where k in ('A', 'B');
insert into public.notifications (user_id, sender_id, type, message) values
  (pf_test.id('A'), pf_test.id('B'), 'expense', 'for A'), (pf_test.id('B'), pf_test.id('A'), 'expense', 'for B');
insert into public.push_tokens (user_id, token) values (pf_test.id('A'), 'pf-token-a'), (pf_test.id('B'), 'pf-token-b');

select pf_test.act_as('A');
-- notifications: read / update / delete own only
select pf_test.check((select count(*) from public.notifications where message in ('for A', 'for B')) = 1, 'reads own notification only');
update public.notifications set is_read = true where message in ('for A', 'for B');
delete from public.notifications where message in ('for A', 'for B');
-- push_tokens: own only
select pf_test.check((select count(*) from public.push_tokens where token like 'pf-token-%') = 1, 'sees own push token only');
-- profiles: update own only
update public.profiles set full_name = 'Pf A2' where id in (pf_test.id('A'), pf_test.id('B'));
reset role;
select pf_test.check((select count(*) from public.notifications where message = 'for B') = 1, 'B''s notification untouched');
select pf_test.check((select count(*) from public.notifications where message = 'for A') = 0, 'own notification deleted');
select pf_test.check((select full_name from public.profiles where id = pf_test.id('B')) = 'Pf B', 'B''s profile untouched');
select pf_test.check((select full_name from public.profiles where id = pf_test.id('A')) = 'Pf A2', 'own profile updated');

-- profiles insert: own id only (N has no profile yet)
select pf_test.act_as('N');
select pf_test.check(pf_test.denied(format('insert into public.profiles (id, full_name) values (%L, %L)', pf_test.id('B'), 'x')),
  'cannot insert someone else''s profile');
insert into public.profiles (id, full_name) values (pf_test.id('N'), 'Pf N');
reset role;
select pf_test.check(exists (select 1 from public.profiles where id = pf_test.id('N')), 'own profile inserted');
set local role anon;
select pf_test.check(pf_test.denied(format('insert into public.profiles (id, full_name) values (%L, %L)', gen_random_uuid(), 'x')),
  'signed out cannot insert');
reset role;

-- Indexes and primary key exist; policies now use (select auth.uid()).
select pf_test.check((select count(*) from pg_indexes where schemaname = 'public' and indexname in (
  'idx_expense_splits_user', 'idx_expenses_paid_by', 'idx_groups_created_by', 'idx_notifications_group',
  'idx_push_tokens_user', 'idx_recurring_expenses_created_by', 'idx_recurring_expenses_paid_by',
  'idx_account_deletion_attempts_user_time')) = 8, 'indexes exist');
select pf_test.check(exists (select 1 from pg_constraint where conrelid = 'public.account_deletion_attempts'::regclass and contype = 'p'), 'primary key');
select pf_test.check(not exists (select 1 from pg_policies where schemaname = 'public'
  and policyname in ('userauth', 'Users update own profile', 'Users can read own notifications', 'Users can delete own notifications',
                     'Users update own notifications', 'Users manage their own push tokens')
  and (coalesce(qual, '') ~ 'auth\.uid\(\)' and coalesce(qual, '') !~ 'SELECT auth\.uid\(\)'
       or coalesce(with_check, '') ~ 'auth\.uid\(\)' and coalesce(with_check, '') !~ 'SELECT auth\.uid\(\)')), 'policies wrapped');

select 'ALL PERFORMANCE TESTS PASSED' as result;
rollback;
