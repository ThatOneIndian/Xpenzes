# Undo a deleted expense

Status: DRAFT (2026-12-22). Owner approved the feature for Beta 7 ("Undo a deleted expense: deletes
are final today"). Decisions marked *(proposed)* are defaults chosen while building; change them
here first if the owner disagrees.
Legacy reference: none (new)

## Purpose
After deleting an expense or a payment, an **Undo** bar shows for a few seconds. Tapping it brings
the expense back exactly as it was, comments and receipt photo included.

## How it works
The delete **waits on the phone**. The app hides the expense at once and calls `delete_expense`
only when the undo time is over. Undo just cancels the wait, so nothing has to be restored:
comments, reactions, receipt photo, splits and history are never touched. No backend change.

## Screens & states
- **Delete confirmation** (expense sheet, unchanged IDs): "Delete this expense?" with the message
  "You'll have a few seconds to undo." (was "This can't be undone.").
- **Undo bar** (`undo_delete_bar`): at the bottom of group detail, above "Add expense". Text
  "Expense deleted", or "Payment deleted" for a settlement, and the button "Undo"
  (`undo_delete_button`).
- **Balances while a delete waits:** the numbers still include the hidden expense (the server
  computes them), so the Balances section is dimmed and its rows, and "Leave group", can't be
  tapped until the delete is done or undone.

## Behavior
1. **Window:** 5 seconds *(proposed)*. With a screen reader on it is longer: iOS 15 seconds with
   VoiceOver or Switch Control; Android the system's recommended timeout for controls.
2. **Deleting** closes the sheet, hides the expense and shows the bar. The hidden expense is left
   out of the list, search, category chips, summary and CSV export, also after a refresh or a
   live update.
3. **Undo** puts the expense back in the same place. The server never hears about it, so there is
   no activity entry and nobody else sees a change.
4. **When the window ends** the bar goes away, `delete_expense` runs, then the receipt photo is
   removed (group-detail rule 2) and the group reloads. The activity log gets its "deleted" entry now.
5. **The delete runs early**, without waiting out the window, when:
   - another expense is deleted (one delete waits at a time; the bar is then for the newer one);
   - the user leaves the screen (back, chat, add / edit expense, another tab);
   - the app goes to the background (not when Android recreates the screen, e.g. a new font size);
   - Home or Groups loads, which waits for the delete so its balances are right;
   - the user leaves or deletes the group, which waits for the delete first.
6. **Failure** (offline, not allowed): the expense comes back and "Something went wrong" shows the
   reason. If the user already left the group screen there is no message; the expense is still
   there when they return.
7. **App killed during the window:** the expense is not deleted.
8. **Deleted by someone else during the window:** the bar goes away and nothing is sent. If the
   delete was already on its way and fails because the expense is gone, it counts as deleted: the
   expense stays hidden and there is no message.
9. **Other people** keep seeing the expense until the delete runs.
10. Permissions don't change (group-detail rule 1). Deleting a group or a comment has no undo.

## Data
Existing RPC `delete_expense(p_expense_id)`. No migration.

## Accessibility IDs
`undo_delete_bar`, `undo_delete_button`. The bar is announced by the screen reader when it appears.

## Strings
New keys in `shared/i18n/strings.json`:

| Key (English) | ja | zh-Hans | zh-Hant |
| --- | --- | --- | --- |
| Expense deleted | 支出を削除しました | 支出已删除 | 支出已刪除 |
| Payment deleted | 支払いを削除しました | 付款已删除 | 付款已刪除 |
| Undo | 元に戻す | 撤销 | 復原 |
| You'll have a few seconds to undo. | 数秒以内なら元に戻せます。 | 你有几秒钟时间可以撤销。 | 你有幾秒鐘可以復原。 |

## Acceptance flow
Group G with A (owner) and B, an expense "Dinner" $60 split equally, with a comment and a receipt.
1. A deletes Dinner → the sheet closes, Dinner is gone from the list, "Expense deleted" and "Undo"
   show, Balances is dimmed.
2. Tap Undo within 5 seconds → Dinner is back in the same place, with its comment and receipt;
   Balances is normal; Activity has no "deleted" entry.
3. Delete Dinner again and wait → the bar goes away after 5 seconds, the balance drops by $30 and
   Activity shows "A deleted "Dinner" ($60.00)".
4. Delete one expense, then a second within 5 seconds → the bar stays for the second one. Undo →
   only the second comes back.
5. Delete an expense and go back to Groups at once → G's balance there no longer includes it.
6. Delete an expense and send the app to the background → after reopening, it is gone.
7. Pull to refresh while the bar shows → the expense stays hidden and Undo still works.
8. Delete a payment → "Payment deleted"; Undo brings it back.
9. Airplane mode → delete → after 5 seconds the expense is back with "Something went wrong".
10. Android: change the system font size while the bar shows (the app is portrait only, so it can't
    rotate) → the bar stays and Undo still works.
11. A and B delete the same expense, timed so that A's delete reaches the server less than a second
    before B's undo time ends → it is gone on both phones and neither shows an error.

## Fixtures
None (no money math). Each platform unit-tests the waiting delete: window over, undo, second delete,
early run, failure, deleted elsewhere, and hiding an expense with its shares.

## Open questions
Non-blocking:
- Undo after the window (a "Recently deleted" list) would need deleted expenses kept on the server.

## Parity checklist
- [x] iOS implemented, unit tests pass, acceptance flow passes on simulator (2026-12-22; not run: step 9
      offline and the longer VoiceOver window; step 4 is covered by a unit test only)
- [x] Android implemented, unit tests pass, acceptance flow passes on emulator (2026-12-22)
- [ ] Screenshots of both attached to the PR (saved on the owner's Mac in
      `test-reports/2026-12-22-2345-undo-delete/` and `test-reports/2026-12-23-0451-undo-delete-retest/`)
- [x] Strings added to `shared/i18n/strings.json` (iOS catalog + Android strings.xml regenerated; both `--check` pass)
- [x] Spec updated with anything learned (rule 8 race, step 10 font size, step 11)
