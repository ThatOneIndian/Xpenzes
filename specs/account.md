# Settings, profile, password, delete account

Status: REVIEWED
Legacy reference: `app/(app)/(tabs)/settings.tsx`, `app/(app)/profile.tsx`,
`app/(app)/change-password.tsx`, `app/(app)/delete-account.tsx`, `utils/account.ts`

## Behavior
**Settings tab**: profile summary, home currency picker, links to Profile, Change Password,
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

## Data
`profiles`; `auth.updateUser`; RPC `delete_my_account`.

## Accessibility IDs
`home_currency_picker`, `profile_button`, `change_password_button`, `delete_account_button`,
`sign_out_button`, `profile_name_field`, `profile_username_field`, `profile_email_field`,
`profile_save_button`, `current_password_field`, `new_password_field`,
`confirm_password_field`, `change_password_submit`, `delete_confirmation_field`,
`delete_account_submit`

## Acceptance flow
1. Change home currency to JPY → Home totals show ¥ with no decimals.
2. Change username to one that exists → "Username Taken".
3. Delete a throwaway account with the wrong password → error; with the right one →
   Sign in screen, and signing in again fails.

## Notes from the build
- "Has a password login" follows legacy `hasPasswordLogin`: `email` in the user's
  `app_metadata.providers` (or `provider`) or among their identities.
- After `deleted`, both apps sign out locally and show "Account Deleted" on the sign-in screen.
- Changing the email sends Supabase's confirmation email; the app says so.

## Parity checklist
- [x] iOS: password-check order and delete outcomes tested
- [x] Android: same tests (+ password-login detection); Settings / Profile / Delete navigation checked on the emulator
- [ ] Acceptance flow 1-3 with a real throwaway account
- [x] Spec updated
