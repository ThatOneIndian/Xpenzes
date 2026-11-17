# Settle up and remind

Status: DRAFT
Legacy reference: `app/(app)/group/[id].tsx` (settle + reminder handlers)

## Behavior
1. Each open pair debt in a group shows the debtor, creditor and amount (see `balances.md`).
2. **Settle Up** is available only to the two people in that debt. Others get a
   permission-denied message.
3. Amount entry: must be a valid positive number and no more than the current debt.
4. A settlement is saved as an expense with `category = 'settlement'`, paid by the debtor,
   with one split owed by the creditor, through `create_expense_with_splits`. Verify the
   currency/rate used for mixed-currency debts in the legacy file.
5. After saving, insert a notification for the other person. The server does not auto-notify
   for settlements.
6. **Remind** (creditor only): insert a notification for the debtor, then confirm
   "<first name> has been reminded".
7. Settlement expenses are excluded from spending-by-category.

## Data
RPC `create_expense_with_splits`; table `notifications` (insert).

## Accessibility IDs
`debt_row_<debtorId>_<creditorId>`, `settle_up_button`, `settle_amount_field`,
`settle_confirm_button`, `remind_button`

## Acceptance flow
1. B owes A $30. B taps Settle Up, enters 30 → debt disappears for both; A gets a notification.
2. B enters 40 → overpayment error.
3. A taps Remind on a debt → B receives a notification and a push.

## Open questions
- Rate-limit reminders: **once per day** (decided 2026-11-17). One reminder per sender, per
  recipient, per group, per 24 hours, enforced in the database. The button shows when the next
  reminder is allowed.

## Parity checklist
- [ ] iOS  - [ ] Android  - [ ] Screenshots  - [ ] Spec updated
