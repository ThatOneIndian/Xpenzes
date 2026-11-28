-- Tests for migrations/20261127120000_expense_created_by.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261127120000_expense_created_by.sql' \
--     supabase/tests/expense_created_by_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- Cast: O owns G; B, P and M are members. B adds an expense paid by P.

begin;

-- >>> MIGRATION <<<

create schema cb_test;
create table cb_test.ids (k text primary key, v uuid);
insert into cb_test.ids values ('O', gen_random_uuid()), ('B', gen_random_uuid()), ('P', gen_random_uuid()),
  ('M', gen_random_uuid()), ('G', gen_random_uuid());
create table cb_test.saved (k text primary key, id bigint);
create function cb_test.id(p text) returns uuid language sql stable as $$ select v from cb_test.ids where k = p $$;
create function cb_test.eid(p text) returns bigint language sql stable as $$ select id from cb_test.saved where k = p $$;
create function cb_test.act_as(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', cb_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', cb_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function cb_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'CREATED_BY TEST FAILED: %', what; end if; end $$;
-- Edit the expense as the current user; returns 'ok' or the error message.
create function cb_test.try_edit(p_key text) returns text language plpgsql as $$
begin
  perform public.update_expense_with_splits(cb_test.eid(p_key),
    jsonb_build_object('paid_by', cb_test.id('P'), 'description', 'QA edited', 'amount', 30, 'currency', 'USD', 'exchange_rate_to_usd', 1),
    jsonb_build_array(jsonb_build_object('user_id', cb_test.id('B'), 'amount_owed', 15),
                      jsonb_build_object('user_id', cb_test.id('P'), 'amount_owed', 15)));
  return 'ok';
exception when raise_exception then return sqlerrm;
end $$;
grant usage on schema cb_test to authenticated;
grant select, insert on all tables in schema cb_test to authenticated;
grant execute on all functions in schema cb_test to authenticated;

insert into auth.users (id, email)
  select v, lower(k) || '-cb-' || substr(v::text, 1, 8) || '@example.invalid' from cb_test.ids where k <> 'G';
insert into public.profiles (id, full_name) select v, 'Cb ' || k from cb_test.ids where k <> 'G';
insert into public.groups (id, name, created_by) values (cb_test.id('G'), 'QA G', cb_test.id('O'));
insert into public.group_members (group_id, user_id, status)
  select cb_test.id('G'), v, 'accepted' from cb_test.ids where k in ('O', 'B', 'P', 'M');

-- Existing rows were backfilled.
select cb_test.check((select count(*) from public.expenses where created_by is null) = 0, 'no expense without a creator');

-- B adds an expense paid by P, and tries to claim O created it: ignored.
select cb_test.act_as('B');
insert into cb_test.saved
select 'E', (public.create_expense_with_splits(
  jsonb_build_object('group_id', cb_test.id('G'), 'paid_by', cb_test.id('P'), 'created_by', cb_test.id('O'),
                     'description', 'QA', 'amount', 20, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', cb_test.id('B'), 'amount_owed', 10),
                    jsonb_build_object('user_id', cb_test.id('P'), 'amount_owed', 10))) ->> 'id')::bigint;
reset role;
select cb_test.check((select created_by from public.expenses where id = cb_test.eid('E')) = cb_test.id('B'), 'creator recorded as the caller');

-- Creator (not payer), payer and owner can edit; a plain member can't.
select cb_test.act_as('B'); select cb_test.check(cb_test.try_edit('E') = 'ok', 'creator can edit'); reset role;
select cb_test.act_as('P'); select cb_test.check(cb_test.try_edit('E') = 'ok', 'payer can edit'); reset role;
select cb_test.act_as('O'); select cb_test.check(cb_test.try_edit('E') = 'ok', 'owner can edit'); reset role;
select cb_test.act_as('M'); select cb_test.check(cb_test.try_edit('E') <> 'ok', 'plain member cannot edit'); reset role;
select cb_test.check((select created_by from public.expenses where id = cb_test.eid('E')) = cb_test.id('B'), 'edits keep the creator');

-- A removed creator can't edit any more.
delete from public.group_members where group_id = cb_test.id('G') and user_id = cb_test.id('B');
select cb_test.act_as('B'); select cb_test.check(cb_test.try_edit('E') <> 'ok', 'removed creator cannot edit'); reset role;
insert into public.group_members (group_id, user_id, status) values (cb_test.id('G'), cb_test.id('B'), 'accepted');

-- The creator can delete.
select cb_test.act_as('B');
select public.delete_expense(cb_test.eid('E'));
reset role;
select cb_test.check(not exists (select 1 from public.expenses where id = cb_test.eid('E')), 'creator deleted it');

-- Recurring runs are created by the rule's creator (B), not the payer (P).
select cb_test.act_as('B');
select public.create_expense_with_splits(
  jsonb_build_object('group_id', cb_test.id('G'), 'paid_by', cb_test.id('P'), 'description', 'QA weekly',
                     'amount', 8, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', cb_test.id('B'), 'amount_owed', 4),
                    jsonb_build_object('user_id', cb_test.id('P'), 'amount_owed', 4)), 'weekly');
reset role;
update public.recurring_expenses set next_run = current_date where group_id = cb_test.id('G');
select public.process_recurring_expenses();
select cb_test.check((select count(*) from public.expenses where group_id = cb_test.id('G') and description = 'QA weekly') = 2, 'recurring run added');
select cb_test.check((select bool_and(created_by = cb_test.id('B')) from public.expenses
  where group_id = cb_test.id('G') and description = 'QA weekly'), 'recurring run created by the rule''s creator');

select 'ALL CREATED_BY TESTS PASSED' as result;
rollback;
