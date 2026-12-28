# Bootstrap: create the two native projects

Status: DONE (2026-11-17)
Run this in Claude Code **on the Mac** (needs Xcode, Android Studio/SDK, a booted iOS
simulator and an Android emulator). This is the first task after the repo restructure.

## Purpose
Create empty but runnable iOS and Android apps with the right identity, the Supabase client
wired up, the theme, and fixture tests passing. No features yet.

## Identity (Android matches the shipped Expo app; iOS is a new App Store app)
- iOS bundle ID: `com.hoshizora.xpenzes.app` (changed 2026-11-26: the Expo app's App ID
  `com.hoshizora.xpenzes` is held by another Apple team, so the native iOS app is a new App Store app)
- Android applicationId: `com.hoshizora.xpenzes` (same as the Expo app, so it ships as an update)
- Display name: `Xpenzes`
- URL scheme: `hoshizora-xpenzes` (auth callback `hoshizora-xpenzes://auth/callback`,
  invites `hoshizora-xpenzes://join/<code>`)
- Portrait only, light and dark appearance (`appearance.md`; dark only until Beta 7), dark background `#0b0c1a`
- Android `versionCode` > 3. iOS build number above the last EAS build
  (check App Store Connect / `eas build:list`).
- Icons and splash: reuse `legacy-expo/assets/` (`icon.png`, `adaptive-icon.png`,
  `adaptive-icon-monochrome.png`, `splash-icon.png`).

## Rules
- Use the current stable Xcode / Swift / Kotlin / AGP / Compose / supabase-swift / supabase-kt
  versions. Look the versions up; do not guess from memory.
- Secrets: read Supabase URL + publishable key from `ios/Secrets.xcconfig` and
  `android/local.properties` (both git-ignored). Commit `.example` versions of each.
  Values are in `legacy-expo/.env.local`.

## iOS (`ios/`)
1. SwiftUI app target `Xpenzes`, plus a unit-test target. iPhone only for the first
   public release (2026-12-28): no iPad layout has been tested, and iPad support needs its own App Store
   screenshots. An iPad runs the iPhone app in its compatibility window. (Legacy had `supportsTablet: true`.)
2. Add `supabase-swift` via Swift Package Manager. One shared client.
3. `Theme.swift` mirroring `shared/design/tokens.json`. Bundle Outfit and Cormorant Garamond
   fonts (OFL; download from Google Fonts) and register them in Info.plist.
4. Register the URL scheme. Camera and photo-library usage strings copied from
   `legacy-expo/app.json`.
5. Root view: `TabView` with four placeholder tabs (Home, Groups, Notifications, Settings).
6. Fixture test harness: a test that loads every file in `shared/fixtures/` (add the folder
   to the test bundle as a folder reference) so later logic ports just add assertions.
7. Verify: build, tests pass, app launches on the simulator, screenshot.

## Android (`android/`)
1. Single-module Compose app, Kotlin DSL Gradle, version catalog. Pick minSdk per current
   supabase-kt requirements (26 or higher).
2. Add supabase-kt modules (auth, postgrest, realtime, storage, functions) + a Ktor engine.
3. `ui/theme/` mirroring `shared/design/tokens.json`, fonts in `res/font`.
4. Intent filter for the `hoshizora-xpenzes` scheme. Camera permission.
5. `Scaffold` with a bottom bar and four placeholder destinations.
6. Fixture test harness: unit tests read `../shared/fixtures/*.json` from the repo.
7. Verify: `./gradlew test assembleDebug`, install on the emulator, screenshot.

## CI
GitHub Actions: iOS build + tests on a macOS runner, Android `test` + `lint` on Ubuntu,
legacy `npm test` on Ubuntu. Run on every PR.

## Parity checklist
- [x] iOS builds, tests pass, launches with four tabs
- [x] Android builds, tests pass, launches with four tabs
- [x] Opening `hoshizora-xpenzes://join/test` brings each app to the foreground
- [x] `ios/CLAUDE.md` and `android/CLAUDE.md` updated with the real build/test commands

Tab accessibility IDs (shared): `tab_home`, `tab_groups`, `tab_notifications`, `tab_settings`.
Placeholder screens: `home_screen`, `groups_screen`, `notifications_screen`, `settings_screen`.

## Notes from the build
- Android needs `compileSdk 37`: current AndroidX (Compose BOM 2026.09) requires it.
  `targetSdk` stays 36.
- iOS build number / Android `versionCode` are both set to 4. iOS was not checked against
  App Store Connect / `eas build:list` (no Apple developer account, and `eas` isn't installed).
  Re-check before the first App Store upload.
- CI (`.github/workflows/ci.yml`) is written but has not run on GitHub yet.
