<!--
Template for the per-build full-app test handoff (CLAUDE.md "Builds").

How to fill it in:
- Copy it to test-reports/<next build, e.g. beta-3>/HANDOFF.md (git-ignored). This is written BEFORE the build is made.
- Replace every {{...}}.
- Fill "Features in this build" from the PRs merged since the previous build commit. Find them with:
    git log --merges --oneline <previous build commit>..HEAD
- For each feature, give the spec rules, the accessibility IDs, and the expected results with
  exact numbers and messages. Copy these from the specs and the feature tester's reports.
- List anything that needs a dashboard step or an unapplied migration, so it isn't reported
  as a bug.
- Delete this comment.
- Then give the user the file (copy it to the clipboard with LANG=en_US.UTF-8 pbcopy).
-->
# Xpenzes: full app test before {{build name, e.g. Beta 3}}

You're doing a **full regression test** of Xpenzes, a shared-expense app. It has a native iOS client (SwiftUI, `ios/`) and an Android client (Jetpack Compose, `android/`), both on one Supabase backend. Repo: `~/Documents/GitHub/Xpenzes`. Test branch `{{main, or test/<build> when some PRs aren't merged yet}}` at commit `{{short sha}}`. This runs before the build is made, so everything you find gets fixed first.

Read these first: `CLAUDE.md`, `ios/CLAUDE.md`, `android/CLAUDE.md`, `specs/README.md`.

- The specs in `specs/*.md` define correct behavior.
- Each spec has an "Acceptance flow" and an "Accessibility IDs" section.
- Both platforms use the same snake_case IDs: iOS `accessibilityIdentifier`, Android `testTag` (shown as `resource-id`). Drive the UI by those IDs, not by guessed coordinates.

**Your job is to test and report. Do not edit app code, specs, migrations or fixtures, and do not commit or push.**

## Part 1: Features in this build (test these first and hardest)

| # | PR | Feature | Spec |
|---|---|---|---|
| 1 | {{#PR}} | {{feature}} | `{{spec}}.md` rule {{n}} |

### 1. {{Feature name}}

- {{Each expected result, with exact inputs, numbers, messages and IDs. Cover:}}
  - {{edge cases}}
  - {{error paths}}
  - {{drafts and edit mode}}
  - {{the second phone}}

**Known gaps, not failures:** {{an unapplied migration, a dashboard setting, a simulator limitation, or "none"}}

## Part 2: Full app regression (every spec, both platforms)

Walk **every** spec's acceptance flow in `specs/README.md` order, on iOS and then on Android. Mark a flow ✅ only if you actually walked it.

Also check:

- **Navigation:**
  - the tab bar (Home, Groups, Notifications, Settings);
  - deep link `hoshizora-xpenzes://join/test` and the https invite link `https://hoshizora.app/xpenzes/join/test`;
  - a sign-out / sign-in round trip.
- **Money:**
  - splits always sum exactly to the total;
  - each currency shows its decimals per `specs/balances.md` rule 1;
  - Home and Group detail balances agree after adding and settling an expense;
  - the second phone shows the same numbers.
- **Builds and tests:**
  - iOS unit and UI tests (commands in `ios/CLAUDE.md`);
  - `cd android && ./gradlew test lint assembleDebug`;
  - `cd legacy-expo && npm test` (shared fixtures).
- **Crashes:** `adb -s emulator-5556 logcat -b crash -d` and the iOS simulator crash logs.

## Devices

- **iOS:** iPhone 17 Pro simulator, iOS 26.4. Bundle ID `com.hoshizora.xpenzes.app`.
  - `xcodebuild test` can shut the simulator down; boot it again with `xcrun simctl boot`.
- **Android:** use only the **Pixel_6a** emulator (`emulator-5556`). Debug package: `com.hoshizora.xpenzes.dev/com.hoshizora.xpenzes.MainActivity`.
  - Install: `adb -s emulator-5556 install -r android/app/build/outputs/apk/debug/app-debug.apk`.
- **Don't touch any other emulator** (other sessions use them). {{any device notes for this run}}

## Test accounts and data rules (strict)

- **Credentials:** they are in `ios/TestAccount.local` (git-ignored).
  - Use `XPENZES_TEST_EMAIL`/`XPENZES_TEST_PASSWORD` as user A and the `_B` pair as user B.
  - Load them into the environment and type them from variables.
  - Never print, log, screenshot or repeat the values in your report.
- **Accounts:** never change a test account's password. Never use the `appreview` account.
- **Protected data:** do not edit or delete the group **"Tokyo Weekend Trip"**, its expenses, or its invite. Do not touch friendships between appreview, tester3 and tester4. Leave any pending friend request alone.
- **Your data:** prefix everything you create with `QA `. Delete it through the app's own UI when you finish. Put back any setting you change, such as home currency (USD).
- **Backend:** read-only. No SQL writes, no migrations, no direct table edits.
- **Not in scope:**
  - completing a real Google or Apple link;
  - finishing a password reset with a real emailed code;
  - deleting an account.

## Report

Write it to `test-reports/{{next build}}/REPORT.md`. Put screenshots under `ios/` and `android/` next to it.

1. **Verdict:** PASS, or FAIL with the number of failures.
2. **Scope:** the branch and commit you tested.
3. **Matrix:**
   - Rows: each feature from Part 1, then every spec from Part 2, then "Navigation/deep links", "Unit/UI tests" and "Shared fixtures".
   - Columns: iOS and Android.
   - Cells: ✅ pass, ❌ fail, ⚠️ partial or ➖ not verified.
4. **Failures:** list them most severe first. For each, give the platform, the steps, the expected result (quote the spec), the actual result, and a screenshot path.
5. **Not verified,** and why.
6. **Data left behind:** anything you created and couldn't delete.
