-- Runs every computePairDebts case from shared/fixtures/balances.json against get_pair_debts,
-- plus an RLS check, in one transaction that ends in ROLLBACK. Run from the repo root as postgres:
--
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f supabase/tests/get_pair_debts_test.sql
--
-- Needs migrations/20261117140000_get_pair_debts.sql applied (or pasted at the marker below).
-- Fixture names ("alex", "g1") become uuids via md5, prefixed per case so cases never mix.

\set fixture `cat shared/fixtures/balances.json`

begin;

-- >>> MIGRATION <<<

-- psql doesn't substitute variables inside dollar-quoted bodies, so hand the fixture over
-- through a transaction-local setting.
select set_config('test.fixture', :'fixture', true);

create function pg_temp.fx_uuid(p_case int, p_name text) returns uuid language sql immutable
as $$ select md5('pair-debts-test/' || p_case || '/' || p_name)::uuid $$;

do $test$
declare
  v_fixture jsonb := current_setting('test.fixture')::jsonb;
  v_case jsonb;
  v_i int := 0;
  v_name text;
  v_groups uuid[];
  v_expected jsonb;
  v_actual jsonb;
  v_exp jsonb;
  v_act jsonb;
  v_found boolean;
  v_key text;
begin
  for v_case in select * from jsonb_array_elements(v_fixture -> 'computePairDebts') loop
    v_i := v_i + 1;
    v_name := v_case ->> 'name';

    -- People (every payer and split user) -> auth.users + profiles
    insert into auth.users (id, email)
    select distinct pg_temp.fx_uuid(v_i, n), 'pair-debts-' || v_i || '-' || n || '@example.invalid'
    from (select e ->> 'paid_by' as n from jsonb_array_elements(v_case -> 'expenses') e
          union select s ->> 'user_id' from jsonb_array_elements(v_case -> 'splits') s
          union select p ->> 'user_id' from jsonb_array_elements(v_case -> 'expenses') e, jsonb_array_elements(e -> 'payers') p) people
    on conflict do nothing;
    insert into public.profiles (id, full_name)
    select distinct pg_temp.fx_uuid(v_i, n), n
    from (select e ->> 'paid_by' as n from jsonb_array_elements(v_case -> 'expenses') e
          union select s ->> 'user_id' from jsonb_array_elements(v_case -> 'splits') s
          union select p ->> 'user_id' from jsonb_array_elements(v_case -> 'expenses') e, jsonb_array_elements(e -> 'payers') p) people
    on conflict do nothing;

    -- Groups
    select array_agg(distinct pg_temp.fx_uuid(v_i, e ->> 'group_id'))
      into v_groups from jsonb_array_elements(v_case -> 'expenses') e;
    insert into public.groups (id, name)
    select g, 'fixture' from unnest(v_groups) g on conflict do nothing;

    -- Expenses (ids offset per case) and splits
    insert into public.expenses (id, group_id, paid_by, description, amount, currency, exchange_rate_to_usd, payers)
    select 900000000 + v_i * 1000 + (e ->> 'id')::int,
           pg_temp.fx_uuid(v_i, e ->> 'group_id'),
           pg_temp.fx_uuid(v_i, e ->> 'paid_by'),
           'fixture', (e ->> 'amount')::numeric, e ->> 'currency', (e ->> 'exchange_rate_to_usd')::numeric,
           -- specs/multiple-payers.md (20261222140000)
           (select jsonb_agg(jsonb_build_object('user_id', pg_temp.fx_uuid(v_i, p.value ->> 'user_id'), 'amount_paid', p.value ->> 'amount_paid')
                             order by p.ordinality)
            from jsonb_array_elements(e -> 'payers') with ordinality p)
    from jsonb_array_elements(v_case -> 'expenses') e;
    insert into public.expense_splits (expenses_id, user_id, amount_owed)
    select 900000000 + v_i * 1000 + (s ->> 'expenses_id')::int,
           pg_temp.fx_uuid(v_i, s ->> 'user_id'), (s ->> 'amount_owed')::numeric
    from jsonb_array_elements(v_case -> 'splits') s;

    -- Expected rows, with fixture names mapped to uuids
    select coalesce(jsonb_agg(jsonb_build_object(
             'group_id', pg_temp.fx_uuid(v_i, x ->> 'groupId'),
             'debtor_id', pg_temp.fx_uuid(v_i, x ->> 'debtorId'),
             'creditor_id', pg_temp.fx_uuid(v_i, x ->> 'creditorId'),
             'currency', x -> 'currency',
             'amount', x ->> 'amount',
             'amount_usd', x ->> 'amountUsd',
             'breakdown', x -> 'breakdown')), '[]'::jsonb)
      into v_expected from jsonb_array_elements(v_case -> 'expected') x;

    select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb)
      into v_actual from public.get_pair_debts(v_groups) d;

    if jsonb_array_length(v_actual) <> jsonb_array_length(v_expected) then
      raise exception 'PAIR DEBTS FAILED [%]: expected % rows, got %: %', v_name,
        jsonb_array_length(v_expected), jsonb_array_length(v_actual), v_actual;
    end if;

    for v_exp in select * from jsonb_array_elements(v_expected) loop
      v_found := false;
      for v_act in select * from jsonb_array_elements(v_actual) loop
        if v_act ->> 'group_id' = v_exp ->> 'group_id'
           and v_act ->> 'debtor_id' = v_exp ->> 'debtor_id'
           and v_act ->> 'creditor_id' = v_exp ->> 'creditor_id'
           and (v_act ->> 'currency') is not distinct from (v_exp ->> 'currency')
           and (v_act ->> 'amount')::numeric = (v_exp ->> 'amount')::numeric
           -- amount_usd (only when the fixture states one), to 6 decimal places
           and (v_exp ->> 'amount_usd' is null
                or round((v_act ->> 'amount_usd')::numeric, 6) = round((v_exp ->> 'amount_usd')::numeric, 6)) then
          -- breakdown (only when the fixture states one): same keys, same numeric values
          if v_exp -> 'breakdown' is not null and jsonb_typeof(v_exp -> 'breakdown') = 'object' then
            if (select array_agg(k order by k) from jsonb_object_keys(v_act -> 'breakdown') k)
               is distinct from (select array_agg(k order by k) from jsonb_object_keys(v_exp -> 'breakdown') k) then
              continue;
            end if;
            if exists (select 1 from jsonb_object_keys(v_exp -> 'breakdown') k
                       where (v_act -> 'breakdown' ->> k)::numeric <> (v_exp -> 'breakdown' ->> k)::numeric) then
              continue;
            end if;
          end if;
          v_found := true;
          exit;
        end if;
      end loop;
      if not v_found then
        raise exception 'PAIR DEBTS FAILED [%]: expected % not in %', v_name, v_exp, v_actual;
      end if;
    end loop;

    raise notice 'ok: %', v_name;
  end loop;
end
$test$;

-- RLS: get_pair_debts is SECURITY INVOKER, so an outsider sees nothing from these groups and a
-- member sees their group's debts (case 1: sam owes alex 30 EUR in g1).
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.fx_uuid(1, 'outsider'), 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', pg_temp.fx_uuid(1, 'outsider')::text, true);
set local role authenticated;
do $$ begin
  if exists (select 1 from public.get_pair_debts()) then
    raise exception 'PAIR DEBTS FAILED [rls]: an outsider can see fixture debts';
  end if;
end $$;
reset role;

insert into public.group_members (group_id, user_id, status)
values (pg_temp.fx_uuid(1, 'g1'), pg_temp.fx_uuid(1, 'sam'), 'accepted');
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.fx_uuid(1, 'sam'), 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', pg_temp.fx_uuid(1, 'sam')::text, true);
set local role authenticated;
do $$ begin
  if (select count(*) from public.get_pair_debts()) <> 1 then
    raise exception 'PAIR DEBTS FAILED [rls]: a member should see exactly their group''s one debt';
  end if;
end $$;
reset role;

select 'ALL PAIR DEBT TESTS PASSED' as result;
rollback;
