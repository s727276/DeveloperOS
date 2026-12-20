# HengeVibe agent and hidden Mac

Version 1 design, for maintainers. Guest setup, the agent, key storage and limits are in [vibe-setup.md](vibe-setup.md).

## Overview

The app (`ChatView`, `VibeSession`) leaves one job for a helper in the macOS VM. `tools/vibe-agent.m` polls for the job through the app's share server, calls an OpenAI-compatible model over the network, runs shell commands in `~/Henge`, and posts short events back. The Mac desktop is never shown: HengeVibe never calls `henge_vm_set_display_layer`. Henge's engine, JIT setup, installer and iOS wrappers are unchanged. The bundle identifier stays `com.henge.app`, so installing over Henge keeps the existing Mac disk and settings.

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

A job has `id`, `prompt`, `endpoint`, `model`, `apiKey`, `sudoPassword`, `workspace` (`Henge`) and `maxSteps` (28). The guest polls `/job` every 0.7 seconds. iOS treats the agent as ready when the VM runs and a heartbeat arrived in the last 45 seconds. There is no long-poll.
