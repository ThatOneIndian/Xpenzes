-- Faster reads of expenses and splits (2026-12-26), no behavior change.
--
-- The read policies called a function once per row (_can_view_expense for every split, about 0.2 ms
-- each), so get_pair_debts() took 152 ms and reading 709 splits 161 ms in production. Now each query
-- looks up the caller's own groups / expenses once and matches rows against that list.
--
--   _my_group_ids()     groups the caller is an accepted member of
--   _my_expense_ids()   expenses in those groups
--
-- Both are SECURITY DEFINER because a policy on group_members can't read group_members through RLS
-- again, and take no argument, so they only ever answer for the caller. The rule is the same as
-- before: accepted members read a group's expenses and their splits; nobody else does.
-- ASCII only. Tests: tests/faster_expense_reads_test.sql.

create or replace function public._my_group_ids()
returns setof uuid language sql stable security definer set search_path to 'public'
as $$
  select group_id from public.group_members
  where user_id = auth.uid() and status = 'accepted';
$$;

create or replace function public._my_expense_ids()
returns setof bigint language sql stable security definer set search_path to 'public'
as $$
  select e.id from public.expenses e
  join public.group_members m on m.group_id = e.group_id
  where m.user_id = auth.uid() and m.status = 'accepted';
$$;

revoke all on function public._my_group_ids(), public._my_expense_ids() from public, anon;
grant execute on function public._my_group_ids(), public._my_expense_ids() to authenticated;

alter policy "Group members read expenses" on public.expenses
  using (group_id in (select public._my_group_ids()));
alter policy "Group members read expense splits" on public.expense_splits
  using (expenses_id in (select public._my_expense_ids()));
