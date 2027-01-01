-- Account deletion asks for what the app asks for (specs/account.md rule 4).
-- The apps ask for the password only when the account has an email sign-in method, otherwise for the
-- email address. The server looked at the stored password alone, so a Google or Apple account that also
-- has a password (two in production on 2027-01-01) was asked for its email and then always refused.
-- Apply after 20261228120000_delete_account_content.sql (uses _delete_account).
-- Re-runnable. File is pure ASCII.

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

  -- The same test as the apps' hasPasswordLogin: an email sign-in method confirms with the password,
  -- a Google- or Apple-only account with its email address (even if a password is stored).
  if coalesce(v_user.encrypted_password, '') <> ''
     and (coalesce(v_user.raw_app_meta_data -> 'providers' ? 'email', false)
          or coalesce(v_user.raw_app_meta_data ->> 'provider' = 'email', false)
          or exists (select 1 from auth.identities i where i.user_id = v_me and i.provider = 'email')) then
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
