-- Pending expenses (specs/pending-expenses.md): an expense whose final amount or rate isn't known
-- yet (e.g. a car rental quoted in yen, paid at the lot). It is saved now with the quote, left out
-- of every balance until it is finalized, then finalized once with what was really paid.
--
--   expenses.is_pending / quoted_amount / finalized_at / finalized_by (+ CHECKs)
--   create_expense_with_splits  reads is_pending; pending can't repeat or be a settlement;
--                               notifies with kind 'expense_pending_added'
--   update_expense_with_splits  never changes is_pending; keeps quoted_amount = amount while pending
--   finalize_expense            new: final amount + rate + rescaled splits, one-way, notifies
--                               every share > 0 with kind 'expense_finalized'
--   get_pair_debts / get_pair_breakdown   skip pending expenses (same return types)
--   render_notification + notification_strings   the two new kinds in en / ja / zh-Hans / zh-Hant
--
-- Old app builds: they never send is_pending, so they only create ordinary expenses; editing a
-- pending expense keeps it pending; balances come from get_pair_debts, so they skip pending
-- expenses too. Unknown notification kinds fall back to the English message.
-- File is pure ASCII (em dash = chr(8212), non-ASCII seed text as U&'' escapes).

-- ============================ columns ============================

alter table public.expenses add column if not exists is_pending boolean not null default false;
alter table public.expenses add column if not exists quoted_amount numeric;
alter table public.expenses add column if not exists finalized_at timestamptz;
alter table public.expenses add column if not exists finalized_by uuid references public.profiles(id);

alter table public.expenses drop constraint if exists expenses_pending_not_settlement;
alter table public.expenses add constraint expenses_pending_not_settlement
  check (not (is_pending and category = 'settlement'));
alter table public.expenses drop constraint if exists expenses_pending_has_quote;
alter table public.expenses add constraint expenses_pending_has_quote
  check (not is_pending or quoted_amount is not null);
alter table public.expenses drop constraint if exists expenses_finalized_not_pending;
alter table public.expenses add constraint expenses_finalized_not_pending
  check (finalized_at is null or not is_pending);

-- "To finalize" and the settle-up note read pending rows only.
create index if not exists idx_expenses_pending on public.expenses (group_id) where is_pending;

-- ============================ create / update ============================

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
                               is_pending, quoted_amount)
  values (v_new.group_id, v_new.paid_by, v_new.description, v_new.amount, v_new.currency,
          v_new.exchange_rate_to_usd, coalesce(v_new.category, 'general'), v_new.receipt_path,
          v_pending, case when v_pending then v_new.amount end)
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
    receipt_path = coalesce(v_new.receipt_path, expenses.receipt_path),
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

  return to_jsonb(v_expense);
end;
$function$;

-- ============================ finalize ============================

-- Finalizes a pending expense: p_expense carries amount and exchange_rate_to_usd (money as text,
-- like the other RPCs); p_splits the new shares of exactly the same people. One-way.
create or replace function public.finalize_expense(p_expense_id bigint, p_expense jsonb, p_splits jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_old public.expenses;
  v_new public.expenses;
  v_expense public.expenses;
  v_split_total numeric;
  v_decimals int;
  v_sender_name text;
  v_group_name text;
  v_is_direct boolean;
  v_old_shares jsonb;
begin
  if auth.uid() is null or not public._can_manage_expense(p_expense_id) then
    raise exception 'Only the person who added it, the person who paid, or the group owner can finalize this expense';
  end if;
  select * into v_old from public.expenses where id = p_expense_id for update;
  if not v_old.is_pending then
    raise exception 'This expense is already final';
  end if;
  if p_splits is null or jsonb_typeof(p_splits) <> 'array' or jsonb_array_length(p_splits) = 0 then
    raise exception 'An expense needs at least one split';
  end if;

  select * into v_new from jsonb_populate_record(null::public.expenses, p_expense);
  perform public._check_expense_input(v_new.amount, p_splits);
  v_decimals := public._currency_decimals(v_old.currency);
  if round(v_new.amount, v_decimals) < 1 / power(10::numeric, v_decimals) then
    raise exception 'The amount must be at least one minor unit';
  end if;
  if not public._plausible_rate_to_usd(v_old.currency, v_new.exchange_rate_to_usd) then
    raise exception 'That conversion looks off. Check the charged amount.';
  end if;

  -- Same people as before: finalizing changes amounts only (who paid and who is in stays).
  if exists (
    (select s.user_id from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
     except
     select sp.user_id from public.expense_splits sp where sp.expenses_id = p_expense_id)
    union all
    (select sp.user_id from public.expense_splits sp where sp.expenses_id = p_expense_id
     except
     select s.user_id from jsonb_populate_recordset(null::public.expense_splits, p_splits) s)
  ) then
    raise exception 'Finalizing can''t change who''s in the split';
  end if;

  select coalesce(sum(s.amount_owed), 0) into v_split_total
  from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;
  if abs(v_split_total - v_new.amount) > 0.005 then
    raise exception 'Splits (%) do not add up to the expense amount (%)', v_split_total, v_new.amount;
  end if;

  -- Old shares {user_id: amount_owed}, for the notifications.
  select coalesce(jsonb_object_agg(sp.user_id::text, sp.amount_owed), '{}'::jsonb) into v_old_shares
  from public.expense_splits sp where sp.expenses_id = p_expense_id;

  update public.expenses set
    amount = v_new.amount,
    exchange_rate_to_usd = v_new.exchange_rate_to_usd,
    is_pending = false,
    finalized_at = now(),
    finalized_by = auth.uid()
  where id = p_expense_id
  returning * into v_expense;

  delete from public.expense_splits where expenses_id = p_expense_id;
  insert into public.expense_splits (expenses_id, user_id, amount_owed)
  select p_expense_id, s.user_id, s.amount_owed
  from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;

  -- Everyone with a share (except the finalizer): their balance changes now. Never blocks.
  begin
    select full_name into v_sender_name from public.profiles where id = auth.uid();
    select g.name, coalesce(g.is_direct, false) into v_group_name, v_is_direct
    from public.groups g where g.id = v_expense.group_id;
    insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
    select s.user_id, auth.uid(), 'expense', 'expense_finalized',
           format('%s finalized "%s" ' || chr(8212) || ' your share is %s %s',
                  coalesce(v_sender_name, 'Someone'), v_expense.description,
                  trim(to_char(round(s.amount_owed, v_decimals),
                               case when v_decimals = 0 then 'FM999999999990' else 'FM999999990.00' end)),
                  upper(coalesce(v_expense.currency, 'USD')))
           || case when round(coalesce((v_old_shares ->> s.user_id::text)::numeric, 0), v_decimals) <> round(s.amount_owed, v_decimals)
                   then format(' (quoted %s %s)',
                               trim(to_char(round(coalesce((v_old_shares ->> s.user_id::text)::numeric, 0), v_decimals),
                                            case when v_decimals = 0 then 'FM999999999990' else 'FM999999990.00' end)),
                               upper(coalesce(v_expense.currency, 'USD')))
                   else '' end,
           v_expense.group_id,
           jsonb_build_object(
             'sender', v_sender_name,
             'sender_id', auth.uid(),
             'expense_id', v_expense.id,
             'group_id', v_expense.group_id,
             'group_name', v_group_name,
             'is_direct', coalesce(v_is_direct, false),
             'description', v_expense.description,
             'amount', round(s.amount_owed, v_decimals)::text,
             'old_amount', round(coalesce((v_old_shares ->> s.user_id::text)::numeric, 0), v_decimals)::text,
             'currency', upper(coalesce(v_expense.currency, 'USD')))
    from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
    where s.user_id <> auth.uid() and s.amount_owed > 0;
  exception when others then
    null;
  end;

  return to_jsonb(v_expense);
end;
$function$;

revoke execute on function public.finalize_expense(bigint, jsonb, jsonb) from public, anon;
grant execute on function public.finalize_expense(bigint, jsonb, jsonb) to authenticated;

-- ============================ balances skip pending ============================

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


-- ============================ notifications ============================

create or replace function public.render_notification(
  p_kind text, p_params jsonb, p_locale text, out title text, out body text)
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_loc text := case when p_locale in ('ja', 'zh-Hans', 'zh-Hant') then p_locale else 'en' end;
  -- Unicode White_Space, as in notify_expense_comment.
  v_ws text := (select string_agg(chr(c), '' order by c)
                from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                  8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288]) c);
  v_name text;
  v_who text;
  v_desc text;
  v_preview text;
  v_amount text;
  v_currency text;
  v_old_amount text;
  v_group text;
  v_direct boolean;
  v_key text;
  v_args text[];
begin
  title := null;
  body := null;
  if p_kind is null or p_params is null or jsonb_typeof(p_params) is distinct from 'object'
     or p_kind not in ('expense_added', 'expense_pending_added', 'expense_finalized', 'settlement', 'reminder', 'comment')
     or not (p_params ? 'sender') then
    return;
  end if;

  -- {1}: first word of the sender's name; exactly 'Deleted user' -> localized; null/blank -> Someone.
  if jsonb_typeof(p_params -> 'sender') = 'string' then
    v_name := p_params ->> 'sender';
  end if;
  if v_name = 'Deleted user' then
    v_who := public._l10n('Deleted user', v_loc);
  else
    v_who := substring(v_name from '[^' || v_ws || ']+');
    if v_who is null then
      v_who := public._l10n('Someone', v_loc);
    end if;
  end if;

  if jsonb_typeof(p_params -> 'description') = 'string' then v_desc := p_params ->> 'description'; end if;
  if jsonb_typeof(p_params -> 'preview') = 'string' then v_preview := p_params ->> 'preview'; end if;
  if jsonb_typeof(p_params -> 'group_name') = 'string' then v_group := p_params ->> 'group_name'; end if;
  if jsonb_typeof(p_params -> 'amount') = 'string' and (p_params ->> 'amount') ~ '^-?[0-9]+(\.[0-9]+)?$' then
    v_amount := p_params ->> 'amount';
  end if;
  if jsonb_typeof(p_params -> 'currency') = 'string'
     and (p_params ->> 'currency') in ('USD', 'JPY', 'EUR', 'GBP', 'TWD') then
    v_currency := p_params ->> 'currency';
  end if;
  if jsonb_typeof(p_params -> 'old_amount') = 'string' and (p_params ->> 'old_amount') ~ '^-?[0-9]+(\.[0-9]+)?$' then
    v_old_amount := p_params ->> 'old_amount';
  end if;
  v_direct := coalesce(p_params -> 'is_direct' = 'true'::jsonb, false);

  if p_kind = 'expense_added' then
    if v_desc is null or v_amount is null or v_currency is null then
      return;
    end if;
    title := public._l10n('New Expense', v_loc);
    v_key := '{1} added "{2}" ' || chr(8212) || ' your share is {3}';
    v_args := array[v_who, v_desc, public._money_text(v_amount, v_currency)];
  elsif p_kind = 'expense_pending_added' then
    if v_desc is null or v_amount is null or v_currency is null then
      return;
    end if;
    title := public._l10n('New Expense', v_loc);
    v_key := '{1} added "{2}" (pending) ' || chr(8212) || ' your share will be about {3}';
    v_args := array[v_who, v_desc, public._money_text(v_amount, v_currency)];
  elsif p_kind = 'expense_finalized' then
    if v_desc is null or v_amount is null or v_currency is null then
      return;
    end if;
    title := public._l10n('Expense Finalized', v_loc);
    -- "(quoted ...)" only when the share changed (same rounding as _money_text).
    if v_old_amount is not null and public._money_text(v_old_amount, v_currency) <> public._money_text(v_amount, v_currency) then
      v_key := '{1} finalized "{2}" ' || chr(8212) || ' your share is {3} (quoted {4})';
    else
      v_key := '{1} finalized "{2}" ' || chr(8212) || ' your share is {3}';
    end if;
    v_args := array[v_who, v_desc, public._money_text(v_amount, v_currency),
                    public._money_text(coalesce(v_old_amount, v_amount), v_currency)];
  elsif p_kind in ('settlement', 'reminder') then
    if v_amount is null or v_currency is null or (not v_direct and v_group is null) then
      return;
    end if;
    if p_kind = 'settlement' then
      title := public._l10n('Payment Received', v_loc);
      v_key := case when v_direct then '{1} posted a settlement payment of {2} with you.'
                    else '{1} posted a settlement payment of {2} with you in {3}.' end;
    else
      title := public._l10n('Payment Reminder', v_loc);
      v_key := case when v_direct then '{1} sent a friendly reminder: you owe {2}.'
                    else '{1} sent a friendly reminder: you owe {2} in {3}.' end;
    end if;
    v_args := array[v_who, public._money_text(v_amount, v_currency), coalesce(v_group, '')];
  else -- comment
    if v_desc is null or v_preview is null then
      return;
    end if;
    title := public._l10n('New Comment', v_loc);
    v_key := '{1} commented on "{2}": {3}';
    v_args := array[v_who, v_desc, v_preview];
  end if;

  body := public._fill_placeholders(public._l10n(v_key, v_loc), v_args);
end;
$function$;

-- >>> notification_strings seed (generated by supabase/scripts/gen_notification_strings.py; do not edit) >>>
insert into public.notification_strings (key, locale, value) values
  ('New Expense', 'ja', U&'\65B0\3057\3044\652F\51FA'),
  ('New Expense', 'zh-Hans', U&'\65B0\652F\51FA'),
  ('New Expense', 'zh-Hant', U&'\65B0\652F\51FA'),
  ('Payment Received', 'ja', U&'\652F\6255\3044\3092\53D7\3051\53D6\308A\307E\3057\305F'),
  ('Payment Received', 'zh-Hans', U&'\5DF2\6536\5230\4ED8\6B3E'),
  ('Payment Received', 'zh-Hant', U&'\5DF2\6536\5230\4ED8\6B3E'),
  ('Payment Reminder', 'ja', U&'\652F\6255\3044\306E\30EA\30DE\30A4\30F3\30C9'),
  ('Payment Reminder', 'zh-Hans', U&'\4ED8\6B3E\63D0\9192'),
  ('Payment Reminder', 'zh-Hant', U&'\4ED8\6B3E\63D0\9192'),
  ('New Comment', 'ja', U&'\65B0\3057\3044\30B3\30E1\30F3\30C8'),
  ('New Comment', 'zh-Hans', U&'\65B0\8BC4\8BBA'),
  ('New Comment', 'zh-Hant', U&'\65B0\7559\8A00'),
  ('Expense Finalized', 'ja', U&'\652F\51FA\304C\78BA\5B9A\3057\307E\3057\305F'),
  ('Expense Finalized', 'zh-Hans', U&'\652F\51FA\5DF2\786E\5B9A'),
  ('Expense Finalized', 'zh-Hant', U&'\652F\51FA\5DF2\78BA\5B9A'),
  ('Update', 'ja', U&'\304A\77E5\3089\305B'),
  ('Update', 'zh-Hans', U&'\52A8\6001'),
  ('Update', 'zh-Hant', U&'\52D5\614B'),
  ('Someone', 'ja', U&'\8AB0\304B'),
  ('Someone', 'zh-Hans', U&'\67D0\4EBA'),
  ('Someone', 'zh-Hant', U&'\67D0\4EBA'),
  ('Deleted user', 'ja', U&'\524A\9664\3055\308C\305F\30E6\30FC\30B6\30FC'),
  ('Deleted user', 'zh-Hans', U&'\5DF2\5220\9664\7684\7528\6237'),
  ('Deleted user', 'zh-Hant', U&'\5DF2\522A\9664\7684\4F7F\7528\8005'),
  (U&'{1} added "{2}" \2014 your share is {3}', 'ja', U&'{1}\3055\3093\304C\300C{2}\300D\3092\8FFD\52A0\3057\307E\3057\305F \2014 \3042\306A\305F\306E\8CA0\62C5\984D\306F{3}\3067\3059'),
  (U&'{1} added "{2}" \2014 your share is {3}', 'zh-Hans', U&'{1} \6DFB\52A0\4E86\201C{2}\201D\2014 \4F60\7684\5206\644A\91D1\989D\4E3A {3}'),
  (U&'{1} added "{2}" \2014 your share is {3}', 'zh-Hant', U&'{1} \65B0\589E\4E86\300C{2}\300D\2014 \4F60\7684\5206\6524\91D1\984D\70BA {3}'),
  ('{1} posted a settlement payment of {2} with you in {3}.', 'ja', U&'{1}\3055\3093\304C\300C{3}\300D\3067\3042\306A\305F\3068\306E{2}\306E\7CBE\7B97\3092\8A18\9332\3057\307E\3057\305F\3002'),
  ('{1} posted a settlement payment of {2} with you in {3}.', 'zh-Hans', U&'{1} \5728\201C{3}\201D\4E2D\8BB0\5F55\4E86\4E0E\4F60\4E4B\95F4 {2} \7684\7ED3\7B97\4ED8\6B3E\3002'),
  ('{1} posted a settlement payment of {2} with you in {3}.', 'zh-Hant', U&'{1} \5728\300C{3}\300D\4E2D\8A18\9304\4E86\8207\4F60\4E4B\9593 {2} \7684\7D50\6E05\4ED8\6B3E\3002'),
  ('{1} posted a settlement payment of {2} with you.', 'ja', U&'{1}\3055\3093\304C\3042\306A\305F\3068\306E{2}\306E\7CBE\7B97\3092\8A18\9332\3057\307E\3057\305F\3002'),
  ('{1} posted a settlement payment of {2} with you.', 'zh-Hans', U&'{1} \8BB0\5F55\4E86\4E0E\4F60\4E4B\95F4 {2} \7684\7ED3\7B97\4ED8\6B3E\3002'),
  ('{1} posted a settlement payment of {2} with you.', 'zh-Hant', U&'{1} \8A18\9304\4E86\8207\4F60\4E4B\9593 {2} \7684\7D50\6E05\4ED8\6B3E\3002'),
  ('{1} sent a friendly reminder: you owe {2} in {3}.', 'ja', U&'{1}\3055\3093\304B\3089\306E\30EA\30DE\30A4\30F3\30C9\FF1A\300C{3}\300D\3067{2}\306E\652F\6255\3044\304C\6B8B\3063\3066\3044\307E\3059\3002'),
  ('{1} sent a friendly reminder: you owe {2} in {3}.', 'zh-Hans', U&'{1} \63D0\9192\4F60\FF1A\4F60\5728\201C{3}\201D\4E2D\6B20 {2}\3002'),
  ('{1} sent a friendly reminder: you owe {2} in {3}.', 'zh-Hant', U&'{1} \63D0\9192\4F60\FF1A\4F60\5728\300C{3}\300D\4E2D\6B20 {2}\3002'),
  ('{1} sent a friendly reminder: you owe {2}.', 'ja', U&'{1}\3055\3093\304B\3089\306E\30EA\30DE\30A4\30F3\30C9\FF1A{2}\306E\652F\6255\3044\304C\6B8B\3063\3066\3044\307E\3059\3002'),
  ('{1} sent a friendly reminder: you owe {2}.', 'zh-Hans', U&'{1} \63D0\9192\4F60\FF1A\4F60\6B20 {2}\3002'),
  ('{1} sent a friendly reminder: you owe {2}.', 'zh-Hant', U&'{1} \63D0\9192\4F60\FF1A\4F60\6B20 {2}\3002'),
  ('{1} commented on "{2}": {3}', 'ja', U&'{1}\3055\3093\304C\300C{2}\300D\306B\30B3\30E1\30F3\30C8\3057\307E\3057\305F: {3}'),
  ('{1} commented on "{2}": {3}', 'zh-Hans', U&'{1} \8BC4\8BBA\4E86\201C{2}\201D\FF1A{3}'),
  ('{1} commented on "{2}": {3}', 'zh-Hant', U&'{1} \5728\300C{2}\300D\7559\8A00\FF1A{3}'),
  (U&'{1} added "{2}" (pending) \2014 your share will be about {3}', 'ja', U&'{1}\3055\3093\304C\300C{2}\300D(\672A\78BA\5B9A)\3092\8FFD\52A0\3057\307E\3057\305F \2014 \3042\306A\305F\306E\8CA0\62C5\984D\306F\7D04{3}\3067\3059'),
  (U&'{1} added "{2}" (pending) \2014 your share will be about {3}', 'zh-Hans', U&'{1} \6DFB\52A0\4E86\201C{2}\201D\FF08\5F85\5B9A\FF09\2014 \4F60\7684\5206\644A\91D1\989D\7EA6\4E3A {3}'),
  (U&'{1} added "{2}" (pending) \2014 your share will be about {3}', 'zh-Hant', U&'{1} \65B0\589E\4E86\300C{2}\300D\FF08\5F85\5B9A\FF09\2014 \4F60\7684\5206\6524\91D1\984D\7D04\70BA {3}'),
  (U&'{1} finalized "{2}" \2014 your share is {3} (quoted {4})', 'ja', U&'{1}\3055\3093\304C\300C{2}\300D\3092\78BA\5B9A\3057\307E\3057\305F \2014 \3042\306A\305F\306E\8CA0\62C5\984D\306F{3}\3067\3059(\898B\7A4D\3082\308A{4})'),
  (U&'{1} finalized "{2}" \2014 your share is {3} (quoted {4})', 'zh-Hans', U&'{1} \786E\5B9A\4E86\201C{2}\201D\2014 \4F60\7684\5206\644A\91D1\989D\4E3A {3}\FF08\62A5\4EF7 {4}\FF09'),
  (U&'{1} finalized "{2}" \2014 your share is {3} (quoted {4})', 'zh-Hant', U&'{1} \78BA\5B9A\4E86\300C{2}\300D\2014 \4F60\7684\5206\6524\91D1\984D\70BA {3}\FF08\5831\50F9 {4}\FF09'),
  (U&'{1} finalized "{2}" \2014 your share is {3}', 'ja', U&'{1}\3055\3093\304C\300C{2}\300D\3092\78BA\5B9A\3057\307E\3057\305F \2014 \3042\306A\305F\306E\8CA0\62C5\984D\306F{3}\3067\3059'),
  (U&'{1} finalized "{2}" \2014 your share is {3}', 'zh-Hans', U&'{1} \786E\5B9A\4E86\201C{2}\201D\2014 \4F60\7684\5206\644A\91D1\989D\4E3A {3}'),
  (U&'{1} finalized "{2}" \2014 your share is {3}', 'zh-Hant', U&'{1} \78BA\5B9A\4E86\300C{2}\300D\2014 \4F60\7684\5206\6524\91D1\984D\70BA {3}')
on conflict (key, locale) do update set value = excluded.value;
delete from public.notification_strings s
where not exists (select 1 from (values
  ('New Expense', 'ja'),
  ('New Expense', 'zh-Hans'),
  ('New Expense', 'zh-Hant'),
  ('Payment Received', 'ja'),
  ('Payment Received', 'zh-Hans'),
  ('Payment Received', 'zh-Hant'),
  ('Payment Reminder', 'ja'),
  ('Payment Reminder', 'zh-Hans'),
  ('Payment Reminder', 'zh-Hant'),
  ('New Comment', 'ja'),
  ('New Comment', 'zh-Hans'),
  ('New Comment', 'zh-Hant'),
  ('Expense Finalized', 'ja'),
  ('Expense Finalized', 'zh-Hans'),
  ('Expense Finalized', 'zh-Hant'),
  ('Update', 'ja'),
  ('Update', 'zh-Hans'),
  ('Update', 'zh-Hant'),
  ('Someone', 'ja'),
  ('Someone', 'zh-Hans'),
  ('Someone', 'zh-Hant'),
  ('Deleted user', 'ja'),
  ('Deleted user', 'zh-Hans'),
  ('Deleted user', 'zh-Hant'),
  (U&'{1} added "{2}" \2014 your share is {3}', 'ja'),
  (U&'{1} added "{2}" \2014 your share is {3}', 'zh-Hans'),
  (U&'{1} added "{2}" \2014 your share is {3}', 'zh-Hant'),
  ('{1} posted a settlement payment of {2} with you in {3}.', 'ja'),
  ('{1} posted a settlement payment of {2} with you in {3}.', 'zh-Hans'),
  ('{1} posted a settlement payment of {2} with you in {3}.', 'zh-Hant'),
  ('{1} posted a settlement payment of {2} with you.', 'ja'),
  ('{1} posted a settlement payment of {2} with you.', 'zh-Hans'),
  ('{1} posted a settlement payment of {2} with you.', 'zh-Hant'),
  ('{1} sent a friendly reminder: you owe {2} in {3}.', 'ja'),
  ('{1} sent a friendly reminder: you owe {2} in {3}.', 'zh-Hans'),
  ('{1} sent a friendly reminder: you owe {2} in {3}.', 'zh-Hant'),
  ('{1} sent a friendly reminder: you owe {2}.', 'ja'),
  ('{1} sent a friendly reminder: you owe {2}.', 'zh-Hans'),
  ('{1} sent a friendly reminder: you owe {2}.', 'zh-Hant'),
  ('{1} commented on "{2}": {3}', 'ja'),
  ('{1} commented on "{2}": {3}', 'zh-Hans'),
  ('{1} commented on "{2}": {3}', 'zh-Hant'),
  (U&'{1} added "{2}" (pending) \2014 your share will be about {3}', 'ja'),
  (U&'{1} added "{2}" (pending) \2014 your share will be about {3}', 'zh-Hans'),
  (U&'{1} added "{2}" (pending) \2014 your share will be about {3}', 'zh-Hant'),
  (U&'{1} finalized "{2}" \2014 your share is {3} (quoted {4})', 'ja'),
  (U&'{1} finalized "{2}" \2014 your share is {3} (quoted {4})', 'zh-Hans'),
  (U&'{1} finalized "{2}" \2014 your share is {3} (quoted {4})', 'zh-Hant'),
  (U&'{1} finalized "{2}" \2014 your share is {3}', 'ja'),
  (U&'{1} finalized "{2}" \2014 your share is {3}', 'zh-Hans'),
  (U&'{1} finalized "{2}" \2014 your share is {3}', 'zh-Hant')
) v (key, locale) where v.key = s.key and v.locale = s.locale);
-- <<< notification_strings seed <<<
