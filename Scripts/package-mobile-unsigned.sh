#!/bin/bash
# Wraps the unsigned iOS archive into the IPA this fork installs: the archived app goes into a Payload folder,
# checked first for what a signed release would also insist on (an arm64 device slice, the embedded JVM's
# exported jimage entry point, no weak imports). Signing is left to whoever installs it.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIVE="${1:?usage: Scripts/package-mobile-unsigned.sh <TVBox-iOS.xcarchive>}"
APP="$ARCHIVE/Products/Applications/TVBox-iOS.app"
INFO="$APP/Info.plist"
test -d "$APP" || { echo "missing archived app: $APP" >&2; exit 1; }

EXECUTABLE=$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$INFO")
BINARY="$APP/$EXECUTABLE"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$INFO")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$INFO")
BUNDLE=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$INFO")

[ "$(lipo -archs "$BINARY")" = arm64 ] || { echo "TVBox-iOS is not an arm64 device build" >&2; exit 1; }
nm -gU "$BINARY" | awk '$NF == "_JIMAGE_Open" { found=1 } END { exit !found }' ||
  { echo "TVBox-iOS does not export JIMAGE_Open" >&2; exit 1; }
Scripts/check-weak-imports.sh "$BINARY"

OUT="$PWD/build/package/iOS"
mkdir -p "$OUT"
STAGE=$(mktemp -d "$OUT/.package.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
ditto "$APP" "$STAGE/Payload/TVBox-iOS.app"

IPA="$OUT/Yingxia-$VERSION-$BUILD-iOS-unsigned.ipa"
rm -f "$IPA" "$IPA.sha256"
(cd "$STAGE" && ditto -c -k --sequesterRsrc --keepParent Payload "$IPA")
unzip -tqq "$IPA"

NAME=$(basename "$IPA")
(cd "$OUT" && shasum -a 256 "$NAME" > "$NAME.sha256")
printf '%s %s %s %s\n' "$BUNDLE" "$VERSION" "$BUILD" "$NAME"
