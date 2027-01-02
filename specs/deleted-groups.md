# Recently deleted groups

Status: DRAFT (2026-12-28), written for Beta 8. Decided by the owner: a deleted group can be brought
back for 31 days (2026-12-26), by any member (2026-12-26). The other rules are this draft's choices.
Legacy reference: none (new; deleting used to be final)

## Purpose
Deleting a group by mistake shouldn't lose everyone's expenses. A deleted group disappears for
everyone at once, waits 31 days in a "Recently deleted" list, and is then gone for good.

## Screens & states
- **Edit group > Delete group**: the confirmation says "It disappears for everyone, with its
  expenses, chat and photos. Any member can restore it from Recently deleted in Groups for 31 days.
  After that it's gone for good."
- **Groups tab**: when there is at least one, a row "Recently deleted (N)" (`deleted_groups_toggle`)
  sits at the bottom, under "Archived". It starts collapsed; tapping it shows or hides the deleted
  groups (`deleted_group_row_<groupId>`), latest first. Each shows its name, "N days left", "Deleted
  by <name>" and a **Restore** button (`restore_group_button_<groupId>`), which shows progress while
  it works. The row itself doesn't open.

## Behavior
1. **Deleting** stays the owner's (`group-detail.md` rule 3), with the confirmation above. Direct
   (1:1) groups can't be deleted, in the apps as before and now on the server too.
2. **Gone at once, for everyone**, the owner included: lists, balances and Home totals, expenses,
   chat, photos, activity, pushes and notifications about it. An open chat or group
   screen closes (`group-chat.md` rule 20, `group-detail.md` rule 9). Its invite link says it is invalid, and nobody can be added.
3. **The list** shows the groups I was an accepted member of when they were deleted. People who had
   only been invited don't see it. "N days left" counts the started day: 31 right after deleting, 1
   on the last day; the server counts. The "Deleted by" line is left out when that person's name is
   unknown or their account is deleted.
4. **Restoring:** any member in that list, not only the owner, without a confirmation. The group comes
   back for everyone exactly as it was: owner, members and pending invites, balances, expenses,
   comments, chat and read state, photos, repeating expenses, archived state, invite link and the
   notifications about it. The pin and an expense draft, kept on each phone, come back too. The list
   reloads and the group is back in its place. Nobody is notified.
   If another member was faster, it counts as restored.
5. **After 31 days** the group is off the list and can't be restored: "This group can't be restored
   anymore." A daily job then deletes it with everything in it, and its receipt and chat photos.
6. **Repeating expenses** wait while the group is deleted. After a restore, the next daily run adds the
   ones that came due meanwhile, like after any missed run.
7. **Deleting my account** while a group I own is in the list: it stays restorable for the others, and
   the longest-standing one becomes its owner (the `leave-group.md` rule 3.2 choice). If nobody else is
   left in it, it is deleted for good at once.
8. **Robustness.** The list is loaded on its own, best effort: if it can't be read, the Groups tab
   keeps what it last knew. It is not part of the saved data (`saved-data.md`), whose days left would be
   old, so it appears once the fresh data arrives. If restoring fails, an alert says why and the list reloads. Deleting twice
   (a retry after a lost answer) succeeds.
9. **Older apps (Beta 7 and before)** keep working: a group they delete is kept for 31 days too. Their
   confirmation still says it can't be undone, they have no list, and an open chat notices within 30
   seconds instead of at once.

## Data
Migration `20261228100000_deleted_groups.sql`. **It has to be live before an app with this feature ships.**

- Every access rule asks `group_members`. `delete_group` therefore moves the group's membership rows to
  **`deleted_group_members`** (no client access) and stamps **`groups.deleted_at` / `deleted_by`**;
  `restore_group` moves them back with the same ids. New features that ask `group_members`, as they
  should, need nothing extra. Code that reads `groups` without asking it must check `deleted_at`.
- `delete_group(p_group_id)` returns an empty list: older apps remove the photos it returns.
- `get_deleted_groups()` returns `(group_id, name, deleted_at, deleted_by_name, days_left)`.
- `restore_group(p_group_id)` returns `restored` or `not_found` (too late, or not mine).
- Cron `purge-deleted-groups` (daily, 06:30 UTC): `purge_deleted_groups()` deletes the rows and notes the
  photos in **`file_purge_queue`**; `request_file_purge()` then calls the edge function `purge-files`,
  which removes them from Storage and clears the queue. What fails is tried again the next day.
- RLS: the owner can no longer delete a `groups` row directly, or see or change a deleted one;
  notifications of my deleted groups are hidden; a trigger refuses new members while deleted.

## Accessibility IDs
`deleted_groups_toggle`, `deleted_group_row_<groupId>`, `restore_group_button_<groupId>`

## Acceptance flow
Group "Tokyo trip": owner A, member B, an expense with a receipt photo, a chat with a photo. B has
the chat open.
1. A opens Edit group > Delete group -> the confirmation mentions 31 days. Delete -> back on Groups;
   the group is gone, "Recently deleted (1)" is at the bottom.
2. B's chat says "This group was deleted." without refreshing; Back to groups -> gone there too.
3. B opens "Recently deleted (1)" -> "Tokyo trip", "31 days left", "Deleted by A".
4. B taps Restore -> the group is back in the list and "Recently deleted" is gone.
5. A refreshes Groups -> the group is back. The expense with its photo, the balance, and the chat with
   its photo are as before, on both phones.
6. A deletes it again; on both phones Restore is tapped at about the same time -> no error.
7. The server's date for the deletion is set 31 days back -> the group is off both lists.

## Parity checklist
- [x] Migration, `schema.sql`, SQL test (`supabase/tests/deleted_groups_test.sql`)
- [x] Migration applied to production, edge function `purge-files` deployed (2026-12-28)
- [x] Android implemented, unit tests written
- [x] Android acceptance flow on emulator (2026-12-28, local backend)
- [x] iOS implemented, unit tests written
- [x] iOS acceptance flow on simulator (2026-12-28, local backend; the old invite link was not opened there, only refused by the server)
- [x] ja / zh-Hans / zh-Hant strings (machine-translated, like the rest)
- [x] Spec updated with anything learned
