# From a clean Mac to Frisco

Use an Apple silicon Mac with full Xcode. Open Xcode once, let it install its components and select it in **Settings → Locations → Command Line Tools**. Allow about 15 GB of free space in addition to Xcode. Keep the Mac online for the first build. The developer tools, export templates and scan weights are large.

```sh
git clone https://github.com/M4THYOU/frisco.git
cd frisco
./setup
```

While the repository is private, authenticate Git with an account that has access. A coding agent working in an existing checkout can start at `./setup`. Run it as your normal user. No other checkout, Homebrew, system Python, Godot installation, API key or connected camera is required.

Setup caches the toolchain in `.build/`, compiles the native extensions, packages the workspace and Chromium helper, and signs the app locally. It also installs two model packs under `~/Library/Application Support/Frisco/`. See [component terms](THIRD_PARTY_NOTICES.md) before choosing a build.

| Command | What it does |
| --- | --- |
| `./setup` | Build the app, prepare both packs and check the finished app |
| `./setup build` | Build and check the app alone, leaving any installed packs available |
| `./setup pupil` | Compile and install the optional Core ML pupil detector |
| `./setup scans` | Install the local 3D worker and verify its assets |
| `./scripts/check` | Check the existing bundle, parser and reader resources, launch with a temporary home directory and report local model status |

The build is ready when setup prints the launch command. Quit any earlier copy of Frisco, then run

```sh
open app/build/Frisco.app
```

Allow camera and microphone access when you use those features. Follow the [hardware guide](hardware/README.md) to assign the cameras before calibration. Enter your own provider keys in Settings. Use a model available on your account. Review [what gets sent](PRIVACY.md) first.

## Run without glasses

```sh
./run --mouse
```

The launcher runs `./setup build` on first use. It skips the pupil and geometry packs. The existing mouse pointer provides a passive target on the Canvas. An ordinary click still activates buttons. **Shift + Option + click** holds the target without activating it until you send, click elsewhere or press Esc. This works even when chat opens over the target. Use **T** to open chat without moving the pointer, **Return** to submit and **Esc** to close chat. The eye button pauses or resumes targeting. Quit with **⌘Q** and run `./run` to switch back to glasses. Run `./setup` first if you still need the two model packs.

To try a local reconstruction, run `./run --mouse "/path/to/photo.jpg"` with Frisco closed. The launcher installs the geometry pack on demand. With the pack installed you can also select **… → Scan photo** and choose a JPEG or PNG. Keep the entire object in frame. Say or type “Scan this and make a 3D model.” Clear or replace the photo from the same menu. Local photo scanning uses one view. It cannot recover hidden details from a single image.

## Connect the agent

Open **… → Settings → Provider keys** and add a key for your preferred chat provider. Press **⌘⇧M** to select a model. If you're setting up Frisco with a coding agent, enter keys yourself. The offline check makes no provider requests.

These are the model IDs requested by the current code. Access depends on your provider account.

| Feature | Key | Model |
| --- | --- | --- |
| [Chat and Canvas](app/model_router.gd) | Gemini, OpenAI or Anthropic | `gemini-4-neon`, `gpt-5.4` or `claude-sonnet-4-6` |
| [Live dictation](app/dictation.gd) | Gemini | `gemini-transcribe-live-1` |
| [Web search and Gemini file analysis](app/gemini.gd) | Gemini | `gemini-3.5-flash-lite` |
| [Optional Astra scans](scanning/astra_scan.py) | OpenAI | `gpt-6.3-astra` |

If a provider rejects a model, check the model ID and account access before rebuilding. For chat, switch to another configured provider. For scanning, leave **Use local 3D scans** selected. Changing chat providers leaves the dictation and search routes unchanged.

## Choose a pupil detector

With no pack installed, Frisco uses the built-in contrast detector. On a fresh Mac, choose `./setup build` and optionally `./setup scans` to skip the MEYELens download entirely. The default full setup installs a compiled model in `Detectors/Pupil.mlmodelc`. You can override the selection per launch without changing the installation. Quit Frisco first.

```sh
FRISCO_PUPIL_DETECTOR=contrast app/build/Frisco.app/Contents/MacOS/Frisco
```

To use another trusted Core ML model, set the variable to the absolute path of its compiled `.mlmodelc` directory. Frisco expects a Float32 input named `grey` with shape `[1,1,224,224]` containing normalized green-channel intensities and a Float32 output named `masks` with shape `[1,2,112,112]` containing pupil and surrounding eye probabilities. For a different interface, implement [PupilDetector](tracking/Pupil.swift), register it in `Detectors.make` and rebuild. Recalibrate after changing detectors.

## If setup stops

- **Xcode selection.** Check `xcode-select -p` and `xcrun --find coremlcompiler`. A standalone Command Line Tools installation lacks the Core ML compiler.
- **Interrupted download.** Rerun the failed step. The build uses GitHub, the Node and Python package registries, the SheetJS CDN and Hugging Face. If a checksum fails repeatedly, inspect the named file and its source. Keep checksum checks enabled.
- **Build failure.** Start with the last error in `.build/native.log`. For model conversion, see `.build/pupil.log`. After repairing a pack, rerun `./scripts/check` and reopen Frisco.
- **No cameras.** Run `xcrun swift scripts/cameras.swift` to list devices. Check the powered hub, data cables and macOS **Privacy & Security → Camera**. Quit other apps using the same feeds.
- **Website fails to open.** Install that trusted project's own dependencies in its folder first. The Frisco build only installs Frisco's dependencies.

For an independent build, clone into a new directory. Use a separate macOS account to start without existing preferences, keys or installed models. Keep the original support directory and Movies folder intact. The offline check doesn't exercise live camera, microphone or provider access.
