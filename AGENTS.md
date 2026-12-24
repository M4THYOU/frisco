# Working on Frisco

The repo root is the working directory. Read README.md and PRIVACY.md before setup. Run `./setup` on Apple silicon macOS. It installs tools locally and prepares the personal scan and eye models. Use `./setup build` for app-only changes. Look at `.build/native.log` on failure. Run `./scripts/check` for an offline launch check. Never delete a user's Frisco support directory to test a fresh install.

For parts, ordering, printing, assembly, photos, camera mapping or calibration, read [.agents/skills/frisco-glasses/SKILL.md](.agents/skills/frisco-glasses/SKILL.md). Agents without skill discovery can follow the same Markdown directly. Resolve all paths from this checkout. Keep credentials out of chat and code. Let the user enter keys in Settings.

The single workspace starts in app/workspace.tscn. Keep gaze passive, use speech-time semantic targets and preserve the active tab and draft through background edits. The model interprets requests. Local code validates changes. Preserve the boundary between opening files and attaching them. Keep provider calls, real camera use and recording out of routine checks.
