#!/usr/bin/env python3
"""The Electron driver against a page in a headless Chromium. Needs no permission and leaves the screen alone."""
import glob, http.server, json, os, socket, subprocess, sys, tempfile, threading, time, urllib.request
from pathlib import Path
from client import Server, deskqa, root, stop

home = str(Path.home())
places = [
    os.environ.get("CHROMIUM", ""), "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    *glob.glob(home + "/Library/Caches/ms-playwright/chromium_headless_shell-*/*/chrome-headless-shell"),
    *glob.glob(home + "/.cache/puppeteer/chrome-headless-shell/*/*/chrome-headless-shell"),
    "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser", "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
]
browser = next((place for place in places if place and os.access(place, os.X_OK)), None)
if not browser:
    sys.exit("no Chrome or Chromium found; set CHROMIUM to the path of its binary")


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


port = free_port()
app = f"port:{port}"
with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as profile:
    chromium = subprocess.Popen([browser, "--headless=new", f"--remote-debugging-port={port}", f"--user-data-dir={profile}", "--no-first-run",
                                 (root / "tests/page.html").as_uri()], stderr=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    server = Server(app)
    try:
        for _ in range(60):
            try:
                if b"deskqa test page" in urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list", timeout=1).read():
                    break
            except OSError:
                pass
            time.sleep(0.25)
        else:
            raise AssertionError("the browser did not start")

        server.passes(app, {"click": "Plain"}, {"expect": "plain clicked"}, {"click": "Late"}, {"expect": "late clicked"},
                      {"click": "Far"}, {"expect": "far clicked"}, {"click": "Shadow open"}, {"expect": "Shadow open clicked"},
                      {"click": "Tick me"}, {"expect": "ticked"})
        assert "Tick me  (on)" in server.call("look", app=app)[1][0]["text"]
        server.fails(app, "no control is called", {"click": "Off"})
        server.fails(app, "no control is called", {"click": "Grey"})
        server.fails(app, 'covered by div "lid"', {"click": "Covered"})
        server.fails(app, 'covered by div "lid"', {"click": "Shadow covered"})
        server.fails(app, "did not appear", {"expect": "covered clicked"})

        # Fields: their values are part of the text, and typing is checked.
        server.passes(app, {"expect": "Extra large"}, {"expect": "old"}, {"type": "zażółć ", "into": "Name"}, {"expect": "zażółć"},
                      {"type": "a note", "into": "Note"}, {"expect": "a note"}, {"type": "hunter2", "into": "Secret"})
        assert "hunter2" not in server.call("look", app=app)[1][0]["text"], "a password must not be shown"
        server.fails(app, "cannot be edited", {"type": "a", "into": "Fixed"})
        server.fails(app, "no text field is called", {"type": "a", "into": "the name box"})

        # Keys as a page sees them, and as they type.
        server.passes(app, {"key": "."}, {"expect": "key . Period 190"}, {"key": "shift+1"}, {"expect": "key ! Digit1 49"},
                      {"key": "shift+/"}, {"expect": "key ? Slash 191"}, {"key": "up"}, {"expect": "key ArrowUp ArrowUp 38"})
        server.passes(app, {"type": "x", "into": "Name"}, {"key": "cmd+a"}, {"key": "shift+a"}, {"key": "-"}, {"key": "shift+;"}, {"expect": "A-:"})
        assert "old" not in server.call("look", app=app)[1][0]["text"], "cmd+a must have selected the field"

        # Replacing what is in a field, in an input and in a contenteditable.
        server.passes(app, {"replace": "fresh", "into": "Name"}, {"replace": "new note", "into": "Note"}, {"replace": "s3cret", "into": "Secret"})
        look = server.call("look", app=app)[1][0]["text"].split("text:")[1]
        assert "fresh" in look and "A-:" not in look and "new note" in look and "a note" not in look, look
        server.passes(app, {"replace": "", "into": "Name"}, {"replace": "", "into": "Note"})
        look = server.call("look", app=app)[1][0]["text"].split("text:")[1]
        assert "fresh" not in look and "new note" not in look, look
        server.fails(app, "cannot be edited", {"replace": "a", "into": "Fixed"})

        # The command line shows what look shows.
        listed = subprocess.run([deskqa, "--list", app], capture_output=True, text=True, timeout=20)
        assert listed.returncode == 0 and listed.stdout.strip() == server.call("look", app=app)[1][0]["text"].strip(), listed

        # The pointer: two clicks, the other button, both kinds of dragging, and lists that scroll by themselves.
        server.passes(app, {"doubleClick": "Plain"}, {"expect": "double Plain"}, {"rightClick": "Plain"}, {"expect": "menu Plain"},
                      {"drag": "Card", "to": "Tray"}, {"expect": "dropped the card"}, {"drag": "Knob", "to": "Tray"}, {"expect": "knob let go"})
        server.passes(app, {"scroll": "down", "in": "Tray", "until": "Far"}, {"scroll": "up", "until": "Plain"})
        server.fails(app, "did not come in sight", {"scroll": "down", "until": "No such text"})
        assert "nothing moved" in server.passes(app, {"scroll": "down"})
        server.passes(app, {"scroll": "up", "until": "Plain"})

        # Secrets and the JSON report: what was typed shows nowhere, not even in what the window says.
        scenario = Path(profile) / "scenario.json"
        scenario.write_text(json.dumps({"port": port, "steps": [{"secret": "DESKQA_TEST", "into": "Name"}, {"type": "plain text", "into": "Secret"}, {"click": "Nmae"}, {"key": "a"}]}))
        for more in [], ["--json"]:
            result = subprocess.run([deskqa, *more, scenario], capture_output=True, text=True, timeout=20, env={**os.environ, "DESKQA_TEST": "hunter3"})
            assert result.returncode == 1 and "•••" in result.stdout, result
            assert "hunter3" not in result.stdout + result.stderr and "plain text" not in result.stdout + result.stderr, result
        report = json.loads(result.stdout)
        assert not report["passed"] and [step["status"] for step in report["scenarios"][0]["steps"]] == ["passed", "passed", "failed", "skipped"], report

        # What may not be undoable: refused, unless the user allowed it.
        server.fails(app, "--allow-risky", {"click": "Delete"})
        server.fails(app, "ask may not choose", {"ask": "Delete"})
        server.fails(app, "--allow-risky", {"doubleClick": "Delete"})
        server.fails(app, "--allow-risky", {"drag": "Card", "to": "Delete"})
        server.fails(app, "--allow-risky", {"icon": "gear icon"})
        server.fails(app, "did not appear", {"expect": "delete clicked"})
        bold = Server("--allow-risky", app)
        try:
            bold.fails(app, "ask may not choose", {"ask": "Delete"})
            bold.passes(app, {"click": "Delete"}, {"expect": "delete clicked"})
        finally:
            bold.close()

        # Two pages: never a guess.
        urllib.request.urlopen(urllib.request.Request(f"http://127.0.0.1:{port}/json/new?data:text/html,<title>Second</title>Hello", method="PUT")).read()
        time.sleep(0.5)
        server.fails(app, "has 2 pages", {"expect": "Hello"})
        server.passes(app, {"expect": "Hello"}, page="Second")
        server.passes(app, {"expect": "Extra large"}, page="deskqa test")
        server.fails(app, "no page", {"expect": "Hello"}, page="Third")

        # A port that sends the runner elsewhere, and one that never answers.
        class Elsewhere(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(302)
                self.send_header("Location", f"http://127.0.0.1:{port}/json/list")
                self.end_headers()

            def log_message(self, *_):
                pass
        redirecting = http.server.HTTPServer(("127.0.0.1", 0), Elsewhere)
        threading.Thread(target=redirecting.serve_forever, daemon=True).start()
        silent = socket.create_server(("127.0.0.1", 0))
        elsewhere, nowhere = f"port:{redirecting.server_port}", f"port:{silent.getsockname()[1]}"
        other = Server(elsewhere, nowhere)
        try:
            other.fails(elsewhere, "no page", {"expect": "Hello"})
            started = time.time()
            other.fails(nowhere, "no answer in 3 s", {"expect": "Hello"})
            assert time.time() - started < 5
        finally:
            other.close()
    finally:
        server.close()
        stop(chromium)
print("PASS electron")
