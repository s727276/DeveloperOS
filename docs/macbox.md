# Build and install MacBox

MacBox is the accessible virtual machine app for blind users. It runs macOS on iPhone.
It is a fork of Henge by Leviidev, with the emulator and no AI.
MacBox is version 1.0.0, build 1.
Bundle id: com.andrew.macbox.
JIT helper bundle id: com.andrew.macbox.JITHelper.

## Build on your Mac

Open Terminal on your Mac.

Type this line. Press Return.

```
cd ~/DeveloperOS
```

Type this line. Press Return.

```
git pull
```

Type this line. Press Return.

```
bash ~/DeveloperOS/tools/build_macbox.sh
```

VoiceOver reads one short line before each step.

The first run is slow. It builds the engine and the libraries.

Wait for: "Build done."

Wait for: "IPA ready:".

The IPA is on the Desktop. Its name is:

```
MacBox-1.0.0-unsigned.ipa
```

The build folder is `~/DeveloperOS-build/MacBox`.
The log is `~/DeveloperOS-build/build.log`.

Nothing is signed. No password is used.

## If you want to build in Xcode

Type this line. Press Return.

```
bash ~/DeveloperOS/tools/build_macbox.sh --xcode-only
```

Xcode opens the project `MacBox.xcodeproj`.

Choose your team in Signing and Capabilities.

Build and run in Xcode.

No IPA is made.

## Install on your iPhone

1. Go to the Desktop.
2. Find `MacBox-1.0.0-unsigned.ipa`.
3. Open the IPA in SideStore, AltStore, Red Store or Impactor.
4. Sign it with your own Apple ID.
5. Open MacBox on the iPhone.
6. On the Mac tab, tap Turn On JIT.
7. Tap Install macOS. Wait for the Mac.
8. Tap Start Mac.
9. Open Settings to save your Mac account and other choices.

## First steps in MacBox

The Mac tab is first.
The status card reads the Mac state.
Turn On JIT comes first.
Install macOS comes next.
Start Mac comes next.
Mac keys opens the Mac key row.
Press Return presses the Return key in the Mac.
It needs no text in the Mac text box.
Use it on the first Setup Assistant screen, "Use English as the main language? Press the Return key".
Press Return opens no iPhone keyboard.
Mac trackpad opens the trackpad.
Turn on VoiceOver in the Mac turns on Mac VoiceOver.
Turn off VoiceOver in the Mac turns it off.
The Mac text box has Type and Return.
With an empty text box, Return presses the Return key in the Mac.
The Return key in the Mac key row also presses the Return key when the text box is empty.
The Return key goes down, stays down for 80 ms, then goes up.
Double tap the small live Mac screen to open it full size.
Swipe down to close the full screen view.

## What MacBox does not have

No chat screen.
No agent.
No model download.
No AI settings.

## Credits

Developer: Andrew · AI assistant that helped build this app: Freebuff AI
