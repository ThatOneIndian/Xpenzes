# Notes on an expense

Status: DRAFT (2026-12-22). Owner approved the feature for Beta 7 ("Notes on an expense: optional
free text"). Rules marked *(proposed)* are defaults chosen while building; change them here first
if the owner disagrees.
Legacy reference: none (new)

## Purpose
An optional free-text note on an expense, for what the description can't hold: a booking number,
what was ordered, why the split is uneven. Everyone in the group sees it on the expense's detail.

## Screens & states
- **Add / edit expense**: a multi-line field above the save button, placeholder "Add a note
  (optional)" (2 lines, grows to 6, then scrolls). Over the limit, "Notes can be at most 1000
  characters." shows under it.
- **Expense detail**: a "Note" block with the text, only when there is a note. iOS puts it after the
  shares and before the receipt; Android after the shares and before the comments.

## Behavior
1. The note is optional and works for every expense made on the add-expense screen, pending and
   repeating ones included. Settlements have none.
2. The text is trimmed at both ends with the comments' trim set (`expense-comments.md` rule 2);
   line breaks inside are kept. Blank means no note. At most **1000** characters (Unicode code
   points) after trimming *(proposed)*. Saving a longer one shows an alert titled "Note" with
   "Notes can be at most 1000 characters." after the other validation; the server refuses it too.
3. Whoever may edit the expense may add, change or clear its note, on the edit screen. The apps
   always send the `note` key; an empty text clears the note. A request **without** the key (Beta 6
   and older) keeps the saved note, so an old build can't wipe it.
4. The detail shows the note as plain text, selectable for copying. Links aren't tappable.
5. The new-expense draft (`add-expense.md` rule 10) keeps the note.
6. A repeating expense's note is copied to each expense it creates *(proposed)*. Editing one of
   those later doesn't change the others.
7. Finalizing a pending expense keeps its note.
8. Changing only the note logs an edit with the detail line "Note changed" (`activity-log.md` rule
   5), never the text. Builds without that line show just "A edited "Dinner"".
9. Adding or changing a note sends no notification of its own.
10. While typing in the field, the line being typed and the over-the-limit message stay visible above
    the keyboard. Tapping the field moves only the form: the title stays in place, and nothing above the
    keyboard covers the field. The same after leaving the app and coming back with the keyboard open.
11. "Add again" (`duplicate-expense.md`) copies the note into the new expense's form.

## Data
Migration `supabase/migrations/20261222120000_expense_note.sql`; test
`supabase/tests/expense_note_test.sql`.
- `expenses.note text` and `recurring_expenses.note text`, null when there is none, CHECK 1 to 1000
  characters. RLS is unchanged: group members read, nobody writes directly.
- `create_expense_with_splits` / `update_expense_with_splits` read `p_expense.note`; signatures are
  unchanged. `_clean_expense_note` trims and checks the length.
- `process_recurring_expenses` copies the note; `_log_expense_activity` adds `note` to `changes`.
- Client reads add `note` to the expenses selects of group detail and the edit screen, so the
  migration must be live before a build with this feature.

## Accessibility IDs
- `expense_note_field` — the field on add / edit expense
- `expense_note_error` — the over-the-limit message
- `expense_note_text` — the note on the expense's detail

## Strings
| Key (English) | ja | zh-Hans | zh-Hant |
| --- | --- | --- | --- |
| Add a note (optional) | メモを追加（任意） | 添加备注（可选） | 新增備註（選填） |
| Note | メモ | 备注 | 備註 |
| Notes can be at most 1000 characters. | メモは1000文字までです。 | 备注最多 1000 个字符。 | 備註最多 1000 個字元。 |
| Note changed | メモを変更 | 备注已更改 | 備註已變更 |

## Acceptance flow
A and B in group G.
1. A adds "Dinner" $60 with the note "Booking 1234", a line break, "Ask for Ken" → the detail shows
   "Note" and both lines. B sees the same.
2. A adds "Taxi" without a note → no "Note" block.
3. A edits Dinner's note to "Booking 99" → the detail shows it; Activity: "A edited "Dinner"" with
   "Note changed".
4. A clears the note and saves → the block is gone.
5. A types a note of 8 lines → the last line stays above the keyboard. A pastes 1001 characters → the
   message shows under the field, also with the keyboard open; Save shows the alert and nothing is
   saved.
6. A types a description and a note, leaves, comes back → both restored.
7. A adds a pending expense with a note, finalizes it → the note is still there.
8. On Beta 6, A edits an expense that has a note → the note is still there in the new build.
9. In 日本語 the field reads "メモを追加（任意）" and the block "メモ".

## Fixtures
None (no money math).

## Open questions
Non-blocking:
- A "Note" column in the CSV export, notes in the expense search, a note icon on the expense row.
- Tappable links.

## Parity checklist
- [x] Backend: migration + `schema.sql` + SQL test (local run passes 2026-12-22); applied to live 2026-12-22 (owner approved)
- [x] iOS implemented, unit tests pass, acceptance flow passes on simulator (2026-12-23/24; step 8 by SQL test only)
- [x] Android implemented, unit tests pass, acceptance flow passes on emulator (2026-12-23/24; step 8 by SQL test only)
- [ ] Screenshots of both attached to the PR
- [x] Strings added to `shared/i18n/strings.json`
