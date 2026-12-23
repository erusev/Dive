# Dive

**Skydive, without the cloud.** Say what you want, and a local model clicks and types on your Mac until it's done.

![Dive moves a calendar event, writes a packing list in Notes, and turns on dark mode](Resources/demo.gif)

Dive is a proof of concept. It's slower and less accurate than cloud agents.

## Install

Download from [Releases](https://github.com/erusev/Dive/releases/latest), open it, and follow Setup. It installs the model, which is about 22 GB.

You need an Apple silicon Mac with macOS 26 and at least 32 GB of memory. A Max chip is recommended.

## How it works

Hold Right Option, say what you want, and let go. Press `Esc` to stop.

Dive sends your request and a screenshot to [Holo4](https://huggingface.co/Hcompany/Holo4-35B-A3B-GGUF), an open model by H Company that runs locally on [Llama](https://llama.app). The model picks the next action, such as a click or some typing. Dive does it, takes a new screenshot, and repeats until the task is done.

Dive acts without asking first, and it can make mistakes, so watch it while it works. Don't use it around anything you can't undo.

It only sees the main display and only understands English.

## Build from source

You need Xcode 26 or later.

```sh
scripts/build_app.sh
open build/Dive.app
```

To run a task from the command line:

```sh
scripts/run_task.sh --task "Turn on dark mode."
```

To use another server or model, set `DIVE_BASE_URL` and `DIVE_MODEL`.
