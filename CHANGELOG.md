# Changelog

Before 1.0 the scenario format, the JSON report and the command line may change in any 0.x release. Changes that break something are marked **breaking**.

## 0.1.0

First public release.

- Drives native apps through Accessibility, Electron and Chrome through DevTools, and everything else from a picture of its window.
- Runs JSON scenarios, works as an MCP server, and comes with a skill for coding agents.
- Clicks, double-clicks, right-clicks, drags, scrolls until a text is in sight, and finds icons without a name with a local model.
- Never prints what it types. `secret` types the text of an environment variable and hides it in all output.
- The MCP server refuses clicks that may not be undoable unless it was started with `--allow-risky`.
- Presses the right keys on any keyboard layout, and reads the languages of the Mac.
- `--json`, `--doctor`, and a hint with the nearest name when a control is not found.
