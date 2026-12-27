#!/usr/bin/env python3
"""The browser that deskqa starts itself, against pages served here. Needs no permission and leaves the screen alone."""
import http.server, json, os, signal, subprocess, tempfile, threading, time
from pathlib import Path
from client import Server, deskqa

HEAD = "<!doctype html><meta charset=utf-8><script>const say = text => document.getElementById('said').textContent = text</script>"
PAGES = {
    "/": HEAD + """<title>Shop</title><p id=said>welcome</p>
        <button onclick="say('first edited')">Edit</button><button onclick="say('second edited')">Edit</button>
        <button onclick="this.nextElementSibling.remove()">Fewer</button><button onclick="say('third edited')">Edit</button>
        <button onclick="fetch('/slow').then(a => a.text()).then(say)">Load</button>
        <button onclick="alert('Hello there'); say('after the alert')">Greet</button>
        <button onclick="say('confirmed ' + confirm('Really?'))">Question</button>
        <button onclick="setTimeout(() => { throw new Error('broken on purpose') })">Break</button>
        <button onclick="console.error('logged on purpose', 7)">Log</button>
        <button onclick="fetch('/missing')">Miss</button>
        <a href=/second>Next page</a> <a href=/second target=_blank>New tab</a> <a href=/frames>Frames</a>
        <a href=/second>Twice</a> <a href=/second>Twice</a> <a href=/second>Apart</a> <a href=/frames>Apart</a>
        <button onclick="setTimeout(() => window.open('/second'), 700)">Later tab</button>
        <input type=number aria-label=Pieces value=1 oninput="say(this.value + ' pieces')"><button role=menuitemradio>Sort by price</button>
        <form action=/second><input aria-label=Query name=q></form>""",
    "/second": HEAD + "<title>Second</title><p id=said>second page</p><button onclick='window.close()'>Shut</button><a href=/>Back home</a>",
    "/frames": HEAD + """<title>Frames</title><p id=said>outside</p>
        <iframe src=/inner style="border:5px solid;margin:20px;width:500px;height:260px"></iframe>
        <iframe src="OTHER/inner" style="border:7px solid;margin:30px;width:500px;height:260px"></iframe>
        <div style="position:relative;width:320px"><iframe src="OTHER/plain" style="width:300px;height:80px"></iframe><div style="position:absolute;inset:0" class=lid></div></div>
        <iframe src=/plain style="display:none"></iframe>""",
    "/inner": HEAD + """<p id=said>inside HOST</p><button onclick="say('pressed in HOST')">Press HOST</button>
        <input aria-label="Field HOST" oninput="say('wrote ' + this.value)" onkeydown="if (event.key == 'Enter') say('entered in HOST')">
        <iframe src=/deep style="width:300px;height:60px"></iframe>
        <div style="height:900px"></div><button onclick="say('low in HOST'); scrollTo(0, 0)">Low HOST</button>""",
    "/deep": HEAD + "<p id=said style='margin:0'>deep</p><button onclick=\"say('deep pressed in HOST')\">Deep HOST</button>",
    "/plain": HEAD + "<p id=said>plain</p><button onclick=\"say('hidden pressed')\">Under HOST</button>",
}


class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path, host = self.path.split("?")[0], self.headers["Host"].split(":")[0]
        if path == "/slow":
            time.sleep(0.8)
        text = "slow answer" if path == "/slow" else PAGES.get(path, "").replace("OTHER", f"http://localhost:{self.server.server_port}").replace("HOST", host)
        self.send_response(200 if text else 404)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(text.encode())

    def log_message(self, *_):
        pass


site = http.server.ThreadingHTTPServer(("", 0), Site)
threading.Thread(target=site.serve_forever, daemon=True).start()
home = f"http://127.0.0.1:{site.server_port}"


# Profiles go here, where none of another run is counted.
temporary = tempfile.TemporaryDirectory()
os.environ["TMPDIR"] = temporary.name + "/"


def profiles():
    return list(Path(temporary.name).glob("deskqa-*"))


def scenario(folder, *steps, **more):
    file = Path(folder) / "scenario.json"
    file.write_text(json.dumps({"url": home, "steps": list(steps), **more}))
    return file


server = Server("browser")
app = "browser"
try:
    assert app in server.call("apps")[1][0]["text"]
    server.fails(app, "only http and https", {"url": "file:///etc/hosts"})
    server.fails(app, "could not open", {"url": "http://127.0.0.1:9/"})
    text = server.passes(app, {"url": home}, {"expect": "welcome"})
    assert "read by: browser" in text or "+ text  welcome" in text, text

    # Controls with the same name have numbers, and a number holds only as long as their count.
    look = server.call("look", app=app)[1][0]["text"]
    assert '"Shop"' in look and "Edit #1 of 3" in look and "Edit #3 of 3" in look and "\nButton  Edit\n" not in look, look
    server.fails(app, "3 controls are called", {"click": "Edit"})
    text = server.passes(app, {"click": "Edit #2 of 3"})
    assert "- text  welcome" in text and "+ text  second edited" in text and "Next page" not in text, text
    assert "nothing in the window changed" in server.passes(app, {"click": "Edit #2 of 3"})
    server.fails(app, "there are now 2 controls called", {"click": "Fewer"}, {"click": "Edit #2 of 3"})

    server.passes(app, {"click": "Twice"}, {"expect": "second page"}, {"url": home})   # both go to one place
    server.fails(app, "2 controls are called", {"click": "Apart"})

    server.passes(app, {"replace": "12", "into": "Pieces"}, {"expect": "12 pieces"}, {"click": "Sort by price"})

    # Waiting for the page: no expect is needed, and nothing is waited for when nothing happens.
    text = server.passes(app, {"click": "Load"})
    assert "+ text  slow answer" in text, text

    # What the page complains of, and dialogs that would hold it up.
    text = server.passes(app, {"click": "Greet"}, {"expect": "after the alert"}, {"click": "Question"}, {"expect": "confirmed false"})
    assert 'alert "Hello there" was answered with OK' in text and 'confirm "Really?" was answered with Cancel' in text, text
    text = server.passes(app, {"click": "Break"}, {"click": "Log"}, {"click": "Miss"})
    assert "broken on purpose" in text and "console error: logged on purpose 7" in text and "404" in text and "/missing" in text, text
    assert "reported" not in server.passes(app, {"key": "a"}), "a complaint must be told once"

    # Going about: a link, a path, a form, a new tab now and later, and back when it is closed.
    server.passes(app, {"click": "Next page"}, {"expect": "second page"}, {"url": "/"}, {"expect": "welcome"},
                  {"type": "tea", "into": "Query"}, {"key": "return"}, {"expect": "second page"}, {"click": "Back home"}, {"expect": "welcome"})
    server.passes(app, {"click": "New tab"}, {"expect": "second page"}, {"click": "Shut"}, {"expect": "welcome"})
    server.passes(app, {"click": "Later tab"}, {"expect": "second page"}, {"click": "Shut"}, {"expect": "welcome"})

    # Frames: of this site, of another one, and one in the other.
    server.passes(app, {"click": "Frames"}, {"expect": "outside"})
    for host in "127.0.0.1", "localhost":
        server.passes(app, {"expect": f"inside {host}"}, {"click": f"Press {host}"}, {"expect": f"pressed in {host}"},
                      {"type": "zażółć", "into": f"Field {host}"}, {"expect": "wrote zażółć"}, {"key": "return"}, {"expect": f"entered in {host}"},
                      {"replace": "nowe", "into": f"Field {host}"}, {"expect": "wrote nowe"},
                      {"click": f"Deep {host}"}, {"expect": f"deep pressed in {host}"}, {"click": f"Low {host}"}, {"expect": f"low in {host}"})
        server.passes(app, {"scroll": "down", "in": f"Press {host}"}, {"scroll": "down", "in": f"Low {host}", "until": f"Low {host}"})
    look = server.call("look", app=app)[1][0]["text"]
    assert "Under localhost" in look and "Under 127.0.0.1" not in look, look
    server.fails(app, 'covered by div "lid"', {"click": "Under localhost"})
    server.fails(app, "did not appear", {"expect": "hidden pressed"})
    browsers = subprocess.run(["pgrep", "-P", str(server.process.pid)], capture_output=True, text=True).stdout.split()
    assert len(browsers) == 1, browsers

    # A browser that was quit is started again.
    os.kill(int(browsers[0]), signal.SIGKILL)
    time.sleep(0.5)
    server.passes(app, {"url": home}, {"expect": "welcome"})
finally:
    server.process.stdin.close()
    assert server.process.wait(10) == 0

with tempfile.TemporaryDirectory() as folder:
    def run(*arguments):
        return subprocess.run([deskqa, *arguments], capture_output=True, text=True, timeout=60)

    file = scenario(folder, {"click": "Break"}, {"click": "Next page"}, {"expect": "second page"})
    result = run("--changes", file)
    assert result.returncode == 0 and "broken on purpose" in result.stdout and "most of the window changed; now:" in result.stdout and "Back home" in result.stdout, result
    result = run(file)
    assert result.returncode == 0 and "reported" not in result.stdout, result
    report = json.loads(run("--json", file).stdout)["scenarios"][0]
    assert report["readBy"] == "browser" and "broken on purpose" in report["page"][0], report
    result = run(scenario(folder, {"click": "Break"}, {"click": "Nothing"}))
    assert result.returncode == 1 and "broken on purpose" in result.stdout, result
    assert not profiles(), "a profile was left behind"
    result = run("--list", home)
    assert result.returncode == 0 and "Edit #3 of 3" in result.stdout, result

    # Stopped in the middle, it takes its browser along.
    process = subprocess.Popen([deskqa, scenario(folder, *[{"scroll": "down"}] * 100)], stdout=subprocess.PIPE, text=True)
    process.stdout.readline()
    assert profiles()
    process.send_signal(signal.SIGINT)
    assert process.wait(10) == 130
    assert not profiles(), "a profile was left behind"
    # Nobody reads its output any more.
    process = subprocess.Popen([deskqa, scenario(folder, *[{"scroll": "down"}] * 100)], stdout=subprocess.PIPE, text=True)
    process.stdout.readline()
    process.stdout.close()
    process.wait(10)
    assert not profiles(), "a profile was left behind"
    # Killed outright, the next one cleans up.
    process = subprocess.Popen([deskqa, file], stdout=subprocess.PIPE, text=True)
    process.stdout.readline()
    process.kill()
    process.wait(10)
    assert profiles()
    assert run("--list", home).returncode == 0
    time.sleep(0.2)
assert not profiles(), "a profile was left behind"
assert temporary.name not in subprocess.run(["ps", "-axo", "command"], capture_output=True, text=True).stdout, "a browser was left behind"
print("PASS browser")
