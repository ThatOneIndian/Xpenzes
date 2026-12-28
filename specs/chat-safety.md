# Chat safety: report, block, word filter, terms of use

Status: REVIEWED
Legacy reference: none (new feature)

## Purpose
People can write to each other in Xpenzes (chat, photos, comments, expense texts, names), so both stores
require tools against abuse: report content and people, block people, keep offensive text from being posted, and
terms of use that everyone accepts. Apple guideline 1.2 and Google Play's user generated content policy.

## Screens & states

### Report and Block entry points
| Where | Report | Block |
| --- | --- | --- |
| Long press on someone else's chat message | the message | its author |
| Long press on someone else's comment | the comment | its author |
| Expense sheet of an expense someone else added (not settlements) | the expense | after reporting |
| Member card (group detail > Members) | the person | the person |
| "..." button on a friend, a search result in Add friend, and a friend request in Notifications | the person | the person |

Never shown for my own content or myself.

### Report
Title "Why are you reporting this?", six reasons to choose from (none chosen at first), "Details (optional)", "Send
report" (disabled until a reason is chosen, spinner while sending) and "Cancel". An error shows inside and keeps
everything. After sending: "Thanks for telling us" / "We'll look at your report and remove anything that breaks the
Terms of use.", with "Block {name}" (when that person isn't blocked yet) and "Done".

### Block
A confirmation "Block {name}?" that says what happens (rule 5), with "Block" and "Cancel".

### Settings > Blocked people
Spinner / error with "Try again" / "You haven't blocked anyone." / one row per person (name, username, "Unblock").

### Terms of use
A full screen between sign-in and the app: "Before you continue", four short rules, links "Terms of use" and "Privacy
policy" (open in the browser), "Agree and continue", "Sign out". Settings > Legal has a "Terms of use" row.

## Behavior

### Blocking
1. Only the person who blocks knows. The blocked person gets no message, and nothing in the app tells them.
2. From then on the blocker doesn't see the blocked person's chat messages, photos or comments, old and new, in any
   group. They come back after unblocking. The server hides them, so older app versions hide them too; the app also
   drops the ones already on screen at once. Unread counts leave them out.
3. The blocker gets no chat pushes and no comment, mention or reminder notifications from them. Existing ones are deleted.
4. Neither can send the other a friend request, write in their 1:1 chat or add a 1:1 expense (`BL403`, "You can't contact
   this person."). Blocking ends a friendship or a pending request; unblocking does not bring it back.
5. Shared money is untouched: expenses, balances, settlements, activity and their notifications stay visible, both
   stay in their groups, and settling up works. The confirmation says so.
6. Everyone else in a group still sees both people's messages. Reactions of a blocked person stay visible.

### Reporting
7. The server keeps a copy of the reported text, photo path and author name, so deleting the original doesn't undo the
   report. It also checks that the reporter can see the target; a target that is gone gives `RP404`, "This is no longer there."
8. Reporting the same thing twice while the first report is open changes nothing and still says thanks.
9. At most 30 reports per person in 24 hours (`RP429`, "You've sent a lot of reports today. Try again tomorrow.").
10. Moderators (`moderators` table) get a notification and push. They handle reports as in `supabase/MODERATION.md`:
    dismiss, remove the content, or suspend the person. The reported person is never told who reported them.
11. Closed reports are deleted after one year.

### Word filter
12. Checked on the server, for everything a signed-in person writes that others see: chat messages and captions, comments,
    group names and descriptions, profile names and usernames, expense descriptions and notes. Changing something else on
    an old row isn't checked. A match gives `OC422`, "This can't be posted because it may be offensive. Please change it."
13. The list (`blocked_terms`) holds slurs, threats and explicit sexual terms in English, Japanese and Chinese. Ordinary
    swearing is allowed. Width, case, invisible characters and repeated spaces don't get around it.
14. A refused chat message leaves the list and goes back into the composer (with its photo) when the composer is empty;
    otherwise it stays as "Not sent". It is never retried by itself. The same goes for `BL403`.
15. Photos are not checked automatically; people report them.

### Terms
16. Shown when the signed-in person hasn't accepted the current version (1): after creating an account, and once for
    existing accounts after updating. Nothing else of the app runs before it (tabs, notification permission, invites).
17. "Agree and continue" saves the version on the server. If that fails, an error shows and the screen stays.
18. The accepted version is remembered on the device per account, so later starts don't wait. If the check itself fails
    or takes longer than 5 seconds, the app opens and checks again at the next start: nobody is locked out offline.
19. A new version of the terms needs a higher number in both apps (`TERMS_VERSION`).

### Account deletion
20. Deletes the person's blocks (theirs and other people's blocks of them), terms record and moderator role, and takes
    their name off reports they sent. Reports about them stay until rule 11 deletes them.

## Data
- Tables: `user_blocks`, `terms_acceptances` (own rows readable), `content_reports`, `moderators`, `blocked_terms` (server only).
- RPCs: `block_user(p_user)`, `unblock_user(p_user)`, `get_blocked_users()`, `report_content(p_kind, p_target, p_reason,
  p_details)`, `accept_terms(p_version)`. Kinds: `message`, `comment`, `expense`, `person`. Reasons: `spam`, `harassment`,
  `hate`, `sexual`, `violence`, `other`.
- Migration `20261228130000_chat_safety.sql`, test `tests/chat_safety_test.sql`. It must be live before the apps ship.
- Terms page: `https://xpenzes.hoshizora.app/terms.html`. Privacy policy: `https://xpenzes.hoshizora.app/privacy.html`.

## Accessibility IDs
- `chat_message_report`, `chat_message_block`, `expense_comment_report`, `expense_comment_block`: long-press menu items
- `expense_report_button`, `member_card_report`, `member_card_block`
- `person_menu_<user id>` with `person_menu_report`, `person_menu_block`
- `report_dialog`, `report_reason_<reason>`, `report_details_field`, `report_send`, `report_cancel`, `report_error`,
  `report_thanks`, `report_block`, `report_done`
- `block_confirm`, `block_cancel`, `block_error`
- `blocked_people_button`, `blocked_people_screen`, `blocked_person_<user id>`, `unblock_<user id>`, `blocked_people_empty`,
  `blocked_people_error`, `blocked_people_retry`
- `terms_screen`, `terms_link`, `terms_privacy_link`, `terms_agree_button`, `terms_sign_out_button`, `terms_error`,
  `terms_of_use_button` (Settings)

## Acceptance flow
Alex and Blair share a group, each on their own device.
1. Sign in as Alex on a new install: the terms screen shows. Open both links. Agree: Home shows. Restart: no terms screen.
2. Blair posts a chat message and a comment. Alex long-presses the message, Report, "Harassment or bullying", Send: thanks.
3. "Block Blair" there, confirm: Blair's messages disappear at once; Blair's comment is gone from the expense.
4. Blair writes again: Alex sees nothing and gets no unread dot. Blair sees no difference.
5. The balance between them is unchanged on both devices.
6. Blair searches Alex in Add friend and taps Add: "You can't contact this person."
7. Alex: Settings > Blocked people shows Blair. Unblock: the list is empty, and the chat shows all messages again.
8. Alex sends "kys": the message isn't posted, the text is back in the composer and the offensive-text error shows.

## Fixtures
None: the rules live on the server and are covered by the SQL test.

## Open questions
- Which account is the moderator (the owner decides; until then reports are only in the table).

## Parity checklist
- [x] iOS implemented, unit tests pass, acceptance flow passes on simulator
- [x] Android implemented, unit tests pass, acceptance flow passes on emulator
- [ ] Screenshots of both attached to the PR
- [x] Spec updated with anything learned

Walked 2026-12-28 on iPhone 17e and QA_Pixel (local backend). Not walked: comment and expense reports from the iPhone, reports
from the member card, blocking from a chat message on the iPhone, push delivery.
