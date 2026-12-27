#!/bin/bash
# ./setup.sh          build; enough for every step but `ask`
# ./setup.sh --model  also get the local model for `ask` (3.2 GB)
set -euo pipefail
cd "$(dirname "$0")"
case "$#:${1:-}" in 0: | 1:--model) ;; *) echo "usage: ./setup.sh [--model]" >&2; exit 2 ;; esac

swift build -c release
[ "${1:-}" != --model ] || ./deskqa-model
