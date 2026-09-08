# Changelog

## 0.2.0 - 2026-09-08

- Add `export-profile [NAME] [PATH]` command: generates `.sswan` profile for strongSwan Android app
- Expand IKE proposals to include `aes256-sha256-ecp384` for Huawei MatePad Mini / HarmonyOS
- Add Android/HarmonyOS client setup docs in README.md and docs/README.zh-CN.md

## 0.1.0 - 2026-06-15

- Initial interactive CLI release
- IKEv2/IPsec EAP-MSCHAPv2 server installation
- Automatic LAN and Homebrew detection
- Shadowrocket and Tailscale exit-route refresh
- Multi-user management, diagnostics, logs, and CA export
- Reversible launchd, PF, forwarding, and strongSwan configuration
