# Invite links (https)

Status: REVIEWED (decided 2026-11-28)
Legacy reference: `utils/invite.ts` (the old app only had `hoshizora-xpenzes://join/<code>`)

## Purpose
Group invite links and QR codes work for everyone, not only people who already have the app.
The link is a normal web address. It opens the app when it's installed, and otherwise a page on
hoshizora.app that explains how to get the beta and then open the invite.

## Link format
- Shared link and QR: `https://hoshizora.app/xpenzes/join/<invite_code>`. It sits under
  `/xpenzes/` because hoshizora.app hosts more than one app.
- Still accepted when opened: `hoshizora-xpenzes://join/<invite_code>`, which earlier builds
  shared and the web page's **Open in Xpenzes** button uses.
- The code is still "the alphanumeric segment after `/join/` in any URL" (`groups.md` rule 5).

## Behavior
1. Group detail (`group-detail.md` sub-slice 6) shows, copies and QR-encodes the https link.
   Resetting the link works as before: the old code stops working whichever form it's in.
2. **App installed:** opening the https link (tap in Messages, Mail, Notes, a chat app, or scan
   the QR with the camera) opens the app straight to Join, the same as the custom-scheme link
   today. Signed out, the code is remembered for after sign-in (`auth.md` rule 7).
   - iOS: Universal Links (`applinks:hoshizora.app`, file
     `https://hoshizora.app/.well-known/apple-app-site-association`, path `/xpenzes/join/*`).
   - Android: verified App Links (`autoVerify`, file
     `https://hoshizora.app/.well-known/assetlinks.json`, path prefix `/xpenzes/join/`).
3. **App not installed, or the OS opened the browser anyway** (the link was typed or pasted
   into the address bar, or opened inside an in-app browser): `hoshizora.app/xpenzes/join/<code>`
   shows a page that:
   - says "You've been invited to a group on Xpenzes". It does not show the group name: the page
     has no sign-in and reads nothing from the database;
   - has **Open in Xpenzes** (`hoshizora-xpenzes://join/<code>`) for people who have the app;
   - shows how to get the beta: TestFlight on iPhone; on Android, the Google Group, opt in as a
     tester, then install from Play. A phone sees its own platform's steps; a computer sees both
     and "Open this link on your phone";
   - says "After installing, come back to this page and tap Open in Xpenzes." Nothing carries the
     invite through the install.
   - A missing or malformed code shows "This invite link looks incomplete. Ask for a new one."
     with no Open button.
4. No backend change: `join_group_by_invite` and invite codes are unchanged.
5. The verification files must be served over https from hoshizora.app with no redirect, as
   `application/json`.
   - Android's file lists the Play app-signing key (what Play installs). It also lists the upload
     key and the debug key with the `.dev` package, so local builds verify too.
   - iOS lists `3N3U6U7U32.com.hoshizora.xpenzes.app`.

## Data
None (no tables or RPCs change). The website lives in the `HoshiZora-Web` repo (Cloudflare Pages):
`.well-known/apple-app-site-association`, `.well-known/assetlinks.json`, `_headers`,
`_redirects` (rewrites `/xpenzes/join/*` to the join page), `public/xpenzes/join.html`.

## Accessibility IDs
No new ones. `invite_link_text` now shows the https link.

## Acceptance flow
1. Open a group's invite sheet → `invite_link_text` shows `https://hoshizora.app/xpenzes/join/<code>`;
   copy puts the same text on the clipboard; the QR decodes to it.
2. App installed, signed in: open the https link (iOS simulator `xcrun simctl openurl booted <link>`,
   Android `adb shell am start -a android.intent.action.VIEW -d <link>`) → the app opens on Join
   and joins the group.
3. Same, signed out → sign in → Join opens once.
4. The old `hoshizora-xpenzes://join/<code>` link still opens Join.
5. Open the https link in a desktop browser → the join page shows both platforms' beta steps and
   Open in Xpenzes. `https://hoshizora.app/xpenzes/join/` (no code) shows the incomplete-link text.
6. `curl -sI https://hoshizora.app/.well-known/apple-app-site-association` and
   `.../assetlinks.json` → 200, `application/json`, no redirect. On Android,
   `adb shell pm get-app-links com.hoshizora.xpenzes` reports `hoshizora.app: verified` after
   installing from Play.

## Fixtures
`shared/fixtures/invite.json`:
- `buildShareUrl` is the https link both apps share.
- `buildInviteUrl` is the app-scheme link (kept for the legacy tests and the web page's Open
  button).
- `parseInviteCode` covers both forms.

## Parity checklist
- [x] iOS: share link + associated domain; unit tests pass; flows 1, 3, 4 on the simulator (2026-11-28).
      The simulator still opened https links in Safari (cached site file); recheck flow 2 on TestFlight.
- [x] Android: share link + App Links filter; unit tests pass; flows 1-4 on the emulator, and
      `pm get-app-links` reports `hoshizora.app: verified` (2026-11-28)
- [x] Website: join page + verification files live (HoshiZora-Web #3, #4); flows 5-6. Google's Digital
      Asset Links API lists both Play and upload keys
- [x] Play app-signing key fingerprint added to `assetlinks.json` (read from the Play-signed APK)
- [x] Apple: Associated Domains enabled on the App ID and the "Xpenzes App Store" profile regenerated
