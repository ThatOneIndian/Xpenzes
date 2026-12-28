-- Deleting an account also deletes what the person wrote and uploaded (specs/account.md rule 6).
-- Before, chat messages, comments, notes and photos stayed under "Deleted user".
-- Works for every app version: the apps still call delete_my_account(p_confirmation).
-- Builds on 20261228100000_deleted_groups.sql (deleted_group_members, file_purge_queue,
-- request_file_purge, purge-files). The deletion itself moves into _delete_account.
-- Re-runnable. File is pure ASCII.

-- What someone wrote or uploaded, in every group they are or were in (specs/account.md rule 6).
-- Expenses, splits, settlements and the activity log stay: the others' balances depend on them.
create or replace function public._erase_account_content(p_user uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  -- Files first, while the rows that name them exist. Chat photos sit in the author's folder, sent or
  -- not. Receipts count by uploader.
  insert into public.file_purge_queue (bucket_id, path)
  select o.bucket_id, o.name from storage.objects o
  where (o.bucket_id = 'chat-photos' and split_part(o.name, '/', 2) = p_user::text)
     or (o.bucket_id = 'receipts' and o.owner_id = p_user::text)
  on conflict do nothing;
  update public.expenses e set receipt_path = null
  where e.receipt_path in (
    select o.name from storage.objects o where o.bucket_id = 'receipts' and o.owner_id = p_user::text);

  -- Chat: the same soft delete as delete_group_message, so open chats of every app version show
  -- "Message deleted". Triggers clear mentions, photo columns, reactions and mention notifications.
  delete from public.group_chat_push_queue where payload ->> 'sender_id' = p_user::text;
  update public.group_messages set deleted_at = now() where author_id = p_user and deleted_at is null;
  delete from public.group_message_reactions where user_id = p_user;
  delete from public.group_chat_reads where user_id = p_user;

  delete from public.expense_comments where author_id = p_user;
  delete from public.expense_comment_reactions where user_id = p_user;
  update public.expenses set note = null
  where note is not null and coalesce(created_by, paid_by) = p_user;

  -- Rows in other people's lists carry this person's name.
  delete from public.notifications where sender_id = p_user;
  delete from public.group_archives where user_id = p_user;
  delete from public.chat_photo_deletions where user_id = p_user;
  delete from public.receipt_deletions where user_id = p_user;
end;
$function$;
revoke execute on function public._erase_account_content(uuid) from public, anon, authenticated;

-- Deletes an account and everything in rule 6. Server-only, no confirmation: delete_my_account asks for
-- it, and the owner runs this for a deletion request that came by email (supabase/README.md).
-- 'deleted' (also when it already was), or 'not_found'.
create or replace function public._delete_account(p_user uuid)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_deleted timestamptz;
  v_group uuid;
begin
  select u.deleted_at into v_deleted from auth.users u where u.id = p_user for update;
  if not found then
    return 'not_found';
  end if;
  if v_deleted is not null then
    return 'deleted';
  end if;

  -- 0. What they wrote and uploaded, in every group they were ever in
  perform public._erase_account_content(p_user);

  -- 1. Stop future charges, pushes and social links
  delete from public.push_tokens where user_id = p_user;
  delete from public.recurring_expenses r
  where r.created_by = p_user or r.paid_by = p_user
     or exists (select 1 from jsonb_array_elements(r.splits) s where lower(s ->> 'user_id') = p_user::text);
  delete from public.friends where user_id = p_user or friend_id = p_user;
  delete from public.notifications where user_id = p_user;
  delete from public.group_members where user_id = p_user and coalesce(status, 'pending') <> 'accepted';
  delete from public.deleted_group_members where user_id = p_user and coalesce(status, 'pending') <> 'accepted';

  -- 2. Delete groups where nobody else is left. Deleted accounts stay as "Deleted user"
  --    members, so only count members whose account still exists.
  for v_group in
    with people as (
      select group_id, user_id, status from public.group_members
      union all
      select group_id, user_id, status from public.deleted_group_members)
    select g.id from public.groups g
    where (g.created_by = p_user or exists (
            select 1 from people m where m.group_id = g.id and m.user_id = p_user))
      and not exists (
            select 1 from people m
            join auth.users u on u.id = m.user_id
            where m.group_id = g.id and m.user_id <> p_user and m.status = 'accepted'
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
    where m.group_id = g.id and m.user_id <> p_user and m.status = 'accepted'
      and u.deleted_at is null
    order by m.id limit 1)
  where g.created_by = p_user;

  -- 4. Anonymize the profile (shared expenses keep pointing at it as "Deleted user")
  update public.profiles
  set full_name = 'Deleted user', username = null, profile_pic_url = null, locale = null
  where id = p_user;
  update public.group_members set nickname = null where user_id = p_user and nickname is not null;
  update public.deleted_group_members set nickname = null where user_id = p_user and nickname is not null;

  -- 5. Remove the login
  delete from auth.mfa_factors where user_id = p_user;
  delete from auth.identities where user_id = p_user;
  delete from auth.refresh_tokens where user_id = p_user::text;
  delete from auth.sessions where user_id = p_user;
  delete from auth.one_time_tokens where user_id = p_user;  -- these hold the email address
  update auth.users set
    email = 'deleted+' || p_user::text || '@deleted.invalid',
    encrypted_password = '',
    phone = null,
    email_change = '',
    phone_change = '',
    raw_user_meta_data = '{}'::jsonb,
    raw_app_meta_data = '{"provider": "deleted", "providers": []}'::jsonb,
    banned_until = 'infinity',
    deleted_at = now()
  where id = p_user;

  delete from public.account_deletion_attempts where user_id = p_user;
  -- The groups removed in step 2 noted their chat photos for the caller; file_purge_queue has them.
  delete from public.chat_photo_deletions where user_id = p_user;
  begin
    perform public.request_file_purge();
  exception when others then
    raise warning 'file purge not requested: %', sqlerrm;  -- the daily run removes the files
  end;
  return 'deleted';
end;
$function$;
revoke execute on function public._delete_account(uuid) from public, anon, authenticated;

-- No friend requests to a deleted account. Older app versions still offer "+ Friend" for one in a group.
create or replace function public._refuse_deleted_friend()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_deleted timestamptz;
begin
  -- The lock waits for a deletion that is running right now.
  select u.deleted_at into v_deleted from auth.users u where u.id = new.friend_id for key share;
  if v_deleted is not null then
    raise exception 'This account was deleted';
  end if;
  return new;
end;
$function$;
revoke execute on function public._refuse_deleted_friend() from public, anon, authenticated;
drop trigger if exists refuse_deleted_friend on public.friends;
create trigger refuse_deleted_friend before insert on public.friends
  for each row execute function public._refuse_deleted_friend();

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
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;

  select * into v_user from auth.users where id = v_me;
  -- A retry after the answer got lost: the access token outlives the account by up to an hour.
  if v_user.deleted_at is not null then
    return 'deleted';
  end if;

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

  return public._delete_account(v_me);
end;
$function$;
