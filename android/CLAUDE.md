# Xpenzes Android

Kotlin + Jetpack Compose. Created by `specs/00-bootstrap.md`.

## Layout

- Single module `:app`, Kotlin DSL, version catalog in `gradle/libs.versions.toml`.
- `app/src/main/java/com/hoshizora/xpenzes/`
  - `MainActivity.kt` — splash, edge-to-edge, deep-link entry (`onCreate` / `onNewIntent`).
  - `core/Supabase.kt` — shared client (`Backend.client`), `URL_SCHEME`.
  - `ui/AppRoot.kt` — `Scaffold` + bottom bar + `NavHost`.
  - `ui/theme/Theme.kt` — tokens, fonts, `XpenzesTheme`.
- `app/src/test/` — JUnit. `Fixtures` reads `../shared/fixtures/*.json` (path passed by Gradle
  as the `fixtures.dir` system property).
- `screenshots/` — acceptance-flow screenshots.

## Versions (Nov 2026)

Gradle 9.9.1, AGP 9.5.1, Kotlin 2.4.21, Compose BOM 2026.09.00, supabase-kt 3.9.0, Ktor 3.6.1,
JDK 17. `compileSdk 37` (current AndroidX requires it), `targetSdk 36`, `minSdk 26`.

## Commands

```bash
cd android
# Secrets (once): copy local.properties.example to local.properties and fill it in.
./gradlew test assembleDebug           # unit tests + debug APK
./gradlew lint                         # what CI runs too

ADB=~/Library/Android/sdk/platform-tools/adb
~/Library/Android/sdk/emulator/emulator -avd Pixel_6a -port 5556 &
$ADB -s emulator-5556 install -r app/build/outputs/apk/debug/app-debug.apk
$ADB -s emulator-5556 shell am start -n com.hoshizora.xpenzes.dev/com.hoshizora.xpenzes.MainActivity
$ADB -s emulator-5556 shell am start -a android.intent.action.VIEW -d "hoshizora-xpenzes://join/test"
$ADB -s emulator-5556 exec-out screencap -p > screenshots/<name>.png
$ADB -s emulator-5556 shell uiautomator dump /sdcard/ui.xml && $ADB -s emulator-5556 exec-out cat /sdcard/ui.xml
```

Signed-in tests: `./gradlew assembleLocal` makes "Xpenzes Local" (`com.hoshizora.xpenzes.local`), an
emulator app on the local test backend with made-up accounts (`../supabase/local/README.md`).

## Conventions

- Architecture: `ViewModel` + `StateFlow`, one per screen. Composables stay dumb.
- Navigation: Navigation Compose + bottom bar (Home, Groups, Notifications, Settings).
- Backend: `supabase-kt` (community client). One shared client. PKCE, deep link
  `hoshizora-xpenzes://auth/...`.
- Session storage: supabase-kt session manager backed by encrypted storage.
- Tests: JUnit. Fixture tests load `../shared/fixtures/*.json` and must all pass. Read money
  fields with `jsonPrimitive.content`, then `BigDecimal`. Never via `Double`.
- Money: `BigDecimal` or `Long` minor units only.
- Design: mirror `../shared/design/tokens.json` in `ui/theme/`. Light and dark (`specs/appearance.md`): use
  `XpenzesColors` where the color is drawn (never stored in a top-level `val`), never a fixed color,
  and check new screens in both.
- Every tappable element gets a `Modifier.testTag` from the feature spec.
- `applicationId` is `com.hoshizora.xpenzes`.
- Release builds must be signed with the existing upload key (kept outside git). Downloaded
  from EAS (`npx eas-cli credentials` → Android → production → Download existing keystore),
  stored at `~/keys/`, wired via `UPLOAD_*` in `local.properties`. `./gradlew bundleRelease`
  → `app/build/outputs/bundle/release/app-release.aab`, upload to Play Console.
- Play upload without the console: `python3 scripts/play_upload.py tracks` checks access and lists
  the testing tracks, `... upload <aab> --track <name> --notes "…"` releases to one. Needs the
  service account key at `~/keys/xpenzes-play-upload.json` (outside git, never print it); without
  it the owner uploads by hand. It refuses production.
- `versionCode` must increase with every Play upload (native started at 10).
- Localization (`specs/localization.md`): text the app shows goes through
  `str(R.string.x, args…)` / `strPlural(R.plurals.x, n)` (`core/l10n/AppStrings.kt`), which reads
  the current activity's language, so build strings when they are shown (getters, not stored
  `val`s or `const`s in objects / enums). Dates use `.withLocale(AppStrings.locale)`. Never edit
  `res/values*/strings.xml`: add the English text and translations to
  `../shared/i18n/strings.json`, use `R.string.<name>` (name = the English slug, see
  `scripts/gen_strings.py`), then `python3 scripts/gen_strings.py` (`--check` fails on a missing or
  stale entry). JVM tests get the English text. The language choice is `core/l10n/AppLanguage.kt`
  (LocaleManager on 13+, prefs + `attachBaseContext` below).

## Gotchas

- **Debug builds are `com.hoshizora.xpenzes.dev` ("Xpenzes Dev")** so they install beside the
  store app (the Expo release, signed with the upload key) on emulators and real phones. Release
  builds are `com.hoshizora.xpenzes`. Launch with
  `am start -n com.hoshizora.xpenzes.dev/com.hoshizora.xpenzes.MainActivity`. Both apps claim the
  `hoshizora-xpenzes://` scheme, so Android may ask which one opens a link.
- `testTagsAsResourceId` is enabled on the root `Scaffold`. Without it, test tags are invisible
  to UiAutomator / mobile-mcp. Content in a new `Dialog` or `Popup` needs it set again.
- A freshly booted emulator can go to sleep and give all-black screenshots. Run
  `adb shell input keyevent KEYCODE_WAKEUP` and `adb shell svc power stayon true`.
- Lint `ObsoleteSdkInt` on `mipmap-anydpi-v26`: leave it. Renaming the folder breaks AAPT.

## Verify before saying "done"

`./gradlew test`, `./gradlew assembleDebug`, install on the emulator, walk the spec's
acceptance flow (mobile-mcp if it connects, otherwise `adb` + `uiautomator dump` by resource-id),
and capture a screenshot.
