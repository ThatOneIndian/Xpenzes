-- Tests for migrations/20270102120000_expense_checks_and_repeats.sql.
-- Run with supabase/tests/local/run.sh. Everything is rolled back.
begin;
create schema er_test;
create function er_test.check(ok boolean, label text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'EXPENSE CHECKS TEST FAILED: %', label; end if; end $$;
create function er_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlerrm; end $$;
create table er_test.ids (k text primary key, v uuid default gen_random_uuid());
insert into er_test.ids (k) values ('A'), ('B'), ('C'), ('G'), ('G2');
create function er_test.id(p text) returns uuid language sql as $$ select v from er_test.ids where k = p $$;
insert into auth.users (id, email) select v, lower(k) || '-er@test.invalid' from er_test.ids where k in ('A', 'B', 'C');
insert into public.profiles (id, full_name, username)
  select v, 'Er ' || k, 'er_' || lower(k) || substr(v::text, 1, 6) from er_test.ids where k in ('A', 'B', 'C');
insert into public.groups (id, name, created_by) select v, 'Repeats ' || k, er_test.id('A') from er_test.ids where k in ('G', 'G2');
insert into public.group_members (group_id, user_id, status)
  select g.v, p.v, 'accepted' from er_test.ids g, er_test.ids p where g.k in ('G', 'G2') and p.k in ('A', 'B', 'C');
grant usage on schema er_test to authenticated;
grant select on er_test.ids to authenticated;
select set_config('request.jwt.claims', json_build_object('sub', er_test.id('A'), 'role', 'authenticated')::text, true),
       set_config('request.jwt.claim.sub', er_test.id('A')::text, true);

-- ============================ the day of a monthly repeat ============================
select er_test.check(public._next_month_day('2027-01-31', 31) = '2027-02-28', '31 Jan -> 28 Feb');
select er_test.check(public._next_month_day('2027-02-28', 31) = '2027-03-31', '28 Feb -> 31 Mar');
select er_test.check(public._next_month_day('2028-01-30', 30) = '2028-02-29', 'leap year');
select er_test.check(public._next_month_day('2027-12-15', 15) = '2028-01-15', 'over new year');

create function er_test.repeat(g text, sharer text, payer text default 'A') returns bigint language plpgsql as $$
begin
  perform public.create_expense_with_splits(
    jsonb_build_object('group_id', er_test.id(g), 'paid_by', er_test.id(payer), 'description', 'Rent ' || sharer, 'amount', '30.00',
                       'currency', 'USD', 'exchange_rate_to_usd', '1'),
    jsonb_build_array(jsonb_build_object('user_id', er_test.id('A'), 'amount_owed', '10.00'),
                      jsonb_build_object('user_id', er_test.id(sharer), 'amount_owed', '20.00')), 'monthly');
  return (select max(id) from public.recurring_expenses);
end $$;
select er_test.repeat('G', 'B') as rep \gset
select er_test.check((select anchor_day from public.recurring_expenses where id = :rep) = extract(day from current_date), 'the app needs no change');
update public.recurring_expenses set anchor_day = 31, next_run = date_trunc('month', current_date)::date - 1 where id = :rep;
select public.process_recurring_expenses();
select er_test.check((select next_run from public.recurring_expenses where id = :rep) > current_date
  and (select next_run = (date_trunc('month', next_run) + interval '1 month - 1 day')::date from public.recurring_expenses where id = :rep),
  'the job moves to the last day of the next month');

-- ============================ someone removed ============================
select er_test.repeat('G', 'C') as rep_c \gset
select er_test.repeat('G', 'B', 'C') as rep_paid_c \gset
select er_test.repeat('G2', 'C') as rep_other \gset
delete from public.group_members where group_id = er_test.id('G') and user_id = er_test.id('C');
select er_test.check((select array_agg(id order by id) from public.recurring_expenses where group_id = er_test.id('G')) = array[:rep]::bigint[],
  'repeats with the removed person stop, the other one stays');
select er_test.check(exists (select 1 from public.recurring_expenses where id = :rep_other), 'another group keeps its repeat');
select public.delete_group(er_test.id('G2'));
select er_test.check(exists (select 1 from public.recurring_expenses where id = :rep_other), 'deleting a group keeps repeats for a restore');
select public.restore_group(er_test.id('G2'));
select er_test.check(exists (select 1 from public.recurring_expenses where id = :rep_other), 'and a restore has them');

-- ============================ amounts ============================
create function er_test.add(cur text, amount text, share text, cat text default 'general') returns bigint language sql as $$
  select (public.create_expense_with_splits(
    jsonb_build_object('group_id', er_test.id('G'), 'paid_by', er_test.id('A'), 'description', 'x', 'amount', amount,
                       'currency', cur, 'exchange_rate_to_usd', case when cur = 'JPY' then '0.0065' else '1' end, 'category', cat),
    jsonb_build_array(jsonb_build_object('user_id', er_test.id('B'), 'amount_owed', share))) ->> 'id')::bigint $$;
select er_test.check(er_test.fails($q$select er_test.add('JPY', '100.5', '100.5')$q$) like '%too many decimals%', 'half a yen');
select er_test.check(er_test.fails($q$select er_test.add('JPY', '100', '100.004')$q$) like '%too many decimals%', 'a share with a fraction');
select er_test.check(er_test.fails($q$select er_test.add('USD', '1.005', '1.005')$q$) like '%too many decimals%', 'half a cent');
select er_test.check(er_test.fails($q$select er_test.add('XXX', '1', '1')$q$) is not null, 'unknown currency');
select er_test.check(er_test.fails($q$select er_test.add('JPY', '100', '100')$q$) is null, 'whole yen');
select er_test.check(er_test.fails($q$select er_test.add('JPY', '100.00', '100.00')$q$) is null, 'whole yen written with decimals');
select er_test.check(er_test.fails($q$select er_test.add('USD', '1.25', '1.25')$q$) is null, 'cents');

select er_test.add('USD', '5.00', '5.00', 'settlement') as pay \gset
select er_test.check(er_test.fails(format('update public.expenses set category = ''food'' where id = %s', :pay)) like '%payment%', 'a payment stays a payment');
select er_test.add('USD', '5.00', '5.00') as exp \gset
select er_test.check(er_test.fails(format('update public.expenses set category = ''settlement'' where id = %s', :exp)) like '%payment%', 'an expense stays an expense');
select public.update_expense_with_splits(:exp,
  jsonb_build_object('group_id', er_test.id('G'), 'paid_by', er_test.id('A'), 'description', 'x', 'amount', '700', 'currency', 'JPY',
                     'exchange_rate_to_usd', '0.0065', 'category', 'food'),
  jsonb_build_array(jsonb_build_object('user_id', er_test.id('B'), 'amount_owed', '700')));
select er_test.check((select currency = 'JPY' and amount = 700 from public.expenses where id = :exp), 'editing the currency still works');

select 'ALL EXPENSE CHECKS AND REPEATS TESTS PASSED';
rollback;
