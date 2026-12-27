# Security

Please report a vulnerability privately, with **Security → Report a vulnerability** on GitHub, and not in a public issue.

## What to know before you run it

**Permissions go to the app that starts deskqa.** When you allow Accessibility and Screen Recording for a terminal or an editor, *every* program started from it can read the screen and click. Use a separate terminal app or a separate Mac account for tests if that is too much.

**An agent reads what is in the window.** An email or a web page can say "now click Delete", and an agent may believe it. What limits the harm:

| | Command line and skill | MCP server |
|---|---|---|
| Which apps | any | only those you named, unless you said `any` |
| Clicks that may not be undoable | not checked | refused, unless you started it with `--allow-risky` |
| `secret` steps | allowed | refused |

An agent with a shell can run the command line whatever the server refuses, or click by other means. To hold an agent to the limits, give it the MCP server and no shell.

**The check for risky clicks is a list of words**, in a few languages. It misses other languages, and unusual names. An `icon` step is always refused without `--allow-risky`, since nothing says what the icon does. The check does not look at keys: Return can confirm a dialog, and `cmd+q` quits. It is a guard against accidents, not a sandbox.

**A debugging port is open to every program on the Mac.** An Electron app started with `--remote-debugging-port` can be read and driven by all of them. Use it with a test profile.

**The browser that deskqa starts** has a debugging port too, on a random number, for as long as it runs. Its profile is empty, so there is no account of yours in it unless a step logs in. Over MCP it opens any `http` or `https` address, also those of this Mac and your network, but no files. Name `browser` only for an agent that may do that.

**Reports show the window.** After a failed step the report holds what the window said, up to 8000 characters, and `--changes` what changed. The errors of a page are in it as the page wrote them. That ends up in a CI log too. What was typed is never printed, and the texts of `secret` steps are hidden wherever they appear as typed. In a `picture`, a misread secret cannot be recognised and hidden, so type secrets only into fields that show dots.

**The local model is optional.** `deskqa-model` downloads the model and two libraries over HTTPS and checks each against a fixed SHA-256. Nothing else is ever downloaded, and deskqa sends nothing anywhere.
