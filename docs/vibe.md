# Developer OS agent and hidden Mac

Version 1.1.5 design, for maintainers. Guest setup, the agent, model choice, key storage and limits are in [vibe-setup.md](vibe-setup.md).

## Overview

Developer OS (app name **Developer OS**, subtitle **A real macOS environment for AI agents for vibe coding**) is a fork of Henge by Leviidev, under GPL-2.0-or-later. The app (`ChatView`, `VibeSession`) leaves one job for a helper in the macOS VM. `tools/vibe-agent.m` polls for the job through the app's share server, runs shell commands in `~/Henge`, and posts short events back. There is no trackpad or keyboard input. A small square live view above the chat (`BootDisplay` with its own `DisplayRouter`) shows the boot screen, login and desktop while the agent works. Tap the square to open `FullScreenMacView`, a full-screen live view with its own `DisplayRouter` and `BootDisplay`. A Close button, a swipe down and the VoiceOver escape gesture close it. On dismiss, `ChatView` calls `previewDisplay.refresh()` so the square gets the display layer back. Henge's engine, JIT setup, installer and iOS wrappers are kept.

The bundle identifier is `com.andrew.developeros`. The Xcode project, scheme and app target are named `DeveloperOS`; the helper target is `DeveloperOSJITHelper`. The product name is `DeveloperOS`, and the display name is **Developer OS**.

## Transport

Henge's HTTP/WebDAV server (`host/share.c`) maps guest traffic to `10.0.2.4:80` on a Unix socket in the app's temporary folder. No TCP port is open. Added endpoints under `/.henge/`:

- `POST vibe/event`: guest event, kept in a 256-slot ring with a sequence number.
- `POST vibe/heartbeat`: guest is alive (every 5 seconds).
- `GET vibe/job`: the one waiting job (`200` JSON) or `204`.
- `GET vibe/cancel?id=...`: `200` if that job is cancelled, `204` if not.
- `GET vibe/health`: debug JSON with agent flag and seconds since last heartbeat.
- `GET vibe-agent`: gzipped guest binary.
- `GET vibe-install`: script that installs the guest LaunchAgent.
- Henge's `install` still runs first.

iOS calls the C API in `host/share.h` in-process: `hv_vibe_put_job` (0 queued, -2 busy, -1 bad), `hv_vibe_take_events` (NDJSON), `hv_vibe_cancel`, `hv_vibe_agent_ago`, `hv_vibe_reset`, `hv_vibe_free`. The code is in `host/vibe_transport.inc` and `host/vibe_routes.inc`, included by `host/share.c`.

A job has `id`, `prompt`, `sudoPassword`, `searchEndpoint`, `workspace` (`Henge`) and `maxSteps` (28). A network-model job also has `endpoint`, `model` and `apiKey`. A free-Apple-model job has `mode: "applePlan"`, `summary` and `plan` (steps with `purpose` and `command`); it has no key. The guest polls `/job` every 0.7 seconds. iOS treats the agent as ready when the VM runs and a heartbeat arrived in the last 45 seconds. There is no long-poll.

## Model choice

`VibeModelSource` in `VibeSupport.swift` has one active pick, stored under `vibe.modelSource`:

1. `apple` (default): `AppleModelPlanner` in `VibeModels.swift` uses Apple's `FoundationModels` framework on iOS 26 or later (`SystemLanguageModel.default`). It checks `availability` and `supportsLocale(Locale.current)` before planning and before every retry. It creates a fresh `LanguageModelSession` with short neutral instructions, prewarms it and asks for one JSON plan with at most 6 short shell steps. It handles `LanguageModelError`, `SystemLanguageModel.Error` and `LanguageModelSession.Error` on iOS 27 (Xcode 27 SDK) and `LanguageModelSession.GenerationError` on iOS 26. A transient failure (`rateLimited`, `timeout`, `concurrentRequests`, unknown) is retried up to 3 times with a short wait; `assetsUnavailable` and `SystemLanguageModel.Error` retry and then say the model is still getting ready. A refusal, guardrail hit, unsupported language or oversized prompt gives a short plain sentence that suggests the Network model. JSON is read tolerantly (code fences, extra text, missing `purpose`).
   Settings shows a short status line (`statusLine`) and a diagnostic line (`diagnosticLine`): device and iOS version, framework presence, Apple Intelligence state, language support, locale, model languages and the exact last error. The last try is saved under `vibe.appleModelLastTry`. A **Check the Apple model again** button refreshes the lines.
   `AppleModelPlanner.directPlan` runs before any model call in `VibeSession.send`. It handles short direct commands: disable VoiceOver (`defaults write com.apple.universalaccess voiceOverTouchEnabled -bool false`, `voiceOverOnOffKey false`, `killall VoiceOver`), turn off the screen saver (`idleTime 0`, `killall ScreenSaverEngine`), turn off notification prompts (Do Not Disturb defaults and Software Update automatic checks off), and turn off automatic update checks. The plan runs in `applePlan` mode with no key and confirms in one short line.
   If the model still fails, `localPlan(prompt:)` builds a small plan on the iPhone for simple requests only: install Homebrew, disk space, macOS version, system summary, list files, date and time, user name, current folder and a greeting. Other requests show the short error and are not guessed. The guest runs the steps in `~/Henge` and posts short status lines. No key and no network are used for the model.
2. `network`: the existing OpenAI-compatible endpoint, model name and key. The guest runs the Chat Completions tool loop with `run_shell`, `web_search` and `finish`.
3. `local`: `VibeLocalModelStore` in `VibeModels.swift` keeps the slot ready. It can import a model file from Files into Application Support and shows memory advice. This version does not load it; a message says it is coming later. A small 1.5B to 8B quantized model fits (about 1 to 5 GB for a 4-bit file); keep 4 to 8 GB free.

## Boot progress and live view

`VibeSession` publishes `bootProgress` (0...1) and `bootStageText` while the hidden Mac boots. `VibeBootProgress` in `VibeBootProgress.swift` reads real signals from the engine: `henge_vm_boot_display` (the kernel boot framebuffer, which holds Apple's own progress bar; `measureBar` finds the long centred bar and measures its filled part), `henge_vm_snapshot` (macOS graphics started), `henge_vm_blocks`/`henge_vm_guest_el0` (guest kernel runs), and the automatic sign-in and helper milestones in `driveAutoBootstrap`. The stages map to: start 4-9%, guest kernel 10%, boot screen 18% plus up to 42% from Apple's bar (time fallback 18-52% over 90 seconds), graphics 68-76%, sign-in 78%, helper 88-97%, first heartbeat 100%. The value never goes down. The bar shows at 100% for 2 seconds, then hides. VoiceOver announcements are sent at 25, 50, 75 and 100 percent only.

`ChatView` shows the bar, percentage and stage line in the status card with a combined VoiceOver label and value. The live square above the chat uses `BootDisplay(display: previewDisplay, role: .device)` at 96 points, clipped to a rounded square, with its own accessibility label (for example "Live Mac screen. The Mac is starting, 50 percent.") and a short caption. It is hidden from VoiceOver as a raw view so the combined label is read once.

## Setup Assistant: automatic first-boot setup and Setup help

This engine has no APFS driver, so the app cannot create the admin user or set `.AppleSetupDone` on the guest disk before boot (the restore is done by `idevicerestore` in `host/install.c`). Instead `VibeSession` handles Setup Assistant on the first boot without any pointer input:

- `VibeSetup` (`ios/Henge/Vibe/VibeSetup.swift`) captures the Mac screen with `MacPreview.capture` (`henge_vm_snapshot`) and reads its text on the iPhone with Vision (`VNRecognizeTextRequest`, `en-US`, on-device, no network, no key). It classifies the screen (`hello`, `language`, `country`, `network`, `transfer`, `appleAccount`, `terms`, `account`, `privacy`, `location`, `timezone`, `siri`, `screenTime`, `analytics`, `appearance`, `ready`), finds buttons and list choices with their screen points, and builds the spoken line: `Step N of 8. <title>. 1, <choice>. 2, <choice>.`
- `VibeSession.setupTick` runs every 2 s while the Mac runs before the helper answers. `refreshSetup` stops the boot bar and the percentage the moment a setup screen is read, sets the note "The Mac is at setup and needs a step from you. Open Setup help on the Chat tab.", and speaks "The Mac is at setup. I will try the setup steps for you. Setup help is on the Chat tab." on first sight, then the new step's spoken line on each change. A time fallback in `updateBootProgress` does the same if macOS graphics are up for 75 s with no sign-in or helper, so it never sits at 97 percent with no words.
- `autoSetup` taps safe choices by their screen points (`VibeSetup.click`: pointer steps through `henge_vm_pointer`/`henge_vm_mouse_move`, then `henge_vm_mouse_button`): United States on the country step, "Set Up Later"/"Skip" for the Apple Account, "Don't Transfer Any Data"/"Set Up as New", "Agree", Continue on neutral screens and "Get Started" at the end. On the account step `fillSetupAccount` clicks the Full Name, Account Name, Password and Verify fields and types "Andrew", "andrew" and the Mac password saved in Settings (`Keys.typeSlowly`). If a step is unclear, the country is not United States, or no Mac password is saved, it stops and speaks the needs-you line. `driveAutoBootstrap` does not type a login password or open Terminal while a setup screen is active.
- Manual actions pause the auto driver for 25 s: `setupChoose(item)` clicks the numbered choice, `setupNext()` presses Return and falls back to clicking the main button if the screen did not change, `setupBack()` clicks the detected Back button, `setupReadAgain()` reads and speaks the step again.
- `ChatView` has a **Setup help** button in the status card that opens `SetupHelpSheet`, and shows `SetupHelpPanel` above the chat while setup is active. The panel shows the spoken line, one numbered button per choice, Next, Back and Read the Mac screen again, each with a plain VoiceOver label.

## Write-only drop folder

The Mac never mounts `Documents/Shared`. `Sharing.prepare()` in `Sharing.swift` mounts the private drop folder at `Application Support/DeveloperOS/Drop` as `~/Henge`. `Sharing.syncDropToShared()` copies files one way from the drop folder into `Documents/Shared` (the Files-visible folder). Copies never go from Documents back into the drop folder. The sync never deletes or overwrites files already in Documents: if a name exists with different contents, the new copy gets a unique name such as `Project 2.zip`. Hidden names and symlinks are skipped. This is the enforced rule: the agent can save finished files out, and can never edit or delete files already in Andrew's Documents.

## Red Store handoff

`VibeRedStore` in `VibeRedStore.swift` checks `canOpenURL` for Red Store URL schemes (`redstore`, `red-store`, `scarlet`, listed in `LSApplicationQueriesSchemes`). After a successful IPA build, the Chat tab shows **Open in Red Store** for the newest IPA in `Documents/Shared`. If Red Store is installed, the app presents the system open-in menu for the IPA. If it is missing, the app says so plainly. Developer OS never asks for or touches an Apple ID, password, certificate or signing; all of that stays in Red Store.

## Web search and pairing

The guest agent's system prompt (`systemPrompt()` in `tools/vibe-agent.m`) lets it prepare the hidden Mac for a task, such as installing tools or creating files, but forbids changing app settings or phone settings and forbids overwriting the model choice, API key, search endpoint, pairing file, Mac password, drop folder choice, shared folder rule or any other saved option. It also forbids turning on VoiceOver, Zoom or other accessibility features inside the Mac unless the user asks in that same request; they can stop the Mac from being set up. It forbids changing the Mac's language, region or keyboard input. The automatic setup driver never turns on VoiceOver or other accessibility features either. The free Apple model's instructions in `AppleModelPlanner` carry the same rule. The agent runs inside the Mac and cannot reach the iPhone's app storage; this rule is a second guard.

The guest agent and the `vibe-install` script set the Mac to English: `defaults write -g AppleLanguages -array en-US`, `AppleLocale en_US`, `com.apple.HIToolbox` current, enabled and selected keyboard input to the US layout. The agent runs this on every start (`applyEnglishDefaults`); the install script runs it during setup. A language change needs a log out and back in, or a restart, to show.

The guest agent has a `web_search` tool. The endpoint is set in Settings (`vibe.searchEndpoint`, default `https://lite.duckduckgo.com/lite/?q={query}`, no hardcoded key). The agent substitutes the query for `{query}` (or adds `q=`), fetches the page with `/usr/bin/curl` directly, strips HTML tags and sends the text to the model. The system prompt tells the agent to research before writing code when a request needs facts, current library versions, API details or documentation.

A pairing file imported with the Files picker is stored in the app's keychain (`VibeKeychain`, account `jit-pairing-file`, `AfterFirstUnlockThisDeviceOnly`), not in Documents. Old copies in `Documents/StikJIT` are migrated once and removed. The contents are never displayed or logged; the data goes only to the built-in JIT helper process. If an imported pairing fails, `JITCoordinator.fallbackFromImportedPairing` speaks a clear error and falls back to Henge's normal StikJIT path (StikDebug) or opens JIT setup with a plain message.

## Mac touch

`MacTouchPanel` in `ChatView` is shown above the chat while `VibeSession.macTouchActive` is true. It has no trackpad or pointer: `TouchRow` is one accessibility element per item, with a plain label, role, selected or checked state and a default action (double-tap). `VibeTouch.TouchElement.accessibilityLabel` builds "Continue, button", "United States, selected", "Install, button"; actionable rows get `.isButton`; text rows read as plain text. `Start Mac touch` and `Stop Mac touch` sit in the status card and the Setup help sheet. Starting stops the automatic setup driver and says so: "Mac touch is on. Automatic setup clicks are stopped. Swipe right for the next item, then double-tap to choose it." Stopping says: "Mac touch is off. Automatic setup clicks will continue." when the Mac is at setup.

Two sources feed the list. Before login, or when the tree is unavailable, `VibeSetup.readScreen` (Vision text reader) builds `readingOrder` elements from the screen text and buttons, with the source line "Reading the Mac as text. Setup is running." or "Reading the Mac as text." When the helper runs, `VibeSession.requestAXTree` sends an `ax` job (`mode: "ax"`) to `vibe-agent.m`; the agent checks `AXIsProcessTrusted()`, reads the focused application's windows through the ApplicationServices accessibility API, and posts an `elements` event with label, role, value, selected, checked and frame in screen points. `VibeTouch.parseAX` scales points to guest display pixels. The source line is "Reading the Mac elements."; if Accessibility is not allowed for the helper it is "Reading the Mac as text. Accessibility is off in the Mac." and the Vision reader is used.

`macTouchTap` sends one click at the element's own point via `VibeSetup.click(point:)` (silent pointer steps and one mouse down and up), waits about a second, then `refreshMacTouch` re-reads and announces the new line. `MacTouchPanel` moves VoiceOver focus to the first item after each new read. `touchTask` refreshes every 2.5 s while the mode is open. `macTouchNext` presses Return, `macTouchBack` clicks a Back button from the list or setup reader, and `macTouchReadAgain` re-reads aloud.

## macOS picker

`InstallView` keeps Henge's picker. Each version row adds one line with the space it needs (`Installer.spaceNeeded`) and the Xcode it can run: Ventura 13.6 runs Xcode 15; Sonoma 14.6.1 runs Xcode 15 and 16 up to 16.2; Sequoia 15.6.1 runs Xcode 26 up to 26.3; Tahoe 26.6.2 runs Xcode 26 and 27; macOS 27.2 runs Xcode 27. The rows state that macOS 26.4 or later is the floor for Xcode 27. The picker notes that this iPhone has about 196 GB free.
