# Notifications tab, realtime and push

Status: REVIEWED for the in-app part (rules 1-5, built). Push (rule 6) is blocked on accounts; see below.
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
6. **Push**: ask permission once after full sign-in; save the device token with
   `register_push_token`; delete it on sign-out. Tapping a push opens the Notifications tab.
   Push text is localized in the recipient's saved language (`localization.md` rule 15).
   Show banners while the app is in the foreground. Simulators/emulators can't receive push.

## Backend work required (native push)
The current trigger sends only through Expo's push service. Before this slice:
1. Migration: add `platform text` (`'ios' | 'android' | 'expo'`) to `push_tokens`, default
   `'expo'` for existing rows; `register_push_token` takes the platform.
2. Edge function `send-push` that sends to APNs (token-based .p8 auth) and FCM (HTTP v1),
   called from the `notifications` insert trigger via `pg_net`. Keep the Expo path for
   `platform = 'expo'` until old installs are gone.
3. Store APNs/FCM credentials as edge-function secrets, never in git.

## Push: what's blocking it (2026-11-17)
- **iOS (APNs):** needs the Push Notifications capability on App ID `com.hoshizora.xpenzes.app`
  and an APNs .p8 key from team 3N3U6U7U32.
- **Android (FCM):** needs a Firebase project with the app `com.hoshizora.xpenzes` (and
  `.dev` for debug builds), its `google-services.json` (git-ignored), and a service account
  key for the HTTP v1 API stored as an edge-function secret.
- Until then the in-app list and live badge work; the server keeps sending Expo pushes to old
  installs. Build the "Backend work required" steps above once the credentials exist.

## Accessibility IDs
`notifications_list`, `friend_request_accept_<id>`, `friend_request_decline_<id>`,
`group_invite_accept_<id>`, `group_invite_decline_<id>`, `notification_row_<id>`,
`notification_dismiss_<id>`, `tab_notifications`

## Acceptance flow
1. B adds an expense involving A → A's badge increments without refreshing; the row reads
   `<B> added "<desc>" — your share is <amount> <CUR>`.
2. A opens the tab → badge clears.
3. On real devices: A receives a push; tapping it opens Notifications.

## Parity checklist
- [ ] Backend push migration + edge function (blocked: credentials)
- [x] iOS in-app list, accept/decline/dismiss, mark read, live badge
- [x] Android the same; tab checked on the emulator (`android/screenshots/notifications-empty.png`)
- [ ] Native push on devices (blocked: credentials)
- [ ] Acceptance flow 1-2 with two real accounts
- [x] Spec updated
