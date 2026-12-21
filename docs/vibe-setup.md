# Developer OS guest setup, agent and limits

See [vibe.md](vibe.md) for the overview, transport, model choice, drop folder, Red Store handoff and pairing details.

## Guest setup

First boot can show macOS Setup Assistant. The app cannot edit the APFS guest disk before boot, so it reads the Mac screen (Vision text reader on the iPhone, no network) and drives Setup Assistant on its own where it can: English and Continue on the language step, United States, "Set Up Later" for the Apple Account, "Don't Transfer Any Data", "Agree" and the computer account (Andrew / andrew) with the Mac password saved in Settings. When it cannot finish a step it stops, posts the screen's numbered options in the chat and stops the boot bar. Andrew answers in the chat with a number or a word ("1", "United States", "Continue", "Back", "click Agree", "what else is on screen"); the app matches the words to the option, clicks that spot in the Mac, reads the screen again and posts the new line, with no model call and no key. Automatic clicks hold off while he answers. Unknown screens and failed steps say so plainly and list what was detected. The progress bar never sits at 97 percent: when setup is detected, or after 75 seconds of graphics with no helper, it is replaced by a short line in the chat.

After the desktop is reached, auto-bootstrap opens Terminal and runs Henge's install script, then the `vibe-install` endpoint script. That script first sets the Mac's system language to English (United States), the region to United States and the keyboard input to US (`defaults write -g AppleLanguages -array en-US`, `AppleLocale en_US`, `com.apple.HIToolbox` US layout). It then downloads the agent to `~/Library/Application Support/DeveloperOS/vibe-agent`, writes `~/Library/LaunchAgents/com.andrew.developeros.agent.plist` (Aqua, KeepAlive, Background) and starts it. It also stops the older `com.hengevibe.agent` job when present.

`VibeSession.driveAutoBootstrap()` injects keys: about 55 seconds after boot, if a Mac password is saved, Escape, password, Return; about 95 seconds, Escape, Cmd+Space, type `Terminal`, Return, wait 20 seconds, type the setup command, Return. It retries up to 6 times, 55 seconds apart, unless the heartbeat arrives first. This assumes the Mac is past Setup Assistant and at the login window or logged in. Fresh Setup Assistant is not solved blind. **Wake Mac helper** repeats the injection.

## Guest agent

`tools/vibe-agent.m` is a Foundation-only Objective-C binary for arm64 macOS 12+, ad-hoc signed at build time. It uses raw sockets for plain HTTP to 10.0.2.4 and `NSURLSession` for HTTPS.

For a network-model job it sends `model`, `messages`, tools `run_shell`, `web_search` and `finish`, `tool_choice: auto`, `temperature: 0.2` to an OpenAI-compatible Chat Completions URL (`/v1` or full `/chat/completions`). For an Apple-model job (`mode: "applePlan"`) it runs the steps made on the iPhone in order, with no API key and no network model call. `web_search` uses the job's `searchEndpoint` and `/usr/bin/curl`; nothing is hardcoded except a default endpoint when Settings is empty.

The shell tool runs `/bin/zsh -lc` in `~/Henge` (the private drop folder) with Homebrew in PATH, output in a temporary file deleted after reading, a default 180-second timeout (1 to 1800) and cancel polling. If a Mac password is in the job, the helper uses it for administrator installs and keeps the sudo timestamp fresh during long installs. Events are `status`, `command`, `output` or `result`; `result` ends the busy state. Progress lines are short and plain. Text is clipped for VoiceOver (status/result up to 3500 characters, output 2200 in chat, 12000 to the model).

## Keys, folder and VoiceOver

The model API key and optional Mac password live in the iOS keychain (service `com.andrew.developeros`, `AfterFirstUnlockThisDeviceOnly`). They are read only to build a job JSON. They are not written to chat history, shared files, or the guest. The agent sends the key only as a Bearer header to the chosen model endpoint. No key is bundled. The Free Apple model and the local model slot need no key.

The pairing file is stored in the same keychain (account `jit-pairing-file`), never in Documents, never shown and never logged. It goes only to the built-in JIT helper.

The Mac mounts a private drop folder (`Application Support/DeveloperOS/Drop`) as `~/Henge`. The app copies finished files one way from that drop folder into `Documents/Shared`, shown in Files under On My iPhone › Developer OS › Shared. Copies never go back into the drop folder, and existing files in Documents are never edited or deleted. `ProjectsView` browses `Documents/Shared` and offers Share. Developer OS does not sign IPAs; Red Store or another signing app does that. `ChatView` labels the status card, prompt field, Send, Stop and every bubble, announces key status and results, and offers **Open in Red Store** after a successful IPA build. All settings rows and buttons are labelled. The launch cover is black and the tab bar is red.

Settings has three model choices with plain words for cost, key and network. The default is the Free Apple model. The Network model keeps the OpenAI-compatible endpoint, model name and key fields. The Local model slot is marked coming later and has model file import from Files plus memory advice. The last settings row is the credits line: `Developer: Andrew · AI assistant that helped build this app: Freebuff AI`.

## Boot feedback and model fallback

While the hidden Mac boots, the Chat status card shows a progress bar with a percentage and a short stage line ("Starting the Mac", "macOS is loading", "The macOS desktop is starting", "Signing in to the Mac", "Setting up the helper inside the Mac", "The Mac is ready"). The percentage is driven by the kernel boot screen and Apple's own progress bar, the start of macOS graphics, the automatic sign-in and helper steps, and the first heartbeat; time only moves it between signals. VoiceOver hears it at 25, 50, 75 and 100 percent. The small live square above the chat shows the Mac screen (Apple boot screen, login, desktop) and is announced as one element, for example "Live Mac screen. The agent is ready on the Mac." The chat stays usable below it.

The free Apple model checks availability before each attempt, retries a temporary error up to 3 times with a new session, and reports refusals, guardrails, unsupported language and long prompts in one short sentence. If it still fails, a small built-in plan on the iPhone covers simple requests (Homebrew install, disk space, macOS version, system summary, list files, date and time, user name, current folder, greeting). Complex requests are not guessed; the short error suggests the Network model.

## Limits

- Real-device behaviour (VM boot, JIT, VoiceOver, Mac key row, Mac trackpad, Mac VoiceOver speech over the engine's virtio-snd output, keep awake with a locked phone, the web remote in iPad Safari with iPad VoiceOver, bootstrap, Homebrew, free Apple model planning, network model call, boot progress bar, live square, Red Store handoff, IPA output) has not been tested by the fork author. CI compile-checks and builds the IPA.
- Keep awake uses the `audio` background mode the app already declares and a silent looping audio player. Silent playback stops when the Mac is off or the switch is off. If iOS still pauses the app, open it again.
- The web remote listens only on the iPhone's Wi-Fi address on port 8765 and needs the PIN cookie. It does not work over cellular and is not on the open internet. Mac sound and Mac VoiceOver speech are not sent to the page; the page shows the live Mac screen, its screen text and its options as buttons instead.
- The Mac key row, typed text and Mac VoiceOver key go through the Mac's virtual keyboard device (`henge_vm_key`), so they work at setup, at the login window and on the desktop with or without the helper. The Mac trackpad uses the engine's virtual Magic Trackpad (`henge_vm_touch`) and mouse buttons. Mac audio uses the engine's virtio-snd output on the iPhone with the app's playback audio session, so it follows the iPhone volume and route; if the Mac sends no sound on a device, the chat still reads the Mac screen aloud on request.
- When Mac VoiceOver is on, automatic setup clicks pause (the chat says so in one line) because Mac VoiceOver can make OCR reading and automatic clicks harder. Screen talk in the chat still works. Only Andrew's explicit command or button turns Mac VoiceOver on or off; the agent and the automatic setup never turn it on.
- The macOS language cannot be written to the guest disk before boot (no APFS driver). Automatic setup picks English and Continue on the language screen; the helper and install script set English, US region and US keyboard on every start. If the language screen has no readable English text, the app asks Andrew in the chat.
- The Free Apple model needs iOS 26 or later, Apple Intelligence on, a supported iPhone and a supported language. It plans small jobs and falls back to built-in plans only for simple requests; long tool loops need the Network model.
- The guest agent also sets the English language, US region and US keyboard input on every start. A language change needs a log out and back in, or a restart, to show.
- After login, screen talk in the chat sends a special `mode: "ax"` job to the guest agent. The agent reads the focused application's accessibility tree (ApplicationServices) and posts an `elements` event with label, role, value, selected, checked and frame; it reads only, and it never turns on VoiceOver or changes settings. If macOS has not allowed Accessibility for the helper, the event says `not_trusted` and the app falls back to the Vision text reader; if that finds nothing, the chat says so plainly and lists what was detected.
- The agent must not turn on VoiceOver, Zoom or other accessibility features unless Andrew asks in that request, and must not change the Mac's language, region or keyboard input. Short direct commands (turn on or disable VoiceOver, turn off screen saver, turn off notification prompts) are planned on the iPhone with no model call.
- A local llama.cpp style model is coming later. Only the slot, file import and memory advice exist now. A small quantized model from 1.5B to 8B parameters fits; keep 4 to 8 GB free. Do not download giant models.
- One running Mac per launch, as in Henge.
- Legacy Henge screens still compile but are not reachable.

GPL-2.0-or-later. Henge is by Leviidev. Developer OS: https://github.com/s727276/DeveloperOS.
Developer: Andrew · AI assistant that helped build this app: Freebuff AI.
