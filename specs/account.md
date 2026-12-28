# Settings, profile, password, delete account

Status: REVIEWED
Legacy reference: `app/(app)/(tabs)/settings.tsx`, `app/(app)/profile.tsx`,
`app/(app)/change-password.tsx`, `app/(app)/delete-account.tsx`, `utils/account.ts`

## Behavior
**Settings tab**: profile summary, home currency picker, language (`localization.md`),
appearance (`appearance.md`), links to Profile, Change Password,
Delete Account, and Sign Out.
1. Home currency: see `balances.md` rule 6. On failure show
   "Could not save your home currency. Please try again." and roll back.

**Profile**
2. Edit full name, username and email. All three required. Username must be unique
   ("This username is already taken by another user.").

**Change password** (only for accounts with an email/password login; hide for Google-only)
3. Checks in order (minimum length 8, as in legacy): current password entered → new password meets the minimum length →
   confirmation matches → new differs from current → current password is correct
   (re-authenticate). Then update and go back.

**Delete account**
4. Password accounts confirm with their password; Google-only accounts type their email.
5. Final "are you sure" confirmation, then `delete_my_account(confirmation)`:
   `deleted` → sign out locally, go to Sign in, show "Account Deleted";
   `wrong_confirmation` → error, stay; `too_many_attempts` → "Please wait 15 minutes".
6. The server anonymizes the profile, removes friends, push tokens and pending invites,
   deletes groups with nobody else left, and hands owned groups to the longest-standing member.
   Accepted memberships stay: the account shows as "Deleted user" in those groups so their
   expenses and balances stay complete (decided 2026-11-26).
7. **Sign-in methods** (decided 2026-11-29): a Settings section listing how the account can sign
   in, so someone who signed up with email can also use Google / Apple (and the reverse).
   1. Rows: "Email & password" always; Google when the Google sheet is set up on the device or it's
      already linked; Apple likewise (iOS only: Sign in with Apple is iOS-only, auth.md rule 4.1, so
      Android shows Apple only when it's linked). Each says "Connected" or "Not set".
   2. **Connect** runs the same native sheet as Sign in (rule 4 of auth.md: nonce, its SHA-256 to
      the provider) and calls `linkIdentityWithIdToken`. Cancelling does nothing. This links any
      Google / Apple account, including Apple "Hide My Email" addresses that don't match the
      account's email (signing in with those would otherwise make a separate account).
   3. **Disconnect** (social only, after "Disconnect Google? You won't be able to sign in with
      Google any more."): `unlinkIdentity`, then refresh the user. Only offered while at least one
      other method is left; the server refuses the last one too. Email & password can't be
      removed here; with no password, the footer says "To add a password, sign out and use
      'Forgot password?'."
   4. Errors: already linked to another account → "This <Provider> account is already linked to
      another Xpenzes account."; linking turned off → "Connecting sign-in methods isn't available
      right now. Please try again later."; last method → "You can't disconnect your only way to
      sign in."; anything else → the server's text (network: the usual message).
   5. Needs Supabase → Authentication → "Allow manual linking" on. Uses the existing native
      client IDs; no Apple Services ID or browser OAuth.

**How to pay me** (decided 2026-12-09)
8. Settings has a row "How to pay me" (`pay_methods_button`) that opens a screen where the user
   lists how they like to be paid (Venmo, Cash App, PayPal.me): add, edit, reorder, remove. Full
   rules, validation and screens are in `pay-links.md`. Deleting the account removes these entries
   (`pay-links.md` rule 18).

**Privacy policy** (2026-12-28; both stores require the link inside the app)
9. Settings has a "Legal" section with "Privacy policy" (`privacy_policy_button`), and the sign-in /
   sign-up screen has a "Privacy policy" link under the sign-in options (`auth_privacy_policy_link`), so it
   can be read before making an account. Both open `https://xpenzes.hoshizora.app/privacy.html` in the
   browser. A change to what the app collects updates three things together: that page (repo
   HoshiZora-Web, `public/xpenzes/`), `ios/Xpenzes/Resources/PrivacyInfo.xcprivacy`, and the privacy
   answers in App Store Connect and Play Console. Google also needs the web page for account deletion,
   `https://xpenzes.hoshizora.app/delete-account.html`: when rule 6 changes, update it too.
10. Settings also has "Blocked people" (`blocked_people_button`) and, under "Legal", "Terms of use" (`terms_of_use_button`):
    [chat-safety](chat-safety.md).

## Data
`profiles`; `auth.updateUser`; RPC `delete_my_account`; table `payment_methods` (`pay-links.md`).

## Accessibility IDs
`home_currency_picker`, `profile_button`, `change_password_button`, `delete_account_button`,
`sign_out_button`, `profile_name_field`, `profile_username_field`, `profile_email_field`,
`profile_save_button`, `current_password_field`, `new_password_field`,
`confirm_password_field`, `change_password_submit`, `delete_confirmation_field`,
`delete_account_submit`, `sign_in_method_<email|google|apple>`, `link_google_button`,
`unlink_google_button`, `link_apple_button`, `unlink_apple_button` (Apple on iOS only),
`privacy_policy_button`, `auth_privacy_policy_link` (sign-in screen),
`pay_methods_button` (the rest of the screen's IDs are in `pay-links.md`)

## Acceptance flow
1. Change home currency to JPY → Home totals show ¥ with no decimals.
2. Change username to one that exists → "Username Taken".
3. Delete a throwaway account with the wrong password → error; with the right one →
   Sign in screen, and signing in again fails.
4. An email account → Settings → Google → Connect → pick a Google account → "Connected", and
   Disconnect appears. Sign out → Continue with Google with that account → the same account
   (same groups). Disconnect → confirm → "Not set". A Google account that already has its own
   Xpenzes account → "already linked to another Xpenzes account".
5. Settings → Privacy policy → the browser opens the policy. Signed out: the link on the sign-in screen
   opens the same page.

## Notes from the build
- "Has a password login" follows legacy `hasPasswordLogin`: `email` in the user's
  `app_metadata.providers` (or `provider`) or among their identities.
- After `deleted`, both apps sign out locally and show "Account Deleted" on the sign-in screen.
- Changing the email sends Supabase's confirmation email; the app says so.

## Parity checklist
- [x] iOS: password-check order and delete outcomes tested
- [x] Android: same tests (+ password-login detection); Settings / Profile / Delete navigation checked on the emulator
- [x] Privacy policy links (rule 9) opened from both places, both apps (2026-12-28, simulator and emulator)
- [ ] Acceptance flow 1-3 with a real throwaway account
- [x] Spec updated
