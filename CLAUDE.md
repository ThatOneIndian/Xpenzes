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
6. **After any big change, run the `feature-tester` subagent** (`.claude/agents/feature-tester.md`)
   before committing or opening the PR, without waiting to be asked. "Big" is defined in that
   file's description (new/reworked feature, shared Core/navigation/theme, migrations/RPCs,
   fixtures, dependency bumps, ~300+ changed lines). It tests only the new or changed features
   (both platforms, in depth) plus the builds, unit tests, fixtures and hard-rule checks; the
   whole-app regression happens once per build (see "Builds"). Fix every ❌ it reports, then run
   it again. Put its verdict and matrix in the PR description. Its logs and screenshots land in
   `test-reports/<timestamp>/` (git-ignored); save the report it returns there as `REPORT.md`.
   UI flows that need sign-in only run when `XPENZES_TEST_EMAIL` / `XPENZES_TEST_PASSWORD` are set.
   It runs on Sonnet 5.5. Spawn that one run with model `opus` (don't edit the agent file) only
   when the change needs deeper judgment: money math, splits or fixtures; migrations, RLS or
   RPCs; auth/session; or several features at once. Re-tests of fixes stay on Sonnet.

## Builds

A build is a TestFlight / Play upload (a commit like "Beta 2: iOS build 5, Android versionCode
101"; steps in `ios/CLAUDE.md` and `android/CLAUDE.md`). When the features for the next build are
finished, **before** the version bump and before any archive or upload, **write a full-test
handoff** for another AI, without waiting to be asked. The build is only made after its report
comes back and every ❌ is fixed:

1. Copy `.claude/templates/full-test-handoff.md` to
   `test-reports/<next build name, e.g. beta-3>/HANDOFF.md` and fill it in. If some of the
   build's PRs aren't merged yet, push a throwaway `test/<build>` branch (main + those PRs) and
   point the handoff at it.
2. "Features in this build" = every PR merged since the previous build commit
   (`git log --merges --oneline <previous build commit>..HEAD`), each with its spec rules, IDs
   and expected results (exact numbers and messages), plus known gaps (unapplied migrations,
   dashboard settings) so they aren't reported as bugs.
3. Give it to the user (clipboard via `LANG=en_US.UTF-8 pbcopy`, and the path). The other AI
   runs the full app test on both platforms. Fix what its report finds (each fix through the
   normal PR flow), then bump the version numbers and make the build.

## Hard rules

- **Money is never Double/Float.** Swift `Decimal` or integer minor units; Kotlin `BigDecimal`
  or `Long` minor units. JPY and TWD have 0 decimal places, USD/EUR/GBP have 2.
- Splits must sum exactly to the total. Leftover units go to the largest fractional remainders;
  ties go to whoever is next in turn (`specs/add-expense.md` rule 18), else the earlier member in list
  order (see `shared/fixtures/splitMath.json`, `extraUnits.json`).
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
- Local test backend with made-up accounts, for signed-in tests on a simulator or emulator:
  `supabase/local/backend.sh start`. Accounts, builds and limits: `supabase/local/README.md`. Use it
  instead of signing test builds in on the live backend.

## Where things stand

See `specs/README.md` for the feature list and status, and `specs/00-bootstrap.md` for the
first task (creating the two native projects).
