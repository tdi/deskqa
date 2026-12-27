#!/usr/bin/env python3
"""The MCP server's protocol and the command line. Touches no app."""
import json, os, re, subprocess, tempfile
from pathlib import Path
from client import Server, deskqa, root

for wrong in [[], [""], ["port:0"], ["port:70000"], ["port:x"], ["--allow-risky"], ["--nope", "a"]]:
    result = subprocess.run([deskqa, "--mcp", *wrong], capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=10)
    assert result.returncode == 2 and result.stderr and not result.stdout, (wrong, result)



def run(*arguments, **environment):
    return subprocess.run([deskqa, *arguments], capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=20, env={**os.environ, **environment})


version = run("--version").stdout.strip()
assert version and f"## {version}" in (deskqa.parent.parent.parent / "CHANGELOG.md").read_text(), "the changelog must have this version"
assert run("--help").returncode == 0 and "--doctor" in run("--help").stdout and run().returncode == 2 and run("--nope").returncode == 2
assert run("--doctor").returncode in (0, 1) and "Accessibility" in run("--doctor").stdout

# A run that cannot start, for people and as JSON; and what a secret step needs.
with tempfile.TemporaryDirectory() as folder:
    scenario = Path(folder) / "one.json"
    scenario.write_text('{"port": 9, "steps": [{"secret": "DESKQA_TEST", "into": "a"}]}')
    assert "DESKQA_TEST is not set" in run(scenario).stderr
    result = run("--json", scenario, DESKQA_TEST="hunter2")
    report = json.loads(result.stdout)
    assert result.returncode == 2 and report["passed"] is False and "port 9" in report["error"] and report["scenarios"] == [], result
    tree = Path(folder) / "tree.txt"
    tree.write_text("AXTextField|a\nAXButton|Search\n")
    dry = run("--dry", tree, scenario, DESKQA_TEST="hunter2")
    assert dry.returncode == 0 and "type the secret DESKQA_TEST into a" in dry.stdout and "hunter2" not in dry.stdout, dry
    # Every example in the documents must be one that the program takes.
    for document in "README.md", "skills/deskqa/SKILL.md":
        text = (root / document).read_text()
        steps = [json.loads(one) for one in re.findall(r'(?m)^(?:\| `)?(\{ "(?!app|port)(?!url": "http)[^`\n]*\})(?:` \|.*)?$', text)]
        whole = [json.loads(one) for one in re.findall(r'```json\n(\{ *\n? *"(?:app|port|url)".*?)```', text, re.S)]
        assert whole and steps, document
        for example in whole + [{"app": "a", "steps": [one]} for one in steps]:
            scenario.write_text(json.dumps(example))
            taken = run("--dry", tree, scenario, TEST_PASSWORD="hunter2")
            assert taken.returncode == 0, (document, example, taken.stderr)
        print(f"{document}: {len(whole)} scenarios and {len(steps)} steps are valid")
    scenario.write_text('{"port": 9, "steps": [{"click": "Serch"}]}')
    assert 'the nearest is "Search"' in run("--dry", tree, scenario).stdout

server = Server("DeskqaFixture", "port:9")
try:
    def error(message):
        reply = server.raw(message)
        return reply["error"]["code"], reply["id"]

    assert error("{not json") == (-32700, None)
    assert error("[]") == (-32600, None)
    assert error("true") == (-32600, None)
    assert error("{}") == (-32600, None)
    for wrong in [None, True, {}, [], ]:
        assert error({"jsonrpc": "2.0", "id": wrong, "method": "ping"}) == (-32600, None), wrong
    assert error({"jsonrpc": "2.0", "id": 5}) == (-32600, 5)
    assert error({"jsonrpc": "2.0", "id": 5, "method": 7}) == (-32600, 5)
    assert error({"jsonrpc": "2.0", "id": 5, "method": "nope"}) == (-32601, 5)
    assert error({"jsonrpc": "2.0", "id": 5, "method": "ping", "params": []}) == (-32602, 5)
    assert error({"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "nope"}}) == (-32602, 5)
    assert error({"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "look", "arguments": []}}) == (-32602, 5)
    server.write("")   # nothing comes back, or the next reply is not to this ping
    assert server.raw({"jsonrpc": "2.0", "id": "a", "method": "ping"}) == {"jsonrpc": "2.0", "id": "a", "result": {}}
    assert server.ask("initialize", protocolVersion="2024-11-05")["protocolVersion"] == "2024-11-05"
    assert server.ask("initialize", protocolVersion="1999-01-01")["protocolVersion"] == "2025-11-25"
    assert [tool["name"] for tool in server.ask("tools/list")["tools"]] == ["apps", "look", "act"]

    app = "DeskqaFixture"
    server.fails(app, "steps is missing")
    # All steps are checked before the first one runs, even before the app is looked for.
    server.fails(app, "step 2: a step is exactly one of", {"key": "a"}, {"click": "a", "expect": "b"})
    server.fails(app, "step 1: \"expect\" is empty", {"expect": ""})
    server.fails(app, "unknown modifier", {"key": "hyper+q"})
    server.fails(app, "only in a scenario file", {"secret": "HOME", "into": "a"})
    server.fails("Finder", "not allowed", {"key": "a"})
    server.fails("port:10", "not allowed", {"key": "a"})
    server.fails("port:9", "nothing to test on port 9", {"key": "a"})
    server.fails("port:99999", "is not a port", {"key": "a"})
    assert "screen goes only" in server.call("look", app="port:9", screen=True)[1][0]["text"]
    assert "true or false" in server.call("look", app=app, screen="yes")[1][0]["text"]
    assert "no argument" in server.call("look", app=app, picture=True)[1][0]["text"]
finally:
    server.close()
print("PASS protocol")
