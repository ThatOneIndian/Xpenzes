# Home dashboard

Status: DRAFT
Legacy reference: `app/(app)/(tabs)/index.tsx`

## Purpose
Show at a glance what the user owes, is owed, and this month's spending by category.

## Screens & states
- Greeting with the user's name (`profiles.full_name`).
- Two totals in home currency: "You are owed" and "You owe" (see `balances.md`).
- This month's spending by category (the user's own shares, not settlements).
- Shortcut to Friends.
- Loading, empty (no groups yet), and pull-to-refresh.

## Behavior
1. Data: user's accepted `group_members` → `expenses` for those groups → `expense_splits`.
2. Totals use `summarizeForUser`.
3. Category breakdown: sum the user's `amount_owed` per `expenses.category` for the current
   calendar month, converted to home currency, excluding `settlement`. Verify the exact
   month/category rules against the legacy file when reviewing.
4. Refresh when the tab regains focus.

## Accessibility IDs
`home_owed_total`, `home_owe_total`, `home_category_list`, `home_friends_button`

## Acceptance flow
1. Sign in as test user A who is owed money in one group → "You are owed" shows that amount
   in A's home currency; "You owe" shows zero.
2. Change home currency in Settings → totals re-render in the new currency.

## Parity checklist
- [ ] iOS  - [ ] Android  - [ ] Screenshots  - [ ] Spec updated
