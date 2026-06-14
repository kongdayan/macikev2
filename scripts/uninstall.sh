#!/bin/sh
# Backward-compatible entry point. Prefer: ./bin/macikev2 uninstall
set -eu

PROJECT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
exec "$PROJECT_DIR/bin/macikev2" uninstall "$@"
