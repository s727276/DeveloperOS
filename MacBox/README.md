MacBox, an accessible virtual machine environment that runs macOS for blind users who can't afford a Mac. A fork of Henge (Leviidev), with the emulator and no AI.

MacBox is a second app in this repository. It is a copy of the Developer OS emulator side with all AI removed. It has its own Xcode project, scheme, bundle id and version.

## What MacBox is

- Bundle id: `com.andrew.macbox`
- JIT helper bundle id: `com.andrew.macbox.JITHelper`
- Display name: MacBox
- Version 1.0.0, build 1
- Project folder: `MacBox/ios`
- Xcode project: `MacBox/ios/MacBox.xcodeproj`, scheme `MacBox`

## What is in MacBox

- The Henge emulator engine, the hidden Mac and the boot flow.
- JIT setup: StikDebug, StikJIT, the built-in helper and the other Henge methods.
- macOS install and the Mac account setup.
- The live Mac screen, the full screen Mac view and Mac sound.
- Mac keys and the iPhone keyboard row, the Mac trackpad and sticky keys.
- VoiceOver inside the Mac: turn it on and off from the Mac tab.
- The Settings screen: Mac, Mac account, Apple ID, lid lock, keyboard, keep awake, web remote, iPad vault and JIT.
- The web remote for iPad Safari.
- The Projects tab and the shared folder with the Mac.
- The build scripts.

## What MacBox does not have

- No chat screen.
- No agent.
- No local model manager and no model downloads.
- No llama.cpp and no llama framework.
- No prompt handling and no agent tools.
- No AI settings.

The helper that runs inside the Mac (`tools/vibe-agent.m`) is kept. It does screen reads, Apple ID sign-in, Fill Mac account and the VoiceOver switch. It has no model in it.

## Build on your Mac

Open Terminal on your Mac. Type these lines one at a time and press Return after each.

```
cd ~/DeveloperOS
git pull
bash ~/DeveloperOS/tools/build_macbox.sh
```

The script prints one short line before each step. VoiceOver reads each line.

The script needs Xcode, Homebrew, xcodegen, meson, ninja, pkg-config and Rust. It installs what Homebrew can install. The first run is slow.

When the build is done, VoiceOver says: "Build done." and "IPA ready: .../Desktop/MacBox-1.0.0-unsigned.ipa".

The IPA is on the Desktop:

```
~/Desktop/MacBox-1.0.0-unsigned.ipa
```

Nothing is signed. No password, key or Apple ID value is used.

The build work is in `~/DeveloperOS-build/MacBox`. The log is `~/DeveloperOS-build/build.log`.

### Build from Xcode instead

```
cd ~/DeveloperOS
git pull
bash ~/DeveloperOS/tools/build_macbox.sh --xcode-only
```

The script prepares everything and opens `~/DeveloperOS-build/MacBox/MacBox/ios/MacBox.xcodeproj` in Xcode. Pick your team in Signing and Capabilities, then build and run. No IPA is made.

## Install MacBox on your iPhone

1. Find the IPA on the Desktop: `MacBox-1.0.0-unsigned.ipa`.
2. Send it to your iPhone or open it in a sideloader: SideStore, AltStore, Red Store or Impactor.
3. Sign it with your own Apple ID in the sideloader.
4. Open MacBox.
5. On the Mac tab, follow the buttons in order: Turn On JIT, Install macOS, Start Mac.
6. Open Settings to save your Mac account, Apple ID, keys and web remote. Each control speaks its state and its hint.

## VoiceOver in the app

- The app opens on the Mac tab.
- The status card reads the Mac status, then the buttons that fit that state.
- The small live Mac screen is one button. Double tap to open it full size. Swipe down or use the two-finger scrub to close it.
- Mac keys opens the iPhone keyboard with the Mac key row.
- Mac trackpad opens the trackpad panel with the Mac VoiceOver key.
- The Mac text box has Type and Return.
- All buttons are plain buttons with spoken labels and hints.

## Read the build doc

- [docs/macbox.md](../docs/macbox.md): short lines for VoiceOver.
- [docs/build-on-your-mac.md](../docs/build-on-your-mac.md): the Developer OS build, for reference.

## License and credits

MacBox is free software: you can redistribute it and modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 2 of the License, or any later version. See [LICENSE](LICENSE).

MacBox is a fork of Henge by Leviidev, under GPL-2.0-or-later. The full git history, the license and the credit to Leviidev are kept.

Developer: Andrew · AI assistant that helped build this app: Freebuff AI
