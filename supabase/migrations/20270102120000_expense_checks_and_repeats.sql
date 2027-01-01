-- Audit fixes, January 2027: monthly repeats keep their day, repeats stop when someone in them is removed,
-- and the server refuses amounts the currency can't have. Works with every released app version.
-- Production had no row that breaks the new checks on 2027-01-01 (read-only check).

alter table public.recurring_expenses add column if not exists anchor_day smallint;
update public.recurring_expenses set anchor_day = extract(day from created_at at time zone 'UTC') where anchor_day is null;
-- create_expense_with_splits doesn't name the column: the day it repeats on is the day it was added.
alter table public.recurring_expenses
  alter column anchor_day set default extract(day from current_date),
  alter column anchor_day set not null;
alter table public.recurring_expenses drop constraint if exists recurring_expenses_anchor_day_valid;
alter table public.recurring_expenses add constraint recurring_expenses_anchor_day_valid check (anchor_day between 1 and 31);

-- The same day next month, or that month's last day when it is shorter (31 Jan, 28 Feb, 31 Mar).
create or replace function public._next_month_day(p_from date, p_day integer)
returns date
language sql
immutable
set search_path to 'public'
as $$
  select (date_trunc('month', p_from) + interval '1 month')::date
         + least(p_day, extract(day from date_trunc('month', p_from) + interval '2 months' - interval '1 day')::int) - 1;
$$;
revoke execute on function public._next_month_day(date, integer) from public, anon, authenticated;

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
    select x.* from public.recurring_expenses x
    where x.next_run <= current_date
      and not exists (select 1 from public.groups g where g.id = x.group_id and g.deleted_at is not null)
    for update of x skip locked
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
      v_next := case r.frequency when 'weekly' then v_next + 7 else public._next_month_day(v_next, r.anchor_day) end;
    end loop;

    update public.recurring_expenses set next_run = v_next where id = r.id;
  end loop;

  return v_created;
end;
$function$;

-- specs/recurring-and-export.md rule 2a: a repeating expense stops when someone it charges, or its payer, is
-- removed from the group. leave_group does the same for someone who leaves. Deleting a group moves its
-- members out (specs/deleted-groups.md); its repeating expenses wait for a restore.
create or replace function public.group_members_stop_repeats()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  delete from public.recurring_expenses r
  where r.group_id = old.group_id
    and not exists (select 1 from public.groups g where g.id = old.group_id and g.deleted_at is not null)
    and (r.paid_by = old.user_id
         or exists (select 1 from jsonb_array_elements(r.splits) s
                    where lower(s ->> 'user_id') = old.user_id::text
                      and coalesce((s ->> 'amount_owed')::numeric, 0) > 0));
  return null;
end;
$$;
revoke execute on function public.group_members_stop_repeats() from public, anon, authenticated;

-- Backstop behind the expense RPCs (specs/add-expense.md): amounts are whole minor units of a currency the
-- apps know (no half yen), and a payment never turns into an expense or the other way round.
create or replace function public.expenses_check_money()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_decimals integer := public._currency_decimals(new.currency);
begin
  if tg_op = 'INSERT' or new.currency is distinct from old.currency then
    if upper(coalesce(new.currency, 'USD')) not in ('USD', 'EUR', 'GBP', 'JPY', 'TWD') then
      raise exception 'This currency isn''t supported';
    end if;
  end if;
  if tg_op = 'INSERT' or new.currency is distinct from old.currency or new.amount is distinct from old.amount
     or new.payers is distinct from old.payers then
    if new.amount <> round(new.amount, v_decimals)
       or exists (select 1 from jsonb_array_elements(case when jsonb_typeof(new.payers) = 'array' then new.payers else '[]'::jsonb end) p
                  where (p ->> 'amount_paid')::numeric <> round((p ->> 'amount_paid')::numeric, v_decimals)) then
      raise exception 'The amount has too many decimals for this currency';
    end if;
  end if;
  if tg_op = 'UPDATE' and (coalesce(new.category, '') = 'settlement') <> (coalesce(old.category, '') = 'settlement') then
    raise exception 'A payment can''t be changed into an expense';
  end if;
  return new;
end;
$$;
revoke execute on function public.expenses_check_money() from public, anon, authenticated;

create or replace function public.expense_splits_check_money()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if exists (select 1 from public.expenses e
             where e.id = new.expenses_id
               and new.amount_owed <> round(new.amount_owed, public._currency_decimals(e.currency))) then
    raise exception 'A share has too many decimals for this currency';
  end if;
  return new;
end;
$$;
revoke execute on function public.expense_splits_check_money() from public, anon, authenticated;

drop trigger if exists group_members_stop_repeats on public.group_members;
create trigger group_members_stop_repeats after delete on public.group_members
  for each row when (old.status = 'accepted') execute function public.group_members_stop_repeats();
drop trigger if exists expenses_check_money on public.expenses;
create trigger expenses_check_money before insert or update of amount, currency, category, payers on public.expenses
  for each row execute function public.expenses_check_money();
drop trigger if exists expense_splits_check_money on public.expense_splits;
create trigger expense_splits_check_money before insert or update of amount_owed on public.expense_splits
  for each row execute function public.expense_splits_check_money();
