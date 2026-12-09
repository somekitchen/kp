# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]

### Changed

- `kp export` 改为纯打印：直接从状态文件渲染到标准输出，不写任何文件（中间临时文件也不再产生），并移除 `--output` 参数；交互菜单导出同样只打印。

### Added

- REALITY 与 XHTTP + REALITY 分享链接补上 `support-x25519mlkem768=true`，与客户端 YAML 的 `reality-opts` 保持一致。
- XHTTP 与 XHTTP + REALITY 分享链接补上 `extra`（xmux 复用参数），与客户端 YAML 的 `reuse-settings` 共用同一组值。

### Fixed

- REALITY 与 XHTTP + REALITY 分享链接补上 `spx=%2F`，与入站的 `spiderX: "/"` 对齐。
- XHTTP 分享链接补上 `fp=chrome`，与生成的客户端 YAML 中的 `client-fingerprint` 保持一致。

## [0.3.0] - 2026-12-08

### Added

- Adaptive `kp bbr plan|apply|status|rollback` backed by `scripts/bbr-network-tune.sh`.
- Automatic CPU, memory, bandwidth, RTT and BDP-aware tuning with safe memory-tier fallback.
- Per-run backups, rollback scripts and systemd persistence for the active fq queue.
- Five-round pre/post apply speed measurements, median comparison, per-round details and a Markdown benchmark report per run.
- Added an independent `xhttp-reality` deployment mode using Xray VLESS XHTTP + REALITY with a local Nginx HTTPS static-site fallback.
- Added XHTTP + REALITY VLESS Encryption with the same `0|1` switch and `mlkem|x25519` authentication choices as XHTTP, including key reuse and explicit rotation.
- Added XHTTP + REALITY client YAML/URI export, status, doctor, uninstall, and automated config/client tests.

### Changed

- Bare `kp bbr` remains read-only and defaults to `status`.
- `kp bbr enable` is now a compatibility alias for `kp bbr apply`.
- `kp bbr apply` now records five before/after throughput and RTT rounds by default; set `AUTO_BENCHMARK=0` to skip or `BENCHMARK_ROUNDS` to adjust.
- `all` now includes XHTTP, REALITY, XHTTP + REALITY, and AnyTLS domains.
- CLI 命令由 `kl` 统一为 `kp`：`scripts/kl.sh` 重命名为 `scripts/kp.sh`，帮助文本与错误提示同步更新。
- 安装器默认安装 `/usr/local/bin/kp`，并创建 `/usr/local/bin/kl` → `kp` 兼容软链接；可用 `KP_LEGACY_BIN` 覆盖，设为空字符串则跳过。
- 环境变量前缀 `KL_*` 统一为 `KP_*`；旧 `KL_DEPLOY_SCRIPT`、`KL_UNINSTALL_SCRIPT`、`KL_BBR_SCRIPT`、`KL_STATE_FILE`、`KL_EXPORT_DIR` 仍作为后备读取。
- Web 面板改用 `KP_BIN` 定位命令（原 `KP_KL_BIN`）。

### Removed

- Legacy `deploy-nginx-proxy-stack.sh bbr` status/enable implementation and its fixed BBR configuration path.
- Removed the `web` install/uninstall targets from `kp`; Web assets remain in the repository for now.

## [0.2.0] - 2026-12-03

### Added

- Numeric interactive management menu.
- BBR status and one-click enable/disable-compatible persistence setup.
- Shared deployment lock for install, uninstall, export, shortcut, and BBR operations.
- Secret redaction for `status` and `nodes`, with `--show-secrets` opt-in.
- Certbot renewal configuration validation.
- Automated tests, ShellCheck configuration, and GitHub Actions CI.
- Version command, release workflow, source archive checksum verification, and MIT license.
- URI-only node-list export via `kp export --format list`, one `vless://` or `anytls://` per line.
- Interactive Web management UI prototype with overview, deployment wizard, node management, export preview, logs, and responsive layout.
- Working MVP Web panel installation via `kp install web`, local password authentication, CSRF protection, job logs, node status, deployment, diagnosis, BBR, export, and panel uninstall.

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
- `kp install` now requires a positional target: `web`, `all`, `xhttp`, `reality`, or `anytls`.
- `kp uninstall` now requires the same positional target structure.
