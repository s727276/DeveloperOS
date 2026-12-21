#!/bin/sh
# Developer OS 2.1: check and install Xcode in the Mac with the iOS SDK only.
# No simulators and no separate macOS command line tools are installed.
# Usage: sh vibe-xcode-ios.sh check | install
set -eu
MODE="${1:-check}"
NEED_KB=36700160   # about 35 GB free for the download and unpacked Xcode
space_kb() { df -Pk / 2>/dev/null | awk 'NR==2 {print $4}'; }
human_gb() { awk -v kb="$1" 'BEGIN {printf "%.0f", kb / 1048576}'; }
download_ok() {
  code="$(curl -sS -o /dev/null -L -m 20 -w '%{http_code}' https://developer.apple.com/ 2>/dev/null || echo 000)"
  case "$code" in 2*|3*) echo yes ;; *) echo no ;; esac
}
SPACE_KB="$(space_kb || true)"
[ -n "${SPACE_KB:-}" ] || SPACE_KB=0
case "$SPACE_KB" in ''|*[!0-9]*) SPACE_KB=0 ;; esac
SPACE_OK=no
[ "$SPACE_KB" -ge "$NEED_KB" ] && SPACE_OK=yes
DL_OK="$(download_ok)"
COUNT_GB="$(human_gb "$SPACE_KB")"
echo "SPACE_GB=$COUNT_GB"
echo "NEED_GB=35"
echo "SPACE_OK=$SPACE_OK"
echo "DOWNLOAD_OK=$DL_OK"
if [ "$SPACE_OK" != yes ]; then
  echo "MESSAGE=The Mac does not have enough free space for Xcode. It has ${COUNT_GB} gigabytes free and needs about 35 gigabytes. Free space in the Mac, then try again."
  exit 2
fi
if [ "$DL_OK" != yes ]; then
  echo "MESSAGE=The Mac cannot reach the Apple download site right now. Check the Mac network, then try again."
  exit 3
fi
if [ "$MODE" = check ]; then
  echo "MESSAGE=The Mac has enough space and can reach the Apple download site."
  exit 0
fi
SDK="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)"
if [ -n "$SDK" ] && [ -d /Applications/Xcode.app ]; then
  echo "MESSAGE=Xcode is already installed with the iOS SDK."
  exit 0
fi
if ! command -v xcodes >/dev/null 2>&1; then
  if command -v brew >/dev/null 2>&1; then
    brew install xcodesorg/made/xcodes >/tmp/vibe-xcodes-install.log 2>&1 || true
  fi
fi
if ! command -v xcodes >/dev/null 2>&1; then
  echo "MESSAGE=Xcode needs the xcodes installer, and the Mac has no Homebrew. Ask the agent to install Homebrew or xcodes, approve it in the install card, then try again."
  exit 4
fi
echo "Downloading and installing Xcode with the iOS SDK. No simulators and no separate command line tools."
if ! xcodes install --latest --experimental-unxip --directory /Applications >/tmp/vibe-xcode-install.log 2>&1; then
  echo "MESSAGE=Xcode download or install failed. The log is at /tmp/vibe-xcode-install.log in the Mac."
  exit 5
fi
if [ ! -d /Applications/Xcode.app ]; then
  echo "MESSAGE=Xcode finished, but Xcode.app is not in Applications."
  exit 6
fi
sudo -n xcode-select -s /Applications/Xcode.app/Contents/Developer 2>/dev/null || xcode-select -s /Applications/Xcode.app/Contents/Developer 2>/dev/null || true
SDK="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)"
if [ -z "$SDK" ]; then
  echo "MESSAGE=Xcode is installed, but the iOS SDK was not found."
  exit 7
fi
echo "MESSAGE=Xcode installed with the iOS SDK. No simulators and no command line tools were added."
