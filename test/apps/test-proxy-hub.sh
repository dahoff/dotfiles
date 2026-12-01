#!/usr/bin/env bash
# test-proxy-hub.sh - Tests for proxy-hub (apps/scripts/files/proxy-hub)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "======================================"
echo "proxy-hub tests"
echo "======================================"
echo

if ! command -v python3 >/dev/null; then
    echo "python3 not found: skipping proxy-hub tests"
    exit 0
fi

python3 -I "$SCRIPT_DIR/proxy_hub_test.py" -v
