<div align="center">

<img src="Resources/icon.png" width="112" alt="">

# Dive

**Skydive, without the cloud.**<br>
Tell your Mac what to do, and an open model does it, entirely on your Mac.

[**Download for Mac**](https://github.com/erusev/Dive/releases/latest/download/Dive.dmg)<br>
<sub>macOS 26 · Apple silicon · at least 32 GB of memory</sub>

<img src="Resources/demo.gif" width="760" alt="Dive moves a calendar event, writes a packing list in Notes, and turns on dark mode">

<sub>Recorded on an M5 Max with 128 GB, sped up 4×.</sub>

</div>

Hold a key, say what you want, and let go. Dive looks at your screen, then clicks and types in your apps until it's done.

- **Private** -- your voice and your screen never leave your Mac
- **Works offline** -- the model runs locally, on [Llama](https://llama.app)
- **Open** -- open source app, open model: [Holo4](https://huggingface.co/Hcompany/Holo4-35B-A3B-GGUF) by H Company
- **Small** -- the app is an 850 KB download (the model is about 22 GB)

It's a proof of concept, not a product: slower and less accurate than cloud agents.

> [!WARNING]
> Dive clicks and types in your apps without asking first, and it can make mistakes. That includes sending messages, deleting files, and running commands if a terminal is in front. Watch it while it works, press `Esc` to stop it, and don't use it around anything you can't undo.

## Get started

1. [Download Dive](https://github.com/erusev/Dive/releases/latest/download/Dive.dmg) and open it.
2. Follow Setup. It asks for the permissions Dive needs and installs the model through Llama.
3. Hold Right Option, say what you want, and let go.

Hold the key again while it works to change what it's doing, or press `Esc` to stop it. You can pick another key in Settings.

A Max chip is recommended. Dive also runs on a MacBook Air with 32 GB, but much slower.

## How it works

1. macOS turns your speech into text, on your Mac.
2. Dive sends the text and a screenshot to Holo4, which runs locally on Llama.
3. Holo4 picks the next action, such as a click or some typing, and Dive does it.
4. Dive takes a new screenshot and repeats until the task is done.

## Limitations

- It only sees the main display.
- It only understands English.

## Build from source

You need Xcode 26 or later.

```sh
scripts/build_app.sh
open build/Dive.app
```

Builds are signed with your first `Apple Development` certificate (or `DIVE_SIGN_IDENTITY`), so macOS permissions survive rebuilds.

Run a task from the command line with `scripts/run_task.sh --task "Turn on dark mode."`, and the tests with `swift test`. Each run is logged to `~/Library/Application Support/Dive/runs/`.

To use another server or model, set:

- `DIVE_BASE_URL` -- server URL (default `http://localhost:9931/v1`)
- `DIVE_MODEL` -- model id (default: the first Holo4 model the server lists)

The server needs to serve Holo4 with its `mmproj` file and a context length of at least 32k.

## License

MIT -- see [`LICENSE`](LICENSE).
