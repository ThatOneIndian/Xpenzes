-- Balances as a database function (specs/balances.md rule 3), replacing the per-device
-- computePairDebts so iOS and Android can't disagree.
--
-- get_pair_debts(p_group_ids uuid[] default null)
--   One row per (group, pair of people) with an open debt:
--   group_id, debtor_id, creditor_id,
--   currency    the debt's currency, or null when several currencies are mixed,
--   amount      what the debtor owes: in `currency`, or in USD when mixed (rounded),
--   amount_usd  the same debt in USD at each expense's saved rate (unrounded),
--   breakdown   {"EUR": "20.00", "USD": "10.00"}: open net per original currency, from the
--               debtor's side (can contain negatives when mixed).
--   Money values are TEXT so clients parse them straight into Decimal / BigDecimal.
--
-- SECURITY INVOKER: expenses and splits are read under the caller's RLS, so only groups the
-- caller is an accepted member of are included. p_group_ids narrows further (null = all).
--
-- Rules (shared/fixtures/balances.json):
--   - Splits where the debtor is the payer, or the amount is 0, are ignored.
--   - Per pair and currency, nets both directions. A net under half a minor unit is zero.
--   - One open currency: the debt stays in that currency, no conversion.
--   - Several: combined in USD with each expense's saved rate (fallback if missing);
--     dropped if under half a cent.

create or replace function public._currency_decimals(p_code text)
returns integer language sql immutable set search_path to 'public'
as $$
  select case when upper(coalesce(p_code, 'USD')) = 'JPY' then 0 else 2 end;
$$;

-- "1 unit = X USD" estimates, used only for expenses saved without a rate.
create or replace function public._fallback_rate_to_usd(p_code text)
returns numeric language sql immutable set search_path to 'public'
as $$
  select case upper(coalesce(p_code, 'USD'))
    when 'USD' then 1::numeric
    when 'JPY' then 1::numeric / 155
    when 'EUR' then 1.08
    when 'GBP' then 1.25
    else 1::numeric
  end;
$$;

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
           -- USD total includes settled currencies, exactly like the legacy client
           sum(c.usd) as usd,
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

revoke execute on function public.get_pair_debts(uuid[]) from public, anon;
grant execute on function public.get_pair_debts(uuid[]) to authenticated;
