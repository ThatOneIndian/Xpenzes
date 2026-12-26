-- Take turns with the extra cent of an uneven split (2026-12-27, specs/add-expense.md rule 18).
--
--   _extra_units(group, exclude)      how far each member is above (+) or below (-) their exact share
--   get_extra_units(group, exclude)   the same for the apps, members of the group only
--   _rotate_extra_units(...)          gives a repeating expense's extra units to whoever is next
--   process_recurring_expenses()      now uses it (it copied the same splits every time)
--
-- Nothing is stored: it is worked out from the saved splits, so edits, deletes, expenses added by
-- older app versions and everything from before this change count. The split mode isn't saved
-- either, so members of one expense whose shares are within one minor unit of each other are taken
-- to have had the same share: 3.34 / 3.33 / 3.33, or the two singles in 5.01 / 2.51 / 2.50.
-- ASCII only. Tests: tests/extra_unit_turns_test.sql.

create or replace function public._extra_units(p_group_id uuid, p_exclude_expense_id bigint default null)
returns table (user_id uuid, currency text, extra numeric)
language sql stable security definer set search_path to 'public'
as $$
  with shares as (
    select e.id, upper(coalesce(e.currency, 'USD')) as currency, s.user_id,
           s.amount_owed * power(10::numeric, public._currency_decimals(e.currency)) as units
    from public.expenses e
    join public.expense_splits s on s.expenses_id = e.id
    where e.group_id = p_group_id
      and e.id is distinct from p_exclude_expense_id
      and s.amount_owed > 0
      and not public._is_settlement_expense(e.category, e.description)
  ), steps as (
    select *, case when units - lag(units) over (partition by id order by units, user_id) > 1 then 1 else 0 end as step
    from shares
  ), runs as (
    select *, sum(step) over (partition by id order by units, user_id) as run from steps
  ), equal_shares as (
    select *, avg(units) over w as exact, max(units) over w - min(units) over w as spread
    from runs window w as (partition by id, run)
  )
  -- Rounded, so thirds that cancel out are exactly 0 and don't decide who is next.
  select q.user_id, q.currency, round(sum(q.units - q.exact), 6)
  from equal_shares q
  where q.spread = 1
  group by q.user_id, q.currency;
$$;
revoke all on function public._extra_units(uuid, bigint) from public, anon, authenticated;

create or replace function public.get_extra_units(p_group_id uuid, p_exclude_expense_id bigint default null)
returns table (user_id uuid, currency text, extra text)
language sql stable security definer set search_path to 'public'
as $$
  select x.user_id, x.currency, x.extra::text
  from public._extra_units(p_group_id, p_exclude_expense_id) x
  where public._is_group_member(p_group_id, auth.uid());
$$;
revoke all on function public.get_extra_units(uuid, bigint) from public, anon;
grant execute on function public.get_extra_units(uuid, bigint) to authenticated;

-- Members whose shares are one unit apart swap them so the larger ones go to whoever is furthest
-- behind (ties: group member order). Every other share, and the total, stays the same.
create or replace function public._rotate_extra_units(p_group_id uuid, p_currency text, p_splits jsonb)
returns table (user_id uuid, amount_owed numeric)
language sql stable security definer set search_path to 'public'
as $$
  with shares as (
    select (s ->> 'user_id')::uuid as user_id, (s ->> 'amount_owed')::numeric as amount,
           (s ->> 'amount_owed')::numeric * power(10::numeric, public._currency_decimals(p_currency)) as units
    from jsonb_array_elements(p_splits) s
  ), steps as (
    select *, case when units - lag(units) over (order by units, user_id) > 1 then 1 else 0 end as step
    from shares where amount > 0
  ), runs as (
    select *, sum(step) over (order by units, user_id) as run from steps
  ), equal_shares as (
    select *, max(units) over (partition by run) - min(units) over (partition by run) as spread from runs
  ), ranked as (
    select q.user_id, q.amount, q.run,
           row_number() over (partition by q.run order by coalesce(x.extra, 0), m.id nulls last, q.user_id) as turn,
           row_number() over (partition by q.run order by q.amount desc, q.user_id) as size
    from equal_shares q
    left join public._extra_units(p_group_id) x on x.user_id = q.user_id and x.currency = upper(coalesce(p_currency, 'USD'))
    left join public.group_members m on m.group_id = p_group_id and m.user_id = q.user_id
    where q.spread = 1
  )
  select s.user_id, coalesce(new.amount, s.amount)
  from shares s
  left join ranked mine on mine.user_id = s.user_id
  left join ranked new on new.run = mine.run and new.size = mine.turn;
$$;
revoke all on function public._rotate_extra_units(uuid, text, jsonb) from public, anon, authenticated;

create or replace function public.process_recurring_expenses()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_row public.expenses;
  r public.recurring_expenses;
  v_expense_id bigint;
  v_next date;
  v_rate numeric;
  v_created integer := 0;
begin
  for r in
    select * from public.recurring_expenses where next_run <= current_date for update skip locked
  loop
    v_rate := case when r.currency = 'USD' then 1 else coalesce(
      (select f.rate_to_usd from public.fx_rates f
       where f.currency = r.currency and f.updated_at > now() - interval '3 days'),
      r.exchange_rate_to_usd) end;

    v_next := r.next_run;
    while v_next <= current_date loop
      insert into public.expenses (group_id, paid_by, created_by, description, amount, currency, exchange_rate_to_usd, category, note)
      values (r.group_id, r.paid_by, r.created_by, r.description, r.amount, r.currency, v_rate, r.category, r.note)
      returning id into v_expense_id;

      insert into public.expense_splits (expenses_id, user_id, amount_owed)
      select v_expense_id, s.user_id, s.amount_owed
      from public._rotate_extra_units(r.group_id, r.currency, r.splits) s;  -- specs/add-expense.md rule 18

      select * into v_row from public.expenses where id = v_expense_id;
      perform public._log_expense_activity('added', v_row, null, p_recurring => true);  -- specs/activity-log.md
      v_created := v_created + 1;
      v_next := case r.frequency when 'weekly' then v_next + 7 else (v_next + interval '1 month')::date end;
    end loop;

    update public.recurring_expenses set next_run = v_next where id = r.id;
  end loop;

  return v_created;
end;
$function$;
