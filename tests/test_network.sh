#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
MACIKEV2_LIB="$ROOT/lib/macikev2.sh"
# shellcheck disable=SC1090,SC1091
. "$MACIKEV2_LIB"

[ "$(ipv4_cidr 192.168.8.171 0xffffff00)" = "192.168.8.0/24" ]
[ "$(ipv4_cidr 10.20.31.5 0xffff0000)" = "10.20.0.0/16" ]

split=$(split_cidr 192.168.8.0/24)
[ "$split" = "192.168.8.0/25
192.168.8.128/25" ]

split=$(split_cidr 10.20.0.0/16)
[ "$split" = "10.20.0.0/17
10.20.128.0/17" ]

echo "test_network: ok"
