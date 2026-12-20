# HengeVibe guest setup, agent and limits

See [vibe.md](vibe.md) for the overview and transport.

## Guest setup

Auto-bootstrap opens Terminal and runs Henge's install script, then the `vibe-install` endpoint script. That script downloads the agent to `~/Library/Application Support/Henge/vibe-agent`, writes `~/Library/LaunchAgents/com.hengevibe.agent.plist` (Aqua, KeepAlive, Background) and starts it.

`VibeSession.driveAutoBootstrap()` injects keys: about 55 seconds after boot, if a Mac password is saved, Escape, password, Return; about 95 seconds, Escape, Cmd+Space, type `Terminal`, Return, wait 20 seconds, type the setup command, Return. It retries up to 6 times, 55 seconds apart, unless the heartbeat arrives first. This assumes the Mac is past Setup Assistant and at the login window or logged in. Fresh Setup Assistant is not solved blind. **Wake Mac helper** repeats the injection.

## Guest agent

`tools/vibe-agent.m` is a Foundation-only Objective-C binary for arm64 macOS 12+, ad-hoc signed at build time. It uses raw sockets for plain HTTP to 10.0.2.4 and `NSURLSession` for HTTPS. It sends `model`, `messages`, tools `run_shell` and `finish`, `tool_choice: auto`, `temperature: 0.2` to an OpenAI-compatible Chat Completions URL (`/v1` or full `/chat/completions`).

The shell tool runs `/bin/zsh -lc` in `~/Henge` with Homebrew in PATH, output in a temporary file deleted after reading, a default 180-second timeout (1 to 1800) and cancel polling. If a Mac password is in the job, the helper uses it for administrator installs and keeps the sudo timestamp fresh during long installs. Events are `status`, `command`, `output` or `result`; `result` ends the busy state. Text is clipped for VoiceOver (status/result up to 3500 characters, output 2200 in chat, 12000 to the model).

## Keys, folder and VoiceOver

The API key and optional Mac password live in the iOS keychain (service `com.henge.app.hengevibe`, `AfterFirstUnlockThisDeviceOnly`). They are read only to build a job JSON. They are not written to chat history, shared files, or the guest. The agent sends the key only as a Bearer header to the chosen model endpoint. No key is bundled.

`Documents/Shared` is mounted at `~/Henge` and shown in Files under On My iPhone, HengeVibe, Shared. `ProjectsView` browses it and offers Share. HengeVibe does not sign IPAs. `ChatView` labels the status card, prompt field, Send, Stop and every bubble, and announces key status and results. All settings rows and buttons are labelled. The launch cover is black and the tab bar is red.

## Limits

- Real-device behaviour (VM boot, JIT, VoiceOver, bootstrap, Homebrew, model call, IPA output) has not been tested by the fork author. CI compile-checks and builds the IPA.
- Fresh Setup Assistant is not solved blind.
- A fully on-device model is not practical in version 1; network calls are by design.
- One running Mac per launch, as in Henge.
- Legacy Henge screens still compile but are not reachable.

GPL-2.0-or-later. Henge is by Leviidev. HengeVibe: https://github.com/s727276/HengeVibe.
