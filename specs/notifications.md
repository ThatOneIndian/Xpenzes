# Notifications tab, realtime and push

Status: REVIEWED for the in-app part (rules 1-5, built). Native push (rule 6, "Native push" rules P1-P12)
being built 2026-12-10; credentials exist as edge-function secrets.
Legacy reference: `app/(app)/(tabs)/notifications.tsx`, `app/(app)/(tabs)/_layout.tsx`,
`utils/push.ts`

## Behavior
1. The tab shows three kinds of items:
   - pending friend requests (`friends` where I'm `friend_id`, status `pending`),
   - pending group invites (`group_members` where I'm the user, status `pending`),
   - my `notifications` rows, newest first.
2. Friend request: accept (see `friends.md` rule 3) or decline (delete the row).
3. Group invite: accept (status → `accepted`) or decline (delete the row).
4. Notification rows can be dismissed (deleted, optimistically). Loading the list marks all
   of my unread rows read and clears the badge (verified in legacy). Titles follow legacy:
   "New Expense", "Payment Received" (settlement), "Payment Reminder", otherwise "Update".
   When a row has a known `kind`, the title and text are chosen and rendered by kind + params in
   the reader's language (`localization.md` rules 10-11); old rows show `message`.
5. Tab badge = unread count, kept live with a realtime subscription on my `notifications`
   rows (legacy channel `notifications-<userId>`). While the Notifications tab is showing, a new
   row reloads the list instead (so it appears, and rule 4 marks it read). iOS: the `.badge` goes on
   the `Tab`, not its content, or it is silently ignored (fixed 2026-11-28).
6. **Push**: see "Native push" below. Tapping a push opens the Notifications tab (or the chat
   for a chat push, or the expense for a comment push, P13). Push text is localized in the recipient's saved language
   (`localization.md` rule 15). The iOS Simulator on an Apple-silicon Mac gets real APNs sandbox
   pushes (verified 2026-12-10); the Android emulator needs a Google Play system image for FCM
   (verified 2026-12-10 on Pixel_6a, API 36). A force-stopped Android app gets no FCM messages until
   it is opened again; that is Android behavior, not a bug.
7. **Clear all** (Beta 8): while there is at least one notification row, the "Recent activity" header
   shows a "Clear all" button. It asks first ("Clear all notifications?" / "This can't be undone. Friend
   requests and group invites stay." / "Clear all", "Cancel"), then deletes all my `notifications`
   rows up to the newest one shown when the button was tapped, including older ones beyond the 100 the list loads. A row
   that arrives after that tap stays. Friend requests and group invites are never touched. Rows disappear at once and
   the empty state shows; if the delete fails they come back with the error at the top. No undo.
   On iOS 26 the system shows no "Cancel" button; tapping outside the dialog cancels.
   No backend change: `delete ... where user_id = me and id <= <newest id>` under the existing
   delete policy.

## Native push
Credentials (2026-12-10): APNs token key (team 3N3U6U7U32, environments Sandbox & Production) and the
Firebase project `xpenzes-b1325` (apps `com.hoshizora.xpenzes` and `.dev`). They live only as
Supabase edge-function secrets `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_PRIVATE_KEY`,
`FCM_SERVICE_ACCOUNT`, never in git. iOS sends straight to APNs (no Firebase SDK on iOS); Android
uses FCM HTTP v1.

**Clients**
- P1. Ask for notification permission once, after full sign-in (signed in, profile complete), not
  on the sign-in screen. Android 13+ asks for `POST_NOTIFICATIONS`; Android 12 and lower need no
  prompt. If the user declines, don't ask again; the app works as before (in-app list + badge).
- P2. When permission is granted, register for remote notifications and save the token with
  `register_push_token(p_token, p_platform, p_apns_env)`: iOS sends the APNs device token as
  lowercase hex, `p_platform = 'ios'`, `p_apns_env = 'sandbox'` for Debug builds run from Xcode
  and `'production'` for Release (TestFlight / App Store) builds. Android sends the FCM
  registration token, `p_platform = 'android'`, `p_apns_env = null`. Save again on every launch
  with a session and whenever the OS gives a new token (the server keeps one row per token).
- P3. On sign-out, call `unregister_push_token(p_token)` **before** ending the session, then
  forget the token locally. Signing in as someone else re-registers the same token for the new
  user (the row moves to them).
- P4. Foreground: show the banner (iOS `willPresent` returns banner + sound + list; Android shows
  the notification while the app is open). The in-app list still updates through realtime.
- P5. Tap: the payload's `data.type` decides where the app goes. `chat_message` opens that
  group's chat (`data.group_id`), and so does `chat_mention` ([reactions-mentions](reactions-mentions.md)
  M8); `comment` opens the commented expense (P13); anything else opens
  the Notifications tab. A cold start from a tap goes to the same place after sign-in restores.
- P13. **Comment tap -> expense** (Beta 6). A comment push (`data.type = 'comment'`) with a
  numeric `notification_id` and a valid `group_id` opens that expense: Groups tab, the group's
  detail screen, then the expense sheet (where its comments are). The push carries no expense id,
  so the app reads its own notification row first (RLS: own rows only, no backend change):
  `from("notifications").select("kind, params").eq("id", <notification_id>)`. The target is
  `params.group_id` (uuid) + `params.expense_id` (number), only when `kind` is `comment` or
  `comment_mention` (a mention in a comment, reactions-mentions M6, also `type 'comment'`) and both
  are valid. Fallbacks:
  - The row is gone (comment or expense deleted, which cascades to the row; or dismissed), it has
    no usable target, or the read fails (offline) -> Notifications tab, as before.
  - The group opens but the expense isn't in its list (deleted in the meantime), or the group
    can't be loaded -> stay on the group screen (its normal error state), no sheet.
  - The group or that expense sheet is already showing -> no duplicate screens: the group screen
    stays and the sheet opens (or stays) on that expense.
  - A malformed comment push (bad `notification_id` or `group_id`) -> Notifications.
  The same applies in the app: tapping a comment or comment-mention row in the Notifications list
  (one whose `kind` is `comment` or `comment_mention` and whose params have a valid `group_id` + `expense_id`) opens that expense
  the same way, using the row's own params (no extra read). Other rows still do nothing on tap.
  Tapping does not dismiss the row.
- P6. Android posts into the channel `default` ("Notifications"); Xpenzes creates it on start.

**Server**
- P7. `push_tokens (token, user_id, platform, apns_env, updated_at)`: `platform` is `ios`,
  `android` or `expo` (old installs, default for existing rows); `apns_env` is `sandbox` or
  `production` for `ios` and null otherwise. Token shapes are checked by constraints: iOS 64-200 hex
  chars, Android 20-4096 chars of `[A-Za-z0-9:_-]`, Expo `ExponentPushToken[...]`. RLS: own rows
  only. `register_push_token` (signed in only) upserts by token and moves it to the caller;
  `unregister_push_token` deletes the caller's own row for that token (no error when absent).
- P8. Notification push: the `notifications` AFTER INSERT trigger renders title + body once in the
  recipient's locale (as before) and sends Expo tokens to Expo (unchanged) and native tokens to the
  edge function `send-push` through `pg_net`. A push problem never blocks the insert.
- P9. Chat push: a `pg_cron` job every minute calls `flush_group_chat_pushes()`. It takes queue rows
  last updated at least 10 seconds ago (so a burst collapses), deletes each row, drops rows last
  updated more than 1 hour ago unsent (stale), and sends the rest only
  if the recipient is still an accepted member, hasn't muted the chat, doesn't have it open
  (`chat_open_until`), and isn't a deleted account (`group-chat.md` rule 15). Text, in the
  recipient's language: normal group: title = group name (with ` (<count>)` when count > 1),
  body = `<sender first name>: <preview>`; direct chat: title = sender first name, body = preview.
- P10. `send-push` (edge function, `verify_jwt` off) accepts only POSTs carrying the shared secret
  header `x-push-secret` (vault secret `push_webhook_secret` on the database side, function secret
  `PUSH_WEBHOOK_SECRET`); anything else gets 401 and sends nothing. Body:
  `{"messages": [{"token", "platform", "apns_env", "title", "body", "data", "thread_id"}]}`, at most
  500 messages.
- P11. APNs: ES256 JWT from the .p8, byte-identical in every edge isolate for 40 minutes (`iat` is
  the start of the window, deterministic signature), because Apple answers 429
  `TooManyProviderTokenUpdates` when the token changes more than once per 20 minutes (fixed
  2026-12-11: each cold isolate signed its own and pushes were dropped). `api.push.apple.com` for
  `production`, `api.sandbox.push.apple.com` for `sandbox`, topic `com.hoshizora.xpenzes.app`,
  `apns-push-type: alert`, priority 10, `aps.alert {title, body}`, `sound: default`, `thread-id`,
  custom keys from `data`. FCM: OAuth token from the service account (reused until it expires),
  `messages:send` with `notification {title, body}`, `data` (all values strings),
  `android.priority: high`, channel `default`, `tag` = thread id.
- P12. Dead tokens are deleted: APNs 410, or 400 `BadDeviceToken` / `DeviceTokenNotForTopic`;
  FCM 404 `UNREGISTERED`, or 400 `INVALID_ARGUMENT` about the token. Other errors are logged and
  dropped (no retry queue); the in-app notification is the record.
- Payload `data` for every push: `type` (`expense`, `settlement`, `reminder`, `comment`, ... or
  `chat_message`), `kind` (may be empty), `notification_id` (empty for chat), `group_id` (may be
  empty). All strings.

## Accessibility IDs
`notifications_list`, `friend_request_accept_<id>`, `friend_request_decline_<id>`,
`group_invite_accept_<id>`, `group_invite_decline_<id>`, `notification_row_<id>`,
`notification_dismiss_<id>`, `notifications_clear_all_button`, `notifications_clear_all_confirm`,
`tab_notifications`

## Acceptance flow
1. B adds an expense involving A → A's badge increments without refreshing; the row reads
   `<B> added "<desc>" — your share is <amount> <CUR>`.
2. A opens the tab → badge clears.
3. Real devices (push needs a physical iPhone and an Android phone):
   - A signs in and allows notifications -> one `push_tokens` row for A with the right platform
     (iOS: `apns_env = sandbox` from Xcode, `production` from TestFlight).
   - B adds an expense with A's share -> A's phone shows "New Expense" / `<B> added "<desc>" -- your
     share is <amount>` in A's app language, app closed or in the background. Tap -> Notifications.
   - Same with the app open: the banner shows and the list updates.
   - B settles up / reminds / comments -> A gets each push, localized.
   - B comments on an expense -> A taps the push (app closed, in the background, and open on
     another tab) -> A lands on that group with the expense sheet open and B's comment in it.
     B deletes the comment before A taps -> A lands on Notifications.
   - In the app, A taps the "New Comment" row -> same expense sheet.
   - B sends 3 chat messages within 10 s in a normal group -> about a minute later A gets one push,
     title `<group> (3)`, body `<B>: <last message>`; tap -> that chat. A has the chat open -> no push.
     A muted the chat -> no push.
   - A signs out -> A's token row is gone; B's next expense pushes nothing to A's phone.
   - A uninstalls the app -> after the next push to that token, its row is deleted (P12).
4. Clear all: A has several notifications and one pending friend request. "Clear all" -> "Cancel"
   changes nothing. "Clear all" -> confirm: the rows go, "No recent activity." shows, the button is
   gone, the friend request is still there. Pull to refresh and reopen the app: still empty. B adds an
   expense: its row and the button appear. In airplane mode: confirm -> the rows come back with an error.

## Parity checklist
- [ ] Backend push migration + edge function (`send-push`) + SQL test
- [x] iOS in-app list, accept/decline/dismiss, mark read, live badge
- [x] Android the same; tab checked on the emulator (`android/screenshots/notifications-empty.png`)
- [x] iOS: permission, token save/unregister, foreground banner, tap routing (P1-P5); real APNs
  sandbox pushes on the simulator, chat flush end to end (`ios/screenshots/push-*.png`, 2026-12-10)
- [x] Android: the same + channel (P1-P6); real FCM pushes on the emulator in foreground,
  background and after a process kill, chat tap routing, token removed on sign-out
  (`android/screenshots/push-*.png`, 2026-12-10)
- [ ] Acceptance flow 3 on real devices
- [ ] Acceptance flow 1-2 with two real accounts
- [x] iOS: comment push / comment row opens the expense (P13), unit tests
- [x] Android: the same (P13), unit tests
- [ ] P13 on real devices (acceptance flow 3, comment steps)
- [x] iOS: Clear all (rule 7), acceptance flow 4 walked 2026-12-28 (simulator, local backend)
- [x] Android: Clear all (rule 7), acceptance flow 4 walked 2026-12-28 (emulator, local backend)
- [x] Spec updated
