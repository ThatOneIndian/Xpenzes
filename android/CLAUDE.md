# Xpenzes Android

Kotlin + Jetpack Compose. Not created yet: follow `specs/00-bootstrap.md` first.

## Conventions

- Architecture: `ViewModel` + `StateFlow`, one per screen. Composables stay dumb.
- Navigation: Navigation Compose + bottom bar (Home, Groups, Notifications, Settings).
- Backend: `supabase-kt` (community client). One shared client.
- Session storage: supabase-kt session manager backed by encrypted storage.
- Tests: JUnit. Fixture tests load `../shared/fixtures/*.json` and must all pass.
- Money: `BigDecimal` or `Long` minor units only.
- Design: mirror `../shared/design/tokens.json` in `ui/theme/`. Dark theme only.
- Every tappable element gets a `Modifier.testTag` from the feature spec.
- `applicationId` is `com.hoshizora.xpenzes`. `versionCode` must be greater than 3.
- Release builds must be signed with the existing upload key (kept outside git).

## Verify before saying "done"

`./gradlew test`, `./gradlew assembleDebug`, install on the emulator, walk the spec's
acceptance flow with mobile-mcp, and capture a screenshot.
