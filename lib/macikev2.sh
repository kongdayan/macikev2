#!/bin/sh

VERSION="0.2.0"
STATE_DIR=${MACIKEV2_STATE_DIR:-/var/db/macikev2}
CONFIG_FILE="$STATE_DIR/config"
ANCHOR_NAME="com.apple/macikev2"
ANCHOR_FILE=${MACIKEV2_ANCHOR_FILE:-/etc/pf.anchors/macikev2}
SERVER_LABEL="io.macikev2.server"
ROUTING_LABEL="io.macikev2.routing"
SERVER_PLIST="/Library/LaunchDaemons/$SERVER_LABEL.plist"
ROUTING_PLIST="/Library/LaunchDaemons/$ROUTING_LABEL.plist"
INSTALL_ROOT=${MACIKEV2_INSTALL_ROOT:-/usr/local/libexec/macikev2}
CLI_LINK=${MACIKEV2_CLI_LINK:-/usr/local/bin/macikev2}
LEGACY_STATE_DIR="/var/db/ikev2-local"

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  BOLD=$(printf '\033[1m')
  GREEN=$(printf '\033[32m')
  YELLOW=$(printf '\033[33m')
  RED=$(printf '\033[31m')
  RESET=$(printf '\033[0m')
else
  BOLD=''
  GREEN=''
  YELLOW=''
  RED=''
  RESET=''
fi

say() { printf '%s\n' "$*"; }
info() { printf '%s==>%s %s\n' "$GREEN" "$RESET" "$*"; }
warn() { printf '%sWarning:%s %s\n' "$YELLOW" "$RESET" "$*" >&2; }
die() { printf '%sError:%s %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }

usage() {
  cat <<EOF
${BOLD}macikev2 $VERSION${RESET} - friendly IKEv2/IPsec server management for macOS

Usage: macikev2 <command> [options]

Commands:
  install            Interactively install or update the server
  uninstall          Remove macikev2 and restore system settings
  status [--json]    Show service, tunnel, route, and client status
  doctor             Diagnose common configuration and routing problems
  users list         List configured users and online leases
  users add NAME     Add a user (generates a password by default)
  users passwd NAME  Change a user's password
  users remove NAME  Remove a user
  export-ca [PATH]   Export the CA certificate for client devices
  export-profile [NAME] [PATH] Export a .sswan profile for strongSwan Android app
  logs [-f]          Show or follow the strongSwan log
  restart            Restart the IKEv2 service
  refresh            Refresh LAN routes and outbound NAT
  version            Print the version
  help               Show this help

Install options:
  --username NAME       Initial username (default: vpnuser)
  --remote-id NAME      Certificate remote ID (default: vpn.home.arpa)
  --pool CIDR           Client address pool (default: 10.77.0.0/24)
  --dns ADDR,ADDR       DNS servers (default: 1.1.1.1,8.8.8.8)
  --password-stdin      Read the initial password from standard input
  -y, --yes             Accept defaults without confirmation

Examples:
  macikev2 install
  macikev2 users add alice
  macikev2 status
  macikev2 doctor
EOF
}

detect_prefix() {
  if [ -n "${MACIKEV2_PREFIX:-}" ]; then
    printf '%s\n' "$MACIKEV2_PREFIX"
  elif command -v brew >/dev/null 2>&1; then
    brew --prefix
  elif [ -x /opt/homebrew/bin/ipsec ]; then
    printf '%s\n' /opt/homebrew
  elif [ -x /usr/local/bin/ipsec ]; then
    printf '%s\n' /usr/local
  else
    printf '%s\n' /opt/homebrew
  fi
}

config_get() {
  key=$1
  [ -r "$CONFIG_FILE" ] || return 1
  sed -n "s/^${key}=//p" "$CONFIG_FILE" | head -n 1
}

validate_username() {
  case $1 in
    ''|*[!A-Za-z0-9_.-]*) die "Username may contain only letters, digits, dot, underscore, and dash." ;;
  esac
}

validate_remote_id() {
  case $1 in
    ''|*[!A-Za-z0-9_.:-]*) die "Remote ID contains unsupported characters." ;;
  esac
}

validate_cidr() {
  case $1 in
    *.*.*.*/*) ;;
    *) die "Expected an IPv4 CIDR, for example 10.77.0.0/24." ;;
  esac
  prefix=${1#*/}
  case $prefix in ''|*[!0-9]*) die "Invalid CIDR prefix: $1" ;; esac
  [ "$prefix" -ge 16 ] && [ "$prefix" -le 30 ] || die "VPN pool prefix must be between /16 and /30."
}

validate_dns() {
  case $1 in
    ''|*[!0-9.,]*) die "DNS must be a comma-separated list of IPv4 addresses." ;;
  esac
}

validate_password() {
  [ "${#1}" -ge 12 ] || die "Password must contain at least 12 characters."
  case $1 in
    *\"*|*\\*) die "Password cannot contain quotes or backslashes." ;;
  esac
  case $1 in *'
'*) die "Password cannot contain newlines." ;; esac
}

random_password() {
  openssl rand -base64 30 | tr -dc 'A-Za-z0-9' | cut -c1-24
}

confirm() {
  prompt=$1
  default=${2:-no}
  if [ "$default" = yes ]; then suffix='[Y/n]'; else suffix='[y/N]'; fi
  printf '%s %s ' "$prompt" "$suffix" >&2
  IFS= read -r answer || answer=
  [ -n "$answer" ] || answer=$default
  case $answer in y|Y|yes|YES|Yes) return 0 ;; *) return 1 ;; esac
}

need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    info "Administrator access is required. macOS may ask for your password."
    exec sudo "$0" "$@"
  fi
}

require_macos() {
  [ "$(uname -s)" = Darwin ] || die "macikev2 supports macOS only."
}

active_lan_records() {
  ifconfig -l | tr ' ' '\n' | awk '/^en[0-9]+$/' | while IFS= read -r interface; do
    line=$(ifconfig "$interface" 2>/dev/null | awk '/inet / { print $2, $4; exit }')
    [ -n "$line" ] || continue
    ip=${line%% *}
    mask=${line#* }
    case $ip in 127.*|169.254.*) continue ;; esac
    cidr=$(ipv4_cidr "$ip" "$mask")
    printf '%s|%s|%s\n' "$interface" "$ip" "$cidr"
  done
}

tailscale_ipv4_addresses() {
  if [ "${1:-}" = --stdin ]; then cat; else ifconfig; fi | awk '
    /flags=/ { interface=$1; sub(/:$/, "", interface) }
    interface ~ /^utun[0-9]+$/ && /inet / && $2 ~ /^100\./ {
      split($2, octets, ".")
      if (octets[1] == 100 && octets[2] >= 64 && octets[2] <= 127) print $2
    }
  '
}

ipv4_cidr() {
  ip=$1
  hex=${2#0x}
  old_ifs=$IFS; IFS=.
  # shellcheck disable=SC2086
  set -- $ip
  IFS=$old_ifs
  ip_int=$((($1 << 24) + ($2 << 16) + ($3 << 8) + $4))
  mask_int=$((0x$hex))
  network=$((ip_int & mask_int))
  prefix=0; value=$mask_int
  while [ "$value" -ne 0 ]; do prefix=$((prefix + (value & 1))); value=$((value >> 1)); done
  printf '%s.%s.%s.%s/%s\n' \
    $(((network >> 24) & 255)) $(((network >> 16) & 255)) \
    $(((network >> 8) & 255)) $((network & 255)) "$prefix"
}

split_cidr() {
  cidr=$1; ip=${cidr%/*}; prefix=${cidr#*/}
  [ "$prefix" -lt 31 ] || { printf '%s\n' "$cidr"; return; }
  old_ifs=$IFS; IFS=.
  # shellcheck disable=SC2086
  set -- $ip
  IFS=$old_ifs
  base=$((($1 << 24) + ($2 << 16) + ($3 << 8) + $4))
  child=$((prefix + 1)); step=$((1 << (32 - child)))
  second=$((base + step))
  printf '%s/%s\n' "$ip" "$child"
  printf '%s.%s.%s.%s/%s\n' \
    $(((second >> 24) & 255)) $(((second >> 16) & 255)) \
    $(((second >> 8) & 255)) $((second & 255)) "$child"
}

install_dependency() {
  prefix=$(detect_prefix)
  [ -x "$prefix/bin/ipsec" ] && [ -x "$prefix/bin/pki" ] && return
  [ "$(id -u)" -ne 0 ] || die "strongSwan is missing. Install it as your normal user with: brew install strongswan"
  command -v brew >/dev/null 2>&1 || die "Homebrew is required. Install it from https://brew.sh first."
  if [ "${ASSUME_YES:-0}" != 1 ] && ! confirm "strongSwan is not installed. Install it with Homebrew?" yes; then
    die "strongSwan is required."
  fi
  brew install strongswan
}

write_config() {
  remote_id=$1 pool=$2 dns=$3 lan_records=$4 legacy_migrated=${5:-0}
  lan_cidrs=$(printf '%s\n' "$lan_records" | awk -F'|' 'NF == 3 { if (out) out=out","$3; else out=$3 } END { print out }')
  lan_ips=$(printf '%s\n' "$lan_records" | awk -F'|' 'NF == 3 { if (out) out=out","$2; else out=$2 } END { print out }')
  cat > "$CONFIG_FILE" <<EOF
REMOTE_ID=$remote_id
POOL=$pool
DNS=$dns
LAN_CIDRS=$lan_cidrs
LAN_IPS=$lan_ips
LEGACY_MIGRATED=$legacy_migrated
EOF
  chmod 600 "$CONFIG_FILE"
}

write_ipsec_config() {
  etc=$1 remote_id=$2 pool=$3 dns=$4
  cat > "$etc/ipsec.conf" <<EOF
# managed by macikev2
config setup
  uniqueids=no

conn macikev2
  keyexchange=ikev2
  mobike=no
  fragmentation=yes
  forceencaps=yes
  dpdaction=clear
  dpddelay=30s
  rekey=no
  left=%any
  leftid=@$remote_id
  leftcert=macikev2-server.pem
  leftsendcert=always
  leftauth=pubkey
  leftsubnet=0.0.0.0/0
  right=%any
  rightid=%any
  rightauth=eap-mschapv2
  rightsourceip=$pool
  rightdns=$(printf '%s' "$dns" | tr ',' ',')
  eap_identity=%identity
  ike=aes256-sha256-modp2048,aes256-sha256-ecp384,aes256-sha256-ecp256,aes128-sha256-modp2048!
  esp=aes256-sha256,aes128-sha256!
  auto=add
EOF
}

backup_file() {
  source=$1 name=$2
  [ -f "$source" ] || return 0
  [ -f "$STATE_DIR/backups/$name" ] || cp "$source" "$STATE_DIR/backups/$name"
}

write_launchd() {
  ipsec=$1
  cat > "$SERVER_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$SERVER_LABEL</string>
  <key>ProgramArguments</key><array><string>$ipsec</string><string>start</string><string>--nofork</string></array>
  <key>KeepAlive</key><true/><key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>/var/log/macikev2.log</string>
  <key>StandardErrorPath</key><string>/var/log/macikev2.log</string>
</dict></plist>
EOF
  cat > "$ROUTING_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$ROUTING_LABEL</string>
  <key>ProgramArguments</key><array><string>$INSTALL_ROOT/bin/macikev2</string><string>_refresh</string></array>
  <key>RunAtLoad</key><true/><key>StartInterval</key><integer>30</integer>
  <key>StandardOutPath</key><string>/var/log/macikev2-routing.log</string>
  <key>StandardErrorPath</key><string>/var/log/macikev2-routing.log</string>
</dict></plist>
EOF
  chmod 644 "$SERVER_PLIST" "$ROUTING_PLIST"
}

install_runtime() {
  source_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
  mkdir -p "$INSTALL_ROOT/bin" "$INSTALL_ROOT/lib" "$(dirname "$CLI_LINK")"
  if [ -f "$source_root/bin/macikev2" ] && [ -f "$source_root/lib/macikev2.sh" ]; then
    cp "$source_root/bin/macikev2" "$INSTALL_ROOT/bin/macikev2"
    cp "$source_root/lib/macikev2.sh" "$INSTALL_ROOT/lib/macikev2.sh"
  fi
  chmod 755 "$INSTALL_ROOT/bin/macikev2" "$INSTALL_ROOT/lib/macikev2.sh"
  ln -sf "$INSTALL_ROOT/bin/macikev2" "$CLI_LINK"
}

command_install() {
  require_macos
  username=vpnuser remote_id=vpn.home.arpa pool=10.77.0.0/24 dns=1.1.1.1,8.8.8.8
  password=''
  password_stdin=0
  ASSUME_YES=0
  while [ $# -gt 0 ]; do
    case $1 in
      --username) [ $# -gt 1 ] || die "--username requires a value"; username=$2; shift 2 ;;
      --remote-id) [ $# -gt 1 ] || die "--remote-id requires a value"; remote_id=$2; shift 2 ;;
      --pool) [ $# -gt 1 ] || die "--pool requires a value"; pool=$2; shift 2 ;;
      --dns) [ $# -gt 1 ] || die "--dns requires a value"; dns=$2; shift 2 ;;
      --password-stdin) password_stdin=1; shift ;;
      -y|--yes) ASSUME_YES=1; shift ;;
      -h|--help) usage; return ;;
      *) die "Unknown install option: $1" ;;
    esac
  done
  export ASSUME_YES
  validate_username "$username"; validate_remote_id "$remote_id"; validate_cidr "$pool"; validate_dns "$dns"
  install_dependency
  if [ "$(id -u)" -ne 0 ]; then
    info "Administrator access is required."
    if [ "$password_stdin" -eq 1 ] && [ "$ASSUME_YES" -eq 1 ]; then
      exec sudo "$0" install --username "$username" --remote-id "$remote_id" --pool "$pool" --dns "$dns" --password-stdin --yes
    elif [ "$password_stdin" -eq 1 ]; then
      exec sudo "$0" install --username "$username" --remote-id "$remote_id" --pool "$pool" --dns "$dns" --password-stdin
    elif [ "$ASSUME_YES" -eq 1 ]; then
      exec sudo "$0" install --username "$username" --remote-id "$remote_id" --pool "$pool" --dns "$dns" --yes
    else
      exec sudo "$0" install --username "$username" --remote-id "$remote_id" --pool "$pool" --dns "$dns"
    fi
  fi
  prefix=$(detect_prefix); etc="$prefix/etc"; ipsec="$prefix/bin/ipsec"; pki="$prefix/bin/pki"
  [ -x "$ipsec" ] && [ -x "$pki" ] || die "strongSwan executables were not found under $prefix."
  existing_install=0
  grep -q '^# managed by macikev2$' "$etc/ipsec.secrets" 2>/dev/null && existing_install=1
  legacy_install=0
  grep -q '^# managed by ikev2-local$' "$etc/ipsec.secrets" 2>/dev/null && legacy_install=1
  if [ "$password_stdin" -eq 1 ]; then IFS= read -r password || true; fi
  if [ "$existing_install" -eq 0 ] && [ "$legacy_install" -eq 0 ] && [ -z "$password" ]; then password=$(random_password); fi
  [ -z "$password" ] || validate_password "$password"
  lan_records=$(active_lan_records)
  [ -n "$lan_records" ] || die "No active IPv4 LAN interface was found. Connect Wi-Fi or Ethernet first."

  say ""
  say "${BOLD}Installation summary${RESET}"
  say "  Remote ID:  $remote_id"
  say "  VPN pool:   $pool"
  say "  DNS:        $dns"
  printf '%s\n' "$lan_records" | awk -F'|' '{ printf "  LAN:        %s (%s, %s)\n", $2, $1, $3 }'
  if [ "$ASSUME_YES" -ne 1 ] && ! confirm "Continue with these settings?" yes; then exit 0; fi

  umask 077
  mkdir -p "$STATE_DIR/backups" "$etc/ipsec.d/cacerts" "$etc/ipsec.d/certs" "$etc/ipsec.d/private"
  if [ ! -f "$STATE_DIR/original-forwarding" ]; then
    if [ "$legacy_install" -eq 1 ] && [ -f "$LEGACY_STATE_DIR/original-forwarding" ]; then
      cp "$LEGACY_STATE_DIR/original-forwarding" "$STATE_DIR/original-forwarding"
    else
      sysctl -n net.inet.ip.forwarding > "$STATE_DIR/original-forwarding"
    fi
  fi
  backup_file "$etc/ipsec.conf" ipsec.conf
  backup_file "$etc/ipsec.secrets" ipsec.secrets
  write_config "$remote_id" "$pool" "$dns" "$lan_records" "$legacy_install"

  ca_key="$etc/ipsec.d/private/macikev2-ca-key.pem"
  ca_cert="$etc/ipsec.d/cacerts/macikev2-ca.pem"
  server_key="$etc/ipsec.d/private/macikev2-server-key.pem"
  server_cert="$etc/ipsec.d/certs/macikev2-server.pem"
  if [ "$legacy_install" -eq 1 ] && [ ! -f "$ca_key" ]; then
    info "Migrating the existing CA, server certificate, and users"
    cp "$etc/ipsec.d/private/ikev2-local-ca-key.pem" "$ca_key"
    cp "$etc/ipsec.d/cacerts/ikev2-local-ca.pem" "$ca_cert"
    cp "$etc/ipsec.d/private/ikev2-local-server-key.pem" "$server_key"
    cp "$etc/ipsec.d/certs/ikev2-local-server.pem" "$server_cert"
  fi
  if [ ! -f "$ca_key" ] || [ ! -f "$ca_cert" ]; then
    info "Creating a private certificate authority"
    "$pki" --gen --type rsa --size 3072 --outform pem > "$ca_key"
    "$pki" --self --ca --lifetime 3650 --in "$ca_key" --type rsa \
      --dn "CN=macikev2 Local CA" --outform pem > "$ca_cert"
  fi
  if [ "$legacy_install" -eq 0 ]; then
    info "Creating the server certificate"
    "$pki" --gen --type rsa --size 3072 --outform pem > "$server_key"
    san_args="--san $remote_id"
    for ip in $(printf '%s\n' "$lan_records" | awk -F'|' '{print $2}'); do san_args="$san_args --san $ip"; done
    for ip in $(tailscale_ipv4_addresses); do san_args="$san_args --san $ip"; done
    # shellcheck disable=SC2086
    "$pki" --pub --in "$server_key" --type rsa | "$pki" --issue --lifetime 1825 \
      --cacert "$ca_cert" --cakey "$ca_key" --dn "CN=$remote_id" $san_args \
      --flag serverAuth --flag ikeIntermediate --outform pem > "$server_cert"
  fi

  write_ipsec_config "$etc" "$remote_id" "$pool" "$dns"
  if [ "$legacy_install" -eq 1 ]; then
    awk '
      BEGIN { print "# managed by macikev2"; print ": RSA macikev2-server-key.pem" }
      $2 == ":" && $3 == "EAP" { print "# macikev2-user:" $1; print }
    ' "$etc/ipsec.secrets" > "$etc/ipsec.secrets.tmp"
    mv "$etc/ipsec.secrets.tmp" "$etc/ipsec.secrets"
  elif [ "$existing_install" -eq 0 ]; then
    cat > "$etc/ipsec.secrets" <<EOF
# managed by macikev2
: RSA macikev2-server-key.pem
# macikev2-user:$username
$username : EAP "$password"
EOF
  elif [ -n "$password" ]; then
    if grep -q "^# macikev2-user:$username$" "$etc/ipsec.secrets"; then
      awk -v user="$username" -v password="$password" '
        $0 == "# macikev2-user:" user { print; getline; print user " : EAP \"" password "\""; next }
        { print }
      ' "$etc/ipsec.secrets" > "$etc/ipsec.secrets.tmp"
      mv "$etc/ipsec.secrets.tmp" "$etc/ipsec.secrets"
    else
      printf '\n# macikev2-user:%s\n%s : EAP "%s"\n' "$username" "$username" "$password" >> "$etc/ipsec.secrets"
    fi
  fi
  chmod 600 "$etc/ipsec.secrets" "$ca_key" "$server_key"
  install_runtime
  write_launchd "$ipsec"

  launchctl bootout system/com.local.ikev2-server 2>/dev/null || true
  launchctl bootout system/com.local.ikev2-routing 2>/dev/null || true
  if [ "$legacy_install" -eq 1 ]; then
    pfctl -a com.apple/ikev2-local -F all 2>/dev/null || true
    [ -s "$LEGACY_STATE_DIR/pf-token" ] && pfctl -X "$(cat "$LEGACY_STATE_DIR/pf-token")" 2>/dev/null || true
    rm -f /Library/LaunchDaemons/com.local.ikev2-server.plist /Library/LaunchDaemons/com.local.ikev2-routing.plist
    rm -f /usr/local/libexec/ikev2-refresh-routing /etc/pf.anchors/ikev2-local
  fi
  launchctl bootout "system/$SERVER_LABEL" 2>/dev/null || true
  launchctl bootout "system/$ROUTING_LABEL" 2>/dev/null || true
  sysctl -w net.inet.ip.forwarding=1 >/dev/null
  command_refresh_internal
  launchctl bootstrap system "$ROUTING_PLIST"
  launchctl bootstrap system "$SERVER_PLIST"
  if [ "$legacy_install" -eq 1 ]; then
    rm -f "$etc/ipsec.d/private/ikev2-local-ca-key.pem" "$etc/ipsec.d/private/ikev2-local-server-key.pem"
    rm -f "$etc/ipsec.d/cacerts/ikev2-local-ca.pem" "$etc/ipsec.d/certs/ikev2-local-server.pem"
    rm -rf "$LEGACY_STATE_DIR"
  fi

  info "Installation complete"
  say ""
  if [ -n "$password" ]; then
    say "  Username:   $username"
    say "  Password:   $password"
  else
    say "  Users:      existing accounts preserved"
  fi
  say "  Remote ID:  $remote_id"
  printf '%s\n' "$lan_records" | awk -F'|' '{ printf "  Server:     %s\n", $2 }'
  say ""
  say "Export the client CA with: macikev2 export-ca"
  say "Check the server with:     macikev2 doctor"
}

command_refresh_internal() {
  [ -r "$CONFIG_FILE" ] || die "macikev2 is not installed."
  pool=$(config_get POOL); lan_cidrs=$(config_get LAN_CIDRS || true)
  default_if=$(route -n get 1.1.1.1 2>/dev/null | awk '/interface:/ { print $2; exit }')
  [ -n "$default_if" ] || default_if=$(netstat -rn -f inet | awk '$1 == "default" { print $NF; exit }')
  tmp=$(mktemp /tmp/macikev2-pf.XXXXXX); trap 'rm -f "$tmp"' EXIT HUP INT TERM
  interfaces=$(printf '%s\n' "$default_if"; active_lan_records | awk -F'|' '{print $1}')
  # IKEv2 over a utun-based outbound proxy adds two layers of encapsulation.
  # Clamp TCP MSS below the physical MTU to avoid fragmentation and PMTU
  # black holes when using Shadowrocket or a Tailscale exit node.
  outbound_mtu=$(ifconfig "$default_if" 2>/dev/null | awk 'NR == 1 { for (i=1; i<=NF; i++) if ($i == "mtu") print $(i+1) }')
  case $outbound_mtu in ''|*[!0-9]*) outbound_mtu=1500 ;; esac
  tcp_mss=$((outbound_mtu - 100))
  [ "$tcp_mss" -gt 1360 ] && tcp_mss=1360
  [ "$tcp_mss" -lt 1100 ] && tcp_mss=1100
  printf 'scrub in inet from %s to any max-mss %s\n' "$pool" "$tcp_mss" >> "$tmp"
  printf 'scrub out inet from any to %s max-mss %s\n' "$pool" "$tcp_mss" >> "$tmp"
  printf '%s\n' "$interfaces" | awk 'NF && !seen[$0]++' | while IFS= read -r interface; do
    if ifconfig "$interface" >/dev/null 2>&1; then
      printf 'nat on %s inet from %s to any -> (%s)\n' "$interface" "$pool" "$interface" >> "$tmp"
    fi
  done
  printf 'pass quick inet from %s to any keep state\n' "$pool" >> "$tmp"
  printf 'pass quick inet to %s keep state\n' "$pool" >> "$tmp"

  active_lan_records | while IFS='|' read -r interface ip current_cidr; do
    old_ifs=$IFS; IFS=,
    # shellcheck disable=SC2086
    set -- $lan_cidrs
    IFS=$old_ifs
    for cidr in "$@"; do
      [ "$cidr" = "$current_cidr" ] || continue
      split_cidr "$cidr" | while IFS= read -r child; do
        route -n change -net "$child" -interface "$interface" >/dev/null 2>&1 || \
          route -n add -net "$child" -interface "$interface" >/dev/null 2>&1 || true
      done
    done
  done

  cp "$tmp" "$ANCHOR_FILE"; chmod 600 "$ANCHOR_FILE"
  if [ ! -s "$STATE_DIR/pf-token" ]; then
    pfctl -E 2>&1 | awk '/Token/ { print $3 }' > "$STATE_DIR/pf-token"
  fi
  pfctl -a "$ANCHOR_NAME" -f "$ANCHOR_FILE"
}

command_refresh() { need_root refresh; command_refresh_internal; info "Routes and NAT refreshed."; }

secrets_file() { prefix=$(detect_prefix); printf '%s/etc/ipsec.secrets\n' "$prefix"; }

reload_secrets() {
  prefix=$(detect_prefix)
  "$prefix/bin/ipsec" rereadsecrets >/dev/null 2>&1 || "$prefix/bin/ipsec" restart >/dev/null
}

user_exists() { grep -q "^# macikev2-user:$1$" "$(secrets_file)" 2>/dev/null; }

command_users() {
  sub=${1:-}; [ $# -eq 0 ] || shift
  case $sub in
    list)
      need_root users list
      file=$(secrets_file)
      say "Configured users:"
      sed -n 's/^# macikev2-user:/  /p' "$file" 2>/dev/null || true
      say "Online leases:"
      prefix=$(detect_prefix); "$prefix/bin/ipsec" leases 2>/dev/null | sed -n "/online/p" || true
      ;;
    add|passwd)
      [ $# -ge 1 ] || die "Usage: macikev2 users $sub NAME [--password-stdin]"
      name=$1; shift; validate_username "$name"; password=
      password_stdin=0
      if [ "${1:-}" = --password-stdin ]; then password_stdin=1; shift; fi
      [ $# -eq 0 ] || die "Unknown users option: $1"
      if [ "$(id -u)" -ne 0 ]; then
        if [ "$password_stdin" -eq 1 ]; then exec sudo "$0" users "$sub" "$name" --password-stdin; fi
        exec sudo "$0" users "$sub" "$name"
      fi
      if [ "$password_stdin" -eq 1 ]; then IFS= read -r password || true; fi
      [ -n "$password" ] || password=$(random_password); validate_password "$password"
      file=$(secrets_file); [ -f "$file" ] || die "macikev2 is not installed."
      if [ "$sub" = add ]; then
        user_exists "$name" && die "User '$name' already exists."
        printf '\n# macikev2-user:%s\n%s : EAP "%s"\n' "$name" "$name" "$password" >> "$file"
      else
        user_exists "$name" || die "User '$name' does not exist."
        awk -v user="$name" -v password="$password" '
          $0 == "# macikev2-user:" user { print; getline; print user " : EAP \"" password "\""; next }
          { print }
        ' "$file" > "$file.tmp" && mv "$file.tmp" "$file"; chmod 600 "$file"
      fi
      reload_secrets; info "User '$name' updated."; say "Password: $password"
      ;;
    remove)
      [ $# -eq 1 ] || die "Usage: macikev2 users remove NAME"
      name=$1; validate_username "$name"; need_root users remove "$name"
      file=$(secrets_file); user_exists "$name" || die "User '$name' does not exist."
      awk -v marker="# macikev2-user:$name" '$0 == marker { getline; next } { print }' "$file" > "$file.tmp"
      mv "$file.tmp" "$file"; chmod 600 "$file"; reload_secrets; info "User '$name' removed."
      ;;
    *) die "Usage: macikev2 users <list|add|passwd|remove>" ;;
  esac
}

command_status() {
  json=0; [ "${1:-}" = --json ] && json=1 && shift
  [ $# -eq 0 ] || die "Usage: macikev2 status [--json]"
  prefix=$(detect_prefix); ipsec="$prefix/bin/ipsec"
  installed=false; [ -d "$STATE_DIR" ] && installed=true
  service=false; launchctl print "system/$SERVER_LABEL" >/dev/null 2>&1 && service=true
  legacy=false; launchctl print system/com.local.ikev2-server >/dev/null 2>&1 && legacy=true
  online=0
  if [ -x "$ipsec" ]; then online=$($ipsec leases 2>/dev/null | awk '/ online / {count++} END {print count+0}'); fi
  default_if=$(route -n get 1.1.1.1 2>/dev/null | awk '/interface:/ { print $2; exit }')
  [ -n "$default_if" ] || default_if=$(netstat -rn -f inet | awk '$1 == "default" {print $NF; exit}')
  if [ "$json" -eq 1 ]; then
    printf '{"installed":%s,"service_running":%s,"legacy_service":%s,"online_clients":%s,"default_interface":"%s"}\n' \
      "$installed" "$service" "$legacy" "$online" "$default_if"
    return
  fi
  say "${BOLD}macikev2 status${RESET}"
  say "  Installed:         $installed"
  say "  Service running:   $service"
  say "  Legacy service:    $legacy"
  say "  Online clients:    $online"
  say "  Default interface: ${default_if:-none}"
  if [ -x "$ipsec" ]; then
    say ""
    "$ipsec" statusall 2>/dev/null | sed -n '/Security Associations/,$p'
  fi
}

doctor_check() {
  label=$1; shift
  if "$@" >/dev/null 2>&1; then
    printf '  %sPASS%s  %s\n' "$GREEN" "$RESET" "$label"
  else
    printf '  %sFAIL%s  %s\n' "$RED" "$RESET" "$label"
    return 1
  fi
}

command_doctor() {
  if [ -r "$CONFIG_FILE" ]; then need_root doctor; fi
  prefix=$(detect_prefix); failures=0
  say "${BOLD}macikev2 diagnostics${RESET}"
  doctor_check "macOS host" test "$(uname -s)" = Darwin || failures=$((failures+1))
  doctor_check "strongSwan installed" test -x "$prefix/bin/ipsec" || failures=$((failures+1))
  if [ -r "$CONFIG_FILE" ]; then
    doctor_check "macikev2 configuration" test -r "$CONFIG_FILE" || failures=$((failures+1))
    doctor_check "IPv4 forwarding enabled" test "$(sysctl -n net.inet.ip.forwarding)" = 1 || failures=$((failures+1))
    doctor_check "IKEv2 service running" launchctl print "system/$SERVER_LABEL" || failures=$((failures+1))
    if lsof -nP -iUDP:500 2>/dev/null | grep -q charon; then doctor_check "UDP 500 is listening" true; else doctor_check "UDP 500 is listening" false || failures=$((failures+1)); fi
    if lsof -nP -iUDP:4500 2>/dev/null | grep -q charon; then doctor_check "UDP 4500 is listening" true; else doctor_check "UDP 4500 is listening" false || failures=$((failures+1)); fi
    if pfctl -a "$ANCHOR_NAME" -sn 2>/dev/null | grep -q 'nat on'; then doctor_check "PF NAT anchor loaded" true; else doctor_check "PF NAT anchor loaded" false || failures=$((failures+1)); fi
  elif launchctl print system/com.local.ikev2-server >/dev/null 2>&1; then
    warn "A legacy ikev2-local installation is running. Run 'macikev2 install' to migrate it."
    failures=$((failures+1))
  else
    warn "macikev2 is not installed."
    failures=$((failures+1))
  fi
  say ""
  if [ "$failures" -eq 0 ]; then info "No problems found."; else die "$failures diagnostic check(s) require attention."; fi
}

command_export_ca() {
  prefix=$(detect_prefix); source="$prefix/etc/ipsec.d/cacerts/macikev2-ca.pem"
  [ -r "$source" ] || source="$prefix/etc/ipsec.d/cacerts/ikev2-local-ca.pem"
  [ -r "$source" ] || die "CA certificate was not found."
  target=${1:-"$PWD/macikev2-ca.cer"}; [ $# -le 1 ] || die "Usage: macikev2 export-ca [PATH]"
  openssl x509 -in "$source" -outform der -out "$target"
  chmod 644 "$target"; info "CA certificate exported to $target"
}

command_export_profile() {
  [ -r "$CONFIG_FILE" ] || die "macikev2 is not installed."
  name=${1:-}; path_arg=${2:-}
  [ $# -le 2 ] || die "Usage: macikev2 export-profile [NAME] [PATH]"

  [ -n "$name" ] || need_root export-profile "$@"

  remote_id=$(config_get REMOTE_ID) || die "REMOTE_ID not found in config."
  lan_ips=$(config_get LAN_IPS) || die "LAN_IPS not found in config."
  old_ifs=$IFS; IFS=,
  # shellcheck disable=SC2086
  set -- $lan_ips
  IFS=$old_ifs
  server_ip=$1
  [ -n "$server_ip" ] || die "No server IP found in config."

  if [ -n "$name" ]; then
    username=$name
  else
    file=$(secrets_file)
    username=$(sed -n 's/^# macikev2-user://p' "$file" 2>/dev/null | head -n 1)
    [ -n "$username" ] || die "No users found. Add a user first with: macikev2 users add NAME"
  fi

  uuid=$(uuidgen | tr '[:upper:]' '[:lower:]')
  profile_path=${path_arg:-"$PWD/macikev2-${username}.sswan"}
  ca_dir=$(dirname "$profile_path")
  ca_path="$ca_dir/macikev2-ca.cer"

  {
    printf '{\n'
    printf '  "uuid": "%s",\n' "$uuid"
    printf '  "name": "macikev2",\n'
    printf '  "type": "ikev2-eap",\n'
    printf '  "remote": {"addr": "%s", "id": "%s"},\n' "$server_ip" "$remote_id"
    printf '  "local": {"eap_id": "%s"},\n' "$username"
    printf '  "split_tunneling": 0,\n'
    printf '  "mtu": 1280\n'
    printf '}\n'
  } > "$profile_path"
  chmod 644 "$profile_path"

  command_export_ca "$ca_path" 2>/dev/null || true

  info "strongSwan Android profile exported to $profile_path"
  say "  Username:   $username"
  say "  Server:     $server_ip"
  say "  Remote ID:  $remote_id"
  say ""
  say "Install on MatePad Mini:"
  say "  1. Copy both files to the device (USB, cloud, or QR)"
  say "  2. Settings > Security > Certificate Management — install macikev2-ca.cer"
  say "  3. Open strongSwan app and import macikev2-${username}.sswan"
  say "  4. Enter your VPN password when prompted"
}

command_logs() {
  log=/var/log/macikev2.log; [ -f "$log" ] || log=/var/log/ikev2-server.log
  case ${1:-} in '') tail -n 100 "$log" ;; -f|--follow) tail -f "$log" ;; *) die "Usage: macikev2 logs [-f]" ;; esac
}

command_restart() {
  need_root restart
  prefix=$(detect_prefix); "$prefix/bin/ipsec" restart
  command_refresh_internal; info "IKEv2 service restarted."
}

restore_backup() {
  target=$1 name=$2
  if [ -f "$STATE_DIR/backups/$name" ]; then cp "$STATE_DIR/backups/$name" "$target"; else rm -f "$target"; fi
}

remove_saved_routes() {
  [ -r "$CONFIG_FILE" ] || return 0
  lan_cidrs=$(config_get LAN_CIDRS || true)
  old_ifs=$IFS; IFS=,
  # shellcheck disable=SC2086
  set -- $lan_cidrs
  IFS=$old_ifs
  for cidr in "$@"; do
    [ -n "$cidr" ] || continue
    split_cidr "$cidr" | while IFS= read -r child; do
      route -n delete -net "$child" >/dev/null 2>&1 || true
    done
  done
}

command_uninstall_legacy() {
  prefix=$(detect_prefix); etc="$prefix/etc"; state=$LEGACY_STATE_DIR
  launchctl bootout system/com.local.ikev2-server 2>/dev/null || true
  launchctl bootout system/com.local.ikev2-routing 2>/dev/null || true
  "$prefix/bin/ipsec" stop 2>/dev/null || true
  pfctl -a com.apple/ikev2-local -F all 2>/dev/null || true
  [ -s "$state/pf-token" ] && pfctl -X "$(cat "$state/pf-token")" 2>/dev/null || true
  [ -s "$state/original-forwarding" ] && sysctl -w net.inet.ip.forwarding="$(cat "$state/original-forwarding")" >/dev/null || true
  if grep -q 'managed by ikev2-local' "$etc/ipsec.conf" 2>/dev/null; then
    if [ -f "$state/ipsec.conf.before-ikev2" ]; then cp "$state/ipsec.conf.before-ikev2" "$etc/ipsec.conf"; else rm -f "$etc/ipsec.conf"; fi
  fi
  if grep -q 'managed by ikev2-local' "$etc/ipsec.secrets" 2>/dev/null; then
    if [ -f "$state/ipsec.secrets.before-ikev2" ]; then cp "$state/ipsec.secrets.before-ikev2" "$etc/ipsec.secrets"; else rm -f "$etc/ipsec.secrets"; fi
  fi
  rm -f /Library/LaunchDaemons/com.local.ikev2-server.plist /Library/LaunchDaemons/com.local.ikev2-routing.plist
  rm -f /usr/local/libexec/ikev2-refresh-routing /etc/pf.anchors/ikev2-local
  rm -f "$etc/ipsec.d/private/ikev2-local-ca-key.pem" "$etc/ipsec.d/private/ikev2-local-server-key.pem"
  rm -f "$etc/ipsec.d/cacerts/ikev2-local-ca.pem" "$etc/ipsec.d/certs/ikev2-local-server.pem"
  rm -rf "$state"
  info "Legacy ikev2-local installation removed."
}

command_uninstall() {
  yes=0; [ "${1:-}" = -y ] || [ "${1:-}" = --yes ] && yes=1 && shift
  [ $# -eq 0 ] || die "Usage: macikev2 uninstall [--yes]"
  if [ "$yes" -ne 1 ] && ! confirm "Remove macikev2, its users, and its private CA?" no; then exit 0; fi
  need_root uninstall --yes
  if [ ! -r "$CONFIG_FILE" ] && launchctl print system/com.local.ikev2-server >/dev/null 2>&1; then
    command_uninstall_legacy
    return
  fi
  prefix=$(detect_prefix); etc="$prefix/etc"
  launchctl bootout "system/$SERVER_LABEL" 2>/dev/null || true
  launchctl bootout "system/$ROUTING_LABEL" 2>/dev/null || true
  "$prefix/bin/ipsec" stop 2>/dev/null || true
  pfctl -a "$ANCHOR_NAME" -F all 2>/dev/null || true
  [ -s "$STATE_DIR/pf-token" ] && pfctl -X "$(cat "$STATE_DIR/pf-token")" 2>/dev/null || true
  [ -s "$STATE_DIR/original-forwarding" ] && sysctl -w net.inet.ip.forwarding="$(cat "$STATE_DIR/original-forwarding")" >/dev/null || true
  remove_saved_routes
  if [ "$(config_get LEGACY_MIGRATED 2>/dev/null || printf 0)" = 1 ]; then
    rm -f "$etc/ipsec.conf" "$etc/ipsec.secrets"
    rm -f "$etc/ipsec.d/private/ikev2-local-ca-key.pem" "$etc/ipsec.d/private/ikev2-local-server-key.pem"
    rm -f "$etc/ipsec.d/cacerts/ikev2-local-ca.pem" "$etc/ipsec.d/certs/ikev2-local-server.pem"
  else
    restore_backup "$etc/ipsec.conf" ipsec.conf
    restore_backup "$etc/ipsec.secrets" ipsec.secrets
  fi
  rm -f "$etc/ipsec.d/private/macikev2-ca-key.pem" "$etc/ipsec.d/private/macikev2-server-key.pem"
  rm -f "$etc/ipsec.d/cacerts/macikev2-ca.pem" "$etc/ipsec.d/certs/macikev2-server.pem"
  rm -f "$SERVER_PLIST" "$ROUTING_PLIST" "$ANCHOR_FILE" "$CLI_LINK"
  rm -rf "$INSTALL_ROOT" "$STATE_DIR"
  info "macikev2 removed. Homebrew strongSwan was left installed."
}

macikev2_main() {
  command=${1:-help}; [ $# -eq 0 ] || shift
  case $command in
    install) command_install "$@" ;;
    uninstall) command_uninstall "$@" ;;
    status) command_status "$@" ;;
    doctor) command_doctor "$@" ;;
    users) command_users "$@" ;;
    export-ca) command_export_ca "$@" ;;
    export-profile) command_export_profile "$@" ;;
    logs) command_logs "$@" ;;
    restart) command_restart "$@" ;;
    refresh) command_refresh "$@" ;;
    _refresh) command_refresh_internal ;;
    version|--version|-V) say "macikev2 $VERSION" ;;
    help|--help|-h) usage ;;
    *) die "Unknown command: $command. Run 'macikev2 help'." ;;
  esac
}
