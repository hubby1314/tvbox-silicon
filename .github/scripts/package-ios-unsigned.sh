#!/bin/bash
# Wrap an unsigned iOS archive into the IPA this fork installs, in the layout the official AltStore source reads
# (Scripts/make-altstore-source.py: build/release-apple/<version>/Yingxia-<version>-ios.ipa, one Payload folder
# holding the archived app). It stops on what a signed release would also insist on (an arm64 device slice, the
# embedded JVM's exported jimage entry point, no weak imports, a widget extension that matches the app), on what
# a sideload signer chokes on, and reads the finished IPA back the way make-altstore-source.py does: one Payload
# app, unsigned, and the archive's version, build and bundle ID. Signing is left to whoever installs it: the
# release IPA is unsigned, and AltStore adds its own entitlements when it signs.
# Usage: package-ios-unsigned.sh <TVBox-iOS.xcarchive>
set -euo pipefail
cd "$(dirname "$0")/../.."

ARCHIVE="${1:?usage: package-ios-unsigned.sh <TVBox-iOS.xcarchive>}"
APP="$ARCHIVE/Products/Applications/TVBox-iOS.app"
INFO="$APP/Info.plist"
test -d "$APP" || { echo "missing archived app: $APP" >&2; exit 1; }

EXECUTABLE=$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$INFO")
BINARY="$APP/$EXECUTABLE"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$INFO")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$INFO")
BUNDLE=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$INFO")
MINIMUM_OS=$(/usr/libexec/PlistBuddy -c 'Print MinimumOSVersion' "$INFO")
GROUP=$(/usr/libexec/PlistBuddy -c 'Print YingxiaAppGroup' "$INFO" 2>/dev/null || echo none)

# project.yml builds TVBox-iOS with ARCHS: arm64, so any other slice is a simulator or universal archive.
[ "$(lipo -archs "$BINARY")" = arm64 ] || { echo "TVBox-iOS is not an arm64 device build" >&2; exit 1; }
# The embedded JVM finds JIMAGE_Open and the JNI_OnLoad_* functions with dlsym, so a binary stripped of its
# global symbols crashes the first time a Java source starts (TestFlight 1.7.7, builds 25-27; STRIP_STYLE in
# project.yml keeps them). No grep -q: with pipefail, nm would die of SIGPIPE when grep quit early.
nm -gU "$BINARY" | awk '$NF == "_JIMAGE_Open" { found=1 } END { exit !found }' ||
  { echo "TVBox-iOS does not export JIMAGE_Open: its global symbols were stripped" >&2; exit 1; }
# Early OS 27.2 betas crash at launch on back-deployed Foundation symbols (TestFlight 51/52).
Scripts/check-weak-imports.sh "$BINARY"

# The widget extension shares the app's App Group and is signed with it (project.yml's YingxiaWidgets-iOS), so
# its bundle ID is the app's plus .widgets and its version and build are the app's, as
# Scripts/testflight-upload.sh insists for the App Store export.
APPEX="$APP/PlugIns/YingxiaWidgets.appex"
test -d "$APPEX" || { echo "missing the widget extension $APPEX" >&2; exit 1; }
APPEX_INFO="$APPEX/Info.plist"
got="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APPEX_INFO") $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APPEX_INFO") $(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$APPEX_INFO")"
want="$BUNDLE.widgets $VERSION $BUILD"
[ "$got" = "$want" ] || { echo "widget extension is \"$got\", expected \"$want\"" >&2; exit 1; }
Scripts/check-weak-imports.sh "$APPEX/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$APPEX_INFO")"

# One pass over the bundle. Sideload signers read every file that starts with CAFEBABE as a fat Mach-O and fail,
# which is why Scripts/package-apple-runtime.sh links the JDK's classes into one jimage instead of shipping the
# exploded module folders; a stray .class file breaks the install the same way. The Mach-O count is what a signer
# has to walk: the Python runtime's frameworks, NodeMobile and the JVM's libraries are all unsigned here, and
# Scripts/package-mac-release.sh signs its nested binaries inside-out for the same reason.
count=0
while IFS= read -r -d '' f; do
  if file -b "$f" | grep -q '^Mach-O'; then
    count=$((count + 1))
    continue
  fi
  if [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = cafebabe ]; then
    echo "${f#"$APP/"} starts with CAFEBABE: a sideload signer reads it as a fat Mach-O and fails" >&2
    exit 1
  fi
done < <(find "$APP" -type f -print0)

# The archive may sit in this folder too, so only the files this script writes are replaced.
OUT="$PWD/build/release-apple/$VERSION"
IPA="$OUT/Yingxia-$VERSION-ios.ipa"
mkdir -p "$OUT"
rm -f "$IPA" "$OUT/SHA256SUMS.txt"
STAGE=$(mktemp -d "$OUT/.package.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
ditto "$APP" "$STAGE/Payload/TVBox-iOS.app"
(cd "$STAGE" && ditto -c -k --sequesterRsrc --keepParent Payload "$IPA")

# Read the IPA back the way Scripts/make-altstore-source.py does, so the file people install is the one checked
# above: one Payload app, no signature, and the archive's bundle ID, version and build. MinimumOSVersion is what
# the source records as minOSVersion.
names=$(unzip -Z1 "$IPA")
[ "$(printf '%s\n' "$names" | grep -c '^Payload/[^/]*\.app/Info\.plist$')" = 1 ] ||
  { echo "$IPA does not hold a single Payload/*.app/Info.plist" >&2; exit 1; }
if printf '%s\n' "$names" | grep -q '^Payload/[^/]*\.app/_CodeSignature/CodeResources$'; then
  echo "$IPA is signed; publish the unsigned release IPA" >&2
  exit 1
fi
unzip -q -o "$IPA" 'Payload/TVBox-iOS.app/Info.plist' -d "$STAGE/read"
READ="$STAGE/read/Payload/TVBox-iOS.app/Info.plist"
got="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$READ") $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$READ") $(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$READ")"
want="$BUNDLE $VERSION $BUILD"
[ "$got" = "$want" ] || { echo "$IPA is \"$got\", expected \"$want\"" >&2; exit 1; }
[ "$(/usr/libexec/PlistBuddy -c 'Print MinimumOSVersion' "$READ")" = "$MINIMUM_OS" ] ||
  { echo "$IPA has no MinimumOSVersion, which the AltStore source records" >&2; exit 1; }

(cd "$OUT" && shasum -a 256 "$(basename "$IPA")" > SHA256SUMS.txt)
echo "$count unsigned Mach-O files inside the app"
echo "$BUNDLE $VERSION ($BUILD), iOS $MINIMUM_OS and up, App Group $GROUP: $IPA"
