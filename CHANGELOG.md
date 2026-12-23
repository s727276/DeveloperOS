## MacBox 1.0.0 (1)

- **Light logging in the drawing path (lag fix).** The per-frame and periodic logging added for the boot crash fix is gone from the GPU replay (`devices/pvg_metal.m`). No `pass drawn` line every 10 seconds, no per-2000-exec stats lines, and no per-frame line in the drawing path. What stays: the boot step lines and the entitlement line in `Documents/henge.log`; one `pass skipped` line per reason at most every 10 seconds (invalid and absurd passes are still skipped and still logged, and the pass guards are unchanged); and one summary line at boot and one at stop with passes, skipped (large, low memory), execs, draws, failed and the memory available before jetsam (`hengevm: pvg-metal: summary at boot/stop: ...`, called from `henge-vm.c` through `hv_pvg_lite_log_summary`/`hv_pvg_metal_log_summary`). Footprint lines are kept but limited to one every 60 seconds and only while the Mac is starting: `HengeLog.setFootprintLogging(true)` in `VibeSession.swift` when a start begins, off when the helper is ready, the start fails or the Mac stops, and the running-Mac footprint line in `SessionView.swift` is removed. `HengeLog.log` (`HengeLog.swift`) is now cheap and safe to call often: a line that repeats the one before it within 2 seconds is dropped, the repeat filter and rate table are under a short lock that never spans a write, and if the log writer is busy the line is dropped and counted (`HengeLog.droppedCount`) instead of blocking the caller, so a frame or GPU thread never waits on a file write. New `HengeLog.logEvery(tag, key, every: seconds) { message }` builds the text only when it will be written. The Diagnostics entitlement checker and the pass guards stay. MacBox stays 1.0.0 build 1. `ios/Henge` and `codemagic.yaml` are unchanged.
- **First-run onboarding: increased memory limit entitlement, then JIT and macOS.** New `OnboardingView.swift` shows a full-screen onboarding on the first launch (`RootView` in `HengeApp.swift`) and keeps showing it until it is done or the user continues without the increased memory limit. It uses plain VoiceOver text, announcements, large `VibeButtonStyle` buttons and `Desk` colors. Steps: (1) Welcome explains why the Increased Memory Limit entitlement matters for Mac speed and that SideStore drops it on a free Apple ID; (2) Apple ID sign in inside MacBox against Apple's developer services, the same service Get More RAM uses: Apple ID, password and six-digit two-factor code, with clear error text; a team picker shows when the account has more than one team. The Apple ID and password are stored only in this app's keychain (`macbox.dev.appleid`, `macbox.dev.password`), the code is never saved, and no credential is ever logged or written to a file; (3) MacBox fetches the team's App IDs with `v1/bundleIds`, finds `com.andrew.macbox.<TEAMID>` and `.JITHelper` when present, checks `INCREASED_MEMORY_LIMIT`, and turns it on with `PATCH v1/bundleIds/<id>` and a `bundleIdCapabilities` relationship; (4) reinstall steps for SideStore (My Apps, Refresh, reinstall MacBox, keep Documents) with an I reinstalled button; (5) on the next launch it reads `Entitlements.increasedMemory`: when it is on, onboarding moves on, when it is still off it says so and offers Try the entitlement steps again or Continue without it, and it never skips or fakes the check; (6) then, in order, JIT setup (`JITSetupFlow`, pairing file when needed), the macOS install (`InstallView`) and Start Mac; the Diagnostics entitlement checker stays and onboarding points to it, and Settings › Diagnostics has a new Run onboarding again button. The Apple sign-in, the on-device anisette data and the SRP-6a client live in new `DeveloperServices.swift` (own implementation, no third-party code copied; on-device anisette through the AuthKit framework, no anisette server), and everything is local to the iPhone: no signing server and no credentials in any chat. `docs/macbox.md` updated. MacBox stays 1.0.0 build 1. `ios/Henge` and `codemagic.yaml` are unchanged.
- **Entitlement checker and conditional low memory frame skipping.** Settings now has a Diagnostics section, the entitlement checker. It reads this install with `SecTaskCopyValueForEntitlement` (`Entitlements.swift`) and shows, as plain VoiceOver text: Increased memory limit: Yes or No; Extended virtual addressing: On or Off; Memory limit at launch in GB; JIT: On, Starting or Off; and Skipped frames when memory is low: On or Off, with a short plain explanation. The Check entitlements again button reads again, announces the line and writes it to `Documents/henge.log`; the same line is logged at launch. The GPU replay low memory skip is now conditional: `devices/pvg_metal.m` always skips an invalid or absurd pass (sample count not 1, 2 or 4, out-of-range render target or attachment, a pass over 512 MB), but it skips a valid pass for low memory only when the increased memory limit entitlement is not in force. With the entitlement, every valid pass is drawn, and the memory is logged (`pass drawn: ... MB asked, ... MB available (low memory skip off)`) when it is tight. Before each boot Swift calls the new `henge_vm_set_low_memory_skip` (`henge-vm.h`/`henge-vm.c`, `hv_pvg_metal_set_low_memory_skip` in `devices/pvg_lite.h`/`pvg_metal.m`) from `Entitlements.applyLowMemorySkipMode` in `GuestMemory.prepare`, and logs `pvg: low memory skip on/off (increased memory limit yes/no)`. The 4 GB default Mac memory and the `GuestMemory` cap stay for installs without the entitlement; with it, the Mac gets the memory you chose, up to the existing safe limit (free storage and address space). MacBox stays 1.0.0 build 1. `ios/Henge` and `codemagic.yaml` are unchanged.
- **Boot crash fix: the GPU replay no longer lets Metal abort the app.** On iPhone OS 27 the app was ended at Mac boot with SIGABRT in `HvReplay beginPass`, inside Metal's `renderCommandEncoderWithDescriptor:` (AGX `beginRenderPass` to `IOGPUCommandBufferStorageAllocResourceAtIndex`); the kernel had also failed three `mach_vm_allocate_kernel` calls, so memory was short. MacBox now checks each render pass before it makes the encoder: a raster sample count that is not 1, 2 or 4 goes to 1; a render target over 8192 pixels on a side, over 4096 by 4096 pixels or over 1024 layers is skipped; attachments with no size, a size over 8192, or a level or slice past the texture are skipped; a pass whose attachments need more than 512 MB is skipped; and on iOS a pass is skipped when under 256 MB is left before jetsam or when it needs more than what is left minus 96 MB. Each skip is written once to the log (`pass skipped: ...`), the 2000-exec stats line now also gives passes and skipped counts (large and low memory), and the screen presenter guards its own render encoder and skips the frame instead of using a nil one. The crash checks from the last build stay. The Mac also gets less RAM: a new Mac asks 4 GB instead of 6 GB on a 12 GB device and 6 GB instead of 8 GB on a 16 GB device, and `GuestMemory.prepare` caps the guest RAM at boot to what is available before jetsam minus 1.5 GB (never below 3 GB for that reason alone), logging the cap. MacBox stays 1.0.0 build 1. `ios/Henge` and `codemagic.yaml` are unchanged.
- **Boot log lines and frame safety.** MacBox now writes short, plain lines to `Documents/henge.log` at each boot step: start request, chosen Mac, guest RAM, `henge_vm_boot` begin and return, each virtual machine state change, helper ready or not, the 75 second status fallback, the Mac stop outcome, and the manual helper setup. It also writes the app footprint (phys, resident and available before jetsam) at boot start, after the Mac starts, when the helper is ready and about every 10 seconds while the Mac boots, so the next kill or crash shows the last step and the memory headroom. The boot framebuffer copy in `henge-vm.c` and the Swift readers in `BootDisplay.swift` and `VibeBootProgress.swift` now reject a frame with no pixels, a bad size or a stride shorter than a row, instead of copying past its end. MacBox stays 1.0.0 build 1.
- **Setup Assistant screen description and all automatic setup removed.** MacBox never reads, describes or clicks Setup Assistant on its own, and it never sets up the Mac for you. Removed: the Automatic setup driver switch and its Settings section, `autoSetup`, `performSetupTap`, `fillSetupAccount`, the `setupTick` screen polling and its spoken setup lines (`VibeSetup.swift` is deleted), the Vision screen reader and `VibeScreen.fromVision`, the Fill Mac account in Setup Assistant button and `VibeAccountFill`/`VibeAccountFillPolicy`, and the Mac VoiceOver switch in Settings (`setMacVoiceOver`, the `voiceOverOn` flag in the web remote). Start Mac no longer runs the single-user account setup, does not type the saved Mac password at login, and does not open Terminal or run the helper command. The new manual **Set up Mac helper** button on the Mac tab and in Settings, Mac opens Terminal and types the helper setup command only when tapped. The new manual **Set up the Mac account and skip Setup Assistant** button in Settings, Mac account runs `VibeProvision` only when tapped. Kept: live Mac screen, Mac screen as trackpad, Mac keys and held modifiers, text box, Press Return, shortcuts, full screen view, VoiceOver exploring Mac elements through the Mac accessibility tree, web remote live picture and keys, Trackpad color, Start Mac, Stop Mac, Turn On JIT and Install macOS. `VibeSetup.click` moved to `MacPointer.swift`. `docs/macbox.md` and `MacBox/README.md` updated. MacBox stays 1.0.0 build 1. Developer OS and `codemagic.yaml` are unchanged.
- **MacBox added as a second app.** MacBox is an accessible virtual machine environment that runs macOS for blind users who can't afford a Mac. It is a fork of Henge (Leviidev), with the emulator and no AI. It lives in `MacBox/` with its own Xcode project, scheme, bundle id `com.andrew.macbox` (JIT helper `com.andrew.macbox.JITHelper`), version 1.0.0 build 1, README and GPL-2.0-or-later license.
- **AI removed from MacBox.** No chat screen, no agent, no local model manager or downloads, no llama.cpp or llama framework, no agent tools or AI settings. The Mac tab replaces the chat: status card, live Mac view, Start, Wake, Stop, Install, JIT, Mac keys, Mac trackpad and the Mac VoiceOver switch.
- **Build MacBox.** `bash ~/DeveloperOS/tools/build_macbox.sh` makes `~/Desktop/MacBox-1.0.0-unsigned.ipa`. See `MacBox/README.md` and `docs/macbox.md`.
- **Press Return on the Mac tab.** A new **Press Return** button sits next to **Mac keys**. It sends a real Return key press to the Mac (key down, 80 ms hold, key up) with no text and without opening the iPhone keyboard. VoiceOver label: "Press Return". Hint: "Presses the Return key in the Mac". Spoken result: "Sent Return to the Mac." The **Return** key in the Mac key row and in **More shortcuts** now sends the same paced real Return, and with an empty text box it always presses Return, even when **Return key sends line breaks** is off. The key code was already correct (Linux 28, HID usage 0x28); the old press went down and up in the same instant. No version change: MacBox stays 1.0.0 build 1.
- **Mac keys on the Mac tab: held modifiers, Function keys and common keys.** Below Press Return are three rows of keys directly on the Mac tab, so no extra button is needed. The modifier row has Command, Control, Option and Shift. A tap latches a modifier and holds it down in the Mac; the button shows it is held, and VoiceOver gives the label "Command, modifier", the value "held" or "not held", and speaks when it is held or released. A second tap releases it. Held modifiers stay down while the user touches the Mac screen trackpad, so Control and Option with a gesture work as Mac VoiceOver commands, and they go with the next key, then release, like sticky keys. The held state lives in `MacKeyboardState.held` and the keys stay down in the Mac, so it survives VoiceOver focus moving away from the button and reach the Mac engine. A second row has F1 to F12, and a third row has Esc, Tab, Return, Delete, Forward Delete, the four arrows and Space (plain VoiceOver labels, for example "F1, function key" and "Escape, Mac key"). The Mac key row above the iPhone keyboard, the text box, Press Return and the shortcuts stay as they were. There is no Fn key: the Mac virtual keyboard has no Fn key. MacBox stays 1.0.0 build 1. Developer OS and `codemagic.yaml` are unchanged.
- **The Mac screen is the trackpad.** The separate Mac trackpad below the shortcuts is removed. The live Mac screen rectangle at the top is the touch surface, and the Trackpad color now forms the surface color and border around the live Mac picture. With VoiceOver off, the screen takes the same Magic Trackpad gestures as before (one finger moves the pointer, tap clicks, two-finger tap right-clicks, two-finger drag scrolls, double tap and move drags). With VoiceOver on, the screen works like an iPad screen: touch exploration reads the Mac control under the finger from the Mac accessibility tree through the Mac helper, swipes left and right move between controls, and double tap activates the focused control. VoiceOver stays on. The rotor actions on the Mac screen let the user choose Direct trackpad touch or Explore Mac elements, and Go to Mac text box; the two-finger scrub also leaves the screen and focuses the Mac text box. The Mac screen trackpad element keeps the trackpad color name as its value and a hint that explains how to switch. A new Full screen button sits over the top right of the Mac screen. The web remote already sends Magic Trackpad touches from the streamed Mac screen picture, so it needs no change. MacBox stays 1.0.0 build 1. Developer OS and `codemagic.yaml` are unchanged.
- **Mac tab redesign.** The red button row on the Mac tab (Mac keys, Press Return, Mac trackpad, Turn on VoiceOver in the Mac, Turn off VoiceOver in the Mac) is removed, and the Mac tab has no red action buttons. The live Mac screen is now a wide rectangle across the top, full width, just below the Dynamic Island; double tap it for the full size view. Directly below it is the Mac text box with **Press Return** and the shortcuts next to it. Directly below that, on the same screen, is the Mac trackpad with its own background color. The trackpad is a VoiceOver direct touch area: label "Mac trackpad", a hint with the gestures, the color name as its value, double tap to start direct touch, and the VoiceOver escape gesture (two-finger scrub) leaves it and returns focus to the Mac text box. Settings has a new **Trackpad color** picker (Teal by default, saved and applied live). MacBox stays 1.0.0 build 1. Developer OS and `codemagic.yaml` are unchanged.
- **Developer OS is unchanged.** Version stays 2.6.2, build 25. `codemagic.yaml` is unchanged.

# Changelog

Henge collects the fixes from the community forks of [Leviidev/Henge](https://github.com/Leviidev/Henge)
into one build, with a few additions, aimed above all at iPad (tested hardware: iPad Pro M4).
Every change keeps its original author in the git history.

## Developer OS 2.6.2 (25)

### Set up the Mac account and skip Setup Assistant

- **New Settings button: Set up the Mac account and skip Setup Assistant** (Settings, Mac account). It stops the Mac if it is running, boots its disk once in single-user mode with `-s -v serial=11` (the same `VibeProvision` setup as the first Start), unlocks and mounts the Data volume, starts opendirectoryd, creates the saved user with the saved full name and account name, sets the saved password, writes the auto-login password file, sets language and region, and writes `/private/var/db/.AppleSetupDone`. It then restarts the Mac normally at the desktop. Nothing is typed into Setup Assistant; the password stays in the keychain and inside macOS, and is never written in a chat message, a status line or a log.
- **Works on an installed Mac at Setup Assistant.** The single-user boot runs on a disk that is already installed, not only before the first start. The button stops a running or paused Mac first, and the setup changes nothing when `.AppleSetupDone` already exists or a user with UID 501 or higher exists.
- **Why the setup missed before.** 2.6.0/2.6.1 ran `VibeProvision` only when `VirtualMac.vibeSetupPending` was true. `Installer.start` set that flag only for a fresh install done while a complete account was already saved, and `runHiddenMac` cleared it after one run. A Mac installed before 2.6.0, or installed before the account was saved, never ran it; after one failed or skipped run Start never tried again; and there was no way to run the setup on a Mac already at Setup Assistant. Now Start runs the setup when `vibeSetupPending == true` or when `vibeSetupChecked != true` and a complete account is saved. `vibeSetupChecked` records that a run finished, so a failed run does not repeat on every Start; a `.skipped` run (no saved account) leaves it unset.
- **Each step is reported** in the chat and in the button's spoken result: stopping the Mac, starting the setup, waiting for the single-user prompt, creating the account, writing the setup-done flag (.AppleSetupDone), and restarting the Mac. A failed step gives a plain reason and points to Fill Mac account in Setup Assistant as the fallback.
- **Fill Mac account in Setup Assistant is unchanged** and stays as a separate button.
- Version 2.6.2, build 25. `tools/build_local.sh` makes `DeveloperOS-2.6.2-unsigned.ipa` on the Desktop. `codemagic.yaml` is unchanged.

## Developer OS 2.6.1 (24)

- **Fill Mac account in Setup Assistant works without the Mac helper.** On a Mac that stops at Setup
  Assistant there is no user, so the helper that runs inside macOS is not installed and
  `session.agentReady` is false. `VibeAccountFill.run` no longer requires `agentReady` (it still
  requires `vmState == 1`, and the Mac not busy). When the helper is ready it keeps the read-only
  `ax` focus path. When the helper is not ready it reads the Mac screen with the existing Setup
  Assistant reader (`MacPreview.capture` plus `VibeSetup.readScreen`, the same reader the screen
  chat and web remote use) and types with `Keys.typeSlowly` and `Keys.press(Keys.tab)`, the VM
  keyboard that needs no helper. `VibeSession.readSetupAssistantFocus()` no longer checks
  `agentReady` itself (`requestAXTree` still does).
- **Same safety checks without the helper.** `VibeAccountFillPolicy.screenSnapshot` turns the read
  screen into a snapshot. It accepts only the Setup Assistant account screen: the name field, then
  the account name, then the password in a secure field, then the confirm password when the screen
  shows that field. It types nothing when the screen is another setup step, has no readable account
  fields, or does not show the field for the current step ("Waiting for the ... field. Nothing
  typed." or "The Mac screen does not show the account fields. Nothing typed."). The password never
  appears in a status line, log or chat message.
- **Pre-first-start account setup kept and reported.** `Installer.start` still sets
  `VirtualMac.vibeSetupPending = true` for a fresh Mac installed while a Mac account is saved, and
  `VibeSession.runHiddenMac` still runs `VibeProvision.run` before the first normal start. A
  skipped or failed run posts its plain reason in the chat status; the Setup Assistant fill is now
  a working fallback when the Mac reaches Setup Assistant.
- **Version** 2.6.1, build 24 in `ios/Henge/Info.plist`; `tools/build_local.sh`,
  `docs/build-on-your-mac.md` and the README name 2.6.1, so the IPA is
  `DeveloperOS-2.6.1-unsigned.ipa`. `--xcode-only` still works. Nothing was built on a Mac here:
  the Swift changes still need a typecheck and an IPA build on Andrew's Mac.

## Developer OS 2.6.0 (23)

- **Skip Setup Assistant on a newly installed Mac.** Settings, Mac account keeps the saved
  full name, account name and password (keychain only) and adds Language (default English)
  and Region (default United States). `Installer` marks a fresh Mac installed while an
  account is saved (`VirtualMac.vibeSetupPending`). On its first Start, `VibeProvision.swift`
  boots the disk once in single-user mode, drives the root shell on the serial port, creates
  the account (UID 501, admin), sets the password, writes `/etc/kcpassword` and
  `autoLoginUser` for automatic sign-in, sets language and region, turns off the extra
  setup choices, writes `/private/var/db/.AppleSetupDone`, and restarts the Mac. If the disk
  is already set up (.AppleSetupDone or a user with UID 501 or higher) nothing is changed.
  On failure the VM is stopped and Setup Assistant remains, with Fill Mac account kept as
  the fallback. No agent turn is used and the password never appears in a log, reply, error
  or chat.
- **Engine support.** `host/dt_fixup.c` has `hv_dt_fixup_set_boot_args`: a one-boot command
  line written into `boot_args->CommandLine` (offset 108, 1024 bytes) while iBoot runs and
  re-applied every poll if iBoot writes its own; it is not stored in NVRAM and a later boot
  does not inherit it. `HvVmConfig.boot_args`, `henge_vm_set_boot_args`,
  `henge_vm_serial_read/write/clear` expose it to the app. The PL011 output is captured in a
  128 KB ring instead of stdout; input is fed with `hv_pl011_receive`. `-s -v serial=11`
  gives the single-user root shell on the serial port (the recipe used by the community
  vmapple images). Why single-user instead of an offline disk write: Henge has no APFS
  driver and the fresh Data volume is protected by the Secure Enclave keystore, so only
  macOS itself can write `.AppleSetupDone` and the user database.
- **The Mac helper keeps the saved language and region.** `tools/vibe-agent.m` reads
  `/Users/Shared/.henge-language` (written by VibeProvision) instead of always forcing
  English (United States).
- **Shared folder IPA install.** The Projects tab now has **Install with pairing file** on
  IPA rows in `Documents/Shared` (the folder the Mac helper already feeds one way from
  `~/Henge`). `VibeIPAInfo.swift` reads `Payload/*.app/Info.plist` from the IPA zip (stored or
  deflated), and `VibePairingInstall` installs it with the saved pairing file. Settings and
  Projects explain how the shared folder works, in plain VoiceOver text.
- **Version** 2.6.0, build 23 in `ios/Henge/Info.plist`; `tools/build_local.sh`,
  `docs/build-on-your-mac.md` and the README carry the 2.6.0 names. `--xcode-only` still
  works and no GitHub Actions build was started.
- **Not yet proven on a real Mac:** the Setup Assistant skip, automatic desktop sign-in and
  the serial single-user session. The host C test `tests/test_dt_fixup.c` covers the
  boot-args rewrite on Linux.

## Unreleased

### The screen is a Magic Trackpad 2
- The session's trackpad is no longer a relative mouse: the engine presents it to the Mac as
  a Magic Trackpad 2 (Apple's vendor multitouch format) on the xHCI USB bus, so the guest's
  own multitouch engine does the pointing and gestures: two-finger scroll, three-finger
  swipes for Spaces, Mission Control and App Exposé, two-finger taps for right-click, and so
  on. Settings > Trackpad picks the input mode: the touchscreen itself, or the volume buttons.
- **Touchscreen mode**: a quick tap is a left click, a quick two-finger tap is a right click,
  and touching then holding presses the button down so moving drags.
- **Volume-button mode** (iPhone): up is left click, down is right click (or swap them), and
  the surface only points and gestures. Settings offers three ways to read the buttons:
  *delay hold* (wait to detect a hold, so the click lags), *tap then drag* (click at once,
  then press down if still held), and *camera intercept* (true press/release via the camera;
  it always runs a frame stream, which the capture interaction needs, so the camera stays on).
- The session controls are now shown with a four-finger tap, leaving three fingers free for
  the Mac's own gestures.
- `devices/xhci.c` generalises the xHCI host to two USB devices (the keyboard and the
  trackpad). The report format follows the Linux kernel's `hid-magicmouse` MT2 support and
  VoodooInput's Magic Trackpad II emulation.

## 0.2.0 (100)

Based on upstream `main` at b744a78.

### Display colour
- macOS no longer looks pale: the half-float display surface is shown as WindowServer wrote it
  instead of being sRGB-encoded a second time. Colour probe for diagnosis (`HV_COLOR_PROBE`).
  — [hungbenjamin402](https://github.com/hungbenjamin402/Henge)
- Colour matching for the iPad's P3 panel (the Mac's frames are tagged sRGB), with live
  *Color matching*, *Linear color conversion* and *Brightness* controls in the session's Details.
  — [sonnx0868](https://github.com/sonnx0868/Henge)

### iPad, Magic Keyboard and trackpad
- Magic Keyboard scrolling calibrated, smoother input, and the device's thermal state in Details.
- Smaller, sharper pointer on iPad, with a size and a sharp-edges setting.
- Video planes copied through the IOSurface's real layout.
  — all three: [sonnx0868](https://github.com/sonnx0868/Henge)
- iPadOS's own hide-keyboard key ends typing, so the Mac takes the full screen again.
  — [gavinnolan](https://github.com/gavinnolan/Henge)
- Screen modes for a Mac on iPad: *Retina* (every pixel of the panel, at 2x), *Performance*
  (about 30% fewer pixels), *Fit this iPad* and *16:9*. Retina is opt-in: it costs a lot of
  emulated GPU work.
  — Retina from [AdamLovattDevOps](https://github.com/AdamLovattDevOps/Henge), Performance from sonnx0868
- 120 Hz ProMotion support, 4 GB default memory on 8 GB iPads, sampling profiler and GPU
  trace/shader dump tools. — [AdamLovattDevOps](https://github.com/AdamLovattDevOps/Henge)

### External display
- A Mac on an external display before iOS 27 too (iOS 17–26), the picture coming back to the
  device when the monitor is unplugged, and unplugging one display no longer freezes the others.
  — [hungbenjamin402](https://github.com/hungbenjamin402/Henge)

### JIT
- At launch, LocalDevVPN is connected first when it is off.
  — [braedonsaunders](https://github.com/braedonsaunders/Henge) (upstream PR #3)
- JIT on cellular: explains the failure and retries instead of blaming LocalDevVPN.
- Personal (free) teams can sign the app: `HENGE_ENTITLEMENTS`.
  — both: [hungbenjamin402](https://github.com/hungbenjamin402/Henge)

### Additions
- **About This Mac can report the device Henge runs on**: a per-Mac *About This Mac*
  setting makes the Mac say it is this iPhone/iPad, with its chip (the config region's
  SoC name) and its name (a boot-time fixup of the firmware's Apple ADT device tree,
  `host/dt_fixup.c`; nothing on disk is patched). A second toggle also reports a model
  identifier so the guest shows a matching icon: the real one when the guest macOS
  knows it, else the newest equivalent it recognises — an iPhone 18 Pro Max on Sequoia
  reports iPhone17,2 (the 16 Pro Max) while the name stays "iPhone 18 Pro Max"
  (`DeviceIdentity.swift`, `make test-identity`).
  CLI: `--soc-name`, `--product-name`, `--model-id`, `--serial`, `--model`.
- **Performance settings** (Settings → Performance), applied each time a Mac starts:
  - *Mac refresh rate*: 60 Hz by default. Every frame is emulated and replayed, so 120 Hz
    halves the CPU left to apps; 120 Hz stays available.
  - *Faster disk writes* (on): `F_BARRIERFSYNC` instead of a full `fsync`.
  - *Quicker wake from idle* (off): an idle CPU watches for work for 50 µs before sleeping.
  - *Superblocks (experimental)* (off): translated code runs on past conditional branches.
  - `Documents/henge-env.txt` still overrides everything.
- **Hide the session controls**: a button left of Keyboard hides the bar over the Mac; a
  four-finger tap brings it back (a hint says so the first three times). iPadOS's own
  three-finger undo/copy/paste bar is turned off inside the session so it doesn't interfere.
- Merges kept the Xcode 27 build: the built-in StikJIT helper and the Liquid Glass icon stay
  (the m4 fork's Xcode 16 changes, which remove them, are left out).
- Display name back to *Henge*; version 0.2.0 (100) so sideloading stores treat it as an update.

### Not included
- `HV_GROUPS` (grouped memory accesses): upstream measured it no faster and it fills the JIT
  region sooner.

## Building

As upstream (see README): Xcode 27, `xcodegen`, `meson`, `rustup` with `aarch64-apple-ios`,
and a built [Husk](https://github.com/Leviidev/Husk) at `~/Documents/Coding/Husk`. Only Husk's
`build_ios.sh libffi glib libslirp` and `build_rppairing_ios.sh` are needed for Henge.
