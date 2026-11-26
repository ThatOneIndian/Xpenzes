-- Security fix for 20261126120000 / 20261126130000 (found in review, 2026-11-26).
--
-- delete_group recorded every receipt_path of the group's expenses in receipt_deletions, and the
-- receipts SELECT/DELETE policies then let the caller see and delete those paths. The expense RPCs
-- don't check receipt_path, so a member could point an expense in their own group at another
-- group's photo, delete their group, and then delete the other group's photo.
--
-- delete_group now records (and returns) only paths inside the deleted group's own folder
-- ("<group_id>/..."), which is where the apps upload. Rows recorded before this fix are cleared.
--
-- Test: tests/delete_group_own_receipts_only_test.sql

delete from public.receipt_deletions;

create or replace function public.delete_group(p_group_id uuid)
returns text[]
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_receipts text[];
begin
  if auth.uid() is null or not exists (
    select 1 from public.groups where id = p_group_id and created_by = auth.uid()
  ) then
    raise exception 'Only the group owner can delete this group';
  end if;

  -- Only this group's own photos: a receipt_path pointing into another group's folder must never
  -- become deletable by this caller.
  select coalesce(array_agg(receipt_path) filter (
           where receipt_path is not null
             and (storage.foldername(receipt_path))[1] = p_group_id::text), '{}')
  into v_receipts
  from public.expenses where group_id = p_group_id;

  -- Let the caller remove these photos once the memberships below are gone.
  delete from public.receipt_deletions where created_at < now() - interval '1 day';
  insert into public.receipt_deletions (path, user_id)
  select r, auth.uid() from unnest(v_receipts) r
  on conflict (path) do update set user_id = excluded.user_id, created_at = now();

  delete from public.expense_splits
  where expenses_id in (select id from public.expenses where group_id = p_group_id);
  delete from public.expenses where group_id = p_group_id;
  delete from public.recurring_expenses where group_id = p_group_id;
  delete from public.group_members where group_id = p_group_id;
  delete from public.groups where id = p_group_id;

  return v_receipts;
end;
$function$;
