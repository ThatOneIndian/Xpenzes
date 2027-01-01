# Group detail

Status: REVIEWED. Sub-slices 1-7 built (Settle Up/Remind ship with `settle-up.md`, editing an
expense with `add-expense.md`, recurring + CSV with `recurring-and-export.md`).
Legacy reference: `app/(app)/group/[id].tsx`

## Purpose
Everything about one group: balances, expenses, members, invites and group settings.

## Sub-slices
1. **Header + expense list**: name, description, expenses newest first with category icon,
   payer, amount in the expense's currency. Live updates.
2. **Balances section**: pair debts for this group with Settle Up and Remind
   (see `settle-up.md`).
3. **Search + category filter** over the expense list.
4. **Expense actions**: edit (opens add-expense with `expenseId`), delete, view receipt photo, and
   **Add again** for every member ([duplicate-expense](duplicate-expense.md)).
5. **Members**: list accepted members; owner can remove a member; invite friends
   (adds them as `pending`). Removing a member (or withdrawing an invite) resets the invite
   link on the server, so reload the group afterwards to show the new link.
   Each other accepted member has a profile-card button (`member_card_button_<userId>`), see
   [pay-links](pay-links.md).
   Next to each other member (not in direct groups), a friend control (decided 2026-11-27, no
   automatic friendships): **+ Friend** sends a friend request (`friends.md` rule 2),
   **Accept** accepts the request they sent me (rule 3), **Requested** while mine is pending,
   nothing once we're friends. A deleted account reads "Deleted user" in full (never "Deleted") and
   has no friend control. Right after joining by invite link/QR, a one-time hint
   ("You joined this group. Tap + next to someone to send them a friend request.", dismissable)
   shows while any member isn't a friend yet.
6. **Invite link + QR**: show link `https://hoshizora.app/xpenzes/join/<invite_code>` (`invite-links.md`)
   and its QR; copy;
   owner can reset (confirm first: "The current link and QR code will stop working").
7. **Group settings**, a sheet opened from the top of the screen (not in direct groups):
   - The owner opens it with **Edit** (`group_edit_button`), titled "Edit group": name, description,
     currency and Save, then **Archive group** ([archive-group](archive-group.md)), **Leave group**
     ([leave-group](leave-group.md)) and **Delete group**.
   - Every other member opens it with a gear (`group_settings_button`, read out as "Group
     settings"), titled "Group settings": only Archive group and Leave group.
   - Nothing about the group itself is at the bottom of the expense list, so these are reachable
     without scrolling (owner, 2026-12-28).
   - Errors and confirmations show over the sheet. Archiving, leaving or deleting closes it and goes
     back to Groups. If I become the owner while it's open, the owner's fields appear.
8. **Recurring list + CSV export**: see `recurring-and-export.md`.

## Behavior
0. **Loading:** the group, members, expenses (each with its splits and comment count) and debts are
   requested at once, and so is the archived state, which the screen never waits for.
1. The person who added the expense (`expenses.created_by`), the payer (any of them, see
   [multiple-payers](multiple-payers.md)), or the group owner can
   edit/delete it, and only while they are an accepted member of the group (server enforces via
   `_can_manage_expense`). Hide the actions for everyone else. Expenses saved before
   2026-11-27 count the payer as the creator. Recurring runs are created by the person who set
   up the recurring expense. When the creator isn't the payer, the expense sheet shows
   "Added by <first name>" (`expense_added_by_text`).
2. Delete expense: confirm, show Undo for a few seconds (`undo-delete.md`), then call
   `delete_expense` and delete the returned receipt photo
   from storage (best effort).
3. Delete group: owner only, confirm, call `delete_group`, go back to Groups. Any member can
   restore it for 31 days ([deleted-groups](deleted-groups.md)).
4. Rename: name cannot be empty.
5. Receipt photo: load via a 1-hour signed URL from the private `receipts` bucket.
6. Realtime: subscribe to changes for this group (legacy channel `group-<groupId>`) and
   refresh. Unsubscribe when leaving.
7. Direct (1:1) groups reuse this screen, titled "You & <first name>", without the
   description, invites, invite link, owner edit or member removal (verified in legacy).
8. Balances list only debts between current members; a foreign single-currency debt shows
   "≈ <home amount>", a mixed one its per-currency formula ("€20.00 EUR + $10.00 USD").
9. **The group is gone while its screen is open** (someone deleted it, or I was removed): the screen,
   and any sheet or dialog over it, gives way to the chat's notice (`group-chat.md` rule 20) with "Back
   to groups". Notice (`group_closed`), button (`group_closed_back`); the back button works as usual.
   - Noticed when the group can no longer be read: on a realtime DELETE of a member's `group_members`
     row, on pull to refresh, and when the screen or the app comes back to the front.
   - An expired sign-in can't read the group either, so the notice shows only once
     `get_deleted_groups` has answered; it also tells which of the two texts applies. If it can't
     answer, the screen stays as it was.
   - Deleting or leaving the group myself goes straight back to Groups, without the notice.
10. At the accessibility text sizes (iOS) the title has its own line, with Stats and Chat under it.

## Data
`groups`, `group_members` (+ `profiles.full_name`), `expenses`, `expense_splits`,
`recurring_expenses`, `friends`, storage `receipts`;
RPCs `delete_expense`, `delete_group`, `reset_group_invite`.

## Accessibility IDs
`group_title`, `expense_list`, `expense_row_<expenseId>`, `expense_search_field`,
`category_filter_<categoryId>`, `add_expense_button`, `expense_edit_button`,
`expense_delete_button`, `expense_added_by_text`, `view_receipt_button`, `members_button`, `invite_friend_button`,
`remove_member_button_<userId>`, `member_add_friend_button_<userId>`, `member_accept_friend_button_<userId>`, `member_friend_status_<userId>`, `join_friends_hint`, `join_friends_hint_dismiss`, `invite_link_text`, `invite_copy_button`,
`invite_reset_button`, `invite_qr`, `group_edit_button`, `group_settings_button`, `group_delete_button`, `invite_link_button`,
`group_save_button`, `receipt_image`, `debt_row_<debtorId>_<creditorId>`, `member_<userId>`,
`group_closed`, `group_closed_back`, `invite_<userId>` (in the invite-friends sheet)

## Acceptance flow
1. Open "Tokyo trip" as owner A → expenses listed newest first.
2. B adds an expense on another device → it appears on A's screen without refreshing.
3. Search "ramen" → only matching expenses. Tap the Food filter → only food.
4. A deletes B's expense (allowed: A is owner). B cannot see delete on A's expense.
5. Copy invite link → clipboard holds `https://hoshizora.app/xpenzes/join/<code>`.

## Parity checklist
- [x] iOS: built; logic tests (search, chips, formula, permissions, QR) pass
- [x] Android: built; the same logic tests pass
- [x] Archive and Leave in the settings sheet (Beta 8): walked on both platforms as owner and member (2026-12-28)
- [ ] Acceptance flow 1-5 and screenshots with real data (needs accounts + a group)
- [ ] Rule 9 (Beta 8 fixes): walked on both platforms
- [x] Spec updated
