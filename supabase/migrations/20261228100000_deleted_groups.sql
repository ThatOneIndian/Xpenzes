-- Recently deleted groups (specs/deleted-groups.md): delete_group keeps the group for 31 days and any
-- member can bring it back with restore_group.
--
-- Every access rule in this schema asks group_members. So deleting moves the membership rows into
-- deleted_group_members, which has no client access: the group, its expenses, chat and photos are out
-- of reach for everyone at once, on every app version, and nothing else has to know about deleted
-- groups. Restoring moves the rows back with the same ids. The few places that read groups without
-- asking group_members check groups.deleted_at below.
--
-- Older apps keep calling delete_group and removing the receipt photos it returns, so it now returns
-- none. File is pure ASCII.

-- 1. Tables ---------------------------------------------------------------------------------------

-- deleted_by has no foreign key on purpose: a second one from groups to profiles would make
-- PostgREST embeds between the two ambiguous.
alter table public.groups
  add column if not exists deleted_at timestamptz,
  add column if not exists deleted_by uuid;
create index if not exists idx_groups_deleted on public.groups (deleted_at) where deleted_at is not null;

-- Same reason for no foreign key to profiles here (profiles are never deleted).
create table if not exists public.deleted_group_members (
  id bigint primary key,                    -- the group_members id, put back on restore
  group_id uuid not null references public.groups(id) on delete cascade,
  user_id uuid not null,
  nickname text,
  status text,
  archived_at timestamptz,                  -- the member's group_archives row, if any
  unique (group_id, user_id)
);
create index if not exists idx_deleted_group_members_user on public.deleted_group_members (user_id);
alter table public.deleted_group_members enable row level security;
revoke all on public.deleted_group_members from public, anon, authenticated;

-- Photos of groups that are gone for good. SQL can't remove files from Storage, so the edge function
-- purge-files does and then clears the rows.
create table if not exists public.file_purge_queue (
  bucket_id text not null,
  path text not null,
  created_at timestamptz not null default now(),
  primary key (bucket_id, path)
);
alter table public.file_purge_queue enable row level security;
revoke all on public.file_purge_queue from public, anon, authenticated;
grant select, delete on public.file_purge_queue to service_role;

-- 2. Rules that read groups without asking group_members -------------------------------------------

create or replace function public._is_group_owner(p_group uuid)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (select 1 from public.groups
                 where id = p_group and created_by = auth.uid() and deleted_at is null);
$$;

drop policy if exists "Members and invitees read groups" on public.groups;
create policy "Members and invitees read groups" on public.groups for select to authenticated
  using (deleted_at is null and (created_by = (select auth.uid()) or public._has_group_membership(id)));
drop policy if exists "Users create their own groups" on public.groups;
create policy "Users create their own groups" on public.groups for insert to authenticated
  with check (created_by = (select auth.uid()) and is_direct = false
              and deleted_at is null and deleted_by is null);
drop policy if exists "Owner updates group" on public.groups;
create policy "Owner updates group" on public.groups for update to authenticated
  using (created_by = (select auth.uid()) and deleted_at is null)
  with check (created_by = (select auth.uid()) and deleted_at is null);
-- No app deletes the row directly, and it would skip the 31 days: delete_group is the only way.
drop policy if exists "Owner deletes group" on public.groups;

-- Notifications about a deleted group are hidden, and come back with it. Answers only for the caller.
create or replace function public._my_deleted_group_ids()
returns setof uuid language sql stable security definer set search_path to 'public'
as $$
  select group_id from public.deleted_group_members where user_id = auth.uid();
$$;
revoke execute on function public._my_deleted_group_ids() from public, anon;
grant execute on function public._my_deleted_group_ids() to authenticated;

drop policy if exists "Users can read own notifications" on public.notifications;
create policy "Users can read own notifications" on public.notifications for select to authenticated
  using ((select auth.uid()) = user_id
         and (group_id is null or group_id not in (select public._my_deleted_group_ids())));

-- Nobody joins or is invited while the group is deleted. The lock is the one the foreign key takes
-- anyway; taking it first makes an insert that races delete_group wait and then see the deletion.
create or replace function public.group_members_not_deleted()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_deleted timestamptz;
begin
  select g.deleted_at into v_deleted from public.groups g where g.id = new.group_id for key share;
  if v_deleted is not null then
    raise exception 'This group was deleted' using errcode = '42501';
  end if;
  return new;
end;
$function$;
revoke execute on function public.group_members_not_deleted() from public, anon, authenticated;
drop trigger if exists group_members_not_deleted on public.group_members;
create trigger group_members_not_deleted before insert on public.group_members
  for each row execute function public.group_members_not_deleted();

-- The invite link keeps its code through a delete and restore.
create or replace function public.rotate_invite_on_member_removal()
returns trigger language plpgsql security definer set search_path to 'public'
as $$
begin
  if old.user_id is distinct from auth.uid() then
    update public.groups
    set invite_code = substr(md5(gen_random_uuid()::text), 1, 10)
    where id = old.group_id and not is_direct and deleted_at is null;
  end if;
  return null;
end;
$$;

create or replace function public.join_group_by_invite(p_code text)
 returns uuid language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_group uuid;
begin
  if auth.uid() is null then
    raise exception 'You need to be signed in to join a group';
  end if;

  select id into v_group from public.groups
  where invite_code = p_code and not is_direct and deleted_at is null;
  if v_group is null then
    raise exception 'This invite link is invalid or has been reset';
  end if;

  update public.group_members set status = 'accepted'
  where group_id = v_group and user_id = auth.uid();

  if not found then
    insert into public.group_members (group_id, user_id, status) values (v_group, auth.uid(), 'accepted');
  end if;

  return v_group;
end;
$function$;

-- 3. Delete, list, restore ------------------------------------------------------------------------

create or replace function public._deleted_group_kept_for()
returns interval language sql immutable set search_path to 'public'
as $$ select interval '31 days' $$;
revoke execute on function public._deleted_group_kept_for() from public, anon, authenticated;

-- Returns no paths: the photos stay until the group is gone for good (the apps up to Beta 7 remove
-- whatever is returned).
create or replace function public.delete_group(p_group_id uuid)
returns text[]
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_group public.groups;
begin
  select * into v_group from public.groups where id = p_group_id for update;
  if auth.uid() is null or v_group.id is null or v_group.created_by is distinct from auth.uid() then
    raise exception 'Only the group owner can delete this group';
  end if;
  if v_group.is_direct then
    raise exception 'This group can''t be deleted';
  end if;
  if v_group.deleted_at is not null then
    return '{}';  -- a second tap, or a retry after a lost answer
  end if;

  update public.groups set deleted_at = now(), deleted_by = auth.uid() where id = p_group_id;
  -- One statement, so a member who accepts or archives at the same moment is moved as they are.
  with moved as (
    delete from public.group_members where group_id = p_group_id returning *
  )
  insert into public.deleted_group_members (id, group_id, user_id, nickname, status, archived_at)
  select m.id, m.group_id, m.user_id, m.nickname, m.status, a.archived_at
  from moved m
  left join public.group_archives a on a.group_id = m.group_id and a.user_id = m.user_id;
  delete from public.group_chat_push_queue where group_id = p_group_id;
  return '{}';
end;
$function$;

-- The groups the caller can still bring back, latest first. days_left counts the started day: 31
-- right after deleting, 1 on the last day.
create or replace function public.get_deleted_groups()
returns table (group_id uuid, name text, deleted_at timestamptz, deleted_by_name text, days_left int)
language sql
stable
security definer
set search_path to 'public'
as $function$
  select g.id, g.name, g.deleted_at, p.full_name,
         ceil(extract(epoch from g.deleted_at + public._deleted_group_kept_for() - now()) / 86400)::int
  from public.deleted_group_members m
  join public.groups g on g.id = m.group_id
  left join public.profiles p on p.id = g.deleted_by
  where m.user_id = auth.uid() and m.status = 'accepted'
    and g.deleted_at > now() - public._deleted_group_kept_for()
  order by g.deleted_at desc, g.id;
$function$;
revoke execute on function public.get_deleted_groups() from public, anon;
grant execute on function public.get_deleted_groups() to authenticated;

-- 'restored' (also when another member was faster), or 'not_found': gone for good, or not mine.
create or replace function public.restore_group(p_group_id uuid)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_group public.groups;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  select * into v_group from public.groups where id = p_group_id for update;
  if v_group.id is not null and v_group.deleted_at is null
     and exists (select 1 from public.group_members m
                 where m.group_id = p_group_id and m.user_id = v_me and m.status = 'accepted') then
    return 'restored';
  end if;
  if v_group.id is null or v_group.deleted_at is null
     or v_group.deleted_at <= now() - public._deleted_group_kept_for()
     or not exists (select 1 from public.deleted_group_members m
                    where m.group_id = p_group_id and m.user_id = v_me and m.status = 'accepted') then
    return 'not_found';
  end if;

  update public.groups set deleted_at = null, deleted_by = null where id = p_group_id;
  insert into public.group_members (id, group_id, user_id, nickname, status)
  select m.id, m.group_id, m.user_id, m.nickname, m.status
  from public.deleted_group_members m where m.group_id = p_group_id
  order by m.id;
  insert into public.group_archives (group_id, user_id, archived_at)
  select m.group_id, m.user_id, m.archived_at
  from public.deleted_group_members m where m.group_id = p_group_id and m.archived_at is not null;
  delete from public.deleted_group_members where group_id = p_group_id;
  return 'restored';
end;
$function$;
revoke execute on function public.restore_group(uuid) from public, anon;
grant execute on function public.restore_group(uuid) to authenticated;

-- 4. Repeating expenses wait while the group is deleted; the next run after a restore adds the ones
-- that came due meanwhile (the same catch-up as after a missed run).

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
      v_next := case r.frequency when 'weekly' then v_next + 7 else (v_next + interval '1 month')::date end;
    end loop;

    update public.recurring_expenses set next_run = v_next where id = r.id;
  end loop;

  return v_created;
end;
$function$;

-- 5. Gone for good --------------------------------------------------------------------------------

-- Notes every photo of the group, receipts and chat, for purge-files. Never blocks the caller.
create or replace function public._queue_group_files(p_group_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  insert into public.file_purge_queue (bucket_id, path)
  select o.bucket_id, o.name from storage.objects o
  where o.bucket_id in ('receipts', 'chat-photos') and o.name like p_group_id::text || '/%'
  on conflict do nothing;
exception when others then
  raise warning 'files of group % not queued: %', p_group_id, sqlerrm;
end;
$function$;
revoke execute on function public._queue_group_files(uuid) from public, anon, authenticated;

-- Deletes the groups whose 31 days are over; everything else cascades. Returns how many.
create or replace function public.purge_deleted_groups()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_group uuid;
  v_count integer := 0;
begin
  for v_group in
    select g.id from public.groups g
    where g.deleted_at <= now() - public._deleted_group_kept_for()
    for update skip locked
  loop
    perform public._queue_group_files(v_group);
    delete from public.groups where id = v_group;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$function$;
revoke execute on function public.purge_deleted_groups() from public, anon, authenticated;

-- Asks the edge function to work through file_purge_queue. Uses the send-push secret; without it, or
-- with an empty queue, nothing is sent (returns null).
create or replace function public.request_file_purge()
returns bigint
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_secret text;
begin
  if not exists (select 1 from public.file_purge_queue) then
    return null;
  end if;
  select s.decrypted_secret into v_secret
  from vault.decrypted_secrets s where s.name = 'push_webhook_secret'
  limit 1;
  if v_secret is null or v_secret = '' then
    return null;
  end if;
  return net.http_post(
    url := 'https://xsdkwyudysilhzvlhfvd.supabase.co/functions/v1/purge-files',
    body := '{}'::jsonb,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret),
    timeout_milliseconds := 60000
  );
end;
$function$;
revoke execute on function public.request_file_purge() from public, anon, authenticated;

do $do$
begin
  if exists (select 1 from cron.job where jobname = 'purge-deleted-groups') then
    perform cron.unschedule('purge-deleted-groups');
  end if;
  perform cron.schedule('purge-deleted-groups', '30 6 * * *',
                        'select public.purge_deleted_groups(); select public.request_file_purge();');
end;
$do$;

-- 6. Account deletion sees a deleted group's members where they are kept: other people's chance to
-- restore survives, and a group only I was left in goes now.

create or replace function public.delete_my_account(p_confirmation text)
returns text
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_me uuid := auth.uid();
  v_user auth.users;
  v_ok boolean;
  v_group uuid;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;

  select * into v_user from auth.users where id = v_me;

  if (select count(*) from public.account_deletion_attempts
      where user_id = v_me and attempted_at > now() - interval '15 minutes') >= 5 then
    return 'too_many_attempts';
  end if;

  -- Password accounts confirm with their password; Google-only accounts confirm with their email
  if coalesce(v_user.encrypted_password, '') <> '' then
    v_ok := v_user.encrypted_password = crypt(coalesce(p_confirmation, ''), v_user.encrypted_password);
  else
    v_ok := lower(trim(coalesce(p_confirmation, ''))) = lower(coalesce(v_user.email, ''));
  end if;

  if not v_ok then
    insert into public.account_deletion_attempts (user_id) values (v_me);
    return 'wrong_confirmation';
  end if;

  -- 1. Stop future charges, pushes and social links
  delete from public.push_tokens where user_id = v_me;
  delete from public.recurring_expenses r
  where r.created_by = v_me or r.paid_by = v_me
     or exists (select 1 from jsonb_array_elements(r.splits) s where lower(s ->> 'user_id') = v_me::text);
  delete from public.friends where user_id = v_me or friend_id = v_me;
  delete from public.notifications where user_id = v_me;
  delete from public.group_members where user_id = v_me and coalesce(status, 'pending') <> 'accepted';
  delete from public.deleted_group_members where user_id = v_me and coalesce(status, 'pending') <> 'accepted';

  -- 2. Delete groups where nobody else is left. Deleted accounts stay as "Deleted user"
  --    members, so only count members whose account still exists.
  for v_group in
    with people as (
      select group_id, user_id, status from public.group_members
      union all
      select group_id, user_id, status from public.deleted_group_members)
    select g.id from public.groups g
    where (g.created_by = v_me or exists (
            select 1 from people m where m.group_id = g.id and m.user_id = v_me))
      and not exists (
            select 1 from people m
            join auth.users u on u.id = m.user_id
            where m.group_id = g.id and m.user_id <> v_me and m.status = 'accepted'
              and u.deleted_at is null)
  loop
    perform public._queue_group_files(v_group);
    delete from public.expense_splits
    where expenses_id in (select id from public.expenses where group_id = v_group);
    delete from public.expenses where group_id = v_group;
    delete from public.recurring_expenses where group_id = v_group;
    delete from public.group_members where group_id = v_group;
    delete from public.groups where id = v_group;
  end loop;

  -- 3. Hand remaining owned groups to the longest-standing other member who isn't deleted
  update public.groups g
  set created_by = (
    select m.user_id from (
      select id, group_id, user_id, status from public.group_members
      union all
      select id, group_id, user_id, status from public.deleted_group_members) m
    join auth.users u on u.id = m.user_id
    where m.group_id = g.id and m.user_id <> v_me and m.status = 'accepted'
      and u.deleted_at is null
    order by m.id limit 1)
  where g.created_by = v_me;

  -- 4. Anonymize the profile (shared expenses keep pointing at it as "Deleted user")
  update public.profiles
  set full_name = 'Deleted user', username = null, profile_pic_url = null, locale = null
  where id = v_me;

  -- 5. Remove the login
  delete from auth.mfa_factors where user_id = v_me;
  delete from auth.identities where user_id = v_me;
  delete from auth.refresh_tokens where user_id = v_me::text;
  delete from auth.sessions where user_id = v_me;
  update auth.users set
    email = 'deleted+' || v_me::text || '@deleted.invalid',
    encrypted_password = '',
    phone = null,
    raw_user_meta_data = '{}'::jsonb,
    raw_app_meta_data = '{"provider": "deleted", "providers": []}'::jsonb,
    banned_until = 'infinity',
    deleted_at = now()
  where id = v_me;

  delete from public.account_deletion_attempts where user_id = v_me;
  return 'deleted';
end;
$function$;
