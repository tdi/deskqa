# Changelog

Before 1.0 the scenario format, the JSON report and the command line may change in any 0.x release. Changes that break something are marked **breaking**.

## 0.2.2

- **Tests while you work.** `"background": true` in a scenario, or `--background` for the MCP server, leaves the app behind your windows: clicks, keys and scrolling go straight to it, and you keep the front, the keyboard and the pointer. See the README for what it cannot do.

## 0.2.1

- `deskqa-model` prepares the model for your Mac right after the download, so that the first `ask` or `icon` does not have to. `deskqa --prepare-model` does only that.
- The documents say how much room the model takes: 4.6 GB, of which 3.2 GB are downloaded.

## 0.2.0

- **Web pages.** `"url"` in a scenario, or the app `browser` in the MCP server, starts a Chrome of its own: invisible unless you ask to see it, with an empty profile that is deleted afterwards. A `url` step goes to another page, and steps follow a link into a new tab.
- Waits after each click and key in that browser until the page has loaded and gone quiet, so fewer steps need an `expect` just to wait.
- Sees inside iframes, also those of other sites, in Electron apps too.
- Tells what the page complained of: errors in its scripts, failed requests, and dialogs such as `alert`, which it answers with OK, or Cancel where there is a choice.
- Several controls with one name have numbers, such as `Edit #2 of 3`. A number stops working when their count changes, so that it never means another control.
- `act` returns what changed in the window. On the command line, `--changes` does.
- Sees number fields and menu items with a check mark on pages and in Electron apps.
- Links with the same name and the same address count as one.
- **breaking** `click` on a name that ends in a number like `#2 of 3` now means the second of three, unless a control has exactly that name.

## 0.1.0

First public release.

- Drives native apps through Accessibility, Electron and Chrome through DevTools, and everything else from a picture of its window.
- Runs JSON scenarios, works as an MCP server, and comes with a skill for coding agents.
- Clicks, double-clicks, right-clicks, drags, scrolls until a text is in sight, and finds icons without a name with a local model.
- Never prints what it types. `secret` types the text of an environment variable and hides it in all output.
- The MCP server refuses clicks that may not be undoable unless it was started with `--allow-risky`.
- Presses the right keys on any keyboard layout, and reads the languages of the Mac.
- `--json`, `--doctor`, and a hint with the nearest name when a control is not found.
