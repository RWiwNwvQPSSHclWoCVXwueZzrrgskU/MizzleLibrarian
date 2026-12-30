#!/bin/bash
# Tests everything that has no window. It makes its own files in a temporary folder and never touches your music.
set -euo pipefail
cd "$(dirname "$0")"
OUT="$(mktemp -d)/checks"
swiftc -O -swift-version 5 Names.swift Songs.swift Checks.swift Cue.swift Split.swift Lists.swift Checks/main.swift -o "$OUT"
"$OUT"
