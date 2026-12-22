#!/bin/bash
# Build the unsigned Developer OS 2.6.1 IPA on your own Mac with one command.
# Usage: bash ~/DeveloperOS/tools/build_local.sh
#        bash ~/DeveloperOS/tools/build_local.sh --xcode-only
#
# The script copies the project into ~/DeveloperOS-build and does all the build work there.
# It prints a short plain line before each step, and speaks through VoiceOver in Terminal.
# At the end the IPA is on the Desktop as DeveloperOS-2.6.1-unsigned.ipa.
# With --xcode-only, the script stops after it prepares everything and makes the Xcode
# project, then opens the project in Xcode. Xcode builds and runs the app. No IPA is made.
# Nothing is signed and no password, key, or Apple ID value is used or printed.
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

XCODE_ONLY=false
for arg in "$@"; do
    case "$arg" in
        --xcode-only)
            XCODE_ONLY=true
            ;;
        -h|--help)
            printf 'Usage: bash tools/build_local.sh [--xcode-only]\n'
            printf '  No option:   build the unsigned IPA and copy it to the Desktop.\n'
            printf '  --xcode-only: prepare everything, make the Xcode project, and open it in Xcode. No IPA.\n'
            exit 0
            ;;
        *)
            printf 'Unknown option: %s\n' "$arg"
            printf 'Usage: bash tools/build_local.sh [--xcode-only]\n'
            printf '\nBuild failed.\n'
            exit 1
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK="${DEVELOPEROS_BUILD_DIR:-$HOME/DeveloperOS-build}"
HENGE="$WORK/Henge"
HUSK="$WORK/Husk"
LLAMA="$WORK/llama.cpp"
LOG="$WORK/build.log"
IPA_NAME="DeveloperOS-2.6.1-unsigned.ipa"
IPA="$HOME/Desktop/$IPA_NAME"
PROJECT="$HENGE/ios/DeveloperOS.xcodeproj"

export HUSK
export IOS_DEPS="$HUSK/build/ios-arm64/sysroot"
export HENGE_ENTITLEMENTS="Henge/Henge.personal.entitlements"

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
mkdir -p "$HENGE" || build_failed
if ! rsync -a --delete "$REPO/" "$HENGE/" 2>>"$LOG"; then
    build_failed
fi

# MARK: Same steps and same order as the GitHub build workflow.

run_in "$HENGE" "Checking the Mac helper (tools/vibe-agent.m)." \
    xcrun --sdk macosx clang -arch arm64 -mmacosx-version-min=12.0 -fobjc-arc -Wall -Wextra -fsyntax-only tools/vibe-agent.m
run_in "$HENGE" "Checking the shared server code (host/share.c)." \
    xcrun --sdk macosx clang -fsyntax-only -std=c11 -Wall -Wextra -Icore -Ihost -Idevices host/share.c
run_in "$HENGE" "Checking the app property list (Info.plist)." \
    plutil -lint ios/Henge/Info.plist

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

step "Checking llama.cpp for the on-device local model."
if [ ! -d "$LLAMA/build-apple/llama.xcframework" ]; then
    if [ -d "$LLAMA/.git" ]; then
        run_in "$LLAMA" "Updating llama.cpp to version b13551." \
            git fetch --depth 1 origin tag b13551
        run_in "$LLAMA" "Switching llama.cpp to version b13551." \
            git checkout -q b13551
    else
        rm -rf "$LLAMA"
        run_logged "Downloading llama.cpp (version b13551)." \
            git clone --depth 1 --branch b13551 https://github.com/ggml-org/llama.cpp "$LLAMA"
    fi
    run_in "$LLAMA" "Building llama.cpp for iPhone. This is slow on the first run." \
        ./build-xcframework.sh ios-device
else
    printf 'llama.cpp for iPhone: already built.\n'
fi
if [ ! -d "$LLAMA/build-apple/llama.xcframework" ]; then
    stop_missing "llama.cpp did not make llama.xcframework in $LLAMA/build-apple. Run this command again."
fi

step "Copying llama.xcframework into the project's deps folder."
mkdir -p "$HENGE/ios/deps" || build_failed
rm -rf "$HENGE/ios/deps/llama.xcframework"
if ! cp -R "$LLAMA/build-apple/llama.xcframework" "$HENGE/ios/deps/llama.xcframework" 2>>"$LOG"; then
    build_failed
fi

run_in "$HENGE" "Copying the prebuilt iOS pieces into the project." \
    zsh ios/scripts/fetch_deps.sh
run_in "$HENGE" "Building the restore stack." \
    zsh tools/build_ios_restore.sh
run_in "$HENGE" "Building the engine and the Mac helper." \
    make ios-lib build/henge-agent.gz

if [ "$XCODE_ONLY" = true ]; then
    run_in "$HENGE/ios" "Making the Xcode project (DeveloperOS.xcodeproj)." \
        xcodegen generate
    if [ ! -d "$PROJECT" ]; then
        printf 'The build did not make ios/DeveloperOS.xcodeproj.\n' >> "$LOG"
        build_failed
    fi
    printf '\nThe rest is done in Xcode: choose the project settings, then build and run the app there.\n'
    printf 'Xcode project ready: %s\n' "$PROJECT"
    if ! open "$PROJECT" >> "$LOG" 2>&1; then
        printf 'Xcode did not open by itself. Open Xcode, choose File > Open, and select: %s\n' "$PROJECT"
    fi
    exit 0
fi

run_in "$HENGE" "Building and packing the app. This is slow on the first run." \
    zsh ios/scripts/package_ipa.sh

step "Copying the finished IPA to the Desktop."
if [ ! -f "$HOME/Desktop/DeveloperOS.ipa" ]; then
    printf 'The build did not make Desktop/DeveloperOS.ipa.\n' >> "$LOG"
    build_failed
fi
if ! cp -f "$HOME/Desktop/DeveloperOS.ipa" "$IPA" 2>>"$LOG"; then
    build_failed
fi
if [ ! -s "$IPA" ]; then
    build_failed
fi

printf '\nBuild done.\n'
printf 'IPA ready: %s\n' "$IPA"
