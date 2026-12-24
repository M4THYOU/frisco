![Frisco](brand/frisco.png)

**Look at something. Say what you want to change. Keep going.**

Pointing at a button and saying “make this one orange” should be enough. You already know which button you mean. Your computer has the page, the button, and the moment you said *this*. Why spend another sentence describing it?

Frisco is a Mac workspace for building things with your eyes and voice. Three small cameras on a printable frame connect the object in your hand to the work on your screen. A single conversation follows you across documents, websites, spreadsheets and 3D models.

## Start here

**[Build the glasses](hardware/README.md)** · **[What leaves your Mac](PRIVACY.md)** · **[Setup and troubleshooting](SETUP.md)**

Have a coding agent? Open this checkout and give it one instruction.

> Help me build Frisco. Read AGENTS.md. Find the exact parts that ship to my region and price the whole build, including the print. Show me the assembly drawings one step at a time. Set up the Mac app and help me identify each camera.

The agent can use the [print plate](hardware/binocular-frame.stl), [illustrations](hardware/guide/parts.png) and [hardware skill](.agents/skills/frisco-glasses/SKILL.md) directly. Any agent that can read Markdown can follow along.

### Build the app

Use an Apple silicon Mac with Xcode installed, opened once and selected as the active developer directory. From the repo root run

```sh
./setup
```

This downloads several gigabytes of pinned build tools and model assets, compiles the app, prepares local pupil detection and 3D scanning, and checks startup. You can build while you wait for parts. No provider key is needed to build.

```sh
open app/build/Frisco.app
```

1. In **… → Settings → Provider keys**, add a Gemini key for dictation and search. Choose your chat model in **Default model**. Gemini, OpenAI and Claude each use their own key. Provider usage can cost money.
2. Follow the [camera assignment guide](hardware/README.md#identify-the-cameras-before-mounting). Click the eye. Hold your gaze on each of the nine dots and press Space. Looking highlights a target. It never clicks.
3. Press **⌘⇧D**, speak and hit **Return**. Press **Esc** to keep a draft. **T** brings back the conversation.

## Try one continuous thought

Pick up a drone, a mug or something you made.

> Scan this and make me a 3D model.

Turn it on the Canvas. Leave the model open.

> Call it Kestrel. Build a landing page for it with a big illustration and two buttons.

Look at the first button. Leave your mouse alone.

> Make this one orange.

Look at the other one.

> This one navy.

Look at the illustration.

> Put my scanned model here. Let me drag to rotate it.

Drag the result. Try another change. **⌘Z** undoes a design edit. **⌘N** starts a fresh project.

## Inside Frisco

| Directory | What you'll find |
| --- | --- |
| [app](app/) | Godot workspace, model routing, agent prompts, tools, Canvas and project storage |
| [app/native](app/native/) | macOS cameras, dictation bridge, synchronized capture and local folder access |
| [app/preview](app/preview/) | Chromium rendering, file readers, local website editing and browser tools |
| [tracking](tracking/) | Eye detection, camera timing, calibration and screen tracking |
| [scanning](scanning/) | Local geometry and optional cloud-assisted scans |
| [hardware](hardware/) | Bill of materials, printable frame and illustrated instructions |

The software we wrote is available under [Apache 2.0](LICENSE). The frame design uses [CERN-OHL-P-2.0](hardware/LICENSE-HARDWARE). [Third-party notices](THIRD_PARTY_NOTICES.md) cover the components and models with their own terms.
