# <Feature>

Status: DRAFT | REVIEWED
Legacy reference: `legacy-expo/...`

## Purpose
One or two sentences.

## Screens & states
What each screen shows when loading / empty / error / populated.

## Behavior
Numbered rules, including edge cases (offline, permission denied, mixed currencies, JPY).

## Data
Tables and RPCs touched, realtime channels, what RLS must allow.

## Accessibility IDs
`snake_case_id` — element. Same on iOS and Android.

## Acceptance flow
Numbered steps a person (or Claude driving the simulator) follows, with the expected result.

## Fixtures
`shared/fixtures/<file>.json`, if the feature has pure logic.

## Open questions
Things the owner needs to decide.

## Parity checklist
- [ ] iOS implemented, unit tests pass, acceptance flow passes on simulator
- [ ] Android implemented, unit tests pass, acceptance flow passes on emulator
- [ ] Screenshots of both attached to the PR
- [ ] Spec updated with anything learned
