-- Follow-up to 20261126120000_expense_checks_and_group_receipts.sql (audit 2026-11-26).
--
-- 1. Lock receipt_path to the expense's own group (<group_id>/<uuid>.jpg).
--    20261126120000 lets delete_group record an expense's receipt_path in receipt_deletions so the
--    owner can remove it from Storage after memberships are gone. Without a group-prefix check on
--    receipt_path, an attacker could save another group's receipt path on an expense in their own
--    throwaway group, delete that group, and then delete the other group's photo via
--    _may_delete_receipt. Both expense RPCs, a CHECK constraint on expenses, and delete_group now
--    enforce that receipt_path belongs to the expense's group.
--    Also add the covering index on receipt_deletions(user_id) (FK advisor).
--
-- 2. delete_my_account excludes already-deleted users when deciding whether a group still has
--    living members and when handing off ownership. Accepted memberships stay as "Deleted user" so
--    balances stay complete, so checking only status = 'accepted' could transfer ownership to an
--    already-deleted account or keep an all-deleted group alive forever. Also match recurring
--    splits case-insensitively on user_id (uppercase UUIDs from clients).
--
-- Test: tests/receipt_path_guard_and_account_deletion_test.sql

-- 1. Lock receipt_path to its group ------------------------------------------------------------

create or replace function public._valid_receipt_path(p_group uuid, p_path text)
returns boolean
language sql
immutable
set search_path to 'public'
as $$
  select p_path is null
    or (
      p_group is not null
      and p_path ~* ('^' || p_group::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$')
    );
$$;

alter table public.expenses
  add constraint expenses_receipt_path_matches_group
  check (public._valid_receipt_path(group_id, receipt_path));

create index if not exists idx_receipt_deletions_user
  on public.receipt_deletions (user_id);

create or replace function public.create_expense_with_splits(p_expense jsonb, p_splits jsonb, p_frequency text default null::text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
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
  perform public._check_expense_input(v_new.amount, p_splits);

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
  if not public._valid_receipt_path(v_new.group_id, v_new.receipt_path) then
    raise exception 'Receipt path must belong to this group';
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

create or replace function public.update_expense_with_splits(p_expense_id bigint, p_expense jsonb, p_splits jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_new public.expenses;
  v_expense public.expenses;
  v_group uuid;
  v_split_total numeric;
begin
  if auth.uid() is null or not public._can_manage_expense(p_expense_id) then
    raise exception 'Only the person who paid or the group owner can edit this expense';
  end if;
  if p_splits is null or jsonb_typeof(p_splits) <> 'array' or jsonb_array_length(p_splits) = 0 then
    raise exception 'An expense needs at least one split';
  end if;

  select group_id into v_group from public.expenses where id = p_expense_id;
  select * into v_new from jsonb_populate_record(null::public.expenses, p_expense);
  perform public._check_expense_input(v_new.amount, p_splits);

  -- The payer and everyone in the split must belong to this group
  if not public._is_group_member(v_group, v_new.paid_by) then
    raise exception 'The payer must be a member of this group';
  end if;
  if exists (
    select 1 from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
    where not public._is_group_member(v_group, s.user_id)
  ) then
    raise exception 'Everyone in the split must be a member of this group';
  end if;
  if not public._valid_receipt_path(v_group, v_new.receipt_path) then
    raise exception 'Receipt path must belong to this group';
  end if;

  update public.expenses set
    paid_by = v_new.paid_by,
    description = v_new.description,
    amount = v_new.amount,
    currency = v_new.currency,
    exchange_rate_to_usd = v_new.exchange_rate_to_usd,
    category = coalesce(v_new.category, expenses.category),
    receipt_path = coalesce(v_new.receipt_path, expenses.receipt_path)
  where id = p_expense_id
  returning * into v_expense;

  delete from public.expense_splits where expenses_id = p_expense_id;

  insert into public.expense_splits (expenses_id, user_id, amount_owed)
  select p_expense_id, s.user_id, s.amount_owed
  from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;

  select coalesce(sum(s.amount_owed), 0) into v_split_total
  from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;

  if abs(v_split_total - v_expense.amount) > 0.005 then
    raise exception 'Splits (%) do not add up to the expense amount (%)', v_split_total, v_expense.amount;
  end if;

  return to_jsonb(v_expense);
end;
$function$;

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

  select coalesce(
    array_agg(receipt_path) filter (where receipt_path is not null and public._valid_receipt_path(p_group_id, receipt_path)),
    '{}'
  )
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

-- 2. delete_my_account: exclude already-deleted users & case-insensitive recurring splits ------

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
    v_ok := coalesce(v_user.email, '') <> ''
            and lower(trim(coalesce(p_confirmation, ''))) = lower(v_user.email);
  end if;

  if not v_ok then
    insert into public.account_deletion_attempts (user_id) values (v_me);
    return 'wrong_confirmation';
  end if;

  -- 1. Stop future charges, pushes and social links
  delete from public.push_tokens where user_id = v_me;
  delete from public.recurring_expenses
  where created_by = v_me or paid_by = v_me
     or exists (
       select 1 from jsonb_array_elements(splits) s
       where lower(s->>'user_id') = lower(v_me::text)
     );
  delete from public.friends where user_id = v_me or friend_id = v_me;
  delete from public.notifications where user_id = v_me;
  delete from public.group_members where user_id = v_me and coalesce(status, 'pending') <> 'accepted';

  -- 2. Delete groups where no other living accepted member is left
  for v_group in
    select g.id from public.groups g
    where (g.created_by = v_me or exists (
            select 1 from public.group_members m where m.group_id = g.id and m.user_id = v_me))
      and not exists (
            select 1 from public.group_members m
            join auth.users u on u.id = m.user_id
            where m.group_id = g.id
              and m.user_id <> v_me
              and m.status = 'accepted'
              and u.deleted_at is null)
  loop
    delete from public.expense_splits
    where expenses_id in (select id from public.expenses where group_id = v_group);
    delete from public.expenses where group_id = v_group;
    delete from public.recurring_expenses where group_id = v_group;
    delete from public.group_members where group_id = v_group;
    delete from public.groups where id = v_group;
  end loop;

  -- 3. Hand remaining owned groups to the longest-standing other living member
  update public.groups g
  set created_by = (
    select m.user_id from public.group_members m
    join auth.users u on u.id = m.user_id
    where m.group_id = g.id
      and m.user_id <> v_me
      and m.status = 'accepted'
      and u.deleted_at is null
    order by m.id limit 1)
  where g.created_by = v_me;

  -- 4. Anonymize the profile (shared expenses keep pointing at it as "Deleted user")
  update public.profiles
  set full_name = 'Deleted user', username = null, profile_pic_url = null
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
