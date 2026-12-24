#!/bin/bash
# Sign MacBox with the Apple ID team already signed in to Xcode, and install it on the
# connected iPhone over USB, or refresh the installed app on the paired iPhone over Wi-Fi.
# Usage: bash tools/install_macbox_device.sh [--team TEAM_ID] [--device UDID] [--refresh]
# Set MACBOX_REFRESH=1 for the same Wi-Fi refresh without the option.
# tools/build_macbox.sh runs this at the end of the full Mac build (through
# MacBox/ios/scripts/package_ipa.sh, with MACBOX_SIGN_INSTALL=1). The unsigned IPA is
# already made before this runs.
#
# --refresh uses no USB cable. It finds the iPhone that is paired with this Mac for
# Wi-Fi, gets a fresh provisioning profile from Apple, rebuilds and signs MacBox with
# the same team, installs the app over the network and opens it. When only USB is
# available, or the phone is offline, it says what to do.
#
# It uses only the account already in Xcode. It never asks for, stores or prints an
# Apple ID, a password or a key. It prints one short plain line before each step, so
# VoiceOver reads it well. On failure it prints one plain sentence that says what to do.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
IOS="$ROOT/MacBox/ios"
PROJECT="$IOS/MacBox.xcodeproj"
LOG="${MACBOX_DEVICE_LOG:-$ROOT/build/install-device.log}"
# Entitlements for the main MacBox app target only. The JIT helper uses its own
# minimal file (MacBoxJITHelper/MacBoxJITHelper.entitlements) set in project.yml.
ENTITLEMENTS="MacBox/Henge.personal.entitlements"

TEAM="${MACBOX_TEAM_ID:-}"
DEVICE="${MACBOX_DEVICE_UDID:-}"
REFRESH="${MACBOX_REFRESH:-0}"
DEVICECTL_OK=false

usage() {
    printf 'Usage: bash tools/install_macbox_device.sh [--team TEAM_ID] [--device UDID] [--refresh]\n'
    printf '  --team TEAM_ID:   sign with this Apple ID team. Default: find the team in Xcode.\n'
    printf '  --device UDID:    install on this iPhone. Default: the one iPhone that is ready.\n'
    printf '  --refresh:        use no USB cable. Find the paired iPhone over Wi-Fi, sign with a\n'
    printf '                    fresh provisioning profile, install over the network and open MacBox.\n'
    printf '                    You can also set MACBOX_REFRESH=1.\n'
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --team)
            if [ "$#" -lt 2 ]; then printf 'The --team option needs a team ID.\n'; usage; exit 1; fi
            TEAM="$2"; shift ;;
        --team=*) TEAM="${1#--team=}" ;;
        --device)
            if [ "$#" -lt 2 ]; then printf 'The --device option needs an iPhone UDID.\n'; usage; exit 1; fi
            DEVICE="$2"; shift ;;
        --device=*) DEVICE="${1#--device=}" ;;
        --refresh) REFRESH=1 ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1"; usage; exit 1 ;;
    esac
    shift
done

case "$REFRESH" in
    1|true|TRUE|yes|YES|on|ON) REFRESH=1 ;;
    *) REFRESH=0 ;;
esac

mkdir -p "$(dirname "$LOG")" 2>/dev/null || true
: > "$LOG" 2>/dev/null || true

# The log holds only the tool output. The plain lines go to the terminal for VoiceOver.
say() {
    printf '%s\n' "$*"
}

step() {
    printf '\n%s\n' "$*"
}

checksum_team() {
    # A team ID is 10 capital letters or numbers.
    local t="$1"
    if [ "${#t}" -ne 10 ]; then return 1; fi
    case "$t" in
        *[!A-Z0-9]*) return 1 ;;
    esac
    return 0
}

team_ids_from_identities() {
    # security find-identity -v lists only valid identities. A valid identity has
    # a signing certificate and its private key in the login keychain. Old
    # provisioning profiles on disk do not count: they can belong to a team that
    # is not signed in to Xcode.
    security find-identity -v -p codesigning 2>/dev/null \
        | grep -E '"(Apple Development|iPhone Developer|Apple Distribution|iPhone Distribution):' \
        | sed -E 's/.*\(([A-Z0-9]{10})\)".*/\1/' \
        | grep -E '^[A-Z0-9]{10}$' || true
}

team_ids_from_xcode_prefs() {
    defaults export com.apple.dt.Xcode - 2>/dev/null \
        | plutil -convert json -o - - 2>/dev/null \
        | python3 -I -c 'import json,sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
t = d.get("IDEProvisioningTeamByIdentifier")
if isinstance(t, dict):
    for k in sorted(t):
        print(k)
' 2>/dev/null | grep -E '^[A-Z0-9]{10}$' || true
}

offer_open_xcode() {
    say "No Apple ID team was found in Xcode."
    say "No Apple Development signing identity with a private key was found in the login keychain."
    say "No Apple ID team was saved in Xcode either."
    say "Open Xcode, open Settings, open Accounts, and add your Apple ID. Then run this command again."
    if [ -t 0 ]; then
        say "Press Return to open Xcode now, or type n and press Return to stop."
        local answer=""
        read -r answer || true
        case "$answer" in
            n|N|no|No) ;;
            *)
                if open -a Xcode >>"$LOG" 2>&1; then
                    say "Xcode is opening. Add your Apple ID, then run this command again."
                else
                    say "Xcode did not open. Open Xcode from the Applications folder."
                fi
                ;;
        esac
    fi
    exit 1
}

xcode_accounts_help() {
    say "Team $TEAM was read from: $TEAM_SOURCE."
    say "Xcode does not have an account for team $TEAM."
    say "Open Xcode, open Settings, open Accounts, and check that your Apple ID is signed in."
    say "Under your Apple ID, Xcode shows the team name (for a free Apple ID this is usually Personal Team) and the team ID. The team ID must be $TEAM."
    say "If the team is not there, click the plus button, choose Apple ID, and sign in."
    if [ -t 0 ]; then
        say "Press Return to open Xcode now, or type n and press Return to stop."
        local answer=""
        read -r answer || true
        case "$answer" in
            n|N|no|No) ;;
            *)
                if open -a Xcode >>"$LOG" 2>&1; then
                    say "Xcode is opening. Open Settings, then Accounts."
                else
                    say "Xcode did not open. Open Xcode from the Applications folder."
                fi
                ;;
        esac
    fi
}

# MARK: Step 1: find the Xcode account team.

step "Finding the Apple ID team in Xcode."
TEAM_SOURCE=""
TEAM_FROM_IDENTITY=false
XCODE_PREF_TEAMS="$(team_ids_from_xcode_prefs | sed '/^$/d' | sort -u)"
if [ -n "$TEAM" ]; then
    if ! checksum_team "$TEAM"; then
        say "The team ID looks wrong. A team ID is 10 capital letters or numbers."
        exit 1
    fi
    TEAM_SOURCE="the --team option"
    say "Using team: $TEAM (from the --team option)."
else
    IDENTITY_TEAMS="$(team_ids_from_identities | sed '/^$/d' | sort -u)"
    if [ -n "$IDENTITY_TEAMS" ]; then
        TEAM_IDS="$IDENTITY_TEAMS"
        TEAM_SOURCE="your Apple Development signing certificate with a private key in the login keychain"
        TEAM_FROM_IDENTITY=true
    elif [ -n "$XCODE_PREF_TEAMS" ]; then
        TEAM_IDS="$XCODE_PREF_TEAMS"
        TEAM_SOURCE="Xcode's saved team list"
        say "No Apple Development signing identity with a private key was found in the login keychain."
        say "Using the team saved in Xcode instead."
    else
        offer_open_xcode
    fi
    TEAM_COUNT="$(printf '%s\n' "$TEAM_IDS" | wc -l | tr -d ' ')"
    if [ "$TEAM_COUNT" -eq 1 ]; then
        TEAM="$TEAM_IDS"
        say "Using team: $TEAM (from $TEAM_SOURCE)."
    else
        say "More than one team was found (from $TEAM_SOURCE)."
        n=1
        while IFS= read -r t; do
            [ -n "$t" ] || continue
            say "$n. $t"
            n=$((n + 1))
        done <<EOF
$TEAM_IDS
EOF
        if [ -t 0 ]; then
            say "Type the number for your team and press Return."
            choice=""
            read -r choice || true
            case "$choice" in
                ''|*[!0-9]*) say "That was not a number. Run the command again and type a number."; exit 1 ;;
            esac
            if [ "$choice" -lt 1 ] || [ "$choice" -ge "$n" ]; then
                say "That number is not in the list. Run the command again and type a number."
                exit 1
            fi
            TEAM="$(printf '%s\n' "$TEAM_IDS" | sed -n "${choice}p")"
            say "Using team: $TEAM (from $TEAM_SOURCE)."
        else
            say "Run the command again with --team TEAMID to choose one team."
            exit 1
        fi
    fi
fi

# If Xcode's saved team list does not show this team, Xcode may have no account for it.
if [ -n "$XCODE_PREF_TEAMS" ] && ! printf '%s\n' "$XCODE_PREF_TEAMS" | grep -qx "$TEAM"; then
    if [ "$TEAM_FROM_IDENTITY" = true ]; then
        say "Note: Xcode's saved team list does not show team $TEAM."
        say "If Xcode says it has no account for this team, open Xcode, open Settings, open Accounts, and check the team ID."
    else
        xcode_accounts_help
        exit 1
    fi
fi

if [ ! -d "$PROJECT" ]; then
    say "The Xcode project is missing: $PROJECT"
    say "Run the full build again, or run: bash tools/build_macbox.sh --xcode-only"
    exit 1
fi

# MARK: Step 2: find the iPhone.

if [ "$REFRESH" = "1" ]; then
    step "Looking for the paired iPhone over Wi-Fi."
else
    step "Looking for the connected iPhone."
fi
if xcrun --find devicectl >/dev/null 2>&1; then
    DEVICECTL_OK=true
fi

if [ "$REFRESH" = "1" ] && [ "$DEVICECTL_OK" != true ]; then
    say "devicectl is not available. A Wi-Fi refresh needs a newer Xcode."
    say "Update Xcode, or connect the iPhone with a USB cable and run the command without --refresh."
    exit 1
fi

find_iphones() {
    # $1 is usb or wifi. Prints one line for each matching iPhone:
    # UDID<TAB>Name<TAB>state<TAB>transport. state is ready, locked, unpaired or offline.
    local mode="$1" tmp="$ROOT/build/.macbox-devices.json" out=""
    mkdir -p "$ROOT/build" 2>/dev/null || true
    if [ "$DEVICECTL_OK" = true ]; then
        if xcrun devicectl list devices --json-output "$tmp" >/dev/null 2>&1; then
            out="$(python3 -I - "$tmp" "$mode" <<'PY' 2>/dev/null || true
import json, os, subprocess, sys

path, mode = sys.argv[1], sys.argv[2]
lock_path = path + ".lock.json"

def field(d, *names):
    for n in names:
        v = d.get(n)
        if v is not None and str(v) != "":
            return str(v)
    return ""

try:
    doc = json.load(open(path))
except Exception:
    sys.exit(0)

def lock_state(udid):
    # True = locked, False = unlocked, None = could not tell.
    try:
        os.remove(lock_path)
    except OSError:
        pass
    out = ""
    try:
        r = subprocess.run(
            ["xcrun", "devicectl", "device", "info", "lockState", "--device", udid,
             "-q", "--json-output", lock_path],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=20, text=True)
        out = r.stdout or ""
    except Exception:
        pass
    try:
        ldoc = json.load(open(lock_path))
        res = ldoc.get("result") or {}
        if isinstance(res.get("passcodeRequired"), bool):
            return res["passcodeRequired"]
        ls = res.get("lockState")
        if isinstance(ls, dict):
            if isinstance(ls.get("passcodeRequired"), bool):
                return ls["passcodeRequired"]
            s = str(ls.get("lockState") or "").lower()
            if "unlocked" in s:
                return False
            if "locked" in s:
                return True
        elif isinstance(ls, str):
            s = ls.lower()
            if "unlocked" in s:
                return False
            if "locked" in s:
                return True
    except Exception:
        pass
    low = out.lower()
    if any(w in low for w in ("passcode", "unlock", "locked")):
        return True
    return None

for dev in ((doc.get("result") or {}).get("devices") or []):
    hw = dev.get("hardwareProperties") or {}
    dp = dev.get("deviceProperties") or {}
    conn = dev.get("connectionProperties") or {}
    udid = field(hw, "udid") or field(dev, "identifier")
    name = field(dp, "name", "marketingName") or field(hw, "marketingName") or "iPhone"
    platform = (field(hw, "platform", "deviceType") or field(dp, "platformIdentifier")).lower()
    dtype = field(hw, "deviceType").lower()
    ptype = field(hw, "productType").lower()
    reality = field(hw, "reality").lower()
    transport = field(conn, "transportType").lower()
    text = " ".join([dtype, ptype, platform, name]).lower()
    if not udid or "sameMachine" in transport or "simulator" in (reality + " " + transport):
        continue
    if "ipad" in text or not ("iphone" in text or "ios" in platform.split()):
        continue
    if "wired" in transport or "usb" in transport:
        kind = "usb"
    elif any(w in transport for w in ("localnetwork", "local", "wifi", "wireless", "network")):
        kind = "wifi"
    else:
        kind = "other"
    if kind != mode:
        continue
    pairing = field(conn, "pairingState").lower()
    tunnel = field(conn, "tunnelState").lower()
    boot = field(dp, "bootState").lower()
    passcode = dp.get("passcodeLocked")
    if pairing != "paired":
        state = "unpaired"
    elif mode == "wifi":
        if tunnel in ("disconnected", "unavailable") or (boot and boot != "booted"):
            state = "offline"
        elif isinstance(passcode, bool):
            state = "locked" if passcode else "ready"
        else:
            lock = lock_state(udid)
            if lock is True:
                state = "locked"
            elif lock is False:
                state = "ready"
            elif tunnel in ("connected", "available"):
                state = "ready"
            else:
                state = "offline"
    else:
        lock = lock_state(udid)
        if lock is True:
            state = "locked"
        elif lock is False:
            state = "ready"
        elif tunnel in ("connected", "available"):
            state = "ready"
        else:
            # The phone is not reachable now (it was unplugged). Skip it.
            continue
    print("%s\t%s\t%s\t%s" % (udid, name, state, kind))
PY
)"
            rm -f "$tmp" "$tmp.lock.json" 2>/dev/null || true
            printf '%s\n' "$out" | sed '/^$/d'
            return 0
        fi
    fi
    # xctrace only lists USB devices. There is no Wi-Fi fallback.
    if [ "$mode" != "usb" ]; then
        return 0
    fi
    if ! xcrun --find xctrace >/dev/null 2>&1; then
        return 0
    fi
    xcrun xctrace list devices 2>/dev/null | python3 -I -c '
import re, sys
section = ""
for raw in sys.stdin:
    line = raw.strip()
    if line.startswith("==") and line.endswith("=="):
        section = line.lower()
        continue
    if "simulator" in section:
        continue
    m = re.match(r"^(.+) \(([0-9.]+)\) \(([0-9A-Fa-f-]{20,})\)$", line)
    if not m:
        continue
    name, _ver, udid = m.groups()
    if "iphone" not in (name + " " + line).lower() or "ipad" in name.lower():
        continue
    state = "offline" if "offline" in section else "ready"
    print("%s\t%s\t%s\tusb" % (udid, name.strip(), state))
' 2>/dev/null || true
}

no_wifi_iphone_message() {
    if [ "$USB_ONLY_COUNT" -gt 0 ]; then
        say "The iPhone is connected by USB. Unplug it and keep it on the same Wi-Fi as this Mac, or run the command without --refresh to install by USB."
    else
        say "No paired iPhone was found over Wi-Fi. Put the iPhone on the same Wi-Fi as this Mac and unlock it, then try again."
        say "Or connect the USB cable and run the command without --refresh."
    fi
}

if [ "$REFRESH" = "1" ]; then
    IPHONES="$(find_iphones wifi)"
    USB_IPHONES="$(find_iphones usb)"
else
    IPHONES="$(find_iphones usb)"
    USB_IPHONES=""
fi
USB_ONLY_COUNT="$(printf '%s\n' "$USB_IPHONES" | sed '/^$/d' | wc -l | tr -d ' ')"

IPHONE_COUNT=0
READY=""
HAS_UNPAIRED=false
HAS_LOCKED=false
while IFS="$(printf '\t')" read -r u nm st tr; do
    [ -n "$u" ] || continue
    IPHONE_COUNT=$((IPHONE_COUNT + 1))
    if [ "$REFRESH" = "1" ]; then
        case "$st" in
            ready)
                say "Paired iPhone on Wi-Fi: ${nm:-iPhone} ($u). Ready."
                READY="${READY}${u}"$'\t'"${nm:-iPhone}"$'\n'
                ;;
            locked)
                HAS_LOCKED=true
                say "Paired iPhone on Wi-Fi: ${nm:-iPhone} ($u). Locked."
                ;;
            unpaired)
                HAS_UNPAIRED=true
                say "Paired iPhone on Wi-Fi: ${nm:-iPhone} ($u). Not trusted on this Mac yet."
                ;;
            *)
                say "Paired iPhone: ${nm:-iPhone} ($u). Paired for Wi-Fi, but offline."
                ;;
        esac
    else
        case "$st" in
            ready)
                say "Connected iPhone: ${nm:-iPhone} ($u). Ready."
                READY="${READY}${u}"$'\t'"${nm:-iPhone}"$'\n'
                ;;
            locked)
                HAS_LOCKED=true
                say "Connected iPhone: ${nm:-iPhone} ($u). Locked."
                ;;
            unpaired)
                HAS_UNPAIRED=true
                say "Connected iPhone: ${nm:-iPhone} ($u). Not trusted on this Mac yet."
                ;;
            *)
                say "iPhone found: ${nm:-iPhone} ($u). Offline or not ready."
                ;;
        esac
    fi
done <<EOF
$IPHONES
EOF

READY_COUNT="$(printf '%s\n' "$READY" | sed '/^$/d' | wc -l | tr -d ' ')"

if [ -n "$DEVICE" ]; then
    DEVICE_STATE=""
    DEVICE_NAME=""
    while IFS="$(printf '\t')" read -r u nm st tr; do
        if [ "$u" = "$DEVICE" ]; then
            DEVICE_STATE="$st"
            DEVICE_NAME="$nm"
        fi
    done <<EOF
$IPHONES
EOF
    if [ "$REFRESH" = "1" ]; then
        case "$DEVICE_STATE" in
            ready)
                say "Using iPhone over Wi-Fi: ${DEVICE_NAME:-iPhone} ($DEVICE)."
                ;;
            locked)
                say "The iPhone $DEVICE is on Wi-Fi, but it is locked."
                say "Unlock the iPhone and try again."
                exit 1
                ;;
            unpaired)
                say "The iPhone $DEVICE is not paired with this Mac."
                say "Connect the USB cable once, unlock the iPhone and tap Trust, then try again."
                exit 1
                ;;
            offline)
                say "The iPhone $DEVICE is paired for Wi-Fi, but it is not reachable now."
                say "Put the iPhone on the same Wi-Fi as this Mac and unlock it, or connect the USB cable and run the command without --refresh."
                exit 1
                ;;
            '')
                if [ "$IPHONE_COUNT" -eq 0 ]; then
                    no_wifi_iphone_message
                else
                    say "The iPhone $DEVICE was not found over Wi-Fi."
                    say "Put it on the same Wi-Fi as this Mac and unlock it, or connect the USB cable and run the command without --refresh."
                fi
                exit 1
                ;;
        esac
    else
        case "$DEVICE_STATE" in
            ready)
                say "Using iPhone: ${DEVICE_NAME:-iPhone} ($DEVICE)."
                ;;
            locked)
                say "The iPhone $DEVICE is connected by USB, but it is locked."
                say "Unlock the iPhone and try again."
                exit 1
                ;;
            unpaired)
                say "The iPhone $DEVICE is connected by USB, but this Mac is not paired with it."
                say "Unlock the iPhone and tap Trust on it, then try again."
                exit 1
                ;;
            '')
                if [ "$IPHONE_COUNT" -eq 0 ]; then
                    say "No iPhone is connected by USB. Connect the cable, unlock the phone and tap Trust on it."
                else
                    say "The iPhone $DEVICE is not connected by USB."
                    say "Connect the cable, unlock the phone and tap Trust on it, then try again."
                fi
                exit 1
                ;;
            *)
                say "The iPhone $DEVICE is connected by USB, but it is not ready."
                say "Unlock the iPhone and tap Trust on it, then try again."
                exit 1
                ;;
        esac
    fi
else
    if [ "$REFRESH" = "1" ]; then
        if [ "$IPHONE_COUNT" -eq 0 ]; then
            no_wifi_iphone_message
            exit 1
        fi
        if [ "$READY_COUNT" -eq 0 ]; then
            if [ "$HAS_UNPAIRED" = true ]; then
                say "The iPhone is on Wi-Fi, but this Mac is not paired with it."
                say "Connect the USB cable once, unlock the iPhone and tap Trust, then try again."
            elif [ "$HAS_LOCKED" = true ]; then
                say "The iPhone is on Wi-Fi, but it is locked."
                say "Unlock the iPhone and try again."
            else
                say "The iPhone is paired for Wi-Fi, but it is not reachable now."
                say "Put the iPhone on the same Wi-Fi as this Mac and unlock it, then try again."
                say "Or connect the USB cable and run the command without --refresh."
            fi
            exit 1
        fi
        if [ "$READY_COUNT" -eq 1 ]; then
            DEVICE="$(printf '%s\n' "$READY" | sed -n '1p' | cut -f1)"
            IPHONE_NAME="$(printf '%s\n' "$READY" | sed -n '1p' | cut -f2)"
            say "Using iPhone over Wi-Fi: ${IPHONE_NAME:-iPhone} ($DEVICE)."
        else
            say "More than one iPhone is paired and ready over Wi-Fi."
            n=1
            while IFS="$(printf '\t')" read -r u nm; do
                [ -n "$u" ] || continue
                say "$n. ${nm:-iPhone} ($u)"
                n=$((n + 1))
            done <<EOF
$READY
EOF
            if [ -t 0 ]; then
                say "Type the number for your iPhone and press Return."
                choice=""
                read -r choice || true
                case "$choice" in
                    ''|*[!0-9]*) say "That was not a number. Run the command again and type a number."; exit 1 ;;
                esac
                if [ "$choice" -lt 1 ] || [ "$choice" -ge "$n" ]; then
                    say "That number is not in the list. Run the command again and type a number."
                    exit 1
                fi
                DEVICE="$(printf '%s\n' "$READY" | sed -n "${choice}p" | cut -f1)"
                IPHONE_NAME="$(printf '%s\n' "$READY" | sed -n "${choice}p" | cut -f2)"
                say "Using iPhone over Wi-Fi: ${IPHONE_NAME:-iPhone} ($DEVICE)."
            else
                say "Run the command again with --device UDID to choose one iPhone."
                exit 1
            fi
        fi
    else
        if [ "$IPHONE_COUNT" -eq 0 ]; then
            say "No iPhone is connected by USB. Connect the cable, unlock the phone and tap Trust on it."
            exit 1
        fi
        if [ "$READY_COUNT" -eq 0 ]; then
            if [ "$HAS_UNPAIRED" = true ]; then
                say "The iPhone is connected by USB, but this Mac is not paired with it."
                say "Unlock the iPhone and tap Trust on it, then try again."
            elif [ "$HAS_LOCKED" = true ]; then
                say "The iPhone is connected by USB, but it is locked."
                say "Unlock the iPhone and try again."
            else
                say "The iPhone is connected by USB, but it is not ready."
                say "Unlock the iPhone and tap Trust on it, then try again."
            fi
            exit 1
        fi
        if [ "$READY_COUNT" -eq 1 ]; then
            DEVICE="$(printf '%s\n' "$READY" | sed -n '1p' | cut -f1)"
            IPHONE_NAME="$(printf '%s\n' "$READY" | sed -n '1p' | cut -f2)"
            say "Using iPhone: ${IPHONE_NAME:-iPhone} ($DEVICE)."
        else
            say "More than one iPhone is connected by USB and ready."
            n=1
            while IFS="$(printf '\t')" read -r u nm; do
                [ -n "$u" ] || continue
                say "$n. ${nm:-iPhone} ($u)"
                n=$((n + 1))
            done <<EOF
$READY
EOF
            if [ -t 0 ]; then
                say "Type the number for your iPhone and press Return."
                choice=""
                read -r choice || true
                case "$choice" in
                    ''|*[!0-9]*) say "That was not a number. Run the command again and type a number."; exit 1 ;;
                esac
                if [ "$choice" -lt 1 ] || [ "$choice" -ge "$n" ]; then
                    say "That number is not in the list. Run the command again and type a number."
                    exit 1
                fi
                DEVICE="$(printf '%s\n' "$READY" | sed -n "${choice}p" | cut -f1)"
                IPHONE_NAME="$(printf '%s\n' "$READY" | sed -n "${choice}p" | cut -f2)"
                say "Using iPhone: ${IPHONE_NAME:-iPhone} ($DEVICE)."
            else
                say "Run the command again with --device UDID to choose one iPhone."
                exit 1
            fi
        fi
    fi
fi

# MARK: Step 3: build and sign with automatic signing.

diagnose_failure() {
    local low
    low="$(tr '[:upper:]' '[:lower:]' < "$LOG" 2>/dev/null || true)"
    say ""
    if [ "$REFRESH" = "1" ]; then
        say "Wi-Fi refresh did not finish."
    else
        say "Signed build and install did not finish."
    fi
    if printf '%s\n' "$low" | grep -qE 'no account for team'; then
        xcode_accounts_help
    elif printf '%s\n' "$low" | grep -qE 'developer mode (is )?(disabled|off|not enabled)|enable developer mode|turn on developer mode|requires developer mode'; then
        say "Developer Mode is off on the iPhone. Turn on Developer Mode in Settings, Privacy and Security, Developer Mode, restart the iPhone, then try again."
    elif printf '%s\n' "$low" | grep -qE 'not trusted|untrusted|trust this (computer|mac|iphone)|not paired|unpaired|pairing (failed|required|error)|failed to pair'; then
        say "The iPhone does not trust this Mac. Unlock the iPhone, tap Trust, enter the passcode, then try again."
    elif printf '%s\n' "$low" | grep -qE 'device is locked|is locked|locked device|unlock (the|your) (device|iphone)|passcode required|passcode is required'; then
        if [ "$REFRESH" = "1" ]; then
            say "The iPhone is locked. Unlock the iPhone, keep it on the same Wi-Fi as this Mac, then try again."
        else
            say "The iPhone is locked. Unlock the iPhone, keep it connected with the USB cable, then try again."
        fi
    elif printf '%s\n' "$low" | grep -qE 'no profiles for|requires a development team|failed to register bundle identifier|provisioning profile|signing certificate|code sign error|codesign failed|unable to log in|communication with apple failed|does not have permission|app identifier.*not available|automatic signing|errsec|certificate.*(not found|expired|invalid)'; then
        say "Signing or provisioning failed. Team $TEAM was read from: $TEAM_SOURCE."
        say "Make sure your Apple ID is signed in to Xcode (Settings, Accounts), that the team ID matches, and that the iPhone is registered to that team, then try again."
    elif [ "$REFRESH" = "1" ] && printf '%s\n' "$low" | grep -qE 'not connected|no device|unable to find|device.*not found|does not exist|offline|not available|failed to prepare device|could not find|timed out|timeout|unreachable|connection.*(refused|failed|lost)|network|bonjour'; then
        say "The iPhone could not be reached over Wi-Fi."
        say "Put the iPhone on the same Wi-Fi as this Mac and unlock it, then try again."
        say "Or connect the USB cable and run the command without --refresh."
    elif printf '%s\n' "$low" | grep -qE 'not connected|no device|unable to find|device.*not found|does not exist|offline|not available|failed to prepare device|could not find'; then
        say "The iPhone is not connected or is locked. Connect the iPhone with a USB cable, unlock it, then try again."
    else
        if [ "$REFRESH" = "1" ]; then
            say "The iPhone build or install did not finish. Make sure the iPhone is on the same Wi-Fi as this Mac and unlocked, then try again."
        else
            say "The iPhone build or install did not finish. Make sure the iPhone is connected, unlocked and trusted, then try again."
        fi
    fi
    say "Last error lines:"
    grep -iE 'error:|error |failed|denied|locked|developer mode|trust|profile|certificate|unable|timed out' "$LOG" 2>/dev/null | tail -n 12 || true
    say "Full log: $LOG"
}

remove_macbox_profiles() {
    # Refresh asks Apple for a fresh provisioning profile. Remove only the cached
    # MacBox profiles for this team so Xcode gets new ones.
    local dir p text
    for dir in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" \
               "$HOME/Library/MobileDevice/Provisioning Profiles"; do
        [ -d "$dir" ] || continue
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            text="$(security cms -D -i "$p" 2>/dev/null || true)"
            if printf '%s\n' "$text" | grep -q "com.andrew.macbox" \
               && printf '%s\n' "$text" | grep -q "$TEAM"; then
                rm -f "$p" 2>/dev/null || true
            fi
        done <<EOF
$(find "$dir" -maxdepth 1 -type f \( -name '*.mobileprovision' -o -name '*.provisionprofile' \) 2>/dev/null)
EOF
    done
}

if [ "$REFRESH" = "1" ]; then
    step "Signing MacBox with team $TEAM for the iPhone over Wi-Fi. The first signed build can take a few minutes."
    say "Refreshing the provisioning profile for team $TEAM."
    remove_macbox_profiles
    DESTINATION="generic/platform=iOS"
else
    step "Signing MacBox with team $TEAM for the iPhone. The first signed build can take a few minutes."
    DESTINATION="id=$DEVICE"
fi
DD="$IOS/build/DerivedDataSigned"
mkdir -p "$DD" || { say "The build folder could not be made: $DD"; exit 1; }
SIGN_ENTITLEMENTS="$ENTITLEMENTS"

sign_macbox() {
    local ent="$1"
    ( cd "$IOS" && xcodebuild \
        -project MacBox.xcodeproj \
        -scheme MacBox \
        -configuration Release \
        -destination "$DESTINATION" \
        -derivedDataPath "$DD" \
        -allowProvisioningUpdates \
        DEVELOPMENT_TEAM="$TEAM" \
        CODE_SIGN_STYLE=Automatic \
        HENGE_ENTITLEMENTS="$ent" \
        build ) >>"$LOG" 2>&1
}

log_bytes() {
    wc -c < "$LOG" 2>/dev/null | tr -d ' ' || echo 0
}

FIRST_LOG_START="$(log_bytes)"
if ! sign_macbox "$SIGN_ENTITLEMENTS"; then
    # One retry only: if Xcode or the profile refused a memory limit key, sign
    # again with a temporary copy that has only that key removed.
    FIRST_ERRORS="$(tail -c +$((FIRST_LOG_START + 1)) "$LOG" 2>/dev/null || true)"
    REFUSED_KEY=""
    if printf '%s\n' "$FIRST_ERRORS" | grep -qiE 'entitlement|provisioning profile|profile.*(does not|doesn.t|is not|isn.t|not include|not support)|not supported by'; then
        for key in "com.apple.developer.kernel.increased-debugging-memory-limit" "com.apple.developer.kernel.increased-memory-limit"; do
            if printf '%s\n' "$FIRST_ERRORS" | grep -qF "$key"; then
                REFUSED_KEY="$key"
                break
            fi
        done
    fi
    if [ -n "$REFUSED_KEY" ] && [ -f "$IOS/$SIGN_ENTITLEMENTS" ] && grep -qF "$REFUSED_KEY" "$IOS/$SIGN_ENTITLEMENTS"; then
        NO_REFUSED="$IOS/build/Henge.personal.no-refused.entitlements"
        if cp "$IOS/$SIGN_ENTITLEMENTS" "$NO_REFUSED" && plutil -remove "$REFUSED_KEY" "$NO_REFUSED" >/dev/null 2>&1; then
            say "Xcode refused $REFUSED_KEY. Signing again without only that key."
            SIGN_ENTITLEMENTS="build/Henge.personal.no-refused.entitlements"
            if ! sign_macbox "$SIGN_ENTITLEMENTS"; then
                diagnose_failure
                exit 1
            fi
        else
            diagnose_failure
            exit 1
        fi
    else
        diagnose_failure
        exit 1
    fi
fi

APP="$DD/Build/Products/Release-iphoneos/MacBox.app"
if [ ! -d "$APP" ]; then
    diagnose_failure
    exit 1
fi

SIGN_INFO="$(codesign -dv --verbose=4 "$APP" 2>&1 || true)"
if ! printf '%s\n' "$SIGN_INFO" | grep -q "TeamIdentifier=$TEAM"; then
    say "Signing or provisioning failed. The signed app is not signed with team $TEAM."
    say "Make sure your Apple ID is signed in to Xcode, then try again."
    say "Full log: $LOG"
    exit 1
fi

ENT_DUMP="$(codesign -d --entitlements :- "$APP" 2>&1 || true)"
for key in "com.apple.developer.kernel.increased-memory-limit" "get-task-allow"; do
    # A key removed by the one retry is no longer asked for, so it is not required here.
    if grep -qF "$key" "$IOS/$SIGN_ENTITLEMENTS" 2>/dev/null && ! printf '%s\n' "$ENT_DUMP" | grep -q "$key"; then
        say "Signing or provisioning failed. The signed app is missing the $key entitlement."
        say "Make sure the entitlements file is MacBox/Henge.personal.entitlements, then try again."
        say "Full log: $LOG"
        exit 1
    fi
done
say "Signed app is ready: $APP"

APP_NAME="$(plutil -extract CFBundleDisplayName raw -o - "$APP/Info.plist" 2>/dev/null || true)"
if [ -z "$APP_NAME" ]; then
    APP_NAME="$(plutil -extract CFBundleName raw -o - "$APP/Info.plist" 2>/dev/null || true)"
fi
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw -o - "$APP/Info.plist" 2>/dev/null || true)"

# MARK: Step 4: install on the iPhone, over USB or over Wi-Fi for a refresh.

if [ "$REFRESH" = "1" ]; then
    step "Installing MacBox on the iPhone over Wi-Fi."
else
    step "Installing MacBox on the iPhone over USB."
fi
if [ "$DEVICECTL_OK" = true ]; then
    if [ "$REFRESH" = "1" ]; then
        say "Using devicectl over the network."
    else
        say "Using devicectl."
    fi
    if ! xcrun devicectl device install app --device "$DEVICE" "$APP" >>"$LOG" 2>&1; then
        diagnose_failure
        exit 1
    fi
elif command -v ios-deploy >/dev/null 2>&1; then
    say "devicectl is not available. Using ios-deploy."
    if ! ios-deploy --bundle "$APP" --id "$DEVICE" >>"$LOG" 2>&1; then
        diagnose_failure
        exit 1
    fi
else
    say "devicectl is not available, and ios-deploy is not installed."
    say "The signed app is ready at: $APP"
    say "Update Xcode to get devicectl, or install ios-deploy with Homebrew, then run this command again."
    exit 1
fi

if [ "$REFRESH" = "1" ]; then
    step "Opening MacBox on the iPhone over Wi-Fi."
    if xcrun devicectl device process launch --terminate-existing --device "$DEVICE" "${BUNDLE_ID:-com.andrew.macbox}" >>"$LOG" 2>&1; then
        say "MacBox opened on the iPhone."
    else
        say "MacBox is installed, but it did not open by itself."
        say "Open MacBox on the iPhone by hand."
    fi
    printf '\n%s\n' "Wi-Fi refresh done."
    printf 'Installed and opened: %s\n' "${APP_NAME:-MacBox}"
else
    printf '\n%s\n' "Signed install done."
    printf 'Installed app: %s\n' "${APP_NAME:-MacBox}"
fi
printf 'Bundle id: %s\n' "${BUNDLE_ID:-com.andrew.macbox}"
printf 'Signed app: %s\n' "$APP"
printf 'A free Apple ID app stops working after 7 days. Run this command again to reinstall it.\n'
