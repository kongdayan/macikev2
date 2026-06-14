# Security policy

## Scope and threat model

macikev2 is designed for a trusted home or lab LAN. It does not configure
router port forwarding and should not be assumed safe for direct public
internet exposure without independent firewalling, monitoring, and review.

EAP-MSCHAPv2 is used inside the authenticated and encrypted IKEv2 exchange.
Use unique, randomly generated passwords and protect the private local CA.

## Sensitive files

The following files contain private keys or password verifiers and are created
with root-only permissions:

- Homebrew strongSwan's `etc/ipsec.secrets`
- `etc/ipsec.d/private/macikev2-*.pem`
- `/var/db/macikev2/`

Never commit exported certificates together with private keys or copy
`ipsec.secrets` into an issue report.

## Reporting a vulnerability

Do not open a public issue for an undisclosed vulnerability. Use GitHub's
private security advisory feature for the repository. Include affected
versions, reproduction steps, impact, and any proposed mitigation.
