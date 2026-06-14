#!/bin/sh
# Backward-compatible entry point. Prefer: ./bin/macikev2 install
set -eu

PROJECT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
USERNAME=${1:-vpnuser}
exec "$PROJECT_DIR/bin/macikev2" install --username "$USERNAME"
