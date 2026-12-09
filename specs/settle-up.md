# Settle up and remind

Status: REVIEWED
Legacy reference: `app/(app)/group/[id].tsx` (settle + reminder handlers)

## Behavior
1. Each open pair debt in a group shows the debtor, creditor and amount (see `balances.md`).
2. **Settle Up** is available only to the two people in that debt. Others get a
   permission-denied message.
3. Amount entry: must be a valid positive number and no more than the current debt.
4. A settlement is saved as an expense with `category = 'settlement'`, paid by the debtor,
   with one split owed by the creditor, through `create_expense_with_splits`, in the debt's
   currency (USD for a mixed-currency debt, whose amount is already USD) at today's rate
   (verified in legacy). Description: "💸 Settle: <debtor> ➔ <creditor>". Up to one minor unit
   over the debt is accepted as rounding slack (legacy).
5. After saving, insert a notification for the other person (with `group_id`, which the
   database requires for settlement and reminder notifications). The server does
   not auto-notify for settlements. The insert sends `kind: "settlement"` and
   `params: {"expense_id": <the settlement expense id>}` plus an English `message`; the server fills
   the rest (`localization.md` rules 10-13). The database allows one settlement notification per sender
   and recipient per 8 hours, across all groups (migration `20261123120000_security_hardening.sql`);
   a blocked one is ignored silently. The payment is already saved, so never show an error for it.
6. **Remind** (creditor only): insert a notification for the debtor (with `group_id`), then
   confirm "<first name> has been reminded". The database allows one reminder per sender,
   recipient and group per 24 hours (migration `20261117160000_reminder_limit.sql`); the
   sheet shows when the next one is allowed via `reminder_available_at`. The insert sends
   `kind: "reminder"` and `params: {"amount": "30.00", "currency": "USD"}` plus an English
   `message` (`localization.md` rules 10-13).
7. Settlement expenses are excluded from spending-by-category.
8. **What's this for?** (decided 2026-11-27): the settle-up sheet lists the expenses behind the
   debt, from `get_pair_breakdown(group, debtor, creditor)`. One row per expense or settlement
   between the two (date, description, who paid, signed amount: `+` adds to what the debtor owes,
   `−` reduces it). By default only rows since the two were last even in that currency
   (`since_even`); per currency these add up exactly to the debt's amount (its `breakdown` for a
   mixed-currency debt). A **Show all** toggle lists every row. Grouped by currency with a total
   per currency when there's more than one. Collapsed until tapped.

9. **Pay <first name> with** (decided 2026-12-09, full rules in `pay-links.md`): when the signed-in
   user is the DEBTOR, the sheet lists the creditor's payment methods from
   `get_payment_methods(creditor)` (Venmo, Cash App, PayPal), each with an "Open" button that opens the
   payment app's https link (amount prefilled only where the app documents it and the debt's currency
   fits, otherwise a line says why) and a copy button for the handle. Empty, loading and error states
   never block settling. Opening a link records nothing; afterwards the sheet shows "Paid {1}? Record
   it below so your balance updates." and the payment is recorded only through the flow above. Never
   shown to the creditor.

## Data
RPCs `create_expense_with_splits`, `get_pair_breakdown`, `get_payment_methods` (rule 9); table
`notifications` (insert).

## Accessibility IDs
`debt_row_<debtorId>_<creditorId>`, `settle_up_button`, `settle_amount_field`,
`settle_confirm_button`, `remind_button`, `remind_next_text`, `settle_breakdown_toggle`,
`settle_breakdown_list`, `settle_breakdown_row_<expenseId>`, `settle_breakdown_show_all`,
`settle_breakdown_total_<currency>`, and for rule 9 `settle_pay_with_section`, `settle_pay_loading`,
`settle_pay_with_<kind>`, `settle_copy_handle_<kind>`, `settle_pay_amount_note_<kind>`,
`settle_pay_empty_text`, `settle_pay_error_text`, `settle_paid_prompt` (`pay-links.md`). The debt row itself opens Settle
up (there is no separate `settle_up_button`).

## Acceptance flow
1. B owes A $30. B taps Settle Up, enters 30 → debt disappears for both; A gets a notification.
2. B enters 40 → overpayment error.
3. A taps Remind on a debt → B receives a notification and a push.
4. B (debtor) sees "Pay <A first name> with" in the sheet; A (creditor) does not. See the acceptance
   flow in `pay-links.md`.

## Open questions
- Rate-limit reminders: **once per day** (decided 2026-11-17). One reminder per sender, per
  recipient, per group, per 24 hours, enforced in the database. The button shows when the next
  reminder is allowed.

## Parity checklist
- [x] iOS: validation + message tests pass
- [x] Android: the same tests pass
- [x] Backend: reminder limit migration + `tests/reminder_limit_test.sql` (applied to production)
- [ ] Acceptance flow with two real accounts
- [x] Spec updated
