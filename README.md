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

## 快速开始

```bash
git clone https://github.com/somekitchen/kp.git
cd kp
sudo bash scripts/deploy-nginx-proxy-stack.sh
```

非交互部署全部协议：

```bash
sudo bash scripts/deploy-nginx-proxy-stack.sh install --mode all \
  --xhttp-domain xhttp.example.com \
  --reality-domain reality.example.com \
  --anytls-domain anytls.example.com \
  --email you@example.com
```

首次执行 install 会自动安装快捷命令：

```bash
sudo proxy-stack status
sudo proxy-stack doctor
sudo proxy-stack nodes
```

也可以单独安装或更新快捷命令：

```bash
sudo bash scripts/deploy-nginx-proxy-stack.sh install-cli
```

## 常用命令

```bash
sudo proxy-stack status
sudo proxy-stack nodes
sudo proxy-stack doctor
sudo proxy-stack export --format clash
sudo proxy-stack export --format surge --output ./surge-nodes.conf
sudo proxy-stack export --format uri
sudo proxy-stack export --format json --output ./nodes.json
```

## 安装模式

```bash
sudo proxy-stack install --mode xhttp --xhttp-domain xhttp.example.com
sudo proxy-stack install --mode reality --reality-domain reality.example.com
sudo proxy-stack install --mode anytls --anytls-domain anytls.example.com
sudo proxy-stack install --mode all
```

默认只处理本次 `--mode` 对应协议。已有 XHTTP 密钥默认复用，只有显式传入 `--rotate-xhttp-key` 才会轮换。

需要同时重检并修复其它已安装协议时：

```bash
sudo proxy-stack install --mode xhttp --repair-existing
```

## 卸载

```bash
sudo bash scripts/uninstall-nginx-xhttp-reality.sh
sudo bash scripts/uninstall-nginx-xhttp-reality.sh --mode xhttp --yes
sudo bash scripts/uninstall-nginx-xhttp-reality.sh --mode all --yes
```

## 配置与状态

- 状态文件：`/etc/nginx-proxy-stack/state.json`
- 客户端配置：`/root/proxy-stack-clients`
- 部署备份：`/etc/nginx-proxy-stack/backups`
- 快捷命令：`/usr/local/bin/proxy-stack`
- 已安装脚本：`/usr/local/lib/proxy-stack`

状态文件和客户端配置包含敏感凭据，权限仅允许 root 读取。

## 安全说明

- 脚本只适用于专用服务器，不应与其它 Web 服务共用 80/443。
- 公网 443 由 Nginx stream 根据 SNI 转发。
- 当前混合 SNI 架构不保留真实客户端 IP；需要按 IP 审计或限速时应改造 PROXY protocol 架构。
- 默认固定 Xray 与 sing-box 版本，避免自动升级导致配置不可复现。
- 部署失败会尝试从本次备份自动回滚。
