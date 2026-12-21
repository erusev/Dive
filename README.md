# Dive

Skydive, without the cloud. Tell your Mac what to do and an open model does it, entirely on your Mac: the screen, your voice and the model never leave it. Once the models are downloaded, it works with Wi-Fi off.

Dive is a voice-controlled computer-use agent for macOS. Speech is turned into text on-device, and screenshots go to H Company's open `Holo4` model, served locally by [llama.app](https://llama.app).

It's a demo, not a product: a proof of concept that open models running on your own machine can already do this. It's slower and less accurate than cloud agents, and it was built and tested on a Mac with 128 GB of memory. Take it as a starting point if you want to build in this direction.

## Requirements

- Apple silicon Mac with plenty of memory (tested on 128 GB), macOS 26+, Xcode 26+
- [llama.app](https://llama.app) serving an OpenAI-compatible API at `http://localhost:9931/v1`, with a Holo4 GGUF and its `mmproj` vision projector

## Models

- `Hcompany/Holo4-35B-A3B-GGUF` -- default; Apache 2.0, 3B active params
- `Hcompany/Holo4-27B-GGUF` -- CC BY-NC 4.0, dense, slower

## Build and run

```sh
scripts/build_app.sh        # builds and signs build/Dive.app
open build/Dive.app
```

The build is signed with your first `Apple Development` certificate, or the one named in `DIVE_SIGN_IDENTITY` (a self-signed code-signing certificate from Keychain Access also works). Using the same certificate every build keeps the permissions below across rebuilds.

On first launch Dive asks for:

- Accessibility -- to click, type and press keys
- Screen Recording -- to see the screen (macOS may need a relaunch after you allow it)
- Microphone -- to hear spoken instructions

The menu-bar icon shows a warning until all three are allowed and a Holo4 model is served. To check from a script:

```sh
open -W -n --stdout "$TMPDIR/dive-status.txt" build/Dive.app --args --status
cat "$TMPDIR/dive-status.txt"
```

## Run a task

```sh
scripts/run_task.sh --task "Turn on Dark Mode."
```

Or say it: hold Right Option (configurable in Settings), speak, and let go. Holding the key during a run stops the current step; let go after speaking to steer the run ("Actually, make it 56"), or without speaking to abort it.

A new task within 5 minutes of the last one continues its conversation, so "do it again" or "why did you do that?" work. Choose New Conversation in the menu to start over.

While it runs, a pill at the bottom of the screen shows what you said, then each step ("Clicking “Total”"), the step count and elapsed time, and finally the answer or why it stopped. Dive shows its own sky-blue pointer while in control, a ripple marks each click, and a blue glow along the screen edges shows the agent is active. None of this appears in the model's screenshots.

Progress streams to the terminal; the exit code is `0` when the model finished with an answer and `1` otherwise. Press Esc to abort. Each run is saved to `~/Library/Application Support/Dive/runs/<timestamp>/`: screenshots, full model requests and responses, executed actions, and a per-step timing table in `summary.txt`.

## Debugging and tests

Run CLI flags through `open` so macOS applies Dive's own permissions (`--stdout` needs a file):

- `--status` -- permissions and server status
- `--ax-listing [bundle id]` -- prints the accessibility listing the model gets for an app (default: the frontmost one)
- `swift test` -- unit tests (coordinate mapping, key names, time/date parsing, target matching, change detection)

## Configuration

- `DIVE_BASE_URL` -- server base URL, default `http://localhost:9931/v1`
- `DIVE_MODEL` -- model id; otherwise the first Holo4 model in `GET /v1/models`
- the same two, and max steps, are in the app's Settings; the environment variables win

## Known limitations

- Main display only.
- English (`en-US`) speech only.
- Small targets (e.g. Calculator keys) are sometimes missed. In apps with accessibility labels, Dive lists controls for `ax_press` / `ax_set_value` and corrects misaimed clicks; elsewhere (canvases, unlabelled web content) the model has to notice and retry.
- Shortcuts use US key positions (Cmd+Z presses the key where Z is on a US keyboard); typed text works on any layout.
- An `answer` that reports failure still counts as finished (exit code `0`).

## License

MIT — see [`LICENSE`](LICENSE).
