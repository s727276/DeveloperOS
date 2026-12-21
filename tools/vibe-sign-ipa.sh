#!/bin/sh
# Developer OS 2.1: zsign the built app or unsigned IPA into a signed IPA.
# Uses the Apple Development certificate and provisioning profile that Xcode made with the
# user's free personal team. Usage: sh vibe-sign-ipa.sh <app or ipa> <output signed ipa>
set -eu
SRC="${1:-}"
OUT="${2:-}"
if [ -z "$SRC" ] || [ -z "$OUT" ]; then
  echo "MESSAGE=The sign step needs an app and an output file name."
  exit 1
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
if [ -d "$SRC" ]; then
  APP="$SRC"
else
  unzip -q "$SRC" -d "$TMP/in" || { echo "MESSAGE=The unsigned IPA could not be opened."; exit 2; }
  APP="$(find "$TMP/in/Payload" -maxdepth 1 -name '*.app' 2>/dev/null | head -1)"
fi
if [ -z "${APP:-}" ] || [ ! -d "$APP" ]; then
  echo "MESSAGE=No app bundle was found to sign."
  exit 2
fi
PROFILE="$APP/embedded.mobileprovision"
if [ ! -f "$PROFILE" ]; then
  PROFILE="$(ls -t "$HOME/Library/MobileDevice/Provisioning Profiles"/*.mobileprovision 2>/dev/null | head -1 || true)"
fi
if [ -z "${PROFILE:-}" ] || [ ! -f "$PROFILE" ]; then
  echo "MESSAGE=No provisioning profile was found. Sign in to Xcode with your Apple ID and build again."
  exit 3
fi
P12="$TMP/cert.p12"
PASS="$(openssl rand -hex 16)"
if ! security export -t identities -f pkcs12 -P "$PASS" -k "$HOME/Library/Keychains/login.keychain-db" -o "$P12" >/dev/null 2>&1; then
  echo "MESSAGE=The Apple Development certificate could not be exported from the Mac keychain. Sign in to Xcode again, then try again."
  exit 4
fi
ZSIGN="$(command -v zsign || true)"
if [ -z "$ZSIGN" ] && command -v brew >/dev/null 2>&1; then
  brew install zsign >/tmp/vibe-zsign-install.log 2>&1 || true
  ZSIGN="$(command -v zsign || true)"
fi
if [ -z "$ZSIGN" ]; then
  echo "MESSAGE=zsign is not installed in the Mac. Ask the agent to install zsign, approve it in the install card, then try again."
  exit 5
fi
rm -f "$OUT"
if ! "$ZSIGN" -k "$P12" -p "$PASS" -m "$PROFILE" -o "$OUT" "$APP" >/tmp/vibe-zsign.log 2>&1; then
  echo "MESSAGE=zsign could not sign the app. The log is at /tmp/vibe-zsign.log in the Mac."
  exit 6
fi
if [ ! -f "$OUT" ]; then
  echo "MESSAGE=zsign finished, but it made no signed IPA."
  exit 6
fi
echo "SIGNED_IPA=$OUT"
echo "MESSAGE=zsign signed the IPA."
