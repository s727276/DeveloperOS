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

## Set up the Mac yourself

MacBox does not set up the Mac for you.
Start Mac starts the Mac at Setup Assistant or the login window.
You set up the Mac yourself with the Mac keys, trackpad or web remote.
MacBox never reads, describes or clicks Setup Assistant on its own.
It does not type your Mac password at login and does not open Terminal at Start.
The Mac tab and the web remote show the live Mac picture and the Mac keys.

If you want to skip Setup Assistant, open Settings, Mac account, and tap "Set up the Mac account and skip Setup Assistant".
It runs only when you tap it.

When the Mac is at the desktop, tap "Set up Mac helper" on the Mac tab or in Settings, Mac.
It opens Terminal in the Mac and types the helper setup command.
It runs only when you tap it.
The Mac helper gives VoiceOver the Mac controls through the Mac accessibility tree, and gives the web remote and the Mac screen text the Mac elements.

## First steps in MacBox

The Mac tab is first.
The live Mac screen is a wide rectangle at the top, full width, just below the Dynamic Island.
The Mac screen is also the Mac trackpad.
Tap Full screen, over the top right of the Mac screen, to open it full size.
Swipe down or use the two-finger scrub to close the full size view.
The status chip and the Mac buttons that fit the current state sit over the Mac screen.
The red button row is gone. There are no red action buttons on the Mac tab.
Turn On JIT comes first.
Install macOS comes next.
Start Mac comes next.
Below the Mac screen is the Mac text box, with Press Return and the shortcuts next to it.
Press Return presses the Return key in the Mac.
It needs no text in the Mac text box.
Use it on the first Setup Assistant screen, "Use English as the main language? Press the Return key".
Press Return opens no iPhone keyboard.
Tap the Mac text box to open the iPhone keyboard with the Mac key row.
The Mac key row has Type, Return, the modifiers, the keys and the shortcuts.
With an empty text box, Return presses the Return key in the Mac.
The Return key goes down, stays down for 80 ms, then goes up.
The shortcuts below the text box send common Mac shortcuts to the Mac.
More shortcuts opens the full key list.
Below Press Return are three rows of Mac keys directly on the Mac tab.
Modifiers: Command, Control, Option and Shift.
Function keys: F1 to F12.
Mac keys: Esc, Tab, Return, Delete, Forward Delete, the four arrows and Space.
Tap a modifier to hold it down in the Mac.
The button shows that it is held, and VoiceOver says "held" and speaks the change.
Tap the held modifier again to release it.
Held modifiers stay down while you touch the Mac screen trackpad.
So Control and Option with a trackpad gesture work as Mac VoiceOver commands.
Held modifiers also go with the next key, then release, like sticky keys.
There is no Fn key: the Mac virtual keyboard has no Fn key.
The Mac key row above the iPhone keyboard still has the same keys and shortcuts.
There is no separate trackpad below the shortcuts. The Mac screen is the trackpad.
Settings, Trackpad color sets the screen surface color around the live Mac picture and saves it.

With VoiceOver off, the Mac screen takes Magic Trackpad gestures.
One finger moves the Mac pointer. Tap to click. Two-finger tap right-clicks.
Two-finger drag scrolls. Double tap and move drags, and a tap lets go.

With VoiceOver on, the Mac screen works like an iPad screen.
Touch the screen and move your finger: VoiceOver reads the Mac control under it.
Swipe left or right to move to the next or previous Mac control.
Double tap to activate the focused Mac control.
VoiceOver stays on. You do not need to turn it off.
The Mac controls come from the Mac accessibility tree through the Mac helper.
This works when the Mac helper is ready.

To use direct trackpad touch with VoiceOver on, choose Direct trackpad touch in the rotor actions.
VoiceOver reads the Mac screen trackpad element. Double tap to start direct touch.
Then every gesture goes straight to the Mac.
To go back to exploring the Mac controls, choose Explore Mac elements in the rotor actions.
To leave the Mac screen, use the VoiceOver escape gesture: two-finger scrub.
You can also choose Go to Mac text box in the rotor actions.
Focus goes back to the Mac text box. The tabs below stay reachable.

## Entitlement checker and low memory frames

Settings has a Diagnostics section, the entitlement checker.
It reads what iOS gave this install, not what the app asked for.
VoiceOver reads each line:

- Increased memory limit: Yes or No.
- Extended virtual addressing: On or Off.
- Memory limit at launch, in GB.
- JIT: On, Starting or Off.
- Skipped frames when memory is low: On or Off.

The section explains what these mean. The Check entitlements again button reads again and speaks the result. MacBox also writes the same line to `Documents/henge.log` at launch and at each boot.

When the increased memory limit is on, the Mac gets the memory you chose, up to the safe limit, and the GPU draws every valid Mac frame even when free memory is low.
When it is off, MacBox gives the Mac less memory and skips a Mac frame when free memory is low, so the Metal driver does not abort the app.
An invalid or absurd GPU pass is always skipped.
At boot the log shows the mode: `pvg: low memory skip on/off (increased memory limit yes/no)`.

## First run: onboarding

The first launch opens the onboarding, a full-screen flow with plain VoiceOver text and large buttons (`OnboardingView.swift`). It stays in the way until it is done, or until you choose Continue without it.

1. Welcome: it explains why the Increased Memory Limit entitlement matters for Mac speed and that SideStore drops it on a free Apple ID.
2. Apple ID sign in inside MacBox, to Apple's developer services (the same service Get More RAM uses): Apple ID, password and the six-digit two-factor code. The Apple ID and password go only in this app's keychain (`macbox.dev.appleid`, `macbox.dev.password`); the code is never saved or logged. If the account has more than one team, a team picker shows.
3. MacBox asks Apple for the team's App IDs, finds `com.andrew.macbox.<TEAMID>` (and `.JITHelper` when it is there), checks `INCREASED_MEMORY_LIMIT`, and turns it on with `PATCH v1/bundleIds/<id>` and a `bundleIdCapabilities` relationship when it is off.
4. Reinstall steps: open SideStore, My Apps, Refresh, reinstall MacBox, keep Documents. Tap I reinstalled.
5. On the next launch MacBox reads `Entitlements.increasedMemory`. When it is on, onboarding moves on. When it is still off, it says so and offers Try the entitlement steps again or Continue without it. The check is never skipped or faked.
6. Then, in order: JIT setup and its pairing file if needed, the macOS install, and Start Mac. Settings, Diagnostics keeps the entitlement checker, and the onboarding has a note that points to it. A new Settings, Diagnostics button, Run onboarding again, opens the flow again.

Everything stays on the iPhone and talks only to Apple. There is no signing server, and no Apple ID or password is ever asked for in a chat, a log or a file.

## What MacBox does not have

No chat screen.
No agent.
No model download.
No AI settings.
No automatic setup driver.
No Setup Assistant screen description.

## Credits

Developer: Andrew · AI assistant that helped build this app: Freebuff AI
