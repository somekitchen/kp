# kp

Debian/Ubuntu 上的 Nginx 代理栈部署工具，通过 Nginx stream 按 SNI 在同一台服务器上复用公网 443：

- XHTTP：Nginx TLS + XHTTP packet-up
- REALITY：Xray VLESS TCP + REALITY
- AnyTLS：sing-box
- Let's Encrypt HTTP-01 证书与自动续期
- Clash / Surge / URI / JSON 客户端配置导出
- 安装前检查、配置校验、失败回滚和健康检查

## 支持环境

- Debian / Ubuntu
- systemd
- 公网 80/TCP、443/TCP
- 全新服务器或未占用 80/443 的服务器

## 一键安装

```bash
curl -fsSL https://github.com/somekitchen/kp/raw/refs/heads/main/install.sh | sudo bash
```

安装后使用 `kl`：

```bash
sudo kl install
sudo kl uninstall
```

`kl install` 默认安装全部协议，`kl uninstall` 默认卸载全部协议。

也可以从源码目录安装：

```bash
git clone https://github.com/somekitchen/kp.git
cd kp
sudo bash install.sh
```

非交互部署全部协议：

```bash
sudo kl install \
  --xhttp-domain xhttp.example.com \
  --reality-domain reality.example.com \
  --anytls-domain anytls.example.com \
  --email you@example.com
```

## 常用命令

```bash
sudo kl status
sudo kl nodes
sudo kl doctor
sudo kl export --format clash
sudo kl export --format surge --output ./surge-nodes.conf
sudo kl export --format uri
sudo kl export --format json --output ./nodes.json
```

## 安装模式

```bash
sudo kl install --mode xhttp --xhttp-domain xhttp.example.com
sudo kl install --mode reality --reality-domain reality.example.com
sudo kl install --mode anytls --anytls-domain anytls.example.com
sudo kl install --mode all
```

默认只处理本次 `--mode` 对应协议。已有 XHTTP 密钥默认复用，只有显式传入 `--rotate-xhttp-key` 才会轮换。

需要同时重检并修复其它已安装协议时：

```bash
sudo kl install --mode xhttp --repair-existing
```

## 卸载

```bash
sudo kl uninstall
sudo kl uninstall --yes
sudo kl uninstall --mode xhttp --yes
```

## 配置与状态

- 状态文件：`/etc/nginx-proxy-stack/state.json`
- 客户端配置：`/root/proxy-stack-clients`
- 部署备份：`/etc/nginx-proxy-stack/backups`
- 快捷命令：`/usr/local/bin/kl`
- 已安装脚本：`/usr/local/lib/kp`

状态文件和客户端配置包含敏感凭据，权限仅允许 root 读取。

## 安全说明

- 脚本只适用于专用服务器，不应与其它 Web 服务共用 80/443。
- 公网 443 由 Nginx stream 根据 SNI 转发。
- 当前混合 SNI 架构不保留真实客户端 IP；需要按 IP 审计或限速时应改造 PROXY protocol 架构。
- 默认固定 Xray 与 sing-box 版本，避免自动升级导致配置不可复现。
- 部署失败会尝试从本次备份自动回滚。
