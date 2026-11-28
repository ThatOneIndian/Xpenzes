-- Tests for migrations/20261127130000_pair_breakdown.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261127130000_pair_breakdown.sql' \
--     supabase/tests/pair_breakdown_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- Cast: A, B and C share G; D is in nothing. Between A (debtor) and B (creditor):
--   t1 B paid $30, A's share 10     → A owes 10
--   t2 A settled $10 to B           → even
--   t3 B paid $50, A's share 20     → A owes 20
--   t4 A paid $14, B's share 7      → A owes 13
--   t5 B paid ¥3000, A's share 1000 → A owes ¥1000 too
-- Open now: USD 13.00 (t3, t4) and JPY 1000 (t5).

begin;

-- >>> MIGRATION <<<

create schema pb_test;
create table pb_test.ids (k text primary key, v uuid);
insert into pb_test.ids values ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('C', gen_random_uuid()),
  ('D', gen_random_uuid()), ('G', gen_random_uuid());
create function pb_test.id(p text) returns uuid language sql stable as $$ select v from pb_test.ids where k = p $$;
create function pb_test.act_as(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pb_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', pb_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function pb_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'PAIR BREAKDOWN TEST FAILED: %', what; end if; end $$;
-- Expense in G, created as the payer, then pinned to a fixed time.
create function pb_test.add(p_payer text, p_desc text, p_amount numeric, p_cur text, p_rate numeric, p_cat text,
                            p_other text, p_share numeric, p_at timestamptz) returns void language plpgsql as $$
declare v_id bigint;
begin
  perform pb_test.act_as(p_payer);
  v_id := (public.create_expense_with_splits(
    jsonb_build_object('group_id', pb_test.id('G'), 'paid_by', pb_test.id(p_payer), 'description', p_desc,
                       'amount', p_amount, 'currency', p_cur, 'exchange_rate_to_usd', p_rate, 'category', p_cat),
    jsonb_build_array(jsonb_build_object('user_id', pb_test.id(p_other), 'amount_owed', p_share),
                      jsonb_build_object('user_id', pb_test.id(p_payer), 'amount_owed', p_amount - p_share))) ->> 'id')::bigint;
  execute 'reset role';
  update public.expenses set created_at = p_at where id = v_id;
end $$;
grant usage on schema pb_test to authenticated;
grant select on all tables in schema pb_test to authenticated;
grant execute on all functions in schema pb_test to authenticated;

insert into auth.users (id, email)
  select v, lower(k) || '-pb-' || substr(v::text, 1, 8) || '@example.invalid' from pb_test.ids where k <> 'G';
insert into public.profiles (id, full_name) select v, 'Pb ' || k from pb_test.ids where k <> 'G';
insert into public.groups (id, name, created_by) values (pb_test.id('G'), 'QA G', pb_test.id('A'));
insert into public.group_members (group_id, user_id, status)
  select pb_test.id('G'), v, 'accepted' from pb_test.ids where k in ('A', 'B', 'C');

select pb_test.add('B', 'QA t1', 30, 'USD', 1, 'food', 'A', 10, '2026-01-01');
select pb_test.add('A', 'QA t2 settle', 10, 'USD', 1, 'settlement', 'B', 10, '2026-01-02');
select pb_test.add('B', 'QA t3', 50, 'USD', 1, 'food', 'A', 20, '2026-01-03');
select pb_test.add('A', 'QA t4', 14, 'USD', 1, 'food', 'B', 7, '2026-01-04');
select pb_test.add('B', 'QA t5', 3000, 'JPY', 0.0064, 'transport', 'A', 1000, '2026-01-05');
-- An expense with C only must not appear.
select pb_test.add('C', 'QA other', 9, 'USD', 1, 'food', 'A', 3, '2026-01-06');

select pb_test.act_as('A');
create temp table bd as select * from public.get_pair_breakdown(pb_test.id('G'), pb_test.id('A'), pb_test.id('B'));
create temp table debts as select * from public.get_pair_debts(array[pb_test.id('G')])
  where debtor_id = pb_test.id('A') and creditor_id = pb_test.id('B');
reset role;

select pb_test.check((select count(*) from bd) = 5, 'five rows between A and B');
select pb_test.check((select string_agg(description, ',' order by created_at) from bd where since_even) = 'QA t3,QA t4,QA t5',
  'since last even: t3, t4 (USD) and t5 (JPY)');
select pb_test.check((select array_agg(amount::numeric order by created_at) from bd) = array[10, -10, 20, -7, 1000]::numeric[],
  'signed from the debtor''s side');
-- The open rows add up to get_pair_debts' per-currency breakdown, exactly.
select pb_test.check((select sum(amount::numeric) from bd where since_even and currency = 'USD')
  = (select (breakdown ->> 'USD')::numeric from debts), 'USD rows = debt''s USD part');
select pb_test.check((select sum(amount::numeric) from bd where since_even and currency = 'JPY')
  = (select (breakdown ->> 'JPY')::numeric from debts), 'JPY rows = debt''s JPY part');
-- Swapping the pair flips every sign.
select pb_test.act_as('B');
select pb_test.check((select sum(amount::numeric) from public.get_pair_breakdown(pb_test.id('G'), pb_test.id('B'), pb_test.id('A'))
  where currency = 'USD') = -13, 'reverse direction is negative');
reset role;
-- Another member sees the same rows; an outsider sees none.
select pb_test.act_as('C');
select pb_test.check((select count(*) from public.get_pair_breakdown(pb_test.id('G'), pb_test.id('A'), pb_test.id('B'))) = 5, 'member sees it');
reset role;
select pb_test.act_as('D');
select pb_test.check((select count(*) from public.get_pair_breakdown(pb_test.id('G'), pb_test.id('A'), pb_test.id('B'))) = 0, 'outsider sees nothing');
reset role;
select pb_test.check(not has_function_privilege('anon', 'public.get_pair_breakdown(uuid, uuid, uuid)', 'execute'), 'anon cannot call');

select 'ALL PAIR BREAKDOWN TESTS PASSED' as result;
rollback;
