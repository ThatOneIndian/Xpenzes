# Groups list, create group, join by invite

Status: DRAFT
Legacy reference: `app/(app)/(tabs)/groups.tsx`, `app/(app)/create-group.tsx`,
`app/(app)/join/[code].tsx`, `utils/invite.ts`

## Purpose
See your groups with your balance in each, create a group, and join one from a link or QR.

## Screens & states
- **Groups tab**: list of accepted, non-direct groups, each with the user's net balance.
  Pinned groups first. Buttons: create group, add friend. Empty state.
- **Create group**: name (required), description, pick friends to invite.
- **Join**: shown when opening `hoshizora-xpenzes://join/<code>`. Joining → success opens the
  group; failure shows the error with a button back to Groups.

## Behavior
1. Hide `is_direct` groups from the list (they belong to Friends).
2. Pins are stored on the device only, per user (legacy key `@pinned_groups_<userId>`).
   Toggle pin from the row.
3. Create: insert `groups` (creator = me), add me as `accepted` member, add each chosen
   friend as `pending`. Name is required.
4. Join: call `join_group_by_invite(code)`; on success replace the screen with that group.
   Error text comes from the server ("This invite link is invalid or has been reset").
5. Invite code = the alphanumeric segment after `/join/` in any URL.
6. Signed-out invite handling is in `auth.md`.

## Data
`group_members`, `groups`, `expenses`, `expense_splits`, `friends`, `profiles`;
RPC `join_group_by_invite`.

## Accessibility IDs
`groups_list`, `group_row_<groupId>`, `group_pin_button_<groupId>`, `create_group_button`,
`add_friend_button`, `group_name_field`, `group_description_field`, `create_group_submit`,
`join_status_text`, `join_back_button`

## Acceptance flow
1. User A creates group "Tokyo trip" inviting friend B → A sees it in Groups.
2. B accepts the invite in Notifications → sees the group.
3. User C opens A's invite link → lands in the group as a member.
4. Owner resets the link; the old link now shows the invalid-link error.

## Fixtures
`shared/fixtures/invite.json`

## Parity checklist
- [ ] iOS  - [ ] Android  - [ ] Screenshots  - [ ] Spec updated
