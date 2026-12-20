# Developer OS

**A real macOS environment for AI agents for vibe coding.**

Developer OS is a VoiceOver-first "vibe coding" app for iPhone, forked from [Henge](https://github.com/Leviidev/Henge) by Leviidev under GPL-2.0-or-later. This fork keeps the full git history, the GPL license and credit to Leviidev.

You type or dictate a prompt. An agent running inside a hidden macOS virtual Mac does the work: it runs shell commands, installs tools, writes code and builds things. A small live square above the chat shows the Mac screen while the agent sets up and uses the Mac. Finished files and unsigned IPA files appear in the shared folder, visible in the app's Projects tab and in the iOS Files app under **On My iPhone › Developer OS › Shared**.

Henge's emulator engine, JIT setup (StikDebug, StikJIT, built-in helper and the other Henge methods) and macOS install flow are kept. Developer OS replaces the user-facing screens with a chat, a file browser and voice-friendly settings.

## What is in version 1.1.3

- **Chat tab** — VoiceOver-labelled prompt box, Send and Stop buttons, short plain progress messages spoken as they arrive, quick-start prompts, and an **Open in Red Store** action after a successful IPA build.
- **Live Mac square and full-screen view** — a small square view above the chat shows the Mac screen live, including the Apple logo and boot screen, the macOS login and desktop, and the agent setting up the Mac. It has its own VoiceOver label and keeps the chat usable below it. Tap or double-tap the square to open a full-screen live view of the Mac screen that keeps updating. Close it with the Close button, a swipe down, or the VoiceOver escape gesture (two-finger scrub). VoiceOver hears "Full screen Mac screen. Close button." The square gets the live screen back when the full-screen view closes.
- **Boot progress bar** — while the hidden Mac boots, the status card shows a bar, a percentage and a short stage line. The percentage comes from real boot signals: the kernel boot screen and its own progress bar, the start of macOS graphics, the automatic sign-in and helper steps, and the first helper heartbeat. Time only moves the bar between those signals. VoiceOver hears the progress at 25, 50, 75 and 100 percent.
- **Projects tab** — browses `Documents/Shared` (shown in Files under On My iPhone › Developer OS › Shared), with Share buttons for files and a button that opens the Files app.
- **Settings tab** — model choice, web search endpoint, optional Mac login password (keychain only), JIT setup and pairing file import, macOS installer, and About. The last line is the credits line: `Developer: Andrew · AI assistant that helped build this app: Freebuff AI`.
- **Model choice** — one active pick from three options:
  - **Free Apple model (default, no key)** — Apple's on-device Foundation Models framework on iOS 26 or later. It runs on the iPhone, plans the work and writes small code edits, then the hidden Mac runs the plan. No key and no network for the model. It checks availability before every try, retries a temporary error with a fresh session, handles the iOS 26 `GenerationError` and the iOS 27 `LanguageModelError`, `SystemLanguageModel.Error` and `LanguageModelSession.Error` types, and speaks a short plain reason if the model is unavailable or refuses. Settings shows a short Apple model status line (Available and ready, Apple Intelligence is off, Device not supported, Language not supported, Model is downloading or not ready, Needs iOS 26 or later) and a plain diagnostic line with the device, iOS version, framework presence, Apple Intelligence state, language support, locale, model languages and the exact last error for Andrew to read aloud. A **Check the Apple model again** button refreshes it. For simple requests (macOS version, disk space, list files, date, homebrew install and a few more), a small built-in plan on the iPhone runs when the model still cannot answer.
  - **Network model** — the existing OpenAI-compatible endpoint, model name and API key (key in the keychain). Needs an internet connection and costs what your provider charges. The agent calls it from inside the Mac.
  - **Local model (coming later)** — the slot, model file import from Files and memory advice are ready. This version does not load a local model. A small quantized model from 1.5B to 8B parameters fits; a 4-bit file is about 1 to 5 GB. Keep 4 to 8 GB free. Do not download huge models.
- **Web search for the agent** — the guest agent has a small `web_search` command. It uses a configurable search endpoint in Settings (default DuckDuckGo Lite, `{query}` placeholder, no hardcoded key). The agent is told to research before writing code when a request needs facts, and it can still fetch pages with `curl`.
- **Pairing file import** — import an existing pairing file with the Files picker (in Settings or JIT setup). It is stored in the app's protected keychain storage, never in Documents, never shown and never logged. The built-in JIT helper uses it instead of making a new pairing. If the saved pairing fails, the app speaks a clear error and falls back to Henge's normal StikJIT path (StikDebug).
- **Write-only drop folder** — the Mac never mounts `Documents/Shared`. It mounts a private drop folder in Application Support, seen as `~/Henge`. The app copies finished files one way from the drop folder into `Documents/Shared` (Files). Copies never go back into the drop folder, so the agent can never edit or delete files already in your Documents. If a name already exists with different contents, the new copy gets a new name such as `Project 2.zip`.
- **Red Store handoff** — after a successful IPA build, the Chat tab offers **Open in Red Store**. If Red Store is installed, the system open-in menu hands the unsigned IPA to it. If Red Store is missing, the app says so plainly. Developer OS never touches your Apple ID, password, certificate or signing; all of that stays in Red Store.
- **macOS picker** — Henge's picker is kept. Under each version one line says how much space it needs and which Xcode it can run. macOS 26.4 or later is the floor for Xcode 27. The picker notes that this iPhone has about 196 GB free.
- **Hidden Mac** — there is no trackpad or keyboard input. The small live square above the chat and the full-screen live view both connect to the Mac's display layer. The app starts the Mac when JIT is active and a Mac is installed.
- **Guest agent** — `tools/vibe-agent.m`, a small Objective-C program installed as LaunchAgent `com.andrew.developeros.agent`. It polls the phone's share server at `10.0.2.4` for jobs and posts short progress events. Its prompt says it may prepare the hidden Mac for the task, but must not change app settings or phone settings, and must never overwrite the model choice, API key, search endpoint, pairing file, Mac password, drop folder choice or any other saved option. It also says never to turn on VoiceOver, Zoom or other accessibility features inside the Mac unless Andrew asks in that same request; they can stop the Mac from being set up. The free Apple model's plan instructions say the same.
- **Direct commands for the Mac** — short typed commands such as "disable VoiceOver", "turn off screen saver" and "turn off notification prompts" are handled on the iPhone with any model choice and need no key. They run against the hidden Mac and end with one short spoken confirmation, such as "VoiceOver is off in the Mac."
- **English Mac** — when the app sets up the hidden Mac (`vibe-install`) and each time the guest agent starts, it sets the system language to English (United States), the region to United States and the keyboard input to US. Log out and back in, or restart the Mac, for a language change to show.
- **No signing server** — Developer OS produces unsigned output only.

## Install and first run

1. Download `DeveloperOS-1.1.3-unsigned.ipa` from [Releases](https://github.com/s727276/DeveloperOS/releases). It is unsigned (ad-hoc signed inside out, no fake signatures) and has no signing service. Sign it with your own free Apple ID using Red Store, SideStore, AltStore, Impactor or a similar sideloader.
2. Developer OS has its own bundle identifier, `com.andrew.developeros`. The home screen name is **Developer OS**. It is a new app next to Henge.
3. Open the app. If JIT is off, turn it on from the status card or Settings. Developer OS uses Henge's JIT setup path. To reuse an existing pairing file, import it in Settings › JIT or in JIT setup.
4. If you do not already have a Mac, install macOS from Settings. The installer and the engine are Henge's. The picker shows the space each version needs and the Xcode it can run.
5. For an already set-up Mac that stops at the login window, save the Mac login password in Settings so the helper can sign in and install itself. If the Mac is already logged in on its desktop, the app opens Terminal through Spotlight and installs the helper automatically.
6. In Settings › Model choice, keep the default **Free Apple model**, or pick **Network model** and enter an OpenAI-compatible endpoint, model name and API key. The key is stored in the iPhone keychain, not in a file or chat history. It is sent only to the Mac helper inside the job while a task runs.
7. Go back to Chat, send a prompt, and wait for short spoken updates. Ask for an unsigned IPA or a project and look in the Projects tab or Files. When an IPA is built, tap **Open in Red Store** to hand it to Red Store for signing and installation.

## Known limits

- **Fresh macOS Setup Assistant is not usable blind in this version.** Henge's screen is hidden and the auto-bootstrap assumes a Mac that is already set up, or at least past Setup Assistant. Completing Apple's first-run Setup Assistant without sight is still not solved.
- **The helper install is automatic but not guaranteed.** It uses keyboard injection: optional saved password at the login window once, then Spotlight, Terminal and the setup command. If it misses, tap **Wake Mac helper** in the app. The keyboard layout of the Mac should be U.S.
- **Free Apple model limits.** It needs iOS 26 or later, a supported iPhone with Apple Intelligence on, and a supported language. It handles planning and small code edits. It retries a temporary failure and falls back to a built-in plan only for simple requests. For longer multi-step tool loops, use the Network model. If it cannot run, it speaks why in one short sentence.
- **Local model is coming later.** Only the slot, file import and memory advice exist in this version. It does not load a model.
- **Network model needs a connection.** It calls the endpoint from inside the Mac over HTTPS (or plain HTTP for a local endpoint).
- **No signing.** The app does not sign IPAs and has no signing server. Red Store or another signing app does that with your own Apple ID.
- **Not yet tested on real hardware by the fork author.** The code is compile-checked and built in GitHub Actions; real VM boot, JIT, VoiceOver behaviour, the free Apple model, Red Store handoff and a full agent run need a device test.
- The iPad, external display and mouse/trackpad parts of Henge are not part of the Developer OS screens and are hidden in this fork.

## Build

The unsigned IPA is built by the **Build Developer OS IPA** GitHub Actions workflow (`.github/workflows/build-vibe.yml`) on an `xcode-27` runner. It follows Henge's build (Husk libraries, `fetch_deps.sh`, restore stack, engine, helper, `package_ipa.sh`) and compiles `tools/vibe-agent.m` with the macOS SDK. You can run it by hand with **Run workflow**. Run **Developer OS Preflight** for a quick compile and Swift typecheck without building the engine.

## Credits and licence

- Henge, the emulator engine, JIT setup, macOS installer and share server: [Leviidev/Henge](https://github.com/Leviidev/Henge), GPL-2.0-or-later.
- Husk libraries and on-device pairing: Leviidev/Husk.
- Developer OS changes: Andrew (`s727276`), GPL-2.0-or-later. See [LICENSE](LICENSE). The fork's source is public at <https://github.com/s727276/DeveloperOS>.
- Developer: Andrew · AI assistant that helped build this app: Freebuff AI.

Developer OS does not attack Apple servers or other people's devices. It downloads Apple's public restore images the same way Henge does.
