# Xpenzes

> **Native migration in progress** (branch `native-migration`). The app is moving from Expo to
> two native codebases: `ios/` (SwiftUI) and `android/` (Jetpack Compose), on the same Supabase
> backend. Start with [`CLAUDE.md`](CLAUDE.md) and [`specs/README.md`](specs/README.md).
> The Expo app below now lives in `legacy-expo/` (last Expo-only commit: tag `expo-final`).

A React Native mobile app for tracking shared expenses, managing groups, and splitting bills. Built with Expo, TypeScript, and Supabase.

## Features

* **Authentication & Profiles**
  * Google OAuth via Supabase with deep linking.
  * Protected routing that redirects based on auth and profile state.
  * Session tokens stored in the device keychain/keystore (`expo-secure-store`).
* **Friends**
  * Search users by username and send friend requests.
  * Add a one-on-one expense with any friend, no group needed.
* **Groups & Expenses**
  * Create groups and invite friends, or share an **invite link / QR code** anyone can use to join.
  * Split bills equally or by custom amounts, with optional tax. Shares always add up to the exact total, with leftover cents assigned deterministically.
  * **Edit or delete** any expense (payer or group owner). Saves and deletes are all-or-nothing.
  * **Categories** (food, groceries, travel, rent…), auto-picked from the description or receipt.
  * **Recurring expenses**: repeat weekly or monthly; stop anytime from the group page.
  * **Multi-currency**: USD, EUR, GBP, and JPY. Each expense stores the exchange rate from when it was added, so balances stay consistent over time.
  * **Receipt scanning**: snap or pick a receipt photo, then assign line items to members. The photo is saved with the expense.
  * **Search, filter by category, and export to CSV.**
  * Draft autosave, so a half-entered expense survives leaving the screen.
* **Balances & Settling Up**: balances shown in your **home currency**, a "Settle Up" flow, and a **Remind** button for people who owe you.
* **Home dashboard**: what you owe and are owed, plus this month's spending by category.
* **Notifications**: push notifications for new expenses, reminders and settlements; live updates without pull-to-refresh.

## Tech Stack

* **Framework**: React Native 0.86 with [Expo SDK 57](https://expo.dev/) and a development build (`expo-dev-client`)
* **Routing**: Expo Router (file-based, under `legacy-expo/app/`)
* **Backend**: [Supabase](https://supabase.com/): PostgreSQL, Auth, RLS, Realtime, Storage, pg_cron, pg_net
* **Push**: `expo-notifications` via Expo's push service
* **State**: [Zustand](https://github.com/pmndrs/zustand)
* **Testing**: Jest (`jest-expo`)
* **Receipt scanning**: on-device OCR with Google ML Kit (`@react-native-ml-kit/text-recognition`). Photos are read on the phone and never sent to an OCR service.
* **External services**: [open.er-api.com](https://www.exchangerate-api.com/docs/free) for live exchange rates

## Project Structure

```
legacy-expo/
├── app/                 # Screens (Expo Router)
│   ├── (auth)/          # Sign-in and account creation
│   └── (app)/           # Tabs, groups, expenses, friends, profile
├── components/          # Shared UI (Google sign-in, receipt scanner, starfield)
└── utils/               # Supabase client, auth store, balances, split math, receipt OCR + parser
```

## Getting Started

All commands run from the `legacy-expo/` folder.

1. **Install dependencies**
   ```bash
   cd legacy-expo
   npm install
   ```

2. **Add environment variables** in `legacy-expo/.env.local`:
   ```env
   EXPO_PUBLIC_SUPABASE_URL=your_supabase_url_here
   EXPO_PUBLIC_SUPABASE_KEY=your_supabase_anon_key_here
   ```

3. **Set up Supabase** (see [Backend Setup](#backend-setup) below).

4. **Run the app.** It uses native modules (camera, secure storage), so it needs a development build, not Expo Go:
   ```bash
   npx expo run:ios       # or: npx expo run:android
   ```
   Or build one in the cloud with `eas build --profile development`, install it, then run `npx expo start --dev-client`.
   *(If a physical device can't reach your dev server, try `npx expo start --dev-client --tunnel`.)*

## Backend Setup

The app expects these tables in your Supabase project, with RLS enabled:
`profiles`, `groups`, `group_members`, `expenses`, `expense_splits`, `notifications`.

1. **Run the SQL setup.** Open Supabase → SQL Editor, paste in `legacy-expo/supabase/migrations/20261025000000_app_features.sql`, and click Run. It only adds things (columns, tables, functions, a `receipts` storage bucket, realtime, and a daily job for recurring expenses) and is safe to run again.

2. **Configure Google sign-in**: enable the Google provider under Auth → Providers, and add `hoshizora-xpenzes://auth/callback` to Auth → URL Configuration → Redirect URLs.

3. **Push notifications** only work on real devices (not simulators) and need credentials:
   * **iOS**: run `eas credentials` and let EAS create a push key (needs an Apple Developer account).
   * **Android**: add Firebase Cloud Messaging: put `google-services.json` in `legacy-expo/`, set `"android.googleServicesFile": "./google-services.json"` in `app.json`, and upload the FCM key with `eas credentials`.

## Testing

```bash
cd legacy-expo
npm test
```

Tests cover split math, receipt parsing, CSV export, categories, currency formatting and invite links in `legacy-expo/utils/__tests__/`.

## Building & Releasing

EAS profiles are defined in `legacy-expo/eas.json`:

| Profile       | Use                                 |
| ------------- | ----------------------------------- |
| `development` | Dev client for local development    |
| `preview`     | Internal test builds                |
| `production`  | Store builds (auto-incrementing)    |

```bash
eas build --profile production --platform all
eas update --channel production   # over-the-air JS updates
```

## License

[GPL-3.0](LICENSE)
