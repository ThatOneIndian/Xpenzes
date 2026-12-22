-- Tests for migrations/20261222140000_multiple_payers.sql (specs/multiple-payers.md).
-- One transaction, ends in ROLLBACK.
--
--   supabase/tests/local/run.sh \
--     supabase/tests/multiple_payers_test.sql:supabase/migrations/20261222140000_multiple_payers.sql
--
-- Cast: A owns G; B, C and D are members; X is in no group.

begin;

-- >>> MIGRATION <<<

create schema mp_test;
create table mp_test.ids (k text primary key, v uuid);
insert into mp_test.ids select k, gen_random_uuid() from unnest(array['A', 'B', 'C', 'D', 'X', 'G']) k;
create table mp_test.saved (k text primary key, id bigint);
create function mp_test.id(p text) returns uuid language sql stable as $$ select v from mp_test.ids where k = p $$;
create function mp_test.who(p uuid) returns text language sql stable as $$ select k from mp_test.ids where v = p $$;
create function mp_test.eid(p text) returns bigint language sql stable as $$ select id from mp_test.saved where k = p $$;
create function mp_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', mp_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', mp_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function mp_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'MULTIPLE PAYERS TEST FAILED: %', what; end if; end $$;
create function mp_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlerrm; end $$;
-- 'A:8000,B:4000' -> payers / splits
create function mp_test.payers(p text) returns jsonb language sql stable as $$
  select jsonb_agg(jsonb_build_object('user_id', upper(mp_test.id(split_part(x, ':', 1))::text), 'amount_paid', split_part(x, ':', 2)) order by o)
  from unnest(string_to_array(p, ',')) with ordinality t(x, o) $$;
create function mp_test.splits(p text) returns jsonb language sql stable as $$
  select jsonb_agg(jsonb_build_object('user_id', mp_test.id(split_part(x, ':', 1)), 'amount_owed', split_part(x, ':', 2)) order by o)
  from unnest(string_to_array(p, ',')) with ordinality t(x, o) $$;
create function mp_test.expense(p_desc text, p_amount text, p_payer text, p_payers text default null, p_extra jsonb default '{}')
returns jsonb language sql stable as $$
  select jsonb_build_object('group_id', mp_test.id('G'), 'paid_by', mp_test.id(p_payer), 'description', p_desc, 'amount', p_amount,
                            'currency', 'JPY', 'exchange_rate_to_usd', '0.0065', 'category', 'food', 'payers', mp_test.payers(p_payers)) || p_extra $$;
create function mp_test.add(p_key text, p_expense jsonb, p_splits text) returns void language sql as $$
  insert into mp_test.saved select p_key, (public.create_expense_with_splits(p_expense, mp_test.splits(p_splits)) ->> 'id')::bigint $$;
-- 'C>A 4000 JPY, ...' for the group, sorted
create function mp_test.debts() returns text language sql stable as $$
  select coalesce(string_agg(mp_test.who(debtor_id) || '>' || mp_test.who(creditor_id) || ' ' || amount, ', '
                             order by mp_test.who(debtor_id), mp_test.who(creditor_id)), '')
  from public.get_pair_debts(array[mp_test.id('G')]) $$;
grant usage on schema mp_test to authenticated, anon;
grant select, insert, delete on all tables in schema mp_test to authenticated;
grant execute on all functions in schema mp_test to authenticated, anon;

insert into auth.users (id, email)
  select v, lower(k) || '-mp-' || substr(v::text, 1, 8) || '@example.invalid' from mp_test.ids where k <> 'G';
insert into public.profiles (id, full_name) select v, 'Mp ' || k from mp_test.ids where k <> 'G';
insert into public.groups (id, name, created_by) values (mp_test.id('G'), 'Trip', mp_test.id('A'));
insert into public.group_members (group_id, user_id, status)
  select mp_test.id('G'), v, 'accepted' from mp_test.ids where k in ('A', 'B', 'C', 'D');

-- 1. The owner's example: A 8000, B 4000 of a 12000 dinner for three. C adds it.
select mp_test.act('C');
select mp_test.add('dinner', mp_test.expense('Dinner', '12000', 'A', 'A:8000,B:4000.00'), 'A:4000,B:4000,C:4000,D:0');
select mp_test.check(mp_test.debts() = 'C>A 4000', 'only C owes, and only A: ' || mp_test.debts());
reset role;
select mp_test.check((select payers = jsonb_build_array(
    jsonb_build_object('user_id', mp_test.id('A'), 'amount_paid', '8000'),
    jsonb_build_object('user_id', mp_test.id('B'), 'amount_paid', '4000')) from public.expenses where id = mp_test.eid('dinner')),
  'saved in order, lowercase ids, amounts as plain text');

-- 2. Any payer manages it; someone with only a share doesn't (D here), nor an outsider.
select mp_test.act('B');
select mp_test.check(public._can_manage_expense(mp_test.eid('dinner')), 'the second payer can manage');
select mp_test.act('D');
select mp_test.check(not public._can_manage_expense(mp_test.eid('dinner')), 'D cannot manage');
select mp_test.act('X');
select mp_test.check(not public._can_manage_expense(mp_test.eid('dinner')), 'an outsider cannot manage');
select mp_test.check((select count(*) from public.get_pair_debts()) = 0, 'an outsider sees no debts');

-- 3. Breakdown: signed, listed as paid by whoever is owed; nothing between A and B.
select mp_test.act('A');
select mp_test.check((select string_agg(mp_test.who(paid_by) || ' ' || amount || ' ' || since_even, ',')
  from public.get_pair_breakdown(mp_test.id('G'), mp_test.id('C'), mp_test.id('A'))) = 'A 4000 true', 'breakdown C -> A');
select mp_test.check((select string_agg(mp_test.who(paid_by) || ' ' || amount, ',')
  from public.get_pair_breakdown(mp_test.id('G'), mp_test.id('A'), mp_test.id('C'))) = 'A -4000', 'breakdown reversed');
select mp_test.check((select count(*) from public.get_pair_breakdown(mp_test.id('G'), mp_test.id('B'), mp_test.id('A'))) = 0, 'A and B are even');

-- 4. Older apps (no payers key).
select public.update_expense_with_splits(mp_test.eid('dinner'),
  mp_test.expense('Big dinner', '12000.00', 'A') - 'payers', mp_test.splits('A:3000,B:3000,C:3000,D:3000'));
select mp_test.check((select description = 'Big dinner' and jsonb_array_length(payers) = 2 from public.expenses where id = mp_test.eid('dinner')),
  'an old app keeps the payers when it edits something else');
select mp_test.check(mp_test.debts() = 'C>A 3000, D>A 2000, D>B 1000', 'balances after the old app changed the split: ' || mp_test.debts());
select mp_test.check(mp_test.fails(format('select public.update_expense_with_splits(%s, %L, %L)', mp_test.eid('dinner'),
  mp_test.expense('x', '9000', 'A') - 'payers', mp_test.splits('A:3000,B:3000,C:3000'))) like 'Several people paid for this expense.%', 'old app: amount refused');
select mp_test.check(mp_test.fails(format('select public.update_expense_with_splits(%s, %L, %L)', mp_test.eid('dinner'),
  mp_test.expense('x', '12000', 'B') - 'payers', mp_test.splits('A:12000'))) like 'Several people paid for this expense.%', 'old app: payer refused');
select mp_test.check(mp_test.fails(format('select public.update_expense_with_splits(%s, %L, %L)', mp_test.eid('dinner'),
  mp_test.expense('x', '12000', 'A', null, '{"currency": "TWD", "exchange_rate_to_usd": "0.03"}') - 'payers', mp_test.splits('A:12000')))
  like 'Several people paid for this expense.%', 'old app: currency refused');

-- 5. New app: change the amounts, then back to one payer (explicit null).
select public.update_expense_with_splits(mp_test.eid('dinner'),
  mp_test.expense('Big dinner', '12000', 'A', 'A:6000,B:6000'), mp_test.splits('A:4000,B:4000,C:4000'));
select mp_test.check(mp_test.debts() = 'C>A 2000, C>B 2000', 'even payers: ' || mp_test.debts());
reset role;
select mp_test.check((select changes from public.group_activity where expense_id = mp_test.eid('dinner') order by id desc limit 1)
  = array['payer', 'split'], 'the log says the payer and the split changed');
select mp_test.act('B');
select public.update_expense_with_splits(mp_test.eid('dinner'),
  mp_test.expense('Big dinner', '12000', 'A'), mp_test.splits('A:4000,B:4000,C:4000'));
select mp_test.check(mp_test.debts() = 'B>A 4000, C>A 4000', 'one payer again: ' || mp_test.debts());

-- 6. Debts net across both kinds of expense, and settling clears them.
select mp_test.add('taxi', mp_test.expense('Taxi', '9000', 'B', 'B:8000,C:1000'), 'A:3000,B:3000,C:3000');
select mp_test.check(mp_test.debts() = 'B>A 1000, C>A 4000, C>B 2000', 'netted: ' || mp_test.debts());
select mp_test.add('settle', mp_test.expense('Settlement', '2000', 'C', null, '{"category": "settlement"}'), 'B:2000');
select mp_test.check(mp_test.debts() = 'B>A 1000, C>A 4000', 'settled C -> B: ' || mp_test.debts());
select mp_test.check((select bool_and(not since_even) and count(*) = 2
  from public.get_pair_breakdown(mp_test.id('G'), mp_test.id('C'), mp_test.id('B'))), 'C and B are even after the settlement');

-- 7. Refused.
select mp_test.check(mp_test.fails(format('select public.create_expense_with_splits(%L, %L)', e, mp_test.splits(sp))) like msg, what)
from (values
  (mp_test.expense('x', '100', 'A', 'A:60,B:30'), 'A:100', 'The amounts paid must%', 'amounts below the total'),
  (mp_test.expense('x', '100', 'A', 'A:60,A:40'), 'A:100', 'The amounts paid must%', 'the same person twice'),
  (mp_test.expense('x', '100', 'A', 'A:100,B:0'), 'A:100', 'The amounts paid must%', 'a zero payer'),
  (mp_test.expense('x', '100', 'A', 'A:110,B:-10'), 'A:100', 'The amounts paid must%', 'a negative payer'),
  (mp_test.expense('x', '100', 'C', 'A:60,B:40'), 'A:100', 'The amounts paid must%', 'main payer not among them'),
  (mp_test.expense('x', '100', 'A', 'A:100'), 'A:100', 'The amounts paid must%', 'a list of one'),
  (mp_test.expense('x', '100', 'A', 'A:60,X:40'), 'A:100', 'Every payer must%', 'an outsider paying'),
  (mp_test.expense('x', '100', 'A', 'A:60,B:40', '{"is_pending": true}'), 'A:100', 'A pending expense%', 'pending'),
  (mp_test.expense('x', '100', 'A', 'A:60,B:40', '{"category": "settlement"}'), 'C:100', 'A settlement%', 'settlement'),
  (mp_test.expense('x', '100', 'A', null, '{"payers": {"a": 1}}'), 'A:100', 'The payers must be a list', 'not a list')
) t(e, sp, msg, what);
select mp_test.check(mp_test.fails(format('select public.create_expense_with_splits(%L, %L, %L)',
  mp_test.expense('x', '100', 'A', 'A:60,B:40'), mp_test.splits('A:100'), 'weekly')) like '%can''t repeat', 'repeating');
reset role;
select mp_test.check(mp_test.fails(format('update public.expenses set amount = 1 where id = %s', mp_test.eid('taxi')))
  like '%expenses_payers_valid%', 'the CHECK guards against changing the amount alone');

-- 8. A comment tells every payer (D paid and has no share), not the author.
select mp_test.act('A');
select mp_test.add('gift', mp_test.expense('Gift', '1000', 'A', 'A:700,D:300'), 'B:1000');
insert into public.expense_comments (expense_id, body) values (mp_test.eid('gift'), 'nice');
reset role;
select mp_test.check((select string_agg(mp_test.who(user_id), ',' order by mp_test.who(user_id)) from public.notifications
  where kind = 'comment' and (params ->> 'expense_id')::bigint = mp_test.eid('gift')) = 'B,D', 'comment notifies B and D');

-- 9. Privileges.
select mp_test.check(not has_function_privilege('anon', 'public._multi_payer_debts(jsonb, jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'public._normalize_payers(public.expenses)', 'execute'), 'helpers not exposed');

-- 10. Random expenses: every person's debts add up to exactly paid minus share.
do $$
declare
  v_n int; v_paid numeric[]; v_owed numeric[]; v_total numeric; v_ids uuid[]; v_bad int;
begin
  perform setseed(0.42);
  for i in 1..300 loop
    v_n := 2 + floor(random() * 7)::int;
    select array_agg(gen_random_uuid()) into v_ids from generate_series(1, v_n);
    select array_agg(floor(random() * 5000) / 100) into v_owed from generate_series(1, v_n);
    v_total := (select sum(x) from unnest(v_owed) x) + 1;
    v_owed[1] := v_owed[1] + 1;
    v_paid := array_fill(0::numeric, array[v_n]);
    v_paid[1] := round((v_total * random()::numeric), 2);
    v_paid[v_n] := v_paid[v_n] + v_total - v_paid[1];
    with d as (
      select * from public._multi_payer_debts(
        (select jsonb_agg(jsonb_build_object('user_id', v_ids[k], 'amount_paid', v_paid[k]::text) order by k)
         from generate_series(1, v_n) k where v_paid[k] > 0),
        (select jsonb_agg(jsonb_build_object('user_id', v_ids[k], 'amount_owed', v_owed[k]) order by k) from generate_series(1, v_n) k))
    )
    select count(*) into v_bad from generate_series(1, v_n) k
    where coalesce((select sum(amount) from d where creditor_id = v_ids[k]), 0)
        - coalesce((select sum(amount) from d where debtor_id = v_ids[k]), 0) <> v_paid[k] - v_owed[k];
    if v_bad > 0 or v_n < 2 then raise exception 'MULTIPLE PAYERS TEST FAILED: random case % does not add up', i; end if;
  end loop;
end $$;

select 'ALL MULTIPLE PAYERS TESTS PASSED' as result;
rollback;
