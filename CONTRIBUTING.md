# Contributing

Contributions should preserve these properties:

- POSIX shell compatibility with the macOS system `/bin/sh`
- No runtime dependency beyond macOS, Homebrew strongSwan, and OpenSSL
- Reversible changes to system networking and strongSwan configuration
- No credentials, private keys, hostnames, or local addresses in commits
- Clear failure messages for operations requiring administrator access

Before opening a pull request:

```sh
make check
make test
```

Describe the macOS version, CPU architecture, outbound VPN software, and exact
verification performed. Changes to PF, routing, certificates, or uninstall
behavior require corresponding tests and documentation.
