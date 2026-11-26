-- Tests for migrations/20261126120000_expense_checks_and_group_receipts.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261126120000_expense_checks_and_group_receipts.sql' \
--     supabase/tests/expense_checks_and_group_receipts_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- Needs 20261123130000 already applied. Cast: A owns G1 with B; C is in nothing.

begin;

-- >>> MIGRATION <<<

create schema ec_test;
create table ec_test.ids (k text primary key, v uuid);
insert into ec_test.ids values ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('C', gen_random_uuid()),
  ('G1', gen_random_uuid()), ('R1', gen_random_uuid()), ('R2', gen_random_uuid());
create function ec_test.id(p text) returns uuid language sql stable as $$ select v from ec_test.ids where k = p $$;
create function ec_test.act_as(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', ec_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', ec_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function ec_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'EXPENSE CHECKS TEST FAILED: %', what; end if; end $$;
create function ec_test.must_fail(p_sql text, what text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when insufficient_privilege then return 'rls';
            when raise_exception then return sqlerrm;
            when check_violation then return 'check';
            when unique_violation then return 'unique';
  end;
  raise exception 'EXPENSE CHECKS TEST FAILED (expected rejection): %', what;
end $$;
-- create_expense_with_splits call in G1, paid by A, with the given amount and splits (A, B shares).
create function ec_test.create_sql(p_amount text, p_splits text) returns text language sql stable as $$
  select format($f$select public.create_expense_with_splits(
      jsonb_build_object('group_id', %L, 'paid_by', %L, 'description', 'QA test', 'amount', %s, 'currency', 'USD',
                         'exchange_rate_to_usd', 1, 'category', 'general'),
      %L::jsonb)$f$, ec_test.id('G1'), ec_test.id('A'), p_amount, p_splits) $$;
create function ec_test.splits(p_a text, p_b text) returns text language sql stable as $$
  select json_build_array(json_build_object('user_id', ec_test.id('A'), 'amount_owed', p_a::numeric),
                          json_build_object('user_id', ec_test.id('B'), 'amount_owed', p_b::numeric))::text $$;
grant usage on schema ec_test to authenticated;
grant select on all tables in schema ec_test to authenticated;
grant execute on all functions in schema ec_test to authenticated;

insert into auth.users (id, email)
  select v, lower(k) || '-ec-' || substr(v::text, 1, 8) || '@example.invalid' from ec_test.ids where k in ('A', 'B', 'C');
insert into public.profiles (id, full_name) select v, 'Ec ' || k from ec_test.ids where k in ('A', 'B', 'C');
insert into public.groups (id, name, created_by) values (ec_test.id('G1'), 'QA G1', ec_test.id('A'));
insert into public.group_members (group_id, user_id, status) values
  (ec_test.id('G1'), ec_test.id('A'), 'accepted'), (ec_test.id('G1'), ec_test.id('B'), 'accepted');

select ec_test.act_as('A');

-- 1. Bad input is rejected with a clear message.
select ec_test.check(ec_test.must_fail(ec_test.create_sql('null', ec_test.splits('5', '5')), 'null amount')
  = 'The amount must be a positive number', 'null amount');
select ec_test.check(ec_test.must_fail(ec_test.create_sql('0', ec_test.splits('0', '0')), 'zero amount')
  = 'The amount must be a positive number', 'zero amount');
select ec_test.check(ec_test.must_fail(ec_test.create_sql('-10', ec_test.splits('-5', '-5')), 'negative amount')
  = 'The amount must be a positive number', 'negative amount');
select ec_test.check(ec_test.must_fail(ec_test.create_sql('10', ec_test.splits('1000', '-990')), 'negative split')
  = 'Split amounts must be zero or more', 'negative split');
select ec_test.check(ec_test.must_fail(ec_test.create_sql('10',
    json_build_array(json_build_object('user_id', ec_test.id('A'), 'amount_owed', 5),
                     json_build_object('user_id', ec_test.id('A'), 'amount_owed', 5))::text), 'duplicate person')
  = 'Each person can appear only once in a split', 'duplicate person');
select ec_test.check(ec_test.must_fail(ec_test.create_sql('10',
    json_build_array(json_build_object('user_id', null, 'amount_owed', 10))::text), 'split without person')
  = 'Every split needs a person', 'null user');

-- 2. Valid input still saves, and the split-total check still applies.
create temp table ec_saved on commit drop as
  select (public.create_expense_with_splits(
    jsonb_build_object('group_id', ec_test.id('G1'), 'paid_by', ec_test.id('A'), 'description', 'QA ok', 'amount', 10,
                       'currency', 'USD', 'exchange_rate_to_usd', 1, 'category', 'general',
                       'receipt_path', ec_test.id('G1')::text || '/' || ec_test.id('R1')::text || '.jpg'),
    ec_test.splits('5', '5')::jsonb) ->> 'id')::bigint as id;
select ec_test.check((select count(*) from public.expense_splits where expenses_id = (select id from ec_saved)) = 2, 'saved with 2 splits');
select ec_test.check(ec_test.must_fail(ec_test.create_sql('10', ec_test.splits('5', '4')), 'unbalanced')
  like 'Splits (9) do not add up%', 'split total still checked');

-- 3. Update has the same checks.
select ec_test.check(ec_test.must_fail(format($f$select public.update_expense_with_splits(%s,
    jsonb_build_object('paid_by', %L, 'description', 'QA ok', 'amount', 10, 'currency', 'USD', 'exchange_rate_to_usd', 1),
    %L::jsonb)$f$, (select id from ec_saved), ec_test.id('A'), ec_test.splits('15', '-5')), 'update negative split')
  = 'Split amounts must be zero or more', 'update negative split');
select ec_test.check(ec_test.must_fail(format($f$select public.update_expense_with_splits(%s,
    jsonb_build_object('paid_by', %L, 'description', 'QA ok', 'amount', null, 'currency', 'USD', 'exchange_rate_to_usd', 1),
    %L::jsonb)$f$, (select id from ec_saved), ec_test.id('A'), ec_test.splits('5', '5')), 'update null amount')
  = 'The amount must be a positive number', 'update null amount');

-- 4. Table constraints back the RPC checks.
reset role;
select ec_test.check(ec_test.must_fail(format('update public.expenses set amount = 0 where id = %s', (select id from ec_saved)), 'zero amount row') = 'check', 'amount constraint');
select ec_test.check(ec_test.must_fail(format('update public.expense_splits set amount_owed = -1 where expenses_id = %s', (select id from ec_saved)), 'negative split row') = 'check', 'split constraint');
select ec_test.check(ec_test.must_fail(format('insert into public.expense_splits (expenses_id, user_id, amount_owed) values (%s, %L, 0)', (select id from ec_saved), ec_test.id('A')), 'duplicate split row') = 'unique', 'unique split');

-- 5. Deleting the group lets the owner remove its receipt photos, and nobody else.
select ec_test.act_as('A');
select ec_test.check(not public._may_delete_receipt(ec_test.id('G1')::text || '/' || ec_test.id('R1')::text || '.jpg'), 'nothing recorded before delete');
select ec_test.check(public.delete_group(ec_test.id('G1')) = array[ec_test.id('G1')::text || '/' || ec_test.id('R1')::text || '.jpg'], 'paths returned');
select ec_test.check(public._may_delete_receipt(ec_test.id('G1')::text || '/' || ec_test.id('R1')::text || '.jpg'), 'owner may delete after group is gone');
select ec_test.check(not public._may_delete_receipt(ec_test.id('G1')::text || '/' || ec_test.id('R2')::text || '.jpg'), 'only recorded paths');
reset role;
select ec_test.act_as('B');
select ec_test.check(not public._may_delete_receipt(ec_test.id('G1')::text || '/' || ec_test.id('R1')::text || '.jpg'), 'other member may not');
reset role;
select ec_test.act_as('C');
select ec_test.check(ec_test.must_fail('select count(*) from public.receipt_deletions', 'read receipt_deletions') = 'rls', 'table not readable');
reset role;

-- 6. Privileges and policy wiring.
select ec_test.check(not has_function_privilege('authenticated', 'public._check_expense_input(numeric, jsonb)', 'execute'), 'check helper private');
select ec_test.check(not has_function_privilege('anon', 'public._may_delete_receipt(text)', 'execute'), 'anon cannot call');
select ec_test.check(has_function_privilege('authenticated', 'public._may_delete_receipt(text)', 'execute'), 'policy helper callable');
select ec_test.check((select qual from pg_policies where schemaname = 'storage' and tablename = 'objects'
  and policyname = 'Group members delete receipts') like '%_may_delete_receipt%', 'storage policy uses helper');

select 'ALL EXPENSE CHECKS TESTS PASSED' as result;
rollback;
