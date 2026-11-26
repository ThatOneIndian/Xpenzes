-- Tests for migrations/20261126130000_receipt_path_guard_and_account_deletion.sql.
-- One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261126130000_receipt_path_guard_and_account_deletion.sql' \
--     supabase/tests/receipt_path_guard_and_account_deletion_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1

begin;

-- >>> MIGRATION <<<

create schema rpa_test;
create table rpa_test.ids (k text primary key, v uuid);
insert into rpa_test.ids values
  ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('C', gen_random_uuid()),
  ('G1', gen_random_uuid()), ('G2', gen_random_uuid()),
  ('R1', gen_random_uuid()), ('R2', gen_random_uuid());
create function rpa_test.id(p text) returns uuid language sql stable as $$ select v from rpa_test.ids where k = p $$;
create function rpa_test.act_as(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', rpa_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', rpa_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function rpa_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'RPA TEST FAILED: %', what; end if; end $$;
create function rpa_test.must_fail(p_sql text, what text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when raise_exception then return sqlerrm;
            when check_violation then return 'check';
  end;
  raise exception 'RPA TEST FAILED (expected rejection): %', what;
end $$;
grant usage on schema rpa_test to authenticated;
grant select on all tables in schema rpa_test to authenticated;
grant execute on all functions in schema rpa_test to authenticated;

-- Setup users A (owner), B (earliest member, will delete first), C (living member)
insert into auth.users (id, email) values
  (rpa_test.id('A'), 'a-' || substr(rpa_test.id('A')::text, 1, 8) || '@example.invalid'),
  (rpa_test.id('B'), 'b-' || substr(rpa_test.id('B')::text, 1, 8) || '@example.invalid'),
  (rpa_test.id('C'), 'c-' || substr(rpa_test.id('C')::text, 1, 8) || '@example.invalid');
insert into public.profiles (id, full_name) values
  (rpa_test.id('A'), 'User A'), (rpa_test.id('B'), 'User B'), (rpa_test.id('C'), 'User C');
insert into public.groups (id, name, created_by) values
  (rpa_test.id('G1'), 'Group 1', rpa_test.id('A')),
  (rpa_test.id('G2'), 'Group 2', rpa_test.id('C'));
insert into public.group_members (group_id, user_id, status) values
  (rpa_test.id('G1'), rpa_test.id('A'), 'accepted'),
  (rpa_test.id('G1'), rpa_test.id('B'), 'accepted'),
  (rpa_test.id('G1'), rpa_test.id('C'), 'accepted'),
  (rpa_test.id('G2'), rpa_test.id('C'), 'accepted');

-- 1. Cross-group & malformed receipt_path rejected on create and update
select rpa_test.act_as('A');
select rpa_test.check(rpa_test.must_fail(format($f$
  select public.create_expense_with_splits(
    jsonb_build_object('group_id', %L, 'paid_by', %L, 'description', 'Spoof', 'amount', 10,
      'currency', 'USD', 'exchange_rate_to_usd', 1, 'category', 'general',
      'receipt_path', %L),
    jsonb_build_array(jsonb_build_object('user_id', %L, 'amount_owed', 10)))
$f$, rpa_test.id('G1'), rpa_test.id('A'),
     rpa_test.id('G2')::text || '/' || rpa_test.id('R2')::text || '.jpg',
     rpa_test.id('A')), 'cross-group create receipt')
  = 'Receipt path must belong to this group', 'cross-group create rejected');

select rpa_test.check(rpa_test.must_fail(format($f$
  select public.create_expense_with_splits(
    jsonb_build_object('group_id', %L, 'paid_by', %L, 'description', 'Bad path', 'amount', 10,
      'currency', 'USD', 'exchange_rate_to_usd', 1, 'category', 'general',
      'receipt_path', %L),
    jsonb_build_array(jsonb_build_object('user_id', %L, 'amount_owed', 10)))
$f$, rpa_test.id('G1'), rpa_test.id('A'),
     rpa_test.id('G1')::text || '/not-a-uuid.png',
     rpa_test.id('A')), 'malformed receipt')
  = 'Receipt path must belong to this group', 'malformed receipt rejected');

-- Valid G1 receipt succeeds
create temp table rpa_exp on commit drop as
  select (public.create_expense_with_splits(
    jsonb_build_object('group_id', rpa_test.id('G1'), 'paid_by', rpa_test.id('A'), 'description', 'Good',
      'amount', 10, 'currency', 'USD', 'exchange_rate_to_usd', 1, 'category', 'general',
      'receipt_path', rpa_test.id('G1')::text || '/' || rpa_test.id('R1')::text || '.jpg'),
    jsonb_build_array(jsonb_build_object('user_id', rpa_test.id('A'), 'amount_owed', 10))) ->> 'id')::bigint as id;

-- Cross-group update rejected
select rpa_test.check(rpa_test.must_fail(format($f$
  select public.update_expense_with_splits(%s,
    jsonb_build_object('paid_by', %L, 'description', 'Good', 'amount', 10,
      'currency', 'USD', 'exchange_rate_to_usd', 1,
      'receipt_path', %L),
    jsonb_build_array(jsonb_build_object('user_id', %L, 'amount_owed', 10)))
$f$, (select id from rpa_exp), rpa_test.id('A'),
     rpa_test.id('G2')::text || '/' || rpa_test.id('R2')::text || '.jpg',
     rpa_test.id('A')), 'cross-group update receipt')
  = 'Receipt path must belong to this group', 'cross-group update rejected');

-- Table CHECK backs the RPC
reset role;
select rpa_test.check(rpa_test.must_fail(format(
  'update public.expenses set receipt_path = %L where id = %s',
  rpa_test.id('G2')::text || '/' || rpa_test.id('R2')::text || '.jpg',
  (select id from rpa_exp)), 'direct cross-group receipt update') = 'check', 'table check enforces group');

-- 2. Recurring expense with UPPERCASE UUID in splits is deleted on account deletion
insert into public.recurring_expenses
  (group_id, created_by, paid_by, description, amount, currency, exchange_rate_to_usd, category, splits, frequency, next_run)
values (
  rpa_test.id('G1'), rpa_test.id('A'), rpa_test.id('A'), 'Upper UUID', 20, 'USD', 1, 'general',
  jsonb_build_array(jsonb_build_object('user_id', upper(rpa_test.id('B')::text), 'amount_owed', 20)),
  'monthly', current_date + 30
);

-- B deletes account first
select rpa_test.act_as('B');
select rpa_test.check(
  public.delete_my_account('b-' || substr(rpa_test.id('B')::text, 1, 8) || '@example.invalid') = 'deleted',
  'B deleted');
reset role;
select rpa_test.check(
  not exists (select 1 from public.recurring_expenses where group_id = rpa_test.id('G1')),
  'uppercase-UUID recurring expense removed when B deleted');

-- A (owner) deletes account next: ownership MUST go to living C, NOT already-deleted B!
select rpa_test.act_as('A');
select rpa_test.check(
  public.delete_my_account('a-' || substr(rpa_test.id('A')::text, 1, 8) || '@example.invalid') = 'deleted',
  'A deleted');
reset role;
select rpa_test.check(
  (select created_by from public.groups where id = rpa_test.id('G1')) = rpa_test.id('C'),
  'ownership transferred to living C, not deleted B');

-- C (last living member) deletes account: G1 has only deleted members left so G1 MUST be deleted!
select rpa_test.act_as('C');
select rpa_test.check(
  public.delete_my_account('c-' || substr(rpa_test.id('C')::text, 1, 8) || '@example.invalid') = 'deleted',
  'C deleted');
reset role;
select rpa_test.check(
  not exists (select 1 from public.groups where id = rpa_test.id('G1')),
  'G1 deleted when last living member deletes account');

-- 3. Index on receipt_deletions(user_id) exists
select rpa_test.check(
  exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'idx_receipt_deletions_user'),
  'idx_receipt_deletions_user exists');

select 'ALL RECEIPT PATH & ACCOUNT DELETION TESTS PASSED' as result;
rollback;
