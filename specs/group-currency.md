# Default currency per group

Status: REVIEWED (2026-12-15, Beta 6). Decided 2026-12-15: build it (idea 6 of the Beta 6 list).
Legacy reference: none (new)

## Purpose
A group remembers the currency its expenses are usually in, so a Japan trip group starts every
new expense in JPY instead of USD. The currency can still be changed on each expense.

## Screens & states
- **Create group**: a "Default currency" row under the description, showing `<symbol> <code>`
  (`¥ JPY`), with the hint "New expenses in this group start in this currency." Tapping it
  opens the currency list (`specs/balances.md` rule 1: USD, JPY, EUR, GBP, TWD).
- **Edit group** (owner only, `group-detail.md` sub-slice 7): the same row, between the
  description and Save. It is saved with Save, together with name and description.
- **Add expense** (new expense): the currency picker starts at the group's default.

## Behavior
1. **Stored on the group.** `groups.default_currency`, one of the supported codes, never null.
   Groups created before this feature, and groups created by older app versions, have `USD`,
   which is exactly what new expenses started in before.
2. **Create.** The row starts at the creator's home currency (`account.md`), since that is the
   best guess before the user picks. The chosen value is sent with the insert.
3. **Edit.** Only the owner sees the edit sheet (as today). The row starts at the group's
   current default. Saving updates `default_currency` with name and description in one update;
   on failure nothing changes on screen and the usual error shows.
4. **Add expense.** For a new expense the starting currency is, in order:
   1. the saved draft's currency, when a draft with a description or an amount exists
      (`add-expense.md` rule 10: the draft is what the user typed, so it wins). A draft with
      neither (left by tapping a field or changing the payer) doesn't hold the currency;
   2. otherwise the group's default currency;
   3. otherwise (the default could not be loaded, e.g. offline) USD.
   A scanned receipt still sets its own currency (`receipt-scan.md` rule 8). Editing an
   expense keeps the expense's own currency. The "Charged to your card" field follows from the
   starting currency as usual (`add-expense.md` rule 6).
5. **Nothing else changes.** Changing the default never touches existing expenses, recurring
   expenses, balances or settle-up (which use each expense's own currency).
6. **Direct (1:1) groups** have no edit sheet, so they keep `USD` (as today). Settling up is
   unaffected.
7. **Robustness.** The default is loaded on its own, best effort: if it can't be read, Add
   expense starts in USD and the edit sheet hides the row (so name and description still save).

## Data
`groups.default_currency text not null default 'USD'`, CHECK in
(`USD`, `JPY`, `EUR`, `GBP`, `TWD`). The owner may update it (column grant + existing RLS
"Owner updates group"); members read it. Migration
`supabase/migrations/20261215140000_group_default_currency.sql`, tests
`supabase/tests/group_default_currency_test.sql`.

## Accessibility IDs
`group_currency_picker` (the row, in both Create group and Edit group),
`group_currency_option_<CODE>` (each entry in its list, e.g. `group_currency_option_JPY`).
Add expense keeps `currency_picker`.

## Strings
"Default currency", "New expenses in this group start in this currency." (ja, zh-Hans, zh-Hant
in `shared/i18n/strings.json`).

## Acceptance flow
1. User A (home currency USD) creates "Tokyo trip", picks ¥ JPY as the default → the group is
   created; Add expense in it shows `¥ JPY` in `currency_picker` and a `0` amount placeholder.
2. A adds "Ramen" ¥3000 split equally with B → the row shows ¥3000.
3. A opens Edit group → the row shows `¥ JPY`; A changes it to € EUR and saves → Add expense now
   starts in `€ EUR`; "Ramen" still shows ¥3000.
4. A starts an expense, types "Taxi", leaves without saving; A (owner) changes the default to
   £ GBP → Add expense restores the draft "Taxi" in € EUR (the draft wins). Saving it, or emptying
   description and amount and reopening → the next new expense starts in £ GBP.
5. B (not the owner) sees no edit button and B's Add expense starts in the group's default.
6. An existing group created before the migration starts new expenses in USD.

## Notes from the build
- Deploy order: both apps send `default_currency` when creating a group, so the migration must be
  applied to production before a build with this feature ships (reads and the edit sheet are
  best effort, the create insert is not).
- No Android SDK or Xcode in the build environment: both platforms were checked by unit tests
  and CI, not on a simulator or emulator. The acceptance flow is still to walk.

## Parity checklist
- [x] Backend: migration + SQL tests pass locally; applied to production 2026-12-16 (owner approved)
- [x] iOS: unit tests (starting currency, group currency parsing) added; CI builds and runs them
- [x] Android: unit tests added; CI builds, lints and runs them
- [ ] Acceptance steps 1-6 on the simulator and emulator, with screenshots
- [x] Spec updated
