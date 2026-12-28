# Expense comments

Status: REVIEWED (owner decisions 2026-12-08)
Legacy reference: none

## Purpose
Group members leave short comments on any expense in their group (e.g. "I only had the salad").

## Screens & states
Comments section in the expense sheet (`expense_comments_section`), under the splits.
- **Loading:** spinner in the section.
- **Empty:** "No comments yet" (`expense_comments_empty`).
- **Error:** "Couldn't load comments." and a "Try again" button (`expense_comments_error`,
  `expense_comments_retry`).
- **List:** oldest first, newest last (`expense_comments_list`). Each row
  `expense_comment_row_<id>` shows the author's first name (first word of `profiles.full_name`),
  the relative time (existing strings: "just now" under 1 min, "{1} min ago" under 60 min,
  "{1} h ago" under 24 h, "{1} d ago" under 7 days, then the localized medium date: "Dec 8, 2026" / "2026年12月8日", the locale's yMMMd pattern), "(edited)" after the time when `edited_at` is not null, and the body.
- **Composer**, always at the bottom of the section: text field with placeholder "Add a comment"
  (`expense_comment_field`) and a "Send" button (`expense_comment_send`), disabled while the
  trimmed text is empty, over 1000 characters, or a send is in flight. While the field is focused,
  the whole composer (@mention suggestions, field, Send / Save, Cancel and any message) stays
  visible above the keyboard, also as it grows and after a send. On Android the sheet opens fully for
  that, because a half-open sheet leaves its lower part behind the keyboard. With the keyboard closed,
  a new comment doesn't change the sheet's height.
- **Expense row** in the group's expense list: a speech-bubble icon plus the number when the
  count is above 0 (`expense_comment_count_<expense_id>`); hidden when 0. Accessibility label
  "{1} comments" (plural).

## Behavior
1. **Who:** any accepted member of the expense's group can read and post. Works on every expense,
   including settlements and direct (friend) groups.
2. **Body:** leading and trailing characters from this exact trim set are removed (the server
   trims too and is authoritative): U+0009-U+000D (tab, LF, VT, FF, CR), U+0020, U+0085, U+00A0,
   U+1680, U+2000-U+200A, U+2028, U+2029, U+202F, U+205F, U+3000 (ideographic space), plus the
   invisible U+200B, U+200C, U+200D, U+2060, U+FEFF. A body made only of these is empty. Clients
   trim with this list, not the platform default: Swift `trimmingCharacters(in:)` with a
   `CharacterSet` built from it (`.whitespacesAndNewlines` misses U+200B-U+200D, U+2060,
   U+FEFF); Kotlin `trim { it in TRIM_SET }` (Kotlin `String.trim()` keeps U+0085 and the zero-width
   ones and also strips U+001C-U+001F; Java `String.trim()` keeps U+00A0 and every non-ASCII
   space). All are single UTF-16 units, so a `Char` check is exact. Length after
   trimming is 1-1000 characters, counted as Unicode code points (Swift `unicodeScalars.count`,
   Kotlin `codePointCount`, Postgres `char_length`). Over 1000: Send is disabled and the field
   shows "Comments can be at most 1000 characters." Inner newlines and spaces are kept.
3. **Send:** insert, then clear the field and append the returned row. On failure keep the text
   and show "Couldn't post your comment." The server fills `author_id` (`auth.uid()`),
   `group_id` (from the expense) and `created_at`; the client never sends them.
4. **Own comment menu:** long-press your own comment -> "Edit" (`expense_comment_edit`) /
   "Delete" (`expense_comment_delete`). Not shown on other people's comments.
5. **Edit:** puts the text in the composer; Send becomes "Save" and a "Cancel" button appears
   (`expense_comment_cancel_edit`). Save updates the body; the server sets `edited_at`; the row
   shows "(edited)". Saving unchanged text does nothing. Failure: "Couldn't update your comment."
6. **Delete:** confirmation "Delete this comment?" with "This can't be undone." and Delete /
   Cancel (`expense_comment_delete_confirm`). Hard delete. Failure: "Couldn't delete your
   comment." Deleting a comment also deletes the notifications it created.
7. **Live:** while the sheet is open, inserts, updates and deletes from others appear without
   refreshing (realtime, see Data). The expense list's counts refresh live too.
   Returning to the app with the sheet open, and every (re)connection of the live channel, reloads
   the comments (events are missed in the background and until the connection is back).
8. **Deleted author:** `delete_my_account` deletes their comments (`account.md` rule 6). The profile row
   stays, anonymized (`full_name = 'Deleted user'`, `username` null); wherever it still shows, the
   client maps a missing author, or a `full_name` of exactly 'Deleted user', to the localized
   "Deleted user". Any other missing/blank name shows the existing "Unknown member".
9. **Cascades:** deleting an expense (`delete_expense`) or a group (`delete_group`, or
   `delete_my_account` removing an empty group) deletes its comments (FK cascade).
10. **Notifications:** on a new comment, every payer of the expense and everyone with a split share > 0
    get a notification, except the author, people who are no longer accepted members of the
    group, and deleted accounts; each person at most once. Editing a comment does not notify. A
    notification failure never blocks the comment.
11. **Notification row:** `type` 'comment', `kind` 'comment', `params` (see Data). Title
    "New Comment". Text rendered by the client from kind + params:
    "{1} commented on \"{2}\": {3}" with {1} = `params.sender` first name ("Someone" when the
    key is present but null or blank; the localized "Deleted user" when it is exactly
    "Deleted user"), {2} = `params.description`, {3} = `params.preview`. Unknown kind, the
    `sender` key absent, or description/preview missing -> show `message` (the English sentence
    the server also writes); a comment notification keeps the "New Comment" title either way. Tapping a comment notification (the row or its push) opens the expense sheet:
    `notifications.md` P13.
12. **User text is data:** the server never interpolates it into SQL or format strings; params
    carry raw values; clients put it into format arguments, never into a format string.
13. **Offline / network error:** load shows the error state; send, edit and delete show the
    failure messages above and keep state.
14. **Blocked people and offensive text:** as in chat: [chat-safety](chat-safety.md).

## Data
Migration `supabase/migrations/20261208120000_expense_comments.sql`; test
`supabase/tests/expense_comments_test.sql`.

**Table `public.expense_comments`**
- `id` bigint identity, primary key
- `expense_id` bigint not null -> `expenses(id)` on delete cascade
- `group_id` uuid not null -> `groups(id)` on delete cascade (set by trigger from the expense;
  any client value is ignored)
- `author_id` uuid not null default `auth.uid()` -> `profiles(id)` (FK name
  `expense_comments_author_id_fkey`)
- `body` text not null, check `char_length(body) between 1 and 1000` (stored trimmed)
- `created_at` timestamptz not null default `now()`
- `edited_at` timestamptz null
- Indexes: `(expense_id, created_at)`, and one each on `group_id` and `author_id` (FK covering).

**Triggers**
- BEFORE INSERT OR UPDATE `expense_comments_before_write` (function
  `public.expense_comments_before_write()`, security definer): trims the body with the rule 2
  set (spelled out with `chr()`, so it does not depend on the database locale); rejects empty
  ("A comment can't be empty") or over 1000 ("Comments can be at most 1000 characters"). On
  insert: sets `group_id` from the expense (raises "You can only comment on expenses in your
  groups" if the expense doesn't exist or the caller isn't a member, same message for both),
  `created_at = now()`, `edited_at = null`. On update: keeps `expense_id`, `group_id`,
  `author_id`, `created_at` from the old row and sets `edited_at = now()` only when the body
  changed.
- AFTER INSERT `expense_comments_notify` (function `public.notify_expense_comment()`, security
  definer): inserts the notifications inside a `BEGIN ... EXCEPTION WHEN OTHERS` block.
- AFTER DELETE `expense_comments_cleanup_notifications`: deletes notifications with
  `kind = 'comment'` and `params->>'comment_id'` = the comment id.

**RLS (enabled)**
- select: `_is_group_member(group_id, auth.uid())`
- insert: with check `author_id = auth.uid()` and `_is_group_member(group_id, auth.uid())`
- update: using / with check `author_id = auth.uid()` and member
- delete: using `author_id = auth.uid()` and member
- Grants: anon none; authenticated select, insert, delete, and update(body) only.

**Realtime:** the table is added to publication `supabase_realtime`.
- Expense sheet channel `expense-comments-<expenseId>`: postgres_changes INSERT and UPDATE with
  filter `expense_id=eq.<expenseId>`, plus an unfiltered DELETE (under RLS the old record
  carries only `id`; reload if the id is in the list).
- Group detail's existing `group-<groupId>` channel adds `expense_comments` with filter
  `group_id=eq.<groupId>` (any event) plus the unfiltered DELETE check, and refreshes the
  expense list (counts).

**Notifications:** `notifications` gains `kind text` (null for old rows) and `params jsonb` (null
for old rows) in this migration (pulled forward from localization rules 10-11). For comments:
`type` 'comment', `kind` 'comment', `group_id` = the expense's group, `message` = English
sentence `<sender full name or Someone> commented on "<description>": <preview>`, `params` =
`{"sender": full_name or null, "sender_id", "expense_id" (number), "comment_id" (number),
"description", "group_id", "group_name", "preview"}`. `preview` = body with whitespace runs
collapsed to one space (runs of the rule 2 set minus the zero-width U+200B-U+200D, U+2060,
U+FEFF, which are kept so emoji sequences survive), first 80 characters, plus "…" if cut.
Existing notification types are unchanged (still message only). Only the comment trigger may
write `kind = 'comment'`: the client insert policy on `notifications` ("Users notify people they
share a group with") now also requires `kind is distinct from 'comment'`, so nobody can forge a
comment notification with someone else's name in `params.sender`.

**Client calls (PostgREST)**
```
Load:
  from("expense_comments")
    .select("id, expense_id, author_id, body, created_at, edited_at, author:profiles!expense_comments_author_id_fkey(full_name, username)")
    .eq("expense_id", <id>)
    .order("created_at", ascending: true).order("id", ascending: true)

Count on the expense list (add to group detail's existing expenses select):
  select("id, paid_by, created_by, description, amount::text, currency, category, receipt_path, created_at, exchange_rate_to_usd::text, expense_comments(count)")
  -> "expense_comments": [{"count": 2}]   (RLS applies; uses the (expense_id, created_at) index)

Insert:
  from("expense_comments").insert({"expense_id": <id>, "body": <text>}).select(<same select as load>).single()

Update:
  from("expense_comments").update({"body": <text>}).eq("id", <commentId>).select(<same select>).single()

Delete:
  from("expense_comments").delete().eq("id", <commentId>)
```
Errors: the server messages above arrive as PostgREST errors. Clients validate first and show
their own localized strings, so the server text is a fallback only.

## Accessibility IDs
- `expense_comments_section` — the section in the expense sheet
- `expense_comments_list` — the list of comments
- `expense_comment_row_<id>` — one comment
- `expense_comment_field` — composer text field
- `expense_comment_send` — Send / Save button
- `expense_comment_edit` — "Edit" menu item
- `expense_comment_delete` — "Delete" menu item
- `expense_comment_delete_confirm` — Delete button in the confirmation
- `expense_comment_cancel_edit` — Cancel while editing
- `expense_comments_empty` — "No comments yet"
- `expense_comments_error` — load error message
- `expense_comments_retry` — "Try again" button
- `expense_comment_error` — composer error under the field (too long, couldn't post / update / delete)
- `expense_comment_count_<expense_id>` — count badge on the expense row

## Strings
New keys in `shared/i18n/strings.json` (value order: ja, zh-Hans, zh-Hant Taiwan), added with the
backend PR. Each platform adds the English plural forms for "{1} comments" to its own
`gen_strings.py` PLURALS table (one: "{1} comment", other: "{1} comments"); `strings.json` holds
only the "other" key.

| Key (English) | ja | zh-Hans | zh-Hant |
| --- | --- | --- | --- |
| Comments | コメント | 评论 | 留言 |
| No comments yet | まだコメントはありません | 还没有评论 | 還沒有留言 |
| Couldn't load comments. | コメントを読み込めませんでした。 | 无法加载评论。 | 無法載入留言。 |
| Add a comment | コメントを追加 | 添加评论 | 新增留言 |
| Send | 送信 | 发送 | 傳送 |
| (edited) | (編集済み) | (已编辑) | (已編輯) |
| Delete this comment? | このコメントを削除しますか？ | 删除这条评论？ | 刪除這則留言？ |
| Couldn't post your comment. | コメントを投稿できませんでした。 | 无法发布你的评论。 | 無法發佈你的留言。 |
| Couldn't update your comment. | コメントを更新できませんでした。 | 无法更新你的评论。 | 無法更新你的留言。 |
| Couldn't delete your comment. | コメントを削除できませんでした。 | 无法删除你的评论。 | 無法刪除你的留言。 |
| Comments can be at most 1000 characters. | コメントは1000文字までです。 | 评论最多 1000 个字符。 | 留言最多 1000 個字元。 |
| {1} comments | コメント{1}件 | {1} 条评论 | {1} 則留言 |
| Deleted user | 削除されたユーザー | 已删除的用户 | 已刪除的使用者 |
| New Comment | 新しいコメント | 新评论 | 新留言 |
| {1} commented on "{2}": {3} | {1}さんが「{2}」にコメントしました: {3} | {1} 评论了“{2}”：{3} | {1} 在「{2}」留言：{3} |

Already in `strings.json` (reuse, do not add): "Edit", "Delete", "Cancel", "Save", "Try again",
"This can't be undone.", "just now", "{1} min ago", "{1} h ago", "{1} d ago", "Unknown member",
"Someone".

## Acceptance flow
1. A opens an expense in a group shared with B -> the Comments section shows "No comments yet".
2. A types "I only had the salad" and taps Send -> it appears at the bottom with A's first name
   and "just now"; the field clears.
3. A types only spaces/newlines -> Send stays disabled.
4. A pastes 1001 characters -> Send is disabled and "Comments can be at most 1000 characters."
   shows; at 1000 characters Send works.
5. On B's device (sheet open) the comment appears live; B's expense list row shows the bubble
   with 1.
6. B has a "New Comment" notification: "A commented on "<description>": I only had the salad".
7. A long-presses the comment -> Edit -> changes the text -> Save -> the row shows "(edited)".
8. B long-presses A's comment -> reactions, Report and Block (no Edit/Delete).
9. A deletes the comment -> confirm "Delete this comment?" -> it is gone, the count is hidden,
   and B's notification is gone.
10. Switch the app to 日本語 -> the section strings, relative time and notification text are
    Japanese.
11. Post a comment, then delete the expense -> its comments are gone (no orphan rows).

## Fixtures
None. Validation is tiny; each platform unit-tests trim + code-point length for 0, 1, 1000 and
1001 characters.

## Open questions
Non-blocking:
- Rate limiting comments.
- Mentions and reactions: specced in [reactions-mentions](reactions-mentions.md).
- Push text localization (localization slice 2).

## Parity checklist
- [x] Backend: migration + `schema.sql` + SQL test, applied to live (2026-12-08)
- [x] iOS implemented, unit tests pass, acceptance flow passes on simulator
- [x] Android implemented, unit tests pass, acceptance flow passes on emulator
- [x] Screenshots of both attached to the PR
- [x] Strings added to `shared/i18n/strings.json`
- [x] Spec updated with anything learned
