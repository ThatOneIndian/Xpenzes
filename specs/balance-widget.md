# Balance widget

Status: REVIEWED (feature approved by the owner 2026-12-22, Beta 7; details below are Claude's choices)
Legacy reference: none

## Purpose
A home screen widget that shows what you owe and are owed without opening the app.

## Screens & states
One widget. iOS: small (the two totals stacked) and medium (side by side). Android: one resizable
widget, 3×2 cells by default, totals side by side.
- **Balance:** "You are owed" + amount (green), "You owe" + amount (red), and "Updated <time>".
- **Nothing to show** (signed out, or the app hasn't loaded a balance on this phone yet):
  "Open Xpenzes to see your balance."

## Behavior
1. **Same numbers as Home.** The totals are `BalanceSummary` (`balances.md` rule 4: saved rates,
   netted by group, pending expenses excluded), in the home currency, formatted by `Money.format`.
   Two zeros show as zeros ("$0.00"), like Home.
2. **The app does the work; the widget only draws.** The app saves a snapshot on the phone (owed,
   owe, currency, time) and the widget shows the last one. The widget never signs in or calls the
   server itself: on iOS it is a separate process, and two processes refreshing one session can
   sign the user out.
3. **When the snapshot is updated:**
   1. Home shows freshly loaded totals (never saved ones, `saved-data.md` rule 6) that differ from the last ones it saved (including a home currency change).
   2. The app goes to the background while signed in (covers expenses added, edited or settled
      on other screens).
   3. In the background about once an hour while a widget is placed, when the system allows it.
      iOS decides the real time (background app refresh; it can be turned off in Settings). Android
      uses the widget's own hourly update, which also runs when the widget is added and after a restart.
4. **A failed update changes nothing.** Offline, server error or no profile row: the last snapshot
   stays, with its older "Updated" time. Never show zeros because a request failed.
5. **Sign-out clears it.** Signing out, deleting the account or losing the session removes the
   snapshot, and the widget shows the "Open Xpenzes" text at once. An update that was still loading
   when the user signed out is dropped, so the next user never sees the previous one's totals.
6. **"Updated" text:** the time if it was today ("Updated 3:45 PM"), otherwise the date
   ("Updated Dec 8"), in the app language.
7. **Language:** the app's language, including one picked in Settings → Language. It changes
   when the app's language changes.
8. **Tap** opens the app on Home (`hoshizora-xpenzes://home`). Signed out, it opens Sign in.
9. **Privacy:** iOS hides the amounts while the phone is locked (`privacySensitive`; Today View and
   StandBy can show widgets then). Android offers the widget for the home screen only.
10. **Look:** the app's light and dark colors (`appearance.md`). The widget follows the phone's
    light/dark setting, not the choice made in the app (the widget can't read it). iOS uses Outfit; Android widgets can't load
    bundled fonts, so the system font is used. Labels and amounts shrink to fit rather than being cut off, also when the
    Android widget is made narrower.

## Data
No backend change. Reads `get_pair_debts` and `profiles.home_currency`.
- iOS: JSON in the App Group `group.com.hoshizora.xpenzes.app` (extension
  `com.hoshizora.xpenzes.app.widget`). Amounts are stored as strings, never as numbers.
- Android: JSON in the private preferences file `balance_widget`, amounts as strings.

## Accessibility IDs
`widget_owed_total`, `widget_owe_total`, `widget_updated`, `widget_empty`
(Android: view ids in the widget layout.)

## Acceptance flow
1. Signed out, add the widget → "Open Xpenzes to see your balance." Tap → Sign in.
2. Sign in, Home loads → the widget shows the same two totals as Home and "Updated <now>".
3. Add an expense in a group so the totals change, go to the home screen without visiting Home →
   the widget shows the new totals within a few seconds.
4. Settings → home currency USD → JPY, go to the home screen → the amounts are in ¥, no decimals.
5. Settings → Language → 日本語 → the widget's text is Japanese.
6. Open the Groups tab, go to the home screen, tap the widget → the app opens on Home.
7. Airplane mode, open and close the app → the last totals stay.
8. Sign out → the widget shows "Open Xpenzes to see your balance."

## Fixtures
None new: the totals come from logic already covered by `balances.json` and `currency.json`.

## Before the first build with the widget (owner, Apple Developer portal)
The TestFlight archive fails until these exist (simulator builds and CI don't need them):
1. App Group `group.com.hoshizora.xpenzes.app`.
2. App ID `com.hoshizora.xpenzes.app.widget` with the App Groups capability and that group.
3. App Groups capability with that group on `com.hoshizora.xpenzes.app`; regenerate the profile
   **Xpenzes App Store**.
4. A new App Store profile for the widget's App ID named exactly **Xpenzes Widget App Store**.

## Parity checklist
- [x] iOS implemented, unit tests pass, acceptance flow passes on simulator (2026-12-23; step 7 with an unreachable server, the simulator has no airplane mode; the hourly background refresh, rule 3.3, needs a real phone)
- [x] Android implemented, unit tests pass, acceptance flow passes on emulator (2026-12-23; rule 3.3 checked with the system update after a reinstall, not by waiting an hour)
- [ ] Screenshots of both attached to the PR (saved on the owner's Mac: test-reports/2026-12-23-0544-balance-widget/)
- [x] Spec updated with anything learned (rule 10: labels shrink too)
