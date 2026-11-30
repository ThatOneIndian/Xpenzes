-- Tests for migrations/20261130120000_currency_twd.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261130120000_currency_twd.sql' \
--     supabase/tests/currency_twd_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1

begin;

-- >>> MIGRATION <<<

create schema twd_test;
create function twd_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'CURRENCY TWD TEST FAILED: %', what; end if; end $$;

-- Decimals: TWD and JPY are whole units, the rest have cents.
select twd_test.check(public._currency_decimals('TWD') = 0, 'TWD has 0 decimals');
select twd_test.check(public._currency_decimals('twd') = 0, 'lower-case twd has 0 decimals');
select twd_test.check(public._currency_decimals('JPY') = 0, 'JPY unchanged');
select twd_test.check(public._currency_decimals('USD') = 2, 'USD unchanged');
select twd_test.check(public._currency_decimals(null) = 2, 'null is USD');

-- Plausibility band.
select twd_test.check(public._plausible_rate_to_usd('TWD', 0.031), 'typical TWD rate allowed');
select twd_test.check(public._plausible_rate_to_usd('TWD', 0.015), 'lower edge allowed');
select twd_test.check(public._plausible_rate_to_usd('TWD', 0.06), 'upper edge allowed');
select twd_test.check(not public._plausible_rate_to_usd('TWD', 1), 'TWD at 1 USD rejected');
select twd_test.check(not public._plausible_rate_to_usd('TWD', 32), 'inverted rate (TWD per USD) rejected');
select twd_test.check(not public._plausible_rate_to_usd('TWD', 0.0064), 'a JPY-sized rate rejected');
select twd_test.check(public._plausible_rate_to_usd('TWD', null), 'null still allowed');
select twd_test.check(public._plausible_rate_to_usd('JPY', 0.0064)
                  and not public._plausible_rate_to_usd('EUR', 0.03), 'other bands unchanged');

-- Fallback rate.
select twd_test.check(public._fallback_rate_to_usd('TWD') = 0.03125, 'TWD fallback 1/32');
select twd_test.check(public._fallback_rate_to_usd('GBP') = 1.25, 'GBP fallback unchanged');

-- store_fx_rates picks TWD out of the service response. Fake one request + response.
insert into public.fx_rate_requests (request_id, requested_at) values (-424242, now() + interval '1 minute');
insert into net._http_response (id, status_code, content)
values (-424242, 200, '{"result":"success","rates":{"USD":1,"EUR":0.9,"GBP":0.8,"JPY":150,"TWD":32}}');
select twd_test.check(public.store_fx_rates() = 5, 'five currencies saved');
select twd_test.check((select rate_to_usd from public.fx_rates where currency = 'TWD') = 1 / 32::numeric,
                      'TWD saved as 1/32 USD');

-- The CHECK constraint on expenses uses the new band (the function is called at insert time).
select twd_test.check(
  (select pg_get_constraintdef(oid) from pg_constraint where conname = 'expenses_rate_plausible')
    like '%_plausible_rate_to_usd%', 'expenses CHECK still uses the function');

select 'currency_twd tests passed' as result;

rollback;
