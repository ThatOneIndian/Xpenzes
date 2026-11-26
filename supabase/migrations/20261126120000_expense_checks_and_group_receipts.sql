-- Fixes from the 2026-11-26 audit.
--
-- 1. Expense RPCs reject bad input instead of saving it. Before this, a null amount skipped the
--    split-total check (abs(total - null) > 0.005 is null), and zero/negative amounts, negative
--    splits and the same person twice in one split were all accepted ($10 as [+1000, -990]).
--    The checks run in both create_expense_with_splits and update_expense_with_splits, and the
--    tables get matching constraints (production data checked clean on 2026-11-26).
--
-- 2. Deleting a group no longer leaves its receipt photos behind. delete_group removes every
--    membership before it returns the photo paths, so the client's Storage delete was refused by
--    "Group members delete receipts" (membership required) and the failure was swallowed.
--    delete_group now records the returned paths for the caller in receipt_deletions, and the
--    Storage delete policy also allows a path recorded for the caller (via _may_delete_receipt).
--    The photos are still removed only after the group is gone, so a failed delete keeps them.
--
-- Test: tests/expense_checks_and_group_receipts_test.sql

-- 1. Expense input checks ---------------------------------------------------------------------

create or replace function public._check_expense_input(p_amount numeric, p_splits jsonb)
returns void
language plpgsql
stable
set search_path to 'public'
as $$
begin
  if p_amount is null or p_amount <= 0 then
    raise exception 'The amount must be a positive number';
  end if;
  if exists (select 1 from jsonb_populate_recordset(null::public.expense_splits, p_splits) s where s.user_id is null) then
    raise exception 'Every split needs a person';
  end if;
  if exists (select 1 from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
             where s.amount_owed is null or s.amount_owed < 0) then
    raise exception 'Split amounts must be zero or more';
  end if;
  if exists (select 1 from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
             group by s.user_id having count(*) > 1) then
    raise exception 'Each person can appear only once in a split';
  end if;
end;
$$;

revoke execute on function public._check_expense_input(numeric, jsonb) from public, anon, authenticated;

alter table public.expenses
  add constraint expenses_amount_positive check (amount > 0);
alter table public.expense_splits
  add constraint expense_splits_amount_owed_nonnegative check (amount_owed >= 0);
create unique index if not exists expense_splits_expense_user_key
  on public.expense_splits (expenses_id, user_id);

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

-- 2. Receipt photos of a deleted group ----------------------------------------------------------

-- Paths a user may still delete from Storage after delete_group removed their membership.
-- No client access: written by delete_group, read by _may_delete_receipt.
create table if not exists public.receipt_deletions (
  path text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.receipt_deletions enable row level security;
revoke all on public.receipt_deletions from anon, authenticated;

-- Used by the Storage delete policy, so callable by signed-in users; answers only for the caller.
create or replace function public._may_delete_receipt(p_path text)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select exists (
    select 1 from public.receipt_deletions d
    where d.path = p_path and d.user_id = (select auth.uid()) and d.created_at > now() - interval '1 day'
  );
$$;

revoke execute on function public._may_delete_receipt(text) from public, anon;
grant execute on function public._may_delete_receipt(text) to authenticated;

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

  select coalesce(array_agg(receipt_path) filter (where receipt_path is not null), '{}')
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

drop policy if exists "Group members delete receipts" on storage.objects;
create policy "Group members delete receipts" on storage.objects for delete to authenticated
  using (
    bucket_id = 'receipts'
    and (
      exists (select 1 from public.group_members gm
              where gm.group_id::text = (storage.foldername(objects.name))[1]
                and gm.user_id = auth.uid() and gm.status = 'accepted')
      or public._may_delete_receipt(objects.name)
    )
  );
