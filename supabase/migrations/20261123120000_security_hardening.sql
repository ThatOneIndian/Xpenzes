-- Security hardening (security review 2026-11-23). Three fixes, no client changes needed:
--
-- 1. Settlement notifications are capped: one per sender -> recipient per 8 hours, in any group.
--    Before this, anyone sharing a group with you could insert unlimited "settlement"
--    notifications with up to 500 characters of their own text, and each one sent a real push.
--    The cap is per pair, not per group, because the Expo app sends no group_id and a per-group
--    key would give a spammer a fresh allowance in every shared group. A blocked insert raises
--    P0001; all three clients already ignore a failed settlement notice (the payment is saved
--    first), so Settle Up keeps working.
--
-- 2. Policy helpers no longer answer questions about other people. They are SECURITY DEFINER
--    and callable over /rest/v1/rpc, and profiles are readable by every signed-in user, so
--    `_friend_status(any, any)` exposed the whole friendship graph and `_is_group_member` any
--    group's membership. Each helper now only answers what the caller could already read:
--      _friend_status(a, b)       caller must be a or b, else null
--      _is_group_member(g, u)     caller must be u, or an accepted member of g, else false
--      _is_direct_group(g)        caller must be the owner or have a membership row, else false
--    Every policy and RPC already calls them with the caller in one of those positions, so
--    their results inside policies don't change. (They stay in `public`: moving them to a
--    private schema would mean rewriting four RPC bodies that call them by name.)
--
-- 3. Removed members lose access for real.
--    - `_can_manage_expense` now also requires the caller to be an accepted member, so a payer
--      who left or was removed can no longer edit or delete their old expenses.
--    - When someone else deletes a membership row (the owner removing a member or withdrawing
--      an invite), the group's invite code is reset, so the removed person can't rejoin with
--      the link they already had. Leaving or declining yourself doesn't reset it.
--
-- 4. Receipt uploads are limited to what the apps actually send: JPEG, at most 5 MB, named
--    `<group-id>/<uuid>.jpg`. All three clients resize to <= 2000 px at quality 0.7 (well under
--    1 MB) and use that path; the bucket's one existing object (137 KB) already matches. The
--    MIME check trusts the declared Content-Type, but it still stops HTML/SVG being stored.
--
-- Also: revoke EXECUTE on the push trigger function from anon/authenticated (advisor warning;
-- it can only run as a trigger anyway).
--
-- Test: tests/security_hardening_test.sql

-- ───────────────────────── 1. Settlement notification cap ─────────────────────────

create index if not exists idx_notifications_settlements
  on public.notifications (sender_id, user_id, created_at desc) where type = 'settlement';

create or replace function public._last_settlement_notice_at(p_sender uuid, p_recipient uuid)
returns timestamptz language sql stable security definer set search_path to 'public'
as $$
  select max(created_at) from public.notifications
  where type = 'settlement' and sender_id = p_sender and user_id = p_recipient;
$$;

-- SECURITY DEFINER for the same reason as enforce_reminder_limit: senders can't read the
-- notifications they sent (RLS), so an invoker trigger would see nothing.
create or replace function public.enforce_settlement_notice_limit()
returns trigger language plpgsql security definer set search_path to 'public'
as $$
declare
  v_last timestamptz;
begin
  if new.type <> 'settlement' then
    return new;
  end if;
  v_last := public._last_settlement_notice_at(new.sender_id, new.user_id);
  if v_last is not null and v_last > now() - interval '8 hours' then
    raise exception 'You already sent this person a payment notification in the last 8 hours.'
      using errcode = 'P0001', hint = 'next_allowed_at=' || (v_last + interval '8 hours')::text;
  end if;
  return new;
end;
$$;

drop trigger if exists notifications_settlement_limit on public.notifications;
create trigger notifications_settlement_limit
  before insert on public.notifications
  for each row execute function public.enforce_settlement_notice_limit();

revoke execute on function public._last_settlement_notice_at(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.enforce_settlement_notice_limit() from public, anon, authenticated;

-- ───────────────────────── 2. Helpers answer only for the caller ─────────────────────────

create or replace function public._friend_status(p_from uuid, p_to uuid)
returns text language sql stable security definer set search_path to 'public'
as $$
  select status from public.friends
  where user_id = p_from and friend_id = p_to
    and auth.uid() in (p_from, p_to);
$$;

create or replace function public._is_group_member(p_group uuid, p_user uuid)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (
    select 1 from public.group_members
    where group_id = p_group and user_id = p_user and status = 'accepted'
  )
  and (
    p_user = auth.uid()
    or exists (
      select 1 from public.group_members
      where group_id = p_group and user_id = auth.uid() and status = 'accepted'
    )
  );
$$;

create or replace function public._is_direct_group(p_group uuid)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select coalesce((
    select g.is_direct from public.groups g
    where g.id = p_group
      and (g.created_by = auth.uid()
           or exists (select 1 from public.group_members m where m.group_id = g.id and m.user_id = auth.uid()))
  ), false);
$$;

-- ───────────────────────── 3. Removed members ─────────────────────────

create or replace function public._can_manage_expense(p_expense_id bigint)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (
    select 1 from public.expenses e
    join public.groups g on g.id = e.group_id
    where e.id = p_expense_id
      and (e.paid_by = auth.uid() or g.created_by = auth.uid())
      and public._is_group_member(e.group_id, auth.uid())
  );
$$;

create or replace function public.rotate_invite_on_member_removal()
returns trigger language plpgsql security definer set search_path to 'public'
as $$
begin
  -- Leaving or declining yourself keeps the link; anyone else removing you resets it.
  if old.user_id is distinct from auth.uid() then
    update public.groups
    set invite_code = substr(md5(gen_random_uuid()::text), 1, 10)
    where id = old.group_id and not is_direct;
  end if;
  return null;
end;
$$;

drop trigger if exists group_members_rotate_invite on public.group_members;
create trigger group_members_rotate_invite
  after delete on public.group_members
  for each row execute function public.rotate_invite_on_member_removal();

revoke execute on function public.rotate_invite_on_member_removal() from public, anon, authenticated;

-- ───────────────────────── 4. Receipt uploads ─────────────────────────

update storage.buckets
set file_size_limit = 5242880, allowed_mime_types = array['image/jpeg']
where id = 'receipts';

drop policy if exists "Group members upload receipts" on storage.objects;
create policy "Group members upload receipts" on storage.objects for insert to authenticated
  with check (
    bucket_id = 'receipts'
    and name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$'
    and exists (
      select 1 from public.group_members gm
      where gm.group_id::text = (storage.foldername(objects.name))[1]
        and gm.user_id = auth.uid() and gm.status = 'accepted'
    )
  );

-- ───────────────────────── Hygiene ─────────────────────────

revoke execute on function public.send_push_for_notification() from public, anon, authenticated;
