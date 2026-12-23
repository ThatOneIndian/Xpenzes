# Reactions and @mentions

Status: DRAFT (2026-12-15, written for Beta 6; owner asked for "reactions and @mentions in
comments and chat"). The choices marked *(decision)* are first drafts the owner can change.
Legacy reference: none (new)

## Purpose
Members react to an expense comment or a chat message with an emoji, and tag someone with
`@Name` so that person gets a notification and a push even when they would not have otherwise
(not on the expense, or chat muted).

## Builds on
`expense-comments.md` and `group-chat.md` (both listed these as follow-ups), `notifications.md`
P5/P8 (push), `localization.md` rules 10-11 and 15 (kind + params, server-rendered push text).

## Screens & states

**Reactions** (comments and chat alike)
- A row of chips under the comment body / chat bubble, one per emoji that has at least one
  reaction, in palette order (rule R1): the emoji and the count, e.g. `👍 2`. A chip carrying my
  own reaction is highlighted (accent border and tint). Hidden when there are no reactions.
  IDs: `expense_comment_reaction_<commentId>_<name>`, `chat_reaction_<messageId>_<name>`
  (`<name>` from R1). Accessibility: the emoji and the count; selected trait when it is mine.
- Tapping a chip toggles my reaction with that emoji.
- Long-press on any comment or server chat message that isn't deleted (mine or someone else's)
  opens the menu, which now starts with a row of the six emoji buttons (`reaction_pick_<name>`).
  Edit / Delete stay below it, for my own items only (unchanged rules). Picking an emoji toggles
  it and closes the menu. Deleted chat messages and pending / failed local messages have no menu
  and show no reactions.

**Mentions** (comments and chat alike; not in direct "You & X" groups)
- Typing `@` at the end of the composer text (at the start or after whitespace) opens a
  suggestion list above the field (`mention_suggestions`) of the group's accepted members other
  than me, filtered by what follows the `@` (rule M2). Each row
  (`mention_suggestion_<userId>`) shows the full name, and the `@username` in secondary text
  when there is one. At most 5 rows; hidden when nothing matches.
- Picking a row replaces the typed `@query` with `@<first name> ` (first word of the full
  name, then a space), puts the cursor after that space so typing carries on from there, and
  remembers that user as mentioned.
- In the comment / bubble body, each `@<first name>` of a mentioned user is drawn in the accent
  colour, semibold. This includes me: a mention of me is highlighted on my own screen too, even
  though I'm never offered as a suggestion (M2). Other `@words` are plain text.

## Behavior

### Reactions
- R1. **Palette** *(decision: a fixed set, no free emoji picker)*: in this order,
  `👍` thumbs_up (U+1F44D), `❤️` heart (U+2764 U+FE0F), `😂` laugh (U+1F602),
  `😮` wow (U+1F62E), `😢` sad (U+1F622), `🎉` party (U+1F389). The server rejects anything else.
- R2. A person can add several different emoji to the same item, each once (Slack style). Tapping
  an emoji I already reacted with removes it.
- R3. **Who:** accepted members of the item's group (`_is_group_member`). Comments: any comment.
  Chat: any message that isn't soft-deleted. Removing works only on my own reactions.
- R4. **Optimistic:** the chip updates at once; on failure it reverts and the composer error
  shows "Couldn't update your reaction." (`expense_comment_error` / `chat_composer_error`).
  A duplicate add (already on the server) or removing a reaction that is already gone counts as
  success.
- R5. **Live:** reactions from others appear and disappear without refreshing while the sheet /
  chat is open (realtime, see Data).
- R6. **Cascades:** deleting a comment, an expense or a group removes its reactions. Soft-
  deleting a chat message removes that message's reactions. Leaving a group keeps my reactions.
  A deleted account's reactions stay (profiles are never deleted), counted like anyone's.
- R7. **No notifications** for reactions *(decision)*: no notification row, no push.
- R8. Reactions never mark a chat as unread and never change unread counts.

### Mentions
- M1. **Stored as ids, shown as text.** The body keeps the plain text (`@Sam thanks!`); the
  comment / message row also carries `mentions` (uuid[]), the mentioned users. Old app versions
  see plain text and are unaffected.
- M2. **Suggestions:** the query is the text after the trailing `@` (pattern in
  `shared/fixtures/mentions.json`: the `@` is at the start of the text or after whitespace, the
  query has no whitespace and no `@`, and is at most 30 characters). A member matches when the
  query is empty, or, ignoring case, any word of the full name starts with it, or the username
  starts with it. Members are offered in the group's member order; me, members whose name shows
  as "Deleted user" or "Unknown member", and pending invitees are never offered.
- M3. **Which mentions are sent:** at send time, a remembered user stays mentioned only if
  `@<their first name>` still appears in the text as a whole token (preceded by start or
  whitespace, followed by end, whitespace or punctuation). A user is listed once. At most 20
  per item (the 21st suggestion pick is ignored). `resolveMentions` in the fixture.
- M4. **Editing** an own comment / message keeps its mentions in the composer state (the
  remembered set starts from the item's `mentions`), and Save sends the resolved list again.
- M5. **Server normalizes** `mentions` on insert and on every update: keeps only accepted
  members of the group who are not the author and not deleted accounts, removes duplicates
  (first occurrence wins), and stores `{}` in direct groups. More than 20 ids (before
  filtering) is an error "You can mention at most 20 people" (23514). A soft-deleted chat
  message gets `{}`.
- M6. **Notification on a comment mention:** each newly mentioned user gets a notification row
  `type` 'comment', `kind` 'comment_mention', title "New Mention", text
  `{1} mentioned you on "{2}": {3}` ({1} sender first name, {2} expense description, {3} comment
  preview). They do not also get the plain "New Comment" row for that comment. Everyone else is
  notified as before (`expense-comments.md` rule 10).
- M7. **Notification on a chat mention:** each newly mentioned user whose chat is not open
  (`chat_open_until` in the past or null) gets a notification row `type` 'chat_mention',
  `kind` 'chat_mention', title "New Mention", text `{1} mentioned you in {2}: {3}` ({2} group
  name, {3} message preview). This goes out even when they muted the chat *(decision: a mention
  is the way to reach someone who muted)*. The mentioned user is left out of the batched chat
  push for that message (no double push). This is the one exception to `group-chat.md` rule 14
  (chat messages create no notification rows).
- M8. **Push:** both rows push through the normal notification push (`notifications.md` P8),
  rendered in the recipient's language. Tapping a `chat_mention` push opens that group's chat,
  like `chat_message` (P5 updated); a `comment_mention` push (and its row) opens that expense,
  like a comment (`notifications.md` P13).
- M9. **Edits:** a mention added by an edit notifies (M6 / M7) the newly added users only; a
  mention removed by an edit deletes that user's mention notification for the item. An edit
  never re-notifies someone already mentioned.
- M10. **Deletes:** deleting a comment deletes its `comment` and `comment_mention`
  notifications; soft-deleting a chat message deletes its `chat_mention` notifications.
- M11. A notification failure never blocks the comment or message.
- M12. User text is data (same as comments rule 12 and chat rule 18).

## Data
Migration `supabase/migrations/20261215170000_reactions_mentions.sql`; test
`supabase/tests/reactions_mentions_test.sql`. Applied to production 2026-12-16 (owner approved).

**Columns**
- `expense_comments.mentions uuid[] not null default '{}'`
- `group_messages.mentions uuid[] not null default '{}'`
- Grants: authenticated may update `(body, mentions)` on both tables (was `(body)`).
- BEFORE INSERT OR UPDATE triggers `expense_comments_mentions` / `group_messages_mentions`
  (named to run after the existing `*_before_write` triggers) call
  `public._normalize_mentions(p_ids uuid[], p_group uuid, p_author uuid)` (M5).

**Table `public.expense_comment_reactions`**
- `comment_id` bigint not null -> `expense_comments(id)` on delete cascade
- `user_id` uuid not null default `auth.uid()` -> `profiles(id)`
- `emoji` text not null, check in the R1 palette
- `group_id` uuid not null -> `groups(id)` on delete cascade (set by trigger from the comment)
- `created_at` timestamptz not null default `now()`
- Primary key `(comment_id, user_id, emoji)`; indexes on `group_id` and `user_id`.

**Table `public.group_message_reactions`**: the same with `message_id` -> `group_messages(id)`
on delete cascade; primary key `(message_id, user_id, emoji)`.

**Reaction triggers** BEFORE INSERT (`*_reactions_before_insert`, security definer): set
`user_id = auth.uid()`, `group_id` from the parent, `created_at = now()`; raise "You can only
react in your groups" (42501) when the parent doesn't exist or the caller isn't an accepted
member, and "You can't react to a deleted message" (23514) for a soft-deleted chat message.
AFTER UPDATE on `group_messages`: a soft delete removes the message's reactions and its
`chat_mention` notifications.

**RLS (enabled on both)**
- select: `_is_group_member(group_id, auth.uid())`
- insert: with check `user_id = auth.uid()` and member
- delete: using `user_id = auth.uid()` and member
- Grants: anon none; authenticated select, insert, delete. No update.

**Realtime:** both tables join `supabase_realtime`. Under RLS a DELETE event carries only the
primary key, which here is the whole reaction (item id, user, emoji).
- Expense sheet: the `expense-comments-<expenseId>` channel adds INSERT on
  `expense_comment_reactions` with filter `group_id=eq.<groupId>` (ignore other comments) and an
  unfiltered DELETE (apply when the `comment_id` is in the list).
- Chat screen: the `group-chat-<groupId>` channel adds INSERT on `group_message_reactions`
  with filter `group_id=eq.<groupId>` and an unfiltered DELETE (apply when the `message_id` is
  loaded).
- Realtime `group_messages` / `expense_comments` records now carry `mentions` (a JSON array).

**Notifications**
- `notify_expense_comment()` (comment notification, insert) skips users in `new.mentions`.
- New AFTER INSERT OR UPDATE OF mentions trigger `expense_comments_notify_mentions` and AFTER
  INSERT OR UPDATE trigger `group_messages_after_write` (which also clears reactions and
  mention rows on a soft delete, R6 / M10) write the M6 / M7 rows and delete removed ones (M9).
- `comment_mention` params: `{"sender", "sender_id", "expense_id", "comment_id", "description",
  "group_id", "group_name", "preview"}` (same as 'comment'). English `message`
  `<sender or Someone> mentioned you on "<description>": <preview>`.
- `chat_mention` params: `{"sender", "sender_id", "group_id", "group_name", "message_id",
  "preview"}`. English `message` `<sender or Someone> mentioned you in <group name>: <preview>`.
- `render_notification` renders both kinds (push text); the clients render them in-app.
- `group_messages_queue_push()` skips users in `new.mentions` (M7).
- Clients can't write either kind (the insert policy already allows only kind null or
  settlement / reminder).

**RPC change:** `get_group_messages` gains two columns: `mentions uuid[]` and
`reactions jsonb` (`[{"user_id", "emoji"}]`, oldest first, `[]` when none). It is dropped and
recreated (the return type changes), same grants.

**Client calls**
```
Comments load (adds two fields):
  select("id, expense_id, author_id, body, mentions, created_at, edited_at, author:profiles!expense_comments_author_id_fkey(full_name, username), reactions:expense_comment_reactions(user_id, emoji)")
Comment insert / update:  {"expense_id", "body", "mentions": [uuid]} / {"body", "mentions": [uuid]}

Chat send / edit:  {"group_id", "body", "mentions": [uuid]} / {"body", "mentions": [uuid]}
  .select("id, group_id, author_id, body, mentions, created_at, edited_at, deleted_at")

React:    from("<table>").insert({"comment_id" | "message_id": <id>, "emoji": <emoji>})
          (23505 duplicate = success)
Unreact:  from("<table>").delete().eq("comment_id" | "message_id", <id>).eq("user_id", <me>).eq("emoji", <emoji>)
```
Mention candidates: the group's accepted members with `full_name` and `username`, from what the
screen already loads (group detail's members). Direct groups: no suggestions, `mentions` `[]`.

## Accessibility IDs
- `reaction_pick_<name>` — an emoji button in the long-press menu (`<name>` from R1)
- `expense_comment_reaction_<commentId>_<name>` — a reaction chip on a comment
- `chat_reaction_<messageId>_<name>` — a reaction chip on a chat message
- `mention_suggestions` — the suggestion list (comments and chat)
- `mention_suggestion_<userId>` — one suggestion row

## Strings
New keys in `shared/i18n/strings.json` (ja, zh-Hans, zh-Hant):

| Key (English) | ja | zh-Hans | zh-Hant |
| --- | --- | --- | --- |
| New Mention | 新しいメンション | 新提及 | 新提及 |
| {1} mentioned you on "{2}": {3} | {1}さんが「{2}」であなたをメンションしました: {3} | {1} 在“{2}”中提到了你：{3} | {1} 在「{2}」中提到了你：{3} |
| {1} mentioned you in {2}: {3} | {1}さんが{2}であなたをメンションしました: {3} | {1} 在 {2} 中提到了你：{3} | {1} 在 {2} 中提到了你：{3} |
| Couldn't update your reaction. | リアクションを更新できませんでした。 | 无法更新你的回应。 | 無法更新你的回應。 |

The first three are also server push strings (`supabase/scripts/gen_notification_strings.py`).

## Acceptance flow
A, B and C are accepted members of group "Mention test"; B has muted its chat.
1. A opens an expense B is not part of, types "@b" -> suggestions show B (and anyone else whose
   name or username starts with b); A picks B -> the field reads "@B ".
2. A finishes "@B can you check this?" and sends -> the comment shows "@B" in the accent colour.
3. B gets a push "New Mention" / "A mentioned you on "<description>": @B can you check this?";
   B's Notifications tab shows the same row. People on the expense (not B) get "New Comment".
4. B long-presses A's comment -> the emoji row shows (no Edit / Delete) -> taps 👍 -> a `👍 1`
   chip appears, highlighted for B; on A's open sheet it appears live, not highlighted.
5. A taps the `👍 1` chip -> `👍 2`; taps again -> back to `👍 1`.
6. A edits the comment, deletes "@B" -> Save -> B's mention notification is gone.
7. In the chat, A sends "@B lunch?" -> B (muted) still gets "New Mention" / "A mentioned you in
   Mention test: @B lunch?"; C gets the normal chat push only. Tapping B's push opens the chat.
8. C reacts ❤️ and 😂 to A's message -> two chips; A sees them live. C removes 😂 -> it is gone
   for A too.
9. A deletes the chat message -> "Message deleted", no chips, and B's mention notification is
   gone.
10. In a direct "You & X" chat, typing "@" shows no suggestions.
11. Switch to 日本語 -> the notification and push read "新しいメンション" with the Japanese
    sentence.

## Fixtures
`shared/fixtures/mentions.json` (native only): `mentionQuery(text)`, `insertMention(text, name)`,
`resolveMentions(text, picked)`, `mentionRanges(body, mentioned)` (UTF-16 offsets), and
`matchesMention(query, fullName, username)`.

## Open questions
- Show who reacted (long-press a chip for names)?
- Free emoji picker beyond the six?
- Notify the author when someone reacts?
- Mentions in direct chats are off; `@everyone`?

## Parity checklist
- [ ] Backend: migration + `schema.sql` + SQL test (local), applied to live
- [ ] iOS implemented, unit tests pass, acceptance flow passes on simulator
- [ ] Android implemented, unit tests pass, acceptance flow passes on emulator
- [ ] Screenshots of both attached to the PR
- [ ] Strings added to `shared/i18n/strings.json`
- [ ] Spec updated with anything learned
