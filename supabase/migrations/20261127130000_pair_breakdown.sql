-- Settle-up breakdown (specs/settle-up.md rule 8, decided 2026-11-27): which expenses make up
-- what one member owes another in a group.
--
-- get_pair_breakdown(group, debtor, creditor) returns one row per expense (settlements included)
-- between the two, with the amount signed from the debtor's side: positive = adds to what the
-- debtor owes (the creditor paid, the debtor has a share), negative = reduces it. It uses the
-- same splits as get_pair_debts (non-zero, the split's person isn't the payer), so per currency
-- the rows add up to that currency's net in get_pair_debts.
--
-- since_even: per currency, true for rows after the last point (by created_at, id) where the
-- running balance between the two was zero (within half a minor unit). Those rows alone add up to
-- the open amount, which is what the sheet shows by default; "Show all" shows every row.
--
-- SECURITY INVOKER: the caller's row security decides which expenses they can see (accepted
-- group members), exactly like get_pair_debts.
--
-- Test: tests/pair_breakdown_test.sql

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
