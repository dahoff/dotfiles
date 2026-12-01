#!/usr/bin/env bash
# test-apps.sh - Tests for the apps launcher script (apps/scripts/files/apps)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "======================================"
echo "apps launcher tests"
echo "======================================"
echo

if ! command -v python3 >/dev/null; then
    echo "python3 not found: skipping apps launcher tests"
    exit 0
fi

python3 -I "$SCRIPT_DIR/apps_test.py" -v
