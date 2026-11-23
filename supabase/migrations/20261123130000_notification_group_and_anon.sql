-- Follow-up to 20261123120000_security_hardening.sql (security review 2026-11-23).
--
-- 1. Settlement and reminder notifications must name a group both people are accepted members
--    of. Both native apps always send group_id for these; a notification without one only
--    existed for the old Expo app, and it gave every sender an extra reminder allowance (the
--    reminder limit is per group, and "no group" counted as its own). Expense notifications are
--    written by create_expense_with_splits (SECURITY DEFINER) and aren't affected.
--
-- 2. Signed-out callers can no longer execute join_group_by_invite, get_or_create_direct_group
--    or register_push_token. Each already rejected a null auth.uid(); this just takes them out
--    of the anon API (advisor lint 0028).
--
-- Test: tests/notification_group_and_anon_test.sql

drop policy if exists "Users notify people they share a group with" on public.notifications;
create policy "Users notify people they share a group with" on public.notifications
  for insert to authenticated
  with check (
    sender_id = (select auth.uid())
    and user_id <> (select auth.uid())
    and type in ('settlement', 'reminder')
    and char_length(message) <= 500
    and group_id is not null
    and public._is_group_member(group_id, (select auth.uid()))
    and public._is_group_member(group_id, user_id)
  );

revoke execute on function public.join_group_by_invite(text) from public, anon;
revoke execute on function public.get_or_create_direct_group(uuid) from public, anon;
revoke execute on function public.register_push_token(text) from public, anon;
grant execute on function public.join_group_by_invite(text) to authenticated;
grant execute on function public.get_or_create_direct_group(uuid) to authenticated;
grant execute on function public.register_push_token(text) to authenticated;
