-- Several people paying for one expense (specs/multiple-payers.md). Pure ASCII.
--
--  * expenses.payers: null = paid_by paid it all (every existing row); otherwise
--    [{"user_id", "amount_paid" (text)}], two or more, adding up to the amount. paid_by is who paid
--    most, so app versions that don't know the column still show a payer.
--  * Balances (get_pair_debts, get_pair_breakdown) settle each such expense by paid minus share.
--    Expenses with one payer keep their exact old path.
--  * create/update_expense_with_splits take `payers` inside p_expense; signatures are unchanged. An
--    update without the key (Beta 6 and older) keeps the payers, or is refused when it changes the
--    amount, currency or payer.
--  * All payers may edit and delete, and are told about comments.
-- Test: supabase/tests/multiple_payers_test.sql, supabase/tests/get_pair_debts_test.sql

-- Several people paying for one expense (migrations/20261222140000_multiple_payers.sql,
-- specs/multiple-payers.md). Backs CHECK expenses_payers_valid: two or more distinct people,
-- positive amounts that add up to the expense exactly, the main payer among them.
create or replace function public._payers_ok(p_payers jsonb, p_amount numeric, p_paid_by uuid)
returns boolean
language sql
immutable
set search_path to 'public'
as $function$
  select coalesce(
    count(*) >= 2
    and count(*) = count(distinct (p ->> 'user_id')::uuid)
    and bool_and((p ->> 'amount_paid')::numeric > 0)
    and sum((p ->> 'amount_paid')::numeric) = p_amount
    and bool_or((p ->> 'user_id')::uuid = p_paid_by), false)
  from jsonb_array_elements(case when jsonb_typeof(p_payers) = 'array' then p_payers else '[]'::jsonb end) p;
$function$;

alter table public.expenses add column if not exists payers jsonb;
alter table public.expenses drop constraint if exists expenses_payers_valid;
alter table public.expenses add constraint expenses_payers_valid
  check (payers is null or (not is_pending and category <> 'settlement'
    and public._payers_ok(payers, amount, paid_by)));

-- Checks p_expense's payers and returns them as saved (lowercase ids, amounts as text), or null
-- when paid_by paid it all.
create or replace function public._normalize_payers(p_expense public.expenses)
returns jsonb
language plpgsql
stable
set search_path to 'public'
as $function$
declare
  v_payers jsonb;
begin
  if p_expense.payers is null or jsonb_typeof(p_expense.payers) = 'null' then
    return null;
  end if;
  if jsonb_typeof(p_expense.payers) <> 'array' then
    raise exception 'The payers must be a list';
  end if;
  select jsonb_agg(jsonb_build_object('user_id', (p.value ->> 'user_id')::uuid,
                                      'amount_paid', trim_scale((p.value ->> 'amount_paid')::numeric)::text)
                   order by p.ordinality)
    into v_payers
  from jsonb_array_elements(p_expense.payers) with ordinality p;
  if not public._payers_ok(v_payers, p_expense.amount, p_expense.paid_by) then
    raise exception 'The amounts paid must be positive, from different people, and add up to the total';
  end if;
  if coalesce(p_expense.is_pending, false) then
    raise exception 'A pending expense can have only one payer';
  end if;
  if coalesce(p_expense.category, 'general') = 'settlement' then
    raise exception 'A settlement can have only one payer';
  end if;
  return v_payers;
end;
$function$;

revoke execute on function public._normalize_payers(public.expenses) from public, anon, authenticated;

-- Who owes whom for one expense with several payers (rule 4). Everyone's position is paid minus
-- share; debtors pay creditors, largest first on both sides (ties: saved order), until both sides
-- are used up. Laid end to end, each side covers the same length, so what a debtor pays a creditor
-- is where their stretches overlap: exact, no rounding.
-- p_shares: [{user_id, amount_owed}] in split order.
create or replace function public._multi_payer_debts(p_payers jsonb, p_shares jsonb)
returns table (debtor_id uuid, creditor_id uuid, amount numeric)
language sql
immutable
set search_path to 'public'
as $function$
  with paid as (
    select (p.value ->> 'user_id')::uuid as user_id, (p.value ->> 'amount_paid')::numeric as amount, p.ordinality as ord
    from jsonb_array_elements(p_payers) with ordinality p
  ),
  share as (
    select (s.value ->> 'user_id')::uuid as user_id, (s.value ->> 'amount_owed')::numeric as amount, s.ordinality as ord
    from jsonb_array_elements(p_shares) with ordinality s
  ),
  pos as (
    select coalesce(paid.user_id, share.user_id) as user_id,
           coalesce(paid.amount, 0) - coalesce(share.amount, 0) as net,
           paid.ord as paid_ord, share.ord as share_ord
    from paid full join share on share.user_id = paid.user_id
  ),
  creditors as (
    select user_id, net as len, sum(net) over (order by net desc, paid_ord) as hi from pos where net > 0
  ),
  debtors as (
    select user_id, -net as len, sum(-net) over (order by net, share_ord) as hi from pos where net < 0
  )
  select d.user_id, c.user_id, least(d.hi, c.hi) - greatest(d.hi - d.len, c.hi - c.len)
  from debtors d
  join creditors c on least(d.hi, c.hi) > greatest(d.hi - d.len, c.hi - c.len);
$function$;

revoke execute on function public._multi_payer_debts(jsonb, jsonb) from public, anon;
grant execute on function public._multi_payer_debts(jsonb, jsonb) to authenticated;  -- get_pair_debts is SECURITY INVOKER

-- Creator, any payer or owner, and still an accepted member of the group.
create or replace function public._can_manage_expense(p_expense_id bigint)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (
    select 1 from public.expenses e
    join public.groups g on g.id = e.group_id
    where e.id = p_expense_id
      and (e.created_by = auth.uid() or e.paid_by = auth.uid() or g.created_by = auth.uid()
           or e.payers @> jsonb_build_array(jsonb_build_object('user_id', auth.uid())))
      and public._is_group_member(e.group_id, auth.uid())
  );
$function$;

-- Unchanged except that a change of `payers` counts as a payer change.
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
      if p_old.paid_by is distinct from p_expense.paid_by or p_old.payers is distinct from p_expense.payers then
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

-- Unchanged except for `payers`.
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
  v_payers jsonb;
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
  v_payers := public._normalize_payers(v_new);  -- specs/multiple-payers.md (20261222140000)
  if v_payers is not null and p_frequency is not null then
    raise exception 'An expense with several payers can''t repeat';
  end if;
  if exists (select 1 from jsonb_array_elements(coalesce(v_payers, '[]'::jsonb)) p
             where not public._is_group_member(v_new.group_id, (p ->> 'user_id')::uuid)) then
    raise exception 'Every payer must be a member of this group';
  end if;

  insert into public.expenses (group_id, paid_by, description, amount, currency, exchange_rate_to_usd, category, receipt_path,
                               is_pending, quoted_amount, payers, note)
  values (v_new.group_id, v_new.paid_by, v_new.description, v_new.amount, v_new.currency,
          v_new.exchange_rate_to_usd, coalesce(v_new.category, 'general'), v_new.receipt_path,
          v_pending, case when v_pending then v_new.amount end, v_payers, v_new.note)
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
  v_payers jsonb;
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

  -- specs/multiple-payers.md (20261222140000). No `payers` key: an app version that doesn't know
  -- about several payers. Keep them while they still fit; never drop them silently.
  if p_expense ? 'payers' then
    v_new.is_pending := v_old.is_pending;
    v_new.category := coalesce(v_new.category, v_old.category);
    v_payers := public._normalize_payers(v_new);
    if exists (select 1 from jsonb_array_elements(coalesce(v_payers, '[]'::jsonb)) p
               where not public._is_group_member(v_group, (p ->> 'user_id')::uuid)) then
      raise exception 'Every payer must be a member of this group';
    end if;
  elsif v_old.payers is not null then
    if v_new.amount is distinct from v_old.amount or v_new.paid_by is distinct from v_old.paid_by
       or upper(coalesce(v_new.currency, 'USD')) <> upper(coalesce(v_old.currency, 'USD')) then
      raise exception 'Several people paid for this expense. Update Xpenzes to change its amount, currency or payer.';
    end if;
    v_payers := v_old.payers;
  end if;

  update public.expenses set
    paid_by = v_new.paid_by,
    payers = v_payers,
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

-- Unchanged except that every payer is told.
create or replace function public.notify_expense_comment()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_exp public.expenses;
  v_name text;
  v_group_name text;
  v_preview text;
  v_user uuid;
  -- Unicode White_Space (see expense_comments_before_write); zero-width characters are kept so
  -- emoji ZWJ sequences survive.
  v_ws text := (select '[' || string_agg(chr(c), '' order by c) || ']'
                from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                  8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288]) c);
begin
  begin
    select * into v_exp from public.expenses where id = new.expense_id;
    if not found then
      return null;
    end if;
    select full_name into v_name from public.profiles where id = new.author_id;
    select name into v_group_name from public.groups where id = new.group_id;
    v_preview := regexp_replace(new.body, v_ws || '+', ' ', 'g');
    if char_length(v_preview) > 80 then
      v_preview := left(v_preview, 80) || chr(8230);
    end if;

    for v_user in
      select r.uid from (
        select v_exp.paid_by as uid
        union
        select (p ->> 'user_id')::uuid from jsonb_array_elements(coalesce(v_exp.payers, '[]'::jsonb)) p  -- 20261222140000
        union
        select s.user_id from public.expense_splits s
        where s.expenses_id = new.expense_id and s.amount_owed > 0
      ) r
      where r.uid is not null
        and r.uid <> new.author_id
        and not (r.uid = any(coalesce(new.mentions, '{}')))
        and exists (select 1 from public.group_members m
                    where m.group_id = new.group_id and m.user_id = r.uid and m.status = 'accepted')
        and exists (select 1 from auth.users u where u.id = r.uid and u.deleted_at is null)
    loop
      insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
      values (
        v_user, new.author_id, 'comment', 'comment',
        format('%s commented on "%s": %s', coalesce(v_name, 'Someone'), coalesce(v_exp.description, ''), v_preview),
        new.group_id,
        jsonb_build_object(
          'sender', v_name,
          'sender_id', new.author_id,
          'expense_id', new.expense_id,
          'comment_id', new.id,
          'description', v_exp.description,
          'group_id', new.group_id,
          'group_name', v_group_name,
          'preview', v_preview)
      );
    end loop;
  exception when others then
    null;
  end;
  return null;
end;
$function$;

-- Unchanged for expenses with one payer; the second branch adds the others.
create or replace function public.get_pair_debts(p_group_ids uuid[] default null)
returns table (
  group_id uuid,
  debtor_id uuid,
  creditor_id uuid,
  currency text,
  amount text,
  amount_usd text,
  breakdown jsonb
)
language sql stable security invoker set search_path to 'public'
as $$
  with s as (
    -- Each split as a signed amount between the pair (a < b): positive = a owes b.
    select e.group_id,
           least(sp.user_id, e.paid_by) as a,
           greatest(sp.user_id, e.paid_by) as b,
           case when sp.user_id < e.paid_by then 1 else -1 end * sp.amount_owed as signed,
           upper(coalesce(e.currency, 'USD')) as code,
           case when e.exchange_rate_to_usd > 0 then e.exchange_rate_to_usd
                else public._fallback_rate_to_usd(e.currency) end as rate
    from public.expenses e
    join public.expense_splits sp on sp.expenses_id = e.id
    where sp.user_id is not null
      and e.paid_by is not null
      and sp.user_id <> e.paid_by
      and coalesce(sp.amount_owed, 0) <> 0
      and not e.is_pending                         -- pending expenses count once finalized (20261214120000)
      and e.payers is null
      and (p_group_ids is null or e.group_id = any(p_group_ids))

    union all

    -- Several payers (20261222140000, specs/multiple-payers.md rule 4)
    select e.group_id,
           least(d.debtor_id, d.creditor_id),
           greatest(d.debtor_id, d.creditor_id),
           case when d.debtor_id < d.creditor_id then 1 else -1 end * d.amount,
           upper(coalesce(e.currency, 'USD')),
           case when e.exchange_rate_to_usd > 0 then e.exchange_rate_to_usd
                else public._fallback_rate_to_usd(e.currency) end
    from public.expenses e
    cross join lateral public._multi_payer_debts(e.payers, (
      select jsonb_agg(jsonb_build_object('user_id', sp.user_id, 'amount_owed', sp.amount_owed) order by sp.id)
      from public.expense_splits sp where sp.expenses_id = e.id and sp.user_id is not null)) d
    where e.payers is not null
      and not e.is_pending
      and (p_group_ids is null or e.group_id = any(p_group_ids))
  ),
  per_code as (
    select s.group_id, s.a, s.b, s.code,
           sum(s.signed) as net,
           sum(s.signed * s.rate) as usd,
           abs(sum(s.signed)) >= 0.5 / power(10::numeric, public._currency_decimals(s.code)) as is_open
    from s
    group by s.group_id, s.a, s.b, s.code
  ),
  pairs as (
    select c.group_id, c.a, c.b,
           -- USD value of the currencies still open, at their saved rates. A currency that has
           -- netted to zero adds nothing (legacy added the drift between its expense and
           -- settlement rates).
           coalesce(sum(c.usd) filter (where c.is_open), 0) as usd,
           count(*) filter (where c.is_open) as n_open,
           max(c.code) filter (where c.is_open) as only_code,
           sum(c.net) filter (where c.is_open) as only_net
    from per_code c
    group by c.group_id, c.a, c.b
  )
  -- Exactly one open currency: no conversion
  select p.group_id,
         case when p.only_net > 0 then p.a else p.b end,
         case when p.only_net > 0 then p.b else p.a end,
         p.only_code,
         round(abs(p.only_net), public._currency_decimals(p.only_code))::text,
         abs(p.usd)::text,
         jsonb_build_object(p.only_code, round(abs(p.only_net), public._currency_decimals(p.only_code))::text)
  from pairs p
  where p.n_open = 1

  union all

  -- Mixed currencies: combined in USD
  select p.group_id,
         case when p.usd > 0 then p.a else p.b end,
         case when p.usd > 0 then p.b else p.a end,
         null,
         round(abs(p.usd), 2)::text,
         abs(p.usd)::text,
         (select jsonb_object_agg(
                   c.code,
                   round(case when p.usd > 0 then c.net else -c.net end, public._currency_decimals(c.code))::text)
            from per_code c
           where c.group_id = p.group_id and c.a = p.a and c.b = p.b and c.is_open)
  from pairs p
  where p.n_open > 1 and abs(p.usd) >= 0.005;
$$;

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
      and not e.is_pending                         -- 20261214120000
      and p_debtor <> p_creditor
      and coalesce(sp.amount_owed, 0) <> 0
      and e.payers is null
      and ((e.paid_by = p_creditor and sp.user_id = p_debtor)
        or (e.paid_by = p_debtor and sp.user_id = p_creditor))

    union all

    -- Several payers (20261222140000): listed as paid by whichever of the two is owed.
    select e.id, e.created_at, e.description, e.category, d.creditor_id,
           upper(coalesce(e.currency, 'USD')),
           case when d.creditor_id = p_creditor then d.amount else -d.amount end
    from public.expenses e
    cross join lateral public._multi_payer_debts(e.payers, (
      select jsonb_agg(jsonb_build_object('user_id', sp.user_id, 'amount_owed', sp.amount_owed) order by sp.id)
      from public.expense_splits sp where sp.expenses_id = e.id and sp.user_id is not null)) d
    where e.group_id = p_group_id
      and e.payers is not null
      and not e.is_pending
      and p_debtor <> p_creditor
      and ((d.debtor_id = p_debtor and d.creditor_id = p_creditor)
        or (d.debtor_id = p_creditor and d.creditor_id = p_debtor))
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
