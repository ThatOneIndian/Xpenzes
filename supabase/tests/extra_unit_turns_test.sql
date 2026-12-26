-- Tests for migrations/20261227120000_extra_unit_turns.sql. One transaction, ends in ROLLBACK.
--
--   supabase/tests/local/run.sh \
--     supabase/tests/extra_unit_turns_test.sql:supabase/migrations/20261227120000_extra_unit_turns.sql

begin;

-- >>> MIGRATION <<<

create schema xu_test;
create table xu_test.ids (k text primary key, v uuid);
insert into xu_test.ids select k, gen_random_uuid() from unnest(array['A', 'B', 'C', 'X', 'g', 'g2']) k;
create function xu_test.id(p text) returns uuid language sql stable as $$ select v from xu_test.ids where k = p $$;
create function xu_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'EXTRA UNIT TEST FAILED: %', what; end if; end $$;
create function xu_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', xu_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', xu_test.id(p)::text, true);
  set local role authenticated;
end $$;
-- An expense by A with shares for A, B, C (null = no row).
create function xu_test.add(p_a numeric, p_b numeric, p_c numeric, p_currency text default 'USD', p_category text default 'general',
                            p_group text default 'g', p_pending boolean default false) returns bigint language plpgsql as $$
declare v bigint;
begin
  insert into public.expenses (group_id, paid_by, description, amount, currency, exchange_rate_to_usd, category, is_pending, quoted_amount)
  values (xu_test.id(p_group), xu_test.id('A'), 'xu', coalesce(p_a, 0) + coalesce(p_b, 0) + coalesce(p_c, 0), p_currency,
          case p_currency when 'JPY' then 0.0065 else 1 end, p_category, p_pending, case when p_pending then 1 end)
  returning id into v;
  insert into public.expense_splits (expenses_id, user_id, amount_owed)
  select v, xu_test.id(k), a from (values ('A', p_a), ('B', p_b), ('C', p_c)) t(k, a) where a is not null;
  return v;
end $$;
-- 'A:0.666667 B:-0.333333 ...' for one currency.
create function xu_test.extras(p_currency text default 'USD', p_exclude bigint default null, p_group text default 'g') returns text language sql as $$
  select coalesce(string_agg(i.k || ':' || trim_scale(x.extra::numeric), ' ' order by i.k), '')
  from public.get_extra_units(xu_test.id(p_group), p_exclude) x join xu_test.ids i on i.v = x.user_id
  where x.currency = p_currency $$;
create function xu_test.clear() returns void language sql as $$ delete from public.expenses where group_id = xu_test.id('g') $$;
grant usage on schema xu_test to authenticated, anon;
grant select on all tables in schema xu_test to authenticated, anon;
grant execute on all functions in schema xu_test to authenticated, anon;

insert into auth.users (id, email)
  select v, lower(k) || '-xu-' || substr(v::text, 1, 8) || '@example.invalid' from xu_test.ids where k not like 'g%';
insert into public.profiles (id, full_name, username)
  select v, 'Xu ' || k, 'xu_' || lower(k) || '_' || substr(v::text, 1, 6) from xu_test.ids where k not like 'g%';
insert into public.groups (id, name, created_by, is_direct) values
  (xu_test.id('g'), 'Trip', xu_test.id('A'), false), (xu_test.id('g2'), 'Other', xu_test.id('A'), false);
insert into public.group_members (group_id, user_id, status)
  select xu_test.id('g'), xu_test.id(k), 'accepted' from unnest(array['A', 'B', 'C']) with ordinality t(k, n) order by n;
insert into public.group_members (group_id, user_id, status) values (xu_test.id('g2'), xu_test.id('A'), 'accepted');

select set_config('request.jwt.claims', json_build_object('sub', xu_test.id('A'))::text, true),
       set_config('request.jwt.claim.sub', xu_test.id('A')::text, true);

-- What counts
select xu_test.check(xu_test.extras() = '', 'no expenses, nothing owed');
select xu_test.add(3.34, 3.33, 3.33);
select xu_test.check(xu_test.extras() = 'A:0.666667 B:-0.333333 C:-0.333333', 'one extra cent: ' || xu_test.extras());
select xu_test.add(3.33, 3.34, 3.33);
select xu_test.add(3.33, 3.33, 3.34);
select xu_test.check(xu_test.extras() = 'A:0 B:0 C:0', 'a full round is exactly even: ' || xu_test.extras());
select xu_test.clear();
select xu_test.add(5.00, 5.00, 0);
select xu_test.add(10, 20, 30);
select xu_test.add(1, 1.02, 1.04);
select xu_test.add(1, 1.01, 1.02);
select xu_test.add(3.34, 3.33, null, p_category => 'settlement');
select xu_test.check(xu_test.extras() = '', 'even, custom, chained and settlement shares do not count: ' || xu_test.extras());
select xu_test.add(5.01, 2.51, 2.50);
select xu_test.check(xu_test.extras() = 'B:0.5 C:-0.5', 'equal people inside an uneven split: ' || xu_test.extras());
select xu_test.add(1.01, null, 1.00, p_pending => true);
select xu_test.check(xu_test.extras() = 'A:0.5 B:0.5 C:-1', 'pending counts: ' || xu_test.extras());
select xu_test.clear();
select xu_test.add(334, 333, 333, 'JPY');
select xu_test.check(xu_test.extras() = '' and xu_test.extras('JPY') = 'A:0.666667 B:-0.333333 C:-0.333333', 'currencies are separate, yen are whole');
select xu_test.check(xu_test.extras('JPY', (select max(id) from public.expenses where group_id = xu_test.id('g'))) = '', 'the edited expense is left out');
select xu_test.check(xu_test.extras('JPY', null, 'g2') = '', 'groups are separate');

-- Who may ask
select xu_test.act('B');
select xu_test.check(xu_test.extras('JPY') <> '', 'a member sees it');
reset role;
select xu_test.act('X');
select xu_test.check(xu_test.extras('JPY') = '', 'a stranger sees nothing');
reset role;
select xu_test.check(not has_function_privilege('anon', 'public.get_extra_units(uuid, bigint)', 'execute')
  and not has_function_privilege('authenticated', 'public._extra_units(uuid, bigint)', 'execute')
  and not has_function_privilege('authenticated', 'public._rotate_extra_units(uuid, text, jsonb)', 'execute'), 'grants');

-- Repeating expenses: three weeks behind, so one run creates three and everyone pays once.
select xu_test.clear();
insert into public.recurring_expenses (group_id, created_by, paid_by, description, amount, currency, exchange_rate_to_usd, category, splits, frequency, next_run)
select xu_test.id('g'), xu_test.id('A'), xu_test.id('A'), 'xu rent', 10, 'USD', 1, 'general',
  jsonb_build_array(jsonb_build_object('user_id', xu_test.id('A'), 'amount_owed', '3.34'),
                    jsonb_build_object('user_id', xu_test.id('B'), 'amount_owed', '3.33'),
                    jsonb_build_object('user_id', xu_test.id('C'), 'amount_owed', '3.33')), 'weekly', current_date - 14;
select public.process_recurring_expenses();
select xu_test.check((select string_agg(i.k, '' order by s.expenses_id) from public.expense_splits s
  join public.expenses e on e.id = s.expenses_id join xu_test.ids i on i.v = s.user_id
  where e.group_id = xu_test.id('g') and s.amount_owed = 3.34) = 'ABC', 'repeating: A, B, C take turns');
select xu_test.check((select bool_and(t = 10 and n = 3) from (select sum(s.amount_owed) t, count(*) n from public.expense_splits s
  join public.expenses e on e.id = s.expenses_id where e.group_id = xu_test.id('g') group by e.id) q), 'repeating: totals and rows kept');

-- Rotation leaves everything else alone, zero rows included.
create function xu_test.rotated(p_a numeric, p_b numeric, p_c numeric) returns text language sql as $$
  select string_agg(i.k || ':' || r.amount_owed, ' ' order by i.k)
  from public._rotate_extra_units(xu_test.id('g'), 'USD', jsonb_build_array(
    jsonb_build_object('user_id', xu_test.id('A'), 'amount_owed', p_a), jsonb_build_object('user_id', xu_test.id('B'), 'amount_owed', p_b),
    jsonb_build_object('user_id', xu_test.id('C'), 'amount_owed', p_c))) r join xu_test.ids i on i.v = r.user_id $$;
select xu_test.clear();
select xu_test.add(3.34, 3.33, 3.33);
select xu_test.check(xu_test.rotated(5.01, 2.51, 2.50) = 'A:5.01 B:2.51 C:2.50', 'tie keeps member order');
select xu_test.add(null, 0.51, 0.50);
select xu_test.check(xu_test.rotated(5.01, 2.51, 2.50) = 'A:5.01 B:2.50 C:2.51', 'only the equal pair swaps');
select xu_test.check(xu_test.rotated(5.01, 5.00, 0) = 'A:5.00 B:5.01 C:0', 'zero stays zero: ' || xu_test.rotated(5.01, 5.00, 0));
select xu_test.check(xu_test.rotated(10, 20, 30) = 'A:10 B:20 C:30', 'custom untouched');
select xu_test.check(xu_test.rotated(3.34, 3.34, 3.33) = 'A:3.33 B:3.34 C:3.34', 'two extra cents: ' || xu_test.rotated(3.34, 3.34, 3.33));

select 'extra unit tests passed' as result;
rollback;
