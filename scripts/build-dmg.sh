#!/bin/bash
# Builds Agent Notch (Release, universal), signs it ad hoc and packs it into a DMG with a checksum.
# Usage: scripts/build-dmg.sh <version>   (e.g. 0.1.0). Only Apple tools: xcodebuild, codesign, hdiutil, shasum.
set -euo pipefail
VERSION="${1:?usage: scripts/build-dmg.sh <version>}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: invalid version: $VERSION" >&2; exit 1; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/release"; DERIVED="$OUT/DerivedData"; STAGING="$OUT/dmg-root"
PACKAGES="${SOURCE_PACKAGES_DIR:-$OUT/SourcePackages}"
APP_NAME="Agent Notch"; BUNDLE_ID="com.agentnotch.app"
APP="$DERIVED/Build/Products/Release/$APP_NAME.app"
DMG="$OUT/AgentNotch-$VERSION.dmg"
PB=/usr/libexec/PlistBuddy
rm -rf "$DERIVED" "$STAGING" "$DMG" "$DMG.sha256"; mkdir -p "$OUT"
xcodebuild build -project "$ROOT/boringNotch.xcodeproj" -scheme boringNotch -configuration Release \
  -destination "generic/platform=macOS" -derivedDataPath "$DERIVED" \
  -clonedSourcePackagesDirPath "$PACKAGES" -onlyUsePackageVersionsFromResolvedFile \
  -skipMacroValidation -skipPackagePluginValidation \
  ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=
# Checks: identity, version, architectures, signature
[ "$($PB -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")" = "$BUNDLE_ID" ] \
  || { echo "error: unexpected bundle identifier" >&2; exit 1; }
[ "$($PB -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" = "$VERSION" ] \
  || { echo "error: MARKETING_VERSION does not match $VERSION" >&2; exit 1; }
EXEC="$($PB -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/$EXEC")"
[[ "$ARCHS" == *arm64* && "$ARCHS" == *x86_64* ]] || { echo "error: not universal: $ARCHS" >&2; exit 1; }
codesign --verify --deep --strict --verbose=2 "$APP"
# Capture first: "codesign | grep -q" can end with SIGPIPE (141) under pipefail, once grep has matched.
SIGN_INFO="$(codesign -dv "$APP" 2>&1)"
grep -q 'Signature=adhoc' <<<"$SIGN_INFO" || { echo "error: app is not ad-hoc signed" >&2; exit 1; }
grep -q 'flags=.*runtime' <<<"$SIGN_INFO" || { echo "error: hardened runtime flag missing" >&2; exit 1; }
ENTITLEMENTS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)"
grep -q 'com.apple.security.automation.apple-events' <<<"$ENTITLEMENTS" \
  || { echo "error: apple-events entitlement missing" >&2; exit 1; }
if $PB -c 'Print :SUPublicEDKey' "$APP/Contents/Info.plist" >/dev/null 2>&1; then echo "error: SUPublicEDKey present" >&2; exit 1; fi
# DMG: app + /Applications link
mkdir -p "$STAGING"
ditto "$APP" "$STAGING/$APP_NAME.app"
ln -s /Applications "$STAGING/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG"
hdiutil verify "$DMG"
( cd "$OUT" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256" )
rm -rf "$STAGING"
echo "DMG: $DMG"; cat "$DMG.sha256"
