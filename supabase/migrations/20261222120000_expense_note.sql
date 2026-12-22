-- Notes on expenses (specs/expense-notes.md): optional free text on an expense.
--
--   expenses.note, recurring_expenses.note   new nullable columns, 1 to 1000 characters
--   _clean_expense_note          trims; blank becomes null; over 1000 characters is refused
--   create_expense_with_splits   saves p_expense.note (and keeps it on the repeating template)
--   update_expense_with_splits   saves p_expense.note; without the key (Beta 6 and older) the
--                                saved note stays
--   process_recurring_expenses   copies the template's note to each expense it creates
--   _log_expense_activity        an edit that changed the note logs 'note' (never its text)
--
-- The four existing functions are copied from schema.sql with only the note added. Signatures,
-- grants and RLS don't change: existing policies cover the new columns.

alter table public.expenses add column if not exists note text
  constraint expenses_note_length check (char_length(note) between 1 and 1000);
alter table public.recurring_expenses add column if not exists note text
  constraint recurring_expenses_note_length check (char_length(note) between 1 and 1000);

-- Trims a note (specs/expense-notes.md rule 2; blank becomes null) and rejects one over 1000 characters.
create or replace function public._clean_expense_note(p_note text)
returns text
language plpgsql
immutable
set search_path to 'public'
as $function$
declare
  v_note text := nullif(btrim(p_note, (select string_agg(chr(c), '') from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196, 8197, 8198, 8199, 8200, 8201, 8202, 8203, 8204, 8205, 8232, 8233, 8239, 8287, 8288, 12288, 65279]) c)), '');
begin
  if char_length(v_note) > 1000 then
    raise exception 'Notes can be at most 1000 characters.';
  end if;
  return v_note;
end;
$function$;
revoke execute on function public._clean_expense_note(text) from public, anon, authenticated;

create or replace function public._log_expense_activity(
  p_action text,
  p_expense public.expenses,
  p_actor uuid,
  p_old public.expenses default null,
  p_old_splits jsonb default null,
  p_splits jsonb default null,
  p_recurring boolean default false)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_settlement boolean;
  v_shares jsonb;
  v_recipient uuid;
  v_changes text[] := '{}';
begin
  begin
    v_settlement := public._is_settlement_expense(p_expense.category, p_expense.description);
    if p_splits is not null then
      select coalesce(jsonb_object_agg(s.user_id::text, s.amount_owed), '{}'::jsonb) into v_shares
      from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;
    else
      select coalesce(jsonb_object_agg(sp.user_id::text, sp.amount_owed), '{}'::jsonb) into v_shares
      from public.expense_splits sp where sp.expenses_id = p_expense.id;
    end if;
    if v_settlement then
      select (e.key)::uuid into v_recipient from jsonb_each_text(v_shares) e
      order by (e.value)::numeric desc, e.key limit 1;
    end if;

    if p_action = 'edited' then
      if p_old.amount is distinct from p_expense.amount or p_old.currency is distinct from p_expense.currency then
        v_changes := v_changes || 'amount'::text;
      end if;
      if p_old.description is distinct from p_expense.description then
        v_changes := v_changes || 'description'::text;
      end if;
      if p_old.paid_by is distinct from p_expense.paid_by then
        v_changes := v_changes || 'payer'::text;
      end if;
      if (select coalesce(jsonb_object_agg(e.key, (e.value)::numeric), '{}'::jsonb)
          from jsonb_each_text(coalesce(p_old_splits, '{}'::jsonb)) e)
         is distinct from
         (select coalesce(jsonb_object_agg(e.key, (e.value)::numeric), '{}'::jsonb)
          from jsonb_each_text(v_shares) e) then
        v_changes := v_changes || 'split'::text;
      end if;
      if p_old.category is distinct from p_expense.category then
        v_changes := v_changes || 'category'::text;
      end if;
      if p_old.receipt_path is distinct from p_expense.receipt_path then
        v_changes := v_changes || 'receipt'::text;
      end if;
      if p_old.note is distinct from p_expense.note then
        v_changes := v_changes || 'note'::text;  -- specs/expense-notes.md
      end if;
      if cardinality(v_changes) = 0 then
        return;  -- saved unchanged: nothing to log
      end if;
    end if;

    insert into public.group_activity (group_id, expense_id, actor_id, action, is_settlement, is_pending,
                                       is_recurring, description, amount, currency, old_amount, old_currency,
                                       old_description, payer_id, recipient_id, changes)
    values (p_expense.group_id, p_expense.id, p_actor, p_action, v_settlement,
            p_action = 'added' and coalesce(p_expense.is_pending, false),
            p_recurring, p_expense.description, p_expense.amount, upper(coalesce(p_expense.currency, 'USD')),
            case when p_action = 'finalized' then p_old.amount
                 when 'amount' = any(v_changes) then p_old.amount end,
            case when p_action = 'finalized' or 'amount' = any(v_changes)
                 then upper(coalesce(p_old.currency, 'USD')) end,
            case when 'description' = any(v_changes) then p_old.description end,
            p_expense.paid_by, v_recipient, v_changes);
  exception when others then
    null;
  end;
end;
$function$;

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
  v_group_name text;
  v_is_direct boolean;
  v_pending boolean;
begin
  if auth.uid() is null then
    raise exception 'You need to be signed in';
  end if;
  if p_splits is null or jsonb_typeof(p_splits) <> 'array' or jsonb_array_length(p_splits) = 0 then
    raise exception 'An expense needs at least one split';
  end if;

  select * into v_new from jsonb_populate_record(null::public.expenses, p_expense);
  perform public._check_expense_input(v_new.amount, p_splits);
  v_new.note := public._clean_expense_note(v_new.note);  -- specs/expense-notes.md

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
  v_pending := coalesce(v_new.is_pending, false);
  if v_pending and p_frequency is not null then
    raise exception 'A pending expense can''t repeat';
  end if;
  if v_pending and coalesce(v_new.category, 'general') = 'settlement' then
    raise exception 'A settlement can''t be pending';
  end if;

  insert into public.expenses (group_id, paid_by, description, amount, currency, exchange_rate_to_usd, category, receipt_path,
                               is_pending, quoted_amount, note)
  values (v_new.group_id, v_new.paid_by, v_new.description, v_new.amount, v_new.currency,
          v_new.exchange_rate_to_usd, coalesce(v_new.category, 'general'), v_new.receipt_path,
          v_pending, case when v_pending then v_new.amount end, v_new.note)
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
      (group_id, created_by, paid_by, description, amount, currency, exchange_rate_to_usd, category, splits, frequency, next_run, note)
    values
      (v_expense.group_id, auth.uid(), v_expense.paid_by, v_expense.description, v_expense.amount, v_expense.currency,
       v_expense.exchange_rate_to_usd, v_expense.category, p_splits, p_frequency,
       case p_frequency when 'weekly' then current_date + 7 else (current_date + interval '1 month')::date end,
       v_expense.note);
  end if;

  -- Tell everyone who owes a share (except the person adding it). Settlements send their own message.
  -- Pending expenses (20261214120000) use kind 'expense_pending_added' and say "about".
  -- A failure here must never block saving the expense.
  -- kind 'expense_added' + params let the apps and push show it in the reader's language.
  if v_expense.category <> 'settlement' then
    begin
      select full_name into v_sender_name from public.profiles where id = auth.uid();
      select g.name, coalesce(g.is_direct, false) into v_group_name, v_is_direct
      from public.groups g where g.id = v_expense.group_id;
      insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
      select s.user_id, auth.uid(), 'expense',
             case when v_pending then 'expense_pending_added' else 'expense_added' end,
             format(case when v_pending
                         then '%s added "%s" (pending) ' || chr(8212) || ' your share will be about %s %s'
                         else '%s added "%s" ' || chr(8212) || ' your share is %s %s' end,
                    coalesce(v_sender_name, 'Someone'), v_expense.description,
                    trim(to_char(round(s.amount_owed, public._currency_decimals(v_expense.currency)),
                                 case when public._currency_decimals(v_expense.currency) = 0
                                      then 'FM999999999990' else 'FM999999990.00' end)),
                    upper(coalesce(v_expense.currency, 'USD'))),
             v_expense.group_id,
             jsonb_build_object(
               'sender', v_sender_name,
               'sender_id', auth.uid(),
               'expense_id', v_expense.id,
               'group_id', v_expense.group_id,
               'group_name', v_group_name,
               'is_direct', coalesce(v_is_direct, false),
               'description', v_expense.description,
               'amount', round(s.amount_owed, public._currency_decimals(v_expense.currency))::text,
               'currency', upper(coalesce(v_expense.currency, 'USD')))
      from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
      where s.user_id <> auth.uid() and s.amount_owed > 0;
    exception when others then
      null;
    end;
  end if;

  perform public._log_expense_activity('added', v_expense, auth.uid(), p_splits => p_splits);  -- specs/activity-log.md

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
  v_old public.expenses;
  v_old_splits jsonb;
begin
  if auth.uid() is null or not public._can_manage_expense(p_expense_id) then
    raise exception 'Only the person who added it, the person who paid, or the group owner can edit this expense';
  end if;
  if p_splits is null or jsonb_typeof(p_splits) <> 'array' or jsonb_array_length(p_splits) = 0 then
    raise exception 'An expense needs at least one split';
  end if;

  select group_id into v_group from public.expenses where id = p_expense_id;
  -- specs/activity-log.md: the row and shares before the edit, to log what changed.
  select * into v_old from public.expenses where id = p_expense_id;
  select coalesce(jsonb_object_agg(sp.user_id::text, sp.amount_owed), '{}'::jsonb) into v_old_splits
  from public.expense_splits sp where sp.expenses_id = p_expense_id;
  select * into v_new from jsonb_populate_record(null::public.expenses, p_expense);
  perform public._check_expense_input(v_new.amount, p_splits);
  v_new.note := public._clean_expense_note(v_new.note);  -- specs/expense-notes.md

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
    receipt_path = coalesce(v_new.receipt_path, expenses.receipt_path),
    -- Builds from before notes don't send the key: keep the saved note (20261222120000).
    note = case when p_expense ? 'note' then v_new.note else expenses.note end,
    -- is_pending is never changed here (finalize_expense does that); while pending, the amount
    -- is the quote (20261214120000).
    quoted_amount = case when expenses.is_pending then v_new.amount else expenses.quoted_amount end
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

  perform public._log_expense_activity('edited', v_expense, auth.uid(), p_old => v_old,
                                       p_old_splits => v_old_splits, p_splits => p_splits);  -- specs/activity-log.md

  return to_jsonb(v_expense);
end;
$function$;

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
    select * from public.recurring_expenses where next_run <= current_date for update skip locked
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
      select v_expense_id, (s->>'user_id')::uuid, (s->>'amount_owed')::numeric
      from jsonb_array_elements(r.splits) s;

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
