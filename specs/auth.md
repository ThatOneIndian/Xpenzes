# Auth, onboarding and routing

Status: REVIEWED (open questions decided 2026-11-17)
Legacy reference: `app/_layout.tsx`, `app/(auth)/sign-in.tsx`, `app/(auth)/create-account.tsx`,
`components/GoogleSignIn.tsx`, `utils/supabase.ts`, `utils/authStore.ts`, `utils/secureStorage.ts`

## Purpose
Sign in, create a profile on first login, and route the user to the right place.

## Screens & states
- **Splash / loading** until the session and profile check finish (rule 1.1: only the session for
  an account this device knows). If a saved session can't be
  refreshed (offline, server error), show the profile error ("Couldn't reach the server…",
  Try again / Sign out) instead of loading forever.
- **Sign in**: email + password (sign in or sign up), "Continue with Google", and a
  "Forgot password?" link.
- **Forgot password**: email field (pre-filled from Sign in) + "Send code". After sending: a
  confirmation message, a code field + "Continue", and a "Resend" button that is disabled for
  60 seconds.
- **Set new password**: new password + confirm. Shown after a valid reset code, or when the app
  opens from a valid reset link. Error state for an expired, used or other-device link, with
  "Send a new link".
- **Create account** (profile setup): full name + username. Shown when signed in with no
  `profiles` row.
- **Main tabs** once signed in with a profile.

## Behavior
1. On launch, restore the session from secure storage, then check `profiles` for a row with
   the user's id.
   1. Remember on the device the last account whose profile was found. For that account the tabs
      open at once and the check runs behind them (2026-12-26: it was a full round trip in front
      of every launch). The check finds no row → Create account. It can't run (offline) → stay in
      the tabs, where each screen shows its saved data (`saved-data.md`) or its own error and Try again.
      This doesn't wait for an expired sign-in token to be refreshed either: the tabs open for the
      stored session's account, and requests wait for the new token (never sent without one).
   2. Any other account waits for the check, and a failed check shows the profile error.
2. Routing gate (the terms of use come before the tabs, [chat-safety](chat-safety.md) rule 16): no session → Sign in. Session but no profile → Create account. Session and
   profile → tabs. Re-evaluate whenever auth state changes.
3. Email/password: `auth.signUp` and `auth.signInWithPassword`. Show the server's error text.
4. Google and Apple: legacy used the browser OAuth flow with redirect
   `hoshizora-xpenzes://auth/callback`. The native apps use native sheets and
   `signInWithIdToken` instead:
   1. Google: Google Sign-In SDK on iOS, Credential Manager (`GetSignInWithGoogleOption`) on
      Android. Sign in with Apple: iOS only (`SignInWithAppleButton`).
   2. Each attempt makes a random nonce. The provider gets its SHA-256, Supabase gets the raw
      value.
   3. Cancelling the sheet shows no message. A sheet failure shows "<Provider> sign-in failed.
      Please try again." (Android with no Google account: "No Google account is available on
      this device."). A Supabase rejection shows the server's text (rule 3).
   4. Apple sends the user's name only on the first authorization. Save it to user metadata
      (`full_name`).
   5. Create account pre-fills Full name from user metadata (`full_name`, else `name`). The
      Apple name can arrive after the screen appears; fill it in then, unless the user has
      already typed a name.
   6. While one sign-in is running, the other buttons are disabled.
5. Create account: username must be unique (`profiles.username`). Show "username taken" if
   it exists. Insert the profile with `id = auth.uid()`.
6. Sign out: unregister this device's push token first (needs the session), then sign out.
   If the server call fails (offline), still clear the local session. Sign in, Forgot password
   and Set new password start clean on every visit (no previous email, password, cooldown or
   saved state). The signed-in screens are rebuilt per account: after signing in as someone
   else, no screen shows (or finishes loading) the previous account's data (fixed 2026-11-30:
   iOS Home kept the old name, "Total you've paid" and spending after an account switch).
7. Invite links opened while signed out: remember the code, and after sign-in + profile, open
   Join for that code once. Each opened link is handled only once per launch.
8. After full sign-in: load preferences (home currency + FX rates, balances.md rule 7), register
   for push, then handle any pending invite. None of them waits for another.
9. Forgot password (new; the legacy app had none). Since 2026-11-29 the email carries a 6-digit
   code (works from any device, and mail scanners can't burn it) and the link as a fallback:
   1. "Send code" calls `auth.resetPasswordForEmail(email, redirectTo:
      "hoshizora-xpenzes://auth/reset")`. Validate the email format locally first.
   2. Always show the same confirmation, "If an account exists for <email>, we've sent a
      code", whether or not the account exists. Never reveal which emails are
      registered. Show server errors only for rate limiting ("Try again in a minute") or
      network failure.
   3. "Resend" stays disabled for 60 seconds after each send (Supabase rate-limits per email).
   4. **Code:** the user types the code from the email; spaces and dashes are ignored and it must
      be 6-8 digits ("Enter the code from the email." otherwise, without calling the server).
      "Continue" enters recovery (rule 9.5), then `auth.verifyOTP(email, token, type: recovery)`
      for the email the code was sent to. Rejected: leave recovery and show "That code is wrong
      or has expired. Check the email or send a new one." (rate limit / network show their own
      text). **Link (fallback):** it opens `hoshizora-xpenzes://auth/reset?code=...`; exchange the
      code for a session (`exchangeCodeForSession`).
   5. While in recovery, the routing gate (rule 2) shows **Set new password**, not the tabs,
      even though there is a session. Killing the app mid-recovery signs the user out on the
      next launch (don't leave them signed in without having set a password).
   6. Set new password: both fields must match and meet the server's minimum length (show the
      server's error text if it rejects the password). On save, `auth.updateUser(password:)`,
      then leave recovery and continue through the normal gate (profile check → tabs).
   7. Link errors: an expired or already-used link, or one opened on a different device from
      the one that requested it (PKCE: the code verifier lives on the requesting device),
      shows "This reset link is no longer valid. Request a new one on this device." with
      "Send a new link" → Forgot password. If the user is still signed in (an old link opened
      from a signed-in app), there's no Sign in screen: "Send a new link" closes the error and
      shows "You're signed in. To change your password, go to Settings → Change password. To
      reset it instead, sign out first."
   8. Google-only users can use this too. It adds a password to their account.
   9. Rule 7 (pending invite) still applies after a reset completes.
   10. A reset link that cold-starts the app is handled only after rule 9.5's startup check,
      so the check can't sign out the session the link creates.
10. Existing users will have to sign in again once after the native update (the Expo session
   can't be migrated). That is expected.
11. **Leaving and coming back:** switching to another app (or the home screen, camera, photo
   picker) and returning keeps the screen the user was on, with its open sheet, typed text and
   scroll position, and never shows the loading screen. The session stays loaded in the background;
   if it expired meanwhile, it is refreshed without leaving the screen. (The system may still end an
   app it needs memory from.) Fixed on Android 2026-12-26: it came back on Home.

## Data
`auth.*`, `profiles` (select by id, insert own row).

Supabase dashboard setup (not in migrations):
- Auth → URL Configuration → **Site URL** `https://hoshizora.app/public/xpenzes/` (it was the old
  Expo dev URL until 2026-11-29, which broke every reset and confirmation link), and Redirect URLs
  must allow `hoshizora-xpenzes://auth/callback` and `hoshizora-xpenzes://auth/reset`. A redirect
  that isn't allowed silently falls back to the Site URL.
- The "Reset password" email template shows `{{ .Token }}` (the code) and keeps
  `{{ .ConfirmationURL }}` as the fallback link. Email OTP length: 6-8 digits.

## Accessibility IDs
`email_field`, `password_field`, `sign_in_button`, `sign_up_button`, `google_sign_in_button`,
`apple_sign_in_button`, `full_name_field`, `username_field`, `create_profile_button`, `forgot_password_button`,
`reset_email_field`, `send_reset_link_button`, `resend_reset_link_button`, `reset_code_field`,
`verify_reset_code_button`,
`new_password_field`, `confirm_password_field`, `save_password_button`,
`auth_mode_toggle` (sign in <-> sign up link; the primary button is `sign_in_button` or
`sign_up_button` depending on the mode), `auth_privacy_policy_link` (account.md rule 9), `reset_confirmation`, `send_new_link_button`,
`retry_button` (profile check failed), `sign_out_button`, `error_message` / `info_message`.
Screens: `sign_in_screen`, `forgot_password_screen`, `set_new_password_screen`,
`reset_link_invalid_screen`, `create_profile_screen`, `profile_error_screen`, `loading_screen`.

## Acceptance flow
1. Fresh install → Sign in screen.
2. Sign in with test user A (has a profile) → Home tab.
3. Kill and relaunch → goes straight to Home.
4. Sign out → Sign in screen. The same in airplane mode, and a relaunch stays on Sign in.
5. Sign up with a new email → Create account → enter name + unique username → Home.
6. Sign out → Forgot password → enter test user A's email → Send → confirmation shown,
   Resend disabled.
7. Enter an unregistered email → Send → the same confirmation (no "not found").
8. Type the code from A's email (a wrong code first shows the error) → Set new password →
   mismatched fields show an error → matching fields → Save → Home. Also: the link in the email,
   opened on the same phone, goes to Set new password too, including when it cold-starts the app.
9. Sign out → sign in with the new password → Home. The old password fails.
10. Open the same reset link again → "no longer valid" → Send a new link → Forgot password.
11. Open a group's chat and type a few words → switch to another app → reopen Xpenzes from its
    icon and from the recent apps list → still in that chat, with the text. The same on an open
    expense and on a half-filled Add expense form.

## Notes from the build
- Rule 11: supabase-kt's lifecycle callbacks reset the session status to Initializing in the
  background, so they are off and `core/SessionLifecycle.kt` pauses the token refresh instead.
- supabase-swift and supabase-kt emit no "password recovery" event for PKCE links, so both apps
  recognise `auth/reset` by path and track recovery themselves (a persisted flag implements 9.5).
- Rule 6: supabase-kt's `signOut` keeps the session when the request can't be sent, even with scope
  `LOCAL`, so Android clears it itself (`core/SignOut.kt`; fixed 2026-12-28: Sign out did nothing in
  airplane mode). supabase-swift clears the session before it calls the server.
- Sign-up returns the user whether or not email confirmation is required; the apps check for a
  session afterwards to decide between "signed in" and "check your email".
- Not in this slice, wired up later: rule 6's push-token unregister (notifications slice),
  rule 7's pending invite (groups slice), rule 8's preferences and push registration (balances
  and notifications slices). Settings shows a temporary Sign out button until the account slice.
- Google / Apple setup (2026-11-18), Google Cloud project with four OAuth clients:
  - Web "Supabase Auth" (`73670165122-ns5dm…`, redirect = Supabase callback). This is Android's
    `serverClientId`.
  - iOS (`…-mr1gj…`, bundle `com.hoshizora.xpenzes.app` since 2026-11-26).
  - Android for `com.hoshizora.xpenzes.dev` (debug key SHA-1) and for `com.hoshizora.xpenzes`
    (Play app-signing SHA-1).
  - Supabase Google provider: Client IDs = web,ios. Skip nonce checks is on.
  - Client IDs are public and committed (`ios/Config/Base.xcconfig`, `android/app/build.gradle.kts`).
    The web client secret lives only in Supabase.
- Sign in with Apple:
  - On since 2026-11-26: App ID `com.hoshizora.xpenzes.app` in team 3N3U6U7U32 with
    "Sign In with Apple"; `APPLE_SIGN_IN_ENABLED = YES` and `CODE_SIGN_ENTITLEMENTS` (`Config/Xpenzes.entitlements`) in `Base.xcconfig`.
  - Supabase Apple provider: Client IDs = `com.hoshizora.xpenzes.app`, no secret (native only).
- iOS `GOOGLE_SIGN_IN_ENABLED` (default YES) hides "Continue with Google" when NO. An App Store
  build without Sign in with Apple must set it to NO (App Store rule 4.8); see `ios/CLAUDE.md`.
- Android stores the session encrypted with an Android Keystore key (supabase-kt's default is
  plain SharedPreferences).

## Open questions
- Sign in with Apple: **iOS only** (decided 2026-11-18). On Android it would need the web flow
  and a client secret that expires every 6 months. Built, but blocked until the App ID moves to
  this team (see Notes). Required before App Store submission, since Google is offered.
- Password reset: **yes** (decided 2026-11-17). See rule 9.
- Google sign-in: **done** (2026-11-18), rule 4.

## Parity checklist
- [x] iOS implemented, unit + UI tests pass; steps 1 and 10 (and local validation) pass on the simulator
- [x] Android implemented, unit tests pass; the same steps pass on the emulator
- [x] Screenshots (`ios/screenshots/auth-*`, `android/screenshots/auth-*`)
- [x] Spec updated
- [x] Google: unit tests on both; iOS UI test reaches Google's sheet and cancels cleanly; Android
  account picker opens for "Xpenzes Dev" on the emulator and cancel is silent
- [ ] Google sign-in completed end to end with a real account (iOS + Android)
- [ ] Sign in with Apple on a device (blocked: App ID)
- [ ] Steps 2-9 with a real account (needs `ios/TestAccount.local`; reset-email steps need the inbox)
