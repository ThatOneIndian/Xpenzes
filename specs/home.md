# Home dashboard

Status: REVIEWED
Legacy reference: `app/(app)/(tabs)/index.tsx`

## Purpose
Show at a glance what the user owes, is owed, and this month's spending by category.

## Screens & states
- Greeting with the user's name (`profiles.full_name`).
- Two totals in home currency: "You are owed" and "You owe" (see `balances.md`).
- This month's spending by category (the user's own shares, not settlements).
- Shortcut to Friends.
- Loading, empty (no groups yet), and pull-to-refresh. Opens with the last data (`saved-data.md`).

## Behavior
1. Data: user's accepted `group_members` → `expenses` for those groups → `expense_splits`.
2. Totals use `summarizeForUser`.
3. Category breakdown: sum the user's `amount_owed` per `expenses.category` for the current
   calendar month, converted to home currency, excluding `settlement`. Verify the exact
   month/category rules against the legacy file when reviewing.
4. Refresh when the tab regains focus. Every request goes out at once; only the names for "By person"
   wait for the debts. Preferences arriving never restarts the load (they only change how it is shown).
5. **By person** (decided 2026-11-29): a card directly above "Balance by currency" with the
   user's net with each person across all groups.
   1. From the same `get_pair_debts` rows as the totals: for each row that involves the user, the
      other person's net += the row's home-currency value (the same conversion as rule 2) when
      they owe the user, −= when the user owes them. No new RPC; names come from `profiles`
      (`full_name`, else `username`, else "Someone").
   2. The totals above stay netted by group (they match the Groups tab). The card nets across
      groups, so Alice owing you $20 in A and you owing her $5 in B shows "Alice owes you $15.00 ·
      across 2 groups" ("across N groups" only when N > 1).
   3. Rows under half a minor unit of the home currency are hidden; biggest net first, ties by
      person id. Green "owes you <amount>" / red "you owe <amount>", in the home currency (changes
      with Settings at once). No rows → no card.

## Accessibility IDs
`home_owed_total`, `home_owe_total`, `home_category_list`, `home_friends_button`,
`home_people_list`, `home_person_row_<userId>`

## Acceptance flow
1. Sign in as test user A who is owed money in one group → "You are owed" shows that amount
   in A's home currency; "You owe" shows zero.
2. Change home currency in Settings → totals re-render in the new currency.
3. B owes A in one group and A owes B less in another → A's "By person" shows B with the
   difference and "across 2 groups"; switching home currency USD ↔ JPY re-renders it; settling
   up to zero removes the row.

## Notes from the build
- Rule 3 verified against legacy: "this month" is the device's calendar month (local time),
  using `expenses.created_at`; settlements are `category = 'settlement'` or a description
  starting with "💸" (older rows).
- Also built, as in legacy: "Total you've paid" and "Balance by currency" (paid minus owed per
  original currency, rows under a cent hidden). IDs: `home_lifetime_paid`, `home_empty`.

## Parity checklist
- [x] iOS: HomeStats + categories fixture tests pass
- [x] Android: same tests pass
- [ ] Screenshots with real data and acceptance steps (need `get_pair_debts` applied + account)
- [x] Spec updated
