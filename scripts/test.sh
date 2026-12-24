#!/bin/bash
# Run package tests. With Command Line Tools only, the Swift Testing macro plugin needs an explicit path.
set -euo pipefail
cd "$(dirname "$0")/.."
P=/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
ARGS=()
if [[ "$(xcode-select -p)" == *CommandLineTools* && -d $P ]]; then ARGS=(-Xswiftc -plugin-path -Xswiftc "$P"); fi
exec swift test -j "${JOBS:-4}" ${ARGS[@]+"${ARGS[@]}"} "$@"
