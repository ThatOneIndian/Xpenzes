# Friends and one-on-one expenses

Status: DRAFT
Legacy reference: `app/(app)/friends.tsx`, `app/(app)/add-friend.tsx`

## Behavior
1. **Friends list**: my `friends` rows with status `accepted`, joined to profiles.
2. **Add friend**: search `profiles` by username. If a row already exists between us, say
   "already friends" (accepted) or "request already pending". Otherwise insert a `pending`
   row (me → them).
3. Accepting a request (in Notifications) sets it to `accepted` and makes sure the reverse
   row exists as `accepted` too. A friendship is two rows.
4. **Add expense with a friend**: call `get_or_create_direct_group(friendId)` and open Add
   Expense for that group. Server rejects non-friends.
5. **Remove friend**: confirm, then delete both rows.

## Data
`friends`, `profiles`; RPC `get_or_create_direct_group`.

## Accessibility IDs
`friends_list`, `friend_row_<userId>`, `friend_add_expense_button_<userId>`,
`friend_remove_button_<userId>`, `friend_search_field`, `friend_search_button`,
`send_friend_request_button`

## Acceptance flow
1. A searches B's username and sends a request → "Friend request sent!".
2. A sends again → "already pending" notice.
3. B accepts in Notifications → both see each other in Friends.
4. A taps add expense on B → Add Expense opens for their direct group; saving creates a debt
   visible to both.

## Open questions
- Where do direct-group balances show: **in the Groups list** as "You & <name>" (legacy
  behavior, see `groups.md` rule 1) and in Home's totals.

## Parity checklist
- [ ] iOS  - [ ] Android  - [ ] Screenshots  - [ ] Spec updated
