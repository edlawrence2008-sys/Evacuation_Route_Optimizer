# Harness Error Bridge

A Godot 4.2+ editor plugin built specifically for AI agents, automated test harnesses, and CLI tools.

While `copy_all_errors` copies the Debugger **Errors** panel to the clipboard on button click, **Harness Error Bridge** automatically syncs all debugger errors, warnings, and stack traces to disk whenever they change (polling every `0.5s` with MD5 change detection so it only writes when new entries appear or are cleared).

## Output Files

Written to `.harness/` in the project root (with a `.gdignore` file so Godot's importer ignores it):

- `.harness/debugger_errors.json` — Structured JSON with `updated_at_iso`, `summary` (`total`, `errors`, `warnings`), and per-session `items` (`type`, `timestamp`, `message`, `details`).
- `.harness/debugger_errors.log` — Concise, grep-friendly plain-text log.

A **Dump to Harness** button is also added to each Debugger Errors toolbar to force an immediate write.

## Usage for Harnesses

Read `.harness/debugger_errors.json` or `.harness/debugger_errors.log` at any time while running the project from the Godot editor.
