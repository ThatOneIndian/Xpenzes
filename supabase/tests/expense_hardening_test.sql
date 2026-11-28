-- Tests for migrations/20261128120000_expense_hardening.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261128120000_expense_hardening.sql' \
--     supabase/tests/expense_hardening_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- Cast: A owns G (with B) and H (with D, a deleted account that joined first, then L). V owns GV.

begin;

-- >>> MIGRATION <<<

create schema eh_test;
create table eh_test.ids (k text primary key, v uuid);
insert into eh_test.ids values ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('D', gen_random_uuid()),
  ('L', gen_random_uuid()), ('V', gen_random_uuid()), ('G', gen_random_uuid()), ('H', gen_random_uuid()),
  ('GV', gen_random_uuid()), ('S', gen_random_uuid()), ('R', gen_random_uuid());
create function eh_test.id(p text) returns uuid language sql stable as $$ select v from eh_test.ids where k = p $$;
create function eh_test.act_as(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', eh_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', eh_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function eh_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'HARDENING TEST FAILED: %', what; end if; end $$;
create function eh_test.must_fail(p_sql text, what text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when raise_exception then return sqlerrm;
            when check_violation then return 'check';
  end;
  raise exception 'HARDENING TEST FAILED (expected rejection): %', what;
end $$;
-- An expense in G paid by A, split A/B, with an optional receipt path and currency.
create function eh_test.add_sql(p_path text, p_cur text, p_amount numeric, p_rate numeric) returns text language sql stable as $$
  select format($f$select public.create_expense_with_splits(
    jsonb_build_object('group_id', %L, 'paid_by', %L, 'description', 'QA', 'amount', %s, 'currency', %L,
                       'exchange_rate_to_usd', %s, 'receipt_path', %L),
    jsonb_build_array(jsonb_build_object('user_id', %L, 'amount_owed', %s),
                      jsonb_build_object('user_id', %L, 'amount_owed', %s)))$f$,
    eh_test.id('G'), eh_test.id('A'), p_amount, p_cur, p_rate, p_path,
    eh_test.id('A'), p_amount / 2, eh_test.id('B'), p_amount / 2) $$;
grant usage on schema eh_test to authenticated;
grant select on all tables in schema eh_test to authenticated;
grant execute on all functions in schema eh_test to authenticated;

insert into auth.users (id, email)
  select v, lower(k) || '-eh-' || substr(v::text, 1, 8) || '@example.invalid' from eh_test.ids where k in ('A','B','D','L','V');
insert into public.profiles (id, full_name) select v, 'Eh ' || k from eh_test.ids where k in ('A','B','D','L','V');
insert into public.groups (id, name, created_by) values
  (eh_test.id('G'), 'QA G', eh_test.id('A')), (eh_test.id('H'), 'QA H', eh_test.id('A')), (eh_test.id('GV'), 'QA GV', eh_test.id('V'));
insert into public.group_members (group_id, user_id, status) values
  (eh_test.id('G'), eh_test.id('A'), 'accepted'), (eh_test.id('G'), eh_test.id('B'), 'accepted'),
  (eh_test.id('GV'), eh_test.id('V'), 'accepted');
-- H: A, then D (deleted later), then L. D has the lower membership id.
insert into public.group_members (group_id, user_id, status) values (eh_test.id('H'), eh_test.id('A'), 'accepted');
insert into public.group_members (group_id, user_id, status) values (eh_test.id('H'), eh_test.id('D'), 'accepted');
insert into public.group_members (group_id, user_id, status) values (eh_test.id('H'), eh_test.id('L'), 'accepted');

-- 1. Receipt paths must be in the expense's own group folder.
select eh_test.act_as('A');
select eh_test.check(eh_test.must_fail(eh_test.add_sql(eh_test.id('GV')::text || '/' || eh_test.id('R')::text || '.jpg', 'USD', 10, 1),
  'other group''s photo') = 'The receipt photo must belong to this group', 'foreign path rejected');
select eh_test.check(eh_test.must_fail(eh_test.add_sql(eh_test.id('G')::text || '/../x.jpg', 'USD', 10, 1),
  'malformed path') = 'The receipt photo must belong to this group', 'malformed path rejected');
select eh_test.check(eh_test.must_fail(eh_test.add_sql(eh_test.id('G')::text || '/' || eh_test.id('R')::text || '.jpg/../../x.jpg', 'USD', 10, 1),
  'traversal') = 'The receipt photo must belong to this group', 'traversal rejected');
do $$ begin execute eh_test.add_sql(eh_test.id('G')::text || '/' || eh_test.id('R')::text || '.jpg', 'USD', 10, 1); end $$;
do $$ begin execute eh_test.add_sql(null, 'JPY', 2000, 0.0064); end $$;
-- Update can't point at another group's photo either.
select eh_test.check(eh_test.must_fail(format($f$select public.update_expense_with_splits(%s,
    jsonb_build_object('paid_by', %L, 'description', 'QA', 'amount', 10, 'currency', 'USD', 'exchange_rate_to_usd', 1, 'receipt_path', %L),
    jsonb_build_array(jsonb_build_object('user_id', %L, 'amount_owed', 5), jsonb_build_object('user_id', %L, 'amount_owed', 5)))$f$,
    (select id from public.expenses where group_id = eh_test.id('G') and currency = 'USD'), eh_test.id('A'),
    eh_test.id('GV')::text || '/' || eh_test.id('S')::text || '.jpg', eh_test.id('A'), eh_test.id('B')), 'update foreign path')
  = 'The receipt photo must belong to this group', 'update foreign path rejected');
reset role;
select eh_test.check(eh_test.must_fail(format('update public.expenses set receipt_path = %L where group_id = %L',
  eh_test.id('GV')::text || '/' || eh_test.id('S')::text || '.jpg', eh_test.id('G')), 'direct write') = 'check', 'table CHECK');

-- 2. Notifications: currency decimals and group_id.
select eh_test.check((select message from public.notifications where user_id = eh_test.id('B') and type = 'expense'
  and message like '%JPY') like '%your share is 1000 JPY', 'JPY share has no decimals');
select eh_test.check((select message from public.notifications where user_id = eh_test.id('B') and type = 'expense'
  and message like '%USD') like '%your share is 5.00 USD', 'USD share keeps cents');
select eh_test.check((select bool_and(group_id = eh_test.id('G')) from public.notifications
  where user_id = eh_test.id('B') and type = 'expense'), 'expense notifications carry the group');

-- 3. Error messages name the creator too. (Look the id up before acting as V, who can't see it.)
create temp table eh_usd on commit drop as select id from public.expenses where group_id = eh_test.id('G') and currency = 'USD';
grant select on eh_usd to authenticated;
select eh_test.act_as('V');
select eh_test.check(eh_test.must_fail(format('select public.delete_expense(%s)', (select id from eh_usd)), 'outsider delete')
  = 'Only the person who added it, the person who paid, or the group owner can delete this expense', 'delete message');
reset role;

-- 5. Breakdown between a person and themselves is empty.
select eh_test.act_as('A');
select eh_test.check((select count(*) from public.get_pair_breakdown(eh_test.id('G'), eh_test.id('A'), eh_test.id('A'))) = 0, 'self breakdown empty');
reset role;

-- 4. Account deletion. D is already deleted but still a member of H (as "Deleted user").
update auth.users set deleted_at = now() where id = eh_test.id('D');
-- A recurring expense in GV that splits with A, stored with an uppercase id.
insert into public.recurring_expenses (group_id, created_by, paid_by, description, amount, currency, exchange_rate_to_usd, category, splits, frequency, next_run)
values (eh_test.id('GV'), eh_test.id('V'), eh_test.id('V'), 'QA weekly', 10, 'USD', 1, 'general',
        jsonb_build_array(jsonb_build_object('user_id', upper(eh_test.id('A')::text), 'amount_owed', 5)), 'weekly', current_date + 7);
-- A second group, J, where A's only fellow member is the deleted D: it should be deleted with A.
insert into eh_test.ids values ('J', gen_random_uuid());
insert into public.groups (id, name, created_by) values (eh_test.id('J'), 'QA J', eh_test.id('A'));
insert into public.group_members (group_id, user_id, status) values
  (eh_test.id('J'), eh_test.id('A'), 'accepted'), (eh_test.id('J'), eh_test.id('D'), 'accepted');

-- Google-style confirmation (no password on the test user): A's email, read before switching role.
create temp table eh_email on commit drop as select email from auth.users where id = eh_test.id('A');
grant select on eh_email to authenticated;
select eh_test.act_as('A');
select eh_test.check(public.delete_my_account((select email from eh_email)) = 'deleted', 'A deleted');
reset role;
select eh_test.check(not exists (select 1 from public.groups where id = eh_test.id('J')), 'group with only a deleted member is removed');
select eh_test.check((select created_by from public.groups where id = eh_test.id('H')) = eh_test.id('L'), 'H goes to L, not deleted D');
select eh_test.check((select created_by from public.groups where id = eh_test.id('G')) = eh_test.id('B'), 'G goes to B');
select eh_test.check(not exists (select 1 from public.recurring_expenses where group_id = eh_test.id('GV')), 'uppercase recurring split removed');

-- Privileges.
select eh_test.check(not has_function_privilege('authenticated', 'public._valid_receipt_path(uuid, text)', 'execute'), 'helper private');

select 'ALL HARDENING TESTS PASSED' as result;
rollback;
