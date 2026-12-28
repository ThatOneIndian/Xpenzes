# Archive a group

Status: DRAFT (2026-12-22), written for Beta 7. The owner approved the feature 2026-12-22 ("hide
finished trips"); the rules below are this draft's choices.
Legacy reference: none (new)

## Purpose
Put a finished trip out of the way without deleting or leaving it. An archived group moves out of
the main Groups list into an "Archived" section, and can be brought back at any time.

## Screens & states
- **Edit group sheet** (`group-detail.md` sub-slice 7): an **Archive group** button
  (`archive_group_button`), above Leave group. In an archived group it reads **Unarchive group** (`unarchive_group_button`). It shows
  progress while saving. Not shown in direct (1:1) groups. (Moved from the bottom of group detail
  2026-12-28, owner: too far to scroll in a group with many expenses.)
- **Groups tab**: archived groups are left out of the main list. When there is at least one, a row
  "Archived (N)" (`archived_groups_toggle`) sits under the other groups. It starts collapsed;
  tapping it shows or hides the archived groups, which look and open like any other row but have no
  pin button. With no archived groups the row isn't there.

## Behavior
1. **Only for me.** Archiving is personal: other members see no change and aren't notified, and
   nothing is written to the group's activity log. It is saved on the account, so it follows me to
   my other devices (they pick it up the next time Groups loads).
2. **Who.** Any accepted member of a group that isn't a direct group, owner or not.
3. **Archive** saves right away, with no confirmation since it can be undone, then goes back to the
   Groups list. **Unarchive** saves and stays on the sheet; the button changes back.
4. **Nothing else changes.** The group stays fully usable: expenses, repeating expenses, settling
   up, chat, notifications and push work as before. Its balance still counts in Home's totals and
   shows on its row, so archiving never hides money owed. That is also why an open balance doesn't
   block archiving.
5. **It stays archived** until I unarchive it, also when someone adds an expense or a message.
6. **Pins.** An archived group's pin is ignored, not removed: unarchiving puts it back among the
   pinned groups.
7. **Order.** Archived groups keep the list's own order.
8. **Leaving or being removed** clears the archived state. Joining again starts unarchived. A deleted
   group that is restored is archived again for those who had archived it (`deleted-groups.md`).
9. **Robustness.** The archived state is loaded on its own, best effort. If it can't be read, the
   Groups list keeps what it last knew (at first: nothing archived, so no group goes missing) and
   the sheet hides the button. If saving fails, the usual "Something went wrong" alert shows and
   nothing changes. Archiving a group already archived on another device succeeds.
10. "You aren't in any groups yet" shows only when there are no groups at all, archived included.

## Data
New table `group_archives (group_id, user_id, archived_at)`, one row per archived group and person.
Members of the group insert their own row, and read and delete only their own (RLS). Its only
foreign key is `(group_id, user_id)` to `group_members`, on delete cascade (rule 8). It must not
also reference `groups` or `profiles`: PostgREST would then see it as a join table and reject the
existing `group_members` → `groups(...)` / `profiles(...)` selects as ambiguous, in shipped builds too.
Migration `20261222114500_group_archives.sql`, test `supabase/tests/group_archives_test.sql`.
Applied to production 2026-12-22.

## Accessibility IDs
`archive_group_button`, `unarchive_group_button`, `archived_groups_toggle`. Rows in the Archived
section keep `group_row_<groupId>`.

## Strings
"Archive group", "Unarchive group", "Archived ({1})" (ja, zh-Hans, zh-Hant in
`shared/i18n/strings.json`).

## Acceptance flow
A and B are members of "Tokyo trip" (A owes B ¥1000) and "Flat". A has pinned "Tokyo trip".
1. A opens Tokyo trip, taps Edit, then Archive group → back on Groups; only Flat is listed, with
   "Archived (1)" under it.
2. A taps "Archived (1)" → Tokyo trip appears with "To pay" and its amount, and no pin button.
   A taps it again → hidden.
3. A's Home totals still include the ¥1000. B's Groups list is unchanged.
4. B adds an expense to Tokyo trip → A is notified, and the group stays archived.
5. A opens Tokyo trip from the Archived section and taps Edit → the button reads Unarchive group. A taps it → it
   changes to Archive group. Back on Groups, Tokyo trip is first again (still pinned) and the
   Archived row is gone.
6. A archives it again and signs in on a second device → it is archived there too.
7. A direct (1:1) group has no Edit or settings button, so no Archive button.

## Notes from the build
- Deploy order doesn't matter for existing features: without the migration the apps list every
  group as before and hide the button (rule 9).

- iOS: a group's row needs a different identity in the Archived section than in the main list.
  With the same one, SwiftUI kept the old row, and its pin button, after archiving or unarchiving.

## Parity checklist
- [x] Backend: migration + schema.sql + SQL test; applied to production 2026-12-22 (owner approved)
- [x] iOS implemented, unit tests pass, acceptance steps 1-6 on the simulator (2026-12-22)
- [x] Android implemented, unit tests pass, acceptance steps 1-6 on the emulator (2026-12-22)
- [ ] Step 7 (no button in a 1:1 group), every group archived, and archiving offline on iOS: checked
      in code only
- [x] Screenshots of both (local, `test-reports/2026-12-22-2240-archive-group/`)
- [x] Spec updated with anything learned
