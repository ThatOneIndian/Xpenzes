-- Tighten row-level security on the core tables (supabase/README.md, known issues 1 and 2).
--
-- Before: any signed-in user could read every group, membership, expense, split and friendship,
-- insert expenses/splits/members into any group, update or delete anyone's group_members and
-- friends rows, and send a notification to anyone.
--
-- After:
--   groups            read if you created it or have a membership row (any status, so pending
--                     invitees can see the name); create only as yourself, never direct groups;
--                     owner edits name/description/invite_code only.
--   group_members     read your own rows and all rows of groups you've accepted; the creator
--                     adds themselves; the owner or an accepted member invites accepted friends
--                     as 'pending'; you update only your own row's status/nickname; you leave
--                     (delete your row) or the owner removes people.
--   expenses, splits  read if you're an accepted member of the group. No direct writes: the
--                     RPCs do all writes.
--   recurring         accepted members read and stop them; creation goes through the RPC.
--   friends           only rows you're part of; send a 'pending' request as yourself; only the
--                     recipient accepts; your reciprocal row may be 'accepted' only after the
--                     other side accepted; either side deletes.
--   notifications     send only as yourself, only 'settlement'/'reminder', only to someone you
--                     share an accepted group with, max 500 characters.
--   create_expense_with_splits  now SECURITY DEFINER and checks that the caller, the payer and
--                     everyone in the split are accepted members of the group, like the update RPC.
--
-- Compatible with the shipped Expo app: every direct table call it makes still works (checked
-- against legacy-expo/app and legacy-expo/utils).

-- ───────────────────────── Helpers (SECURITY DEFINER: no RLS recursion) ─────────────────────────

-- Caller has a membership row in the group, in any status (pending invite or accepted).
create or replace function public._has_group_membership(p_group uuid)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (
    select 1 from public.group_members
    where group_id = p_group and user_id = auth.uid()
  );
$$;

create or replace function public._is_group_owner(p_group uuid)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (select 1 from public.groups where id = p_group and created_by = auth.uid());
$$;

create or replace function public._is_direct_group(p_group uuid)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select coalesce((select is_direct from public.groups where id = p_group), false);
$$;

-- Status of the friends row p_from -> p_to, or null if there is none.
create or replace function public._friend_status(p_from uuid, p_to uuid)
returns text language sql stable security definer set search_path to 'public'
as $$
  select status from public.friends where user_id = p_from and friend_id = p_to;
$$;

-- Caller and p_other are both accepted members of at least one group.
create or replace function public._shares_group_with(p_other uuid)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (
    select 1
    from public.group_members mine
    join public.group_members theirs on theirs.group_id = mine.group_id
    where mine.user_id = auth.uid() and mine.status = 'accepted'
      and theirs.user_id = p_other and theirs.status = 'accepted'
  );
$$;

create or replace function public._can_view_expense(p_expense_id bigint)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (
    select 1 from public.expenses e
    where e.id = p_expense_id and public._is_group_member(e.group_id, auth.uid())
  );
$$;

-- Helpers are for policies, not for clients to call.
revoke execute on function
  public._has_group_membership(uuid), public._is_group_owner(uuid), public._is_direct_group(uuid),
  public._friend_status(uuid, uuid), public._shares_group_with(uuid), public._can_view_expense(bigint)
from public, anon;
grant execute on function
  public._has_group_membership(uuid), public._is_group_owner(uuid), public._is_direct_group(uuid),
  public._friend_status(uuid, uuid), public._shares_group_with(uuid), public._can_view_expense(bigint)
to authenticated;

-- ───────────────────────── groups ─────────────────────────

drop policy if exists "Allow authenticated users to select groups" on public.groups;
drop policy if exists "Enable insert for authenticated users only" on public.groups;
drop policy if exists "Allow creator to update group" on public.groups;
drop policy if exists "Allow creator to delete group" on public.groups;

drop policy if exists "Members and invitees read groups" on public.groups;
create policy "Members and invitees read groups" on public.groups
  for select to authenticated
  using (created_by = (select auth.uid()) or public._has_group_membership(id));

drop policy if exists "Users create their own groups" on public.groups;
create policy "Users create their own groups" on public.groups
  for insert to authenticated
  with check (created_by = (select auth.uid()) and is_direct = false);

drop policy if exists "Owner updates group" on public.groups;
create policy "Owner updates group" on public.groups
  for update to authenticated
  using (created_by = (select auth.uid()))
  with check (created_by = (select auth.uid()));

drop policy if exists "Owner deletes group" on public.groups;
create policy "Owner deletes group" on public.groups
  for delete to authenticated
  using (created_by = (select auth.uid()));

-- The owner may only change these columns directly (ownership and is_direct stay put).
revoke update on public.groups from anon, authenticated;
grant update (name, description, invite_code) on public.groups to authenticated;

-- ───────────────────────── group_members ─────────────────────────

drop policy if exists "Allow authenticated users to select group members" on public.group_members;
drop policy if exists "Allow authenticated users to insert members" on public.group_members;
drop policy if exists "Allow users to update group_members" on public.group_members;
drop policy if exists "Allow users to delete group_members" on public.group_members;

drop policy if exists "Read own memberships and fellow members" on public.group_members;
create policy "Read own memberships and fellow members" on public.group_members
  for select to authenticated
  using (user_id = (select auth.uid()) or public._is_group_member(group_id, (select auth.uid())));

drop policy if exists "Creator joins, members invite friends" on public.group_members;
create policy "Creator joins, members invite friends" on public.group_members
  for insert to authenticated
  with check (
    -- The group's creator adds themselves (create-group flow)
    (user_id = (select auth.uid()) and status = 'accepted' and public._is_group_owner(group_id))
    or
    -- The owner or an accepted member invites an accepted friend, as pending
    (status = 'pending'
     and user_id <> (select auth.uid())
     and not public._is_direct_group(group_id)
     and (public._is_group_owner(group_id) or public._is_group_member(group_id, (select auth.uid())))
     and public._friend_status((select auth.uid()), user_id) = 'accepted')
  );

drop policy if exists "Users update their own membership" on public.group_members;
create policy "Users update their own membership" on public.group_members
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()) and status in ('pending', 'accepted'));

drop policy if exists "Leave, decline, or owner removes" on public.group_members;
create policy "Leave, decline, or owner removes" on public.group_members
  for delete to authenticated
  using (user_id = (select auth.uid()) or public._is_group_owner(group_id));

-- Only status (accept an invite) and nickname are editable; group_id/user_id can't be moved.
revoke update on public.group_members from anon, authenticated;
grant update (status, nickname) on public.group_members to authenticated;

-- ───────────────────────── expenses / expense_splits ─────────────────────────

drop policy if exists "Allow users to read expenses" on public.expenses;
drop policy if exists "Allow users to insert expenses" on public.expenses;
drop policy if exists "Allow users to read expense splits" on public.expense_splits;
drop policy if exists "Allow users to insert expense splits" on public.expense_splits;

drop policy if exists "Group members read expenses" on public.expenses;
create policy "Group members read expenses" on public.expenses
  for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid())));

drop policy if exists "Group members read expense splits" on public.expense_splits;
create policy "Group members read expense splits" on public.expense_splits
  for select to authenticated
  using (public._can_view_expense(expenses_id));

-- No insert/update/delete policies: writes go through the SECURITY DEFINER RPCs.

-- ───────────────────────── recurring_expenses ─────────────────────────

drop policy if exists "Group members manage recurring expenses" on public.recurring_expenses;

drop policy if exists "Group members read recurring expenses" on public.recurring_expenses;
create policy "Group members read recurring expenses" on public.recurring_expenses
  for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid())));

drop policy if exists "Group members stop recurring expenses" on public.recurring_expenses;
create policy "Group members stop recurring expenses" on public.recurring_expenses
  for delete to authenticated
  using (public._is_group_member(group_id, (select auth.uid())));

-- ───────────────────────── friends ─────────────────────────

drop policy if exists "Allow users to select friends" on public.friends;
drop policy if exists "Allow users to insert friends" on public.friends;
drop policy if exists "Allow users to update friends" on public.friends;
drop policy if exists "Allow users to delete friends" on public.friends;

drop policy if exists "Users read their own friendships" on public.friends;
create policy "Users read their own friendships" on public.friends
  for select to authenticated
  using (user_id = (select auth.uid()) or friend_id = (select auth.uid()));

drop policy if exists "Users send requests and reciprocate" on public.friends;
create policy "Users send requests and reciprocate" on public.friends
  for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and friend_id <> (select auth.uid())
    and (
      status = 'pending'
      or (status = 'accepted' and public._friend_status(friend_id, (select auth.uid())) = 'accepted')
    )
  );

drop policy if exists "Recipient accepts" on public.friends;
create policy "Recipient accepts" on public.friends
  for update to authenticated
  using (user_id = (select auth.uid()) or friend_id = (select auth.uid()))
  with check (
    status = 'accepted'
    and (
      friend_id = (select auth.uid())
      or (user_id = (select auth.uid()) and public._friend_status(friend_id, (select auth.uid())) = 'accepted')
    )
  );

drop policy if exists "Either side removes a friendship" on public.friends;
create policy "Either side removes a friendship" on public.friends
  for delete to authenticated
  using (user_id = (select auth.uid()) or friend_id = (select auth.uid()));

revoke update on public.friends from anon, authenticated;
grant update (status) on public.friends to authenticated;

-- ───────────────────────── notifications ─────────────────────────

drop policy if exists "Users can insert notifications" on public.notifications;

drop policy if exists "Users notify people they share a group with" on public.notifications;
create policy "Users notify people they share a group with" on public.notifications
  for insert to authenticated
  with check (
    sender_id = (select auth.uid())
    and user_id <> (select auth.uid())
    and type in ('settlement', 'reminder')
    and char_length(message) <= 500
    and public._shares_group_with(user_id)
  );

-- ───────────────────────── create_expense_with_splits ─────────────────────────
-- Now SECURITY DEFINER (expenses/splits have no insert policy any more) with the same membership
-- checks as update_expense_with_splits. Behavior is otherwise unchanged.

create or replace function public.create_expense_with_splits(p_expense jsonb, p_splits jsonb, p_frequency text default null::text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_new public.expenses;
  v_expense public.expenses;
  v_split_total numeric;
  v_sender_name text;
begin
  if auth.uid() is null then
    raise exception 'You need to be signed in';
  end if;
  if p_splits is null or jsonb_typeof(p_splits) <> 'array' or jsonb_array_length(p_splits) = 0 then
    raise exception 'An expense needs at least one split';
  end if;

  select * into v_new from jsonb_populate_record(null::public.expenses, p_expense);

  if not public._is_group_member(v_new.group_id, auth.uid()) then
    raise exception 'You can only add expenses to groups you belong to';
  end if;
  if not public._is_group_member(v_new.group_id, v_new.paid_by) then
    raise exception 'The payer must be a member of this group';
  end if;
  if exists (
    select 1 from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
    where not public._is_group_member(v_new.group_id, s.user_id)
  ) then
    raise exception 'Everyone in the split must be a member of this group';
  end if;

  insert into public.expenses (group_id, paid_by, description, amount, currency, exchange_rate_to_usd, category, receipt_path)
  values (v_new.group_id, v_new.paid_by, v_new.description, v_new.amount, v_new.currency,
          v_new.exchange_rate_to_usd, coalesce(v_new.category, 'general'), v_new.receipt_path)
  returning * into v_expense;

  insert into public.expense_splits (expenses_id, user_id, amount_owed)
  select v_expense.id, s.user_id, s.amount_owed
  from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;

  select coalesce(sum(s.amount_owed), 0) into v_split_total
  from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;

  if abs(v_split_total - v_expense.amount) > 0.005 then
    raise exception 'Splits (%) do not add up to the expense amount (%)', v_split_total, v_expense.amount;
  end if;

  if p_frequency in ('weekly', 'monthly') then
    insert into public.recurring_expenses
      (group_id, created_by, paid_by, description, amount, currency, exchange_rate_to_usd, category, splits, frequency, next_run)
    values
      (v_expense.group_id, auth.uid(), v_expense.paid_by, v_expense.description, v_expense.amount, v_expense.currency,
       v_expense.exchange_rate_to_usd, v_expense.category, p_splits, p_frequency,
       case p_frequency when 'weekly' then current_date + 7 else (current_date + interval '1 month')::date end);
  end if;

  -- Tell everyone who owes a share (except the person adding it). Settlements send their own message.
  -- A failure here must never block saving the expense.
  if v_expense.category <> 'settlement' then
    begin
      select full_name into v_sender_name from public.profiles where id = auth.uid();
      insert into public.notifications (user_id, sender_id, type, message)
      select s.user_id, auth.uid(), 'expense',
             format('%s added "%s" — your share is %s %s',
                    coalesce(v_sender_name, 'Someone'), v_expense.description,
                    trim(to_char(s.amount_owed, 'FM999999990.00')), v_expense.currency)
      from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
      where s.user_id <> auth.uid() and s.amount_owed > 0;
    exception when others then
      null;
    end;
  end if;

  return to_jsonb(v_expense);
end;
$function$;

revoke execute on function public.create_expense_with_splits(jsonb, jsonb, text) from public, anon;
grant execute on function public.create_expense_with_splits(jsonb, jsonb, text) to authenticated;

-- reset_group_invite is not SECURITY DEFINER and relies on the owner update policy plus the
-- invite_code column grant above. No change needed.

-- ───────────────────────── Indexes the new policies lean on ─────────────────────────

create index if not exists idx_group_members_user on public.group_members (user_id, status);
create index if not exists idx_expenses_group on public.expenses (group_id);
create index if not exists idx_expense_splits_expense on public.expense_splits (expenses_id);
create index if not exists idx_friends_friend on public.friends (friend_id);
create index if not exists idx_recurring_expenses_group on public.recurring_expenses (group_id);
create index if not exists idx_notifications_user on public.notifications (user_id);
