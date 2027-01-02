# Group chat

Status: REVIEWED (owner decisions 2026-12-08)
Legacy reference: none

## Purpose
Every group has a chat for its accepted members, direct "You & X" groups included, so people can
talk about the trip or the bill without leaving the app.

Photos are in [chat-photos](chat-photos.md), which adds to this spec.

## Screens & states
**Entry points**
- **Group detail**: a "Chat" button in the header (`group_chat_button`) opens the chat. When the
  group has unread messages it carries a badge (`group_chat_unread_badge`) with the count, "99+"
  above 99. Direct groups show the same button.
- **Groups tab**: each group row shows the same badge (`group_row_unread_badge_<group_id>`) when
  its unread count is above 0; hidden at 0. Badges have the accessibility label
  "{1} unread messages" (plural, the real count up to 100; "99+" is display only).

**Chat screen** (`chat_screen`), title = the group's display name (group name, or "You & {1}" for
direct groups, same as group detail).
- **Header**: a mute toggle (`chat_mute_toggle`, bell / bell-slash icon, accessibility label
  "Mute" when unmuted and "Unmute" when muted).
- **Loading** (first page): spinner in the list area.
- **Empty**: "No messages yet. Say hello!" (`chat_empty`). The composer still works.
- **Error** (first page failed): "Couldn't load messages." (`chat_error`) and "Try again"
  (`chat_retry`). The composer is hidden in this state.
- **List** (`chat_message_list`): oldest at the top, newest at the bottom; opens scrolled to the
  bottom. Scrolling to the top loads the next older page; while it loads, a row at the top shows
  a spinner and "Loading earlier messages…" (`chat_load_older`). It is not shown once the server returned a page shorter than 50.
- **Day separators** (`chat_day_separator_<yyyy-mm-dd>`, the message's local calendar date)
  before the first message of each day: "Today", "Yesterday", otherwise the localized medium
  date (`.locale(L10n.locale)` / `AppStrings.locale`, e.g. "Dec 8, 2026", "2026年12月8日").
- **Message row** (`chat_message_row_<id>`): own messages aligned to the trailing side, without
  a name; others' aligned to the leading side with the author's first name above the bubble
  (only on the first message of a run by the same author on the same day). Under the bubble: the
  local time (short time style in the app language, e.g. "14:05" / "2:05 PM"), then "(edited)"
  when `edited_at` is set.
- **Deleted message**: the bubble shows "Message deleted" in italic secondary text, no
  "(edited)", no menu. The row and its author name stay.
- **Pending / failed** own messages (not yet on the server) sit at the bottom with a local id
  (`chat_message_row_local_<uuid>`): "Sending…" while in flight, "Not sent. Tap to retry."
  after a failure (tap retries).
- **Offline banner** (`chat_offline_banner`) above the composer while the device has no network
  (NWPathMonitor / ConnectivityManager): "You're offline. Messages will send when you're back
  online."
- **Composer**: text field (`chat_composer_field`, placeholder "Message", grows to about 5 lines)
  and "Send" (`chat_send`), disabled while the trimmed text is empty or over 2000 characters.
  Errors under the field (`chat_composer_error`): too long, rate limit, couldn't update / delete.
  With the keyboard open the field sits right above it, and the header stays in place, whichever screen
  was open before and also after leaving the app and coming back.

## Behavior
1. **Who:** accepted members of the group (`_is_group_member`). Pending invitees and people who
   left or were removed can't read or post; their old messages stay, attributed to them.
2. **Body** (a message with a photo may have an empty body, [chat-photos](chat-photos.md) rule 3):
   same trim set as expense comments (`expense-comments.md` rule 2: U+0009-U+000D,
   U+0020, U+0085, U+00A0, U+1680, U+2000-U+200A, U+2028, U+2029, U+202F, U+205F, U+3000, plus
   U+200B, U+200C, U+200D, U+2060, U+FEFF), counted in Unicode code points. After trimming,
   1-2000 characters. Over 2000: Send is disabled and "Messages can be at most 2000
   characters." shows. Inner newlines and spaces are kept. The server trims too and is
   authoritative. Reuse the platform's comment trim helper (move it to a shared place in the
   app if needed); do not write a second trim set.
3. **Send:** the message appears at once as pending (rule above), the field clears, and the app
   inserts it (see Data). On success the pending row is replaced by the returned row (dedupe by
   `id` with the realtime echo). On failure the row turns "Not sent. Tap to retry.", the text
   is not lost. Pending/failed rows live only in memory while the chat screen is open; leaving
   the chat drops them. Messages go out one at a time, in the order they were sent. When the network
   comes back while the chat is open, failed messages are retried once, in order; after that only a
   tap sends them again.
4. **Rate limit:** at most 20 messages per user per rolling 60 seconds, across all groups
   (soft-deleted ones count). The 21st fails with SQLSTATE `GC429` (PostgREST error `code`
   "GC429", HTTP 400). The app marks the message "Not sent. Tap to retry." and shows
   "You're sending messages too fast. Wait a moment and try again." under the composer. No
   automatic retry for this error.
5. **Edit (own, not deleted):** long-press -> "Edit" (`chat_message_edit`) puts the text in the
   composer; Send becomes "Save" and "Cancel" appears (`chat_cancel_edit`). Saving sets
   `edited_at` on the server; the row shows "(edited)". Saving unchanged text does nothing.
   Failure: "Couldn't update your message." Editing a deleted message is rejected by the server.
6. **Delete (own, not deleted):** long-press -> "Delete" (`chat_message_delete`) -> "Delete this
   message?" / "This can't be undone." with Delete (`chat_message_delete_confirm`) and Cancel.
   Soft delete via `delete_group_message`: the server sets `deleted_at` and clears the body, the
   row becomes "Message deleted" for everyone. Failure: "Couldn't delete your message."
   No menu on other people's messages, deleted messages, or pending ones.
7. **Paging:** pages of 50, newest first from the server, keyset on (`created_at`, `id`), with
   the cursor being the oldest message id already shown (`get_group_messages`). The app reverses
   each page for display and prepends older pages without jumping the scroll position.
8. **Live:** while the chat is open, inserts and updates (edits, soft deletes) from anyone appear
   without refreshing (realtime, see Data). A new message (from anyone, including the user's own
   from another device) while the user is scrolled up does not yank the scroll position; at the
   bottom it scrolls to show it. Events are missed while the app is in the background, so
   returning to an open chat, and every (re)connection of the live channel, fetches the newest
   page and merges it (new, edited and deleted). The connection takes seconds to come back.
   A change to an older message that isn't loaded yet is ignored: showing it would move the paging
   cursor past the messages in between.
9. **Unread:** a message counts as unread for me when it is in one of my groups, someone else
   wrote it, it isn't deleted, and it is newer than my `last_read_at` for that group (never
   opened = everything counts). Own messages never count. Counts come from
   `get_group_chat_unread()` (one call for all my groups) and are capped at 100 by the server;
   the badge shows "99+" above 99.
10. **Mark read:** the app calls `mark_group_chat_read(group_id)` when the chat's first page has
    loaded, when a new message arrives while the chat is visible, and when the app returns to
    the foreground with the chat visible. Badges clear when the user goes back.
11. **Badges live:** the Groups tab and group detail refresh unread counts on appear and on
    realtime events (channel `group-chat-unread-<userId>`, see Data), debounced to at most one
    call per second.
12. **Mute:** per chat, per user, stored on the server (`set_group_chat_muted`). Muting only
    stops pushes; the unread count and badges still show. The toggle reflects the server value
    returned by `get_group_chat_unread()` and is updated optimistically (revert on failure).
13. **Chat open (push presence):** while the chat screen is visible and the app is in the
    foreground, the app calls `set_group_chat_open(group_id, true)` on appear and every 30
    seconds; `set_group_chat_open(group_id, false)` on disappear and when going to the
    background (best effort, errors ignored). The server treats the chat as open for 60 seconds
    after the last `true`.
14. **No notification rows:** chat messages never create rows in `notifications` (exception: a
    `chat_mention` row for each mentioned member, see [reactions-mentions](reactions-mentions.md) M7). The badges
    are the in-app signal.
15. **Push:** sent by `flush_group_chat_pushes()` every minute (`notifications.md` P9). On each new message the server queues one pending push per
    (recipient, group) in `group_chat_push_queue`; the flush sends and deletes those rows. Recipients: accepted members except the author, members who muted the
    chat, members with the chat open, and deleted accounts. A burst collapses into the same row
    (count + latest preview). Reading the chat (`mark_group_chat_read`) and muting it
    (`set_group_chat_muted(.., true)`) remove the caller's pending push for that group.
    Deleted text is never pushed: soft-deleting the message a pending push previews drops that
    push when it was the only message, otherwise the push falls back to the newest earlier live
    message of the burst from someone else (count - 1), or is dropped if there is none.
    Queueing never blocks or fails the message. The flush re-checks at send
    time that the recipient is still an accepted member, hasn't muted the chat and isn't a
    deleted account, and drops the row otherwise (leaving a group does not clear queued rows).
16. **Deleted author:** `delete_my_account` deletes their messages like rule 7's delete does
    (`account.md` rule 6), so others see "Message deleted" from "Deleted user". The app maps
    `author_name` exactly "Deleted user" (or a missing profile) to the localized "Deleted user"; any
    other blank name shows "Unknown member".
17. **Cascades:** a group that is gone for good (31 days after `delete_group`, `deleted-groups.md`, or
    `delete_my_account` removing an empty group) takes its messages, read rows and queued pushes with
    it (FK cascade). Leaving a group keeps
    the messages.
18. **User text is data:** the server never interpolates it into SQL or format strings; the
    push payload is built with `jsonb_build_object`. Clients pass it as format arguments only.
19. **Offline / network error:** first-page load shows the error state; older-page failure
    shows "Try again" in the `chat_load_older` row; send follows rule 3; edit, delete, mute
    show their failure (mute reverts silently).
20. **The group is gone while its chat is open:** the messages and the composer give way to a notice
    and "Back to groups" (`chat_closed_back`), the only way out on screen (it leads to the groups
    list; the group screen is gone too; Android's system Back does the same). Unsent messages and the draft are dropped, the header's mute toggle
    hides, and a photo, picker or dialog open over the chat closes. Notice (`chat_closed`):
    - "This group was deleted." when the group is in my recently deleted list (`deleted-groups.md`).
    - "This group was deleted, or you're no longer in it." when a chat call (page, send, mark read,
      chat open) answers 42501 "You can only ..." and it isn't in that list, or while that is checked.
    The chat finds out at once from the realtime DELETE of my own `group_members` row, or, if that is
    missed, from the 30-second call of rule 13. The group's own screen shows the same notice
    (`group-detail.md` rule 9).
21. **Blocked people and offensive text:** messages of people I blocked are left out everywhere, long-pressing someone else's
    message offers Report and Block, and the server refuses offensive text: [chat-safety](chat-safety.md).

## Data
Migration `supabase/migrations/20261208130000_group_chat.sql`; test
`supabase/tests/group_chat_test.sql`.

**Table `public.group_messages`**
- `id` bigint identity, primary key
- `group_id` uuid not null -> `groups(id)` on delete cascade (the client sends it; insert
  requires the caller to be an accepted member)
- `author_id` uuid not null default `auth.uid()` -> `profiles(id)` (FK name
  `group_messages_author_id_fkey`, no cascade: profiles are never deleted)
- `body` text not null; check `group_messages_body_valid`: when `deleted_at` is null,
  `char_length(body)` between 1 and 2000; when `deleted_at` is set, `body = ''`
- `created_at` timestamptz not null default `now()`
- `edited_at` timestamptz null
- `deleted_at` timestamptz null
- Indexes: `(group_id, created_at desc, id desc)` (paging, unread), `(author_id, created_at)`
  (rate limit, FK covering).

**Table `public.group_chat_reads`** (one row per user and group, created on first RPC call)
- `group_id` uuid not null -> `groups(id)` on delete cascade
- `user_id` uuid not null -> `profiles(id)` on delete cascade
- `last_read_at` timestamptz null (null = never read)
- `muted` boolean not null default false
- `chat_open_until` timestamptz null
- `updated_at` timestamptz not null default `now()`
- Primary key `(group_id, user_id)`; index `(user_id)`.
- RLS: select own rows only (`user_id = auth.uid()`); no insert/update/delete grants: written
  only by the RPCs below.

**Table `public.group_chat_push_queue`** (server only; drained by a future `send-push`)
- `recipient_id` uuid not null -> `profiles(id)` on delete cascade
- `group_id` uuid not null -> `groups(id)` on delete cascade
- `message_count` int not null default 1, `first_message_id` bigint, `last_message_id` bigint,
  `payload` jsonb not null, `created_at` / `updated_at` timestamptz not null default `now()`
- Primary key `(recipient_id, group_id)`; index `(group_id)`.
- `payload` = `{"kind": "chat_message", "group_id", "group_name", "is_direct", "sender"
  (full_name or null), "sender_id", "message_id" (number), "preview", "count" (number)}`;
  `preview` = body with whitespace runs collapsed to one space (same rule as comment previews),
  first 80 characters plus "…" (chr(8230)) if cut.
- RLS enabled, no policies, no grants to anon / authenticated.

**Triggers on `group_messages`**
- BEFORE INSERT OR UPDATE `group_messages_before_write` (security definer):
  - INSERT: requires `auth.uid()` to be an accepted member of `new.group_id` ("You can only post
    in your groups", 42501); sets `author_id = auth.uid()`, `created_at = now()`, `edited_at` and
    `deleted_at` null; rate limit (rule 4) under `pg_advisory_xact_lock` on the author, error
    `You're sending messages too fast` with SQLSTATE `GC429`; trims/validates the body ("A
    message can't be empty" / "Messages can be at most 2000 characters", 23514).
  - UPDATE: an already deleted row can't change ("This message was deleted", 23514); keeps
    `group_id`, `author_id`, `created_at`; if `new.deleted_at` is set (only
    `delete_group_message` can): `deleted_at = now()`, `body = ''`, `edited_at` unchanged;
    otherwise trims/validates the body and sets `edited_at = now()` only when the body changed.
- AFTER INSERT `group_messages_queue_push`: rule 15, inside `BEGIN ... EXCEPTION WHEN OTHERS`.
  The preview comes from the private helper `public._group_chat_preview(text)` (also used by
  `delete_group_message` for the fallback preview).

**RLS on `group_messages` (enabled)**
- select: `_is_group_member(group_id, auth.uid())`
- insert: with check `author_id = auth.uid()` and member
- update: using / with check `author_id = auth.uid()` and member
- no delete policy (soft delete only, through the RPC; groups cascade)
- Grants: anon none; authenticated select, insert, update(body) only.

**RPCs** (all `security definer`, `set search_path = public`, raise "You need to be signed in"
when `auth.uid()` is null, EXECUTE revoked from public and anon, granted to authenticated)
- `get_group_messages(p_group_id uuid, p_before_id bigint default null, p_limit int default 50)`
  returns table `(id bigint, group_id uuid, author_id uuid, author_name text, body text,
  created_at timestamptz, edited_at timestamptz, deleted_at timestamptz)`, newest first, ordered
  by `created_at desc, id desc`. Caller must be a member ("You can only read your groups' chats",
  42501). `p_before_id` null = newest page; otherwise rows strictly older than that message's
  (`created_at`, `id`) in the same group (an id from another group returns no rows). `p_limit`
  is clamped to 1-100. `author_name` = `profiles.full_name` (null if missing).
- `delete_group_message(p_message_id bigint)` returns `setof public.group_messages` (one row):
  only the author while an accepted member ("You can only delete your own messages", 42501, also
  for unknown ids); idempotent on an already deleted message (returns it unchanged). Fixes up
  pending pushes that preview the message (rule 15).
- `get_group_chat_unread()` returns table `(group_id uuid, unread_count int, muted boolean,
  last_message_at timestamptz)`: one row per group where the caller is an accepted member (also
  groups with 0 unread). `unread_count` is capped at 100; `last_message_at` = newest non-deleted
  message (any author) or null.
- `mark_group_chat_read(p_group_id uuid)` returns timestamptz (the new `last_read_at`):
  member only; sets `last_read_at = now()` (never moves backwards) and deletes the caller's
  queued push for that group.
- `set_group_chat_muted(p_group_id uuid, p_muted boolean)` returns boolean (stored value; null
  is stored as false): member only; muting deletes the caller's queued push for the group.
- `set_group_chat_open(p_group_id uuid, p_open boolean)` returns void: member only;
  `chat_open_until = now() + 60 seconds` when true, null when false.
- Member-only RPCs raise "You can only use chats of your groups" (42501) otherwise.

**Realtime:** `group_messages` is added to publication `supabase_realtime` (RLS applies). `group_members`
was already in it; its DELETE events can't be filtered and carry only the row's `id` (rule 20).
- Chat screen channel `group-chat-<groupId>`: postgres_changes INSERT and UPDATE on
  `group_messages` with filter `group_id=eq.<groupId>`. No client DELETE events exist.
  Realtime rows carry no `author_name`: use the name already known for that `author_id`
  (members list or loaded messages); if unknown, fetch `profiles.select("full_name").eq("id", ..)`
  once.
- Unread channel `group-chat-unread-<userId>` (Groups tab and group detail): INSERT and UPDATE
  on `group_messages` with no filter (RLS limits it to my groups) -> refetch
  `get_group_chat_unread()` (debounced, rule 11).

**Client calls**
```
Page (newest first; reverse for display):
  rpc("get_group_messages", {"p_group_id": <group>, "p_before_id": <oldest shown id or null>, "p_limit": 50})

Send:
  from("group_messages").insert({"group_id": <group>, "body": <trimmed text>})
    .select("id, group_id, author_id, body, created_at, edited_at, deleted_at").single()

Edit:
  from("group_messages").update({"body": <trimmed text>}).eq("id", <id>)
    .select("id, group_id, author_id, body, created_at, edited_at, deleted_at").single()

Delete (soft):
  rpc("delete_group_message", {"p_message_id": <id>}).single()

Unread counts + mute state (all my groups):
  rpc("get_group_chat_unread")

Mark read:      rpc("mark_group_chat_read", {"p_group_id": <group>})
Mute / unmute:  rpc("set_group_chat_muted", {"p_group_id": <group>, "p_muted": true|false})
Chat open:      rpc("set_group_chat_open", {"p_group_id": <group>, "p_open": true|false})
```
Errors: server messages arrive as PostgREST errors. Clients validate first and show their own
localized strings; the only codes they branch on are `GC429` (rule 4) and `42501` (rule 20).

## Accessibility IDs
- `group_chat_button` — Chat button in group detail
- `group_chat_unread_badge` — badge on that button
- `group_row_unread_badge_<group_id>` — badge on a Groups tab row
- `chat_screen` — the chat screen
- `chat_message_list` — the message list
- `chat_message_row_<id>` — one server message
- `chat_message_row_local_<uuid>` — a pending / failed message (tap to retry when failed)
- `chat_day_separator_<yyyy-mm-dd>` — day separator
- `chat_load_older` — "Loading earlier messages…" row at the top
- `chat_composer_field` — composer text field
- `chat_send` — Send / Save button
- `chat_cancel_edit` — Cancel while editing
- `chat_composer_error` — error text under the composer
- `chat_message_edit` — "Edit" menu item
- `chat_message_delete` — "Delete" menu item
- `chat_message_delete_confirm` — Delete button in the confirmation
- `chat_mute_toggle` — mute / unmute in the header
- `chat_empty` — empty state
- `chat_error` — first-page load error
- `chat_retry` — "Try again" (first page, and in `chat_load_older` after a failure)
- `chat_offline_banner` — offline banner
- `chat_closed` — notice that the group is gone (rule 20)
- `chat_closed_back` — "Back to groups" under it

## Strings
New keys in `shared/i18n/strings.json` (value order: ja, zh-Hans, zh-Hant Taiwan), added with the
backend PR. Each platform adds the English plural forms for "{1} unread messages" to its own
`gen_strings.py` PLURALS table (one: "{1} unread message", other: "{1} unread messages");
`strings.json` holds only the "other" key.

| Key (English) | ja | zh-Hans | zh-Hant |
| --- | --- | --- | --- |
| Chat | チャット | 聊天 | 聊天 |
| No messages yet. Say hello! | まだメッセージはありません。あいさつしてみましょう！ | 还没有消息。打个招呼吧！ | 還沒有訊息。打個招呼吧！ |
| Couldn't load messages. | メッセージを読み込めませんでした。 | 无法加载消息。 | 無法載入訊息。 |
| Loading earlier messages… | 以前のメッセージを読み込み中… | 正在加载更早的消息… | 正在載入較早的訊息… |
| Message | メッセージ | 消息 | 訊息 |
| Message deleted | メッセージは削除されました | 消息已删除 | 訊息已刪除 |
| Delete this message? | このメッセージを削除しますか？ | 删除这条消息？ | 刪除這則訊息？ |
| Couldn't update your message. | メッセージを更新できませんでした。 | 无法更新你的消息。 | 無法更新你的訊息。 |
| Couldn't delete your message. | メッセージを削除できませんでした。 | 无法删除你的消息。 | 無法刪除你的訊息。 |
| Messages can be at most 2000 characters. | メッセージは2000文字までです。 | 消息最多 2000 个字符。 | 訊息最多 2000 個字元。 |
| You're sending messages too fast. Wait a moment and try again. | メッセージの送信が速すぎます。少し待ってからもう一度お試しください。 | 你发送消息太快了。请稍等片刻再试。 | 你傳送訊息太快了。請稍候再試。 |
| Sending… | 送信中… | 正在发送… | 正在傳送… |
| Not sent. Tap to retry. | 送信されませんでした。タップして再試行。 | 未发送。轻点重试。 | 未傳送。點一下重試。 |
| You're offline. Messages will send when you're back online. | オフラインです。オンラインに戻るとメッセージが送信されます。 | 你已离线。恢复联网后将发送消息。 | 你目前離線。恢復連線後就會傳送訊息。 |
| Mute | ミュート | 静音 | 靜音 |
| Unmute | ミュート解除 | 取消静音 | 取消靜音 |
| This group was deleted. | このグループは削除されました。 | 此群组已被删除。 | 此群組已被刪除。 |
| This group was deleted, or you're no longer in it. | このグループは削除されたか、あなたはもうメンバーではありません。 | 此群组已被删除，或你已不在该群组中。 | 此群組已被刪除，或你已不在該群組中。 |
| Back to groups | グループ一覧に戻る | 返回群组列表 | 返回群組列表 |
| Today | 今日 | 今天 | 今天 |
| Yesterday | 昨日 | 昨天 | 昨天 |
| {1} unread messages | 未読メッセージ{1}件 | {1} 条未读消息 | {1} 則未讀訊息 |

Already in `strings.json` (reuse, do not add): "Send", "Save", "Edit", "Delete", "Cancel",
"Try again", "(edited)", "This can't be undone.", "Deleted user", "Unknown member",
"You & {1}".

## Acceptance flow
1. A opens group "Chat test" (shared with B) -> taps Chat -> "No messages yet. Say hello!".
2. A sends "Hi all" -> it appears at the bottom right under a "Today" separator; the field
   clears.
3. B (chat closed) sees a badge "1" on the group row and on the Chat button; B opens the chat ->
   "Hi all" with A's first name; going back, the badges are gone.
4. With both chats open, B replies -> it appears on A's screen without refreshing.
5. A types only spaces -> Send disabled. A pastes 2001 characters -> Send disabled and
   "Messages can be at most 2000 characters." shows; at 2000 it sends.
6. A long-presses own message -> Edit -> Save -> "(edited)" on both devices. B long-presses A's
   message -> no menu.
7. A deletes a message -> confirm -> "Message deleted" on both devices; B's unread count does
   not include it.
8. A taps the mute toggle -> it shows muted; reopening the chat still shows muted.
9. A sends 21 messages within a minute -> the 21st shows "Not sent. Tap to retry." and the
   rate-limit text.
10. Airplane mode -> offline banner; a sent message shows "Not sent. Tap to retry."; back
    online -> it is sent once.
11. A group with more than 50 messages: scroll to the top -> "Loading earlier messages…" ->
    older messages appear above without the list jumping.
12. Switch the app to 日本語 -> chat strings, day separators and times are Japanese.
13. A direct group "You & B" has a Chat button and works the same.
14. B has the chat open; A deletes the group -> B sees "This group was deleted." at once, without a
    composer; "Back to groups" -> the groups list without the group.

## Fixtures
None. Each platform unit-tests: trim + code-point length (0, 1, 2000, 2001), badge text (0
hidden, 1, 99, 100 -> "99+"), day-separator ids and labels (today, yesterday, older), and the
page merge (reverse, prepend older, dedupe by id, pending replaced by the server row).

## Open questions
Non-blocking:
- Sending pushes (needs APNs/FCM credentials; the queue is ready).
- Typing indicators, read receipts. (Mentions and reactions: [reactions-mentions](reactions-mentions.md);
  photos: [chat-photos](chat-photos.md).)
- Tapping a push to open the chat.

## Parity checklist
- [x] Backend: migration + `schema.sql` + SQL test (passed against production in rolled-back
      transactions, 2026-12-08); applied to live 2026-12-08, live function bodies match the file
- [x] Strings added to `shared/i18n/strings.json`
- [x] iOS implemented, unit tests pass, acceptance flow passes on simulator
- [x] Android implemented, unit tests pass, acceptance flow passes on emulator
- [x] Screenshots of both attached to the PR
- [x] Spec updated with anything learned
