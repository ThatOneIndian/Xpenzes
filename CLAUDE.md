# Xpenzes

Shared-expense app (groups, splits, receipts, multi-currency). Two native clients on one
Supabase backend:

- `ios/` — Swift + SwiftUI
- `android/` — Kotlin + Jetpack Compose
- `supabase/` — schema snapshot, migrations, edge functions (project ref `xsdkwyudysilhzvlhfvd`)
- `specs/` — one markdown file per feature. **This is the source of truth for behavior.**
- `shared/fixtures/` — JSON golden tests that the logic on BOTH platforms must pass
- `shared/design/tokens.json` — colors, fonts, radii
- `legacy-expo/` — the old Expo/React Native app. Read-only reference. Do not add features to it.
  (Tag `expo-final` is the last Expo-only commit.)

## Source of truth

- Behavior lives in `specs/<feature>.md`. If code and spec disagree, the spec wins. If the spec
  is wrong, fix the spec first, in the same PR.
- Never port Swift to Kotlin (or the reverse) line by line. Build each platform from the spec
  and the fixtures, in that platform's idioms.
- `legacy-expo/` shows how a feature behaved. Use it to answer "what did the old app do?",
  not as code to translate.

## Feature workflow

1. Read `specs/<feature>.md` and the legacy files it lists.
2. Backend first: new migration in `supabase/migrations/` (with RLS), then update
   `supabase/schema.sql`.
3. iOS: implement, unit tests, run on the simulator, walk the spec's acceptance flow,
   save screenshots.
4. Android: fresh session. Implement from the spec, run the same flow on the emulator.
5. Tick the parity checklist at the bottom of the spec.
6. **After any big change, run the `full-app-tester` subagent** (`.claude/agents/full-app-tester.md`)
   before committing or opening the PR, without waiting to be asked. "Big" is defined in that
   file's description (new/reworked feature, shared Core/navigation/theme, migrations/RPCs,
   fixtures, dependency bumps, ~300+ changed lines). Fix every ❌ it reports, then run it again.
   Put its verdict and matrix in the PR description. Its logs and screenshots land in
   `test-reports/<timestamp>/` (git-ignored); save the report it returns there as `REPORT.md`.
   UI flows that need sign-in only run when `XPENZES_TEST_EMAIL` / `XPENZES_TEST_PASSWORD` are set.

## Hard rules

- **Money is never Double/Float.** Swift `Decimal` or integer minor units; Kotlin `BigDecimal`
  or `Long` minor units. JPY and TWD have 0 decimal places, USD/EUR/GBP have 2.
- Splits must sum exactly to the total. Leftover units go to the largest fractional remainders;
  ties go to the earlier member in list order (see `shared/fixtures/splitMath.json`).
- Expense writes go through the RPCs (`create_expense_with_splits`,
  `update_expense_with_splits`, `delete_expense`), never direct table inserts.
- Same accessibility identifiers on both platforms, snake_case
  (`.accessibilityIdentifier("add_expense_button")` / `Modifier.testTag("add_expense_button")`).
- App identity must not change: iOS bundle ID `com.hoshizora.xpenzes.app`, Android applicationId
  `com.hoshizora.xpenzes`, URL scheme `hoshizora-xpenzes`. (iOS differs because the old App ID is
  held by another Apple team; the stores don't require the two to match.)
- No secrets in git. Supabase URL + publishable key come from `ios/Secrets.xcconfig` and
  `android/local.properties` (both git-ignored).
- One feature slice per PR. Keep diffs small.

## Commands

- Legacy tests (also validate the shared fixtures): `cd legacy-expo && npm test`
- iOS / Android: see `ios/CLAUDE.md` and `android/CLAUDE.md`.

## Where things stand

See `specs/README.md` for the feature list and status, and `specs/00-bootstrap.md` for the
first task (creating the two native projects).
