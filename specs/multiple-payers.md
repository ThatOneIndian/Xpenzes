# Several people paying for one expense

Status: REVIEWED (2026-12-22). Owner approved it for Beta 7 (idea 2: "you paid ¥8,000 and Ken paid
¥4,000 on one dinner").
Legacy reference: none (new)

## Purpose
Record one expense that two or more people paid for together, with what each of them paid.

## Screens & states
- **Add / edit expense:** the "Paid by" picker gets a last entry, **Several people**. Choosing it
  shows one row per member under the picker, each with an amount field, and a line that reads
  "Remaining: ¥4000" (or a negative amount when too much is entered) or "Paid in full ✓".
- **Group detail, expense row:** "Ken +1 paid · Dec 22, 2026": the main payer (rule 3) and how many
  others.
- **Expense sheet:** "Paid by Ken +1 · Dec 22, 2026", then a "Paid by" list with everyone's amount,
  then the shares under a "Split" title.

## Behavior
1. **Entering.** Several people is offered when the group has at least two members.
   1. Amounts are what was really handed over: **tax included**, in the expense's currency. They
      must add up to the total to pay (`add-expense.md` rule 2), not to the subtotal.
   2. Blank counts as 0. Fields take plain numbers only (`add-expense.md` rule 1), no maths.
   3. Payers don't need to be in the split, and people in the split don't need to be payers.
   4. Switching from one payer to Several people fills nothing in. Picking a single person again
      goes back to one payer.
   5. The draft keeps the choice and the amounts. A receipt scan doesn't change them.
2. **Validation**, after every rule 1 check of `add-expense.md` and before the charged amount, titled
   "Check Who Paid": every non-blank amount is a number, not negative ("Paid amounts must be valid
   numbers."); then, each rounded half away from zero to the minor unit, they add up **exactly** to
   the total ("The amounts paid don't add up to the total. Remaining: <money>").
3. **Saving.** Payers are the members with an amount above 0, in group member order.
   1. Only one: saved as an ordinary expense paid by that person.
   2. Two or more: the **main payer** is whoever paid most, ties to the earlier member. It is saved
      as `paid_by`, so older app versions show a sensible payer.
4. **Who owes whom.** For each expense, everyone's position is what they paid minus their share.
   People below zero pay people above zero, largest first on both sides (ties: payers in saved
   order, debtors in split order), each paying the first person who is still owed until both sides
   are used up.
   1. This is exact in minor units, needs the fewest payments, and never makes someone who paid
      exactly their share owe or be owed. With one payer it is the old rule: each owes the payer
      their share.
   2. Example: ¥12000 split three ways, you paid 8000 and Ken paid 4000. Ken is even; Mia owes you
      4000.
   3. Only the server works this out (`get_pair_debts`, `get_pair_breakdown`), so every app version
      shows the same balances. In the settle-up breakdown, the expense is listed as paid by whichever
      of the two is owed.
5. **Who may edit or delete:** also any of the payers. New comments notify all payers.
6. **Not combined** with these; the server refuses them too:
   1. *Pending* expenses have one payer, since nobody has paid yet. Turning "Final amount not known
      yet" on goes back to one payer and hides Several people. After finalizing, edit the expense to
      add the others.
   2. *Repeating* expenses have one payer. Repeat is hidden and set to none while Several people is
      chosen.
   3. Settle-ups have one payer.
7. **Totals.** "Total you've paid" and "Balance by currency" on Home, and "Who paid what" in the
   spending summary, count for each person only what they paid.
8. **Search** finds an expense by any payer's name. **CSV** "Paid by" lists everyone with their amount:
   "Alex Kim 8000 + Ken Ito 4000".
   A former member who paid is named like any other former member (`leave-group.md` rule 6).
9. **Activity log:** a change of payers or of their amounts logs "Payer changed".
10. **"Added by"** is hidden when the person who added it is one of the payers.
11. **Editing.** Payers who are no longer members are left out of the form, so the amounts no longer
    add up and must be entered again.
    "Add again" copies the payers unless one has left (`duplicate-expense.md` rule 3).
12. **Older app versions (Beta 6 and before)** don't know about payers.
    1. They show the main payer only, with correct balances. "Total you've paid", "Balance by
       currency" and "Who paid what" there count the whole amount for the main payer.
    2. When they edit such an expense without touching amount, currency or payer (the description, the
       split), the payers are kept. Otherwise the server refuses: "Several people paid for this
       expense. Update Xpenzes to change its amount, currency or payer."

## Data
Migration `supabase/migrations/20261222140000_multiple_payers.sql`, test
`supabase/tests/multiple_payers_test.sql`.
- `expenses.payers jsonb`: null when `paid_by` paid it all; otherwise
  `[{"user_id": "<uuid>", "amount_paid": "8000"}, …]`, two or more, amounts as text (exact).
  CHECK `expenses_payers_valid`: distinct people, positive amounts, adding up to `amount`, `paid_by`
  among them, not pending, not a settlement.
- `create_expense_with_splits` and `update_expense_with_splits` read `payers` from `p_expense`. On
  update, `payers: null` means one payer; a missing key means an older app (rule 12). Signatures are
  unchanged.
- `_multi_payer_debts(payers, shares)`: rule 4 for one expense. Used by `get_pair_debts` and
  `get_pair_breakdown`.
- `_can_manage_expense`, `_log_expense_activity` and `notify_expense_comment` know all payers.
- RLS is unchanged: the column is read with the expense.

## Accessibility IDs
`payer_several` (picker entry), `payer_amount_field_<userId>`, `payers_remaining_text`,
`expense_payers_list` (expense sheet), `expense_payer_<userId>`

## Acceptance flow
JPY group with A, B (Ken) and C (Mia), signed in as A:
1. Add "Dinner" ¥12000, Several people, A 8000 → "Remaining: ¥4000" → B 4000 → "Paid in full ✓" →
   save, equal split. Balances: only C owes A ¥4000. The row says "<A> +1 paid".
2. Open it → "Paid by" lists ¥8000 and ¥4000. B can edit it too.
3. Edit: A 6000, B 6000 → C owes A ¥2000 and B ¥2000.
4. Edit: B 5000 → Save → "Check Who Paid", "Remaining: ¥1000".
5. Edit: A 12000, B blank → saved as paid by A alone; B and C owe A ¥4000 each.
6. New expense, choose Several people → Repeat is hidden. Turn on "Final amount not known yet" →
   one payer again and Several people isn't offered.
7. $100 with 10% tax: the paid amounts must add up to $110.00.
8. Beta 6 opens the expense of step 1: shows A as payer. Changing the description there keeps both
   payers; changing the amount shows the rule 12.2 message.

## Fixtures
- `shared/fixtures/payers.json`: `Payers.resolve(texts, members in order, total, currency)` (rules 2, 3).
- `shared/fixtures/balances.json` → `computePairDebts` cases with `payers` (rule 4, SQL only).
- `shared/fixtures/groupSummary.json`: a case with `payers` (rule 7).

## Open questions
None. Decided while building, easy to change later: rule 4 settles inside one expense (so Ken, who
paid exactly his share, isn't involved), and rule 6 leaves out pending and repeating expenses.

## Parity checklist
- [x] iOS implemented, unit tests pass, acceptance flow passes on simulator (steps 1-7, 2026-12-25, local test backend)
- [x] Android implemented, unit tests pass, acceptance flow passes on emulator (steps 1-7, 2026-12-25, local test backend)
- [ ] Step 8 walked on a Beta 6 build
- [ ] Screenshots of both attached to the PR
- [x] Migration applied to production (2026-12-22)
