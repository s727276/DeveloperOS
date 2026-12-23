#!/bin/bash
# Build MacBox 1.0.0 on your own Mac with one command, then sign it with the Apple ID
# team in Xcode and install it on the connected iPhone over USB.
# Usage: bash ~/DeveloperOS/tools/build_macbox.sh
#        bash ~/DeveloperOS/tools/build_macbox.sh --team TEAM_ID --device UDID
#        bash ~/DeveloperOS/tools/build_macbox.sh --refresh
#        bash ~/DeveloperOS/tools/build_macbox.sh --xcode-only
#
# MacBox is the accessible macOS virtual machine app for blind users. It is the
# emulator side of Developer OS with all AI removed. No model, no chat, no agent.
# The script copies the project into ~/DeveloperOS-build and does all the work there.
# It prints a short plain line before each step, and speaks through VoiceOver in Terminal.
# It makes the unsigned IPA on the Desktop as MacBox-1.0.0-unsigned.ipa for sharing.
# Then it signs MacBox with the team already in Xcode (automatic signing,
# -allowProvisioningUpdates) and installs the signed app on the connected iPhone over USB.
# With --refresh (or MACBOX_REFRESH=1), it uses no USB cable: it finds the paired iPhone
# over Wi-Fi, gets a fresh provisioning profile, rebuilds and signs MacBox, then installs
# and opens it over the network.
# With --xcode-only, the script stops after it prepares everything and makes the Xcode
# project, then opens it in Xcode. No IPA is made and nothing is installed.
# It uses only the account already in Xcode. It never asks for, stores or prints a
# password, key, or Apple ID value.
set -uo pipefail

# Rust is often installed in ~/.cargo/bin, which a new Terminal window may not have in PATH.
# Add it here so the Husk pairing library build can find cargo.
if [ -d "$HOME/.cargo/bin" ]; then
    case ":$PATH:" in
        *":$HOME/.cargo/bin:"*) ;;
        *) export PATH="$HOME/.cargo/bin:$PATH" ;;
    esac
fi
if ! command -v cargo >/dev/null 2>&1 && command -v rustup >/dev/null 2>&1; then
    CARGO_BIN="$(rustup which cargo 2>/dev/null || true)"
    if [ -n "$CARGO_BIN" ] && [ -x "$CARGO_BIN" ]; then
        export PATH="$(dirname "$CARGO_BIN"):$PATH"
    fi
fi

usage() {
    printf 'Usage: bash tools/build_macbox.sh [--team TEAM_ID] [--device UDID] [--refresh] [--xcode-only]\n'
    printf '  No option:    build the unsigned MacBox IPA on the Desktop, then sign MacBox with\n'
    printf '                the Apple ID team in Xcode and install it on the connected iPhone.\n'
    printf '  --team ID:    use this Apple ID team ID. Default: find the team in Xcode.\n'
    printf '  --device UDID: use this iPhone. Default: the one iPhone connected by USB.\n'
    printf '  --refresh:    use no USB cable. Find the paired iPhone over Wi-Fi, get a fresh\n'
    printf '                provisioning profile, rebuild, sign, install and open MacBox over the\n'
    printf '                network. You can also set MACBOX_REFRESH=1.\n'
    printf '  --xcode-only: prepare everything, make the Xcode project, and open it in Xcode.\n'
    printf '                No IPA and no install.\n'
}

TEAM_ID="${MACBOX_TEAM_ID:-}"
DEVICE_UDID="${MACBOX_DEVICE_UDID:-}"
REFRESH="${MACBOX_REFRESH:-0}"
XCODE_ONLY=false
while [ "$#" -gt 0 ]; do
    case "$1" in
        --refresh)
            REFRESH=1
            ;;
        --xcode-only)
            XCODE_ONLY=true
            ;;
        --team)
            if [ "$#" -lt 2 ]; then
                printf 'The --team option needs a team ID.\n'
                usage
                printf '\nBuild failed.\n'
                exit 1
            fi
            TEAM_ID="$2"
            shift
            ;;
        --team=*) TEAM_ID="${1#--team=}" ;;
        --device)
            if [ "$#" -lt 2 ]; then
                printf 'The --device option needs an iPhone UDID.\n'
                usage
                printf '\nBuild failed.\n'
                exit 1
            fi
            DEVICE_UDID="$2"
            shift
            ;;
        --device=*) DEVICE_UDID="${1#--device=}" ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            printf 'Unknown option: %s\n' "$1"
            usage
            printf '\nBuild failed.\n'
            exit 1
            ;;
    esac
    shift
done

case "$REFRESH" in
    1|true|TRUE|yes|YES|on|ON) REFRESH=1 ;;
    *) REFRESH=0 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK="${MACBOX_BUILD_DIR:-$HOME/DeveloperOS-build}"
SRC="$WORK/MacBox"
HUSK="$WORK/Husk"
LOG="$WORK/build.log"
IPA_NAME="MacBox-1.0.0-unsigned.ipa"
IPA="$HOME/Desktop/$IPA_NAME"
PROJECT="$SRC/MacBox/ios/MacBox.xcodeproj"

export HUSK
export IOS_DEPS="$HUSK/build/ios-arm64/sysroot"
export HENGE_ENTITLEMENTS="MacBox/Henge.personal.entitlements"
export MACBOX_IPA_OUT="$IPA"
# The full build script signs MacBox and installs it on the iPhone at the end when this is 1.
export MACBOX_SIGN_INSTALL=1
export MACBOX_TEAM_ID="$TEAM_ID"
export MACBOX_DEVICE_UDID="$DEVICE_UDID"
# 1 makes install_macbox_device.sh refresh the app over Wi-Fi instead of USB.
export MACBOX_REFRESH="$REFRESH"

step() {
    printf '\n%s\n' "$*"
}

build_failed() {
    printf '\nBuild failed.\n'
    if [ -f "$LOG" ]; then
        printf 'Last error lines:\n'
        grep -E "error:|BUILD FAILED|Undefined symbols|fatal:|command not found|No such file or directory" "$LOG" 2>/dev/null | tail -n 20 || true
        printf 'Last lines of the build log:\n'
        tail -n 15 "$LOG" 2>/dev/null || true
        printf '\nThe full log is in: %s\n' "$LOG"
    fi
    exit 1
}

stop_missing() {
    printf '\n%s\n' "$*"
    printf '\nBuild failed.\n'
    exit 1
}

run_logged() {
    local label="$1"
    shift
    step "$label"
    if ! "$@" 2>&1 | tee -a "$LOG"; then
        build_failed
    fi
}

run_in() {
    local dir="$1"
    local label="$2"
    shift 2
    step "$label"
    if ! ( cd "$dir" && "$@" ) 2>&1 | tee -a "$LOG"; then
        build_failed
    fi
}

# MARK: First, check the Mac and the tools. Each check prints a short line first.

if [ "$(uname -s)" != "Darwin" ]; then
    stop_missing "This script must run on a Mac with Xcode. Run it in Terminal on Andrew's Mac."
fi

step "Checking Xcode and the iOS SDK."
if ! command -v xcodebuild >/dev/null 2>&1; then
    stop_missing "xcodebuild is missing. Install Xcode from the App Store, open it once, and run this command again."
fi
if ! SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null)" || [ -z "$SDK_PATH" ]; then
    stop_missing "The iOS SDK is missing. Open Xcode once, let it finish setup, and make sure Xcode is selected in Xcode, Settings, Locations, Command Line Tools. Then run this command again."
fi
if [ "$XCODE_ONLY" = true ]; then
    printf 'Xcode: found.\n'
else
    printf 'Xcode: %s\n' "$(xcodebuild -version 2>/dev/null | head -n 1)"
fi
printf 'iOS SDK: %s\n' "$SDK_PATH"

step "Checking Homebrew."
if ! command -v brew >/dev/null 2>&1; then
    stop_missing "Homebrew is missing. To install Homebrew, paste this line in Terminal and press Return:
/bin/bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\"
Then run this build command again."
fi

step "Checking build tools: xcodegen, meson, ninja, pkg-config."
missing_tools=()
for tool in xcodegen meson ninja pkg-config; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        missing_tools+=("$tool")
    fi
done

step "Checking the Rust target for iPhone (aarch64-apple-ios)."
if ! command -v rustup >/dev/null 2>&1; then
    stop_missing "Rust (rustup) is missing. Install Rust from https://rustup.rs, then run this command again."
fi
if ! command -v cargo >/dev/null 2>&1; then
    stop_missing "Rust (cargo) is missing. Install Rust from https://rustup.rs, open a new Terminal window, then run this command again. If Rust is installed, add ~/.cargo/bin to your PATH."
fi

# MARK: Prepare the build folder.

step "Preparing the build folder: $WORK"
mkdir -p "$WORK" || stop_missing "The build folder could not be made: $WORK"
: > "$LOG"

if [ "${#missing_tools[@]}" -gt 0 ]; then
    step "Installing the missing build tools with Homebrew: ${missing_tools[*]}."
    if ! brew install xcodegen meson ninja pkg-config 2>&1 | tee -a "$LOG"; then
        build_failed
    fi
    for tool in xcodegen meson ninja pkg-config; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            stop_missing "$tool is still missing after Homebrew install. Run brew install $tool, then run this command again."
        fi
    done
else
    printf 'Build tools: all installed.\n'
fi

if ! rustup target list --installed 2>/dev/null | grep -qx "aarch64-apple-ios"; then
    step "Adding the Rust target for iPhone (aarch64-apple-ios)."
    if ! rustup target add aarch64-apple-ios 2>&1 | tee -a "$LOG"; then
        stop_missing "The Rust target aarch64-apple-ios could not be added. Run rustup target add aarch64-apple-ios, then run this command again."
    fi
else
    printf 'Rust target aarch64-apple-ios: installed.\n'
fi

step "Copying the project into the build folder."
mkdir -p "$SRC" || build_failed
if ! rsync -a --delete "$REPO/" "$SRC/" 2>>"$LOG"; then
    build_failed
fi

# MARK: Same steps and same order as the GitHub build workflow.

step "Checking the MacBox property lists and entitlements."
if ! ( cd "$SRC" && plutil -lint MacBox/ios/MacBox/Info.plist MacBox/ios/MacBoxJITHelper/Info.plist MacBox/ios/MacBox/Henge.personal.entitlements ) 2>&1 | tee -a "$LOG"; then
    build_failed
fi


step "Getting the Husk helper project. The first run downloads it; later runs use the copy in the build folder."
if [ ! -d "$HUSK/.git" ]; then
    rm -rf "$HUSK"
    run_logged "Downloading Husk." git clone --depth 1 https://github.com/Leviidev/Husk.git "$HUSK"
else
    printf 'Using the Husk copy already in %s\n' "$HUSK"
    ( cd "$HUSK" && git pull --ff-only --quiet ) >>"$LOG" 2>&1 || true
fi

run_in "$HUSK" "Fetching Husk's third-party sources." \
    bash scripts/fetch_sources.sh
run_in "$HUSK" "Building the iOS libraries Henge needs (libffi, glib, libslirp). This is slow on the first run." \
    bash scripts/build_ios.sh libffi glib libslirp
run_in "$HUSK" "Building Husk's on-device pairing library." \
    bash scripts/build_rppairing_ios.sh

run_in "$SRC" "Copying the prebuilt iOS pieces into the project." \
    zsh ios/scripts/fetch_deps.sh
run_in "$SRC" "Building the restore stack." \
    zsh tools/build_ios_restore.sh
run_in "$SRC" "Building the engine, the Mac helper and the sample files." \
    make ios-lib build/henge-agent.gz build/tl-samples.dmg

if [ "$XCODE_ONLY" = true ]; then
    run_in "$SRC/MacBox/ios" "Making the Xcode project (MacBox.xcodeproj)." \
        xcodegen generate
    if [ ! -d "$PROJECT" ]; then
        printf 'The build did not make MacBox/ios/MacBox.xcodeproj.\n' >> "$LOG"
        build_failed
    fi
    printf '\nThe rest is done in Xcode: choose the project settings, then build and run the app there.\n'
    printf 'Xcode project ready: %s\n' "$PROJECT"
    if ! open "$PROJECT" >> "$LOG" 2>&1; then
        printf 'Xcode did not open by itself. Open Xcode, choose File > Open, and select: %s\n' "$PROJECT"
    fi
    exit 0
fi

run_in "$SRC" "Building and packing MacBox. This is slow on the first run." \
    zsh MacBox/ios/scripts/package_ipa.sh

if [ ! -s "$IPA" ]; then
    printf 'The build did not make %s.\n' "$IPA" >> "$LOG"
    build_failed
fi

# package_ipa.sh ran tools/install_macbox_device.sh after making the unsigned IPA
# (MACBOX_SIGN_INSTALL=1). That step signed MacBox with the Xcode team and installed
# it on the iPhone, over USB or over Wi-Fi with --refresh, and printed the final lines.
