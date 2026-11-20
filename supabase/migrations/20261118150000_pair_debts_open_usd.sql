-- get_pair_debts: amount_usd counts only currencies that are still open (specs/balances.md
-- rule 3, changed 2026-11-18). Previously a currency settled in full still added the drift
-- between the rate saved on its expense and the rate saved on its settlement, e.g. a few cents
-- on a mixed yen + dollar debt. Clients now convert debts to the home currency from amount_usd
-- (saved rates) instead of today's rate (rule 4), so this value has to be exact.
--
-- Same signature and grants as migrations/20261117140000_get_pair_debts.sql; only the `usd`
-- column of the `pairs` CTE changes.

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

