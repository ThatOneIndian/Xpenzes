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
   (re-authenticate). Then update and go back. "Incorrect Password" only when the server says the
   password is wrong; anything else (offline, too many attempts) shows its own message.

**Delete account**
4. Accounts with an email sign-in method confirm with their password; Google- or Apple-only accounts type
   their email, even if a password is stored for them (the server uses the same test, 2027-01-01).
5. Final "are you sure" confirmation, then `delete_my_account(confirmation)`:
   `deleted` → sign out locally, go to Sign in, show "Account Deleted";
   `wrong_confirmation` → error, stay; `too_many_attempts` → "Please wait 15 minutes".
6. **What goes and what stays** (2026-12-28, for the store launch: Apple asks for shared photos and
   posts to be deleted too; before, chat messages, comments and photos stayed). It all happens on the
   server, so it works the same for every app version.
   1. **Removed with the account:** name, username, email, sign-in methods, nicknames, language, payment
      handles, push tokens, friends, pending invites, and repeating expenses they are part of.
   2. **Removed in every group, also ones they left:** chat messages (others see "Message deleted") with
      their photos, photos uploaded but never sent, expense comments, reactions, the notes on expenses
      they added, the receipt photos they uploaded, and the notifications they caused in other people's
      lists.
   3. **Groups:** one with nobody else left is deleted at once with everything in it. Owned groups go to
      the longest-standing other member. See `deleted-groups.md` rule 7 for recently deleted groups.
   4. **Stays, under "Deleted user":** shared expenses and settlements (description, amount, date,
      category, payer, shares) and their activity log, because the other members' balances depend on
      them; the names of groups they created; what other people wrote. Accepted memberships stay for
      the same reason (decided 2026-11-26).
   5. Photo files are removed right after by the edge function `purge-files`; what fails is tried again
      daily.
   6. Asking again after the account is gone (a retry after a lost answer) says `deleted`.
   7. The owner can do the same for a request by email: `supabase/README.md`, "Deleting an account on
      request".
   Anything new that stores what a person writes or uploads has to be added to
   `_erase_account_content`, and to the privacy policy and the deletion page on the website.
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

**Sign in with Apple on deletion** (2026-12-28; Apple requires apps to revoke it)
10. When the account has Apple connected:
   1. **iPhone:** the screen says "Apple will ask you to confirm, so that Xpenzes is also removed from
      your Apple Account." After the final "are you sure", the Apple sheet opens. Its one-time code goes
      with the confirmation to the edge function `delete-account`, which deletes the account and only
      then trades the code for a token and revokes it. A wrong password never disconnects Apple.
   2. Cancelled or failed sheet: "Delete without Apple?" with "Delete account" and Cancel, so nobody who
      lost their Apple Account is stuck.
   3. The function can't be reached: the app deletes with `delete_my_account` directly.
   4. Not revoked (10.2, 10.3, Apple down, no key set up): "Account Deleted" says how to remove Xpenzes
      at account.apple.com.
   5. **Android** has no Apple sheet: it deletes as usual and always shows the 10.4 message.
   Older app versions delete as before, without revoking.
11. Settings also has, under "Account", "Blocked people" (`blocked_people_button`) and, under "Legal", "Terms of use" (`terms_of_use_button`):
    [chat-safety](chat-safety.md).

## Data
`profiles`; `auth.updateUser`; RPC `delete_my_account` (migration `20261228120000`, needs
`20261228100000`); edge functions `delete-account` and `purge-files`; table `payment_methods` (`pay-links.md`).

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
   Sign in screen, and signing in again fails. Before that, it sent a chat message, a photo and a
   comment in a group shared with B: afterwards B sees "Message deleted" twice, no comment, and the same
   balances as before.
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
- [x] Rule 6: SQL test and a full run on the local backend, files included (2026-12-28)
- [ ] Rule 6 and 10: migration live, both edge functions deployed, Apple key set
- [ ] Rule 10 on a real iPhone (needs the Apple key)
- [x] Privacy policy links (rule 9) opened from both places, both apps (2026-12-28, simulator and emulator)
- [ ] Acceptance flow 1-3 with a real throwaway account
- [x] Spec updated
