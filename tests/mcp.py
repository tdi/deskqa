#!/usr/bin/env python3
"""Drive the fixture app through the MCP server, by Accessibility and from a picture. Clicks for real: hands off the mouse."""
import base64, subprocess, sys, tempfile, time
from pathlib import Path
from client import Server, deskqa, root, stop

app = "DeskqaFixture"
fixture = root / ".build/release" / app
if subprocess.run(["pgrep", "-x", app], capture_output=True).returncode == 0:
    sys.exit(f"{app} is already running; quit it first")


def start():
    process = subprocess.Popen([fixture], stderr=subprocess.DEVNULL)
    time.sleep(1.5)
    return process


server = Server("--allow-risky", app)
running = None
try:
    assert "none of" in server.call("apps")[1][0]["text"]
    running = start()
    assert app in server.call("apps")[1][0]["text"], "an app started later must show up"

    failed, content = server.call("look", app=app, screenshot=True)
    look = content[0]["text"]
    assert not failed and "read by: accessibility" in look and "Name Field" in look, look
    assert "Apple" not in look, "the Apple menu is not part of the app"
    text = look.split("\n\ntext:\n")[1]
    assert "Ready" in text and "Call look" not in text and "Undo" not in text, text
    assert base64.b64decode(content[1]["data"])[:2] == b"\xff\xd8", "not a JPEG"

    server.passes(app, {"type": "zażółć", "into": "Name Field"}, {"click": "Search"}, {"expect": "Searched zażółć"})
    assert "ok " not in server.fails(app, "no control is called", {"click": "No Such Button"}, {"click": "Search"})
    server.fails(app, "no text field is called", {"type": "a", "into": "the name"})   # never the model
    server.fails(app, "belongs to macOS", {"key": "cmd+space"})
    server.passes(app, {"key": "backspace"}, {"key": "escape"})

    # Replacing, through Accessibility and in a picture; the fixture has no Select All.
    server.passes(app, {"replace": "herbata", "into": "Name Field"}, {"click": "Search"}, {"expect": "Searched herbata"})
    server.passes(app, {"replace": "", "into": "Name Field"}, {"click": "Search"}, {"expect": "Searched everything"})
    server.passes(app, {"type": "stara kawa", "into": "Name Field"})
    server.passes(app, {"replace": "nowa", "into": "stara kawa"}, {"click": "Search"}, {"expect": "Searched nowa"}, screen=True)
    server.fails(app, "emptied safely", {"replace": "", "into": "Search"}, screen=True)

    # What is written goes to the end of a field, also when another had the focus; a password is checked but not shown.
    server.passes(app, {"type": " a", "into": "Name Field"}, {"type": "abc", "into": "Secret word"}, {"type": " b", "into": "Name Field"},
                  {"type": "de", "into": "Secret word"}, {"click": "Search"}, {"expect": "Searched nowa a b, secret of 5"})
    server.passes(app, {"replace": "xyz", "into": "Secret word"}, {"click": "Search"}, {"expect": "secret of 3"})
    assert "xyz" not in server.call("look", app=app)[1][0]["text"]

    # A switch named by the text beside it, a disabled button, and a menu in a menu.
    server.passes(app, {"click": "Night mode"}, {"expect": "Night mode is on"})
    server.fails(app, "no control is called", {"click": "Not Now"})
    server.passes(app, {"click": "Item"}, {"click": "Export As"}, {"click": "PDF…"}, {"expect": "Exported PDF"})

    # The state of a switch, and a menu that is open beside its window: neither may hide the other.
    assert "Night mode  (on)" in server.call("look", app=app)[1][0]["text"]
    for screen in {}, {"screen": True}:
        server.passes(app, {"rightClick": "Line 4"}, {"expect": "Basket"}, {"click": "Mark"}, {"expect": "Marked Line 4"}, **screen)
        server.passes(app, {"rightClick": "Line 4"}, {"scroll": "down", "in": "Search"}, {"key": "escape"}, {"click": "Search"}, **screen)

    # A row, which has nothing to press: a real click, through Accessibility and in a picture.
    server.passes(app, {"click": "Receipt 2"}, {"click": "Move to Trash"}, {"expect": 'Move "Receipt 2"'}, {"click": "Cancel"})
    look = server.call("look", app=app, screen=True)[1][0]["text"]
    assert "read by: picture" in look, look
    server.passes(app, {"click": "Receipt 1"}, {"click": "Move to Trash"}, {"expect": 'Move "Receipt 1"'}, {"click": "Cancel"}, screen=True)

    # Without the user's word no agent moves anything to the trash, nor agrees to it.
    timid = Server(app)
    try:
        timid.fails(app, "--allow-risky", {"click": "Move to Trash"})
        timid.fails(app, "--allow-risky", {"click": "Move to Trash"}, screen=True)
        timid.passes(app, {"click": "Search"})
    finally:
        timid.close()

    # Something of another app on top: a click in a picture must not go to it.
    with tempfile.TemporaryDirectory() as folder:
        scenario = Path(folder) / "covered.json"
        scenario.write_text('{"app": "DeskqaFixture", "screen": true, "steps": [{"click": "Add One"}]}')
        cover = subprocess.Popen(["swift", root / "tests/cover.swift"], stdout=subprocess.PIPE, text=True)
        try:
            assert cover.stdout.readline().strip() == "covering"
            result = subprocess.run([deskqa, scenario], capture_output=True, text=True, timeout=90)
            assert result.returncode == 1 and "is covered by" in result.stdout, result.stdout + result.stderr
        finally:
            stop(cover)
        time.sleep(0.5)
        result = subprocess.run([deskqa, scenario], capture_output=True, text=True, timeout=90)
        assert result.returncode == 0, result.stdout + result.stderr
        print("covered window: ok")

    # Two servers at once: each has taken a picture and is still running.
    other = Server(app)
    try:
        for each in [other, server, other]:
            assert not each.call("look", app=app, screenshot=True)[0]
    finally:
        other.close()

    # Once the app has quit, nothing may go to the app that is then in front. Every app has a File or Edit menu.
    text = server.fails(app, "the app has quit", {"key": "cmd+q"}, {"click": "Edit"})
    running.wait(5)
finally:
    if running:
        stop(running)
    server.close()
print("PASS mcp")
