#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
CLI="$ROOT/bin/macikev2"

output=$($CLI version)
[ "$output" = "macikev2 0.2.0" ]

$CLI help | grep -q 'users add NAME'
$CLI help | grep -q 'status \[--json\]'
$CLI help | grep -q 'export-profile'

json=$($CLI status --json)
printf '%s\n' "$json" | grep -Eq '^\{"installed":(true|false),'
printf '%s\n' "$json" | grep -q '"online_clients":'
printf '%s\n' "$json" | grep -q '"default_interface":'

if $CLI does-not-exist >/dev/null 2>&1; then
  echo "unknown command unexpectedly succeeded" >&2
  exit 1
fi

echo "test_cli: ok"
