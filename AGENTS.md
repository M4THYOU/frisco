# Working on Frisco

The repo root is the working directory. Read README.md and PRIVACY.md before setup. Use an Apple silicon Mac with full Xcode.

- **Try it without glasses.** For a software demo or quick start, run `./run --mouse`. This builds the app if missing and starts it without cameras, calibration or model downloads. Skip hardware sourcing. Guide the user through entering a provider key in Settings. Have them point at a sentence, press T, type “Rewrite this more concisely” and press Return while still pointing. The eye button pauses and resumes mouse gaze. For automated demos, Shift+Option-click a visible target to hold it without activating it. Wait for the outline, press T, type and press Return. Escape cancels the hold. Send only demo content the user wants processed by the configured provider.
- **Scan without glasses.** If the user wants to scan an object and has a local JPEG or PNG, use `./run --mouse "/absolute/path/to/photo.jpg"`. This adds the local geometry pack. A photo chosen under … → Scan photo stays local. A chat attachment can go to a model. Keep photos and credentials out of Git.
- **Use glasses.** Run `./setup`, then `./run`. Follow the hardware guide below.

Quit the running copy before changing launch modes. Rebuild changed sources with `./setup build`. The full setup command is `./setup`. It installs tools locally and prepares the personal scan and eye models. Look at `.build/native.log` on failure. Run `./scripts/check` for an offline launch check. Never delete a user's Frisco support directory to test a fresh install.

For parts, ordering, printing, assembly, photos, camera mapping or calibration, read [.agents/skills/frisco-glasses/SKILL.md](.agents/skills/frisco-glasses/SKILL.md). Agents without skill discovery can follow the same Markdown directly. Resolve all paths from this checkout. Keep credentials out of chat and code. Let the user enter keys in Settings.

The single workspace starts in app/workspace.tscn. Keep gaze passive, use speech-time semantic targets and preserve the active tab and draft through background edits. The model interprets requests. Local code validates changes. Preserve the boundary between opening files and attaching them. Keep provider calls, real camera use and recording out of routine checks.
