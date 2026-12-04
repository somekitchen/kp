# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]

### Added

- Adaptive `kl bbr plan|apply|status|rollback` backed by `scripts/bbr-network-tune.sh`.
- Automatic CPU, memory, bandwidth, RTT and BDP-aware tuning with safe memory-tier fallback.
- Per-run backups, rollback scripts and systemd persistence for the active fq queue.
- Five-round pre/post apply speed measurements, median comparison, per-round details and a Markdown benchmark report per run.

### Changed

- Bare `kl bbr` remains read-only and defaults to `status`.
- `kl bbr enable` is now a compatibility alias for `kl bbr apply`.
- `kl bbr apply` now records five before/after throughput and RTT rounds by default; set `AUTO_BENCHMARK=0` to skip or `BENCHMARK_ROUNDS` to adjust.

### Removed

- Legacy `deploy-nginx-proxy-stack.sh bbr` status/enable implementation and its fixed BBR configuration path.
- Removed the experimental `xhttp-reality` install/deploy mode. `kl uninstall xhttp-reality` remains as a compatibility cleanup path for existing deployments.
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
