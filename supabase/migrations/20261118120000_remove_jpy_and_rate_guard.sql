-- Remove every JPY expense, and stop bad exchange rates from being saved again.
--
-- Why (investigated 2026-11-18, see supabase/README.md "Currency data fix"):
--   expenses.exchange_rate_to_usd defaults to 1.0. The Expo app only started sending a real rate
--   on 2026-05-29 (legacy commit d7607fda), so every non-USD expense saved before that has rate 1.0
--   and ¥ counted as $ wherever amounts are combined in USD. Example: a ¥25 debt showed as $25 and
--   was settled with $25.
--   The owner chose to delete all JPY expenses (ids 32, 37, 40, 49, 51, 54, 55, 61, and their
--   splits by cascade) rather than correct their rates.
--
-- Safety:
--   1. Copies the rows to schema `backup` first (not exposed through the API).
--   2. Deletes only if the JPY expenses are exactly the reviewed set; otherwise raises and changes
--      nothing, so a new JPY expense added after the review is never deleted unseen.
--   3. Adds a CHECK so a saved rate can't be implausible for its currency: USD (or no currency)
--      must be 1, JPY 0.003-0.02, EUR 0.7-1.6, GBP 0.9-2.0, anything else > 0. Null is allowed
--      (readers use the built-in fallback). It catches the old
--      default (¥ at 1.0) and an inverted rate (155 instead of 1/155).

-- 1. Backup -----------------------------------------------------------------------------------
create schema if not exists backup;
revoke all on schema backup from public, anon, authenticated;

create table if not exists backup.jpy_expenses_20261118 as
  select * from public.expenses where false;
create table if not exists backup.jpy_expense_splits_20261118 as
  select * from public.expense_splits where false;

-- 2. Delete the reviewed JPY expenses ---------------------------------------------------------
do $$
declare
  v_expected bigint[] := array[32, 37, 40, 49, 51, 54, 55, 61];
  v_found bigint[];
begin
  select coalesce(array_agg(id order by id), '{}') into v_found
  from public.expenses where upper(currency) = 'JPY';

  if v_found = '{}' then
    raise notice 'No JPY expenses; nothing to delete.';
    return;
  end if;
  if v_found <> v_expected then
    raise exception 'JPY expenses changed since review: expected %, found %. Nothing deleted.',
      v_expected, v_found;
  end if;

  insert into backup.jpy_expenses_20261118 select * from public.expenses where id = any(v_expected);
  insert into backup.jpy_expense_splits_20261118
    select * from public.expense_splits where expenses_id = any(v_expected);

  delete from public.expenses where id = any(v_expected);  -- expense_splits cascade
  raise notice 'Deleted % JPY expenses (backed up in schema backup).', array_length(v_expected, 1);
end $$;

-- 3. Rate guard -------------------------------------------------------------------------------
create or replace function public._plausible_rate_to_usd(p_code text, p_rate numeric)
returns boolean language sql immutable set search_path to 'public'
as $$
  -- Null stays allowed: readers fall back to the built-in estimate (specs/balances.md rule 2).
  select p_rate is null or case upper(coalesce(p_code, 'USD'))
    when 'USD' then p_rate = 1
    when 'JPY' then p_rate between 0.003 and 0.02
    when 'EUR' then p_rate between 0.7 and 1.6
    when 'GBP' then p_rate between 0.9 and 2.0
    else p_rate > 0
  end;
$$;

alter table public.expenses drop constraint if exists expenses_rate_plausible;
alter table public.expenses add constraint expenses_rate_plausible
  check (public._plausible_rate_to_usd(currency, exchange_rate_to_usd));

alter table public.recurring_expenses drop constraint if exists recurring_expenses_rate_plausible;
alter table public.recurring_expenses add constraint recurring_expenses_rate_plausible
  check (public._plausible_rate_to_usd(currency, exchange_rate_to_usd));
