-- New Taiwan dollar (TWD) as a supported currency (specs/balances.md rule 1).
--
-- TWD is shown and split in whole dollars, like JPY: Taiwan has no coins below NT$1 and prices
-- are whole numbers (ISO 4217 lists 2 minor digits, but they aren't used in practice).
--
--   1. _currency_decimals: TWD has 0 decimals (notification amounts, "750 TWD").
--   2. _plausible_rate_to_usd: TWD rates must be 0.015-0.06 USD per unit (about 17-67 TWD per
--      USD). Used by CHECK expenses_rate_plausible / recurring_expenses_rate_plausible; no TWD
--      rows exist yet, so nothing is re-validated.
--   3. _fallback_rate_to_usd: TWD 1/32 (0.03125), used only for rows saved without a rate.
--   4. store_fx_rates: the daily cron also saves TWD into fx_rates (recurring expenses use it).
--
-- ASCII only. Tests: tests/currency_twd_test.sql.

create or replace function public._currency_decimals(p_code text)
returns integer language sql immutable set search_path to 'public'
as $$
  select case when upper(coalesce(p_code, 'USD')) in ('JPY', 'TWD') then 0 else 2 end;
$$;

create or replace function public._plausible_rate_to_usd(p_code text, p_rate numeric)
returns boolean language sql immutable set search_path to 'public'
as $$
  -- Null stays allowed: readers fall back to the built-in estimate (specs/balances.md rule 2).
  select p_rate is null or case upper(coalesce(p_code, 'USD'))
    when 'USD' then p_rate = 1
    when 'JPY' then p_rate between 0.003 and 0.02
    when 'EUR' then p_rate between 0.7 and 1.6
    when 'GBP' then p_rate between 0.9 and 2.0
    when 'TWD' then p_rate between 0.015 and 0.06
    else p_rate > 0
  end;
$$;

create or replace function public._fallback_rate_to_usd(p_code text)
returns numeric language sql immutable set search_path to 'public'
as $$
  select case upper(coalesce(p_code, 'USD'))
    when 'USD' then 1::numeric
    when 'JPY' then 1::numeric / 155
    when 'EUR' then 1.08
    when 'GBP' then 1.25
    when 'TWD' then 0.03125
    else 1::numeric
  end;
$$;

create or replace function public.store_fx_rates()
 returns integer language plpgsql security definer set search_path to 'public', 'extensions'
as $function$
declare
  v_body jsonb;
  v_code text;
  v_per_usd numeric;
  v_saved integer := 0;
begin
  select r.content::jsonb into v_body
  from public.fx_rate_requests q
  join net._http_response r on r.id = q.request_id
  where r.status_code = 200
  order by q.requested_at desc
  limit 1;

  if v_body is null or v_body->>'result' <> 'success' then
    return 0;
  end if;

  foreach v_code in array array['USD', 'EUR', 'GBP', 'JPY', 'TWD'] loop
    v_per_usd := nullif(v_body->'rates'->>v_code, '')::numeric;
    if v_per_usd > 0 then
      insert into public.fx_rates (currency, rate_to_usd, updated_at)
      values (v_code, 1 / v_per_usd, now())
      on conflict (currency) do update set rate_to_usd = excluded.rate_to_usd, updated_at = now();
      v_saved := v_saved + 1;
    end if;
  end loop;

  delete from public.fx_rate_requests where requested_at < now() - interval '7 days';
  return v_saved;
end;
$function$;
