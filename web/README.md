# kp Control Web 面板

`web/` 目录包含 kp Web 管理面板的前端静态资源和仅依赖 Python 标准库的后端实现。

## 安装

```bash
sudo bash /usr/local/lib/kp/scripts/install-web-panel.sh
```

交互安装会提示监听地址、管理员账号和密码；留空时自动生成安全随机值，并在结束时打印凭据与 SSH 隧道命令。

非交互安装：

```bash
sudo bash /usr/local/lib/kp/scripts/install-web-panel.sh --non-interactive \
  --listen 127.0.0.1:8787 \
  --username admin \
  --password-file /root/panel-password
```

卸载：

```bash
sudo bash /usr/local/lib/kp/scripts/uninstall-web-panel.sh --yes
sudo bash /usr/local/lib/kp/scripts/uninstall-web-panel.sh --yes --purge
```

默认只监听 `127.0.0.1:8787`，通过 SSH 隧道访问。需要公网 HTTP 时必须显式选择公网模式并在面板配置中允许。

## 功能

- 概览：Nginx、Xray、sing-box、Certbot 服务状态，证书剩余天数，节点列表，BBR 与系统资源占用。
- 部署向导：协议多选、域名配置、VLESS Encryption 开关、XHTTP 上行模式选择（`packet-up` / `stream-up` / `auto`）、伪装站点内容选择、执行进度与日志。
- 节点管理：凭据脱敏显示、复制 URI 或 Snell 配置、下载 YAML，以及 XHTTP / XHTTP + REALITY 的上行模式切换。
- 配置导出：节点列表（URI + Snell）、Clash/Mihomo、Surge、JSON 预览与下载。
- 运行日志与系统设置：任务日志、健康检查、BBR 调优、卸载全部节点。

当前 Web 面板尚未支持 Snell 的部署、卸载和健康检查；Snell 的安装与卸载请使用 `kp install snell`、`kp uninstall snell` 等 CLI 命令。已部署的 Snell 节点会显示在节点列表中，并包含在 list、Clash/Mihomo、Surge 和 JSON 导出中。

上行模式切换在节点卡片上直接选择即可，后端会以任务形式执行 `kp install <协议> --<协议>-mode <模式> --no-install-cli`，并设置 `SKIP_CERT_DRY_RUN=1`，因此不会重新申请证书。切换完成后页面会自动刷新节点状态，客户端需要重新导入新的 YAML 或 URI。

## 目录与文件

- 面板配置：`/etc/kp-web/config.json`
- 管理员凭据：`/etc/kp-web/auth.json`（scrypt 哈希，权限 `0600`）
- 任务记录与日志：`/var/lib/kp-web/jobs`
- systemd 服务：`/etc/systemd/system/kp-web.service`
- 前端资源：随安装脚本复制到 `/usr/local/lib/kp/web`

## HTTP 接口

除 `/api/login`、`/api/session` 与静态资源外，所有接口都需要登录会话，写操作还需要 `X-CSRF-Token`。

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| POST | `/api/login` | 管理员登录，返回 CSRF token |
| POST | `/api/logout` | 退出登录 |
| GET | `/api/session` | 当前会话状态 |
| GET | `/api/status` | 服务、证书、节点、系统资源、任务摘要 |
| GET | `/api/nodes` | 节点列表（含 `mode` 字段） |
| GET | `/api/jobs` | 最近任务列表 |
| GET | `/api/jobs/<id>?offset=N` | 任务详情与增量日志 |
| POST | `/api/deploy` | 提交部署任务，支持 `protocols`、`domains`、`email`、`vless_encryption`、`vless_auth`、`xhttp_mode`、`xhttp_reality_mode`、`site_profile`（`auto` / `studio` / `software` / `notes` / `advisory` / `products` / `docs`） |
| POST | `/api/xhttp-mode` | 切换上行模式，参数 `protocol`（`xhttp` / `xhttp-reality`）与 `mode` |
| POST | `/api/doctor` | 运行健康检查 |
| POST | `/api/bbr/enable` | 运行自适应 BBR 调优 |
| POST | `/api/uninstall` | 卸载指定目标 |
| POST | `/api/export` | 生成导出内容，参数 `format` |

## 后端安全约束

- Web 进程默认绑定回环地址；非本机监听必须显式允许 HTTP。
- 面板以 root 运行是因为需要调用特权部署脚本；后续版本应拆分 root helper。
- 长操作全部作为后台任务执行，状态持久化并流式输出日志。
- 不提供任意 shell 命令执行接口，所有命令由固定模板拼装。
- 认证使用 scrypt 哈希、登录限速、CSRF 校验，危险操作需要二次确认。
