# kp

当前版本：`0.4.0`

Debian/Ubuntu 上的代理栈部署工具。Nginx 协议通过 Nginx stream 按 SNI 在同一台服务器上复用公网 443；Snell v5 使用独立端口：

- XHTTP：Nginx TLS + XHTTP，上行模式可选 `packet-up` / `stream-up` / `auto`
- REALITY：Xray VLESS TCP + REALITY + Vision
- XHTTP + REALITY：Xray VLESS XHTTP + REALITY，支持本地 Nginx 静态站回落、可选 ML-KEM VLESS Encryption，上行模式同样可选
- AnyTLS：sing-box
- Snell：官方 Snell v5.0.1 服务端，独立端口运行，支持 Surge 客户端导出
- Let's Encrypt HTTP-01 证书与自动续期
- Clash / Surge / URI / JSON 客户端配置导出
- 安装前检查、配置校验、失败回滚和健康检查
- 数字交互菜单与 Web 管理面板，均支持切换 XHTTP 上行模式
- `kp ssh status|key-only|password|revert|cancel`：按需关闭或重新开启 SSH 密码登录
- `kp update`：从最新 `main` 分支更新已安装的 kp 程序
- `kp fail2ban install|status|banned`：安装 fail2ban 并查看 SSH 防爆破状态及封禁 IP

## 支持环境

- Debian 11+ / Ubuntu 20.04+
- systemd 245+
- Nginx 1.18+，包含 `ngx_stream_module`
- x86_64/amd64 或 aarch64/arm64
- Bash、util-linux、curl、jq、OpenSSL、Certbot
- Snell v5 需要官方 Linux 二进制、TCP/UDP 端口（默认 6160），不需要域名或证书
- 公网 80/TCP、443/TCP
- 全新服务器或未占用 80/443 的服务器
- 使用 Nginx 的节点域名已解析到服务器，并允许 Let's Encrypt HTTP-01 验证

## 一键安装

```bash
curl -fsSL https://github.com/somekitchen/kp/raw/refs/heads/main/install.sh | sudo bash
```

默认安装器跟随 `main` 分支，便于快速安装最新版本。生产环境建议固定发布归档并校验摘要：

```bash
curl -fsSL -o /tmp/install-kp.sh \
  https://github.com/somekitchen/kp/raw/refs/tags/v0.4.0/install.sh
sudo KP_ARCHIVE_URL=https://github.com/somekitchen/kp/releases/download/v0.4.0/kp-v0.4.0.tar.gz \
  KP_ARCHIVE_SHA256=<发布归档的 SHA-256> \
  bash /tmp/install-kp.sh
```

安装后使用 `kp`：

```bash
sudo kp install all
sudo kp uninstall all
```

`kp install` 和 `kp uninstall` 都必须指定目标：`all`、`xhttp`、`reality`、`xhttp-reality` 或 `anytls`。安装全部节点使用 `sudo kp install all`，卸载全部节点使用 `sudo kp uninstall all`。

也可以从源码目录安装：

```bash
git clone https://github.com/somekitchen/kp.git
cd kp
sudo bash install.sh
```

非交互部署全部协议：

```bash
sudo kp install all \
  --xhttp-domain xhttp.example.com \
  --reality-domain reality.example.com \
  --xhttp-reality-domain xhttp-reality.example.com \
  --anytls-domain anytls.example.com \
  --email you@example.com
```

## 常用命令

```bash
sudo kp
sudo kp status
sudo kp nodes
sudo kp nodes --show-secrets
sudo kp doctor
sudo kp mode xhttp stream-up
kp ssh status
sudo kp ssh key-only
sudo kp ssh password
sudo kp ssh revert
sudo kp ssh cancel
sudo kp update
sudo kp fail2ban install
sudo kp fail2ban status
sudo kp fail2ban banned
kp bbr
kp bbr status
sudo kp bbr plan
sudo kp bbr apply
sudo kp bbr rollback
sudo kp export --format clash
sudo kp export --format surge
sudo kp export --format uri
sudo kp export --format json
sudo kp export --format list
kp version
```

`sudo kp` 或 `sudo kp menu` 会打开数字交互菜单：安装、查看状态、BBR、导出、卸载、「切换 XHTTP 上行模式」、「SSH 登录认证」、「更新 kp」，以及「fail2ban SSH 防爆破」。

快捷别名：`i`=install、`u`=uninstall、`s`=status、`n`=nodes、`d`=doctor、`b`=bbr、`e`=export、`m`=menu。

`status` 和 `nodes` 默认隐藏 UUID、密码、VLESS Encryption 参数和完整节点 URI。需要在终端显示这些凭据时，显式添加 `--show-secrets` 或设置 `SHOW_SECRETS=1`。两者都会显示 XHTTP 上行模式。

`export --format list` 和 `export --format uri` 直接输出节点 URI，每行一个 `vless://` 或 `anytls://` 地址，不包含表头或额外字段。`kp export` 始终把结果打印到标准输出，不写任何文件，也不会改动 `/root/proxy-stack-clients`；需要保存时自行重定向（如 `sudo kp export --format list > nodes.list`）。

`kp bbr` 默认查看当前网络调优状态。`sudo kp bbr plan` 只检测 CPU、内存、默认出口网卡、BBR/fq 支持、Cloudflare 短时上下行带宽和目标 RTT，并预览推荐参数，不修改系统。`sudo kp bbr apply` 会根据带宽、RTT、机器资源和内存上限计算 TCP 缓冲，应用并持久化 BBR/fq、队列深度和连接参数；应用前后默认各执行 5 轮短时测速并取中位数，在备份目录生成 `benchmark.md` 性能对比报告；默认 10 轮测试约消耗 700 MB 流量。`sudo kp bbr rollback` 可恢复最近一次调优。`enable` 保留为 `apply` 的兼容别名。需要关闭自动性能对比时设置 `AUTO_BENCHMARK=0`，也可以通过 `BENCHMARK_ROUNDS`、`BENCHMARK_DOWN_BYTES` 和 `BENCHMARK_UP_BYTES` 调整轮次与流量。

## 更新 kp

```bash
sudo kp update
```

`kp update` 下载 kp `main` 分支最新源码归档，使用归档内的安装器覆盖更新已安装的程序文件，并显示当前版本与目标版本。它不会修改代理节点、状态文件、证书、SSH 配置或任务数据。

生产环境可以通过 `KP_UPDATE_URL` 固定 release 归档并用 `KP_ARCHIVE_SHA256` 校验摘要：

```bash
sudo KP_UPDATE_URL=https://github.com/somekitchen/kp/releases/download/v0.4.0/kp-v0.4.0.tar.gz \
  KP_ARCHIVE_SHA256=<发布归档的 SHA-256> \
  kp update
```

下载、解压或摘要校验失败时不会改动已安装的 kp。

## SSH 登录认证

默认不改动 sshd。按需切换为仅密钥登录或重新开启密码登录：

```bash
sudo kp ssh status
sudo kp ssh key-only
sudo kp ssh password
sudo kp ssh revert
sudo kp ssh cancel
```

`key-only` 会先确认执行 `sudo` 的用户（可用 `--user NAME` 指定）在 `~/.ssh/authorized_keys` 中至少有一个有效公钥，并检查文件与目录权限是否符合 sshd `StrictModes`；没有可用公钥或权限不安全时直接拒绝，不修改任何配置。检查通过后写入 `/etc/ssh/sshd_config.d/00-kp-key-only.conf`，设置 `PubkeyAuthentication yes`、`PasswordAuthentication no`、`KbdInteractiveAuthentication no`、`PermitEmptyPasswords no`、`AuthenticationMethods publickey`，再用 `sshd -t` 和 `sshd -T` 校验语法与生效值后重载 sshd。若 sshd 没有 Include 该目录，则在 `/etc/ssh/sshd_config` 顶部写入带 `# kp-ssh-auth` 标记的托管块。校验或重载失败会自动回滚。

`kp ssh password` 会重新开启 SSH 密码登录，同时保留公钥登录：它将 kp 的 drop-in 或主配置托管块切换为 `PasswordAuthentication yes`、`KbdInteractiveAuthentication yes`、`AuthenticationMethods any`、`PermitEmptyPasswords no`，并保留 `PubkeyAuthentication yes`。即使原 sshd 配置禁用了密码登录，该命令也会用 kp 托管配置覆盖；校验和失败回滚流程与 `key-only` 相同。这会降低 SSH 安全性，请使用强密码。

目标用户为 `root` 时（`sudo kp ssh password --user root`，或直接以 root 身份执行时的默认用户），还会写入 `PermitRootLogin yes`，否则 root 密码登录仍会被 `PermitRootLogin prohibit-password` 挡住。`kp ssh status` 会显示当前的 `PermitRootLogin`；如果密码认证已开启但 root 仍不能用密码登录，会提示使用 `--user root`。

`kp ssh status` 显示 sshd 生效的认证配置、kp 是否写入配置以及当前登录用户可用的公钥数量。`kp ssh cancel`（别名 `kp ssh revert`）移除 kp 写入的 drop-in 或托管块并重载 sshd，之后其它配置文件中的原有设置重新生效；如果原配置本来就关闭了密码登录，取消后仍保持关闭。`00-kp-key-only.conf` 是沿用首版的文件名，内容会随 `key-only` / `password` 命令切换；旧版 kp 写入的 `# kp-ssh-key-only` 标记仍可识别。

启用前请保留一个已登录的 SSH 会话，并另开一个终端确认公钥登录可用。如果不慎被锁在服务器外，可通过云厂商控制台删除 kp 的 drop-in 或托管块后重启 sshd。

## fail2ban SSH 防爆破

```bash
sudo kp fail2ban install
sudo kp fail2ban status
sudo kp fail2ban banned
```

`install` 通过 `apt-get` 安装 `fail2ban` 和 `python3-systemd`，写入 `/etc/fail2ban/jail.d/kp-sshd.local` 并以 systemd 日志作为 `sshd` jail 的后端：10 分钟内失败 5 次，封禁 1 小时。写入配置后会用 `fail2ban-client -t` 校验，校验或服务启动失败会自动恢复之前的配置。再次执行 `install` 可重复确保配置存在。

`status` 显示 fail2ban 服务状态、sshd jail 当前和累计封禁数量，以及当前封禁 IP 列表；`banned` 只输出当前封禁的 IP。两者都需要 `sudo`。

## XHTTP 上行模式

XHTTP 与 XHTTP + REALITY 节点的上行（客户端到服务器）模式可选，默认 `packet-up`，与旧版本行为一致：

| 模式 | 上行行为 | 适用场景 |
| --- | --- | --- |
| `packet-up` | 每个上行数据块单独 POST | 默认；报文更细碎，行为更接近普通 HTTP 上传 |
| `stream-up` | 建立长连接持续上传 | 大流量、低延迟场景，连接保持时间更长 |
| `auto` | 客户端按网络情况自动选择 | 客户端版本与本机网络不确定时更省心 |

部署时指定：

```bash
sudo kp install xhttp --xhttp-mode stream-up
sudo kp install xhttp-reality --xhttp-reality-mode auto
sudo kp install all --xhttp-mode auto --xhttp-reality-mode auto
```

已有节点不传 `--xhttp-mode` / `--xhttp-reality-mode` 时沿用状态文件中记录的模式，不会被重置为默认值。

部署后切换：

```bash
sudo kp mode xhttp packet-up
sudo kp mode xhttp stream-up
sudo kp mode xhttp auto
sudo kp mode xhttp-reality auto
```

也可以直接调用部署脚本，效果相同：

```bash
sudo bash scripts/deploy-nginx-proxy-stack.sh install --mode xhttp --xhttp-mode stream-up
```

切换只重写 Xray 入站配置、客户端 YAML/URI 和导出结果并重启 Xray，不重新申请证书，也不会改动 UUID、路径、端口、REALITY 密钥或 AnyTLS 密码。需要恢复时再次切换到目标模式即可，备份位于 `/etc/nginx-proxy-stack/backups`。

环境变量方式等价于命令行参数：

```bash
sudo XHTTP_MODE=stream-up XHTTP_REALITY_MODE=auto kp install all
```

模式是客户端行为：服务端只记录并在导出的配置里写入该值，切换后需要把新的 YAML 或 URI 重新导入客户端才会生效（Clash/Mihomo、Surge、Xray 客户端的字段名分别是 `xhttp-opts.mode`、`xhttp-mode`、`mode`）。

## 安装模式

```bash
sudo kp install xhttp --xhttp-domain xhttp.example.com
sudo kp install reality --reality-domain reality.example.com
sudo kp install xhttp-reality --xhttp-reality-domain xhttp-reality.example.com
sudo kp install anytls --anytls-domain anytls.example.com
sudo kp install snell
sudo kp install all
```

默认只处理本次 `--mode` 对应协议。已有 XHTTP / XHTTP + REALITY 的 VLESS Encryption 密钥默认复用，只有分别显式传入 `--rotate-xhttp-key` 或 `--rotate-xhttp-reality-key` 才会轮换。

`all` 保持原有 Nginx 协议集合，不自动包含 Snell；Snell 需要显式使用 `kp install snell`。

需要同时重检并修复其它已安装协议时：

```bash
sudo kp install xhttp --repair-existing
```

## XHTTP + REALITY

XHTTP + REALITY 是独立节点类型，使用自有域名和本地 Nginx 静态站回落：

- Xray 入站：VLESS XHTTP + REALITY，上行模式默认 `packet-up`
- 默认内部端口：`127.0.0.1:8448`
- REALITY 回落目标：`127.0.0.1:8446`
- 回落站点：`/var/www/<域名>`
- 客户端文件：`/root/proxy-stack-clients/xhttp-reality-<域名>.{yaml,uri}`

```bash
sudo kp install xhttp-reality \
  --xhttp-reality-domain xhttp-reality.example.com \
  --email you@example.com
```

开启 VLESS Encryption（ML-KEM-768）：

```bash
sudo kp install xhttp-reality \
  --xhttp-reality-domain xhttp-reality.example.com \
  --xhttp-reality-vless-encryption 1 \
  --xhttp-reality-vless-auth mlkem \
  --email you@example.com
```

该模式使用 REALITY 代替普通 XHTTP 的公共 TLS 终止，因此适合直连服务器，不应放在 CDN 后面。该模式不使用 XTLS Vision；Vision 仅用于现有 REALITY 节点。

VLESS Encryption 默认关闭。`mlkem` 使用 ML-KEM-768，属于后量子认证；`x25519` 握手更轻但不抗量子。开启后客户端必须同时支持 `REALITY + XHTTP + VLESS Encryption`，移动端和第三方客户端兼容性会比普通 REALITY 更窄。

## Snell v5

Snell 节点使用 Surge 官方 `snell-server v5.0.1` 服务端，独立监听端口，不经过 Nginx 的 443 SNI 分流，也不需要域名或 TLS 证书。当前 `kp` 只支持到 Snell v5，不安装 v6 beta 服务端。

```bash
sudo kp install snell
```

- `--snell-host`：可选；默认自动探测服务器公网 IPv4，需要域名或指定地址时显式传入
- `--snell-port`：默认 `6160`，TCP 和 UDP 使用同一端口
- `--snell-psk`：可选；留空时自动生成 64 位十六进制随机 PSK
- `--rotate-snell-psk`：显式轮换已有 Snell PSK

如果要使用域名或指定连接地址：

```bash
sudo kp install snell --snell-host snell.example.com
```

服务端会下载官方 `snell-server-v5.0.1-linux-amd64.zip` 或 `snell-server-v5.0.1-linux-aarch64.zip`，并按仓库中固定的 SHA-256 校验后安装为 `/usr/local/bin/snell-server`。配置位于 `/etc/snell/snell-server.conf`，systemd 服务为 `snell-server.service`。

防火墙需要同时放行该端口的 TCP 和 UDP。Snell v5 的 UDP relay 和 QUIC Proxy Mode 依赖同端口 UDP；只放行 TCP 会导致 UDP/QUIC 相关能力不可用。

部署后生成 Surge 客户端配置 `/root/proxy-stack-clients/snell-<host>.surge`：

```ini
[Proxy]
SNELL-203.0.113.10 = snell, 203.0.113.10, 6160, psk=<PSK>, version=5
```

也可以通过命令导出：

```bash
sudo kp export --format surge
sudo kp export --format json
```

当前 Clash/Mihomo、list、Surge 和 JSON 导出都包含 Snell v5；URI 导出仍只包含支持 URI 的节点，因为 Snell 没有通用 URI 方案。Surge Mac 6.4.4 支持到 Snell v5，Snell v6 需要更新的 Surge 客户端。

Snell 以性能为主要设计目标，官方明确说明其不提供前向保密和专门防重放机制；如果安全属性优先，应继续使用 XHTTP、REALITY 或 AnyTLS 等 TLS 方案。

## Web 管理面板

```bash
sudo bash /usr/local/lib/kp/scripts/install-web-panel.sh
```

安装后在浏览器打开 `http://127.0.0.1:8787`，或使用安装脚本打印的 SSH 隧道地址。面板支持状态总览、部署向导、节点管理、配置导出、任务日志与 BBR 调优。

部署向导里可以直接为 XHTTP 与 XHTTP + REALITY 选择上行模式；节点管理卡片上的「上行模式」下拉框可在 `packet-up`、`stream-up`、`auto` 之间切换，变更以任务形式执行并展示完整日志。详细说明见 `web/README.md`。

当前 Web 面板尚未支持 Snell 的部署、卸载和健康检查；已部署的 Snell 节点会显示在节点列表中，并包含在 list、Clash/Mihomo、Surge 和 JSON 导出中。

## 卸载

```bash
sudo kp uninstall all
sudo kp uninstall all --yes
sudo kp uninstall xhttp --yes
sudo kp uninstall xhttp-reality --yes
sudo kp uninstall snell --yes
```

部分卸载会先备份当前状态，再删除选中节点并重建剩余节点。如果重建失败，会自动恢复卸载前的 Nginx、Xray、sing-box、状态文件、客户端配置和静态站；证书、静态站与核心二进制的 `--purge-*` 删除只在卸载成功后执行。

## 配置与状态

- 状态文件：`/etc/nginx-proxy-stack/state.json`，XHTTP 节点通过 `xhttp.mode`、`xhttp-reality` 节点通过 `xhttp_reality.mode` 记录上行模式
- 客户端配置：`/root/proxy-stack-clients`
- Snell 服务端配置：`/etc/snell/snell-server.conf`
- Snell systemd 服务：`snell-server.service`
- 部署备份：`/etc/nginx-proxy-stack/backups`
- 卸载备份：`/root/proxy-stack-uninstall-backups`
- 快捷命令：`/usr/local/bin/kp`
- 已安装脚本：`/usr/local/lib/kp`
- BBR 调优配置：`/etc/sysctl.d/99-zz-bbrv3-optimized.conf`
- BBR 调优备份：`/root/network-tuning-backups`
- BBR 开机队列服务：`bbrv3-network-tune.service`
- SSH 仅密钥配置：`/etc/ssh/sshd_config.d/00-kp-key-only.conf`（或 `/etc/ssh/sshd_config` 顶部 kp 托管块）

状态文件和客户端配置包含敏感凭据，权限仅允许 root 读取。

安装、卸载、配置导出、快捷命令更新和 BBR 修改共用 `/run/kp-proxy-stack.lock`。已有 kp 操作执行时会等待最多 30 秒，避免并发修改状态和服务。可通过 `KP_LOCK_FILE` 和 `KP_LOCK_TIMEOUT` 调整。

复用已有证书时，kp 会同时验证证书域名、私钥匹配、有效期和 Certbot renewal 配置；`kp doctor` 也会检查自动续期配置是否有效，并校验状态文件中的上行模式取值。

## 静态伪装站

默认静态站会按域名和随机种子组合不同主题、布局、配色、文案、页面结构和资源，不再与协议固定绑定。已存在的静态站默认复用；修改模板后需要使用 `FORCE_SITE_REWRITE=1` 才会重新生成。

安装 Nginx 协议时可以选择生成式站点内容。交互安装会给出选项；非交互安装默认 `auto`，也可以显式指定：

```bash
sudo kp install reality --site-profile notes
sudo kp install xhttp --xhttp-domain x.example.com --site-profile software
sudo STATIC_SITE_PROFILE=docs kp install all
```

| `--site-profile` | 站点内容 | 额外页面 |
| --- | --- | --- |
| `auto` | 新节点随机主题，已有节点沿用当前站点 | 随主题变化 |
| `studio` | 设计 / 开发工作室 | `/services/` |
| `software` | 软件产品 / SaaS | `/features/` |
| `notes` | 技术博客 / 工作笔记 | `/archive/` |
| `advisory` | 技术咨询 / 顾问 | `/engagements/` |
| `products` | 独立产品公司 | `/catalog/` |
| `docs` | 产品文档 / 技术支持 | `/guides/` |

选择结果记录在状态文件的 `site_profile` 字段中。已有节点未指定 `--site-profile` 时沿用原记录；显式指定且与当前记录不同时会重建本次安装协议的静态站，不需要同时设置 `FORCE_SITE_REWRITE=1`。`kp install xhttp --site-profile studio` 也可以在部署后切换已有节点的站点内容。Web 面板部署向导提供同样的选择。

需要更高伪装效果时，可以为每个域名提供独立真实站点（设置 `STATIC_SITE_SOURCE_ROOT` 时优先使用自定义站点，`--site-profile` 不再影响其内容）：

```text
/srv/proxy-sites/
├── xhttp.example.com/
│   └── index.html
├── reality.example.com/
│   └── index.html
└── anytls.example.com/
    └── index.html
```

```bash
sudo STATIC_SITE_SOURCE_ROOT=/srv/proxy-sites \
  FORCE_SITE_REWRITE=1 \
  kp install all --repair-existing
```

也可以用 `STATIC_SITE_SEED` 固定默认生成站的选择结果，便于重复部署。未设置时每次重新生成会随机选择主题和布局。

## 安全说明

- 脚本只适用于专用服务器，不应与其它 Web 服务共用 80/443。
- 公网 443 由 Nginx stream 根据 SNI 转发。
- Snell 使用独立端口，不参与 Nginx 443 SNI 分流；防火墙只应按需放行它的 TCP/UDP 端口。
- 公网 443 到后端的链路启用 PROXY protocol，XHTTP 与 REALITY 会保留真实客户端 IP。
- sing-box 1.13+ 已移除入站 PROXY protocol 支持；AnyTLS 通过本机 Nginx stream relay 消费 PROXY 头，真实 IP 可从入口审计日志获取。
- 入口审计日志默认写入 `/var/log/nginx/proxy-stack-stream.log`；设置 `STREAM_CONN_LIMIT` 可启用按真实 IP 的并发连接限制（`0` 表示不限制）。
- 默认固定 Xray 与 sing-box 版本，避免自动升级导致配置不可复现。
- 部署失败会从本次备份自动回滚；部分卸载失败也会恢复到卸载前状态。
- 支持的安装模式只安装和重启本次涉及的协议组件，不会因 AnyTLS 安装或修复而无谓重启 Xray。
- 核心二进制使用 GitHub Release 摘要校验；固定版本安装时建议同时设置 `KP_ARCHIVE_SHA256`。

## 开发与测试

```bash
shellcheck -x install.sh scripts/*.sh scripts/lib/*.sh tests/run.sh
bash tests/run.sh
```

CI 会在每次 push 和 pull request 时执行 Bash 语法检查、ShellCheck 和自动化测试。发布时使用与 `VERSION` 一致的 `vX.Y.Z` 标签，GitHub Release 工作流会生成源码归档与 SHA-256 文件。

项目采用 MIT License。
