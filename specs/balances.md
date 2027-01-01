# Balances, currency and FX

Status: REVIEWED (open question decided 2026-11-17)
Legacy reference: `utils/balances.ts`, `utils/balancesApi.ts`, `utils/currency.ts`,
`utils/fx.ts`, `utils/prefsStore.ts`

## Purpose
Work out who owes whom, and show totals in the user's home currency.

## Behavior
1. Supported currencies: USD, EUR, GBP (2 decimals), JPY and TWD (0 decimals). Pickers list them
   in that order: USD, JPY, EUR, GBP, TWD. TWD's symbol is `NT$`; it is split and shown in whole
   dollars (no coin below NT$1; added 2026-11-30).
   `formatMoney` = sign, symbol, fixed decimals (`-€3.00`, `¥1200`, `NT$351`). No thousands separators.
2. Every expense stores `exchange_rate_to_usd` (1 unit = X USD) at creation. If missing, use
   the built-in fallback (JPY 1/155, EUR 1.08, GBP 1.25, TWD 1/32, USD 1).
3. **Pair debts** (per group, per pair of people; an expense several people paid for is first settled
   by [multiple-payers](multiple-payers.md) rule 4): for each split where debtor ≠ payer, add
   the amount to that pair's running net, per currency.
   - If exactly one currency is still non-zero, the debt is in that currency, no conversion.
   - If several are non-zero, combine in USD using each expense's saved rate; `currency` is
     null and a per-currency breakdown is kept. Drop it if under half a cent in USD.
   - `amount_usd` (every debt) is the USD value at the saved rates of the currencies that are
     still open. A currency that has netted to zero adds nothing, even if its expense and its
     settlement were saved at different rates (changed 2026-11-18; legacy added that drift).
   - A net under half a minor unit counts as zero; for the totals in the home currency too (half a yen,
     not half a cent).
4. **User summary**: convert each debt to home currency, net per group, then sum positives
   into "you are owed" and negatives into "you owe".
   - **Saved rates, not today's** (decided 2026-11-18). A debt already in the home currency is
     used as is. Otherwise take its `amount_usd` (saved rates) and convert USD → home at
     today's rate (a no-op when home is USD). A debt's value never drifts with the market.
   - Same rule for anything else converted from past expenses ("Total you've paid", spending
     by category, the "≈" line in group detail): amount × the expense's saved rate → USD →
     home. Today's rate is only for USD → home.
5. Today's rates: live from `https://open.er-api.com/v6/latest/USD`; if that fails, the
   `fx_rates` table (refreshed daily by cron); if that fails, the fallbacks.
6. Home currency is `profiles.home_currency`. Changing it updates optimistically and rolls
   back if the update affects 0 rows.
7. The device remembers the last account's home currency and rates (rates as text) and starts from
   them, so Home doesn't show USD first. The loaded currency and rates replace them together, never
   one before the other (that shows wrong totals). If the home currency can't be read, the
   remembered one stays. The same for the rates: the fallbacks of rule 5 never replace remembered ones. Another account starts from the defaults (USD, built-in rates).

## Data
Today: client downloads `expenses` + `expense_splits` for all the user's accepted groups and
computes locally.

**Planned change:** move rule 3 into a Postgres function, e.g.
`get_pair_debts(p_group_ids uuid[] default null)` returning
`(group_id, debtor_id, creditor_id, currency, amount, amount_usd, breakdown jsonb)`, security
invoker, limited to groups the caller belongs to. Both apps then call the RPC. Until it
exists, each platform ports the logic and must pass `balances.json`.

## Fixtures
`shared/fixtures/balances.json`, `shared/fixtures/currency.json`

## Open questions
- RPC vs client-side: **RPC now** (decided 2026-11-17). One Postgres function, tested against
  `shared/fixtures/balances.json`; both apps call it instead of computing balances on the device.

## Notes from the build
- `get_pair_debts` returns money as text (`amount`, `amount_usd`, breakdown values) so clients
  parse straight into `Decimal` / `BigDecimal`.
- `balances.json`'s summarize case now lists its input `debts`, since clients no longer compute
  pair debts. `computePairDebts` cases run in SQL: `supabase/tests/get_pair_debts_test.sql`.
- Prefs (home currency + rates) load after full sign-in on both platforms (auth rule 8).

## Parity checklist
- [x] Backend RPC + SQL test using the fixture cases (applied to production)
- [x] iOS fixtures pass  - [x] Android fixtures pass  - [x] Spec updated
