# Auth, onboarding and routing

Status: REVIEWED (open questions decided 2026-11-17)
Legacy reference: `app/_layout.tsx`, `app/(auth)/sign-in.tsx`, `app/(auth)/create-account.tsx`,
`components/GoogleSignIn.tsx`, `utils/supabase.ts`, `utils/authStore.ts`, `utils/secureStorage.ts`

## Purpose
Sign in, create a profile on first login, and route the user to the right place.

## Screens & states
- **Splash / loading** until the session and profile check finish.
- **Sign in**: email + password (sign in or sign up), "Continue with Google", and a
  "Forgot password?" link.
- **Forgot password**: email field (pre-filled from Sign in) + "Send reset link". After
  sending: a confirmation message and a "Resend" button that is disabled for 60 seconds.
- **Set new password**: new password + confirm. Shown when the app opens from a valid reset
  link. Error state for an expired, used or other-device link, with "Send a new link".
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
9. Forgot password (new; the legacy app had none):
   1. "Send reset link" calls `auth.resetPasswordForEmail(email, redirectTo:
      "hoshizora-xpenzes://auth/reset")`. Validate the email format locally first.
   2. Always show the same confirmation, "If an account exists for <email>, we've sent a
      reset link", whether or not the account exists. Never reveal which emails are
      registered. Show server errors only for rate limiting ("Try again in a minute") or
      network failure.
   3. "Resend" stays disabled for 60 seconds after each send (Supabase rate-limits per email).
   4. The link opens `hoshizora-xpenzes://auth/reset?code=...`. Exchange the code for a session
      (`exchangeCodeForSession`). The client reports a password-recovery auth event.
   5. While in recovery, the routing gate (rule 2) shows **Set new password**, not the tabs,
      even though there is a session. Killing the app mid-recovery signs the user out on the
      next launch (don't leave them signed in without having set a password).
   6. Set new password: both fields must match and meet the server's minimum length (show the
      server's error text if it rejects the password). On save, `auth.updateUser(password:)`,
      then leave recovery and continue through the normal gate (profile check → tabs).
   7. Link errors: an expired or already-used link, or one opened on a different device from
      the one that requested it (PKCE: the code verifier lives on the requesting device),
      shows "This reset link is no longer valid. Request a new one on this device." with
      "Send a new link" → Forgot password.
   8. Google-only users can use this too. It adds a password to their account.
   9. Rule 7 (pending invite) still applies after a reset completes.
10. Existing users will have to sign in again once after the native update (the Expo session
   can't be migrated). That is expected.

## Data
`auth.*`, `profiles` (select by id, insert own row).

Supabase dashboard setup (not in migrations): Auth → URL Configuration → Redirect URLs must
allow `hoshizora-xpenzes://auth/callback` and `hoshizora-xpenzes://auth/reset`. Check that the
"Reset password" email template uses `{{ .ConfirmationURL }}`.

## Accessibility IDs
`email_field`, `password_field`, `sign_in_button`, `sign_up_button`, `google_sign_in_button`,
`full_name_field`, `username_field`, `create_profile_button`, `forgot_password_button`,
`reset_email_field`, `send_reset_link_button`, `resend_reset_link_button`,
`new_password_field`, `confirm_password_field`, `save_password_button`,
`auth_mode_toggle` (sign in <-> sign up link; the primary button is `sign_in_button` or
`sign_up_button` depending on the mode), `reset_confirmation`, `send_new_link_button`,
`retry_button` (profile check failed), `sign_out_button`, `error_message` / `info_message`.
Screens: `sign_in_screen`, `forgot_password_screen`, `set_new_password_screen`,
`reset_link_invalid_screen`, `create_profile_screen`, `profile_error_screen`, `loading_screen`.

## Acceptance flow
1. Fresh install → Sign in screen.
2. Sign in with test user A (has a profile) → Home tab.
3. Kill and relaunch → goes straight to Home.
4. Sign out → Sign in screen.
5. Sign up with a new email → Create account → enter name + unique username → Home.
6. Sign out → Forgot password → enter test user A's email → Send → confirmation shown,
   Resend disabled.
7. Enter an unregistered email → Send → the same confirmation (no "not found").
8. Open the reset link from A's email on the same device → Set new password → mismatched
   fields show an error → matching fields → Save → Home.
9. Sign out → sign in with the new password → Home. The old password fails.
10. Open the same reset link again → "no longer valid" → Send a new link → Forgot password.

## Notes from the build
- supabase-swift and supabase-kt emit no "password recovery" event for PKCE links, so both apps
  recognise `auth/reset` by path and track recovery themselves (a persisted flag implements 9.5).
- Sign-up returns the user whether or not email confirmation is required; the apps check for a
  session afterwards to decide between "signed in" and "check your email".
- Not in this slice, wired up later: rule 6's push-token unregister (notifications slice),
  rule 7's pending invite (groups slice), rule 8's preferences and push registration (balances
  and notifications slices). Settings shows a temporary Sign out button until the account slice.
- Android stores the session encrypted with an Android Keystore key (supabase-kt's default is
  plain SharedPreferences).

## Open questions
- Sign in with Apple: **deferred** (decided 2026-11-16) — no Apple Developer account yet, and
  the capability needs one. Not part of this slice. Must be revisited before any App Store
  submission: App Store rules require it when third-party sign-in (Google) is offered.
  The legacy app has none.
- Password reset: **yes** (decided 2026-11-17). See rule 9.
- Google sign-in: **later** (decided 2026-11-17). This slice ships email/password + forgot
  password. The Google button is hidden until OAuth client IDs (iOS, Android, web) exist in
  Google Cloud Console; then it's wired up as rule 4 describes.

## Parity checklist
- [x] iOS implemented, unit + UI tests pass; steps 1 and 10 (and local validation) pass on the simulator
- [x] Android implemented, unit tests pass; the same steps pass on the emulator
- [x] Screenshots (`ios/screenshots/auth-*`, `android/screenshots/auth-*`)
- [x] Spec updated
- [ ] Steps 2-9 with a real account (needs `ios/TestAccount.local`; reset-email steps need the inbox)
