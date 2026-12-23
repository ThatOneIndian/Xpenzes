# Appearance (light and dark mode)

Status: REVIEWED (approved for Beta 7 by the owner, 2026-12-22)
Legacy reference: none (the Expo app was dark only)

## Purpose
Show the whole app in light or dark, following the phone unless the user picks one in Settings.

## Behavior
1. **Picker.** Settings › Preferences has an "Appearance" row (`appearance_picker`) under Language,
   showing the current choice. Tapping it opens a menu: "System default", "Light", "Dark".
2. **System default** is what everyone starts with, including people updating from a dark-only
   version. The app follows the phone's light / dark setting, and changes with it while open.
3. The choice is per device, not per account. It survives signing out and restarting the app. A
   stored value the app doesn't know counts as System default.
4. **Applies immediately**, without a restart, to every screen, sheet, dialog, menu, the keyboard
   and the system bars (dark icons on light, light icons on dark). The user stays on Settings.
   Android recreates the activity to do it; what the user was typing on other screens is handled
   the same way as a language change.
5. **Launch screen** follows the appearance too. When the user's choice differs from the phone's
   setting, the launch screen may still show the phone's: always on iOS, and on Android 11 and
   older. The OS draws it before the app runs.
6. **Dark looks exactly as it did** before light mode existed.
7. These don't change with the appearance: the logo, the invite QR code (always black on a white
   card, so it scans), receipt photos, and white text on the `danger` delete-account button.
   The chat unread badge keeps each platform's look: `background` on `accent` on iOS, white on
   `danger` on Android.
   The Sign in with Apple button is white on dark and black on light, per Apple's guidelines.

## Colors
`shared/design/tokens.json`: `color` / `categoryColor` are dark, `colorLight` / `categoryColorLight`
are light, with the same names in both. Both apps mirror it (`Theme.swift`, `Theme.kt`).
- Screens use the named colors, never a fixed one. That is all a new screen needs for both modes.
- On iOS, system styles are too pale in light (`role: .destructive`, `Section("…")` headers and
  footers, `LabeledContent` values): color their labels with `danger` or `textMuted`. Alerts, menus
  and confirmation dialogs drawn by the OS keep the system's colors.
- `background` doubles as the text color on `accent` and category fills (buttons, chips), in both.
- In light, every color used for text has a contrast of at least 4.5:1 (WCAG AA) on `background`,
  on `surface`, and on its own tint (up to 18% for `accent`, 15% for `warning`, 12% for categories,
  10% for `danger` and `success`). Unit tests check this. Placeholders and disabled buttons are exempt.
  Text on an unsent chat message also has 4.5:1 in light (iOS fades that bubble less than in dark).

## Data
None. iOS: `UserDefaults` key `appearance`. Android: preferences file `appearance`, key `choice`,
plus the system's per-app night mode on Android 12+. Values: `system`, `light`, `dark`.

## Accessibility IDs
`appearance_picker` — the row in Settings. The menu items are found by their label, like
`home_currency_picker`.

## Acceptance flow
1. Phone in dark, fresh install → the app is dark. Switch the phone to light → the app turns light.
2. Settings › Appearance shows "System default". Pick Dark → the app turns dark at once, still on
   Settings, and the row says "Dark". The phone stays light.
3. Close and reopen the app → still dark.
4. Pick Light, then set the phone to dark → the app stays light, with readable status bar icons.
5. In light, visit Sign in, Home, Groups, a group (expense detail, settle up, summary, activity,
   invite QR), Add expense, chat, Notifications, Friends and Settings, and open a dialog, a menu and
   a sheet → no white-on-white or dark-on-dark text, no leftover dark panels.
6. Pick System default → the app matches the phone again.

## Fixtures
None (no shared logic). Unit tests compare each theme with `shared/design/tokens.json`.

## Parity checklist
- [x] iOS implemented, unit tests pass, acceptance flow passes on simulator
- [x] Android implemented, unit tests pass, acceptance flow passes on emulator
- [ ] Screenshots of both attached to the PR
- [x] Spec updated with anything learned
