<p align="center"><img src="docs/hero.svg" alt="deskqa: click through any macOS app, fast" width="100%"></p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#demos">Demos</a> ·
  <a href="#for-agents">For agents</a> ·
  <a href="#scenarios">Scenarios</a> ·
  <a href="#what-it-will-not-do">Safety</a> ·
  <a href="#limits">Limits</a>
</p>

**deskqa** clicks, types and checks in real desktop apps on a Mac. A coding agent drives it with a skill or over MCP; a script drives it with a JSON file. You name the controls, and no screenshots go to a large model between steps, so a step takes milliseconds instead of seconds.

It works with native apps, with Electron apps, with [web pages](#web-pages), and with apps that draw everything themselves and tell macOS nothing (GPUI, custom canvases).

An agent got one prompt, wrote the steps, and found out what is broken in a practice shop:

<p align="center"><img src="docs/demo.gif" alt="An agent tests the checkout of a practice shop with deskqa and reports a field that takes no text and a button that does nothing" width="100%"></p>

[Three more demos](#demos): a native Mac app, VS Code, and a whole purchase.

> **0.x.** The scenario format may still change. Needs macOS 15 or later and Swift 6 (Xcode or its command line tools). The drivers for native apps are tested by hand, so far only on macOS 27 with Apple silicon.

## Quick start

```sh
brew tap tdi/deskqa https://github.com/tdi/deskqa
brew install deskqa
deskqa --doctor    # what is ready and what is missing
```

Or from source, with a small test app to click through:

```sh
git clone https://github.com/tdi/deskqa && cd deskqa
./setup.sh    # builds .build/release/deskqa; nothing to download
./demo.sh
```

macOS asks for permissions for the app that *starts* deskqa: your terminal, editor or agent app. `--doctor` names it. Allow it in **System Settings → Privacy & Security**, and restart it after the second one:

| Permission | Needed for |
|---|---|
| Accessibility | every app except `electron` and `browser` |
| Screen & System Audio Recording | `picture`, and screenshots |

## Demos

Each shows the prompt, the steps that an agent wrote from it, and the agent's answer. The steps are replayed with pauses; the times are real. [All four as one film](https://github.com/tdi/deskqa/releases/download/v0.2.0/deskqa-demo.mp4) (1:50).

### A native Mac app: Calculator

> Use deskqa to test the Calculator app on this Mac: is 12 × 34 really 408, is 20% of 50 really 10, and what happens when you divide by zero?

<p align="center"><img src="docs/demo-calc.gif" alt="An agent checks two sums and a division by zero in Calculator" width="100%"></p>

### An Electron app: VS Code

> Use deskqa to test VS Code: search for "coffee", then open Source Control, Extensions and the notifications. Check that each one really opens.

<p align="center"><img src="docs/demo-vscode.gif" alt="An agent searches in VS Code and opens three of its views" width="100%"></p>

### An online shop

> Use deskqa to test the shop at saucedemo.com: log in as standard_user, put two products in the cart, remove one and buy the other. Check that an empty address form is refused and that the total is right.

<p align="center"><img src="docs/demo-shop.gif" alt="An agent buys a product in a practice shop and checks the total" width="100%"></p>

## Four ways to see a window

| | For | How it clicks | One click* |
|---|---|---|---|
| **`electron`** | Electron or Chrome started with `--remote-debugging-port` | inside the page; works with a locked screen | 25–75 ms |
| **`browser`** | web pages, in a Chrome that deskqa starts | inside the page, then waits for the page | 65 ms and up |
| **`accessibility`** | apps that describe their controls to macOS | presses the control; the pointer moves only for list rows and fields | 15–310 ms |
| **`picture`** | everything else | finds the text, then a real click with the pointer | 260–510 ms |

<sub>* Finding the control included. Measured on an M4 MacBook Air with the scenarios in this repo.</sub>

For a native app deskqa picks between `accessibility` and `picture` by itself.

Tried so far: AppKit, SwiftUI, Qt 5 (OpenSCAD), GPUI, Electron (VS Code) and Chrome. Not tried: Flutter, Tauri, Java, Safari and Firefox. They should work through `accessibility` or `picture`; please report how it goes.

## For agents

Give your agent the [skill](skills/deskqa/SKILL.md). It teaches the agent to look first, batch its steps and prove each result, and needs nothing but a shell:

```sh
ln -s "$(brew --prefix)/share/deskqa/skills/deskqa" ~/.claude/skills/deskqa    # Claude Code
```

Then ask for what you want: *"Check in the running app that search finds a customer by name."*

### Or as an MCP server

For an agent without a shell, to limit it to certain apps, or for many `ask` steps, since the server keeps the model loaded. Name the apps it may drive; it refuses any other, and `any` lifts the limit.

```sh
claude mcp add deskqa -- deskqa --mcp com.example.app port:9333 browser
```

| Tool | What it does |
|---|---|
| `apps` | lists the running apps it may drive |
| `look` | controls and text of a window, with a screenshot on request |
| `act` | runs a list of steps in one call, and says what changed in the window, or after a failure what it shows |

`look` and `act` take `"screen": true` to force a `picture`.

The server refuses clicks that may not be undoable, such as *Delete*, *Send*, *Submit* or *Confirm*. If your tests need them, start it with `--mcp --allow-risky`. These limits hold for the server only. **The skill and the command line have neither**, so an agent with a shell can click anything: see [SECURITY.md](SECURITY.md).

## Scenarios

```json
{
  "app": "com.example.app",
  "steps": [
    { "type": "coffee", "into": "Search field" },
    { "click": "Search" },
    { "expect": "12 results" },
    { "key": "cmd+k" }
  ]
}
```

```sh
deskqa my-test.json           # exit code 0 when every step passed
deskqa --json my-test.json    # the same, with a report for scripts
deskqa --changes my-test.json # the same, and says what changed in the window
```

Each step does exactly one thing. All of them are checked before the first one runs, so a typo never leaves a test half done.

| Step | |
|---|---|
| `click` | The control with exactly this name. Case and a leading icon are ignored. Of several with one name, `Edit #2 of 3` is the second; when there are no longer three, the step fails. |
| `type` + `into` | Adds text to the field with this name, and makes sure the text arrived. In a `picture`, `into` is any text inside the field. |
| `replace` + `into` | Puts the text in place of what is in the field. An empty text clears the field, except in a `picture`. |
| `secret` + `into` | Like `type`, with the text of the environment variable named here. It is hidden in all output. |
| `key` | `return`, `escape`, `up`, `cmd+k`, `shift+=` … It finds the key on your keyboard layout, and fails if the layout has none. |
| `expect` | Text that must be in the window within 3 seconds. |
| `doubleClick`, `rightClick` | The same as `click`, with two clicks or the other button. |
| `scroll` | `up`, `down`, `left` or `right`, over the control named `in`, or else in the middle of the window. With `until` it goes on until that text is in sight, and fails at the end of the list. |
| `drag` + `to` | Drags one named control onto another. |
| `url` | Goes to an address, or to a path such as `/cart` on the same site. Only for [web pages](#web-pages). |
| `ask` | A control in plain words, picked by a [local model](#plain-words). |
| `icon` | An icon without a name, by [how it looks](#icons). |

What you `type` never shows in a report, only its length. Still, keep passwords out of the file and use `secret`:

```json
{ "secret": "TEST_PASSWORD", "into": "Password" }
```

A passed `click` means the click was made, not that the app did the right thing. **Follow it with an `expect` for text that was not there before.**

The target is one of:

- `"app"`: name or bundle id of a running app. Add `"screen": true` to force `picture`, or `false` to force `accessibility`.
- `"url"`: a web page, in a [browser of its own](#web-pages).
- `"port"`: the debugging port of an Electron app. Add `"page"`, part of its title or address, when there are several.

### In the background

```json
{
  "app": "com.example.app",
  "background": true,
  "steps": [
    { "doubleClick": "Invoice 2" },
    { "expect": "Paid" }
  ]
}
```

With `"background": true` the app stays behind your windows and you can go on working: deskqa sends clicks, keys and scrolling straight to it, and leaves your keyboard and pointer alone. Over MCP, start the server with `--mcp --background`. Web pages and Electron apps never take the front anyway.

- An app read by `accessibility` may be covered completely. One read as a `picture` must show at least in part, since many apps stop drawing when nobody sees them; otherwise the step fails.
- The window must not be minimized, or on another Space.
- `rightClick` brings the window forward, because macOS shows a context menu that way. The keyboard stays with you.
- `drag` fails: it needs the real pointer.
- An app can still come to the front by itself, for example when it opens a new window.
- It uses a function of macOS without documentation. If a later macOS drops it, the step fails and nothing takes the front.

Tried with AppKit, Calculator, Qt 5 (OpenSCAD) and GPUI, on macOS 27.

To find the names, list what deskqa sees:

```sh
deskqa --list com.example.app          # controls and text; or port:9333, or https://…
deskqa --look com.example.app out.png  # the picture, and the text read from it
```

## Web pages

```json
{
  "url": "https://shop.example.com",
  "steps": [
    { "type": "tea", "into": "Search" },
    { "key": "return" },
    { "expect": "12 results" },
    { "url": "/cart" },
    { "expect": "Your cart is empty" }
  ]
}
```

deskqa starts a browser for the scenario: Chrome, or else Chromium, Brave, Edge or one that Playwright downloaded. `DESKQA_BROWSER` names another. It has an empty profile, so nobody is logged in, and the profile is deleted afterwards. The browser is invisible; `"window": true` shows it.

- After a click or a key deskqa waits until the page has loaded and gone quiet, at most 3 seconds. When nothing happens, it does not wait.
- Steps reach into iframes, and go on in a tab that has just opened.
- `alert`, `confirm` and `prompt` would stop the page. deskqa answers an `alert` with OK and the others with Cancel, and says so.
- The report tells what the page complained of: errors in its scripts, `console.error`, and requests that failed. You see it after a failure, with `--changes`, and always in `--json` and over MCP.

[scenarios/shop.json](scenarios/shop.json) buys something in [Sauce Demo](https://www.saucedemo.com), a shop made for practice: 20 steps in about 2.5 seconds.

Over MCP the app is called `browser`. It stays open between calls; add `--show-browser` to see it.

## Plain words

`{ "ask": "open the file explorer" }` lets a small model on your Mac choose the control. Nothing leaves the machine, and a choice takes about a third of a second once the model is loaded.

```sh
deskqa-model    # downloads 3.2 GB; needs macOS 27 and Apple silicon
```

After the download it prepares the model for your Mac, once, which takes from some seconds to a minute. Both together take 4.6 GB on the disk, in `~/Library/Application Support/deskqa`; delete that folder to be rid of it.

It is optional, and only `ask` and `icon` use it. It often says "none" when unsure, and it can also be wrong and sound certain, so check with `expect` and prefer `click` wherever you know the name.

Web pages are harder for it than apps. On six public sites with 90 to 800 controls each, it chose right in 13 of 27 tries, refused 11 and was wrong in 3. A choice there took 0.5 to 1 second.

### Icons

`{ "icon": "gear icon" }` clicks something that has no name at all, in any kind of app. deskqa cuts everything that looks like an icon out of a picture of the window, and the same local model says which one you mean. It takes 1.5 to 8 seconds, longer the more icons there are.

Describe the shape and not the purpose: *X icon* works where *close icon* may not. It is for icons that stand alone, so click one beside a word by that word. If it sees no such icon, or several alike, the step fails.

In two real windows it found 15 of 18 icons, missed three, and never clicked a wrong one; 12 icons that were not there were all refused. That is a small test, so follow it with an `expect`. When a control has a name, `click` is faster and surer.

## What it will not do

deskqa clicks for real, so when in doubt it stops.

- **Stays in its app.** Keys are sent to the app's own process. A click in a `picture` is made only if that window would get it: not through a menu, a notification or another app. When the app quits, the run ends.
- **Never picks between two.** Two controls with one name, two pages on a port, two copies of an app: it fails and says so. Only links that go to the same address count as one.
- **Looks again before it clicks.** If a `picture` changed since it was read, the target is found anew or the step fails.
- **Leaves macOS alone.** No Apple menu, and no shortcuts such as Spotlight, log out or force quit.
- **Gives the model less.** `ask` may not choose what looks irreversible, such as *Delete*, or *OK* under "This cannot be undone". A `click` with the exact name may, except through an MCP server without `--allow-risky`.

These are guards against accidents, not a sandbox. Use test data, not the account you work in, and read [SECURITY.md](SECURITY.md).

## Limits

- `picture` sees text, and icons only through [`icon`](#icons). It reads only the app's frontmost window. That window must be on the screen, and the pointer is borrowed for a moment, unless it works [in the background](#in-the-background).
- The first text recognition after a restart can take half a minute.
- `electron` looks into 30 iframes at most. Its keys go to the page: a shortcut that only the menu bar knows does nothing.
- Text recognition can misread a letter. `--look` shows what it read, and a failed step names the nearest text. It reads the languages of your Mac and English; set `DESKQA_LANGUAGES=de-DE,en-US` for others, or to get the same on every machine.
- No drawing on a canvas, and no clicking by coordinates.
- deskqa starts no app except its browser, and `expect` waits at most 3 seconds.
- On a web page: no choosing from a `<select>`, no file upload, and no saying yes to a `confirm`.
- Rows or buttons with the same name are told apart only by their number.

## Tests

| Command | Covers | Needs |
|---|---|---|
| `.build/release/deskqa --self-check` | the rules for names, steps, keyboards, languages, secrets and risk | nothing |
| `tests/protocol.py` | the command line, the MCP protocol and bad input | nothing |
| `tests/electron.py` | the page driver, scrolling, dragging, secrets, the JSON report, risky clicks | any Chromium |
| `tests/browser.py` | web pages: waiting, tabs, iframes, errors, cleaning up | any Chromium |
| `tests/mcp.py` | both native drivers, a covered window, an app that quits | permissions, hands off the mouse |
| `tests/background.py` | an app behind a window that covers it | permissions |
| `./demo.sh scenarios/fixture-picture.json` | `picture` from start to end, with a dialog | permissions |
| `./demo.sh scenarios/fixture-pointer.json` | scrolling, dragging, double and right click | permissions, hands off the mouse |
| `./demo-vscode.sh` | a real app: VS Code with an empty profile | VS Code |

`scenarios/fixture-model.json`, `scenarios/fixture-icons.json` and `scenarios/vscode-model.json` need the model.

CI runs the first four on macOS 15 and 26. See [CONTRIBUTING.md](CONTRIBUTING.md) and the [changelog](CHANGELOG.md).

## Licence and credits

deskqa is under the [MIT licence](LICENSE) and builds without any dependency.

The model behind `ask` is [Gemma 4 E2B Skyfall](https://huggingface.co/KamilPyc/gemma-4-E2B-skyfall-coreai) by Kamil Pyć, whose [Skyfall](https://github.com/PycKamil/skyfall) this project grew out of. Google's [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) runs it. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
