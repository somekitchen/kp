# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]

### Added

- 安装 Nginx 协议时可以选择生成式伪装站点内容：新增 `--site-profile auto|studio|software|notes|advisory|products|docs` 与 `STATIC_SITE_PROFILE` 环境变量，交互安装会提示选择，Web 面板部署向导同步提供选项；选择结果记录在状态文件的 `site_profile` 字段，已有节点默认沿用，显式切换时自动重建静态站。
- 内置站点为六种内容类型补充独立内容页（`/services/`、`/features/`、`/archive/`、`/engagements/`、`/catalog/`、`/guides/`），同步写入导航与 `sitemap.xml`。
- 新增 Snell v5 部署目标：`sudo kp install snell [--snell-host <IPv4或域名>] [--snell-port 6160]`；未指定 `--snell-host` 时自动探测服务器公网 IPv4。
- 使用 Surge 官方 `snell-server v5.0.1` Linux 二进制，支持 amd64/aarch64，并对固定版本归档做 SHA-256 校验。
- Snell 独立监听 TCP/UDP 端口（默认 6160），不占用 Nginx 443；生成 systemd 服务、随机 PSK、Surge 客户端文件和 JSON/Surge 导出内容。
- 增加 Snell 的 `status`、`nodes`、`doctor`、备份回滚、`kp uninstall snell` 与 `--purge-snell` 支持。
- `all` 不自动包含 Snell，避免现有部署意外开放新端口；Snell 必须显式安装。
- 新增 `kp ssh status|key-only|password|revert|cancel`：关闭 SSH 密码和键盘交互登录、仅允许公钥认证，或重新开启密码登录并保留公钥登录；启用前校验 `authorized_keys` 与 `StrictModes` 权限，`sshd -t`/`sshd -T` 校验失败或重载失败时自动回滚。`cancel` 为 `revert` 的别名，用于取消 kp 的 SSH 认证配置。交互菜单新增「SSH 登录认证」入口。
- 修复 `kp ssh password` 对 root 用户无法生效的问题：目标用户为 root 时同时写入 `PermitRootLogin yes`，并用 `sshd -T` 校验该值；`kp ssh status` 显示 `PermitRootLogin`，并在 root 仍被限制时提示使用 `--user root`。
- 本地安装器开始安装 `scripts/ssh-key-only.sh`。
- 新增 `kp update`：下载 `main` 分支最新归档，使用归档内的安装器更新已安装的程序文件；支持 `KP_UPDATE_URL` 与 `KP_ARCHIVE_SHA256`，下载、解压或校验失败不会改动已安装版本。
- 交互菜单新增「更新 kp」入口；安装器新增安装 `scripts/update-kp.sh`。
- 新增 `kp fail2ban install|status|banned`：安装 `fail2ban` 与 `python3-systemd`，配置 systemd 后端的 `sshd` jail（10 分钟内失败 5 次，封禁 1 小时），查看服务状态、封禁数量与封禁 IP 列表，配置校验或启动失败时自动恢复原配置。
- 交互菜单新增「fail2ban SSH 防爆破」入口；安装器新增安装 `scripts/fail2ban.sh`。

### Fixed

- 修复已部署的 Snell 节点未出现在 Web 节点列表、Clash/Mihomo 和 list 导出中的问题；URI 导出保持纯 URI。
- 修复 sing-box 无法读取 AnyTLS 证书的问题：脚本 `umask 077` 下 `install -d` 会把 `/etc/sing-box` 建成 `0700 root:root`，导致 `sing-box-anytls` 用户无权进入目录、服务启动即退出。现在会显式把证书父目录设为 `0750 root:sing-box-anytls`，并在证书续期 hook 中同步修正。

## [0.4.0] - 2026-12-14

### Added

- XHTTP 与 XHTTP + REALITY 节点的上行模式改为可选：`packet-up`（默认）、`stream-up`、`auto`，分别记录在状态文件的 `xhttp.mode` 与 `xhttp_reality.mode`。
- 新增 `--xhttp-mode` / `--xhttp-reality-mode` 参数，以及 `XHTTP_MODE` / `XHTTP_REALITY_MODE` 环境变量。
- 新增 `sudo kp mode TARGET MODE` 命令与交互菜单「切换 XHTTP 上行模式」，切换会重写 Xray 入站、客户端 YAML/URI 和导出结果并重启 Xray，不重新申请证书。
- Web 面板部署向导新增上行模式选择，节点管理新增上行模式下拉切换，并新增 `POST /api/xhttp-mode` 接口。
- `status`、`nodes`、`doctor` 会输出或校验上行模式；Clash / Surge / JSON / URI 导出均使用状态文件中的模式。
- REALITY 与 XHTTP + REALITY 分享链接补上 `support-x25519mlkem768=true`，与客户端 YAML 的 `reality-opts` 保持一致。
- XHTTP 与 XHTTP + REALITY 分享链接补上 `extra`（xmux 复用参数），与客户端 YAML 的 `reuse-settings` 共用同一组值。

### Changed

- `kp export` 改为纯打印：直接从状态文件渲染到标准输出，不写任何文件（中间临时文件也不再产生），并移除 `--output` 参数；交互菜单导出同样只打印。
- 已有节点重新执行 `install` 且未显式传入模式参数时，沿用状态文件中已记录的模式，不会被重置为默认值。
- Web 面板任务管理器支持为单个任务附加环境变量，模式切换任务会设置 `SKIP_CERT_DRY_RUN=1`。
- XHTTP 与 XHTTP + REALITY 的安装、修复、切换共用同一条部署路径，保持事务性备份与失败自动回滚。

### Fixed

- REALITY 与 XHTTP + REALITY 分享链接补上 `spx=%2F`，与入站的 `spiderX: "/"` 对齐。
- XHTTP 分享链接补上 `fp=chrome`，与生成的客户端 YAML 中的 `client-fingerprint` 保持一致。

### Docs

- 重写 `README.md`、`web/README.md` 和本变更日志，补充三种上行模式的差异、部署时选择、部署后切换以及客户端重新导入的说明。
- 修正 Web 面板安装/卸载脚本帮助文本中的命令路径：面板不再通过 `kp install web` 安装。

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
