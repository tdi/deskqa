#!/usr/bin/env python3
"""The fixture app behind a window that covers it: nothing may come to the front, and the pointer stays. Needs the permissions; you can go on working."""
import subprocess, sys, time
from client import Server, deskqa, root, stop

app = "DeskqaFixture"
fixture = root / ".build/release" / app
if subprocess.run(["pgrep", "-x", app], capture_output=True).returncode == 0:
    sys.exit(f"{app} is already running; quit it first")
running = subprocess.Popen([fixture, "--behind"], stderr=subprocess.DEVNULL)
time.sleep(2)
cover = subprocess.Popen(["swift", root / "tests/cover.swift", "--normal"], stdout=subprocess.PIPE, text=True)
server = Server("--allow-risky", "--background", app)
try:
    assert cover.stdout.readline().strip() == "covering"
    # The cover tells when the fixture comes to the front.
    server.passes(app, {"click": "Search"}, {"expect": "Searched everything"}, {"type": "zażółć", "into": "Name Field"}, {"click": "Search"}, {"expect": "Searched zażółć"},
                  {"replace": "kawa", "into": "Name Field"}, {"type": "abc", "into": "Secret word"}, {"click": "Search"}, {"expect": "Searched kawa, secret of 3"})
    server.passes(app, {"doubleClick": "Line 3"}, {"expect": "Opened Line 3"},
                  {"scroll": "down", "in": "Line 2", "until": "Line 47"}, {"doubleClick": "Line 47"}, {"expect": "Opened Line 47"})
    server.passes(app, {"click": "Receipt 2"}, {"click": "Move to Trash"}, {"expect": 'Move "Receipt 2"'}, {"click": "Cancel"})
    server.passes(app, {"click": "Receipt 1"}, {"click": "Move to Trash"}, {"expect": 'Move "Receipt 1"'}, {"key": "escape"}, {"click": "Night mode"}, {"expect": "Night mode is on"})
    server.passes(app, {"click": "Item"}, {"click": "Export As"}, {"click": "PDF…"}, {"expect": "Exported PDF"})
    server.fails(app, "needs the real pointer", {"drag": "Receipt 1", "to": "Basket"})
    server.fails(app, "all covered", {"click": "Search"}, screen=True)
    # A context menu brings its window forward, but the keyboard stays where it was.
    server.passes(app, {"rightClick": "Line 45"}, {"click": "Mark"}, {"expect": "Marked Line 45"})
    cover.terminate()
    said = cover.communicate(timeout=5)[0]
    assert not said, said

    # With a part of it in sight, also from its picture.
    cover = subprocess.Popen(["swift", root / "tests/cover.swift", "--half"], stdout=subprocess.PIPE, text=True)
    assert cover.stdout.readline().strip() == "covering"
    server.passes(app, {"click": "Add One"}, {"expect": "Added one"}, {"replace": "herbata", "into": "kawa"}, {"click": "Search"}, {"expect": "Searched herbata"},
                  {"doubleClick": "Line 45"}, {"expect": "Opened Line 45"}, screen=True)
    server.passes(app, {"key": "cmd+q"})
    running.wait(5)
    cover.terminate()
    said = cover.communicate(timeout=5)[0]
    assert not said, said
finally:
    stop(cover)
    stop(running)
    server.close()
print("PASS background")
