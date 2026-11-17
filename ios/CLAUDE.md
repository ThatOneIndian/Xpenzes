# Xpenzes iOS

Swift + SwiftUI. Not created yet: follow `specs/00-bootstrap.md` first.

## Conventions

- Architecture: `@Observable` view models, one per screen. Views stay dumb.
- Navigation: `NavigationStack` + `TabView` (Home, Groups, Notifications, Settings).
- Backend: `supabase-swift`. One shared client in `Core/Supabase.swift`.
- Session storage: Keychain (supabase-swift default).
- Tests: Swift Testing. Fixture tests load `../shared/fixtures/*.json` and must all pass.
- Money: `Decimal` or `Int` minor units only.
- Design: read colors/fonts from `../shared/design/tokens.json` values (mirrored in `Theme.swift`).
  Dark mode only, like the legacy app.
- Every tappable element gets an `.accessibilityIdentifier` from the feature spec.

## Verify before saying "done"

Build, run unit tests, launch on the simulator with XcodeBuildMCP, walk the spec's acceptance
flow, and capture a screenshot.
