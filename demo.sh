#!/bin/bash
# Open the fixture app and run a scenario against it. Start it from a terminal that has Accessibility.
# ./demo.sh [deskqa arguments]; default: scenarios/fixture.json
set -euo pipefail
cd "$(dirname "$0")"
fixture=.build/release/DeskqaFixture
[ -x "$fixture" ] && [ -x .build/release/deskqa ] || { echo "not built yet: run ./setup.sh" >&2; exit 1; }
! pgrep -xq DeskqaFixture || { echo "DeskqaFixture is already running; quit it first" >&2; exit 1; }
log=$(mktemp "${TMPDIR:-/tmp}/deskqa.XXXXXX")   # the model's library talks a lot; shown only after a failure
"$fixture" 2>/dev/null & app=$!
trap 'kill $app 2>/dev/null; wait $app 2>/dev/null || true; rm -f "$log"' EXIT
sleep 1
[ $# -gt 0 ] || set -- scenarios/fixture.json
.build/release/deskqa "$@" 2>"$log" || { code=$?; tail -5 "$log" >&2; exit $code; }
