# Duplicate an expense ("Add again")

Status: REVIEWED (approved 2026-12-22 for Beta 7; the details below are the builder's defaults).
Legacy reference: none (new)

## Purpose
Some expenses come round again: the same lunch, the same taxi. "Add again" opens Add expense
already filled in from an earlier one, to change what's different and save.

## Screens & states
- **Expense sheet** (group detail): an **Add again** button beside Edit and Delete.
- **Add expense**: the ordinary new-expense screen ("Add Expense"), filled in. Loading and error
  states are `add-expense.md`'s; if the expense is gone, its "Not Found" message, then back.

## Behavior
1. **Who and what.** Every member of the group sees Add again, also on expenses they can't edit:
   it only creates a new expense. Not offered on settlements.
2. **What's copied**: description, amount, currency, category (kept as is, not guessed again),
   payer (rule 3), split (rule 4), note (`expense-notes.md`), and the "Final amount not known yet" switch when the original is
   still pending (it can be turned off, as this is a new expense).
   - The amount is the saved total, tax included, so "Add tax" starts off (same as editing).
   - **Not copied**: the date (it's added now), the exchange rate and charged amount (today's rate,
     `add-expense.md` rule 6), the receipt photo, repeat, comments, and the old quote of a finalized
     expense. The group's default currency doesn't apply: the copy keeps the original's currency.
3. **Payer**: the original payer; if they are no longer a member, me. Several payers
   (`multiple-payers.md`) are copied with their amounts; if any of them has left, only the main payer
   is, by the same rule.
4. **Split**, read from the saved shares as in `add-expense.md` rules 11 and 15.5:
   1. The people with a share above 0 who are still members are involved. Members who joined later are
      not. If none of them is left, everyone is involved, equally.
      A deleted account ("Deleted user") counts as someone who left, here and in rule 3; it can still
      be ticked.
   2. If the original shares were all within one minor unit, it's Equal, among the people in 4.1.
   3. Otherwise it's Custom with each person's saved amount. When someone with a share has left,
      their amount isn't given to anyone: the form shows it as "Remaining" and it can't be saved
      until it's allocated (Split remaining does that in one tap).
5. **Draft.** A copy doesn't restore, overwrite or clear the group's half-typed new expense
   (`add-expense.md` rule 10). Leaving a copy without saving discards it.
6. **Saving** is an ordinary new expense: same validation, RPC, notifications and activity entry.
   The original doesn't change and the two aren't linked. Afterwards, back to the group.
7. Fields added to the form later (split by shares, several payers, notes) must be copied too if
   they are saved on the expense; their specs say how.

## Data
No schema change. Reads the same `expenses` and `expense_splits` columns as editing; saves with
`create_expense_with_splits`.

## Accessibility IDs
`expense_add_again_button`. The form's IDs are in `add-expense.md`.

## Acceptance flow
Group with A, B, C.
1. A adds "Lunch" $30.00, paid by B, equal, Food. Open it → Add again → "Add Expense" with Lunch,
   30.00, USD, B, Food, Equal, all three included, no repeat. Save → two Lunch rows; the first one is
   unchanged, the second is dated today.
2. C (who can't edit A's Lunch) opens it → no Edit or Delete, but Add again works.
3. ¥12000 custom 6000 / 3000 / 3000 → Add again → Custom with those amounts, "All allocated ✓".
4. Type "Half" in a new expense and go back. Add again on Lunch, change it to "Dinner", go back
   without saving → Add expense still shows "Half".
5. An expense with 8.25% tax saved as 108.25 → Add again → 108.25 with tax off.
6. A pending expense → Add again → the switch is on and can be turned off.
7. A settlement's sheet has no Add again.
8. C leaves. Add again on step 3's expense → A 6000, B 3000, "Remaining: ¥3000" → Split remaining →
   7500 / 4500.
9. An expense with a receipt photo → Add again → "Scan receipt", nothing attached.
10. Open an expense's sheet, delete that expense on another device, then Add again → "Not Found" →
    OK → the group. Edit does the same.

## Fixtures
`shared/fixtures/duplicateExpense.json` (rules 3-4).

## Notes from the build
- Device run 2026-12-22 (two test accounts): steps 1-7 and 9 passed on both platforms, step 3 with a
  two-person 8000 / 4000 split. Step 8 not run (needs a third account); the fixture covers it.
- Step 10 first failed on iOS (endless spinner, on Edit too; `add-expense.md` rule 11 has the fix).
  Retested the same day: passes on both platforms.

## Parity checklist
- [x] iOS implemented, unit tests pass, acceptance flow passes on simulator (step 8 not run)
- [x] Android implemented, unit tests pass, acceptance flow passes on emulator (step 8 not run)
- [ ] Screenshots of both attached to the PR
- [x] ja / zh-Hans / zh-Hant strings
- [x] Spec updated with anything learned
