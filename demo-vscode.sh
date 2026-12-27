#!/bin/bash
# Run deskqa against a separate VS Code with an empty profile. Works over SSH and with a locked screen.
# ./demo-vscode.sh [deskqa arguments]; default: scenarios/vscode.json
set -euo pipefail
cd "$(dirname "$0")"
code="/Applications/Visual Studio Code.app/Contents/MacOS/Code"
[ -x "$code" ] || { echo "needs Visual Studio Code in /Applications" >&2; exit 1; }
[ -x .build/release/deskqa ] || { echo "not built yet: run ./setup.sh" >&2; exit 1; }
! nc -z 127.0.0.1 9333 2>/dev/null || { echo "port 9333 is in use; the steps would go to that app" >&2; exit 1; }
profile=$(mktemp -d "${TMPDIR:-/tmp}/deskqa.XXXXXX")   # short: VS Code puts a socket in it
"$code" --remote-debugging-port=9333 \
  --user-data-dir="$profile/d" --extensions-dir="$profile/e" --disable-updates \
  --disable-backgrounding-occluded-windows --disable-renderer-backgrounding >"$profile/log" 2>&1 & app=$!
trap 'kill $app 2>/dev/null; wait $app 2>/dev/null || true; rm -rf "$profile"' EXIT
ready=
for _ in $(seq 40); do
  if curl -s -m 1 http://127.0.0.1:9333/json/list | grep '"type": "page"' >/dev/null; then ready=1; break; fi
  kill -0 $app 2>/dev/null || break
  sleep 0.5
done
[ -n "$ready" ] || { echo "VS Code did not start:" >&2; tail -5 "$profile/log" >&2; exit 1; }
sleep 4   # the workbench draws after the page exists
[ $# -gt 0 ] || set -- scenarios/vscode.json
.build/release/deskqa "$@" 2>"$profile/out" || { code=$?; tail -5 "$profile/out" >&2; exit $code; }
