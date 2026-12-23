#!/bin/zsh
# Builds MacBox for iOS and writes ~/Desktop/MacBox-1.0.0-unsigned.ipa.
# Unsigned build, then signed ad hoc inside out with the entitlements file named by the
# HENGE_ENTITLEMENTS environment variable (default MacBox/Henge.personal.entitlements, which a
# free Apple ID can re-sign). The sideloader (SideStore, AltStore, Red Store, Impactor) re-signs
# it with the user's own certificate and keeps the entitlements it can.
# When MACBOX_SIGN_INSTALL=1 (tools/build_macbox.sh sets it on a Mac), after the unsigned IPA
# this script runs tools/install_macbox_device.sh. That step signs MacBox with the Apple ID
# team already in Xcode (automatic signing, -allowProvisioningUpdates) and installs the
# signed app on the connected iPhone over USB, or over Wi-Fi when MACBOX_REFRESH=1.
# GitHub Actions leaves the variable unset and
# only makes the unsigned IPA.
# --trollstore strips the entitlements TrollStore bans under PPL/TXM and writes a .tipa.
# On failure it prints the error lines, the linker lines and the last 40 lines of the xcodebuild
# log, so the reason is readable without opening build.log.
set -e
IOS="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(cd "$IOS/../.." && pwd)"
TROLLSTORE=false
[ "$1" = "--trollstore" ] && TROLLSTORE=true
OUT="${MACBOX_IPA_OUT:-$HOME/Desktop/MacBox-1.0.0-unsigned.ipa}"
[ "$TROLLSTORE" = true ] && OUT="$HOME/Desktop/MacBox-1.0.0-unsigned.tipa"
[ -d "$ROOT/ios/deps/StikJIT.xcframework" ] || ( cd "$ROOT" && zsh ios/scripts/fetch_deps.sh )
cd "$IOS"
xcodegen generate >/dev/null
DD="$IOS/build/DerivedData"
mkdir -p "$IOS/build"
xcodebuild -project MacBox.xcodeproj -scheme MacBox -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build > "$DD.buildlog" 2>&1 || {
    # Never package what an older build left behind.
    grep -E "error:|BUILD|Undefined symbols|duplicate symbol|ld:|referenced from|symbols? not found|framework not found|library not found|Could not find" "$DD.buildlog" | sort -u | tail -80
    echo "==> last 40 lines of the xcodebuild log:" >&2
    tail -40 "$DD.buildlog" >&2
    echo "==> the build failed; nothing packaged" >&2
    exit 1
}
grep -E "BUILD" "$DD.buildlog" || true
APP="$DD/Build/Products/Release-iphoneos/MacBox.app"
rc=0
for f in "$APP/MacBox" "$APP/henge-jit.js" "$APP/henge-agent.gz" "$APP/vibe-agent.gz" \
         "$APP/PlugIns/MacBoxJITHelper.appex/MacBoxJITHelper" \
         "$APP/Frameworks/StikJIT.framework/StikJIT" "$APP/Frameworks/StikJIT.framework/Info.plist"; do
    if [ -f "$f" ]; then printf "  ok       %s\n" "${f#$APP/}"; else echo "  MISSING  ${f#$APP/}" >&2; rc=1; fi
done
[ $rc -eq 0 ] || { echo "==> bundle is not installable; refusing to package" >&2; exit 1; }

STAGE="$(mktemp -d "$DD/stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
cp -R "$APP" "$STAGE/Payload/"
ENT="$STAGE/entitlements.plist"
# HENGE_ENTITLEMENTS picks another file, as for xcodebuild (MacBox/Henge.personal.entitlements for a free team).
cp "$IOS/${HENGE_ENTITLEMENTS:-MacBox/Henge.personal.entitlements}" "$ENT"
# SideSign (SideStore, AltStore, Red Store) swaps the prefix before the first dot of each
# keychain-access-groups entry for the signer's team ID. Xcode expands $(AppIdentifierPrefix)
# itself, but the ad-hoc signing here does not, so use a placeholder that SideSign turns into
# the real team-prefixed group when the sideloader signs the IPA.
perl -pi -e 's/\$\(AppIdentifierPrefix\)/MBOXTEAM./g' "$ENT"
BANNED_KEYS=("com.apple.private.cs.debugger" "dynamic-codesigning" "com.apple.private.skip-library-validation")
if [ "$TROLLSTORE" = true ]; then for k in "${BANNED_KEYS[@]}"; do plutil -remove "$k" "$ENT" 2>/dev/null || true; done; fi
SAPP="$STAGE/Payload/MacBox.app"
plutil -insert HengeBuildCommit -string "$(git -C "$ROOT" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)" "$SAPP/Info.plist"
plutil -insert HengeBuildDate -string "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$SAPP/Info.plist"
# Apple's boot ROM is fetched on the device (BootROM.swift) and must never ship. An older build folder can still
# hold a copy from when the app bundled it, so it goes, and nothing is packaged if any is left.
rm -f "$SAPP/AVPBooter.vmapple2.bin"
if [ -n "$(find "$STAGE" -iname 'AVPBooter*' -o -iname 'AVPSEPBooter*')" ]; then
  echo "Apple's boot ROM is in the app: not packaging." >&2
  exit 1
fi
sign() { codesign --force --sign - --timestamp=none "$@"; }
for fw in "$SAPP"/Frameworks/*.framework; do [ -d "$fw" ] && sign "$fw"; done
for ex in "$SAPP"/PlugIns/*.appex; do [ -d "$ex" ] && sign "$ex"; done
sign --entitlements "$ENT" "$SAPP"
EMBEDDED=$(codesign -d --entitlements - "$SAPP" 2>&1 || true)
# Every key the entitlements file asks for must be in the signature.
for k in $(plutil -convert json -o - "$ENT" | python3 -I -c 'import json, sys; print(" ".join(json.load(sys.stdin)))'); do
    grep -q "$k" <<< "$EMBEDDED" || { echo "==> $k did not embed; refusing to package" >&2; exit 1; }
done
( cd "$STAGE" && zip -qry "$STAGE/package.tmp" Payload )
mv -f "$STAGE/package.tmp" "$OUT" # atomic: a half-written IPA never sits where the good one was
echo "IPA ready: $OUT ($(du -h "$OUT" | cut -f1))"

# Full Mac build: sign with the Xcode team and install on the connected iPhone over USB.
if [ "${MACBOX_SIGN_INSTALL:-0}" = "1" ]; then
    sign_rc=0
    bash "$ROOT/tools/install_macbox_device.sh" || sign_rc=$?
    if [ "$sign_rc" -eq 0 ]; then
        exit 0
    fi
    # A free Personal Team profile may refuse the debugging memory limit. If so, sign
    # again without that key so the build still works, and show what Xcode said.
    ILOG="${MACBOX_DEVICE_LOG:-$ROOT/build/install-device.log}"
    ENT_FILE="$IOS/MacBox/Henge.personal.entitlements"
    DEBUG_KEY="com.apple.developer.kernel.increased-debugging-memory-limit"
    refused=false
    if [ -f "$ILOG" ] && grep -qiE "increased-debugging-memory-limit|entitlement|provisioning profile" "$ILOG" 2>/dev/null; then
        refused=true
    fi
    if [ "$refused" = true ] && [ -f "$ENT_FILE" ] && grep -q "$DEBUG_KEY" "$ENT_FILE" 2>/dev/null; then
        echo "Xcode refused the debugging memory limit. Xcode said:"
        grep -iE "error:|increased-debugging-memory-limit|entitlement|provisioning profile" "$ILOG" 2>/dev/null | tail -n 10 || true
        mkdir -p "$IOS/build"
        saved_ent="$(mktemp "$IOS/build/Henge.personal.saved.XXXXXX")"
        if cp "$ENT_FILE" "$saved_ent" && plutil -remove "$DEBUG_KEY" "$ENT_FILE" >/dev/null 2>&1; then
            echo "Removing $DEBUG_KEY for this signing and trying again without it."
            if bash "$ROOT/tools/install_macbox_device.sh"; then
                retry_rc=0
            else
                retry_rc=$?
            fi
            cp "$saved_ent" "$ENT_FILE"
            rm -f "$saved_ent"
            if [ "$retry_rc" -eq 0 ]; then
                echo "Signed without the debugging memory limit. The normal increased memory limit is still on, and the build still works."
                exit 0
            fi
            exit "$retry_rc"
        fi
        rm -f "$saved_ent"
    fi
    exit "$sign_rc"
fi
