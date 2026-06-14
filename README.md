# macikev2

`macikev2` turns a macOS host into a LAN-accessible IKEv2/IPsec server backed
by strongSwan and EAP-MSCHAPv2. Connected devices can reach the local network
and follow the Mac's active outbound route, including a Shadowrocket enhanced
mode tunnel or a Tailscale exit node.

> This project is intended for trusted home and lab networks. macOS is not a
> conventional VPN gateway OS; read [Security](SECURITY.md) before exposing it
> beyond your LAN.

[中文文档](docs/README.zh-CN.md)

## Features

- Guided installation with safe defaults
- Native IKEv2 support for iOS, iPadOS, macOS, Android, and Windows clients
- Automatic Apple Silicon and Intel Homebrew detection
- Automatic LAN interface, IP address, and subnet detection
- Automatic outbound NAT refresh when a `utun` interface changes
- TCP MSS clamping to avoid double-tunnel MTU black holes
- Server certificate SANs for detected LAN and Tailscale IPv4 addresses
- Shadowrocket and Tailscale exit-node switching
- Multiple local users with generated passwords
- Status, diagnostics, logs, CA export, and JSON status output
- Isolated PF anchor and reversible uninstall
- No web panel, database, telemetry, or listening management API

## Requirements

- macOS 13 or newer
- Administrator access
- [Homebrew](https://brew.sh)
- A connected IPv4 Wi-Fi or Ethernet LAN

The installer offers to install strongSwan with Homebrew when it is missing.

## Quick start

```sh
git clone https://github.com/kongdayan/macikev2.git
cd macikev2
./bin/macikev2 install
```

If the earlier `ikev2-local` scripts are already installed, this command
migrates their CA, server certificate, and users without changing existing
client credentials.

The installer prints the initial username, generated password, detected server
addresses, and remote ID. Export the CA certificate for a client device:

```sh
macikev2 export-ca
```

On the client, install and trust `macikev2-ca.cer`, then create an
IKEv2/IPsec MSCHAPv2 connection with:

- Server: one of the LAN addresses printed by the installer
- Remote ID / IPsec identifier: `vpn.home.arpa` by default
- CA certificate: `macikev2 Local CA`
- Server certificate: automatic / empty
- Username and password: values printed by the installer

## Commands

```text
macikev2 install
macikev2 uninstall
macikev2 status [--json]
macikev2 doctor
macikev2 users list
macikev2 users add NAME
macikev2 users passwd NAME
macikev2 users remove NAME
macikev2 export-ca [PATH]
macikev2 logs [-f]
macikev2 restart
macikev2 refresh
```

For automation, passwords can be provided without command-line exposure:

```sh
printf '%s\n' "$VPN_PASSWORD" | \
  ./bin/macikev2 install --username vpnuser --password-stdin --yes
```

## Switching outbound VPNs

Use only one default-route VPN at a time:

1. To use Shadowrocket, disable the Tailscale exit node and enable
   Shadowrocket enhanced mode.
2. To use Tailscale, disable Shadowrocket enhanced mode and select a Tailscale
   exit node.
3. Wait up to 30 seconds, or run `sudo macikev2 refresh` immediately.

macikev2 keeps LAN routes on the physical interface, adjusts TCP MSS to the
active outbound tunnel MTU, and disables IKE MOBIKE to
avoid a client endpoint being incorrectly moved into an outbound tunnel.

## Troubleshooting

```sh
macikev2 doctor
macikev2 status
macikev2 logs -f
```

Common causes of a connected client having no internet access:

- Shadowrocket and Tailscale are both controlling the default route.
- The selected Tailscale macOS build does not forward third-party traffic.
- The LAN address changed after the server certificate was created.
- UDP 500 or 4500 is filtered by another firewall.

## Uninstall

```sh
macikev2 uninstall
```

This removes macikev2 services, users, private keys, certificates, routes, and
its PF anchor, then restores the previous forwarding value and backed-up
strongSwan configuration. Homebrew and strongSwan remain installed.

## Development

```sh
make check
make test
```

See [CONTRIBUTING.md](CONTRIBUTING.md). The project is licensed under the
[MIT License](LICENSE).
