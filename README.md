# HengeVibe

A VoiceOver-first "vibe coding" app for iPhone, forked from [Henge](https://github.com/Leviidev/Henge) by Leviidev under GPL-2.0-or-later.

You type or dictate a prompt. An agent running inside a hidden macOS virtual Mac does the work: it runs shell commands, installs tools, writes code and builds things. You never see or touch the Mac desktop. Results and unsigned IPA files appear in the shared folder, visible in the app's Projects tab and in the iOS Files app under **On My iPhone › HengeVibe › Shared**.

Henge's emulator engine, JIT setup (StikDebug, StikJIT, built-in helper and the other Henge methods) and macOS install flow are kept. HengeVibe only replaces the user-facing screens with a chat, a file browser and voice-friendly settings.

## What is in version 1

- **Chat tab** — VoiceOver-labelled prompt box, Send and Stop buttons, short plain progress messages spoken as they arrive, quick-start prompts.
- **Projects tab** — browses `Documents/Shared` (the same folder macOS mounts as `~/Henge`), with Share buttons for files and a button that opens the Files app.
- **Settings tab** — model endpoint URL, model name and API key (keychain only), optional Mac login password (keychain only), JIT setup, macOS installer, and About.
- **Hidden Mac** — no display layer is attached to the engine, so the Mac draws into its own frame buffer only. The app starts it when JIT is active and a Mac is installed.
- **Guest agent** — `tools/vibe-agent.m`, a small Objective-C program installed as LaunchAgent `com.hengevibe.agent`. It calls an OpenAI-compatible Chat Completions endpoint over the internet from inside the Mac and runs `run_shell` and `finish` tools.
- **Transport** — the phone's existing in-process WebDAV/share server (`host/share.c`, reachable by the guest at `http://10.0.2.4/.henge/...`) now also carries a polling job queue and an event ring. No TCP port is open. See [docs/vibe.md](docs/vibe.md).

## Install and first run

1. Download `HengeVibe-1.0.0-unsigned.ipa` from [Releases](https://github.com/s727276/HengeVibe/releases). It is unsigned (ad-hoc signed inside out, no fake signatures) and has no signing service. Sign it with your own free Apple ID using Red Store, SideStore, AltStore, Impactor or a similar sideloader.
2. HengeVibe keeps Henge's bundle identifier `com.henge.app` on purpose. Installed over Henge, it keeps an already set-up Mac and its disk. The home screen name is **HengeVibe**.
3. Open the app. If JIT is off, turn it on from the status card or Settings. HengeVibe uses Henge's JIT setup path.
4. If you do not already have a Mac, install macOS from Settings. The installer and the engine are Henge's.
5. For an already set-up Mac that stops at the login window, save the Mac login password in Settings so the helper can sign in and install itself. If the Mac is already logged in on its desktop, the app opens Terminal through Spotlight and installs the helper automatically.
6. In Settings, enter an OpenAI-compatible endpoint, model name and API key. The key is stored in the iPhone keychain, not in a file or chat history. It is sent only to the Mac helper inside the job while a task runs.
7. Go back to Chat, send a prompt, and wait for short spoken updates. Ask for an unsigned IPA or a project and look in the Projects tab or Files.

## Known limits in version 1

- **Fresh macOS Setup Assistant is not usable blind in this version.** Henge's screen is hidden and the auto-bootstrap assumes a Mac that is already set up, or at least past Setup Assistant. A Mac set up earlier in Henge and kept by installing over Henge works best. Completing Apple's first-run Setup Assistant without sight is not solved here.
- **The helper install is automatic but not guaranteed.** It uses keyboard injection: optional saved password at the login window once, then Spotlight, Terminal and `curl` commands. If it misses, tap **Wake Mac helper** in the app. The keyboard layout of the Mac should be U.S.
- **Model calls need a network connection.** A fully on-device language model is not practical in version 1 because the Mac VM already takes 4–8 GB of the phone's 12 GB. The model is called over HTTPS (or plain HTTP for a local endpoint) from inside the Mac.
- **No signing.** The app does not sign IPAs and has no signing server. The agent is told to produce unsigned output. Signing happens on your side.
- **Not yet tested on real hardware by the fork author.** The code was compile-checked and built in GitHub Actions; real VM boot, JIT, VoiceOver behaviour and a full agent run need a device test.
- The iPad, external display and mouse/trackpad parts of Henge are not part of the Vibe screens and are hidden in this fork.

## Build

The unsigned IPA is built by the **Build HengeVibe IPA** GitHub Actions workflow (`.github/workflows/build-vibe.yml`) on an `xcode-27` runner. It follows Henge's build (Husk libraries, `fetch_deps.sh`, restore stack, engine, helper, `package_ipa.sh`) and compiles `tools/vibe-agent.m` with the macOS SDK. You can run it by hand with **Run workflow**. Run **HengeVibe Preflight** for a quick compile and Swift typecheck without building the engine.

## Credits and licence

- Henge, the emulator engine, JIT setup, macOS installer and share server: [Leviidev/Henge](https://github.com/Leviidev/Henge), GPL-2.0-or-later.
- Husk libraries and on-device pairing: Leviidev/Husk.
- HengeVibe changes: Andrew (`s727276`), GPL-2.0-or-later. See [LICENSE](LICENSE). The fork's source is public at <https://github.com/s727276/HengeVibe>.

HengeVibe does not attack Apple servers or other people's devices. It downloads Apple's public restore images the same way Henge does.
