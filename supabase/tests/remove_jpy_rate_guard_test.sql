-- Tests for migrations/20261118120000_remove_jpy_and_rate_guard.sql. One transaction, ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261118120000_remove_jpy_and_rate_guard.sql' \
--     supabase/tests/remove_jpy_rate_guard_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- The marker appears three times: the normal run, a run that must refuse (an unreviewed JPY
-- expense exists), and a re-run that must be a no-op. Prints ALL JPY/RATE TESTS PASSED.

begin;

create schema jr_test;
create function jr_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'JPY/RATE TEST FAILED: %', what; end if; end $$;
-- True if the statement is rejected by the rate CHECK.
create function jr_test.rejected(p_sql text) returns boolean language plpgsql as $$
begin
  begin execute p_sql; exception when check_violation then return true; end;
  return false;
end $$;

-- Cast: A paid, B and C split. Production-like rows, including the 8 reviewed JPY ids.
insert into auth.users (id) values
  ('00000000-0000-0000-0000-00000000000a'), ('00000000-0000-0000-0000-00000000000b'),
  ('00000000-0000-0000-0000-00000000000c');
insert into public.profiles (id, username, full_name) values
  ('00000000-0000-0000-0000-00000000000a', 'jr_a', 'A'), ('00000000-0000-0000-0000-00000000000b', 'jr_b', 'B'),
  ('00000000-0000-0000-0000-00000000000c', 'jr_c', 'C');
insert into public.groups (id, name, created_by) values
  ('00000000-0000-0000-0000-0000000000a1', 'jr', '00000000-0000-0000-0000-00000000000a');

insert into public.expenses (id, group_id, paid_by, description, amount, currency, exchange_rate_to_usd, category)
select v.id, '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', v.d, v.amount, v.cur, v.rate, 'general'
from (values
  (32, 'Sushi', 5000, 'JPY', 1.0), (37, 'Taberu', 250, 'JPY', 1.0), (40, 'Settle', 125, 'JPY', 1.0),
  (49, 'Covid', 100, 'JPY', 1.0), (51, 'Settle', 2500, 'JPY', 1.0), (54, '100', 200, 'JPY', 0.006277),
  (55, 'Sadge', 200, 'JPY', 0.006277), (61, 'Query', 2185, 'JPY', 0.006190),
  (39, 'Ramen', 100, 'EUR', 1.0), (70, 'Dinner', 30, 'USD', 1.0), (71, 'Old', 10, null, 1.0)
) as v(id, d, amount, cur, rate);
insert into public.expense_splits (expenses_id, user_id, amount_owed)
select e.id, u.id, e.amount / 2
from public.expenses e cross join (values ('00000000-0000-0000-0000-00000000000b'::uuid),
                                          ('00000000-0000-0000-0000-00000000000c'::uuid)) u(id)
where e.group_id = '00000000-0000-0000-0000-0000000000a1';

-- >>> MIGRATION <<<

select jr_test.check((select count(*) from public.expenses where upper(currency) = 'JPY') = 0, 'all JPY expenses deleted');
select jr_test.check((select count(*) from public.expense_splits where expenses_id in (32,37,40,49,51,54,55,61)) = 0,
  'JPY splits deleted by cascade');
select jr_test.check((select count(*) from backup.jpy_expenses_20261118) = 8, 'backup has the 8 expenses');
select jr_test.check((select count(*) from backup.jpy_expense_splits_20261118) = 16, 'backup has their 16 splits');
select jr_test.check((select array_agg(id order by id) from public.expenses
                      where group_id = '00000000-0000-0000-0000-0000000000a1') = array[39, 70, 71]::bigint[],
  'EUR, USD and no-currency expenses kept');
select jr_test.check((select count(*) from public.expense_splits where expenses_id in (39, 70, 71)) = 6, 'their splits kept');
select jr_test.check(not has_schema_privilege('authenticated', 'backup', 'usage'), 'backup schema not reachable by app users');

-- Rate guard: rejects implausible rates.
select jr_test.check(jr_test.rejected($$insert into public.expenses (group_id, paid_by, amount, currency, exchange_rate_to_usd)
  values ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', 1000, 'JPY', 1.0)$$), 'JPY at 1.0 rejected');
select jr_test.check(jr_test.rejected($$insert into public.expenses (group_id, paid_by, amount, currency)
  values ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', 1000, 'JPY')$$), 'JPY with default rate rejected');
select jr_test.check(jr_test.rejected($$insert into public.expenses (group_id, paid_by, amount, currency, exchange_rate_to_usd)
  values ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', 1000, 'JPY', 155)$$), 'inverted JPY rate rejected');
select jr_test.check(jr_test.rejected($$insert into public.expenses (group_id, paid_by, amount, currency, exchange_rate_to_usd)
  values ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', 10, 'USD', 1.08)$$), 'USD not at 1 rejected');
select jr_test.check(jr_test.rejected($$insert into public.expenses (group_id, paid_by, amount, currency, exchange_rate_to_usd)
  values ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', 10, 'EUR', 0)$$), 'EUR at 0 rejected');
select jr_test.check(not jr_test.rejected($$insert into public.expenses (group_id, paid_by, amount, currency, exchange_rate_to_usd)
  values ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', 10, 'GBP', null)$$), 'explicit null rate allowed (fallback)');

-- ...and accepts real ones (rows the apps save today).
insert into public.expenses (id, group_id, paid_by, amount, currency, exchange_rate_to_usd) values
  (900, '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', 1500, 'JPY', 0.0064516129032258),
  (901, '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', 20, 'EUR', 1.08),
  (902, '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', 20, 'GBP', 1.27),
  (903, '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', 20, 'USD', 1),
  (904, '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', 20, null, 1);
select jr_test.check(jr_test.rejected($$insert into public.recurring_expenses (group_id, created_by, paid_by, description, amount, currency, exchange_rate_to_usd, category, splits, frequency, next_run)
  values ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000a', 'r', 1000, 'JPY', 1.0, 'general', '[]', 'weekly', current_date)$$),
  'recurring JPY at 1.0 rejected');

-- With an unreviewed JPY expense present (900), the migration must refuse and change nothing.
savepoint changed;
-- Roll back only the failing statement, so LAST_ERROR_MESSAGE is the refusal itself.
\set ON_ERROR_STOP off
\set ON_ERROR_ROLLBACK on
-- >>> MIGRATION <<<
\set ON_ERROR_ROLLBACK off
\set ON_ERROR_STOP on
select :'LAST_ERROR_MESSAGE' like 'JPY expenses changed since review%' as refused \gset
rollback to savepoint changed;
\if :refused
\else
  select jr_test.check(false, 'migration did not refuse an unreviewed JPY expense: ' || :'LAST_ERROR_MESSAGE');
\endif
select jr_test.check(exists (select 1 from public.expenses where id = 900), 'unreviewed JPY expense untouched');
delete from public.expenses where id = 900;

-- >>> MIGRATION <<<

select jr_test.check((select count(*) from backup.jpy_expenses_20261118) = 8, 're-run: backup unchanged');
select jr_test.check(exists (select 1 from pg_constraint where conname = 'expenses_rate_plausible'), 're-run: guard still there');

do $$ begin raise notice 'ALL JPY/RATE TESTS PASSED'; end $$;
rollback;
