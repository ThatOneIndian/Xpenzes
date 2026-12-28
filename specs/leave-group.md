# Leave a group

Status: DRAFT (2026-12-15), written for Beta 6. Decided 2026-12-15 (owner): members may leave
a group once their balance in it is zero.
Legacy reference: none (new; the legacy app had no way to leave)

## Purpose
Let a member leave a group they no longer use, without the group losing track of money: leaving
is only allowed once that member owes nobody in the group and nobody owes them.

## Screens & states
- **Edit group sheet** (`group-detail.md` sub-slice 7): a **Leave group** button
  (`leave_group_button`, destructive style), under Archive group. (Moved from the bottom of group
  detail 2026-12-28, together with Archive.) Shown to every accepted member of a normal group.
  Not shown in direct (1:1) groups.
- **Blocked**: tapping it when leaving isn't allowed shows an alert titled "You can't leave yet"
  (`leave_group_blocked_alert` on Android; SwiftUI alerts take no identifier, so iOS UI tests find
  it by its title) with the reason (rule 2) and an OK button. Nothing else happens.
- **Confirm**: otherwise a confirmation titled "Leave <group name>?" with the message from rule 4
  and a destructive **Leave** button (`leave_group_confirm_button`) plus Cancel.
- **Leaving**: the Leave button shows progress; on success the app goes back to the Groups list,
  which no longer shows the group. On failure, the alert from rule 2 (for a known reason) or the
  usual "Something went wrong" alert with the server's text.

## Behavior
1. **Who.** Any accepted member of a group that isn't a direct group. Pending invitees decline
   the invitation as today (notifications), which is not "leaving".
2. **When it's allowed.** Checked in this order, on the device before confirming (from what group
   detail already loaded) and again on the server (`leave_group`), which has the final say:
   1. **Balance is zero**: no open pair debt in this group between me and a current member, in
      any currency (the debts `get_pair_debts` returns, limited to current members, so exactly
      what the Balances section shows, `group-detail.md` rule 8). A debt with someone the owner
      removed doesn't block leaving: the app can't settle it (decided 2026-12-15 after the
      feature test found it would block leaving forever). Otherwise: "You can leave once your balance in this group is zero. Settle up with
      everyone first." (`balance_not_zero`)
   2. **No pending expense involves me**: I'm not the payer of a pending expense in this group
      and have no share above 0 in one (`pending-expenses.md`; they don't count in balances
      yet, so rule 2.1 alone would miss them). Otherwise: "You're part of a pending expense in
      this group. Finalize or delete it first." (`pending_expense`)
   3. **Someone else is left**: at least one other accepted member whose account isn't deleted.
      Otherwise: "You're the last member. Delete the group instead." (`last_member`) The owner
      deletes it from Edit group as today.
3. **What leaving does** (server, one transaction, `leave_group(p_group_id)`):
   1. Deletes my `group_members` row. The invite link is **not** reset (it is only reset when
      someone else removes a member).
   2. **Owner leaving**: ownership passes to the longest-standing other accepted member whose
      account isn't deleted (lowest `group_members.id`), the same rule `delete_my_account` uses.
   3. Stops every repeating expense of this group that I pay or am in the split of (they would
      otherwise charge someone who isn't a member). Repeating expenses I only set up keep
      running.
   4. Removes my own chat read/mute state, queued chat pushes and notifications for this group.
   5. Keeps everything else: past expenses, splits, settlements, comments and chat messages
      stay, with my name on them.
4. **Confirm message**: "You'll no longer see this group's expenses or chat. Your past expenses
   stay in the group." followed, when they apply, by:
   - owner: "<full name> becomes the owner." (the member rule 3.2 picks; the device picks the
     same way from the members list, skipping members named "Deleted user")
   - repeating expenses that rule 3.3 would stop: "Repeating expenses you're part of will stop."
5. **Results.** `leave_group` returns one of `left`, `balance_not_zero`, `pending_expense`,
   `last_member`, `direct_group`, `not_member`. `left` → go back to Groups, clear this group's
   pin and local expense draft (like delete group). The three rule 2 reasons → the alert with
   that reason. `direct_group` / `not_member` → "You can't leave this group." and reload.
6. **Former members' names.** Old expenses keep showing the names of people who left (or were
   removed): payer, shares, "Added by" and CSV look their names up in `profiles` when they
   aren't current members. Before this they showed "Someone". Balances still list only debts
   between current members (`group-detail.md` rule 8). Someone who left had none (rule 2.1);
   someone the owner removed may still have one, which stays out of Balances as before.
7. **Others' screens.** Members who have the group open see the member list update live (the
   existing `group_members` realtime subscription). No notification is sent (open question 1).
8. **Direct table writes closed.** Accepted members can no longer delete their own membership
   row directly: the `group_members` delete policy now allows only declining a pending invite
   (my row, not accepted) and the owner removing someone else. Leaving goes through
   `leave_group`. No app build ever deleted its own accepted row, so older builds are
   unaffected.

## Data
`group_members`, `groups.created_by`, `expenses` (+ `is_pending`), `expense_splits`,
`recurring_expenses`, `group_chat_reads`, `group_chat_push_queue`, `notifications`, `profiles`.
New RPC `leave_group(p_group_id uuid) returns text` (security definer, authenticated only).
Migration `20261215120000_leave_group.sql` (needs `20261214120000_pending_expenses.sql`), applied to production 2026-12-16.

## Logic (shared fixture)
`shared/fixtures/leaveGroup.json` → `leaveCheck(me, members, debts, pendingExpenses)`: rule 2 in
order, then rule 4's new owner. Both platforms must pass every case.

## Accessibility IDs
`leave_group_button`, `leave_group_confirm_button`, `leave_group_blocked_alert`

## Acceptance flow
Group "Tokyo trip": owner A, members B and C (in that order). A paid ¥3000 dinner split equally.
1. B opens the group, taps the gear, then Leave group → "You can't leave yet" with the balance reason.
2. B settles up with A (¥1000). B taps Leave group → confirmation "Leave Tokyo trip?" without an
   owner line. Leave → back on Groups; "Tokyo trip" is gone from B's list.
3. On A's device (group open) B disappears from Members without refreshing. The dinner still
   shows B's ¥1000 share under B's name.
4. C adds a pending ¥5000 taxi paid by C, split A/C. C settles their dinner share with A. C taps
   Leave → the pending-expense reason. C finalizes the taxi, A settles it with C, C leaves.
5. A taps Leave → "You're the last member. Delete the group instead."
6. In a second group where A is owner with B, all square: A leaves → the confirmation says
   "<B's name> becomes the owner."; after leaving, B sees the crown and the Edit button.
7. A direct (1:1) group has no Edit or settings button, so no Leave group button.

## Open questions
1. Tell the others when someone leaves (a notification or a line in the chat)? Not in this draft.
2. Should the owner's "remove member" get the same zero-balance rule? Today the owner can remove
   anyone, even with open debts (which then disappear from Balances); this draft doesn't change
   that.
3. Expenses added while someone is leaving: the expense RPCs check membership without locking it,
   so a share added in the same instant could leave a debt behind. Owner removal has the same
   gap. Not fixed here.

## Parity checklist
- [x] Migration + schema.sql + SQL test (`supabase/tests/leave_group_test.sql`, passes on the local runner); applied to production 2026-12-16 (owner approved)
- [x] iOS implemented, leaveGroup.json test written (CI runs it)
- [ ] iOS acceptance flow on simulator
- [x] Android implemented, leaveGroup.json test written (CI runs it)
- [ ] Android acceptance flow on emulator
- [x] ja / zh-Hans / zh-Hant strings (machine-translated, like the rest)
- [ ] Spec updated with anything learned
