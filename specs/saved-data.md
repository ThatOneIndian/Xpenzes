# Open with saved data

Status: REVIEWED (feature chosen by the owner 2026-12-26, Beta 8; details below are Claude's choices)
Legacy reference: none

## Purpose
The app opens with the last data already showing while fresh data loads, instead of a spinner.

## Screens & states
**Home** and the **Groups** list. Every other screen loads as before.
- **Saved data showing, fresh data loading:** the normal screen with the saved data, and a small spinner in
  the top bar. No full-screen spinner, and nothing moves when the spinner goes away.
- **Fresh data arrived:** it replaces the saved data; the spinner goes away.
- **The load failed (offline, server error):** the saved data stays, with one line above it:
  "Couldn't update. Last updated <time>." Pull to refresh tries again.
- **Nothing saved:** as before (spinner, then the screen or the error with Try again).

## Behavior
1. After each successful load, Home and Groups save what they loaded on the phone, with the time.
2. When one of them opens with nothing loaded yet, it shows its saved data at once and loads fresh data
   behind it. The screen must not wait for anything on the network first, including the sign-in token
   (auth rule 1.1). No loading screen comes before it.
3. Saved data is shown in the remembered home currency and rates (`balances.md` rule 7), never USD first.
   Totals are calculated when shown, so "this month" is always the current month.
4. **Only real answers are saved.** A failed load, or one made without a signed-in session (the server
   answers those with empty lists), changes nothing: not the saved data, not the screen.
5. **One account.** Saved data belongs to the account that loaded it and is never shown to another.
   Signing out, deleting the account or losing the session deletes it. A load still running at sign-out
   can't bring it back.
6. **The balance widget** takes its totals from fresh data only. Saved data would give old totals a new
   "Updated" time (`balance-widget.md` rule 3.1).
7. The "Last updated" time follows `balance-widget.md` rule 6: the time today, otherwise the date.
8. Data that can't be read (older format, damaged file) counts as nothing saved.
9. Names made by the app ("You & Alex") are saved as shown, so after a language change they are in the old
   language until the fresh data arrives.
10. Back online after an offline start: Android loads both screens again when the session is refreshed;
    on both apps, showing the tab again or pulling down does too.

## Data
No backend change. One JSON file per screen in the app's private storage, left out of backups. Money is
stored as text, never as a number.
- iOS: `Application Support/SavedScreens/` (protected until the first unlock).
- Android: `noBackupFilesDir/saved_screens/`.

## Accessibility IDs
`saved_data_updating` (the small spinner), `saved_data_notice` (the "Couldn't update" line)

## Acceptance flow
1. Sign in, let Home and Groups load. Close the app fully, reopen → Home shows the same totals at once with
   the small spinner, then the spinner goes away. Groups the same.
2. While the app is closed, someone else adds an expense. Reopen → the old totals, then the new ones.
3. Close the app, turn on airplane mode, reopen → Home with the saved totals and "Couldn't update. Last
   updated <time>." Same in Groups.
4. Turn airplane mode off, pull to refresh → the line goes away.
5. Home currency JPY: reopen → amounts are in ¥ from the start.
6. Sign out, sign in as someone else → a spinner first, never the previous account's data.
   The same when signing out in airplane mode (then online again to sign in).
7. Leave the app closed for over an hour (the sign-in token expires), reopen → same as step 1.

## Notes from the build
- Both Supabase clients send requests without a user when the token can't be refreshed (rule 4). Android waits
  or fails in `core/SessionGate.kt`; iOS checks `Backend.requireSession()` before loading.
- iOS: SwiftUI cancels a pull-to-refresh task when the screen redraws, so the reload runs in its own `Task`.
- Android's client retries failed reads, so "Couldn't update" takes about 7 seconds to appear.

## Fixtures
None: no new calculations.

## Parity checklist
- [x] iOS implemented, unit tests pass, acceptance flow passes on simulator (2026-12-28; offline = local backend stopped, token expiry with a 90 s token)
- [x] Android implemented, unit tests pass, acceptance flow passes on emulator (2026-12-28)
- [ ] Screenshots of both attached to the PR (saved on the owner's Mac: test-reports/20261228-1714-saved-data/, test-reports/20261228-1840-saved-data-retest/)
- [x] Spec updated with anything learned
