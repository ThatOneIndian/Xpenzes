-- Performance advisor items (2026-11-28), no behavior change.
--
-- 1. Covering indexes for the 7 foreign keys the advisor lists (lint 0001).
-- 2. Six policies evaluated auth.uid() once per row (lint 0003): wrap it as (select auth.uid()) so
--    Postgres runs it once per query. Same names, commands and checks. "userauth" (profile insert)
--    moves from role public to authenticated: a signed-out caller has no auth.uid() and already
--    failed it, so nothing that worked stops working.
-- 3. account_deletion_attempts gets a primary key (lint 0004) and an index for the
--    "5 attempts in 15 minutes" count in delete_my_account.
--
-- Test: tests/performance_test.sql

-- 1. Foreign-key indexes
create index if not exists idx_expense_splits_user on public.expense_splits (user_id);
create index if not exists idx_expenses_paid_by on public.expenses (paid_by);
create index if not exists idx_groups_created_by on public.groups (created_by);
create index if not exists idx_notifications_group on public.notifications (group_id);
create index if not exists idx_push_tokens_user on public.push_tokens (user_id);
create index if not exists idx_recurring_expenses_created_by on public.recurring_expenses (created_by);
create index if not exists idx_recurring_expenses_paid_by on public.recurring_expenses (paid_by);

-- 2. auth.uid() once per query
alter policy "Users update own profile" on public.profiles
  using (id = (select auth.uid())) with check (id = (select auth.uid()));
drop policy if exists "userauth" on public.profiles;
create policy "userauth" on public.profiles for insert to authenticated
  with check ((select auth.uid()) = id);
alter policy "Users can read own notifications" on public.notifications
  using ((select auth.uid()) = user_id);
alter policy "Users can delete own notifications" on public.notifications
  using ((select auth.uid()) = user_id);
alter policy "Users update own notifications" on public.notifications
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
alter policy "Users manage their own push tokens" on public.push_tokens
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- 3. account_deletion_attempts
alter table public.account_deletion_attempts
  add column if not exists id bigint generated always as identity primary key;
create index if not exists idx_account_deletion_attempts_user_time
  on public.account_deletion_attempts (user_id, attempted_at);
