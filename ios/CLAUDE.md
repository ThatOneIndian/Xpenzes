# Xpenzes iOS

Swift + SwiftUI. Created by `specs/00-bootstrap.md`.

## Layout

- `Xpenzes.xcodeproj` — targets `Xpenzes`, `XpenzesTests` (Swift Testing), `XpenzesUITests`
  (XCTest UI). Folders are file-system-synchronized: new files in `Xpenzes/`, `XpenzesTests/`
  or `XpenzesUITests/` join their target automatically, no project edits needed.
- `XpenzesWidget/` — the home screen widget extension (`specs/balance-widget.md`). It only draws what the
  app saved in the App Group. App files it also compiles (Theme, Money, AppLanguage, the string
  catalog, fonts) are listed in the project's exception set for the `Xpenzes` folder.
- `Xpenzes/Core/` — `AppConfig` (Info.plist values), `Supabase.swift` (shared client),
  `Theme.swift`, `TabBarAccessibility.swift`.
- `Xpenzes/Features/` — one folder per feature slice.
- `Config/Info.plist` + `Config/Base.xcconfig` (includes the git-ignored `Secrets.xcconfig`).
- `screenshots/` — acceptance-flow screenshots.

## Commands

```bash
cd ios
# Secrets (once): copy Secrets.example.xcconfig to Secrets.xcconfig and fill it in.
DEST='platform=iOS Simulator,name=iPhone 17 Pro,OS=26.4'
xcodebuild test -project Xpenzes.xcodeproj -scheme Xpenzes -destination "$DEST" -derivedDataPath build
xcodebuild test ... -only-testing:XpenzesTests      # unit tests only (fast)
xcodebuild test ... -only-testing:XpenzesUITests    # acceptance flows only
xcodebuild build -project Xpenzes.xcodeproj -scheme Xpenzes -destination "$DEST" -derivedDataPath build

# Run + screenshot without XcodeBuildMCP
SIM=0F22A31E-2BEE-459C-ABC2-F62645EAD1E4   # iPhone 17 Pro, iOS 26.4 (xcrun simctl list devices)
xcrun simctl boot $SIM; xcrun simctl install $SIM build/Build/Products/Debug-iphonesimulator/Xpenzes.app
xcrun simctl launch $SIM com.hoshizora.xpenzes.app
xcrun simctl io $SIM screenshot screenshots/<name>.png
xcrun simctl openurl $SIM "hoshizora-xpenzes://join/test"
```

Signed-in tests: `ios/scripts/local-app.sh` makes "Xpenzes Local" (`com.hoshizora.xpenzes.app.local`),
a simulator app on the local test backend with made-up accounts (`../supabase/local/README.md`).

Pipe `xcodebuild` output to a log and grep it; it is very long. Gate commits on its exit code.

## Conventions

- Architecture: `@Observable` view models, one per screen. Views stay dumb.
- Navigation: `NavigationStack` + `TabView` (Home, Groups, Notifications, Settings).
- Backend: `supabase-swift` (SPM, up to next major from 2.55.7). One shared client:
  `Backend.client` in `Core/Supabase.swift`. PKCE, redirect `hoshizora-xpenzes://auth/callback`.
- Session storage: Keychain (supabase-swift default).
- Tests: Swift Testing for logic. `Fixtures` (in `XpenzesTests/`) loads `shared/fixtures/*.json`,
  which is bundled as a folder reference. Decode money fields as `String`, then `Decimal`.
- Acceptance flows: XCUITest in `XpenzesUITests/`, driven by accessibility IDs.
- Money: `Decimal` or `Int` minor units only.
- Design: `Theme.swift` mirrors `../shared/design/tokens.json`. Fonts: `Theme.body(size, weight)`
  (Outfit) and `Theme.display(size, weight)` (Cormorant Garamond). Light and dark (`specs/appearance.md`): use
  `Theme.Colors`, never a fixed color, and check new screens in both.
- Every tappable element gets an `.accessibilityIdentifier` from the feature spec.
- Localization (`specs/localization.md`): SwiftUI literals (`Text("…")`, `Button("…")`) are
  localized automatically; components take `LocalizedStringKey`. Text built in code uses
  `String(localized: "…", bundle: .ui)`. Without `bundle: .ui` it stays in the launch language
  after the in-app picker changes it. Plurals go through a helper (`L10n.acrossGroups`). Dates use
  `.locale(L10n.locale)`. Translations live in `../shared/i18n/strings.json`: build, then
  `python3 scripts/gen_strings.py` to rewrite `Resources/Localizable.xcstrings`; `--check` fails
  on a missing translation.

## Release builds (App Store / TestFlight)

1. `Secrets.xcconfig` must exist; it is read last, so it can override `Config/Base.xcconfig`.
   Someone uploading from another Apple team sets `DEVELOPMENT_TEAM = <their team>` there.
2. Raise `CURRENT_PROJECT_VERSION` (target build settings, the same number in `Xpenzes` and `XpenzesWidget`) above the highest build already in
   App Store Connect for this `MARKETING_VERSION`, or the upload is rejected.
3. Sign in with Apple is on (`APPLE_SIGN_IN_ENABLED = YES`). If a build ever turns it off, also set
   `GOOGLE_SIGN_IN_ENABLED = NO` for App Store submission (rule 4.8: Google needs Apple too).
4. Release device builds sign manually (`Config/Base.xcconfig`): identity "Apple Distribution" and
   the App Store profile **Xpenzes App Store** for `com.hoshizora.xpenzes.app`. Both must be on this
   Mac (certificate in Keychain; profile via Xcode → Settings → Accounts → Download Manual Profiles).
   The team has no registered devices, so automatic signing can't archive. The widget needs its own
   profile, **Xpenzes Widget App Store**, and both App IDs the App Group (`specs/balance-widget.md`).
5. Xcode → Product → Archive (device destination "Any iOS Device") → Distribute App →
   App Store Connect. `Xpenzes/Resources/PrivacyInfo.xcprivacy` declares the UserDefaults use;
   add an entry there if new required-reason APIs are used.

## Gotchas

- **Tab-bar IDs:** `.accessibilityIdentifier` on a SwiftUI `Tab` (or its `Label`) does not
  reliably reach the tab-bar button. `TabBarAccessibilityIDs` sets them on the `UITabBarItem`s;
  keep it when changing `RootView`. `TabNavigationUITests` catches regressions.
- xcconfig treats `//` as a comment, so URLs in `Secrets.xcconfig` are written `https:/$()/...`.
- The simulator shows a one-time "Open in Xpenzes?" prompt for `simctl openurl`; that's iOS,
  not the app.

## Verify before saying "done"

Build, run unit tests, launch on the simulator (XcodeBuildMCP if it connects, otherwise the
`simctl` commands above), walk the spec's acceptance flow (ideally as a UI test), and capture
a screenshot.
