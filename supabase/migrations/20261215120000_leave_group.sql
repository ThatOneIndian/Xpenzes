-- Leave a group (specs/leave-group.md). Needs 20261214120000_pending_expenses.sql (is_pending).
--
--   leave_group(p_group_id)  new: an accepted member leaves a normal group once their balance in
--                            it is zero (rule 2). Returns 'left' | 'balance_not_zero' |
--                            'pending_expense' | 'last_member' | 'direct_group' | 'not_member'.
--                            The owner's group passes to the longest-standing other member who
--                            isn't deleted. Stops repeating expenses the leaver pays or has a
--                            share in; removes their chat state, queued chat pushes and
--                            notifications for the group. Past expenses, splits, comments and
--                            messages stay.
--   group_members delete policy   own row only while not accepted (declining an invite); the
--                            owner removes anyone else. Accepted members leave via leave_group.
--
-- Old app builds: none of them deletes its own accepted row, so the policy change doesn't affect
-- them. The invite link isn't rotated (rotate_invite_on_member_removal skips self-removal).
-- File is pure ASCII.

create or replace function public.leave_group(p_group_id uuid)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_group public.groups;
  v_row bigint;
  v_next_owner uuid;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;

  -- Lock the group, then my row, so two leaves (or a leave and an ownership change) serialize.
  select * into v_group from public.groups where id = p_group_id for update;
  if v_group.id is null then
    return 'not_member';
  end if;
  select m.id into v_row from public.group_members m
  where m.group_id = p_group_id and m.user_id = v_me and m.status = 'accepted'
  for update;
  if v_row is null then
    return 'not_member';
  end if;
  if v_group.is_direct then
    return 'direct_group';
  end if;

  -- Rule 2.1: the same open debts the Balances section shows, so only with current members (a
  -- debt with someone the owner removed can't be settled in the app and doesn't block leaving).
  if exists (
    select 1 from public.get_pair_debts(array[p_group_id]) d
    where v_me in (d.debtor_id, d.creditor_id)
      and exists (select 1 from public.group_members m
                  where m.group_id = p_group_id and m.status = 'accepted'
                    and m.user_id = case when d.debtor_id = v_me then d.creditor_id else d.debtor_id end)
  ) then
    return 'balance_not_zero';
  end if;

  -- Rule 2.2: pending expenses aren't in balances yet.
  if exists (
    select 1 from public.expenses e
    where e.group_id = p_group_id and e.is_pending
      and (e.paid_by = v_me
           or exists (select 1 from public.expense_splits sp
                      where sp.expenses_id = e.id and sp.user_id = v_me
                        and coalesce(sp.amount_owed, 0) > 0))
  ) then
    return 'pending_expense';
  end if;

  -- Rule 2.3 / 3.2: the longest-standing other member whose account still exists.
  select m.user_id into v_next_owner
  from public.group_members m
  join auth.users u on u.id = m.user_id
  where m.group_id = p_group_id and m.user_id <> v_me and m.status = 'accepted'
    and u.deleted_at is null
  order by m.id
  limit 1;
  if v_next_owner is null then
    return 'last_member';
  end if;

  -- Rule 3.3: repeating expenses that would charge someone who isn't a member.
  delete from public.recurring_expenses r
  where r.group_id = p_group_id
    and (r.paid_by = v_me
         or exists (select 1 from jsonb_array_elements(r.splits) s
                    where lower(s ->> 'user_id') = v_me::text
                      and coalesce((s ->> 'amount_owed')::numeric, 0) > 0));

  -- Rule 3.4
  delete from public.group_chat_reads where group_id = p_group_id and user_id = v_me;
  delete from public.group_chat_push_queue where group_id = p_group_id and recipient_id = v_me;
  delete from public.notifications where group_id = p_group_id and user_id = v_me;

  -- Rule 3.2
  if v_group.created_by = v_me then
    update public.groups set created_by = v_next_owner where id = p_group_id;
  end if;

  -- Rule 3.1
  delete from public.group_members where id = v_row;
  return 'left';
end;
$function$;

revoke execute on function public.leave_group(uuid) from public, anon;
grant execute on function public.leave_group(uuid) to authenticated;

-- Rule 8: accepted members leave through leave_group only.
drop policy if exists "Leave, decline, or owner removes" on public.group_members;
drop policy if exists "Decline an invite, or owner removes" on public.group_members;
create policy "Decline an invite, or owner removes" on public.group_members for delete to authenticated
  using (
    (user_id = (select auth.uid()) and coalesce(status, 'pending') <> 'accepted')
    or (user_id <> (select auth.uid()) and public._is_group_owner(group_id))
  );
