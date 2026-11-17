# Auth, onboarding and routing

Status: DRAFT
Legacy reference: `app/_layout.tsx`, `app/(auth)/sign-in.tsx`, `app/(auth)/create-account.tsx`,
`components/GoogleSignIn.tsx`, `utils/supabase.ts`, `utils/authStore.ts`, `utils/secureStorage.ts`

## Purpose
Sign in, create a profile on first login, and route the user to the right place.

## Screens & states
- **Splash / loading** until the session and profile check finish.
- **Sign in**: email + password (sign in or sign up), and "Continue with Google".
- **Create account** (profile setup): full name + username. Shown when signed in with no
  `profiles` row.
- **Main tabs** once signed in with a profile.

## Behavior
1. On launch, restore the session from secure storage, then check `profiles` for a row with
   the user's id.
2. Routing gate: no session → Sign in. Session but no profile → Create account. Session and
   profile → tabs. Re-evaluate whenever auth state changes.
3. Email/password: `auth.signUp` and `auth.signInWithPassword`. Show the server's error text.
4. Google: legacy used the browser OAuth flow with redirect
   `hoshizora-xpenzes://auth/callback`, accepting either tokens in the URL fragment or a PKCE
   `code`. Native apps should use native Google sign-in (Google Sign-In SDK on iOS, Credential
   Manager on Android) and `signInWithIdToken`.
5. Create account: username must be unique (`profiles.username`). Show "username taken" if
   it exists. Insert the profile with `id = auth.uid()`.
6. Sign out: unregister this device's push token first (needs the session), then sign out.
   If the server call fails (offline), still clear the local session.
7. Invite links opened while signed out: remember the code, and after sign-in + profile, open
   Join for that code once. Each opened link is handled only once per launch.
8. After full sign-in: load preferences (home currency + FX rates), register for push, then
   handle any pending invite.
9. Existing users will have to sign in again once after the native update (the Expo session
   can't be migrated). That is expected.

## Data
`auth.*`, `profiles` (select by id, insert own row).

## Accessibility IDs
`email_field`, `password_field`, `sign_in_button`, `sign_up_button`, `google_sign_in_button`,
`full_name_field`, `username_field`, `create_profile_button`

## Acceptance flow
1. Fresh install → Sign in screen.
2. Sign in with test user A (has a profile) → Home tab.
3. Kill and relaunch → goes straight to Home.
4. Sign out → Sign in screen.
5. Sign up with a new email → Create account → enter name + unique username → Home.

## Open questions
- Sign in with Apple: **deferred** (decided 2026-11-16) — no Apple Developer account yet, and
  the capability needs one. Not part of this slice. Must be revisited before any App Store
  submission: App Store rules require it when third-party sign-in (Google) is offered.
  The legacy app has none.
- Password reset: the legacy app has no "forgot password". Add one?
- Google OAuth client IDs for native sign-in need to be created (iOS + Android + web client).

## Parity checklist
- [ ] iOS  - [ ] Android  - [ ] Screenshots  - [ ] Spec updated
