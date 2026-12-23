#!/bin/bash
# "Xpenzes Local": a simulator app that talks to the local test backend (supabase/local/README.md).
#   ios/scripts/local-app.sh                      build Debug for the simulator, then convert it
#   ios/scripts/local-app.sh path/to/Xpenzes.app  convert a simulator build you already have
# Writes ios/build/local/Xpenzes.app. The input app and the project stay as they are: the local address
# exists only in this copy, so no Debug, Release or Archive build can pick it up. The copy has its own
# bundle ID, so it installs beside the normal app and leaves that sign-in alone.
set -euo pipefail
IOS=$(cd "$(dirname "$0")/.." && pwd)
OUT=$IOS/build/local/Xpenzes.app
ID=com.hoshizora.xpenzes.app
URL=http://127.0.0.1:54321
KEY=sb_publishable_ACJWlzQHlZjBrEguHvfOxg_3BJgxAaH   # the same in every local Supabase, not a secret
die() { echo "local-app.sh: $*" >&2; exit 1; }

APP=${1:-}
if [ -z "$APP" ]; then
  mkdir -p "$IOS/build"
  xcodebuild build -project "$IOS/Xpenzes.xcodeproj" -scheme Xpenzes -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$IOS/build" \
    ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" >"$IOS/build/local-app.log" 2>&1 \
    || { grep -E 'error:|FAILED' "$IOS/build/local-app.log" >&2; die "build failed, see ios/build/local-app.log"; }
  APP=$IOS/build/Build/Products/Debug-iphonesimulator/Xpenzes.app
fi

get() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Info.plist" 2>/dev/null; }
put() { plutil -replace "$2" "$3" "$4" "$1/Info.plist"; }
[ "$(get "$APP" CFBundleIdentifier)" = "$ID" ] || die "$APP is not an Xpenzes build"
[ "$(get "$APP" DTPlatformName)" = iphonesimulator ] || die "only simulator builds can be converted"

rm -rf "$OUT"; mkdir -p "$(dirname "$OUT")"; cp -R "$APP" "$OUT"
put "$OUT" SupabaseURL -string "$URL"
put "$OUT" SupabasePublishableKey -string "$KEY"
put "$OUT" CFBundleDisplayName -string "Xpenzes Local"
put "$OUT" NSAppTransportSecurity -json '{"NSAllowsLocalNetworking":true}'

# An extension's bundle ID must start with the app's. Sign inside out, keeping the entitlements.
for b in "$OUT"/PlugIns/*.appex "$OUT"; do
  [ -d "$b" ] || continue
  old=$(get "$b" CFBundleIdentifier)
  put "$b" CFBundleIdentifier -string "$ID.local${old#"$ID"}"
  codesign --force --sign - --preserve-metadata=entitlements,flags "$b"
done
echo "$OUT"
echo "Bundle ID $ID.local. Install: xcrun simctl install <udid> $OUT"
