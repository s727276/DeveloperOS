# Developer OS agent and hidden Mac

Version 1.1 design, for maintainers. Guest setup, the agent, model choice, key storage and limits are in [vibe-setup.md](vibe-setup.md).

## Overview

Developer OS (app name **Developer OS**, subtitle **A real macOS environment for AI agents for vibe coding**) is a fork of Henge by Leviidev, under GPL-2.0-or-later. The app (`ChatView`, `VibeSession`) leaves one job for a helper in the macOS VM. `tools/vibe-agent.m` polls for the job through the app's share server, runs shell commands in `~/Henge`, and posts short events back. The Mac desktop is never shown: Developer OS never calls `henge_vm_set_display_layer`. Henge's engine, JIT setup, installer and iOS wrappers are kept.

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

1. `apple` (default): `AppleModelPlanner` in `VibeModels.swift` uses Apple's `FoundationModels` framework on iOS 26 or later (`SystemLanguageModel.default`). It checks `availability` and `supportsLocale(Locale.current)` before planning. It asks the model for one JSON plan with at most 6 short shell steps and sends that plan to the guest. The guest runs the steps in `~/Henge` and posts short status lines. No key and no network are used for the model. If the device, Apple Intelligence or the language is not supported, the app speaks a plain message and suggests the Network model.
2. `network`: the existing OpenAI-compatible endpoint, model name and key. The guest runs the Chat Completions tool loop with `run_shell`, `web_search` and `finish`.
3. `local`: `VibeLocalModelStore` in `VibeModels.swift` keeps the slot ready. It can import a model file from Files into Application Support and shows memory advice. This version does not load it; a message says it is coming later. A small 1.5B to 8B quantized model fits (about 1 to 5 GB for a 4-bit file); keep 4 to 8 GB free.

## Write-only drop folder

The Mac never mounts `Documents/Shared`. `Sharing.prepare()` in `Sharing.swift` mounts the private drop folder at `Application Support/DeveloperOS/Drop` as `~/Henge`. `Sharing.syncDropToShared()` copies files one way from the drop folder into `Documents/Shared` (the Files-visible folder). Copies never go from Documents back into the drop folder. The sync never deletes or overwrites files already in Documents: if a name exists with different contents, the new copy gets a unique name such as `Project 2.zip`. Hidden names and symlinks are skipped. This is the enforced rule: the agent can save finished files out, and can never edit or delete files already in Andrew's Documents.

## Red Store handoff

`VibeRedStore` in `VibeRedStore.swift` checks `canOpenURL` for Red Store URL schemes (`redstore`, `red-store`, `scarlet`, listed in `LSApplicationQueriesSchemes`). After a successful IPA build, the Chat tab shows **Open in Red Store** for the newest IPA in `Documents/Shared`. If Red Store is installed, the app presents the system open-in menu for the IPA. If it is missing, the app says so plainly. Developer OS never asks for or touches an Apple ID, password, certificate or signing; all of that stays in Red Store.

## Web search and pairing

The guest agent has a `web_search` tool. The endpoint is set in Settings (`vibe.searchEndpoint`, default `https://lite.duckduckgo.com/lite/?q={query}`, no hardcoded key). The agent substitutes the query for `{query}` (or adds `q=`), fetches the page with `/usr/bin/curl` directly, strips HTML tags and sends the text to the model. The system prompt tells the agent to research before writing code when a request needs facts, current library versions, API details or documentation.

A pairing file imported with the Files picker is stored in the app's keychain (`VibeKeychain`, account `jit-pairing-file`, `AfterFirstUnlockThisDeviceOnly`), not in Documents. Old copies in `Documents/StikJIT` are migrated once and removed. The contents are never displayed or logged; the data goes only to the built-in JIT helper process. If an imported pairing fails, `JITCoordinator.fallbackFromImportedPairing` speaks a clear error and falls back to Henge's normal StikJIT path (StikDebug) or opens JIT setup with a plain message.

## macOS picker

`InstallView` keeps Henge's picker. Each version row adds one line with the space it needs (`Installer.spaceNeeded`) and the Xcode it can run: Ventura 13.6 runs Xcode 15; Sonoma 14.6.1 runs Xcode 15 and 16 up to 16.2; Sequoia 15.6.1 runs Xcode 26 up to 26.3; Tahoe 26.6.2 runs Xcode 26 and 27; macOS 27.2 runs Xcode 27. The rows state that macOS 26.4 or later is the floor for Xcode 27. The picker notes that this iPhone has about 196 GB free.
