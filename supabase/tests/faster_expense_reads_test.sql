-- Tests for migrations/20261226120000_faster_expense_reads.sql. One transaction, ends in ROLLBACK.
--
--   supabase/tests/local/run.sh \
--     supabase/tests/faster_expense_reads_test.sql:supabase/migrations/20261226120000_faster_expense_reads.sql
--
-- Everyone must see exactly the expenses and splits the old per-row functions allowed.

begin;

-- >>> MIGRATION <<<

create schema fr_test;
create table fr_test.ids (k text primary key, v uuid);
insert into fr_test.ids select k, gen_random_uuid()
  from unnest(array['A', 'B', 'P', 'X', 'g_trip', 'g_flat', 'g_other']) k;
create function fr_test.id(p text) returns uuid language sql stable as $$ select v from fr_test.ids where k = p $$;
create function fr_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'FASTER READS TEST FAILED: %', what; end if; end $$;
create function fr_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlstate; end $$;
create function fr_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', fr_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', fr_test.id(p)::text, true);
  set local role authenticated;
end $$;
-- What the caller sees, by name: 'trip1,trip2'.
create function fr_test.seen() returns text language sql as $$
  select coalesce(string_agg(description, ',' order by description), '') from public.expenses where description like 'fr\_%' $$;
create function fr_test.seen_splits() returns bigint language sql as $$
  select count(*) from public.expense_splits s where s.user_id in (select v from fr_test.ids) $$;
grant usage on schema fr_test to authenticated, anon;
grant select on all tables in schema fr_test to authenticated, anon;
grant execute on all functions in schema fr_test to authenticated, anon;

insert into auth.users (id, email)
  select v, lower(k) || '-fr-' || substr(v::text, 1, 8) || '@example.invalid' from fr_test.ids where k not like 'g\_%';
insert into public.profiles (id, full_name, username)
  select v, 'Fr ' || k, 'fr_' || lower(k) || '_' || substr(v::text, 1, 6) from fr_test.ids where k not like 'g\_%';
insert into public.groups (id, name, created_by, is_direct) values
  (fr_test.id('g_trip'), 'Trip', fr_test.id('A'), false),
  (fr_test.id('g_flat'), 'Flat', fr_test.id('B'), false),
  (fr_test.id('g_other'), 'Other', fr_test.id('X'), false);
-- A and B share the trip, P is only invited; B is alone in the flat; X is a stranger to both.
insert into public.group_members (group_id, user_id, status) values
  (fr_test.id('g_trip'), fr_test.id('A'), 'accepted'), (fr_test.id('g_trip'), fr_test.id('B'), 'accepted'),
  (fr_test.id('g_trip'), fr_test.id('P'), 'pending'),
  (fr_test.id('g_flat'), fr_test.id('B'), 'accepted'),
  (fr_test.id('g_other'), fr_test.id('X'), 'accepted');
insert into public.expenses (group_id, paid_by, description, amount, currency, exchange_rate_to_usd) values
  (fr_test.id('g_trip'), fr_test.id('A'), 'fr_trip1', 10, 'USD', 1),
  (fr_test.id('g_trip'), fr_test.id('B'), 'fr_trip2', 20, 'USD', 1),
  (fr_test.id('g_flat'), fr_test.id('B'), 'fr_flat', 30, 'USD', 1),
  (fr_test.id('g_other'), fr_test.id('X'), 'fr_other', 40, 'USD', 1);
insert into public.expense_splits (expenses_id, user_id, amount_owed)
  select e.id, m.user_id, 5 from public.expenses e
  join public.group_members m on m.group_id = e.group_id and m.status = 'accepted'
  where e.description like 'fr\_%';

select fr_test.act('A');
select fr_test.check(fr_test.seen() = 'fr_trip1,fr_trip2' and fr_test.seen_splits() = 4, 'A sees the trip only');
select fr_test.check((select count(*) from public.get_pair_debts()) = 0, 'equal shares: nobody owes anything');
select fr_test.act('B');
select fr_test.check(fr_test.seen() = 'fr_flat,fr_trip1,fr_trip2' and fr_test.seen_splits() = 5, 'B sees the trip and the flat');
select fr_test.act('P');
select fr_test.check(fr_test.seen() = '' and fr_test.seen_splits() = 0, 'an invited person sees nothing');
select fr_test.act('X');
select fr_test.check(fr_test.seen() = 'fr_other' and fr_test.seen_splits() = 1, 'a stranger sees only their own group');

-- For every person, the same rows as the old rule.
reset role;
do $$
declare p text; n_old bigint; n_new bigint;
begin
  foreach p in array array['A', 'B', 'P', 'X'] loop
    perform fr_test.act(p);
    select count(*) into n_new from public.expense_splits;
    reset role;
    select count(*) into n_old from public.expense_splits where public._can_view_expense(expenses_id);
    perform fr_test.check(n_old = n_new, p || ': same splits as the old rule');
    perform fr_test.act(p);
    select count(*) into n_new from public.expenses;
    reset role;
    select count(*) into n_old from public.expenses where public._is_group_member(group_id, auth.uid());
    perform fr_test.check(n_old = n_new, p || ': same expenses as the old rule');
  end loop;
end $$;

-- Accepting shows the expenses; leaving hides them again.
update public.group_members set status = 'accepted' where group_id = fr_test.id('g_trip') and user_id = fr_test.id('P');
select fr_test.act('P');
select fr_test.check(fr_test.seen() = 'fr_trip1,fr_trip2' and fr_test.seen_splits() = 4, 'accepted: sees the trip');
reset role;
delete from public.group_members where group_id = fr_test.id('g_trip') and user_id = fr_test.id('P');
select fr_test.act('P');
select fr_test.check(fr_test.seen() = '' and fr_test.seen_splits() = 0, 'gone from the group: sees nothing');

-- Still read-only for clients, and closed to people who aren't signed in.
select fr_test.act('A');
select fr_test.check(fr_test.fails('insert into public.expense_splits (expenses_id, user_id, amount_owed) select id, paid_by, 1 from public.expenses limit 1')
  = '42501', 'no direct split inserts');
reset role;
select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
set local role anon;
select fr_test.check(fr_test.fails('select * from public._my_group_ids()') = '42501', 'signed out: no group ids');
select fr_test.check(fr_test.fails('select * from public._my_expense_ids()') = '42501', 'signed out: no expense ids');
reset role;

select 'ALL FASTER READS TESTS PASSED' as result;
rollback;
