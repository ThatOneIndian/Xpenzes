-- Expenses record who added them, and that person can edit/delete them too
-- (specs/group-detail.md rule 1, decided 2026-11-27).
--
-- 1. expenses.created_by: set to the caller on insert (column default auth.uid(); the expense
--    RPCs are SECURITY DEFINER but auth.uid() still reads the caller's JWT). Clients can't write
--    expenses directly (no insert/update policy), and update_expense_with_splits never touches
--    it, so it can't be changed afterwards. Existing rows get the payer, the best guess there is.
-- 2. process_recurring_expenses runs from cron (no auth.uid()), so it sets created_by to the
--    person who created the recurring rule.
-- 3. _can_manage_expense: creator, payer or group owner, still only as an accepted member.
--    update_expense_with_splits and delete_expense both go through it.
--
-- Test: tests/expense_created_by_test.sql

alter table public.expenses
  add column if not exists created_by uuid references public.profiles(id) default auth.uid();
update public.expenses set created_by = paid_by where created_by is null;
create index if not exists idx_expenses_created_by on public.expenses (created_by);

create or replace function public._can_manage_expense(p_expense_id bigint)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (
    select 1 from public.expenses e
    join public.groups g on g.id = e.group_id
    where e.id = p_expense_id
      and (e.created_by = auth.uid() or e.paid_by = auth.uid() or g.created_by = auth.uid())
      and public._is_group_member(e.group_id, auth.uid())
  );
$function$;

create or replace function public.process_recurring_expenses()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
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
      insert into public.expenses (group_id, paid_by, created_by, description, amount, currency, exchange_rate_to_usd, category)
      values (r.group_id, r.paid_by, r.created_by, r.description, r.amount, r.currency, v_rate, r.category)
      returning id into v_expense_id;

      insert into public.expense_splits (expenses_id, user_id, amount_owed)
      select v_expense_id, (s->>'user_id')::uuid, (s->>'amount_owed')::numeric
      from jsonb_array_elements(r.splits) s;

      v_created := v_created + 1;
      v_next := case r.frequency when 'weekly' then v_next + 7 else (v_next + interval '1 month')::date end;
    end loop;

    update public.recurring_expenses set next_run = v_next where id = r.id;
  end loop;

  return v_created;
end;
$function$;

revoke execute on function public.process_recurring_expenses() from public, anon, authenticated;
