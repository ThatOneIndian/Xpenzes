# Notifications tab, realtime and push

Status: DRAFT
Legacy reference: `app/(app)/(tabs)/notifications.tsx`, `app/(app)/(tabs)/_layout.tsx`,
`utils/push.ts`

## Behavior
1. The tab shows three kinds of items:
   - pending friend requests (`friends` where I'm `friend_id`, status `pending`),
   - pending group invites (`group_members` where I'm the user, status `pending`),
   - my `notifications` rows, newest first.
2. Friend request: accept (see `friends.md` rule 3) or decline (delete the row).
3. Group invite: accept (status → `accepted`) or decline (delete the row).
4. Notification rows can be dismissed (deleted). Opening the tab marks them read. Verify
   the exact read behavior in the legacy file.
5. Tab badge = unread count, kept live with a realtime subscription on my `notifications`
   rows (legacy channel `notifications-<userId>`).
6. **Push**: ask permission once after full sign-in; save the device token with
   `register_push_token`; delete it on sign-out. Tapping a push opens the Notifications tab.
   Show banners while the app is in the foreground. Simulators/emulators can't receive push.

## Backend work required (native push)
The current trigger sends only through Expo's push service. Before this slice:
1. Migration: add `platform text` (`'ios' | 'android' | 'expo'`) to `push_tokens`, default
   `'expo'` for existing rows; `register_push_token` takes the platform.
2. Edge function `send-push` that sends to APNs (token-based .p8 auth) and FCM (HTTP v1),
   called from the `notifications` insert trigger via `pg_net`. Keep the Expo path for
   `platform = 'expo'` until old installs are gone.
3. Store APNs/FCM credentials as edge-function secrets, never in git.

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
- [ ] Backend push migration + edge function
- [ ] iOS  - [ ] Android  - [ ] Screenshots  - [ ] Spec updated
