# Group spending summary

Status: REVIEWED (2026-12-15). Owner picked it for Beta 6 (idea 7) and decided that pending
expenses stay out of totals until finalized (`pending-expenses.md` rule 2).
Legacy reference: none (new). Builds on `home.md` (spending by category) and
`pending-expenses.md` (stacked on PR 102).

## Purpose
One screen per group that answers "how much did we spend, on what, and who paid what compared
with their share?".

## Screens & states
- **Entry:** a "Summary" button in the group header, next to Chat (`group_summary_button`).
  Direct (1:1) groups have it too.
- **Summary sheet**, titled "Spending summary":
  1. Period picker: **All time** (default) | **This month**.
  2. Total card: "Total spent" in the home currency (`summary_total`), "<n> expenses" under it
     (`summary_count`), and the note "In <HOME>. Settle-ups and pending expenses aren't counted."
     When the period has pending expenses, a warning line: "1 pending expense isn't counted
     yet." / "<n> pending expenses aren't counted yet." (`summary_pending_note`).
  3. **Who paid what** (`summary_people_list`): one row per person (`summary_person_<userId>`):
     name ("You" for me, first name for others, "Former member" for someone no longer in the
     group), "Paid <x> · Share <y>", and on the right the difference: green "+<amount>" when
     they paid more than their share, red "-<amount>" when less, muted "<zero>" when even.
     A caption under the title: "Share is each person's part of the spending. Settle-ups aren't
     counted, so this isn't what anyone owes."
  4. **By category** (`summary_category_list`): one row per category
     (`summary_category_<categoryId>`): icon, label, amount, whole percent of the total, and a
     bar the width of that percent.
  5. Empty (no counted expenses in the period): "No spending in this period." (`summary_empty`)
     instead of sections 3 and 4. The total shows zero; the pending note can still show.
- No loading or error state of its own: it is computed from the group data the group screen
  already loaded, and it updates when that data refreshes (realtime, pull to refresh).

## Behavior
1. **Counted expenses** are the group's expenses that are not settlements
   (`HomeStats.isSettlement`: `category = 'settlement'` or a description starting with "💸"),
   not pending (`is_pending`), and, for "This month", created on or after the start of the
   device's current calendar month (local time, `created_at`, same as `home.md` rule 3).
2. **Currency:** every amount converts to the user's home currency with that expense's saved
   rate (`balances.md` rule 4, `HomeConverter.value(amount, currency, savedRateToUSD)`), the
   same conversion Home uses. Changing the home currency in Settings re-renders at once.
3. **Total** = sum of the counted expenses' converted amounts. **Count** = number of counted
   expenses.
4. **Per person:**
   1. Paid = sum of converted amounts of counted expenses they paid (`paid_by`; with several
      payers, only their own part: `multiple-payers.md` rule 7).
   2. Share = sum of their converted `expense_splits.amount_owed` in counted expenses.
   3. Paid, share, the total and each category are each summed at full precision, then rounded
      half away from zero to the home currency's minor unit. Difference = rounded paid −
      rounded share, so each row adds up on screen. (Rounded rows may differ from the total by
      a minor unit; that is fine.)
   4. Rows: every current member (even with nothing), plus anyone else with a paid or share
      that rounds to non-zero (a former member).
   5. Order: biggest share first; ties keep the group's member order; former members come after
      current members on a tie, ordered by user id.
5. **By category:** sum of counted expenses' converted amounts per `category` (missing → 
   `general`). Rows that round to zero are hidden. Biggest first; ties in the standard category
   order (`ExpenseCategory.all`). Percent = rounded amount / rounded total, rounded to a whole
   number (display only; percents need not add up to 100).
6. **Pending count** = pending, non-settlement expenses in the period.
7. Settle-ups are left out on purpose: the summary is about spending, not balances. Balances
   stay on the group screen.

## Data
No backend change. Reads what `GroupDetailAPI.load` already selects: `expenses` (with
`is_pending` from PR 102, `exchange_rate_to_usd`), `expense_splits`, accepted `group_members`.
RLS already limits these to members of the group.

## Accessibility IDs
`group_summary_button`, `summary_period_all`, `summary_period_month`, `summary_total`,
`summary_count`, `summary_pending_note`, `summary_people_list`, `summary_person_<userId>`,
`summary_category_list`, `summary_category_<categoryId>`, `summary_empty`

## Acceptance flow
Group "Tokyo trip" with A (home USD), B and C:
1. A adds "Dinner" $90.00 food, paid by A, equal split → Summary: total $90.00, "1 expense";
   A Paid $90.00 · Share $30.00 +$60.00; B and C Share $30.00 -$30.00; Food & Drink $90.00 100%.
2. B adds "Taxi" ¥3000 transport (saved rate 0.0065), split A and B → total $109.50; B Paid
   $19.50 · Share $39.75 -$20.25; Transport $19.50 18%.
3. A settles up with C ($30.00) → nothing in the summary changes.
4. A adds a pending ¥12000 "Car rental" → nothing counted changes; "1 pending expense isn't
   counted yet." shows. Finalizing it adds it to the totals and the note goes away.
5. Switch to "This month" → only this month's expenses; an older expense drops out.
6. Change home currency to JPY in Settings → every amount re-renders in yen with no decimals.
7. Remove C from the group → C's row reads "Former member" and still shows their share.

## Fixtures
`shared/fixtures/groupSummary.json`, function `SpendingSummary.compute(expenses, shares, members,
since, toHome)`. Each expense carries `homeRate` (home units per unit of its currency), so the
test's converter is `amount × homeRate`.

## Open questions
None.

## Parity checklist
- [ ] iOS implemented, unit tests pass (CI), acceptance flow on simulator
- [ ] Android implemented, unit tests pass (CI), acceptance flow on emulator
- [ ] Screenshots of both attached to the PR
- [x] Spec updated with anything learned
