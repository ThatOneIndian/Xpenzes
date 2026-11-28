-- Hardening from the 2026-11-26/27 external test reports. Replaces the never-applied
-- 20261126130000_receipt_path_guard_and_account_deletion.sql (removed: duplicate version number,
-- and its delete_group predated 20261126140000), built on the live definitions.
--
-- 1. receipt_path must be "<expense's group id>/<uuid>.jpg" (or null): _valid_receipt_path, a
--    CHECK on expenses, and both expense RPCs. delete_group already only frees its own folder
--    (20261126140000); this stops a mismatched path being saved at all. Index receipt_deletions(user_id).
-- 2. Expense notifications: the share uses the currency's decimals ("750 JPY", not "750.00 JPY")
--    and carries group_id.
-- 3. Edit/delete errors name everyone allowed: the person who added it, the payer, or the owner
--    (matches _can_manage_expense since 20261127120000).
-- 4. delete_my_account: deleted accounts stay in groups as "Deleted user" (decided 2026-11-26), so
--    "nobody else left" and the ownership hand-off now only count members whose account isn't
--    deleted. Recurring splits match the user id case-insensitively.
-- 5. get_pair_breakdown returns nothing when debtor = creditor.
--
-- Production data checked first (2026-11-28): no receipt paths, no uppercase recurring ids.
-- Test: tests/expense_hardening_test.sql

-- 1. Receipt path belongs to the expense's group ------------------------------------------------

create or replace function public._valid_receipt_path(p_group uuid, p_path text)
returns boolean
language sql
immutable
set search_path to 'public'
as $$
  select p_path is null
    or (p_group is not null
        and p_path ~* ('^' || p_group::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$'));
$$;
revoke execute on function public._valid_receipt_path(uuid, text) from public, anon, authenticated;

alter table public.expenses drop constraint if exists expenses_receipt_path_matches_group;
alter table public.expenses
  add constraint expenses_receipt_path_matches_group check (public._valid_receipt_path(group_id, receipt_path));

create index if not exists idx_receipt_deletions_user on public.receipt_deletions (user_id);

-- 2 + 1. create_expense_with_splits ----------------------------------------------------------------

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
    raise exception 'The receipt photo must belong to this group';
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
      insert into public.notifications (user_id, sender_id, type, message, group_id)
      select s.user_id, auth.uid(), 'expense',
             format('%s added "%s" — your share is %s %s',
                    coalesce(v_sender_name, 'Someone'), v_expense.description,
                    trim(to_char(round(s.amount_owed, public._currency_decimals(v_expense.currency)),
                                 case when public._currency_decimals(v_expense.currency) = 0
                                      then 'FM999999999990' else 'FM999999990.00' end)),
                    upper(coalesce(v_expense.currency, 'USD'))),
             v_expense.group_id
      from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
      where s.user_id <> auth.uid() and s.amount_owed > 0;
    exception when others then
      null;
    end;
  end if;

  return to_jsonb(v_expense);
end;
$function$;

-- 3 + 1. update_expense_with_splits ----------------------------------------------------------------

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
    raise exception 'Only the person who added it, the person who paid, or the group owner can edit this expense';
  end if;
  if p_splits is null or jsonb_typeof(p_splits) <> 'array' or jsonb_array_length(p_splits) = 0 then
    raise exception 'An expense needs at least one split';
  end if;

  select group_id into v_group from public.expenses where id = p_expense_id;
  select * into v_new from jsonb_populate_record(null::public.expenses, p_expense);
  perform public._check_expense_input(v_new.amount, p_splits);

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
    raise exception 'The receipt photo must belong to this group';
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

-- 3. delete_expense --------------------------------------------------------------------------------

create or replace function public.delete_expense(p_expense_id bigint)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_receipt text;
begin
  if auth.uid() is null or not public._can_manage_expense(p_expense_id) then
    raise exception 'Only the person who added it, the person who paid, or the group owner can delete this expense';
  end if;

  delete from public.expense_splits where expenses_id = p_expense_id;
  delete from public.expenses where id = p_expense_id returning receipt_path into v_receipt;
  return v_receipt;
end;
$function$;

-- 4. delete_my_account -----------------------------------------------------------------------------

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

  -- 2. Delete groups where nobody else is left. Deleted accounts stay as "Deleted user"
  --    members, so only count members whose account still exists.
  for v_group in
    select g.id from public.groups g
    where (g.created_by = v_me or exists (
            select 1 from public.group_members m where m.group_id = g.id and m.user_id = v_me))
      and not exists (
            select 1 from public.group_members m
            join auth.users u on u.id = m.user_id
            where m.group_id = g.id and m.user_id <> v_me and m.status = 'accepted'
              and u.deleted_at is null)
  loop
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
    select m.user_id from public.group_members m
    join auth.users u on u.id = m.user_id
    where m.group_id = g.id and m.user_id <> v_me and m.status = 'accepted'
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

-- 5. get_pair_breakdown: not between a person and themselves -----------------------------------------

create or replace function public.get_pair_breakdown(p_group_id uuid, p_debtor uuid, p_creditor uuid)
returns table (
  expense_id bigint,
  created_at timestamptz,
  description text,
  category text,
  paid_by uuid,
  currency text,
  amount text,
  since_even boolean
)
language sql stable security invoker set search_path to 'public'
as $$
  with pair_rows as (
    select e.id, e.created_at, e.description, e.category, e.paid_by,
           upper(coalesce(e.currency, 'USD')) as code,
           case when e.paid_by = p_creditor then sp.amount_owed else -sp.amount_owed end as signed
    from public.expenses e
    join public.expense_splits sp on sp.expenses_id = e.id
    where e.group_id = p_group_id
      and p_debtor <> p_creditor
      and coalesce(sp.amount_owed, 0) <> 0
      and ((e.paid_by = p_creditor and sp.user_id = p_debtor)
        or (e.paid_by = p_debtor and sp.user_id = p_creditor))
  ),
  running as (
    select r.*,
           row_number() over w as pos,
           abs(sum(r.signed) over (w rows between unbounded preceding and current row))
             < 0.5 / power(10::numeric, public._currency_decimals(r.code)) as even_after
    from pair_rows r
    window w as (partition by r.code order by r.created_at, r.id)
  ),
  marked as (
    select r.*, coalesce(max(case when r.even_after then r.pos end) over (partition by r.code), 0) as last_even
    from running r
  )
  select m.id, m.created_at, m.description, m.category, m.paid_by, m.code, m.signed::text, m.pos > m.last_even
  from marked m
  order by m.created_at desc, m.id desc;
$$;

revoke execute on function public.get_pair_breakdown(uuid, uuid, uuid) from public, anon;
grant execute on function public.get_pair_breakdown(uuid, uuid, uuid) to authenticated;
