#!/bin/sh
# Developer OS 2.1: build the newest Xcode project in the Mac work folder with the free
# personal team from the Xcode Apple ID session. Xcode signs the app. Output is an unsigned IPA
# wrapper for zsign (vibe-sign-ipa.sh).
set -eu
WORK="${1:-$HOME/Henge}"
OUT="${2:-$HOME/Henge}"
TEAM="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*Apple Development: .* (\([A-Z0-9][A-Z0-9]*\)).*/\1/p' | head -1)"
if [ -z "$TEAM" ]; then
  echo "MESSAGE=No Apple Development signing team was found. Sign in to Xcode with your Apple ID in Developer OS Settings first, then try again."
  exit 2
fi
echo "TEAM_ID=$TEAM"
PROJ="$(find "$WORK" -maxdepth 3 -name '*.xcodeproj' -not -path '*/.vibe-build/*' 2>/dev/null | head -1)"
if [ -z "$PROJ" ]; then
  echo "MESSAGE=No Xcode project was found in the Mac work folder. Ask the agent to make a small test app first."
  exit 3
fi
NAME="$(basename "$PROJ" .xcodeproj)"
DERIVED="$(dirname "$PROJ")/.vibe-build"
echo "Building $NAME with Xcode. This can take several minutes."
if ! xcodebuild -project "$PROJ" -scheme "$NAME" -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$DERIVED" DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates build >/tmp/vibe-xcodebuild.log 2>&1; then
  echo "MESSAGE=Xcode could not build and sign the app. The build log is at /tmp/vibe-xcodebuild.log in the Mac."
  exit 4
fi
APP="$(find "$DERIVED/Build/Products/Release-iphoneos" -maxdepth 1 -name '*.app' 2>/dev/null | head -1)"
if [ -z "$APP" ]; then
  echo "MESSAGE=Xcode finished, but it made no app."
  exit 5
fi
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist" 2>/dev/null || true)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist" 2>/dev/null || true)"
TITLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$APP/Info.plist" 2>/dev/null || /usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$APP/Info.plist" 2>/dev/null || true)"
[ -n "$VERSION" ] || VERSION=1.0
[ -n "$TITLE" ] || TITLE="$NAME"
echo "BUNDLE_ID=$BUNDLE_ID"
echo "BUNDLE_VERSION=$VERSION"
echo "APP_NAME=$TITLE"
mkdir -p "$OUT"
STAGE="$(mktemp -d)"
mkdir -p "$STAGE/Payload"
cp -R "$APP" "$STAGE/Payload/"
rm -f "$OUT/DeveloperOS-test-unsigned.ipa"
( cd "$STAGE" && zip -qry "$OUT/DeveloperOS-test-unsigned.ipa" Payload )
rm -rf "$STAGE"
echo "UNSIGNED_IPA=$OUT/DeveloperOS-test-unsigned.ipa"
echo "MESSAGE=Xcode built and signed $TITLE."
