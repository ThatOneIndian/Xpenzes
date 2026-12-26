# Pending expenses

Status: REVIEWED (2026-12-14). Decided 2026-12-14: pending expenses stay out of balances until
finalized.
Legacy reference: none (new)

## Purpose
Record an expense now whose final amount or exchange rate isn't known yet (a car rental quoted
in yen and paid at the lot, a hotel with incidentals, a bill paid by card abroad), then
**finalize** it with what was really paid. Until then it is listed, marked, but left out of
every balance and total.

## Why it's small
A pending expense is a normal expense row with a flag. Balances already come from one RPC
(`get_pair_debts`), so leaving pending rows out there covers every build, Beta 5 included. The
rest is a way to finalize it and badges so nobody mistakes it for final.

## Screens & states
- **Add expense**: a "Final amount not known yet" switch under the amount, with the hint
  "Enter the quote. You'll finalize it after you pay."
- **Group detail, expense row**: a "Pending" chip beside the amount, which shows with a leading
  "≈" (`≈¥12000`), and the line "Not in balances yet". The row's actions gain **Finalize** for
  anyone who may edit the expense.
- **Finalize sheet**: title "Finalize <description>", the quote ("Quoted ¥12000"), the final
  amount field, the "Charged to your card" field, a live preview of everyone's new share
  (old → new), and Save. Loading / save error states as in add-expense.
- **Settle-up sheet**: a note when the pair has a pending expense between them.
- **Home**: a "To finalize" row when the user has pending expenses they paid or added.

## Behavior
1. **Creating.** Turning the switch on marks the expense pending (`is_pending = true`).
   1. The amount is the quote, in the quoted currency, validated exactly as today
      (`add-expense.md` rule 1, maths and tax included).
   2. The "Charged to your card" field is hidden (it isn't known yet); the saved rate is today's
      rate for the currency, fallback if unknown (`add-expense.md` rule 6.3).
   3. Repeat is hidden and forced to none: a pending expense can't be recurring.
   4. Splits work as usual (equal / % / custom); the split preview shows "≈" amounts.
   5. Settlements are never pending.
   6. Drafts keep the switch.
2. **Not counted until finalized** (decided 2026-12-14). A pending expense is left out of:
   pair debts and everything built on them ("you owe / you are owed", group balances, settle-up
   amounts, home per-person nets), `get_pair_breakdown`, "Total you've paid", spending by
   category and the group "≈" line. It is still listed in the group's expense list, search and
   filters, and in CSV (rule 9). When it is finalized it counts in full from then on, so balances
   move once, at finalize time.
3. **Marking.** Wherever a pending expense's amount or a share of it is shown (expense row, its
   detail, the finalize preview), prefix it with "≈" and show the "Pending" chip.
4. **Editing while pending.** The normal edit screen works and keeps the expense pending; the
   switch shows on and can't be turned off there (finalizing is its own step, rule 5). Editing
   the amount also updates the quote (`quoted_amount`).
5. **Finalizing.** Allowed for the same people who may edit (`group-detail.md` "Behavior" 1:
   creator, payer, group owner).
   1. **Final amount**, in the expense's currency, pre-filled with the quote. It is the total
      actually paid, tax included (no tax field). Rule 1's number and maths rules apply, with the
      **+ − × ÷** bar above the keyboard (`add-expense.md` rule 13); it must be at least one minor unit.
   2. **Charged to your card**, in the finalizer's home currency, behaves exactly like
      `add-expense.md` rule 6 (hidden for USD and for home-currency expenses; follows the final
      amount until edited; same plausibility check and message). Leaving it untouched uses
      today's rate at finalize time, not the creation rate.
   3. **New shares.** The splits don't store their mode, so it is read from the shares:
      - If every involved member's (share > 0) current share is within one minor unit of the
        others, it was an equal split: split the final total equally again among them
        (`add-expense.md` rules 3 and 18: leftover units by turn; the same total keeps the shares).
      - Otherwise `splitUnitsByWeight(final total units, current shares as weights)`
        (`splitMath.json`), so custom and % splits keep their proportions.
      Members at 0 stay at 0 and the shares always sum exactly to the final amount. (Plain
      weighting alone would turn an equal $33.34 / 33.33 / 33.33 into 35.01 / 35.00 / 34.99 for
      $105.00, hence the equal check.) The preview lists each involved member "¥4000 → ¥4400".
   4. Who is involved and who paid can't change here. To change them, edit the expense (still
      pending) first. **Edit split** in the sheet opens the normal edit screen.
   5. Save calls `finalize_expense` (Data). On success the chip disappears and the sheet closes.
      Finalizing is one-way: a finalized expense is an ordinary expense and edits normally.
   6. If the final amount equals the quote, finalizing still records the new rate and clears
      the flag.
6. **Notifications.** Both are rendered by kind in the reader's language like `expense_added`
   (`localization.md` rules 10-13); builds that don't know a kind show `message`.
   1. Creating a pending expense sends `kind = 'expense_pending_added'` instead of
      `expense_added`, same params. English: `A added "Car rental" (pending) — your share will be
      about ¥4000`.
   2. Finalizing tells everyone with a share above 0 (except the finalizer), since everyone's
      balance changes now: `kind = 'expense_finalized'`, params `{sender, expense_id, group_id,
      group_name, is_direct, description, amount (new share), old_amount (share of the quote),
      currency}`. English: `A finalized "Car rental" — your share is ¥4400 (quoted ¥4000)`; the
      bracket is left out when the two are equal.
7. **Settle up.** Allowed as usual; the amount never includes pending expenses. When the two
   people have a pending expense between them in this group (one paid, the other has a share
   above 0), the sheet shows "Doesn't include 1 pending expense (≈¥4000). It's added once it's
   finalized." (plural: "Doesn't include 2 pending expenses."; the ≈ amount only when there is
   one). The same note shows under that pair's debt row in group detail, and as the only line
   for a pair that has nothing but pending expenses between them (no Settle Up button then).
   Settling up "even" therefore never hides a pending expense.
8. **Home "To finalize".** A card "To finalize: <n>" listing each pending expense, across the
   user's groups, that the user paid or added (description, group name, ≈amount), newest first.
   Tapping one opens its group. Hidden at 0.
9. **CSV export** (`recurring-and-export.md` rule 5): a "Status" column after "Amount (USD)",
   "Pending" or blank.
10. **Delete** works as for any expense.
11. **Offline / errors**: finalize is all-or-nothing on the server; on failure show the
    server's message and keep the sheet's input.

## Data
Migration `20261214120000_pending_expenses.sql` (with RLS unchanged: existing policies cover the
new columns), then `supabase/schema.sql`:

- `expenses.is_pending boolean not null default false`
- `expenses.quoted_amount numeric` — the quote; set by create/update while pending, frozen at
  finalize, null for ordinary expenses. Lets the finalized expense still show "Quoted ¥12000".
- `expenses.finalized_at timestamptz`, `expenses.finalized_by uuid references profiles(id)`
- CHECKs: `not (is_pending and category = 'settlement')`;
  `is_pending or finalized_at is null or quoted_amount is not null`.
- `create_expense_with_splits`: reads `is_pending` from `p_expense`; sets `quoted_amount =
  amount` when pending; raises "A pending expense can't repeat" if `p_frequency` is set.
- `update_expense_with_splits`: never changes `is_pending` (so Beta 5 builds editing a pending
  expense can't clear it by accident); while pending, keeps `quoted_amount = amount`.
- **New** `finalize_expense(p_expense_id bigint, p_expense jsonb, p_splits jsonb)` (`p_expense` =
  `{amount, exchange_rate_to_usd}`, money as text like the other RPCs), security definer, returns
  the expense as jsonb. Checks, in order: signed in;
  `_can_manage_expense`; the expense is pending ("This expense is already final"); amount
  positive and at least one minor unit; `_check_expense_input`; rate passes
  `expenses_rate_plausible`; the split users are exactly the existing split users ("Finalizing
  can't change who's in the split"); splits sum to the amount within 0.005. Then updates amount,
  rate, `is_pending = false`, `finalized_at = now()`, `finalized_by = auth.uid()`, replaces the
  splits, and inserts rule 6.2's notifications (a failure there never blocks finalizing). Grant
  to `authenticated` only.
- `create_expense_with_splits` sends rule 6.1's kind for pending expenses.
- `get_pair_debts` and `get_pair_breakdown`: add `and not e.is_pending` to the expense filter.
  Same return types, so no client change is needed for balances, and Beta 5 builds already
  get pending-free balances (tested in `supabase/tests/pending_expenses_test.sql`).
- Client reads add `is_pending, quoted_amount` to the expenses selects in group detail and home.
  Rule 7's notes come from the group's expenses and splits, which group detail already loads;
  home's "Total you've paid" and spending-by-category skip pending rows. Known gap: Beta 5
  builds still count pending rows in those two home totals until people update.
- Add `expense_pending_added` and `expense_finalized` to `render_notification` / `_l10n` for en,
  ja, zh-Hans, zh-Hant.

## Accessibility IDs
`pending_switch`, `pending_chip_<expenseId>`, `expense_detail_pending_chip`, `expense_quoted_text`,
`finalize_button_<expenseId>`, `finalize_quote_text`, `finalize_amount_field`, `finalize_charged_field`,
`finalize_share_<userId>`, `finalize_edit_split_button`, `finalize_save_button`, `pending_settle_note`,
`pending_pair_<userA>_<userB>`, `home_to_finalize_row`, `home_to_finalize_item_<expenseId>`,
screen `finalize_expense_screen`. Same on iOS and Android.

## Acceptance flow
Group "Tokyo trip": A, B, C (member order), everyone's home currency USD.
Start with no debts in the group.
1. A adds "Car rental" ¥12000, paid by A, equal, switch on → saved; repeat not offered; row
   shows `≈¥12000` + Pending + "Not in balances yet". B and C get "A added "Car rental"
   (pending) — your share will be about ¥4000".
2. B's group detail: no debt to A; under balances, "Doesn't include 1 pending expense (≈¥4000)…",
   no Settle Up button. Home totals for A, B and C are unchanged; A's "Total you've paid" too.
3. B adds "Lunch" $30 paid by B, equal → A owes B $10.00. A's Settle Up with B shows $10.00 and
   the pending note; A settles $10.00 → even, the pending note is still there.
4. A's Home shows "To finalize: 1" with "Car rental · Tokyo trip · ≈¥12000"; tapping it opens the group.
5. A opens Finalize → final amount `12000+1201` → "= ¥13201"; charged $88.47 → preview
   A ¥4000 → ¥4401, B ¥4000 → ¥4400, C ¥4000 → ¥4400 → Save. Saved rate
   0.006702 (88.47 ÷ 13201, stored as `numeric(12,6)` so rounded to 6 decimals). Chip gone; "Quoted ¥12000" in detail.
6. B and C each get "A finalized "Car rental" — your share is ¥4400 (quoted ¥4000)". B and C
   now each owe A ¥4400; the pending notes and "To finalize" are gone.
7. Finalize again is not offered; calling the RPC directly → "This expense is already final".
8. A adds a pending ¥12000 custom 6000 / 3000 / 3000, finalizes at ¥13201 → 6601 / 3300 / 3300.
9. Pending ¥12000 equal, finalized lower at ¥11000 → 3667 / 3667 / 3666.
10. Charged $5 on ¥13201 → "That conversion looks off. Check the charged amount."
11. CSV export → Status column reads Pending for open ones, blank once finalized.
12. A Beta 5 build edits a pending expense → it stays pending (checked in the newer build).

## Fixtures
New `shared/fixtures/pendingExpense.json`, function `finalizeShares(oldShares, finalTotalUnits)`
(rule 5.3: equal again when the non-zero shares are within one unit, else `splitUnitsByWeight`):

| Case | Old shares | Final units | Expected |
| --- | --- | --- | --- |
| equal stays equal, extra yen to first | 4000 / 4000 / 4000 | 13201 | 4401 / 4400 / 4400 |
| equal with leftover already given | 4001 / 4000 / 4000 | 13201 | 4401 / 4400 / 4400 |
| custom keeps proportions | 6000 / 3000 / 3000 | 13201 | 6601 / 3300 / 3300 |
| lower final amount | 4000 / 4000 / 4000 | 11000 | 3667 / 3667 / 3666 |
| uninvolved member stays 0 | 5000 / 5000 / 0 | 11001 | 5501 / 5500 / 0 |
| equal USD cents stay equal | 3334 / 3333 / 3333 | 10500 | 3500 / 3500 / 3500 |
| custom close to equal is not equal | 3400 / 3300 / 3300 | 10500 | 3570 / 3465 / 3465 |
| unchanged amount | 4000 / 4000 / 4000 | 12000 | 4000 / 4000 / 4000 |

Plus `supabase/tests/finalize_expense_test.sql`: not pending, wrong caller, changed people,
bad rate, sums off by a unit, recurring pending rejected, update keeps the flag, notifications
to every share above 0 except the finalizer; and a `get_pair_debts` case where a pending
expense is ignored until finalized.

## Open questions
Questions 2-4 were left at this draft's defaults when building started (2026-12-14): keep the
Home row, no reminder push, no receipt button in the finalize sheet.

1. ~~Count pending expenses at the quote, or leave them out?~~ **Left out until finalized**
   (decided 2026-12-14). Rule 7's note keeps settle-up honest.
2. Home "To finalize" row (rule 8): keep, or is the chip in group detail enough for v1?
3. Remind the payer to finalize (e.g. a push after 3 days)? Not in this draft.
4. Should finalizing offer the receipt photo button? Today it's one more tap via Edit.

## Notes from the build
- Rule 7's notes are computed on the device from the group's expenses and splits (already
  loaded by group detail), so no extra RPC was added.
- The Finalize button sits in the expense's detail sheet (where Edit and Delete are).
- Old builds editing a pending expense keep it pending: `update_expense_with_splits` never
  touches `is_pending`.
- `expenses.exchange_rate_to_usd` is `numeric(12,6)` in production, so the saved rate is rounded
  to 6 decimals (schema.sql said plain `numeric`; fixed in this PR).
- Device run 2026-12-15 (two test accounts, so the flow was run with 2 members: ¥12000 →
  6000/6000, finalized ¥13201 → 6601/6600): every step passed on both platforms. Not run: step 12
  (needs a Beta 5 build) and custom-split finalize on Android.

## Parity checklist
- [x] Migration + schema.sql + SQL test (`supabase/tests/pending_expenses_test.sql`, passes on the local runner; applied to production 2026-12-15)
- [x] iOS implemented, pendingExpense.json passes, acceptance flow passes on simulator
- [x] Android implemented, pendingExpense.json passes, acceptance flow passes on emulator (custom-split finalize not run)
- [x] ja / zh-Hans / zh-Hant strings
- [ ] Screenshots of both attached to the PR
- [x] Spec updated with anything learned
