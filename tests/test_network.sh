#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
MACIKEV2_LIB="$ROOT/lib/macikev2.sh"
# shellcheck disable=SC1090,SC1091
. "$MACIKEV2_LIB"

[ "$(ipv4_cidr 192.168.50.17 0xffffff00)" = "192.168.50.0/24" ]
[ "$(ipv4_cidr 10.20.31.5 0xffff0000)" = "10.20.0.0/16" ]

split=$(split_cidr 192.168.50.0/24)
[ "$split" = "192.168.50.0/25
192.168.50.128/25" ]

split=$(split_cidr 10.20.0.0/16)
[ "$split" = "10.20.0.0/17
10.20.128.0/17" ]

tailscale=$(cat <<'EOF' | tailscale_ipv4_addresses --stdin
utun3: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1280
        inet 100.100.50.25 --> 100.100.50.25 netmask 0xffffffff
EOF
)
[ "$tailscale" = "100.100.50.25" ]

echo "test_network: ok"
