# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]

### Added

- Added an independent `xhttp-reality` deployment mode using Xray VLESS XHTTP + REALITY with a local Nginx HTTPS static-site fallback.
- Added XHTTP + REALITY VLESS Encryption with the same `0|1` switch and `mlkem|x25519` authentication choices as XHTTP, including key reuse and explicit rotation.
- Added XHTTP + REALITY client YAML/URI export, status, doctor, uninstall, and automated config/client tests.

### Changed

- `all` now includes XHTTP, REALITY, XHTTP + REALITY, and AnyTLS domains.
- Removed the `web` install/uninstall targets from `kl`; Web assets remain in the repository for now.

## [0.2.0] - 2026-12-03

### Added

- Numeric interactive management menu.
- BBR status and one-click enable/disable-compatible persistence setup.
- Shared deployment lock for install, uninstall, export, shortcut, and BBR operations.
- Secret redaction for `status` and `nodes`, with `--show-secrets` opt-in.
- Certbot renewal configuration validation.
- Automated tests, ShellCheck configuration, and GitHub Actions CI.
- Version command, release workflow, source archive checksum verification, and MIT license.
- URI-only node-list export via `kl export --format list`, one `vless://` or `anytls://` per line.
- Interactive Web management UI prototype with overview, deployment wizard, node management, export preview, logs, and responsive layout.
- Working MVP Web panel installation via `kl install web`, local password authentication, CSRF protection, job logs, node status, deployment, diagnosis, BBR, export, and panel uninstall.

### Fixed

- Interactive menu no longer reports failed deploy/uninstall operations as successful.
- Partial uninstall is transactional and automatically restores the previous state on failure.
- Certificate, static-site, and core-binary purge operations run only after a successful uninstall.
- AnyTLS-only installs no longer download Xray or restart unrelated protocols.
- Partial repairs only validate and restart services in the requested operation scope.
- Service requirements now enforce supported OS, architecture, systemd, and Nginx minimum versions.

### Changed

- Uninstall backups now include site configuration, stream configuration, client files, sing-box certificates, and certificate hooks.
- README now documents the minimum support matrix, pinned installation, locking, redaction, and test commands.
- `kl install` now requires a positional target: `web`, `all`, `xhttp`, `reality`, or `anytls`.
- `kl uninstall` now requires the same positional target structure.
