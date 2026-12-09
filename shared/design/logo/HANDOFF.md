# New app icon: Hoshizora eclipse (S1 · JWST)

Replace the current Xpenzes app icon (the split coin with the four-point star) with the new eclipse mark on both platforms.

The design is final, so do not redraw or restyle it. Everything you need is in `shared/design/logo/`.

## Files in `shared/design/logo/`

| File | What it is | Use |
|---|---|---|
| `icon.png` | 1024×1024 full-bleed app icon, RGB, no alpha, no rounded corners | iOS `AppIcon.appiconset/icon.png` (the OS applies the mask) |
| `ic_launcher_foreground.png` | 432×432 transparent adaptive-icon foreground. The mark sits inside the 66dp safe zone. | Android `res/drawable-nodpi/ic_launcher_foreground.png` |
| `ic_launcher_monochrome.png` | 432×432 white silhouette, same placement | Android `res/drawable-nodpi/ic_launcher_monochrome.png` (themed icons, Android 13+) |
| `app-icon.svg`, `android-foreground.svg`, `android-monochrome.svg` | Vector sources of the three PNGs above | Keep as the masters. Do not ship them. |
| `mark-on-night.svg`, `mark-on-white.svg`, `mark-mono.svg` | Flat logo mark without glow, for in-app use, splash screens or the website | Optional, see step 4 |
| `app-icon-1024.png` | Same as `icon.png`, with alpha | Reference only |

Palette, unchanged from `shared/design/tokens.json`: background `#0b0c1a`, accent `#7c9ef8`, white.

## Steps

1. **Branch.** Create `chore/new-app-icon` from `main`, not from `feat/group-chat`. This is one small PR.
2. **iOS.** Copy `shared/design/logo/icon.png` over `ios/Xpenzes/Resources/Assets.xcassets/AppIcon.appiconset/icon.png`. Keep `Contents.json` as it is, unless it references other sizes or variants that now need updating. It must stay a single 1024 universal icon. If the asset catalog has dark or tinted variants, point them at the same file for now.
3. **Android.** Copy `ic_launcher_foreground.png` and `ic_launcher_monochrome.png` over the two files in `android/app/src/main/res/drawable-nodpi/`. `mipmap-anydpi-v26/ic_launcher.xml` already wires up background, foreground and monochrome, so leave it alone. Check that `@color/background` is `#0b0c1a`. If any legacy `mipmap-*dpi/ic_launcher*.png` or `ic_launcher_round` files exist for pre-API-26 devices, regenerate them from `app-icon.svg` (round versions get a circular crop).
4. **Optional, ask first.** If the splash screen or any in-app screen shows the old logo, list where, and propose swapping in `mark-on-night.svg`. Don't change those screens in this PR without asking.
5. **Don't touch** bundle IDs, the applicationId, version numbers or anything listed under "App identity" in `CLAUDE.md`.
6. **Verify.** Build and run on the iOS simulator and the Android emulator. Screenshot the home screen icon on each platform, and on Android also with themed icons on. Put the screenshots in the PR description. This is a small asset-only change, so the `feature-tester` subagent isn't needed unless you touched code.
7. **PR.** Title it "New app icon: Hoshizora eclipse". Don't bump versions; that happens with the next build.
