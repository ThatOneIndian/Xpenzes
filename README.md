# Xpenzes

A shared-expense app for tracking group spending, splitting bills and settling up, across
currencies. It has two native clients on one Supabase backend:

- **iOS**: Swift + SwiftUI (`ios/`)
- **Android**: Kotlin + Jetpack Compose (`android/`)

The original Expo / React Native app is kept read-only in `legacy-expo/` as a reference
(tag `expo-final` is the last Expo-only commit).

## Features

* **Accounts**: email and password sign-in, Google sign-in (native on both platforms), and password reset.
  Sign in with Apple is coming on iOS. Account deletion is in Settings.
* **Friends**: search by username, send friend requests, and add a one-on-one expense without a group.
* **Groups**: create groups, invite friends, or share an **invite link / QR code**.
* **Expenses**:
  * Split equally or by custom amounts, with optional tax.
  * Shares always add up to the exact total. Leftover cents are assigned deterministically.
  * Edit or delete an expense (payer or group owner). Saves go through all-or-nothing database functions.
  * **Categories**, auto-picked from the description or receipt.
  * **Recurring expenses**, weekly or monthly.
  * **Receipt scanning** on the device: assign line items to members, and the photo is saved with the expense.
  * Search, filter by category, and **CSV export**.
  * Drafts autosave.
* **Multi-currency** (USD, EUR, GBP, JPY):
  * Each expense saves its exchange rate, and debts and past spending always convert at that saved rate.
  * For foreign purchases, enter **what your card was actually charged**. The app saves the real rate your card used.
* **Balances and settling up**: balances in your **home currency**, a "Settle Up" flow, and **Remind** for people who owe you.
* **Home dashboard**: what you owe and are owed, plus this month's spending by category.
* **Notifications**: an in-app feed with live updates. Native push notifications are in progress.

## Repository layout

```
ios/               SwiftUI app (Xcode project, unit + UI tests)
android/           Jetpack Compose app (Gradle, JUnit tests)
supabase/          Schema snapshot, migrations (with RLS), SQL tests, edge functions
specs/             One markdown spec per feature — the source of truth for behavior
shared/fixtures/   JSON golden tests that both apps' logic must pass
shared/design/     Design tokens (colors, fonts, radii)
legacy-expo/       The old Expo app (read-only reference)
```

How work is done here (spec first, backend first, then iOS, then Android) is described in
[`CLAUDE.md`](CLAUDE.md). The feature list and status are in [`specs/README.md`](specs/README.md).

## Getting started

Both apps read the Supabase URL and publishable key from a git-ignored file. **Never commit secrets.**

### iOS

Requires Xcode 26+. Runs on iOS 18 and later.

```bash
cd ios
cp Secrets.example.xcconfig Secrets.xcconfig   # fill in SUPABASE_URL / SUPABASE_PUBLISHABLE_KEY
open Xpenzes.xcodeproj
```

Run the `Xpenzes` scheme. From the command line, tests run with:

```bash
xcodebuild test -project Xpenzes.xcodeproj -scheme Xpenzes \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

More commands, conventions and release steps are in [`ios/CLAUDE.md`](ios/CLAUDE.md).

### Android

Requires JDK 17 and the Android SDK (compileSdk 37). Runs on Android 8.0 (API 26) and later.

```bash
cd android
cp local.properties.example local.properties   # fill in SUPABASE_URL / SUPABASE_PUBLISHABLE_KEY
./gradlew test assembleDebug
```

Debug builds install as **Xpenzes Dev** (`com.hoshizora.xpenzes.dev`), so they run alongside
the store app. Push notifications also need `android/app/google-services.json` from Firebase
(git-ignored). More in [`android/CLAUDE.md`](android/CLAUDE.md).

### Backend

The Supabase project's schema is in [`supabase/schema.sql`](supabase/schema.sql), and
every change is a migration in [`supabase/migrations/`](supabase/migrations/) with RLS. Expense
writes go through the RPCs `create_expense_with_splits`, `update_expense_with_splits` and
`delete_expense`, never direct inserts. See [`supabase/README.md`](supabase/README.md) for which
migrations are applied and for the SQL tests.

## Testing

| What | Command |
| --- | --- |
| iOS unit + UI tests | `xcodebuild test …` (see above) |
| Android unit tests + lint | `cd android && ./gradlew test lint` |
| Shared fixtures (legacy logic) | `cd legacy-expo && npm test` |

CI (`.github/workflows/`) runs all three on every pull request.

## Releasing

- **App identity**:
  - iOS bundle ID: `com.hoshizora.xpenzes.app`
  - Android `applicationId`: `com.hoshizora.xpenzes`
  - URL scheme: `hoshizora-xpenzes`
- **iOS**: Archive in Xcode and upload to App Store Connect. Steps are in [`ios/CLAUDE.md`](ios/CLAUDE.md#release-builds-app-store--testflight).
- **Android**:
  - Run `./gradlew bundleRelease`, signed with the Play upload key configured in `local.properties`. Then upload the `.aab` to Play Console.
  - `versionCode` must increase with every upload.

## License

[GPL-3.0](LICENSE)
