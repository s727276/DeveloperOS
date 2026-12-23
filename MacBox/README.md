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

The helper that runs inside the Mac (`tools/vibe-agent.m`) is kept. It reads the Mac accessibility tree for VoiceOver on the Mac screen and the web remote text, with no model in it. MacBox never reads, describes or clicks Setup Assistant on its own. Start Mac does not type your Mac password or open Terminal. The manual **Set up Mac helper** button on the Mac tab and in Settings, Mac opens Terminal and types the helper setup command only when you tap it.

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
- The live Mac screen is a wide rectangle across the top. The screen is also the Mac trackpad. The status chip, the Full screen button and the Mac buttons that fit the state sit over it. Tap Full screen to open it full size; swipe down or use the two-finger scrub to close it.
- Below the Mac screen: the Mac text box, Press Return and the common shortcuts, plus More shortcuts.
- With VoiceOver off, Magic Trackpad gestures on the Mac screen go straight to the Mac: one finger moves the pointer, tap clicks, two-finger tap right-clicks, two-finger drag scrolls, double tap and move drags.
- With VoiceOver on, the Mac screen works like an iPad screen: touch exploration reads the Mac control under the finger, swipes move between controls, and double tap activates. To use direct trackpad touch, choose Direct trackpad touch in the rotor actions and double tap the "Mac screen trackpad" element to start. Choose Explore Mac elements to go back. Use the two-finger scrub or choose Go to Mac text box to leave and focus the text box.
- Settings, Trackpad color picks the color of the Mac screen surface around the live picture. It is saved and applied at once.
- Tap the Mac text box to open the iPhone keyboard with the Mac key row (Type, Return, modifiers, keys and shortcuts).
- All buttons are plain buttons with spoken labels and hints.

## Read the build doc

- [docs/macbox.md](../docs/macbox.md): short lines for VoiceOver.
- [docs/build-on-your-mac.md](../docs/build-on-your-mac.md): the Developer OS build, for reference.

## License and credits

MacBox is free software: you can redistribute it and modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 2 of the License, or any later version. See [LICENSE](LICENSE).

MacBox is a fork of Henge by Leviidev, under GPL-2.0-or-later. The full git history, the license and the credit to Leviidev are kept.

Developer: Andrew · AI assistant that helped build this app: Freebuff AI
