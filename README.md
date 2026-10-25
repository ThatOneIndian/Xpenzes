# Xpenzes

A React Native mobile app for tracking shared expenses, managing groups, and splitting bills. Built with Expo, TypeScript, and Supabase.

## Features

* **Authentication & Profiles**
  * Google OAuth via Supabase with deep linking.
  * Protected routing that redirects based on auth and profile state.
  * Session tokens stored in the device keychain/keystore (`expo-secure-store`).
* **Friends**
  * Search users by username and send friend requests.
  * Notification center to accept or decline requests.
* **Groups & Expenses**
  * Create groups, invite friends, and view a per-group activity ledger.
  * Split bills equally or by custom amounts, with optional tax. Shares always add up to the exact total, with leftover cents assigned deterministically.
  * **Multi-currency**: USD, EUR, GBP, and JPY. Each expense stores the exchange rate from when it was added, so balances stay consistent over time.
  * **Receipt scanning**: snap or pick a receipt photo, then assign line items to members. Tax and tip are spread proportionally or equally.
  * Draft autosave, so a half-entered expense survives leaving the screen.
* **Balances & Settling Up**: a "Group Balances" view with a "Settle Up" flow for recording payments between members.
* **Notifications**: alerts for friend requests, group invites, and settlements.

## Tech Stack

* **Framework**: React Native 0.86 with [Expo SDK 57](https://expo.dev/) and a development build (`expo-dev-client`)
* **Routing**: Expo Router (file-based, under `Src/app/`)
* **Backend**: [Supabase](https://supabase.com/): PostgreSQL, Auth, RLS, Edge Functions
* **State**: [Zustand](https://github.com/pmndrs/zustand)
* **Testing**: Jest (`jest-expo`)
* **External services**: [OCR.space](https://ocr.space/ocrapi) for receipt text (called from a Supabase Edge Function) and [open.er-api.com](https://www.exchangerate-api.com/docs/free) for live exchange rates

## Project Structure

```
Src/
├── app/                 # Screens (Expo Router)
│   ├── (auth)/          # Sign-in and account creation
│   └── (app)/           # Tabs, groups, expenses, friends, profile
├── components/          # Shared UI (Google sign-in, receipt scanner, starfield)
├── utils/               # Supabase client, auth store, split math, receipt parser
└── supabase/
    ├── migrations/      # SQL to apply to your Supabase project
    └── functions/       # Edge Functions (scan-receipt)
```

## Getting Started

All commands run from the `Src/` folder.

1. **Install dependencies**
   ```bash
   cd Src
   npm install
   ```

2. **Add environment variables** in `Src/.env.local`:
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

1. **Apply the migrations** in `Src/supabase/migrations/`. They add `create_expense_with_splits`, which saves an expense and its splits in one transaction. Paste them into the SQL editor or run:
   ```bash
   npx supabase db push
   ```

2. **Deploy the receipt scanner** and set its OCR key. Get a free key at [ocr.space](https://ocr.space/ocrapi/freekey):
   ```bash
   npx supabase functions deploy scan-receipt
   npx supabase secrets set OCR_SPACE_API_KEY=your_key
   ```

3. **Configure Google sign-in**: enable the Google provider under Auth → Providers, and add `hoshizora-xpenzes://auth/callback` to Auth → URL Configuration → Redirect URLs.

## Testing

```bash
cd Src
npm test
```

Tests cover the split math and receipt parsing in `Src/utils/__tests__/`.

## Building & Releasing

EAS profiles are defined in `Src/eas.json`:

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
