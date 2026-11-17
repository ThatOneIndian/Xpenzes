-- Reminders: at most one per sender, per recipient, per group, per 24 hours (specs/settle-up.md,
-- decided 2026-11-17), enforced in the database so no client can bypass it.
--
-- - notifications.group_id (nullable): which group a reminder/settlement is about. The shipped
--   Expo app doesn't send it; its reminders are limited per sender + recipient instead.
-- - A BEFORE INSERT trigger rejects a second reminder inside 24 hours with
--   "You already sent a reminder in the last 24 hours." It is SECURITY DEFINER because senders
--   can't read the notifications they sent (RLS), so an invoker trigger would see nothing.
-- - reminder_available_at(p_group_id, p_debtor): when the caller may remind that person again
--   (null = now), so the button can say so.
-- - The insert policy now also requires both people to be accepted members of group_id when given.

alter table public.notifications
  add column if not exists group_id uuid references public.groups(id) on delete cascade;

create index if not exists idx_notifications_reminders
  on public.notifications (sender_id, user_id, created_at desc) where type = 'reminder';

create or replace function public._last_reminder_at(p_sender uuid, p_recipient uuid, p_group uuid)
returns timestamptz language sql stable security definer set search_path to 'public'
as $$
  select max(created_at) from public.notifications
  where type = 'reminder' and sender_id = p_sender and user_id = p_recipient
    and group_id is not distinct from p_group;
$$;

create or replace function public.enforce_reminder_limit()
returns trigger language plpgsql security definer set search_path to 'public'
as $$
declare
  v_last timestamptz;
begin
  if new.type <> 'reminder' then
    return new;
  end if;
  v_last := public._last_reminder_at(new.sender_id, new.user_id, new.group_id);
  if v_last is not null and v_last > now() - interval '24 hours' then
    raise exception 'You already sent a reminder in the last 24 hours.'
      using errcode = 'P0001', hint = 'next_allowed_at=' || (v_last + interval '24 hours')::text;
  end if;
  return new;
end;
$$;

drop trigger if exists notifications_reminder_limit on public.notifications;
create trigger notifications_reminder_limit
  before insert on public.notifications
  for each row execute function public.enforce_reminder_limit();

-- When may the caller remind p_debtor about p_group_id again? null = now.
create or replace function public.reminder_available_at(p_group_id uuid, p_debtor uuid)
returns timestamptz language plpgsql stable security definer set search_path to 'public'
as $$
declare
  v_last timestamptz;
begin
  if auth.uid() is null then
    raise exception 'You need to be signed in';
  end if;
  v_last := public._last_reminder_at(auth.uid(), p_debtor, p_group_id);
  if v_last is null or v_last <= now() - interval '24 hours' then
    return null;
  end if;
  return v_last + interval '24 hours';
end;
$$;

revoke execute on function public._last_reminder_at(uuid, uuid, uuid) from public, anon, authenticated;
revoke execute on function public.enforce_reminder_limit() from public, anon, authenticated;
revoke execute on function public.reminder_available_at(uuid, uuid) from public, anon;
grant execute on function public.reminder_available_at(uuid, uuid) to authenticated;

-- Insert policy: as before, plus group_id (when given) must be a group both people are in.
drop policy if exists "Users notify people they share a group with" on public.notifications;
create policy "Users notify people they share a group with" on public.notifications
  for insert to authenticated
  with check (
    sender_id = (select auth.uid())
    and user_id <> (select auth.uid())
    and type in ('settlement', 'reminder')
    and char_length(message) <= 500
    and public._shares_group_with(user_id)
    and (group_id is null
         or (public._is_group_member(group_id, (select auth.uid())) and public._is_group_member(group_id, user_id)))
  );
