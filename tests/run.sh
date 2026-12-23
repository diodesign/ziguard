#!/usr/bin/env bash
# ziguard drift-prevention self-test entrypoint.
#
# Checks host prerequisites and delegates execution to tests/runner.py, which
# reads declarative cases from tests/cases.json and cleans up its ephemeral
# temporary directory on exit.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

for tool in zig goto-cc cbmc python3 timeout; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "ERROR: required tool '$tool' not found in PATH" >&2
        exit 1
    fi
done

python3 "${SCRIPT_DIR}/runner.py" "$@"
