"""A small MCP client for the tests."""
import json, select, subprocess, time
from pathlib import Path

root = Path(__file__).resolve().parent.parent
deskqa = root / ".build/release/deskqa"


class Server:
    def __init__(self, *allowed):
        self.id = 0
        self.process = subprocess.Popen([deskqa, "--mcp", *allowed], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.ask("initialize", protocolVersion="2025-06-18", capabilities={}, clientInfo={"name": "test", "version": "1"})
        self.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}))

    def write(self, line):
        self.process.stdin.write(line.encode() + b"\n")
        self.process.stdin.flush()

    def read(self, seconds=90):   # the first text recognition after a restart takes half a minute
        # Only one reply is ever on its way, so nothing hides in Python's buffer.
        if not select.select([self.process.stdout], [], [], seconds)[0]:
            self.process.kill()
            raise AssertionError(f"no reply in {seconds} s")
        line = self.process.stdout.readline()
        assert line, "the server ended"
        return json.loads(line)

    def raw(self, message):
        """The reply to one line, sent as it is."""
        self.write(message if isinstance(message, str) else json.dumps(message))
        return self.read()

    def ask(self, method, **params):
        self.id += 1
        reply = self.raw({"jsonrpc": "2.0", "id": self.id, "method": method, "params": params})
        assert reply["id"] == self.id and "result" in reply, reply
        return reply["result"]

    def call(self, tool, **arguments):
        started = time.time()
        result = self.ask("tools/call", name=tool, arguments=arguments)
        print(f"{tool}: {'error' if result['isError'] else 'ok'} in {(time.time() - started) * 1000:.0f} ms", flush=True)
        return result["isError"], result["content"]

    def act(self, app, *steps, **more):
        failed, content = self.call("act", app=app, steps=list(steps), **more)
        return failed, content[0]["text"]

    def passes(self, app, *steps, **more):
        failed, text = self.act(app, *steps, **more)
        assert not failed, text
        return text

    def fails(self, app, words, *steps, **more):
        failed, text = self.act(app, *steps, **more)
        assert failed and words in text, f"wanted a failure with {words!r}, got: {text}"
        return text

    def close(self):
        self.process.stdin.close()
        assert self.process.wait(5) == 0


def stop(process):
    process.terminate()
    try:
        process.wait(5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
