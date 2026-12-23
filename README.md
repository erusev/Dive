# Dive

Skydive, without the cloud. A local, voice-controlled computer-use agent for macOS: speech is transcribed on-device and screenshots go to H Company's open `Holo4` model served by [llama.app](https://llama.app). Nothing leaves your Mac, and it works offline.

This is a proof of concept, not a product — slower and less accurate than cloud agents, built on an M5 Max with 128 GB. It also runs on a MacBook Air with 32 GB, but much slower.

## Before you try it

Dive clicks and types in your apps without asking first, and it can make mistakes. That includes sending messages, deleting files, and running commands if a terminal is in front. Watch it while it works, press `Esc` to stop it, and don't use it around anything you can't undo.

## Install

[Download Dive](https://github.com/erusev/Dive/releases/latest/download/Dive.dmg) -- needs macOS 26 and at least 32 GB of memory; a Max chip is recommended.

Open it and follow Setup: it asks for the permissions Dive needs and installs the model (~22 GB) through [Llama](https://llama.app).

## Requirements

- Apple silicon Mac with at least 32 GB of memory (a Max chip is recommended), macOS 26+, and Xcode 26+ to build it
- [llama.app](https://llama.app) at `http://localhost:9931/v1` serving `Hcompany/Holo4-35B-A3B-GGUF` (with its `mmproj`) and a context length of at least 32k

## Build and run

```sh
scripts/build_app.sh
open build/Dive.app
```

Builds are signed with your first `Apple Development` certificate (or `DIVE_SIGN_IDENTITY`) so macOS permissions survive rebuilds. Grant Accessibility, Screen Recording, and Microphone on first launch.

## Usage

- **Voice:** hold Right Option (configurable in Settings), speak, and release. Hold during a run to steer or abort; press `Esc` to abort.
- **CLI:** `scripts/run_task.sh --task "Turn on Dark Mode."`

Runs are logged to `~/Library/Application Support/Dive/runs/`.

## Configuration and tests

Override the default server or model via environment variables:

- `DIVE_BASE_URL` — server URL (default `http://localhost:9931/v1`)
- `DIVE_MODEL` — model id (default: first Holo4 model from `/v1/models`)

Run tests with `swift test`. Debug flags (`--status`, `--ax-listing [bundle id]`) run via `open -W -n --stdout <file> build/Dive.app --args ...` so macOS applies Dive's permissions.

## Limitations

Main display only, `en-US` speech only, and US key positions for shortcuts.

## License

MIT — see [`LICENSE`](LICENSE).
