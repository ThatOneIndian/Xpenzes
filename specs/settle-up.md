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
   not auto-notify for settlements. The database allows one settlement notification per sender
   and recipient per 8 hours, across all groups (migration `20261123120000_security_hardening.sql`);
   a blocked one is ignored silently. The payment is already saved, so never show an error for it.
6. **Remind** (creditor only): insert a notification for the debtor (with `group_id`), then
   confirm "<first name> has been reminded". The database allows one reminder per sender,
   recipient and group per 24 hours (migration `20261117160000_reminder_limit.sql`); the
   sheet shows when the next one is allowed via `reminder_available_at`.
7. Settlement expenses are excluded from spending-by-category.

## Data
RPC `create_expense_with_splits`; table `notifications` (insert).

## Accessibility IDs
`debt_row_<debtorId>_<creditorId>`, `settle_up_button`, `settle_amount_field`,
`settle_confirm_button`, `remind_button`, `remind_next_text`. The debt row itself opens Settle
up (there is no separate `settle_up_button`).

## Acceptance flow
1. B owes A $30. B taps Settle Up, enters 30 → debt disappears for both; A gets a notification.
2. B enters 40 → overpayment error.
3. A taps Remind on a debt → B receives a notification and a push.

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
