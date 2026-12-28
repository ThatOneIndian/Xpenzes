# Friends and one-on-one expenses

Status: REVIEWED
Legacy reference: `app/(app)/friends.tsx`, `app/(app)/add-friend.tsx`

## Behavior
1. **Friends list**: my `friends` rows with status `accepted`, joined to profiles.
2. **Add friend**: search `profiles` by username or full name (case-insensitive, excluding me,
   10 results). Strip `, ( ) * % \ : "` from the search text first so it can't change the
   PostgREST filter (legacy interpolated it raw). If a row already exists between us, say
   "already friends" (accepted) or "request already pending". Otherwise insert a `pending`
   row (me → them).
3. Accepting a request (in Notifications, or from a group's member list) sets it to `accepted`
   and makes sure the reverse row exists as `accepted` too. A friendship is two rows. Group
   members can send each other requests from the member list (`group-detail.md` rule 5). The server
   refuses a request to a deleted account ("This account was deleted"), also from older app versions.
4. **Add expense with a friend**: call `get_or_create_direct_group(friendId)` and open Add
   Expense for that group. Server rejects non-friends.
5. **Remove friend**: confirm, then delete both rows.
6. **Report and Block** in the "..." button of a friend and of a search result: [chat-safety](chat-safety.md). Neither of
   two people where one blocked the other can send the other a request.

## Data
`friends`, `profiles`; RPC `get_or_create_direct_group`.

## Accessibility IDs
`friends_list`, `friend_row_<userId>`, `friend_add_expense_button_<userId>`,
`friend_remove_button_<userId>`, `friend_search_field`, `friend_search_button`,
`send_friend_request_button`, `add_friend_button`, screens `friends_screen`, `add_friend_screen`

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
- [x] iOS: built; sanitizer test passes
- [x] Android: built; sanitizer test passes; Friends / Add friend navigation checked on the emulator
- [ ] Acceptance flow 1-4 with two real accounts (step 3 needs Notifications)
- [x] Spec updated
