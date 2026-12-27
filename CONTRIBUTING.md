# Contributing

Bug reports are most useful with the output of `deskqa --doctor`, the step that failed, and what `deskqa --list <app>` shows. Look through that text first: it holds what is in the window.

Before a pull request:

```sh
./setup.sh
.build/release/deskqa --self-check
python3 tests/protocol.py
python3 tests/electron.py
python3 tests/browser.py
python3 tests/mcp.py    # this and the next click for real on your screen: hands off the mouse
./demo.sh scenarios/fixture-pointer.json
python3 tests/background.py
```

CI cannot run the last three, because they need permissions that only a person can give. Say in the pull request whether you ran them.

deskqa stays small on purpose. Out of scope: Windows and Linux, a large model looking at every step, clicking by coordinates, loops and conditions in scenarios, and recording. For anything bigger than a fix, please open an issue first.
