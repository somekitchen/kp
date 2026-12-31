#!/usr/bin/env bash
# 兼容用 sh 启动，脚本主体依赖 Bash。
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
set -Eeuo pipefail
umask 077

# 在单台 Debian/Ubuntu 服务器上部署 XHTTP、REALITY、XHTTP + REALITY、AnyTLS 和 Snell。
# 公网 443 由 Nginx stream 按 SNI 分流，本机 Nginx HTTPS 监听 8443。
# AnyTLS 由 sing-box 在 127.0.0.1:8445 终止 TLS。
#
# XHTTP 可选开启 VLESS Encryption（ML-KEM-768 + X25519，抗量子/前向安全），
# 默认关闭；参数由 `xray vlessenc` 生成并写入状态文件。
# 注意：sing-box 内核不支持 VLESS Encryption，开启后该节点只能在
# Xray 内核客户端与 mihomo >= 1.19.13 上使用。
#
# 用法：
#   sudo bash deploy-nginx-proxy-stack.sh
#   sudo bash deploy-nginx-proxy-stack.sh install --mode all \
#     --xhttp-domain xhttp.example.com \
#     --reality-domain reality.example.com \
#     --email you@example.com
#   sudo bash deploy-nginx-proxy-stack.sh install --mode xhttp \
#     --xhttp-domain xhttp.example.com
#   sudo bash deploy-nginx-proxy-stack.sh install --mode reality \
#     --reality-domain reality.example.com
#   sudo bash deploy-nginx-proxy-stack.sh status
#   sudo bash deploy-nginx-proxy-stack.sh nodes
#
# 适用：全新的 Debian/Ubuntu 专用服务器，80/443 未承载其它站点。

SCRIPT_PATH="${BASH_SOURCE[0]}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
VERSION_FILE="${KP_VERSION_FILE:-}"
LOCK_FILE="${KP_LOCK_FILE:-/run/kp-proxy-stack.lock}"
LOCK_TIMEOUT="${KP_LOCK_TIMEOUT:-30}"

STATE_DIR="/etc/nginx-proxy-stack"
STATE_FILE="${STATE_DIR}/state.json"
BACKUP_ROOT="${STATE_DIR}/backups"
NGINX_CONF="${NGINX_CONF:-/etc/nginx/nginx.conf}"
NGINX_SITES_AVAILABLE="${NGINX_SITES_AVAILABLE:-/etc/nginx/sites-available}"
NGINX_SITES_ENABLED="${NGINX_SITES_ENABLED:-/etc/nginx/sites-enabled}"
NGINX_STREAM_DIR="${NGINX_STREAM_DIR:-/etc/nginx/proxy-stack}"
NGINX_STREAM_FILE="${NGINX_STREAM_FILE:-${NGINX_STREAM_DIR}/stream.conf}"
NGINX_HTTP_SITE="${NGINX_SITES_AVAILABLE}/proxy-stack-http"
XRAY_CONFIG="/usr/local/etc/xray/proxy-stack.json"
XRAY_SERVICE_NAME="xray-proxy-stack"
XRAY_SERVICE_FILE="/etc/systemd/system/${XRAY_SERVICE_NAME}.service"
XRAY_USER="xray-proxy"
SING_BOX_CONFIG_DIR="${SING_BOX_CONFIG_DIR:-/usr/local/etc/sing-box}"
SING_BOX_CONFIG="${SING_BOX_CONFIG:-${SING_BOX_CONFIG_DIR}/anytls.json}"
SING_BOX_SERVICE_NAME="sing-box-anytls"
SING_BOX_SERVICE_FILE="/etc/systemd/system/${SING_BOX_SERVICE_NAME}.service"
SING_BOX_SERVICE_DROPIN_DIR="${SING_BOX_SERVICE_FILE}.d"
SING_BOX_USER="sing-box-anytls"
SING_BOX_BIN="/usr/local/bin/sing-box"
SING_BOX_CERT_DIR="${SING_BOX_CERT_DIR:-/etc/sing-box/anytls}"
SING_BOX_CERT_ROOT="${SING_BOX_CERT_ROOT:-$(dirname "${SING_BOX_CERT_DIR}")}"
SING_BOX_CERT_FILE="${SING_BOX_CERT_DIR}/fullchain.pem"
SING_BOX_KEY_FILE="${SING_BOX_CERT_DIR}/privkey.pem"
SNELL_BIN="${SNELL_BIN:-/usr/local/bin/snell-server}"
SNELL_CONFIG_DIR="${SNELL_CONFIG_DIR:-/etc/snell}"
SNELL_CONFIG="${SNELL_CONFIG:-${SNELL_CONFIG_DIR}/snell-server.conf}"
SNELL_SERVICE_NAME="${SNELL_SERVICE_NAME:-snell-server}"
SNELL_SERVICE_FILE="${SNELL_SERVICE_FILE:-/etc/systemd/system/${SNELL_SERVICE_NAME}.service}"
SNELL_USER="${SNELL_USER:-snell}"
SNELL_VERSION="v5.0.1"
NAIVE_BIN="${NAIVE_BIN:-/usr/local/bin/naive-server}"
NAIVE_CONFIG_DIR="${NAIVE_CONFIG_DIR:-/etc/naiveproxy}"
NAIVE_CONFIG="${NAIVE_CONFIG:-${NAIVE_CONFIG_DIR}/server.json}"
NAIVE_SERVICE_NAME="naiveproxy"
NAIVE_SERVICE_FILE="/etc/systemd/system/${NAIVE_SERVICE_NAME}.service"
NAIVE_USER="naiveproxy"
NAIVE_VERSION="${NAIVE_VERSION:-v154.0.8037.49-5}"
CADDY_NAIVE_VERSION="${CADDY_NAIVE_VERSION:-v2.11.7-naive2}"
CADDY_BIN="${CADDY_BIN:-/usr/local/bin/caddy-naive}"
CADDY_CONFIG_DIR="${CADDY_CONFIG_DIR:-/etc/caddy-naive}"
CADDY_CONFIG="${CADDY_CONFIG:-${CADDY_CONFIG_DIR}/Caddyfile}"
CADDY_SERVICE_NAME="caddy-naive"
CADDY_SERVICE_FILE="/etc/systemd/system/${CADDY_SERVICE_NAME}.service"
CADDY_USER="caddy-naive"
NAIVE_PORT_EXPLICIT=0
[[ -n "${NAIVE_PORT:-}" ]] && NAIVE_PORT_EXPLICIT=1
NAIVE_PORT="${NAIVE_PORT:-8449}"
NAIVE_DOMAIN="${NAIVE_DOMAIN:-}"
NAIVE_USERNAME="${NAIVE_USERNAME:-}"
NAIVE_PASSWORD="${NAIVE_PASSWORD:-}"
ROTATE_NAIVE_PASSWORD="${ROTATE_NAIVE_PASSWORD:-0}"
FORCE_NAIVE_INSTALL="${FORCE_NAIVE_INSTALL:-0}"
FORCE_CADDY_INSTALL="${FORCE_CADDY_INSTALL:-0}"
CLIENT_DIR="/root/proxy-stack-clients"
WEB_ROOT="${WEB_ROOT:-/var/www}"
ACME_ROOT="${ACME_ROOT:-${WEB_ROOT}/certbot}"
STATIC_SITE_SOURCE_ROOT="${STATIC_SITE_SOURCE_ROOT:-}"
STATIC_SITE_SEED="${STATIC_SITE_SEED:-}"
STATIC_SITE_PROFILE="${STATIC_SITE_PROFILE:-}"
SITE_PROFILE_EXPLICIT=0
[[ -n "${STATIC_SITE_PROFILE}" ]] && SITE_PROFILE_EXPLICIT=1
SITE_PROFILE="${STATIC_SITE_PROFILE:-auto}"
CERT_HOOK="/etc/letsencrypt/renewal-hooks/deploy/10-proxy-stack-reload-nginx.sh"
CERTBOT_RENEWAL_DIR="${CERTBOT_RENEWAL_DIR:-/etc/letsencrypt/renewal}"
CLI_NAME="${CLI_NAME:-proxy-stack}"
CLI_INSTALL_DIR="${CLI_INSTALL_DIR:-/usr/local/lib/proxy-stack}"
CLI_BIN="${CLI_BIN:-/usr/local/bin/${CLI_NAME}}"

NGINX_HTTPS_PORT_EXPLICIT=0
[[ -n "${NGINX_HTTPS_PORT:-}" ]] && NGINX_HTTPS_PORT_EXPLICIT=1
NGINX_HTTPS_PORT="${NGINX_HTTPS_PORT:-8443}"
NGINX_HTTPS_FALLBACK_PORT_EXPLICIT=0
[[ -n "${NGINX_HTTPS_FALLBACK_PORT:-}" ]] && NGINX_HTTPS_FALLBACK_PORT_EXPLICIT=1
NGINX_HTTPS_FALLBACK_PORT="${NGINX_HTTPS_FALLBACK_PORT:-8446}"
ANYTLS_RELAY_PORT_EXPLICIT=0
[[ -n "${ANYTLS_RELAY_PORT:-}" ]] && ANYTLS_RELAY_PORT_EXPLICIT=1
ANYTLS_RELAY_PORT="${ANYTLS_RELAY_PORT:-8447}"
STREAM_LOG="${STREAM_LOG:-/var/log/nginx/proxy-stack-stream.log}"
NGINX_VER=""
XHTTP_PORT_EXPLICIT=0
[[ -n "${XHTTP_PORT:-}" ]] && XHTTP_PORT_EXPLICIT=1
XHTTP_PORT="${XHTTP_PORT:-10880}"
REALITY_PORT_EXPLICIT=0
[[ -n "${REALITY_PORT:-}" ]] && REALITY_PORT_EXPLICIT=1
REALITY_PORT="${REALITY_PORT:-8444}"
XHTTP_REALITY_PORT_EXPLICIT=0
[[ -n "${XHTTP_REALITY_PORT:-}" ]] && XHTTP_REALITY_PORT_EXPLICIT=1
XHTTP_REALITY_PORT="${XHTTP_REALITY_PORT:-8448}"
ANYTLS_PORT_EXPLICIT=0
[[ -n "${ANYTLS_PORT:-}" ]] && ANYTLS_PORT_EXPLICIT=1
ANYTLS_PORT="${ANYTLS_PORT:-8445}"
SNELL_PORT_EXPLICIT=0
[[ -n "${SNELL_PORT:-}" ]] && SNELL_PORT_EXPLICIT=1
SNELL_PORT="${SNELL_PORT:-6160}"
# XHTTP 客户端复用参数：客户端 YAML 的 reuse-settings 与分享链接的 extra 共用同一组值。
XHTTP_MAX_CONNECTIONS=1
XHTTP_H_MAX_REUSABLE_SECS=300
XHTTP_H_MAX_REQUEST_TIMES=1000
XHTTP_H_KEEP_ALIVE_PERIOD=30
# REALITY 客户端是否启用 X25519MLKEM768 握手（mihomo 的 reality-opts 与分享链接共用）。
REALITY_SUPPORT_MLKEM=true
CERT_EMAIL="${CERT_EMAIL:-}"
CERT_MIN_VALID_DAYS="${CERT_MIN_VALID_DAYS:-7}"
FORCE_CERT_REISSUE="${FORCE_CERT_REISSUE:-0}"
FORCE_SITE_REWRITE="${FORCE_SITE_REWRITE:-0}"
FORCE_XRAY_INSTALL="${FORCE_XRAY_INSTALL:-0}"
SKIP_CERT_DRY_RUN="${SKIP_CERT_DRY_RUN:-0}"
XHTTP_DOMAIN="${XHTTP_DOMAIN:-}"
NAIVE_DOMAIN="${NAIVE_DOMAIN:-}"
REALITY_DOMAIN="${REALITY_DOMAIN:-}"
XHTTP_REALITY_DOMAIN="${XHTTP_REALITY_DOMAIN:-}"
ANYTLS_DOMAIN="${ANYTLS_DOMAIN:-}"
XHTTP_UUID="${XHTTP_UUID:-}"
XHTTP_PATH="${XHTTP_PATH:-}"
XHTTP_REALITY_UUID="${XHTTP_REALITY_UUID:-}"
XHTTP_REALITY_PATH="${XHTTP_REALITY_PATH:-}"
XHTTP_MODE_EXPLICIT=0
[[ -n "${XHTTP_MODE:-}" ]] && XHTTP_MODE_EXPLICIT=1
XHTTP_MODE="${XHTTP_MODE:-packet-up}"
XHTTP_REALITY_MODE_EXPLICIT=0
[[ -n "${XHTTP_REALITY_MODE:-}" ]] && XHTTP_REALITY_MODE_EXPLICIT=1
XHTTP_REALITY_MODE="${XHTTP_REALITY_MODE:-packet-up}"
XHTTP_VLESS_ENCRYPTION="${XHTTP_VLESS_ENCRYPTION:-}"
XHTTP_VLESS_AUTH_EXPLICIT=0
[[ -n "${XHTTP_VLESS_AUTH:-}" ]] && XHTTP_VLESS_AUTH_EXPLICIT=1
XHTTP_VLESS_AUTH="${XHTTP_VLESS_AUTH:-mlkem}"
FORCE_XHTTP_KEY_ROTATION="${FORCE_XHTTP_KEY_ROTATION:-0}"
XHTTP_ENCRYPTION="${XHTTP_ENCRYPTION:-}"
XHTTP_DECRYPTION="${XHTTP_DECRYPTION:-}"
XHTTP_REALITY_VLESS_ENCRYPTION="${XHTTP_REALITY_VLESS_ENCRYPTION:-}"
XHTTP_REALITY_VLESS_AUTH_EXPLICIT=0
[[ -n "${XHTTP_REALITY_VLESS_AUTH:-}" ]] && XHTTP_REALITY_VLESS_AUTH_EXPLICIT=1
XHTTP_REALITY_VLESS_AUTH="${XHTTP_REALITY_VLESS_AUTH:-mlkem}"
FORCE_XHTTP_REALITY_KEY_ROTATION="${FORCE_XHTTP_REALITY_KEY_ROTATION:-0}"
XHTTP_REALITY_ENCRYPTION="${XHTTP_REALITY_ENCRYPTION:-}"
XHTTP_REALITY_DECRYPTION="${XHTTP_REALITY_DECRYPTION:-}"
ANYTLS_PASSWORD="${ANYTLS_PASSWORD:-}"
SNELL_HOST="${SNELL_HOST:-}"
SNELL_PSK="${SNELL_PSK:-}"
ROTATE_SNELL_PSK="${ROTATE_SNELL_PSK:-0}"
XRAY_VERSION="${XRAY_VERSION:-v26.11.9}"
SING_BOX_VERSION="${SING_BOX_VERSION:-v1.14.6}"
FORCE_SING_BOX_INSTALL="${FORCE_SING_BOX_INSTALL:-0}"
FORCE_SNELL_INSTALL="${FORCE_SNELL_INSTALL:-0}"
REPAIR_EXISTING="${REPAIR_EXISTING:-0}"
INSTALL_CLI="${INSTALL_CLI:-1}"
BACKUP_KEEP="${BACKUP_KEEP:-10}"
CERT_DRY_RUN_TIMEOUT="${CERT_DRY_RUN_TIMEOUT:-180}"
CERT_DRY_RUN_STRICT="${CERT_DRY_RUN_STRICT:-0}"
REALITY_MIN_CLIENT_VER="${REALITY_MIN_CLIENT_VER:-1.8.2}"
STREAM_CONN_LIMIT="${STREAM_CONN_LIMIT:-0}"
NGINX_MIN_VERSION="${NGINX_MIN_VERSION:-1.18.0}"
SYSTEMD_MIN_VERSION="${SYSTEMD_MIN_VERSION:-245}"
SHOW_SECRETS="${SHOW_SECRETS:-0}"

ACTION=""
MODE="${MODE:-}"
EXPORT_FORMAT="${EXPORT_FORMAT:-clash}"
INTERACTIVE=0
BACKUP_DIR=""
TMP_RUNTIME=""
NEW_STATE_FILE=""
NEW_CERT_COUNT=0
INSTALL_TX_ACTIVE=0
INSTALL_TX_KIND="stack"
INSTALL_COMMITTED=0

info() {
  printf '==> %s\n' "$*"
}

warn() {
  printf '警告：%s\n' "$*" >&2
}

die() {
  printf '错误：%s\n' "$*" >&2
  exit 1
}

# shellcheck source=lib/static-site.sh
source "${SCRIPT_DIR}/lib/static-site.sh"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
if [[ -z "${VERSION_FILE}" ]]; then
  VERSION_FILE="$(kp_find_version_file "${SCRIPT_DIR}" || true)"
fi

usage() {
  cat <<'USAGE'
在单台 Debian/Ubuntu 服务器上部署 XHTTP、REALITY、XHTTP + REALITY、AnyTLS、Snell 和 NaiveProxy。
NaiveProxy 使用 Caddy forwardproxy 直接监听公网 443，不复用 Nginx stream；
首次安装 NaiveProxy 时，服务器上不能已有本脚本或其它服务占用 443。
其余各节点使用不同域名和独立证书，并通过 Nginx stream 按 SNI 共用公网 443。
AnyTLS 使用本机 sing-box 终止 TLS，当前不支持 HTTPS 静态站回落。
Snell 使用官方 v5.0.1 服务端，监听独立端口，不走 Nginx 443 SNI 分流。

交互安装：
  sudo bash deploy-nginx-proxy-stack.sh

非交互安装：
  sudo bash deploy-nginx-proxy-stack.sh install --mode all \
    --xhttp-domain x.http.example.com \
    --reality-domain r.example.com \
    --xhttp-reality-domain xr.example.com \
    --anytls-domain a.example.com \
    --email you@example.com

  sudo bash deploy-nginx-proxy-stack.sh install --mode xhttp \
    --xhttp-domain x.http.example.com

切换已有 XHTTP 节点上行模式（packet-up / stream-up / auto）：
  sudo bash deploy-nginx-proxy-stack.sh install --mode xhttp --xhttp-mode stream-up
  sudo bash deploy-nginx-proxy-stack.sh install --mode xhttp-reality --xhttp-reality-mode auto

  sudo bash deploy-nginx-proxy-stack.sh install --mode reality \
    --reality-domain r.example.com

  sudo bash deploy-nginx-proxy-stack.sh install --mode naiveproxy \
    --naive-domain n.example.com \
    --email you@example.com

  sudo bash deploy-nginx-proxy-stack.sh install --mode xhttp-reality \
    --xhttp-reality-domain xr.example.com

  sudo bash deploy-nginx-proxy-stack.sh install --mode anytls \
    --anytls-domain a.example.com

  sudo bash deploy-nginx-proxy-stack.sh install --mode snell \
    --snell-host 203.0.113.10 \
    --snell-port 6160

查看健康状态：
  sudo bash deploy-nginx-proxy-stack.sh status

查看全部节点信息：
  sudo bash deploy-nginx-proxy-stack.sh nodes
  sudo bash deploy-nginx-proxy-stack.sh info
  sudo bash deploy-nginx-proxy-stack.sh nodes --show-secrets

安装快捷命令：
  sudo bash deploy-nginx-proxy-stack.sh install-cli
  安装后可直接使用：sudo proxy-stack status

健康检查：
  sudo proxy-stack doctor

导出客户端配置（直接打印到标准输出，不写任何文件）：
  sudo bash deploy-nginx-proxy-stack.sh export --format clash
  sudo bash deploy-nginx-proxy-stack.sh export --format surge
  sudo bash deploy-nginx-proxy-stack.sh export --format uri
  sudo bash deploy-nginx-proxy-stack.sh export --format json
  sudo bash deploy-nginx-proxy-stack.sh export --format list

参数：
  --format clash|surge|uri|json|list
  --mode all|xhttp|reality|xhttp-reality|anytls|snell|naiveproxy
  all 不包含 Snell，Snell 需要显式指定 --mode snell
  naiveproxy 使用独立 Caddy :443，不能与现有 Nginx 协议并存
  --xhttp-domain DOMAIN
  --reality-domain DOMAIN
  --xhttp-reality-domain DOMAIN
  --anytls-domain DOMAIN
  --naive-domain DOMAIN
  --naive-username USER
  --naive-password PASSWORD
  --rotate-naive-password
  --email EMAIL
  --xhttp-uuid UUID
  --xhttp-path PATH
  --xhttp-port PORT
  --xhttp-reality-uuid UUID
  --xhttp-reality-path PATH
  --xhttp-reality-port PORT
  --xhttp-mode packet-up|stream-up|auto
  XHTTP 上行模式，默认 packet-up
  --xhttp-reality-mode packet-up|stream-up|auto
  XHTTP + REALITY 上行模式，默认 packet-up
 --xhttp-vless-encryption 0|1
  为 XHTTP 节点开启 VLESS Encryption，默认 0（关闭）
 --xhttp-vless-auth mlkem|x25519
  VLESS Encryption 的身份认证方式，默认 mlkem（抗量子）
  --rotate-xhttp-key
  显式轮换已有 XHTTP 节点的 VLESS Encryption 密钥
  --xhttp-reality-vless-encryption 0|1
  为 XHTTP + REALITY 节点开启 VLESS Encryption，默认 0（关闭）
  --xhttp-reality-vless-auth mlkem|x25519
  XHTTP + REALITY 的 VLESS Encryption 认证方式，默认 mlkem
  --rotate-xhttp-reality-key
  显式轮换已有 XHTTP + REALITY 节点的 VLESS Encryption 密钥
  --reality-port PORT
  --anytls-port PORT
  --snell-host HOST
  Snell 客户端连接的服务器 IPv4 或域名；默认自动探测服务器公网 IPv4
  --snell-port PORT
  Snell 服务端 TCP/UDP 监听端口，默认 6160
  --snell-psk PSK
  Snell 预共享密钥；留空时自动生成 64 位十六进制随机密钥
  --rotate-snell-psk
  显式轮换已有 Snell 节点的预共享密钥
  --https-port PORT
  --repair-existing
  额外重检并修复 state 中已有的其它协议；默认只处理本次 --mode
  --site-profile auto|studio|software|notes|advisory|products|docs
  生成式回落站点的内容类型，默认 auto（新节点随机主题，已有节点沿用当前站点）；
  显式指定且与节点当前记录不同时会重建本次安装节点的静态站。
  auto / studio / software / notes / advisory / products / docs 对应
  自动随机 / 设计开发工作室 / 软件产品 / 技术博客 / 技术咨询 / 独立产品公司 / 产品文档
  --repair-all
  --repair-existing 的别名
  --no-install-cli
  部署完成后不安装或更新 proxy-stack 快捷命令
  --show-secrets
  status/nodes 输出中显示 UUID、密码和加密参数（默认脱敏）
  --version
  显示 kp 版本
  --help

可选环境变量：
  CERT_EMAIL
  CERT_MIN_VALID_DAYS=7
  FORCE_CERT_REISSUE=0|1
  FORCE_SITE_REWRITE=0|1
  FORCE_XRAY_INSTALL=0|1
  FORCE_SING_BOX_INSTALL=0|1
  FORCE_SNELL_INSTALL=0|1
  FORCE_NAIVE_INSTALL=0|1
  FORCE_CADDY_INSTALL=0|1
  NAIVE_DOMAIN
  NAIVE_USERNAME
  NAIVE_PASSWORD
  ROTATE_NAIVE_PASSWORD=0|1
  NAIVE_VERSION=v154.0.8037.49-5
  CADDY_NAIVE_VERSION=v2.11.7-naive2
  REPAIR_EXISTING=0|1
  INSTALL_CLI=0|1
  FORCE_XHTTP_KEY_ROTATION=0|1
  BACKUP_KEEP=10
  SKIP_CERT_DRY_RUN=0|1
  CERT_DRY_RUN_TIMEOUT=180
  CERT_DRY_RUN_STRICT=0|1（dry-run 失败时是否让安装返回失败）
  XRAY_VERSION=v26.11.9
  SING_BOX_VERSION=v1.14.6
  WEB_ROOT=/var/www
  STATIC_SITE_SOURCE_ROOT=/srv/proxy-sites
  STATIC_SITE_SEED=（可选，固定静态站随机种子；默认每次重建自动随机）
  STATIC_SITE_PROFILE=auto|studio|software|notes|advisory|products|docs
  ANYTLS_PASSWORD
  SNELL_HOST
  SNELL_PORT=6160
  SNELL_PSK
  ROTATE_SNELL_PSK=0|1
  XHTTP_REALITY_DOMAIN
  XHTTP_REALITY_UUID
  XHTTP_REALITY_PATH
  XHTTP_REALITY_PORT=8448
  XHTTP_MODE=packet-up|stream-up|auto
  XHTTP_REALITY_MODE=packet-up|stream-up|auto
  REALITY_MIN_CLIENT_VER=1.8.2
  NGINX_HTTPS_FALLBACK_PORT=8446
  ANYTLS_RELAY_PORT=8447
  STREAM_CONN_LIMIT=0（每个真实客户端 IP 的并发连接上限，0 表示不限制）
  STREAM_LOG=/var/log/nginx/proxy-stack-stream.log
  SHOW_SECRETS=0|1
  KP_LOCK_FILE=/run/kp-proxy-stack.lock
  KP_LOCK_TIMEOUT=30
  NGINX_MIN_VERSION=1.18.0
  SYSTEMD_MIN_VERSION=245
  XHTTP_VLESS_ENCRYPTION=0|1（留空时交互安装会询问）
  XHTTP_VLESS_AUTH=mlkem|x25519
  XHTTP_ENCRYPTION=enc XHTTP_DECRYPTION=dec
  （手工指定 XHTTP VLESS Encryption 参数，需成对提供；留空则由 xray vlessenc 生成）
  XHTTP_REALITY_VLESS_ENCRYPTION=0|1
  XHTTP_REALITY_VLESS_AUTH=mlkem|x25519
  XHTTP_REALITY_ENCRYPTION=enc XHTTP_REALITY_DECRYPTION=dec
  （手工指定 XHTTP + REALITY VLESS Encryption 参数，需成对提供）

再次执行 install 可补齐尚未安装的协议。已有节点的 UUID、路径、REALITY
密钥、AnyTLS 密码、证书和静态站会复用。默认只检查和处理本次 --mode 对应
协议；其它已安装协议只做只读完整性校验，不会触发证书检查或重签。需要同时
修复所有已有协议时显式传入 --repair-existing。
USAGE
}

require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    die "请以 root 运行：sudo bash ${SCRIPT_PATH}"
  fi
}

require_debian_like() {
  command -v apt-get >/dev/null 2>&1 || die "当前脚本只支持 Debian/Ubuntu。"
  command -v systemctl >/dev/null 2>&1 || die "当前系统没有 systemd。"

  local os_id="" os_version_id="" systemd_version arch
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    source /etc/os-release
    os_id="${ID:-}"
    os_version_id="${VERSION_ID:-}"
  fi
  case "${os_id}" in
    debian|ubuntu) ;;
    *) die "当前系统不是受支持的 Debian 或 Ubuntu：${os_id:-unknown} ${os_version_id}" ;;
  esac

  arch="$(uname -m)";
  case "${arch}" in
    x86_64|amd64|aarch64|arm64) ;;
    *) die "不支持的 CPU 架构：${arch}（仅支持 x86_64/amd64 和 aarch64/arm64）" ;;
  esac

  systemd_version="$(systemctl --version 2>/dev/null | awk 'NR == 1 {print $2}')"
  [[ "${systemd_version}" =~ ^[0-9]+$ ]] || die "无法识别 systemd 版本。"
  dpkg --compare-versions "${systemd_version}" ge "${SYSTEMD_MIN_VERSION}" \
    || die "systemd ${systemd_version} 过低，最低要求 ${SYSTEMD_MIN_VERSION}。"
}

validate_domain() {
  local domain="$1"
  [[ ${#domain} -le 253 ]] || return 1
  [[ "${domain}" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]
}

validate_ipv4() {
  local host="$1" octet
  local -a octets
  [[ "${host}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  IFS=. read -r -a octets <<<"${host}"
  ((${#octets[@]} == 4)) || return 1
  for octet in "${octets[@]}"; do
    [[ "${octet}" =~ ^(0|[1-9][0-9]{0,2})$ ]] || return 1
    ((octet <= 255)) || return 1
  done
}

validate_snell_host() {
  local host="$1"
  [[ -n "${host}" && ${#host} -le 253 ]] || return 1
  validate_domain "${host}" && return 0
  validate_ipv4 "${host}" && return 0
  [[ "${host}" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]]
}

validate_snell_psk() {
  [[ "$1" =~ ^[A-Za-z0-9._~!@%+=:-]{12,255}$ ]]
}

validate_naive_username() {
  [[ "$1" =~ ^[A-Za-z0-9._@-]{1,64}$ ]]
}

validate_naive_password() {
  [[ "$1" =~ ^[A-Za-z0-9._~!@%+=:-]{12,128}$ ]]
}

normalize_xhttp_path() {
  local path="$1"
  [[ "${path}" != *"?"* && "${path}" != *"#"* ]] || return 1
  [[ "${path}" == /* ]] || path="/${path}"
  [[ "${path}" == */ ]] || path="${path}/"
  [[ "${path}" =~ ^/[A-Za-z0-9._~/-]+/$ ]] || return 1
  [[ "${path}" != *"//"* ]] || return 1
  [[ "${path}"   != "/" ]] || return 1
  printf '%s' "${path}"
}

validate_uuid() {
  [[ "$1" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[1-5][0-9A-Fa-f]{3}-[89ABab][0-9A-Fa-f]{3}-[0-9A-Fa-f]{12}$ ]]
}

validate_port() {
  local port="$1"
  [[ "${port}" =~ ^[0-9]+$ ]] || return 1
  ((port >= 1024 && port <= 65535))
}

validate_xhttp_mode() {
  case "$1" in
    packet-up|stream-up|auto) return 0 ;;
  esac
  return 1
}

state_port_or_default() {
  local protocol="$1"
  local default_port="$2"
  local state_port="" state_key
  if state_has_node "${protocol}"; then
    state_key="$(state_protocol_key "${protocol}")"
    state_port="$(jq -r --arg protocol "${state_key}" '.[$protocol].port // empty' "${STATE_FILE}")"
    [[ -n "${state_port}" ]] && printf '%s' "${state_port}" || printf '%s' "${default_port}"
  else
    printf '%s' "${default_port}"
  fi
}

install_uses_protocol() {
  local protocol="$1"
  if [[ "${protocol}" == "naiveproxy" ]] && [[ "${MODE}" == "all" ]]; then
    return 1
  fi
  [[ "${MODE}" == "all" || "${MODE}" == "${protocol}" ]] && return 0
  state_has_node "${protocol}"
}

install_uses_https_fallback() {
  install_uses_protocol xhttp || install_uses_protocol reality || install_uses_protocol xhttp-reality
}

install_uses_anytls_relay() {
  install_uses_protocol anytls
}

install_uses_caddy() {
  install_uses_protocol naiveproxy
}

validate_ports() {
  local https_port="${NGINX_HTTPS_PORT}"
  local fallback_port="${NGINX_HTTPS_FALLBACK_PORT}"
  local relay_port="${ANYTLS_RELAY_PORT}"
  local state_port

  if [[ -f "${STATE_FILE}" ]] && command -v jq >/dev/null 2>&1; then
    state_port="$(jq -r '.https_port // empty' "${STATE_FILE}" 2>/dev/null || true)"
    if [[ -n "${state_port}" ]]; then
      if [[ "${NGINX_HTTPS_PORT_EXPLICIT}" == "1" && "${state_port}"   != "${NGINX_HTTPS_PORT}" ]]; then
        die "状态文件记录的内部 HTTPS 端口是 ${state_port}，本次参数是 ${NGINX_HTTPS_PORT}。"
      fi
      https_port="${state_port}"
    fi
    state_port="$(jq -r '.https_fallback_port // empty' "${STATE_FILE}" 2>/dev/null || true)"
    if [[ -n "${state_port}" ]]; then
      if [[ "${NGINX_HTTPS_FALLBACK_PORT_EXPLICIT}" == "1" && "${state_port}"   != "${NGINX_HTTPS_FALLBACK_PORT}" ]]; then
        die "状态文件记录的 HTTPS 回落端口是 ${state_port}，本次参数是 ${NGINX_HTTPS_FALLBACK_PORT}。"
      fi
      fallback_port="${state_port}"
    fi
    state_port="$(jq -r '.anytls_relay_port // empty' "${STATE_FILE}" 2>/dev/null || true)"
    if [[ -n "${state_port}" ]]; then
      if [[ "${ANYTLS_RELAY_PORT_EXPLICIT}" == "1" && "${state_port}"   != "${ANYTLS_RELAY_PORT}" ]]; then
        die "状态文件记录的 AnyTLS relay 端口是 ${state_port}，本次参数是 ${ANYTLS_RELAY_PORT}。"
      fi
      relay_port="${state_port}"
    fi
  fi

  local -a port_specs=("HTTPS:${https_port}")
  if install_uses_https_fallback; then
    port_specs+=("HTTPS 回落:${fallback_port}")
  fi
  if install_uses_anytls_relay; then
    port_specs+=("AnyTLS relay:${relay_port}")
  fi
  if install_uses_protocol xhttp; then
    port_specs+=("XHTTP:$(state_port_or_default xhttp "${XHTTP_PORT}")")
  fi
  if install_uses_protocol reality; then
    port_specs+=("REALITY:$(state_port_or_default reality "${REALITY_PORT}")")
  fi
  if install_uses_protocol xhttp-reality; then
    port_specs+=("XHTTP-REALITY:$(state_port_or_default xhttp-reality "${XHTTP_REALITY_PORT}")")
  fi
  if install_uses_protocol anytls; then
    port_specs+=("AnyTLS:$(state_port_or_default anytls "${ANYTLS_PORT}")")
  fi
  if state_has_node snell; then
    port_specs+=("Snell:$(state_port_or_default snell "${SNELL_PORT}")")
  fi
  if install_uses_protocol naiveproxy; then
    port_specs+=("NaiveProxy:$(state_port_or_default naiveproxy "${NAIVE_PORT}")")
  fi

  local spec label port
  local seen_ports=" "
  for spec in "${port_specs[@]}"; do
    label="${spec%%:*}"
    port="${spec#*:}"
    validate_port "${port}" || die "${label} 端口不合法：${port}"
    case "${seen_ports}" in
      *" ${port} "*) die "${label} 端口与其它已启用端口重复：${port}" ;;
    esac
    seen_ports+="${port} "
  done
}

validate_flags() {
  [[ "${CERT_MIN_VALID_DAYS}" =~ ^[0-9]+$ ]] || die "CERT_MIN_VALID_DAYS 必须是非负整数。"
  [[ "${FORCE_CERT_REISSUE}" == "0" || "${FORCE_CERT_REISSUE}" == "1" ]] || die "FORCE_CERT_REISSUE 只能是 0 或 1。"
  [[ "${FORCE_SITE_REWRITE}" == "0" || "${FORCE_SITE_REWRITE}" == "1" ]] || die "FORCE_SITE_REWRITE 只能是 0 或 1。"
  [[ "${FORCE_XRAY_INSTALL}" == "0" || "${FORCE_XRAY_INSTALL}" == "1" ]] || die "FORCE_XRAY_INSTALL 只能是 0 或 1。"
  [[ "${FORCE_SING_BOX_INSTALL}" == "0" || "${FORCE_SING_BOX_INSTALL}" == "1" ]] || die "FORCE_SING_BOX_INSTALL 只能是 0 或 1。"
  [[ "${REPAIR_EXISTING}" == "0" || "${REPAIR_EXISTING}" == "1" ]] || die "REPAIR_EXISTING 只能是 0 或 1。"
  [[ "${INSTALL_CLI}" == "0" || "${INSTALL_CLI}" == "1" ]] || die "INSTALL_CLI 只能是 0 或 1。"
  [[ "${FORCE_XHTTP_KEY_ROTATION}" == "0" || "${FORCE_XHTTP_KEY_ROTATION}" == "1" ]] || die "FORCE_XHTTP_KEY_ROTATION 只能是 0 或 1。"
  [[ "${BACKUP_KEEP}" =~ ^[1-9][0-9]*$ ]] || die "BACKUP_KEEP 必须是正整数。"
  [[ "${SKIP_CERT_DRY_RUN}" == "0" || "${SKIP_CERT_DRY_RUN}" == "1" ]] || die "SKIP_CERT_DRY_RUN 只能是 0 或 1。"
  [[ "${CERT_DRY_RUN_TIMEOUT}" =~ ^[1-9][0-9]*$ ]] || die "CERT_DRY_RUN_TIMEOUT 必须是正整数。"
  [[ "${CERT_DRY_RUN_STRICT}" == "0" || "${CERT_DRY_RUN_STRICT}" == "1" ]] || die "CERT_DRY_RUN_STRICT 只能是 0 或 1。"
  if ! [[ "${WEB_ROOT}" =~ ^/[A-Za-z0-9._/-]+$ ]] || ! absolute_path_is_safe "${WEB_ROOT}"; then
    die "WEB_ROOT 路径格式不合法：${WEB_ROOT}"
  fi
  [[ "${REALITY_MIN_CLIENT_VER}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "REALITY_MIN_CLIENT_VER 必须是 x.y.z 格式。"
  [[ "${STREAM_CONN_LIMIT}" =~ ^[0-9]+$ ]] || die "STREAM_CONN_LIMIT 必须是非负整数。"
  [[ "${SHOW_SECRETS}" == "0" || "${SHOW_SECRETS}" == "1" ]] || die "SHOW_SECRETS 只能是 0 或 1。"
  [[ "${LOCK_TIMEOUT}" =~ ^[1-9][0-9]*$ ]] || die "KP_LOCK_TIMEOUT 必须是正整数。"
  [[ "${NGINX_MIN_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "NGINX_MIN_VERSION 必须是 x.y.z 格式。"
  [[ "${SYSTEMD_MIN_VERSION}" =~ ^[0-9]+$ ]] \
    || die "SYSTEMD_MIN_VERSION 必须是整数。"
  if ! [[ "${STREAM_LOG}" =~ ^/[A-Za-z0-9._/-]+$ ]] || ! absolute_path_is_safe "${STREAM_LOG}"; then
    die "STREAM_LOG 路径格式不合法：${STREAM_LOG}"
  fi
  if [[ -n "${STATIC_SITE_SOURCE_ROOT}" ]]; then
    if ! [[ "${STATIC_SITE_SOURCE_ROOT}" =~ ^/[A-Za-z0-9._/-]+$ ]] \
      || ! absolute_path_is_safe "${STATIC_SITE_SOURCE_ROOT}"; then
      die "STATIC_SITE_SOURCE_ROOT 路径格式不合法：${STATIC_SITE_SOURCE_ROOT}"
    fi
    [[ -d "${STATIC_SITE_SOURCE_ROOT}" ]] \
      || die "STATIC_SITE_SOURCE_ROOT 目录不存在：${STATIC_SITE_SOURCE_ROOT}"
  fi
  [[ -z "${STATIC_SITE_SEED}" || "${STATIC_SITE_SEED}" =~ ^[A-Za-z0-9._:-]{1,128}$ ]] \
    || die "STATIC_SITE_SEED 只能包含字母、数字、点、下划线、冒号和短横线，最长 128 字符。"
  validate_static_site_profile "${SITE_PROFILE}" \
    || die "SITE_PROFILE / STATIC_SITE_PROFILE 只能是 auto、studio、software、notes、advisory、products 或 docs。"
  [[ -z "${XHTTP_VLESS_ENCRYPTION}" || "${XHTTP_VLESS_ENCRYPTION}" == "0" || "${XHTTP_VLESS_ENCRYPTION}" == "1" ]] \
    || die "XHTTP_VLESS_ENCRYPTION 只能是 0 或 1。"
  [[ "${XHTTP_VLESS_AUTH}" == "mlkem" || "${XHTTP_VLESS_AUTH}" == "x25519" ]] \
    || die "XHTTP_VLESS_AUTH 只能是 mlkem 或 x25519。"
  if [[ -n "${XHTTP_ENCRYPTION}" || -n "${XHTTP_DECRYPTION}" ]]; then
    if [[ -z "${XHTTP_ENCRYPTION}" || -z "${XHTTP_DECRYPTION}" ]]; then
      die "XHTTP_ENCRYPTION 与 XHTTP_DECRYPTION 必须成对提供。"
    fi
    [[ "${XHTTP_VLESS_ENCRYPTION}" == "1" ]] \
      || die "提供 XHTTP_ENCRYPTION/XHTTP_DECRYPTION 时需要同时开启 VLESS Encryption。"
  fi
  if [[ -n "${XHTTP_DECRYPTION}" ]]; then
    [[ "${XHTTP_DECRYPTION}" =~ ^mlkem768x25519plus\. ]] \
      || die "XHTTP_DECRYPTION 必须是 mlkem768x25519plus 开头的服务端参数。"
  fi
  if [[ -n "${XHTTP_ENCRYPTION}" ]]; then
    [[ "${XHTTP_ENCRYPTION}" =~ ^mlkem768x25519plus\. ]] \
      || die "XHTTP_ENCRYPTION 必须是 mlkem768x25519plus 开头的客户端参数。"
  fi
  [[ -z "${XHTTP_REALITY_VLESS_ENCRYPTION}" || "${XHTTP_REALITY_VLESS_ENCRYPTION}" == "0" || "${XHTTP_REALITY_VLESS_ENCRYPTION}" == "1" ]] \
    || die "XHTTP_REALITY_VLESS_ENCRYPTION 只能是 0 或 1。"
  [[ "${XHTTP_REALITY_VLESS_AUTH}" == "mlkem" || "${XHTTP_REALITY_VLESS_AUTH}" == "x25519" ]] \
    || die "XHTTP_REALITY_VLESS_AUTH 只能是 mlkem 或 x25519。"
  if [[ -n "${XHTTP_REALITY_ENCRYPTION}" || -n "${XHTTP_REALITY_DECRYPTION}" ]]; then
    if [[ -z "${XHTTP_REALITY_ENCRYPTION}" || -z "${XHTTP_REALITY_DECRYPTION}" ]]; then
      die "XHTTP_REALITY_ENCRYPTION 与 XHTTP_REALITY_DECRYPTION 必须成对提供。"
    fi
    [[ "${XHTTP_REALITY_VLESS_ENCRYPTION}" == "1" ]] \
      || die "提供 XHTTP_REALITY_ENCRYPTION/XHTTP_REALITY_DECRYPTION 时需要同时开启 VLESS Encryption。"
  fi
  if [[ -n "${XHTTP_REALITY_DECRYPTION}" ]]; then
    [[ "${XHTTP_REALITY_DECRYPTION}" =~ ^mlkem768x25519plus\. ]] \
      || die "XHTTP_REALITY_DECRYPTION 必须是 mlkem768x25519plus 开头的服务端参数。"
  fi
  if [[ -n "${XHTTP_REALITY_ENCRYPTION}" ]]; then
    [[ "${XHTTP_REALITY_ENCRYPTION}" =~ ^mlkem768x25519plus\. ]] \
      || die "XHTTP_REALITY_ENCRYPTION 必须是 mlkem768x25519plus 开头的客户端参数。"
  fi
  validate_xhttp_mode "${XHTTP_MODE}" || die "XHTTP_MODE 只能是 packet-up、stream-up 或 auto。"
  validate_xhttp_mode "${XHTTP_REALITY_MODE}" || die "XHTTP_REALITY_MODE 只能是 packet-up、stream-up 或 auto。"
  [[ -z "${SNELL_HOST}" ]] || validate_snell_host "${SNELL_HOST}" \
    || die "SNELL_HOST 必须是有效的 IPv4 或域名：${SNELL_HOST}"
  validate_port "${SNELL_PORT}" || die "SNELL_PORT 必须是 1024-65535 之间的端口。"
  [[ -z "${SNELL_PSK}" ]] || validate_snell_psk "${SNELL_PSK}" \
    || die "SNELL_PSK 长度必须为 12-255，且只能包含字母、数字和 ._~!@%+=:-。"
  [[ -z "${NAIVE_USERNAME}" ]] || validate_naive_username "${NAIVE_USERNAME}" \
    || die "NAIVE_USERNAME 格式不合法。"
  [[ -z "${NAIVE_PASSWORD}" ]] || validate_naive_password "${NAIVE_PASSWORD}" \
    || die "NAIVE_PASSWORD 长度必须为 12-128，且只能包含字母、数字和._~!@%+=:-。"
  [[ "${ROTATE_NAIVE_PASSWORD}" == "0" || "${ROTATE_NAIVE_PASSWORD}" == "1" ]] \
    || die "ROTATE_NAIVE_PASSWORD 只能是 0 或 1。"
  [[ "${FORCE_NAIVE_INSTALL}" == "0" || "${FORCE_NAIVE_INSTALL}" == "1" ]] \
    || die "FORCE_NAIVE_INSTALL 只能是 0 或 1。"
  [[ "${FORCE_CADDY_INSTALL}" == "0" || "${FORCE_CADDY_INSTALL}" == "1" ]] \
    || die "FORCE_CADDY_INSTALL 只能是 0 或 1。"
  [[ "${NAIVE_VERSION}" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+-[0-9]+$ ]] \
    || die "NAIVE_VERSION 必须是 vx.y.z.w-n 格式。"
  [[ "${CADDY_NAIVE_VERSION}" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+-naive[0-9]+$ ]] \
    || die "CADDY_NAIVE_VERSION 必须是 vx.y.z-naiveN 格式。"
  [[ "${ROTATE_SNELL_PSK}" == "0" || "${ROTATE_SNELL_PSK}" == "1" ]] \
    || die "ROTATE_SNELL_PSK 只能是 0 或 1。"
  [[ "${FORCE_SNELL_INSTALL}" == "0" || "${FORCE_SNELL_INSTALL}" == "1" ]] \
    || die "FORCE_SNELL_INSTALL 只能是 0 或 1。"
  [[ "${XRAY_VERSION}" == "latest" || "${XRAY_VERSION}" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "XRAY_VERSION 必须是 latest 或 x.y.z / vx.y.z。"
  [[ "${SING_BOX_VERSION}" == "latest" || "${SING_BOX_VERSION}" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "SING_BOX_VERSION 必须是 latest 或 x.y.z / vx.y.z。"
}

parse_args() {
  if (($# == 0)); then
    ACTION="interactive"
    return
  fi

  case "$1" in
    -h|--help|help)
      usage
      exit 0
      ;;
    install|status|nodes|info|doctor|export|install-cli)
      ACTION="$1"
      shift
      ;;
    version|--version)
      printf 'kp %s\n' "$(kp_read_version "${VERSION_FILE}")"
      exit 0
      ;;
    -*)
      ACTION="install"
      ;;
    *)
      usage >&2
      die "未知命令：$1"
      ;;
  esac

  while (($#)); do
    case "$1" in
      --mode)
        (($# >= 2)) || die "--mode 缺少参数。"
        MODE="$2"
        shift 2
        ;;
      --xhttp-domain)
        (($# >= 2)) || die "--xhttp-domain 缺少参数。"
        XHTTP_DOMAIN="$2"
        shift 2
        ;;
      --reality-domain)
        (($# >= 2)) || die "--reality-domain 缺少参数。"
        REALITY_DOMAIN="$2"
        shift 2
        ;;
      --xhttp-reality-domain)
        (($# >= 2)) || die "--xhttp-reality-domain 缺少参数。"
        XHTTP_REALITY_DOMAIN="$2"
        shift 2
        ;;
      --anytls-domain)
        (($# >= 2)) || die "--anytls-domain 缺少参数。"
        ANYTLS_DOMAIN="$2"
        shift 2
        ;;
      --naive-domain)
        (($# >= 2)) || die "--naive-domain 缺少参数。"
        NAIVE_DOMAIN="$2"
        shift 2
        ;;
      --naive-username)
        (($# >= 2)) || die "--naive-username 缺少参数。"
        NAIVE_USERNAME="$2"
        shift 2
        ;;
      --naive-password)
        (($# >= 2)) || die "--naive-password 缺少参数。"
        NAIVE_PASSWORD="$2"
        shift 2
        ;;
      --rotate-naive-password)
        ROTATE_NAIVE_PASSWORD=1
        shift
        ;;
      --email)
        (($# >= 2)) || die "--email 缺少参数。"
        CERT_EMAIL="$2"
        shift 2
        ;;
      --xhttp-uuid)
        (($# >= 2)) || die "--xhttp-uuid 缺少参数。"
        XHTTP_UUID="$2"
        shift 2
        ;;
      --xhttp-path)
        (($# >= 2)) || die "--xhttp-path 缺少参数。"
        XHTTP_PATH="$2"
        shift 2
        ;;
      --xhttp-port)
        (($# >= 2)) || die "--xhttp-port 缺少参数。"
        XHTTP_PORT="$2"
        XHTTP_PORT_EXPLICIT=1
        shift 2
        ;;
      --xhttp-mode)
        (($# >= 2)) || die "--xhttp-mode 缺少参数。"
        XHTTP_MODE="$2"
        XHTTP_MODE_EXPLICIT=1
        shift 2
        ;;
      --xhttp-reality-mode)
        (($# >= 2)) || die "--xhttp-reality-mode 缺少参数。"
        XHTTP_REALITY_MODE="$2"
        XHTTP_REALITY_MODE_EXPLICIT=1
        shift 2
        ;;
      --reality-port)
        (($# >= 2)) || die "--reality-port 缺少参数。"
        REALITY_PORT="$2"
        REALITY_PORT_EXPLICIT=1
        shift 2
        ;;
      --xhttp-reality-uuid)
        (($# >= 2)) || die "--xhttp-reality-uuid 缺少参数。"
        XHTTP_REALITY_UUID="$2"
        shift 2
        ;;
      --xhttp-reality-path)
        (($# >= 2)) || die "--xhttp-reality-path 缺少参数。"
        XHTTP_REALITY_PATH="$2"
        shift 2
        ;;
      --xhttp-reality-port)
        (($# >= 2)) || die "--xhttp-reality-port 缺少参数。"
        XHTTP_REALITY_PORT="$2"
        XHTTP_REALITY_PORT_EXPLICIT=1
        shift 2
        ;;
      --anytls-port)
        (($# >= 2)) || die "--anytls-port 缺少参数。"
        ANYTLS_PORT="$2"
        ANYTLS_PORT_EXPLICIT=1
        shift 2
        ;;
      --snell-host)
        (($# >= 2)) || die "--snell-host 缺少参数。"
        SNELL_HOST="$2"
        shift 2
        ;;
      --snell-port)
        (($# >= 2)) || die "--snell-port 缺少参数。"
        SNELL_PORT="$2"
        SNELL_PORT_EXPLICIT=1
        shift 2
        ;;
      --snell-psk)
        (($# >= 2)) || die "--snell-psk 缺少参数。"
        SNELL_PSK="$2"
        shift 2
        ;;
      --rotate-snell-psk)
        ROTATE_SNELL_PSK=1
        shift
        ;;
      --https-port)
        (($# >= 2)) || die "--https-port 缺少参数。"
        NGINX_HTTPS_PORT="$2"
        NGINX_HTTPS_PORT_EXPLICIT=1
        shift 2
        ;;
      --repair-existing|--repair-all)
        REPAIR_EXISTING=1
        shift
        ;;
      --site-profile)
        (($# >= 2)) || die "--site-profile 缺少参数。"
        SITE_PROFILE="$2"
        SITE_PROFILE_EXPLICIT=1
        shift 2
        ;;
      --rotate-xhttp-key)
        FORCE_XHTTP_KEY_ROTATION=1
        shift
        ;;
      --rotate-xhttp-reality-key)
        FORCE_XHTTP_REALITY_KEY_ROTATION=1
        shift
        ;;
      --no-install-cli)
        INSTALL_CLI=0
        shift
        ;;
      --show-secrets)
        SHOW_SECRETS=1
        shift
        ;;
      --format)
        (($# >= 2)) || die "--format 缺少参数。"
        EXPORT_FORMAT="$2"
        shift 2
        ;;
      --output)
        die "--output 已移除：导出固定打印到标准输出，不写文件。"
        ;;
      --xhttp-vless-encryption)
        (($# >= 2)) || die "--xhttp-vless-encryption 缺少参数。"
        XHTTP_VLESS_ENCRYPTION="$2"
        shift 2
        ;;
      --xhttp-vless-auth)
        (($# >= 2)) || die "--xhttp-vless-auth 缺少参数。"
        XHTTP_VLESS_AUTH="$2"
        XHTTP_VLESS_AUTH_EXPLICIT=1
        shift 2
        ;;
      --xhttp-reality-vless-encryption)
        (($# >= 2)) || die "--xhttp-reality-vless-encryption 缺少参数。"
        XHTTP_REALITY_VLESS_ENCRYPTION="$2"
        shift 2
        ;;
      --xhttp-reality-vless-auth)
        (($# >= 2)) || die "--xhttp-reality-vless-auth 缺少参数。"
        XHTTP_REALITY_VLESS_AUTH="$2"
        XHTTP_REALITY_VLESS_AUTH_EXPLICIT=1
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "未知参数：$1"
        ;;
    esac
  done

  if [[ "${ACTION}" == "export" ]]; then
    case "${EXPORT_FORMAT}" in
      clash|surge|uri|json|list) ;;
      *) die "--format 只能是 clash、surge、uri、json 或 list。" ;;
    esac
  elif [[ "${EXPORT_FORMAT}"   != "clash" ]]; then
    die "--format 只能与 export 命令一起使用。"
  fi
}

state_protocol_key() {
  case "$1" in
    xhttp-reality|xhttp_reality) printf 'xhttp_reality' ;;
    *) printf '%s' "$1" ;;
  esac
}

state_value() {
  local protocol="$1"
  local field="$2"
  local state_key
  state_key="$(state_protocol_key "${protocol}")"
  [[ -f "${STATE_FILE}" ]] || return 0
  jq -r --arg protocol "${state_key}" --arg field "${field}" \
    '.[$protocol] | if . == null then empty else .[$field] // empty end' \
    "${STATE_FILE}" 2>/dev/null || true
}

site_profile_needs_rewrite() {
  local protocol="$1"
  local profile="$2"
  local previous
  previous="$(state_value "${protocol}" site_profile)"
  previous="${previous:-auto}"
  if [[ "${previous}"   != "${profile}" ]]; then
    printf '1'
  else
    printf '%s' "${FORCE_SITE_REWRITE}"
  fi
}

state_file_has_node() {
  local state_file="$1"
  local protocol="$2"
  local state_key
  state_key="$(state_protocol_key "${protocol}")"
  [[ -f "${state_file}" ]] || return 1
  [[ "$(jq -r --arg protocol "${state_key}" '.[$protocol] != null' "${state_file}" 2>/dev/null)" == "true" ]]
}

state_has_node() {
  state_file_has_node "${STATE_FILE}" "$1"
}

init_state() {
  install -d -m 0700 "${STATE_DIR}"
  install -d -m 0700 "${BACKUP_ROOT}"
  install -d -m 0700 "${CLIENT_DIR}"

  if [[ ! -f "${STATE_FILE}" ]]; then
    local tmp
    tmp="$(mktemp "${STATE_DIR}/.state.XXXXXX")"
    jq -n \
      --argjson port "${NGINX_HTTPS_PORT}" \
      --argjson fallback_port "${NGINX_HTTPS_FALLBACK_PORT}" \
      --argjson relay_port "${ANYTLS_RELAY_PORT}" \
      '{version: 2, https_port: $port, https_fallback_port: $fallback_port, anytls_relay_port: $relay_port, xhttp: null, reality: null, xhttp_reality: null, anytls: null, snell: null}' >"${tmp}"
    chmod 0600 "${tmp}"
    mv -f "${tmp}" "${STATE_FILE}"
  fi

  jq -e '.' "${STATE_FILE}" >/dev/null 2>&1 || die "状态文件格式损坏：${STATE_FILE}"

  local existing_port
  existing_port="$(jq -r '.https_port // empty' "${STATE_FILE}")"
  if [[ -n "${existing_port}" ]]; then
    if [[ "${NGINX_HTTPS_PORT_EXPLICIT}" == "1" && "${existing_port}"   != "${NGINX_HTTPS_PORT}" ]]; then
      die "状态文件记录的内部 HTTPS 端口是 ${existing_port}，本次参数是 ${NGINX_HTTPS_PORT}。"
    fi
    NGINX_HTTPS_PORT="${existing_port}"
  fi
  existing_port="$(jq -r '.https_fallback_port // empty' "${STATE_FILE}")"
  if [[ -n "${existing_port}" ]]; then
    if [[ "${NGINX_HTTPS_FALLBACK_PORT_EXPLICIT}" == "1" && "${existing_port}"   != "${NGINX_HTTPS_FALLBACK_PORT}" ]]; then
      die "状态文件记录的 HTTPS 回落端口是 ${existing_port}，本次参数是 ${NGINX_HTTPS_FALLBACK_PORT}。"
    fi
    NGINX_HTTPS_FALLBACK_PORT="${existing_port}"
  fi
  existing_port="$(jq -r '.anytls_relay_port // empty' "${STATE_FILE}")"
  if [[ -n "${existing_port}" ]]; then
    if [[ "${ANYTLS_RELAY_PORT_EXPLICIT}" == "1" && "${existing_port}"   != "${ANYTLS_RELAY_PORT}" ]]; then
      die "状态文件记录的 AnyTLS relay 端口是 ${existing_port}，本次参数是 ${ANYTLS_RELAY_PORT}。"
    fi
    ANYTLS_RELAY_PORT="${existing_port}"
  fi

  NEW_STATE_FILE="$(mktemp "${STATE_DIR}/.state.new.XXXXXX")"
  cp -a "${STATE_FILE}" "${NEW_STATE_FILE}"
  local tmp
  tmp="$(mktemp "${STATE_DIR}/.state.migrate.XXXXXX")"
  jq \
    --argjson version 2 \
    --argjson https_port "${NGINX_HTTPS_PORT}" \
    --argjson fallback_port "${NGINX_HTTPS_FALLBACK_PORT}" \
    --argjson relay_port "${ANYTLS_RELAY_PORT}" \
    '.version = $version
      | .https_port = $https_port
      | .https_fallback_port = $fallback_port
      | .anytls_relay_port = $relay_port
      | .snell = (.snell // null)' \
    "${NEW_STATE_FILE}" >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${NEW_STATE_FILE}"
  chmod 0600 "${NEW_STATE_FILE}"
}

set_new_state_node() {
  local protocol="$1"
  local node_json="$2"
  local tmp
  tmp="$(mktemp "${STATE_DIR}/.state.merge.XXXXXX")"
  jq --arg protocol "${protocol}" --argjson node "${node_json}" \
    --argjson port "${NGINX_HTTPS_PORT}" \
    '.[$protocol] = $node | .https_port = $port' \
    "${NEW_STATE_FILE}" >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${NEW_STATE_FILE}"
}

choose_interactive_mode() {
  local choice
  if systemctl is-active --quiet caddy 2>/dev/null; then
    die "检测到 Caddy 正在运行，请先停止并禁用 Caddy。"
  fi

  cat <<'MENU'
请选择部署方式
  1. 部署 XHTTP
  2. 部署 REALITY
  3. 部署 AnyTLS
  4. 部署 XHTTP + REALITY
  5. 部署 Snell v5
  6. 部署全部 Nginx 协议
  7. 查看当前状态
  8. 部署 NaiveProxy（独立 Caddy）
  9. 退出
MENU
  read -r -p "请输入选项 [1-9]: " choice
  case "${choice}" in
    1) MODE="xhttp" ;;
    2) MODE="reality" ;;
    3) MODE="anytls" ;;
    4) MODE="xhttp-reality" ;;
    5) MODE="snell" ;;
    6) MODE="all" ;;
    7) status; exit 0 ;;
    8) MODE="naiveproxy";;
    9) exit 0 ;;
    *) die "无效选项：${choice}" ;;
  esac
}

choose_static_site_profile() {
  local choice
  if [[ "${SITE_PROFILE_EXPLICIT}" == "1" ]]; then
    return 0
  fi
  if [[ "${INTERACTIVE}" != "1" || ! -t 0 ]]; then
    SITE_PROFILE="auto"
    return 0
  fi

  cat <<'MENU'
请选择生成式伪装站点的内容类型
  1. 自动（新节点随机主题，已有节点沿用当前站点，默认）
  2. 设计 / 开发工作室（studio）
  3. 软件产品 / SaaS（software）
  4. 技术博客 / 工作笔记（notes）
  5. 技术咨询 / 顾问（advisory）
  6. 独立产品公司（products）
  7. 产品文档 / 技术支持（docs）
MENU
  read -r -p "请输入选项 [1-7，直接回车为 1]: " choice || choice=""
  case "${choice}" in
    1|"")
      SITE_PROFILE="auto"
      ;;
    2)
      SITE_PROFILE="studio"
      SITE_PROFILE_EXPLICIT=1
      ;;
    3)
      SITE_PROFILE="software"
      SITE_PROFILE_EXPLICIT=1
      ;;
    4)
      SITE_PROFILE="notes"
      SITE_PROFILE_EXPLICIT=1
      ;;
    5)
      SITE_PROFILE="advisory"
      SITE_PROFILE_EXPLICIT=1
      ;;
    6)
      SITE_PROFILE="products"
      SITE_PROFILE_EXPLICIT=1
      ;;
    7)
      SITE_PROFILE="docs"
      SITE_PROFILE_EXPLICIT=1
      ;;
    *)
      die "无效选项：${choice}"
      ;;
  esac
}

choose_xhttp_vless_encryption() {
  local choice
  # 命令行或环境变量显式指定时，直接采用，不再询问。
  if [[ -n "${XHTTP_VLESS_ENCRYPTION}" ]]; then
    return 0
  fi
  # 已有节点已开启加密时，沿用状态文件中的参数。
  choice="$(state_value xhttp decryption)"
  if [[ -n "${choice}" ]]; then
    XHTTP_VLESS_ENCRYPTION="1"
    return 0
  fi
  # 非交互环境自动关闭，避免阻塞。
  if ! [[ -t 0 ]]; then
    XHTTP_VLESS_ENCRYPTION="0"
    return 0
  fi
  cat <<'MENU'
是否为 XHTTP 节点开启 VLESS Encryption？
  1. 开启（ML-KEM-768 抗量子认证，推荐）
  2. 开启（X25519 认证，握手更轻，不抗量子）
  3. 不开启（仅依赖外层 TLS，默认）
MENU
  read -r -p "请输入选项 [1-3，直接回车为 3]: " choice || choice=""
  case "${choice}" in
    1)
      XHTTP_VLESS_ENCRYPTION="1"
      XHTTP_VLESS_AUTH="mlkem"
      ;;
    2)
      XHTTP_VLESS_ENCRYPTION="1"
      XHTTP_VLESS_AUTH="x25519"
      ;;
    *)
      XHTTP_VLESS_ENCRYPTION="0"
      ;;
  esac
}

choose_xhttp_reality_vless_encryption() {
  local choice
  if [[ -n "${XHTTP_REALITY_VLESS_ENCRYPTION}" ]]; then
    return 0
  fi
  choice="$(state_value xhttp-reality decryption)"
  if [[ -n "${choice}" ]]; then
    XHTTP_REALITY_VLESS_ENCRYPTION="1"
    return 0
  fi
  if ! [[ -t 0 ]]; then
    XHTTP_REALITY_VLESS_ENCRYPTION="0"
    return 0
  fi
  cat <<'MENU'
是否为 XHTTP + REALITY 节点开启 VLESS Encryption？
  1. 开启（ML-KEM-768 抗量子认证，推荐）
  2. 开启（X25519 认证，握手更轻，不抗量子）
  3. 不开启（仅依赖 REALITY，默认）
MENU
  read -r -p "请输入选项 [1-3，直接回车为 3]: " choice || choice=""
  case "${choice}" in
    1)
      XHTTP_REALITY_VLESS_ENCRYPTION="1"
      XHTTP_REALITY_VLESS_AUTH="mlkem"
      ;;
    2)
      XHTTP_REALITY_VLESS_ENCRYPTION="1"
      XHTTP_REALITY_VLESS_AUTH="x25519"
      ;;
    *)
      XHTTP_REALITY_VLESS_ENCRYPTION="0"
      ;;
  esac
}

prompt_domain() {
  local protocol="$1"
  local current="$2"
  local label current_hint input
  case "${protocol}" in
    xhttp) label="XHTTP 域名" ;;
    reality) label="REALITY 域名" ;;
    xhttp-reality) label="XHTTP + REALITY 域名" ;;
    anytls) label="AnyTLS 域名" ;;
    naiveproxy) label="NaiveProxy 域名" ;;
    *) die "未知协议：${protocol}" ;;
  esac

  [[ -t 0 ]] || die "非交互运行必须提供 ${protocol} 域名参数。"
  current_hint=""
  [[ -n "${current}" ]] && current_hint=" [${current}]"
  read -r -p "请输入 ${label}${current_hint}: " input
  if [[ -z "${input}" ]]; then
    input="${current}"
  fi
  [[ -n "${input}" ]] || die "${label}不能为空。"
  printf '%s' "${input}"
}

resolve_domains() {
  local existing_xhttp existing_reality existing_xhttp_reality existing_anytls existing_naiveproxy
  existing_xhttp="$(state_value xhttp domain)"
  existing_reality="$(state_value reality domain)"
  existing_xhttp_reality="$(state_value xhttp-reality domain)"
  existing_anytls="$(state_value anytls domain)"
  existing_naiveproxy="$(state_value naiveproxy domain)"

  case "${MODE}" in
    all|xhttp)
      if [[ -z "${XHTTP_DOMAIN}" ]]; then
        if [[ -n "${existing_xhttp}" ]]; then
          XHTTP_DOMAIN="${existing_xhttp}"
        elif [[ "${INTERACTIVE}" == "1" ]]; then
          XHTTP_DOMAIN="$(prompt_domain xhttp "")"
        else
          die "安装 XHTTP 时必须提供 --xhttp-domain。"
        fi
      fi
      ;;
  esac

  case "${MODE}" in
    all|reality)
      if [[ -z "${REALITY_DOMAIN}" ]]; then
        if [[ -n "${existing_reality}" ]]; then
          REALITY_DOMAIN="${existing_reality}"
        elif [[ "${INTERACTIVE}" == "1" ]]; then
          REALITY_DOMAIN="$(prompt_domain reality "")"
        else
          die "安装 REALITY 时必须提供 --reality-domain。"
        fi
      fi
      ;;
  esac

  case "${MODE}" in
    all|xhttp-reality)
      if [[ -z "${XHTTP_REALITY_DOMAIN}" ]]; then
        if [[ -n "${existing_xhttp_reality}" ]]; then
          XHTTP_REALITY_DOMAIN="${existing_xhttp_reality}"
        elif [[ "${INTERACTIVE}" == "1" ]]; then
          XHTTP_REALITY_DOMAIN="$(prompt_domain xhttp-reality "")"
        else
          die "安装 XHTTP + REALITY 时必须提供 --xhttp-reality-domain。"
        fi
      fi
      ;;
  esac

  case "${MODE}" in
    all|anytls)
      if [[ -z "${ANYTLS_DOMAIN}" ]]; then
        if [[ -n "${existing_anytls}" ]]; then
          ANYTLS_DOMAIN="${existing_anytls}"
        elif [[ "${INTERACTIVE}" == "1" ]]; then
          ANYTLS_DOMAIN="$(prompt_domain anytls "")"
        else
          die "安装 AnyTLS 时必须提供 --anytls-domain。"
        fi
      fi
      ;;
  esac

  case "${MODE}" in
    naiveproxy)
      if [[ -z "${NAIVE_DOMAIN}" ]]; then
        if [[ -n "${existing_naiveproxy}" ]]; then
          NAIVE_DOMAIN="${existing_naiveproxy}"
        elif [[ "${INTERACTIVE}" == "1" ]]; then
          NAIVE_DOMAIN="$(prompt_domain naiveproxy "")"
        else
          die "安装 NaiveProxy 时必须提供 --naive-domain。"
        fi
      fi;
  esac

  if [[ "${MODE}" == "all" || "${MODE}" == "xhttp" ]]; then
    validate_domain "${XHTTP_DOMAIN}" || die "XHTTP 域名格式不合法：${XHTTP_DOMAIN}"
  fi
  if [[ "${MODE}" == "all" || "${MODE}" == "reality" ]]; then
    validate_domain "${REALITY_DOMAIN}" || die "REALITY 域名格式不合法：${REALITY_DOMAIN}"
  fi
  if [[ "${MODE}" == "all" || "${MODE}" == "xhttp-reality" ]]; then
    validate_domain "${XHTTP_REALITY_DOMAIN}" || die "XHTTP + REALITY 域名格式不合法：${XHTTP_REALITY_DOMAIN}"
  fi
  if [[ "${MODE}" == "all" || "${MODE}" == "anytls" ]]; then
    validate_domain "${ANYTLS_DOMAIN}" || die "AnyTLS 域名格式不合法：${ANYTLS_DOMAIN}"
  fi
  if [[ "${MODE}" == "naiveproxy" ]]; then
    validate_domain "${NAIVE_DOMAIN}" || die "NaiveProxy 域名格式不合法：${NAIVE_DOMAIN}"
  fi

  local domains=() duplicate
  [[ -n "${XHTTP_DOMAIN}" ]] && domains+=("${XHTTP_DOMAIN}")
  [[ -n "${REALITY_DOMAIN}" ]] && domains+=("${REALITY_DOMAIN}")
  [[ -n "${XHTTP_REALITY_DOMAIN}" ]] && domains+=("${XHTTP_REALITY_DOMAIN}")
  [[ -n "${ANYTLS_DOMAIN}" ]] && domains+=("${ANYTLS_DOMAIN}")
  if ((${#domains[@]} > 1)); then
    duplicate="$(printf '%s\n' "${domains[@]}" | sort | uniq -d | head -n 1)"
    [[ -z "${duplicate}" ]] || die "XHTTP、REALITY、XHTTP + REALITY 和 AnyTLS 必须使用不同域名：${duplicate}"
  fi

  if [[ -n "${existing_xhttp}" && -n "${XHTTP_DOMAIN}" && "${existing_xhttp}"   != "${XHTTP_DOMAIN}" ]]; then
    die "XHTTP 已使用域名 ${existing_xhttp}，更改域名需要先手动迁移旧节点。"
  fi
  if [[ -n "${existing_reality}" && -n "${REALITY_DOMAIN}" && "${existing_reality}"   != "${REALITY_DOMAIN}" ]]; then
    die "REALITY 已使用域名 ${existing_reality}，更改域名需要先手动迁移旧节点。"
  fi
  if [[ -n "${existing_xhttp_reality}" && -n "${XHTTP_REALITY_DOMAIN}" && "${existing_xhttp_reality}"   != "${XHTTP_REALITY_DOMAIN}" ]]; then
    die "XHTTP + REALITY 已使用域名 ${existing_xhttp_reality}，更改域名需要先手动迁移旧节点。"
  fi
  if [[ -n "${existing_anytls}" && -n "${ANYTLS_DOMAIN}" && "${existing_anytls}"   != "${ANYTLS_DOMAIN}" ]]; then
    die "AnyTLS 已使用域名 ${existing_anytls}，更改域名需要先手动迁移旧节点。"
  fi
}

detect_snell_public_ipv4() {
  local endpoint ip
  for endpoint in \
    "https://api.ipify.org" \
    "https://ipv4.icanhazip.com" \
    "https://ifconfig.me/ip"; do
    ip="$(curl --noproxy '*' -4fsS --connect-timeout 3 --max-time 5 "${endpoint}" 2>/dev/null || true)"
    ip="${ip//$'\r'/}"
    if validate_ipv4 "${ip}"; then
      printf '%s' "${ip}"
      return 0
    fi
  done
  return 1
}

require_naiveproxy_exclusive_host() {
  local service
  if [[ -f "${STATE_FILE}" ]] && jq -e '
    (.xhttp != null) or (.reality != null) or (.xhttp_reality != null) or
    (.anytls != null) or (.snell != null)
  ' "${STATE_FILE}" >/dev/null 2>&1; then
    die "检测到已安装的其它协议。NaiveProxy 使用 Caddy 独占公网 443，请先卸载现有节点：sudo kp uninstall all --yes"
  fi
  for service in nginx apache2 httpd haproxy caddy caddy-naive xray.service sing-box.service; do
    if systemctl is-active --quiet "${service}" 2>/dev/null; then
      die "检测到 ${service} 正在运行。NaiveProxy 需要 Caddy 独占公网 443，请先停止并卸载旧服务。"
    fi
  done
}

resolve_snell_host() {
  local existing_host input detected
  existing_host="$(state_value snell host)"
  if [[ -z "${SNELL_HOST}" ]]; then
    if [[ -n "${existing_host}" ]]; then
      SNELL_HOST="${existing_host}"
    elif detected="$(detect_snell_public_ipv4)"; then
      SNELL_HOST="${detected}"
      info "已自动获取 Snell 服务器公网地址：${SNELL_HOST}（如需域名或指定地址，请使用 --snell-host）"
    elif [[ "${INTERACTIVE}" == "1" && -t 0 ]]; then
      read -r -p "Snell 客户端连接地址（服务器公网 IPv4 或域名）: " input
      SNELL_HOST="${input}"
    else
      die "无法自动获取 Snell 服务器公网 IPv4，请使用 --snell-host 指定公网 IPv4 或域名。"
    fi
  fi
  validate_snell_host "${SNELL_HOST}" \
    || die "Snell 服务器地址格式不合法：${SNELL_HOST}"
}

install_dependencies() {
  info "安装系统依赖"
  apt-get update -y
  DEBIAN_FRONTEND=noninteractive apt-get install -y \
    ca-certificates curl jq unzip tar nginx certbot openssl libnginx-mod-stream iproute2 util-linux

  if [[ ! -f /etc/nginx/nginx.conf ]]; then
    warn "/etc/nginx/nginx.conf 缺失，尝试重装 Nginx 基础配置。"
    DEBIAN_FRONTEND=noninteractive apt-get \
      -o Dpkg::Options::="--force-confmiss" \
      install --reinstall -y nginx nginx-common
  fi
  [[ -f /etc/nginx/nginx.conf ]] || die "无法恢复 /etc/nginx/nginx.conf。"

  NGINX_VER="$(nginx -v 2>&1 | sed -E 's#.*nginx/([0-9.]+).*#\1#')"
  [[ -n "${NGINX_VER}" ]] || die "无法识别 Nginx 版本。"
  dpkg --compare-versions "${NGINX_VER}" ge "${NGINX_MIN_VERSION}" \
    || die "Nginx ${NGINX_VER} 过低，最低要求 ${NGINX_MIN_VERSION}。"

  install -d -m 0755 "${NGINX_SITES_AVAILABLE}" "${NGINX_SITES_ENABLED}"
  install -d -m 0755 /etc/nginx/proxy-stack
  install -d -m 0755 \
    "${WEB_ROOT}" \
    "${ACME_ROOT}" \
    "${ACME_ROOT}/.well-known" \
    "${ACME_ROOT}/.well-known/acme-challenge"
  chmod 0755 \
    "${WEB_ROOT}" \
    "${ACME_ROOT}" \
    "${ACME_ROOT}/.well-known" \
    "${ACME_ROOT}/.well-known/acme-challenge"
  install -d -m 0750 /usr/local/etc/xray
  install -d -m 0700 /root/proxy-stack-clients
}

install_naiveproxy_dependencies() {
  info "安装 NaiveProxy 系统依赖"
  apt-get update -y
  DEBIAN_FRONTEND=noninteractive apt-get install -y \
    ca-certificates curl jq xz-utils openssl iproute2 util-linux
  install -d -m 0700 "${CLIENT_DIR}" "${NAIVE_CONFIG_DIR}" "${CADDY_CONFIG_DIR}"
}

install_snell_dependencies() {
  info "安装 Snell 系统依赖"
  apt-get update -y
  DEBIAN_FRONTEND=noninteractive apt-get install -y \
    ca-certificates curl jq unzip openssl iproute2 util-linux
  install -d -m 0700 "${CLIENT_DIR}"
}

preflight_environment() {
  if command -v ss >/dev/null 2>&1; then
    if port_is_listening 80 && ! systemctl is-active --quiet nginx 2>/dev/null; then
      die "公网 80 已被其它服务占用。请使用全新服务器或先完成旧节点迁移。"
    fi
    if port_is_listening 443 && ! { [[ -f "${NGINX_STREAM_FILE}" ]] && systemctl is-active --quiet nginx 2>/dev/null; }; then
      die "公网 443 已被其它服务占用。请使用全新服务器或先完成旧节点迁移。"
    fi
  fi
  local competing_service
  for competing_service in caddy apache2 httpd haproxy xray.service sing-box.service; do
    if systemctl is-active --quiet "${competing_service}" 2>/dev/null; then
      die "检测到 ${competing_service} 正在运行。这个脚本要求 Nginx 独占 80/443，请先迁移或停用旧服务。"
    fi
  done

  local link base
  for link in "${NGINX_SITES_ENABLED}"/*; do
    [[ -e "${link}" || -L "${link}" ]] || continue
    base="${link##*/}"
    case "${base}" in
      default|proxy-stack-*)
        ;;
      *)
        die "检测到未管理的 Nginx 站点 ${base}。请使用全新服务器或先完成迁移。"
        ;;
    esac
  done
}

create_backup() {
  local stamp
  stamp="$(date +%Y%m%d-%H%M%S)"
  BACKUP_DIR="$(mktemp -d "${BACKUP_ROOT}/${stamp}.XXXXXX")"
  install -d -m 0700 "${BACKUP_DIR}/nginx" "${BACKUP_DIR}/xray"
  [[ -f "${NGINX_CONF}" ]] && cp -a "${NGINX_CONF}" "${BACKUP_DIR}/nginx/"
  [[ -f "${XRAY_CONFIG}" ]] && cp -a "${XRAY_CONFIG}" "${BACKUP_DIR}/xray/"
  [[ -f "${XRAY_SERVICE_FILE}" ]] && cp -a "${XRAY_SERVICE_FILE}" "${BACKUP_DIR}/xray/"
  [[ -f "${SING_BOX_CONFIG}" ]] && cp -a "${SING_BOX_CONFIG}" "${BACKUP_DIR}/xray/"
  [[ -f "${SING_BOX_SERVICE_FILE}" ]] && cp -a "${SING_BOX_SERVICE_FILE}" "${BACKUP_DIR}/xray/"
  [[ -d "${SING_BOX_SERVICE_DROPIN_DIR}" ]] && cp -a "${SING_BOX_SERVICE_DROPIN_DIR}" "${BACKUP_DIR}/xray/"
  [[ -f "${CERT_HOOK}" ]] && cp -a "${CERT_HOOK}" "${BACKUP_DIR}/cert-hook.sh"
  [[ -f "${STATE_FILE}" ]] && cp -a "${STATE_FILE}" "${BACKUP_DIR}/"
  [[ -d "${CLIENT_DIR}" ]] && cp -a "${CLIENT_DIR}" "${BACKUP_DIR}/clients"
  [[ -d "${NGINX_STREAM_DIR}" ]] && cp -a "${NGINX_STREAM_DIR}" "${BACKUP_DIR}/nginx/"
  install -d -m 0700 "${BACKUP_DIR}/nginx/sites-available" "${BACKUP_DIR}/nginx/sites-enabled"
  if [[ -e "${NGINX_SITES_ENABLED}/default" || -L "${NGINX_SITES_ENABLED}/default" ]]; then
    cp -a "${NGINX_SITES_ENABLED}/default" "${BACKUP_DIR}/nginx/sites-enabled/" 2>/dev/null || true
  fi
  local file
  for file in "${NGINX_SITES_AVAILABLE}"/proxy-stack-*; do
    [[ -e "${file}" ]] || continue
    cp -a "${file}" "${BACKUP_DIR}/nginx/sites-available/"
  done
  for file in "${NGINX_SITES_ENABLED}"/proxy-stack-*; do
    [[ -e "${file}" || -L "${file}" ]] || continue
    cp -a "${file}" "${BACKUP_DIR}/nginx/sites-enabled/"
  done
  prune_backups
  info "当前配置已备份到 ${BACKUP_DIR}"
}

create_naiveproxy_backup() {
  local stamp backup_file
  stamp="$(date +%Y%m%d-%H%M%S)"
  install -d -m 0700 "${BACKUP_ROOT}" "${BACKUP_ROOT}/naive"
  BACKUP_DIR="$(mktemp -d "${BACKUP_ROOT}/${stamp}.XXXXXX")"
  [[ -f "${STATE_FILE}" ]] && cp -a "${STATE_FILE}" "${BACKUP_DIR}/state.json"
  [[ -f "${NAIVE_CONFIG}" ]] && cp -a "${NAIVE_CONFIG}" "${BACKUP_DIR}/naive/server.json"
  [[ -f "${NAIVE_SERVICE_FILE}" ]] && cp -a "${NAIVE_SERVICE_FILE}" "${BACKUP_DIR}/naive/naiveproxy.service"
  [[ -f "${CADDY_CONFIG}" ]] && cp -a "${CADDY_CONFIG}" "${BACKUP_DIR}/naive/Caddyfile"
  [[ -f "${CADDY_SERVICE_FILE}" ]] && cp -a "${CADDY_SERVICE_FILE}" "${BACKUP_DIR}/naive/caddy-naive.service"
  if [[ -d "${CLIENT_DIR}" ]]; then
    shopt -s nullglob
    for backup_file in "${CLIENT_DIR}"/naive-*; do
      cp -a -- "${backup_file}" "${BACKUP_DIR}/naive/"
    done
    shopt -u nullglob
  fi
  prune_backups
  info "当前 NaiveProxy 配置已备份到 ${BACKUP_DIR}"
}

restore_naiveproxy_backup() {
  local backup_file
  warn "NaiveProxy 部署失败，正在从 ${BACKUP_DIR} 回滚。"
  systemctl disable --now "${CADDY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  systemctl disable --now "${NAIVE_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  restore_file_from_backup "${BACKUP_DIR}/naive/server.json" "${NAIVE_CONFIG}"
  restore_file_from_backup "${BACKUP_DIR}/naive/Caddyfile" "${CADDY_CONFIG}"
  restore_file_from_backup "${BACKUP_DIR}/naive/naiveproxy.service" "${NAIVE_SERVICE_FILE}"
  restore_file_from_backup "${BACKUP_DIR}/naive/caddy-naive.service" "${CADDY_SERVICE_FILE}"
  restore_file_from_backup "${BACKUP_DIR}/state.json" "${STATE_FILE}"
  install -d -m 0700 "${CLIENT_DIR}"
  shopt -s nullglob
  for backup_file in "${CLIENT_DIR}"/naive-*; do
    rm -f -- "${backup_file}"
  done
  for backup_file in "${BACKUP_DIR}/naive"/naive-*; do
    cp -a -- "${backup_file}" "${CLIENT_DIR}/"
  done
  shopt -u nullglob
  systemctl daemon-reload >/dev/null 2>&1 || true
  if [[ -f "${STATE_FILE}" ]] && jq -e '.naiveproxy != null' "${STATE_FILE}" >/dev/null 2>&1; then
    systemctl enable "${CADDY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl enable "${NAIVE_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl restart "${NAIVE_SERVICE_NAME}.service" >/dev/null 2>&1 || warn "旧 NaiveProxy 服务恢复失败。"
    systemctl restart "${CADDY_SERVICE_NAME}.service" >/dev/null 2>&1 || warn "旧 Caddy NaiveProxy 服务恢复失败。"
  fi
  warn "NaiveProxy 回滚完成；备份仍保留在 ${BACKUP_DIR}。"
}

restore_file_from_backup() {
  local source="$1"
  local destination="$2"
  if [[ -e "${source}" || -L "${source}" ]]; then
    install -d -m 0755 "$(dirname "${destination}")"
    rm -f -- "${destination}"
    cp -a -- "${source}" "${destination}"
  else
    rm -f -- "${destination}"
  fi
}

restore_backup() {
  local restored_state=0 state_path="${BACKUP_DIR}/state.json"
  warn "部署失败，正在从 ${BACKUP_DIR} 回滚。"
  systemctl disable --now "${XRAY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  systemctl disable --now "${SING_BOX_SERVICE_NAME}.service" >/dev/null 2>&1 || true

  restore_file_from_backup "${BACKUP_DIR}/nginx/nginx.conf" "${NGINX_CONF}"
  rm -rf -- "${NGINX_STREAM_DIR}"
  if [[ -d "${BACKUP_DIR}/nginx/proxy-stack" ]]; then
    cp -a "${BACKUP_DIR}/nginx/proxy-stack" "${NGINX_STREAM_DIR}"
  fi

  rm -f "${NGINX_SITES_AVAILABLE}"/proxy-stack-* "${NGINX_SITES_ENABLED}"/proxy-stack-*
  if compgen -G "${BACKUP_DIR}/nginx/sites-available/proxy-stack-*" >/dev/null; then
    cp -a "${BACKUP_DIR}"/nginx/sites-available/proxy-stack-* "${NGINX_SITES_AVAILABLE}/"
  fi
  if compgen -G "${BACKUP_DIR}/nginx/sites-enabled/proxy-stack-*" >/dev/null; then
    cp -a "${BACKUP_DIR}"/nginx/sites-enabled/proxy-stack-* "${NGINX_SITES_ENABLED}/"
  fi
  restore_file_from_backup "${BACKUP_DIR}/nginx/sites-enabled/default" "${NGINX_SITES_ENABLED}/default"

  restore_file_from_backup "${BACKUP_DIR}/xray/proxy-stack.json" "${XRAY_CONFIG}"
  restore_file_from_backup "${BACKUP_DIR}/xray/xray-proxy-stack.service" "${XRAY_SERVICE_FILE}"
  restore_file_from_backup "${BACKUP_DIR}/xray/anytls.json" "${SING_BOX_CONFIG}"
  restore_file_from_backup "${BACKUP_DIR}/xray/sing-box-anytls.service" "${SING_BOX_SERVICE_FILE}"
  rm -rf -- "${SING_BOX_SERVICE_DROPIN_DIR}"
  if [[ -d "${BACKUP_DIR}/xray/sing-box-anytls.service.d" ]]; then
    cp -a "${BACKUP_DIR}/xray/sing-box-anytls.service.d" "${SING_BOX_SERVICE_DROPIN_DIR}"
  fi
  restore_file_from_backup "${BACKUP_DIR}/cert-hook.sh" "${CERT_HOOK}"

  rm -rf -- "${CLIENT_DIR}"
  if [[ -d "${BACKUP_DIR}/clients" ]]; then
    cp -a "${BACKUP_DIR}/clients" "${CLIENT_DIR}"
  fi

  local site_backup site_domain site_root
  if compgen -G "${BACKUP_DIR}/site-*" >/dev/null; then
    for site_backup in "${BACKUP_DIR}"/site-*; do
      site_domain="${site_backup##*/site-}"
      validate_domain "${site_domain}" || die "回滚备份中的静态站域名不合法：${site_domain}"
      site_root="${WEB_ROOT}/${site_domain}"
      rm -rf -- "${site_root}"
      cp -a -- "${site_backup}" "${site_root}"
    done
  fi
  restore_file_from_backup "${state_path}" "${STATE_FILE}"

  if [[ -f "${STATE_FILE}" ]] && jq -e '.xhttp != null or .reality != null or .xhttp_reality != null' "${STATE_FILE}" >/dev/null 2>&1; then
    restored_state=1
  fi
  systemctl daemon-reload >/dev/null 2>&1 || true
  if ((restored_state == 1)); then
    systemctl enable "${XRAY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl restart "${XRAY_SERVICE_NAME}.service" >/dev/null 2>&1 || warn "旧 Xray 服务恢复失败。"
  fi
  if [[ -f "${STATE_FILE}" ]] && jq -e '.anytls != null' "${STATE_FILE}" >/dev/null 2>&1; then
    systemctl enable "${SING_BOX_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl restart "${SING_BOX_SERVICE_NAME}.service" >/dev/null 2>&1 || warn "旧 sing-box 服务恢复失败。"
  fi
  if nginx -t >/dev/null 2>&1; then
    systemctl reload nginx >/dev/null 2>&1 || systemctl restart nginx >/dev/null 2>&1 || warn "旧 Nginx 配置恢复后重载失败。"
  else
    warn "旧 Nginx 配置恢复后未通过 nginx -t，请立即检查 ${BACKUP_DIR}。"
  fi
  warn "回滚完成；备份仍保留在 ${BACKUP_DIR}。"
}

create_snell_backup() {
  local stamp client
  stamp="$(date +%Y%m%d-%H%M%S)"
  install -d -m 0700 "${BACKUP_ROOT}"
  BACKUP_DIR="$(mktemp -d "${BACKUP_ROOT}/${stamp}.XXXXXX")"
  install -d -m 0700 "${BACKUP_DIR}/snell"
  [[ -f "${STATE_FILE}" ]] && cp -a "${STATE_FILE}" "${BACKUP_DIR}/state.json"
  [[ -f "${SNELL_CONFIG}" ]] && cp -a "${SNELL_CONFIG}" "${BACKUP_DIR}/snell/server.conf"
  [[ -f "${SNELL_SERVICE_FILE}" ]] && cp -a "${SNELL_SERVICE_FILE}" "${BACKUP_DIR}/snell/snell-server.service"
  if [[ -d "${CLIENT_DIR}" ]]; then
    shopt -s nullglob
    for client in "${CLIENT_DIR}"/snell-*.surge; do
      cp -a -- "${client}" "${BACKUP_DIR}/snell/"
    done
    shopt -u nullglob
  fi
  prune_backups
  info "当前 Snell 配置已备份到 ${BACKUP_DIR}"
}

restore_snell_backup() {
  local client
  warn "Snell 部署失败，正在从 ${BACKUP_DIR} 回滚。"
  systemctl disable --now "${SNELL_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  restore_file_from_backup "${BACKUP_DIR}/snell/server.conf" "${SNELL_CONFIG}"
  restore_file_from_backup "${BACKUP_DIR}/snell/snell-server.service" "${SNELL_SERVICE_FILE}"
  restore_file_from_backup "${BACKUP_DIR}/state.json" "${STATE_FILE}"
  install -d -m 0700 "${CLIENT_DIR}"
  shopt -s nullglob
  for client in "${CLIENT_DIR}"/snell-*.surge; do
    rm -f -- "${client}"
  done
  for client in "${BACKUP_DIR}/snell"/snell-*.surge; do
    cp -a -- "${client}" "${CLIENT_DIR}/"
  done
  shopt -u nullglob
  systemctl daemon-reload >/dev/null 2>&1 || true
  if [[ -f "${STATE_FILE}" ]] && jq -e '.snell != null' "${STATE_FILE}" >/dev/null 2>&1 \
    && [[ -f "${SNELL_CONFIG}" ]]; then
    systemctl enable "${SNELL_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl restart "${SNELL_SERVICE_NAME}.service" >/dev/null 2>&1 \
      || warn "旧 Snell 服务恢复失败。"
  else
    systemctl reset-failed "${SNELL_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  fi
  warn "Snell 回滚完成；备份仍保留在 ${BACKUP_DIR}。"
}

watch_install_exit() {
  local rc=$?
  trap - EXIT
  set +e
  cleanup_runtime
  if ((rc != 0 && INSTALL_TX_ACTIVE == 1 && INSTALL_COMMITTED == 0)); then
    if [[ "${INSTALL_TX_KIND}" == "snell" ]]; then
      restore_snell_backup
    elif [[ "${INSTALL_TX_KIND}" == "naiveproxy" ]]; then
      restore_naiveproxy_backup
    else
      restore_backup
    fi
  fi
  exit "${rc}"
}

prune_backups() {
  local backup count=0
  while IFS= read -r backup; do
    count=$((count + 1))
    if ((count > BACKUP_KEEP)); then
      rm -rf -- "${backup}"
    fi
  done < <(find "${BACKUP_ROOT}" -mindepth 1 -maxdepth 1 -type d -print | sort -r)
}

render_http_bootstrap() {
  local dest="$1"
  cat >"${dest}" <<NGINX_HTTP
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;

    server_tokens off;

    location ^~ /.well-known/acme-challenge/ {
        root ${ACME_ROOT};
        default_type text/plain;
    }

    location / {
        return 404;
    }
}
NGINX_HTTP
}

write_http_bootstrap() {
  local tmp
  tmp="$(mktemp "${NGINX_SITES_AVAILABLE}/.proxy-stack-http.XXXXXX")"
  render_http_bootstrap "${tmp}"
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${NGINX_HTTP_SITE}"
  ln -sfn "${NGINX_HTTP_SITE}" "${NGINX_SITES_ENABLED}/proxy-stack-http"

  if [[ -e "${NGINX_SITES_ENABLED}/default" || -L "${NGINX_SITES_ENABLED}/default" ]]; then
    unlink "${NGINX_SITES_ENABLED}/default"
  fi

  nginx -t
  systemctl enable --now nginx
  systemctl reload nginx
}

ensure_xray_user() {
  if ! getent group "${XRAY_USER}" >/dev/null 2>&1; then
    groupadd --system "${XRAY_USER}"
  fi
  if ! id -u "${XRAY_USER}" >/dev/null 2>&1; then
    useradd --system --gid "${XRAY_USER}" --home-dir /nonexistent --shell /usr/sbin/nologin "${XRAY_USER}"
  fi
  install -d -m 0750 -o root -g "${XRAY_USER}" /usr/local/etc/xray
}

ensure_sing_box_cert_dir() {
  # 脚本 umask 077 下 install -d 会把父目录（默认 /etc/sing-box）建成 0700，
  # 导致 sing-box 用户无法进入目录读取证书，这里显式修正父目录权限。
  if [[ -n "${SING_BOX_CERT_ROOT}" && "${SING_BOX_CERT_ROOT}"   != "/" ]]; then
    install -d -m 0750 -o root -g "${SING_BOX_USER}" "${SING_BOX_CERT_ROOT}"
  fi
  install -d -m 0750 -o root -g "${SING_BOX_USER}" "${SING_BOX_CERT_DIR}"
}

ensure_sing_box_user() {
  if ! getent group "${SING_BOX_USER}" >/dev/null 2>&1; then
    groupadd --system "${SING_BOX_USER}"
  fi
  if ! id -u "${SING_BOX_USER}" >/dev/null 2>&1; then
    useradd --system --gid "${SING_BOX_USER}" --home-dir /nonexistent --shell /usr/sbin/nologin "${SING_BOX_USER}"
  fi
  install -d -m 0750 -o root -g "${SING_BOX_USER}" "${SING_BOX_CONFIG_DIR}"
  ensure_sing_box_cert_dir
}

ensure_naive_user() {
  if ! getent group "${NAIVE_USER}" >/dev/null 2>&1; then
    groupadd --system "${NAIVE_USER}"
  fi
  if ! id -u "${NAIVE_USER}" >/dev/null 2>&1; then
    useradd --system --gid "${NAIVE_USER}" --home-dir /nonexistent --shell /usr/sbin/nologin "${NAIVE_USER}"
  fi
  install -d -m 0750 -o root -g "${NAIVE_USER}" "${NAIVE_CONFIG_DIR}"
}

ensure_caddy_user() {
  if ! getent group "${CADDY_USER}" >/dev/null 2>&1; then
    groupadd --system "${CADDY_USER}"
  fi
  if ! id -u "${CADDY_USER}" >/dev/null 2>&1; then
    useradd --system --gid "${CADDY_USER}" --home-dir /nonexistent --shell /usr/sbin/nologin "${CADDY_USER}"
  fi
  install -d -m 0750 -o root -g "${CADDY_USER}" "${CADDY_CONFIG_DIR}"
  install -d -m 0755 /var/lib/caddy-naive /var/log/caddy-naive
}

ensure_snell_user() {
  if ! getent group "${SNELL_USER}" >/dev/null 2>&1; then
    groupadd --system "${SNELL_USER}"
  fi
  if ! id -u "${SNELL_USER}" >/dev/null 2>&1; then
    useradd --system --gid "${SNELL_USER}" --home-dir /nonexistent --shell /usr/sbin/nologin "${SNELL_USER}"
  fi
  install -d -m 0750 -o root -g "${SNELL_USER}" "${SNELL_CONFIG_DIR}"
}

port_is_listening() {
  local port="$1"
  grep -Eq "(^|:)${port}$" < <(ss -lntH 2>/dev/null | awk '{print $4}')
}

udp_port_is_listening() {
  local port="$1"
  grep -Eq "(^|:)${port}$" < <(ss -Hlun 2>/dev/null | awk '{print $4}')
}

validate_snell_ports() {
  local existing_port port label other_port
  existing_port="$(jq -r '.snell.port // empty' "${STATE_FILE}" 2>/dev/null || true)"
  if [[ -n "${existing_port}" ]]; then
    if [[ "${SNELL_PORT_EXPLICIT}" == "1" && "${SNELL_PORT}"   != "${existing_port}" ]]; then
      die "Snell 已使用端口 ${existing_port}，不能直接改为 ${SNELL_PORT}；请先卸载后重新安装。"
    fi
    port="${existing_port}"
  else
    port="${SNELL_PORT}"
  fi
  validate_port "${port}" || die "Snell 端口不合法：${port}"

  while IFS=$'\t' read -r label other_port; do
    [[ -n "${other_port}" ]] || continue
    if [[ "${other_port}" == "${port}" ]]; then
      die "Snell 端口 ${port} 与已有 ${label} 端口冲突。"
    fi
  done < <(jq -r '
    [
      ["HTTPS", .https_port],
      ["HTTPS 回落", .https_fallback_port],
      ["AnyTLS relay", .anytls_relay_port],
      ["XHTTP", .xhttp.port],
      ["REALITY", .reality.port],
      ["XHTTP + REALITY", .xhttp_reality.port],
      ["AnyTLS", .anytls.port]
    ][] | select(.[1] != null) | @tsv
  ' "${STATE_FILE}")
}

check_snell_port_availability() {
  local port
  port="$(jq -r '.snell.port // empty' "${NEW_STATE_FILE}")"
  [[ -n "${port}" ]] || port="${SNELL_PORT}"
  if port_is_listening "${port}" || udp_port_is_listening "${port}"; then
    if systemctl is-active --quiet "${SNELL_SERVICE_NAME}.service" 2>/dev/null \
      && [[ -f "${SNELL_CONFIG}" ]]; then
      warn "检测到本脚本管理的 Snell 服务正在使用端口 ${port}，继续修复安装。"
      return 0
    fi
    die "Snell 端口 ${port}（TCP 或 UDP）已被其它服务占用。"
  fi
}

check_port_availability() {
  if port_is_listening 80 && ! systemctl is-active --quiet nginx 2>/dev/null; then
    die "公网 80 已被其它服务占用。请使用全新服务器或先完成旧节点迁移。"
  fi
  if port_is_listening 443; then
    if [[ -f "${NGINX_STREAM_FILE}" ]] && systemctl is-active --quiet nginx 2>/dev/null; then
      warn "检测到本脚本管理的 443 stream 配置，继续修复安装。"
    else
      die "公网 443 已被其它服务占用。请使用全新服务器或先完成旧节点迁移。"
    fi
  fi

  local -a port_specs=("HTTPS:${NGINX_HTTPS_PORT}")
  if install_uses_https_fallback; then
    port_specs+=("HTTPS 回落:${NGINX_HTTPS_FALLBACK_PORT}")
  fi
  if install_uses_anytls_relay; then
    port_specs+=("AnyTLS relay:${ANYTLS_RELAY_PORT}")
  fi
  if install_uses_protocol xhttp; then
    port_specs+=("XHTTP:$(state_port_or_default xhttp "${XHTTP_PORT}")")
  fi
  if install_uses_protocol reality; then
    port_specs+=("REALITY:$(state_port_or_default reality "${REALITY_PORT}")")
  fi
  if install_uses_protocol xhttp-reality; then
    port_specs+=("XHTTP-REALITY:$(state_port_or_default xhttp-reality "${XHTTP_REALITY_PORT}")")
  fi
  if install_uses_protocol anytls; then
    port_specs+=("AnyTLS:$(state_port_or_default anytls "${ANYTLS_PORT}")")
  fi

  local spec label port
  for spec in "${port_specs[@]}"; do
    label="${spec%%:*}"
    port="${spec#*:}"
    port_is_listening "${port}" || continue
    case "${label}" in
      HTTPS|"HTTPS 回落"|"AnyTLS relay")
        if systemctl is-active --quiet nginx 2>/dev/null \
          && [[ -n "$(find "${NGINX_SITES_ENABLED}" -maxdepth 1 -name 'proxy-stack-*' -print -quit 2>/dev/null)" ]]; then
          continue
        fi
        ;;
      XHTTP|REALITY|XHTTP-REALITY)
        systemctl is-active --quiet "${XRAY_SERVICE_NAME}.service" 2>/dev/null && continue
        ;;
      AnyTLS)
        systemctl is-active --quiet "${SING_BOX_SERVICE_NAME}.service" 2>/dev/null && continue
        ;;
    esac
    die "${label} 内部端口 ${port} 已被占用。"
  done
}

version_at_least() {
  local installed="${1#v}"
  local required="${2#v}"
  dpkg --compare-versions "${installed}" ge "${required}"
}

xray_installed_version() {
  xray version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1
}

sing_box_installed_version() {
  sing-box version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1
}

snell_installed_version() {
  "${SNELL_BIN}" --version 2>&1 | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true
}

release_tag() {
  local version="$1"
  if [[ "${version}" == "latest" ]]; then
    printf 'latest'
  else
    printf 'v%s' "${version#v}"
  fi
}

install_xray_binary() {
  local installed_version=""
  if command -v xray >/dev/null 2>&1 && [[ "${FORCE_XRAY_INSTALL}" != "1" ]]; then
    installed_version="$(xray_installed_version)"
    if [[ "${XRAY_VERSION}" == "latest" ]] \
      || { [[ -n "${installed_version}" ]] && version_at_least "${installed_version}" "${XRAY_VERSION}"; }; then
      local detected_xray
      detected_xray="$(command -v xray)"
      if [[ "${detected_xray}"   != "/usr/local/bin/xray" ]]; then
        install -m 0755 "${detected_xray}" /usr/local/bin/xray
      fi
      info "复用现有 Xray：$(xray version 2>/dev/null | head -n 1)"
      return
    fi
    warn "现有 Xray ${installed_version:-unknown} 低于要求的 ${XRAY_VERSION}，将安装固定版本。"
  fi

  local asset release_api release_json asset_url digest zip_path unpack_dir xray_bin tag
  case "$(uname -m)" in
    x86_64|amd64) asset="Xray-linux-64.zip" ;;
    aarch64|arm64) asset="Xray-linux-arm64-v8a.zip" ;;
    *) die "不支持的 CPU 架构：$(uname -m)" ;;
  esac

  tag="$(release_tag "${XRAY_VERSION}")"
  if [[ "${tag}" == "latest" ]]; then
    release_api="https://api.github.com/repos/XTLS/Xray-core/releases/latest"
  else
    release_api="https://api.github.com/repos/XTLS/Xray-core/releases/tags/${tag}"
  fi

  info "从 GitHub 获取 Xray 发布信息"
  release_json="$(curl -fsSL --retry 3 --connect-timeout 15 "${release_api}")" \
    || die "无法获取 Xray 发布信息。"
  asset_url="$(printf '%s' "${release_json}" | jq -r --arg name "${asset}" \
    '.assets[] | select(.name == $name) | .url' | head -n 1)"
  digest="$(printf '%s' "${release_json}" | jq -r --arg name "${asset}" \
    '.assets[] | select(.name == $name) | .digest // empty' | head -n 1)"
  [[ -n "${asset_url}" ]] || die "发布信息中找不到 ${asset}。"
  [[ "${digest}" == sha256:* ]] || die "发布信息缺少 ${asset} 的 SHA256 摘要。"

  zip_path="${TMP_RUNTIME}/${asset}"
  info "下载并校验 Xray"
  curl -fL --retry 3 --connect-timeout 15 \
    -H 'Accept: application/octet-stream' \
    -o "${zip_path}" "${asset_url}"
  printf '%s  %s\n' "${digest#sha256:}" "${zip_path}" | sha256sum -c - >/dev/null

  unpack_dir="${TMP_RUNTIME}/xray-unpack"
  install -d -m 0700 "${unpack_dir}"
  unzip -q "${zip_path}" -d "${unpack_dir}"
  xray_bin="$(find "${unpack_dir}" -type f -name xray -perm -111 | head -n 1)"
  [[ -n "${xray_bin}" ]] || die "Xray 压缩包中没有找到可执行文件。"
  install -m 0755 "${xray_bin}" /usr/local/bin/xray
}

install_sing_box_binary() {
  local installed_version=""
  if command -v sing-box >/dev/null 2>&1 && [[ "${FORCE_SING_BOX_INSTALL}" != "1" ]]; then
    installed_version="$(sing_box_installed_version)"
    if [[ "${SING_BOX_VERSION}" == "latest" ]] \
      || { [[ -n "${installed_version}" ]] && version_at_least "${installed_version}" "${SING_BOX_VERSION}"; }; then
      local detected_sing_box
      detected_sing_box="$(command -v sing-box)"
      if [[ "${detected_sing_box}"   != "${SING_BOX_BIN}" ]]; then
        install -m 0755 "${detected_sing_box}" "${SING_BOX_BIN}"
      fi
      info "复用现有 sing-box：$(sing-box version 2>/dev/null | head -n 1)"
      return
    fi
    warn "现有 sing-box ${installed_version:-unknown} 低于要求的 ${SING_BOX_VERSION}，将安装固定版本。"
  fi

  local arch asset release_api release_json asset_url digest archive unpack_dir sing_box_bin tag
  case "$(uname -m)" in
    x86_64|amd64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *) die "sing-box 不支持当前 CPU 架构：$(uname -m)" ;;
  esac

  tag="$(release_tag "${SING_BOX_VERSION}")"
  if [[ "${tag}" == "latest" ]]; then
    release_api="https://api.github.com/repos/SagerNet/sing-box/releases/latest"
  else
    release_api="https://api.github.com/repos/SagerNet/sing-box/releases/tags/${tag}"
  fi

  info "从 GitHub 获取 sing-box 发布信息"
  release_json="$(curl -fsSL --retry 3 --connect-timeout 15 "${release_api}")" \
    || die "无法获取 sing-box 发布信息。"
  asset="$(printf '%s' "${release_json}" | jq -r --arg arch "${arch}" \
    '.assets[] | select(.name | test("^sing-box-[0-9.]+-linux-" + $arch + "\\.tar\\.gz$")) | .name' | head -n 1)"
  asset_url="$(printf '%s' "${release_json}" | jq -r --arg name "${asset}" \
    '.assets[] | select(.name == $name) | .url' | head -n 1)"
  digest="$(printf '%s' "${release_json}" | jq -r --arg name "${asset}" \
    '.assets[] | select(.name == $name) | .digest // empty' | head -n 1)"
  [[ -n "${asset}" && -n "${asset_url}" ]] || die "发布信息中找不到 sing-box linux-${arch} 压缩包。"
  [[ "${digest}" == sha256:* ]] || die "发布信息缺少 ${asset} 的 SHA256 摘要。"

  archive="${TMP_RUNTIME}/${asset}"
  info "下载并校验 sing-box"
  curl -fL --retry 3 --connect-timeout 15 \
    -H 'Accept: application/octet-stream' \
    -o "${archive}" "${asset_url}"
  printf '%s  %s\n' "${digest#sha256:}" "${archive}" | sha256sum -c - >/dev/null

  unpack_dir="${TMP_RUNTIME}/sing-box-unpack"
  install -d -m 0700 "${unpack_dir}"
  tar -xzf "${archive}" -C "${unpack_dir}"
  sing_box_bin="$(find "${unpack_dir}" -type f -name sing-box -perm -111 | head -n 1)"
  [[ -n "${sing_box_bin}" ]] || die "sing-box 压缩包中没有找到可执行文件。"
  install -m 0755 "${sing_box_bin}" "${SING_BOX_BIN}"
}

naive_installed_version() {
  "${NAIVE_BIN}" --version 2>&1 | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+-[0-9]+' | head -n 1 || true
}

caddy_naive_installed_version() {
  "${CADDY_BIN}" version 2>&1 | grep -Eo 'v?[0-9]+\.[0-9]+\.[0-9]+-naive[0-9]+' | head -n 1 || true
}

install_naive_binary() {
  local installed_version=""
  if [[ -x "${NAIVE_BIN}" && "${FORCE_NAIVE_INSTALL}" != "1" ]]; then
    installed_version="$(naive_installed_version)"
    if [[ "${installed_version}" == "${NAIVE_VERSION#v}" ]]; then
      info "复用现有 NaiveProxy：${NAIVE_VERSION}"
      return
    fi
    warn "现有 NaiveProxy ${installed_version:-unknown} 不是要求的 ${NAIVE_VERSION}，将安装固定版本。"
  fi

  local arch asset_url digest archive unpack_dir naive_bin
  case "$(uname -m)" in
    x86_64|amd64)
      arch="x64"
      digest="80214dfea1767f6ecf63a3a79dc9f48b203460f51abc609357fff48dd5844c7d"
      ;;
    aarch64|arm64)
      arch="arm64"
      digest="8f4d917fa39a5d8cf1c17fc12ffd99ba84c015b62b43461d09cc074ca4114d8d"
      ;;
    *) die "NaiveProxy 不支持当前 CPU 架构：$(uname -m)";;
  esac
  archive="${TMP_RUNTIME}/naiveproxy-linux-${arch}.tar.xz"
  asset_url="https://github.com/klzgrad/naiveproxy/releases/download/${NAIVE_VERSION}/naiveproxy-${NAIVE_VERSION}-linux-${arch}.tar.xz"
  info "下载并校验 NaiveProxy ${NAIVE_VERSION}"
  curl -fL --retry 3 --connect-timeout 15 -o "${archive}" "${asset_url}" \
    || die "NaiveProxy 服务端下载失败。"
  printf '%s %s\n' "${digest}" "${archive}" | sha256sum -c - >/dev/null \
    || die "NaiveProxy 服务端 SHA-256 校验失败。"
  unpack_dir="${TMP_RUNTIME}/naive-unpack"
  install -d -m 0700 "${unpack_dir}"
  tar -xJf "${archive}" -C "${unpack_dir}"
  naive_bin="$(find "${unpack_dir}" -type f -name naive -perm -111 | head -n 1)"
  [[ -n "${naive_bin}" ]] || die "NaiveProxy 压缩包中没有找到 naive 可执行文件。"
  install -m 0755 "${naive_bin}" "${NAIVE_BIN}"
}

install_caddy_naive_binary() {
  local installed_version=""
  if [[ -x "${CADDY_BIN}" && "${FORCE_CADDY_INSTALL}" != "1" ]]; then
    installed_version="$(caddy_naive_installed_version)"
    if [[ "${installed_version#v}" == "${CADDY_NAIVE_VERSION#v}" ]]; then
      info "复用现有 Caddy NaiveProxy：${CADDY_NAIVE_VERSION}"
      return
    fi
    warn "现有 Caddy NaiveProxy ${installed_version:-unknown} 不是要求的 ${CADDY_NAIVE_VERSION}，将安装固定版本。"
  fi

  local arch asset_url digest archive unpack_dir caddy_bin
  case "$(uname -m)" in
    x86_64|amd64|aarch64|arm64)
      arch="$(uname -m)"
      ;;
    *) die "Caddy NaiveProxy 不支持当前 CPU 架构：$(uname -m)";;
  esac
  archive="${TMP_RUNTIME}/caddy-forwardproxy-naive.tar.xz"
  asset_url="https://github.com/klzgrad/forwardproxy/releases/download/${CADDY_NAIVE_VERSION}/caddy-forwardproxy-naive.tar.xz"
  digest="c273dc07dd79c5919f97639cbdcb559d40ce90475dbd8aac80641b0a8c8065ff"
  info "下载并校验 Caddy NaiveProxy ${CADDY_NAIVE_VERSION}"
  curl -fL --retry 3 --connect-timeout 15 -o "${archive}" "${asset_url}" \
    || die "Caddy NaiveProxy 下载失败。"
  printf '%s %s\n' "${digest}" "${archive}" | sha256sum -c - >/dev/null \
    || die "Caddy NaiveProxy SHA-256 校验失败。"
  unpack_dir="${TMP_RUNTIME}/caddy-naive-unpack"
  install -d -m 0700 "${unpack_dir}"
  tar -xJf "${archive}" -C "${unpack_dir}"
  caddy_bin="$(find "${unpack_dir}" -type f -name caddy -perm -111 | head -n 1)"
  [[ -n "${caddy_bin}" ]] || die "Caddy NaiveProxy 压缩包中没有找到 caddy 可执行文件。"
  install -m 0755 "${caddy_bin}" "${CADDY_BIN}"
}

install_snell_binary() {
  local required_version="${SNELL_VERSION#v}"
  local installed_version=""
  if [[ -x "${SNELL_BIN}" && "${FORCE_SNELL_INSTALL}" != "1" ]]; then
    installed_version="$(snell_installed_version)"
    if [[ "${installed_version}" == "${required_version}" ]]; then
      info "复用现有 Snell：${SNELL_VERSION}"
      return
    fi
    warn "现有 Snell ${installed_version:-unknown} 不是要求的 ${SNELL_VERSION}，将安装固定版本。"
  fi

  local arch asset_url expected_sha zip_path unpack_dir snell_bin
  case "$(uname -m)" in
    x86_64|amd64)
      arch="amd64"
      expected_sha="9bea1c2b9e35b73b31634856c04d18c393072b9e5dcde6a32781d8b8f908c539"
      ;;
    aarch64|arm64)
      arch="aarch64"
      expected_sha="2f178bf5ac468ce1a130454efa40a0603fbbe4e47ecc4880a989f4abc7f824cf"
      ;;
    *) die "Snell 不支持当前 CPU 架构：$(uname -m)" ;;
  esac

  asset_url="https://dl.nssurge.com/snell/snell-server-${SNELL_VERSION}-linux-${arch}.zip"
  zip_path="${TMP_RUNTIME}/snell-server.zip"
  info "下载并校验 Snell ${SNELL_VERSION}"
  curl -fL --retry 3 --connect-timeout 15 -o "${zip_path}" "${asset_url}" \
    || die "Snell 服务端下载失败。"
  printf '%s  %s\n' "${expected_sha}" "${zip_path}" | sha256sum -c - >/dev/null \
    || die "Snell 服务端 SHA-256 校验失败。"

  unpack_dir="${TMP_RUNTIME}/snell-unpack"
  install -d -m 0700 "${unpack_dir}"
  unzip -q "${zip_path}" -d "${unpack_dir}"
  snell_bin="$(find "${unpack_dir}" -type f -name snell-server -perm -111 | head -n 1)"
  [[ -n "${snell_bin}" ]] || die "Snell 压缩包中没有找到 snell-server。"
  install -m 0755 "${snell_bin}" "${SNELL_BIN}"
}

certificate_is_usable() {
  local cert="$1"
  local key="$2"
  local hostname="$3"
  local min_days="$4"
  local checkhost_output cert_pub key_pub

  [[ -s "${cert}" && -s "${key}" ]] || return 1
  openssl x509 -in "${cert}" -noout -checkend "$((min_days * 86400))" >/dev/null 2>&1 || return 1
  checkhost_output="$(openssl x509 -in "${cert}" -noout -checkhost "${hostname}" 2>&1)" || return 1
  grep -Fq "does match" <<<"${checkhost_output}" || return 1

  cert_pub="$(openssl x509 -in "${cert}" -pubkey -noout 2>/dev/null \
    | openssl pkey -pubin -outform DER 2>/dev/null \
    | openssl dgst -sha256 2>/dev/null)" || return 1
  key_pub="$(openssl pkey -in "${key}" -pubout -outform DER 2>/dev/null \
    | openssl dgst -sha256 2>/dev/null)" || return 1
  [[ -n "${cert_pub}" && "${cert_pub}" == "${key_pub}" ]]
}

certificate_renewal_is_configured() {
  local domain="$1"
  local renewal_conf="${CERTBOT_RENEWAL_DIR}/${domain}.conf"
  local certbot_output

  [[ -s "${renewal_conf}" ]] || return 1
  command -v certbot >/dev/null 2>&1 || return 1
  certbot_output="$(certbot certificates --cert-name "${domain}" --non-interactive 2>/dev/null)" || return 1
  grep -Fq "Certificate Name: ${domain}" <<<"${certbot_output}"
}

ensure_certificate() {
  local domain="$1"
  local fullchain="/etc/letsencrypt/live/${domain}/fullchain.pem"
  local privkey="/etc/letsencrypt/live/${domain}/privkey.pem"
  local renewal_conf="${CERTBOT_RENEWAL_DIR}/${domain}.conf"
  local need_force=0

  if [[ "${FORCE_CERT_REISSUE}" == "0" ]] \
    && certificate_is_usable "${fullchain}" "${privkey}" "${domain}" "${CERT_MIN_VALID_DAYS}" \
    && certificate_renewal_is_configured "${domain}"; then
    info "复用 ${domain} 的有效证书"
    return
  fi

  # 证书文件存在但不满足域名、期限或私钥校验时必须强制重签，否则
  # --keep-until-expiring 可能直接跳过处理。
  if [[ "${FORCE_CERT_REISSUE}" == "1" || -f "${renewal_conf}" || -e "${fullchain}" ]]; then
    need_force=1
  fi

  info "申请或更新 ${domain} 的证书"
  local -a certbot_args=(
    certonly
    -d "${domain}" --cert-name "${domain}"
    --non-interactive --agree-tos --keep-until-expiring
    --preferred-challenges http
  )
  if jq -e '.naiveproxy != null' "${STATE_FILE}" >/dev/null 2>&1; then
    certbot_args+=(--standalone)
  else
    certbot_args+=(--webroot -w "${ACME_ROOT}")
  fi
  if [[ "${need_force}" == "1" ]]; then
    certbot_args+=(--force-renewal)
  fi
  if [[ -n "${CERT_EMAIL}" ]]; then
    certbot_args+=(--email "${CERT_EMAIL}")
  else
    certbot_args+=(--register-unsafely-without-email)
  fi
  (umask 022; certbot "${certbot_args[@]}")
  NEW_CERT_COUNT=$((NEW_CERT_COUNT + 1))
}

site_brand() {
  local domain="$1"
  local first="${domain%%.*}"
  printf '%s' "${first}" | tr '[:lower:]' '[:upper:]'
}

generate_reality_keys() {
  local output private_key public_key
  output="$(xray x25519 2>/dev/null)" || die "无法生成 REALITY 密钥。"
  private_key="$(printf '%s\n' "${output}" | sed -n 's/^PrivateKey:[[:space:]]*//p' | head -n 1)"
  public_key="$(printf '%s\n' "${output}" | sed -n 's/^Password[^:]*:[[:space:]]*//p' | head -n 1)"
  [[ "${private_key}" =~ ^[A-Za-z0-9_-]{43}$ ]] || die "无法解析 REALITY 私钥。"
  [[ "${public_key}" =~ ^[A-Za-z0-9_-]{43}$ ]] || die "无法解析 REALITY 公钥。"
  printf '%s\n%s\n' "${private_key}" "${public_key}"
}

generate_vless_encryption() {
  # 输出两行：第一行服务端 decryption，第二行客户端 encryption。
  local auth="${1}" raw line decryption encryption
  command -v xray >/dev/null 2>&1 || die "未找到 xray，无法生成 VLESS Encryption 参数。"
  raw="$(xray vlessenc 2>&1)" || die "xray vlessenc 执行失败，请升级 Xray-core。"
  if [[ "${raw}" == *"unknown command"* ]]; then
    die "当前 Xray 版本不支持 xray vlessenc，请使用 v26.11.9 或更新版本。"
  fi
  case "${auth}" in
    mlkem) line="ML-KEM-768" ;;
    x25519) line="X25519" ;;
    *) die "未知的 VLESS Encryption 认证方式：${auth}" ;;
  esac
  decryption="$(printf '%s\n' "${raw}" | jq -R -s --arg auth "Authentication: ${line}," '
    split("\n")
    | [range(length) as $i | select(.[$i] != null and (.[$i] | startswith($auth)))
       | .[$i + 1] | select(. != null and contains("\"decryption\""))]
    | first // empty
    | capture("\"decryption\": *\"(?<v>[^\"]+)\"").v
  ' -r 2>/dev/null || true)"
  encryption="$(printf '%s\n' "${raw}" | jq -R -s --arg auth "Authentication: ${line}," '
    split("\n")
    | [range(length) as $i | select(.[$i] != null and (.[$i] | startswith($auth)))
       | .[$i + 2] | select(. != null and contains("\"encryption\""))]
    | first // empty
    | capture("\"encryption\": *\"(?<v>[^\"]+)\"").v
  ' -r 2>/dev/null || true)"
  [[ "${decryption}" == mlkem768x25519plus.* ]] || die "无法从 xray vlessenc 输出解析 decryption。"
  [[ "${encryption}" == mlkem768x25519plus.* ]] || die "无法从 xray vlessenc 输出解析 encryption。"
  printf '%s\n%s\n' "${decryption}" "${encryption}"
}

prepare_vless_encryption() {
  local label="$1"
  local rotate_flag="$2"
  local want_encryption="$3"
  local configured_auth="$4"
  local auth_explicit="$5"
  local force_rotation="$6"
  local configured_encryption="$7"
  local configured_decryption="$8"
  local existing="$9"
  local existing_encryption existing_decryption existing_auth auth
  local encryption decryption key_lines

  if [[ -z "${want_encryption}" && -n "$(jq -r '.decryption // empty' <<<"${existing}")" ]]; then
    want_encryption="1"
  fi
  want_encryption="${want_encryption:-0}"

  existing_encryption="$(jq -r '.encryption // empty' <<<"${existing}")"
  existing_decryption="$(jq -r '.decryption // empty' <<<"${existing}")"

  if [[ "${want_encryption}" == "0" ]]; then
    if [[ -n "${existing_decryption}" && "${force_rotation}" != "1" ]]; then
      die "关闭已有 VLESS Encryption 会更换凭据，必须显式传入 ${rotate_flag}。"
    fi
    printf '%s' "$(jq -c 'del(.encryption, .decryption, .vless_auth)' <<<"${existing}")"
    return 0
  fi

  if [[ -n "${existing_decryption}" && "${force_rotation}" != "1" ]]; then
    if [[ -n "${configured_encryption}" || -n "${configured_decryption}" ]]; then
      if [[ "${configured_encryption}" == "${existing_encryption}" && "${configured_decryption}" == "${existing_decryption}" ]]; then
        printf '%s' "${existing}"
        return 0
      fi
      die "${label} 已开启 VLESS Encryption，替换密钥必须显式传入 ${rotate_flag}。"
    fi
    [[ -n "${existing_encryption}" ]] || die "${label} 状态文件缺少客户端 encryption 参数，无法安全复用。"
    printf '%s' "${existing}"
    return 0
  fi

  if [[ -n "${configured_encryption}" || -n "${configured_decryption}" ]]; then
    printf '%s' "$(jq -c --arg e "${configured_encryption}" --arg d "${configured_decryption}" \
      '.encryption = $e | .decryption = $d' <<<"${existing}")"
    return 0
  fi

  existing_auth="$(jq -r '.vless_auth // empty' <<<"${existing}")"
  auth="${configured_auth}"
  if [[ "${auth_explicit}" != "1" && -n "${existing_auth}" ]]; then
    auth="${existing_auth}"
  fi
  info "生成 ${label} VLESS Encryption 参数（认证方式：${auth}）" >&2
  key_lines="$(generate_vless_encryption "${auth}")"
  decryption="$(sed -n '1p' <<<"${key_lines}")"
  encryption="$(sed -n '2p' <<<"${key_lines}")"
  printf '%s' "$(jq -c --arg e "${encryption}" --arg d "${decryption}" --arg a "${auth}" \
    '.encryption = $e | .decryption = $d | .vless_auth = $a' <<<"${existing}")"
}

prepare_xhttp_vless_encryption() {
  prepare_vless_encryption \
    "XHTTP" \
    "--rotate-xhttp-key" \
    "${XHTTP_VLESS_ENCRYPTION}" \
    "${XHTTP_VLESS_AUTH}" \
    "${XHTTP_VLESS_AUTH_EXPLICIT}" \
    "${FORCE_XHTTP_KEY_ROTATION}" \
    "${XHTTP_ENCRYPTION}" \
    "${XHTTP_DECRYPTION}" \
    "$1"
}

prepare_xhttp_reality_vless_encryption() {
  prepare_vless_encryption \
    "XHTTP + REALITY" \
    "--rotate-xhttp-reality-key" \
    "${XHTTP_REALITY_VLESS_ENCRYPTION}" \
    "${XHTTP_REALITY_VLESS_AUTH}" \
    "${XHTTP_REALITY_VLESS_AUTH_EXPLICIT}" \
    "${FORCE_XHTTP_REALITY_KEY_ROTATION}" \
    "${XHTTP_REALITY_ENCRYPTION}" \
    "${XHTTP_REALITY_DECRYPTION}" \
    "$1"
}

protocol_is_requested() {
  local protocol="$1"
  [[ "${REPAIR_EXISTING}" == "1" || "${MODE}" == "all" || "${MODE}" == "${protocol}" ]]
}

state_has_xray_nodes() {
  local state_file="$1"
  [[ -f "${state_file}" ]] \
    && jq -e '.xhttp != null or .reality != null or .xhttp_reality != null' "${state_file}" >/dev/null 2>&1
}

xray_is_in_scope() {
  case "${MODE}" in
    all|xhttp|reality|xhttp-reality) return 0 ;;
  esac
  [[ "${REPAIR_EXISTING}" == "1" ]] && state_has_xray_nodes "${NEW_STATE_FILE}"
}

anytls_is_in_scope() {
  case "${MODE}" in
    all|anytls) return 0 ;;
  esac
  [[ "${REPAIR_EXISTING}" == "1" ]] && state_file_has_node "${NEW_STATE_FILE}" anytls
}

validate_unselected_nodes() {
  local protocol state_key domain fullchain privkey file symlink
  for protocol in xhttp reality xhttp-reality anytls; do
    state_key="$(state_protocol_key "${protocol}")"
    jq -e --arg protocol "${state_key}" '.[$protocol] != null' "${NEW_STATE_FILE}" >/dev/null || continue
    protocol_is_requested "${protocol}" && continue

    domain="$(jq -r --arg protocol "${state_key}" '.[$protocol].domain // empty' "${NEW_STATE_FILE}")"
    validate_domain "${domain}" || die "${protocol} 状态中的域名不合法：${domain}"

    fullchain="/etc/letsencrypt/live/${domain}/fullchain.pem"
    privkey="/etc/letsencrypt/live/${domain}/privkey.pem"
    certificate_is_usable "${fullchain}" "${privkey}" "${domain}" 0 \
      || die "${protocol} 证书当前不可用。默认不会修改未选协议；请单独执行 --mode ${protocol} 或传入 --repair-existing。"

    case "${protocol}" in
      xhttp|reality)
        file="${NGINX_SITES_AVAILABLE}/proxy-stack-${protocol}-${domain}.conf"
        symlink="${NGINX_SITES_ENABLED}/proxy-stack-${protocol}-${domain}.conf"
        [[ -f "${file}" && ( -e "${symlink}" || -L "${symlink}" ) ]] \
          || die "${protocol} 的 Nginx 站点配置不完整。默认不会修改未选协议；请单独执行 --mode ${protocol} 或传入 --repair-existing。"
        grep -Fq 'proxy_protocol' "${file}" \
          || die "${protocol} 的现有站点未启用 PROXY protocol。请单独执行 --mode ${protocol} 或传入 --repair-existing。"
        ;;
      xhttp-reality)
        file="${NGINX_SITES_AVAILABLE}/proxy-stack-xhttp-reality-${domain}.conf"
        symlink="${NGINX_SITES_ENABLED}/proxy-stack-xhttp-reality-${domain}.conf"
        [[ -f "${file}" && ( -e "${symlink}" || -L "${symlink}" ) ]] \
          || die "XHTTP + REALITY 的 Nginx 回落站点配置不完整。默认不会修改未选协议；请单独执行 --mode xhttp-reality 或传入 --repair-existing。"
        grep -Fq "listen 127.0.0.1:${NGINX_HTTPS_FALLBACK_PORT} ssl" "${file}" \
          || die "XHTTP + REALITY 的本地静态站回落端口配置不完整。请单独执行 --mode xhttp-reality 或传入 --repair-existing。"
        ;;
      anytls)
        file="${NGINX_SITES_AVAILABLE}/proxy-stack-anytls-${domain}.conf"
        symlink="${NGINX_SITES_ENABLED}/proxy-stack-anytls-${domain}.conf"
        [[ -f "${file}" && ( -e "${symlink}" || -L "${symlink}" ) ]] \
          || die "AnyTLS 的 Nginx HTTP 站点配置不完整。默认不会修改未选协议；请单独执行 --mode anytls 或传入 --repair-existing。"
        [[ -s "${SING_BOX_CONFIG}" && -s "${SING_BOX_CERT_FILE}" && -s "${SING_BOX_KEY_FILE}" ]] \
          || die "AnyTLS 的服务或证书副本不完整。默认不会修改未选协议；请单独执行 --mode anytls 或传入 --repair-existing。"
        certificate_is_usable "${SING_BOX_CERT_FILE}" "${SING_BOX_KEY_FILE}" "${domain}" 0 \
          || die "AnyTLS 服务端证书副本当前不可用。请单独执行 --mode anytls 或传入 --repair-existing。"
        ;;
    esac
  done
}

managed_domains_for_mode() {
  local state_file="$1"
  jq -r --arg mode "${MODE}" --arg repair "${REPAIR_EXISTING}" '
    if $repair == "1" or $mode == "all" then
      [.xhttp.domain // empty, .reality.domain // empty, .xhttp_reality.domain // empty, .anytls.domain // empty][]
    elif $mode == "xhttp" then
      .xhttp.domain // empty
    elif $mode == "reality" then
      .reality.domain // empty
    elif $mode == "xhttp-reality" then
      .xhttp_reality.domain // empty
    elif $mode == "anytls" then
      .anytls.domain // empty
    else
      empty
    end
  ' "${state_file}"
}

prepare_xhttp_node() {
  local existing existing_domain existing_uuid existing_path existing_name existing_port existing_mode
  local existing_site_profile domain uuid path node_name port node_json other_domain mode site_profile
  existing="$(jq -c '.xhttp // null' "${NEW_STATE_FILE}")"
  existing_domain="$(jq -r 'if . == null then empty else .domain // empty end' <<<"${existing}")"
  domain="${XHTTP_DOMAIN:-${existing_domain}}"
  validate_domain "${domain}" || die "XHTTP 域名格式不合法：${domain}"

  other_domain="$(jq -r '.reality.domain // empty' "${NEW_STATE_FILE}")"
  [[ -z "${other_domain}" || "${other_domain}"   != "${domain}" ]] || die "XHTTP 与 REALITY 不能使用同一个域名。"
  other_domain="$(jq -r '.xhttp_reality.domain // empty' "${NEW_STATE_FILE}")"
  [[ -z "${other_domain}" || "${other_domain}"   != "${domain}" ]] || die "XHTTP 与 XHTTP + REALITY 不能使用同一个域名。"
  other_domain="$(jq -r '.anytls.domain // empty' "${NEW_STATE_FILE}")"
  [[ -z "${other_domain}" || "${other_domain}"   != "${domain}" ]] || die "XHTTP 与 AnyTLS 不能使用同一个域名。"

  existing_uuid="$(jq -r 'if . == null then empty else .uuid // empty end' <<<"${existing}")"
  existing_path="$(jq -r 'if . == null then empty else .path // empty end' <<<"${existing}")"
  existing_name="$(jq -r 'if . == null then empty else .node_name // empty end' <<<"${existing}")"
  existing_port="$(jq -r 'if . == null then 0 else .port // 0 end' <<<"${existing}")"
  existing_mode="$(jq -r 'if . == null then empty else .mode // empty end' <<<"${existing}")"
  existing_site_profile="$(jq -r 'if . == null then empty else .site_profile // empty end' <<<"${existing}")"

  if [[ -n "${existing_uuid}" ]]; then
    [[ -z "${XHTTP_UUID}" || "${XHTTP_UUID}" == "${existing_uuid}" ]] \
      || die "XHTTP 已存在，不能直接更改 UUID。"
    uuid="${existing_uuid}"
  else
    uuid="${XHTTP_UUID:-$(xray uuid)}"
  fi
  validate_uuid "${uuid}" || die "XHTTP UUID 格式不合法：${uuid}"

  if [[ -n "${existing_path}" ]]; then
    if [[ -n "${XHTTP_PATH}" ]]; then
      path="$(normalize_xhttp_path "${XHTTP_PATH}")" || die "XHTTP 路径格式不合法。"
      [[ "${path}" == "${existing_path}" ]] || die "XHTTP 已存在，不能直接更改路径。"
    fi
    path="${existing_path}"
  else
    if [[ -n "${XHTTP_PATH}" ]]; then
      path="$(normalize_xhttp_path "${XHTTP_PATH}")" || die "XHTTP 路径格式不合法。"
    else
      path="/$(openssl rand -hex 16)/"
    fi
  fi

  port="${existing_port}"
  if [[ "${port}" == "0" ]]; then
    port="${XHTTP_PORT}"
  fi
  if [[ "${existing_port}"   != "0" && "${XHTTP_PORT_EXPLICIT}" == "1" && "${XHTTP_PORT}"   != "${existing_port}" ]]; then
    die "XHTTP 已使用端口 ${existing_port}，不能直接改为 ${XHTTP_PORT}；请先迁移节点。"
  fi
  validate_port "${port}" || die "XHTTP 端口不合法：${port}"
  if [[ "${XHTTP_MODE_EXPLICIT}" == "1" ]]; then
    validate_xhttp_mode "${XHTTP_MODE}" || die "XHTTP 上行模式只能是 packet-up、stream-up 或 auto。"
    mode="${XHTTP_MODE}"
  else
    mode="${existing_mode:-${XHTTP_MODE}}"
  fi
  if [[ "${SITE_PROFILE_EXPLICIT}" == "1" ]]; then
    site_profile="${SITE_PROFILE}"
  else
    site_profile="${existing_site_profile:-${SITE_PROFILE}}"
  fi
  node_name="${existing_name:-XHTTP-$(site_brand "${domain}")}"

  node_json="$(prepare_xhttp_vless_encryption "$(jq -n \
    --arg domain "${domain}" \
    --arg uuid "${uuid}" \
    --arg path "${path}" \
    --arg node_name "${node_name}" \
    --argjson port "${port}" \
    --arg mode "${mode}" \
    --arg site_profile "${site_profile}" \
    '{domain:$domain, uuid:$uuid, path:$path, node_name:$node_name, port:$port, mode:$mode, site_profile:$site_profile, site_variant:1}')")"
  set_new_state_node "xhttp" "${node_json}"
}

prepare_reality_node() {
  local existing existing_domain existing_uuid existing_name existing_port existing_private
  local existing_public existing_short existing_site_profile domain uuid node_name port private_key public_key short_id node_json other_domain key_lines site_profile
  existing="$(jq -c '.reality // null' "${NEW_STATE_FILE}")"
  existing_domain="$(jq -r 'if . == null then empty else .domain // empty end' <<<"${existing}")"
  domain="${REALITY_DOMAIN:-${existing_domain}}"
  validate_domain "${domain}" || die "REALITY 域名格式不合法：${domain}"

  other_domain="$(jq -r '.xhttp.domain // empty' "${NEW_STATE_FILE}")"
  [[ -z "${other_domain}" || "${other_domain}"   != "${domain}" ]] || die "XHTTP 与 REALITY 不能使用同一个域名。"
  other_domain="$(jq -r '.xhttp_reality.domain // empty' "${NEW_STATE_FILE}")"
  [[ -z "${other_domain}" || "${other_domain}"   != "${domain}" ]] || die "REALITY 与 XHTTP + REALITY 不能使用同一个域名。"
  other_domain="$(jq -r '.anytls.domain // empty' "${NEW_STATE_FILE}")"
  [[ -z "${other_domain}" || "${other_domain}"   != "${domain}" ]] || die "REALITY 与 AnyTLS 不能使用同一个域名。"

  existing_uuid="$(jq -r 'if . == null then empty else .uuid // empty end' <<<"${existing}")"
  existing_name="$(jq -r 'if . == null then empty else .node_name // empty end' <<<"${existing}")"
  existing_port="$(jq -r 'if . == null then 0 else .port // 0 end' <<<"${existing}")"
  existing_private="$(jq -r 'if . == null then empty else .private_key // empty end' <<<"${existing}")"
  existing_public="$(jq -r 'if . == null then empty else .public_key // empty end' <<<"${existing}")"
  existing_short="$(jq -r 'if . == null then empty else .short_id // empty end' <<<"${existing}")"
  existing_site_profile="$(jq -r 'if . == null then empty else .site_profile // empty end' <<<"${existing}")"

  if [[ -n "${existing_uuid}" ]]; then
    uuid="${existing_uuid}"
    private_key="${existing_private}"
    public_key="${existing_public}"
    short_id="${existing_short}"
  else
    uuid="$(xray uuid)"
    key_lines="$(generate_reality_keys)"
    private_key="$(printf '%s\n' "${key_lines}" | sed -n '1p')"
    public_key="$(printf '%s\n' "${key_lines}" | sed -n '2p')"
    short_id="$(openssl rand -hex 8)"
  fi
  validate_uuid "${uuid}" || die "REALITY UUID 格式不合法。"
  [[ "${private_key}" =~ ^[A-Za-z0-9_-]{43}$ ]] || die "REALITY 私钥格式不合法。"
  [[ "${public_key}" =~ ^[A-Za-z0-9_-]{43}$ ]] || die "REALITY 公钥格式不合法。"
  [[ "${short_id}" =~ ^[0-9A-Fa-f]{2,16}$ ]] \
    || die "REALITY shortId 格式不合法。"
  (( ${#short_id} % 2 == 0 )) || die "REALITY shortId 长度必须是偶数。"

  port="${existing_port}"
  if [[ "${port}" == "0" ]]; then
    port="${REALITY_PORT}"
  fi
  if [[ "${existing_port}"   != "0" && "${REALITY_PORT_EXPLICIT}" == "1" && "${REALITY_PORT}"   != "${existing_port}" ]]; then
    die "REALITY 已使用端口 ${existing_port}，不能直接改为 ${REALITY_PORT}；请先迁移节点。"
  fi
  validate_port "${port}" || die "REALITY 端口不合法：${port}"
  if [[ "${SITE_PROFILE_EXPLICIT}" == "1" ]]; then
    site_profile="${SITE_PROFILE}"
  else
    site_profile="${existing_site_profile:-${SITE_PROFILE}}"
  fi
  node_name="${existing_name:-REALITY-$(site_brand "${domain}")}"

  node_json="$(jq -n \
    --arg domain "${domain}" \
    --arg uuid "${uuid}" \
    --arg node_name "${node_name}" \
    --arg private_key "${private_key}" \
    --arg public_key "${public_key}" \
    --arg short_id "${short_id}" \
    --argjson port "${port}" \
    --arg site_profile "${site_profile}" \
    '{domain:$domain, uuid:$uuid, node_name:$node_name, private_key:$private_key, public_key:$public_key, short_id:$short_id, port:$port, flow:"xtls-rprx-vision", site_profile:$site_profile, site_variant:2}')"
  set_new_state_node "reality" "${node_json}"
}

prepare_xhttp_reality_node() {
  local existing existing_domain existing_uuid existing_path existing_name existing_port existing_mode
  local existing_private existing_public existing_short existing_site_profile domain uuid path node_name port private_key public_key short_id node_json other_domain key_lines mode site_profile
  existing="$(jq -c '.xhttp_reality // null' "${NEW_STATE_FILE}")"
  existing_domain="$(jq -r 'if . == null then empty else .domain // empty end' <<<"${existing}")"
  domain="${XHTTP_REALITY_DOMAIN:-${existing_domain}}"
  validate_domain "${domain}" || die "XHTTP + REALITY 域名格式不合法：${domain}"

  other_domain="$(jq -r '.xhttp.domain // empty' "${NEW_STATE_FILE}")"
  [[ -z "${other_domain}" || "${other_domain}"   != "${domain}" ]] || die "XHTTP + REALITY 与 XHTTP 不能使用同一个域名。"
  other_domain="$(jq -r '.reality.domain // empty' "${NEW_STATE_FILE}")"
  [[ -z "${other_domain}" || "${other_domain}"   != "${domain}" ]] || die "XHTTP + REALITY 与 REALITY 不能使用同一个域名。"
  other_domain="$(jq -r '.anytls.domain // empty' "${NEW_STATE_FILE}")"
  [[ -z "${other_domain}" || "${other_domain}"   != "${domain}" ]] || die "XHTTP + REALITY 与 AnyTLS 不能使用同一个域名。"

  existing_uuid="$(jq -r 'if . == null then empty else .uuid // empty end' <<<"${existing}")"
  existing_path="$(jq -r 'if . == null then empty else .path // empty end' <<<"${existing}")"
  existing_name="$(jq -r 'if . == null then empty else .node_name // empty end' <<<"${existing}")"
  existing_port="$(jq -r 'if . == null then 0 else .port // 0 end' <<<"${existing}")"
  existing_private="$(jq -r 'if . == null then empty else .private_key // empty end' <<<"${existing}")"
  existing_public="$(jq -r 'if . == null then empty else .public_key // empty end' <<<"${existing}")"
  existing_short="$(jq -r 'if . == null then empty else .short_id // empty end' <<<"${existing}")"
  existing_mode="$(jq -r 'if . == null then empty else .mode // empty end' <<<"${existing}")"
  existing_site_profile="$(jq -r 'if . == null then empty else .site_profile // empty end' <<<"${existing}")"

  if [[ -n "${existing_uuid}" ]]; then
    [[ -z "${XHTTP_REALITY_UUID}" || "${XHTTP_REALITY_UUID}" == "${existing_uuid}" ]] \
      || die "XHTTP + REALITY 已存在，不能直接更改 UUID。"
    uuid="${existing_uuid}"
    private_key="${existing_private}"
    public_key="${existing_public}"
    short_id="${existing_short}"
  else
    uuid="${XHTTP_REALITY_UUID:-$(xray uuid)}"
    key_lines="$(generate_reality_keys)"
    private_key="$(printf '%s\n' "${key_lines}" | sed -n '1p')"
    public_key="$(printf '%s\n' "${key_lines}" | sed -n '2p')"
    short_id="$(openssl rand -hex 8)"
  fi
  validate_uuid "${uuid}" || die "XHTTP + REALITY UUID 格式不合法。"
  [[ "${private_key}" =~ ^[A-Za-z0-9_-]{43}$ ]] || die "XHTTP + REALITY 私钥格式不合法。"
  [[ "${public_key}" =~ ^[A-Za-z0-9_-]{43}$ ]] || die "XHTTP + REALITY 公钥格式不合法。"
  [[ "${short_id}" =~ ^[0-9A-Fa-f]{2,16}$ ]] \
    || die "XHTTP + REALITY shortId 格式不合法。"
  (( ${#short_id} % 2 == 0 )) || die "XHTTP + REALITY shortId 长度必须是偶数。"

  if [[ -n "${existing_path}" ]]; then
    if [[ -n "${XHTTP_REALITY_PATH}" ]]; then
      path="$(normalize_xhttp_path "${XHTTP_REALITY_PATH}")" || die "XHTTP + REALITY 路径格式不合法。"
      [[ "${path}" == "${existing_path}" ]] || die "XHTTP + REALITY 已存在，不能直接更改路径。"
    fi
    path="${existing_path}"
  else
    if [[ -n "${XHTTP_REALITY_PATH}" ]]; then
      path="$(normalize_xhttp_path "${XHTTP_REALITY_PATH}")" || die "XHTTP + REALITY 路径格式不合法。"
    else
      path="/$(openssl rand -hex 16)/"
    fi
  fi

  port="${existing_port}"
  if [[ "${port}" == "0" ]]; then
    port="${XHTTP_REALITY_PORT}"
  fi
  if [[ "${existing_port}"   != "0" && "${XHTTP_REALITY_PORT_EXPLICIT}" == "1" && "${XHTTP_REALITY_PORT}"   != "${existing_port}" ]]; then
    die "XHTTP + REALITY 已使用端口 ${existing_port}，不能直接改为 ${XHTTP_REALITY_PORT}；请先迁移节点。"
  fi
  validate_port "${port}" || die "XHTTP + REALITY 端口不合法：${port}"
  if [[ "${XHTTP_REALITY_MODE_EXPLICIT}" == "1" ]]; then
    validate_xhttp_mode "${XHTTP_REALITY_MODE}" || die "XHTTP + REALITY 上行模式只能是 packet-up、stream-up 或 auto。"
    mode="${XHTTP_REALITY_MODE}"
  else
    mode="${existing_mode:-${XHTTP_REALITY_MODE}}"
  fi
  if [[ "${SITE_PROFILE_EXPLICIT}" == "1" ]]; then
    site_profile="${SITE_PROFILE}"
  else
    site_profile="${existing_site_profile:-${SITE_PROFILE}}"
  fi
  node_name="${existing_name:-XHTTP-REALITY-$(site_brand "${domain}")}"

  node_json="$(prepare_xhttp_reality_vless_encryption "$(jq -n \
    --arg domain "${domain}" \
    --arg uuid "${uuid}" \
    --arg path "${path}" \
    --arg node_name "${node_name}" \
    --arg private_key "${private_key}" \
    --arg public_key "${public_key}" \
    --arg short_id "${short_id}" \
    --argjson port "${port}" \
    --arg mode "${mode}" \
    --arg site_profile "${site_profile}" \
    '{domain:$domain, uuid:$uuid, path:$path, node_name:$node_name, port:$port, mode:$mode, private_key:$private_key, public_key:$public_key, short_id:$short_id, site_profile:$site_profile, site_variant:4}')")"
  set_new_state_node "xhttp_reality" "${node_json}"
}

prepare_anytls_node() {
  local existing existing_domain existing_password existing_name existing_port
  local existing_site_profile domain password node_name port node_json other_xhttp other_reality other_xhttp_reality site_profile
  existing="$(jq -c '.anytls // null' "${NEW_STATE_FILE}")"
  existing_domain="$(jq -r 'if . == null then empty else .domain // empty end' <<<"${existing}")"
  domain="${ANYTLS_DOMAIN:-${existing_domain}}"
  validate_domain "${domain}" || die "AnyTLS 域名格式不合法：${domain}"

  other_xhttp="$(jq -r '.xhttp.domain // empty' "${NEW_STATE_FILE}")"
  other_reality="$(jq -r '.reality.domain // empty' "${NEW_STATE_FILE}")"
  other_xhttp_reality="$(jq -r '.xhttp_reality.domain // empty' "${NEW_STATE_FILE}")"
  [[ -z "${other_xhttp}" || "${other_xhttp}"   != "${domain}" ]] || die "AnyTLS 与 XHTTP 不能使用同一个域名。"
  [[ -z "${other_reality}" || "${other_reality}"   != "${domain}" ]] || die "AnyTLS 与 REALITY 不能使用同一个域名。"
  [[ -z "${other_xhttp_reality}" || "${other_xhttp_reality}"   != "${domain}" ]] || die "AnyTLS 与 XHTTP + REALITY 不能使用同一个域名。"

  existing_password="$(jq -r 'if . == null then empty else .password // empty end' <<<"${existing}")"
  existing_name="$(jq -r 'if . == null then empty else .node_name // empty end' <<<"${existing}")"
  existing_port="$(jq -r 'if . == null then 0 else .port // 0 end' <<<"${existing}")"
  existing_site_profile="$(jq -r 'if . == null then empty else .site_profile // empty end' <<<"${existing}")"

  if [[ -n "${existing_password}" ]]; then
    [[ -z "${ANYTLS_PASSWORD}" || "${ANYTLS_PASSWORD}" == "${existing_password}" ]] \
      || die "AnyTLS 已存在，不能直接更改密码。"
    password="${existing_password}"
  else
    password="${ANYTLS_PASSWORD:-$(openssl rand -hex 24)}"
  fi
  [[ "${password}" =~ ^[A-Za-z0-9._~!@#%+=:-]{16,128}$ ]] || die "AnyTLS 密码格式不合法。"

  port="${existing_port}"
  if [[ "${port}" == "0" ]]; then
    port="${ANYTLS_PORT}"
  fi
  if [[ "${existing_port}"   != "0" && "${ANYTLS_PORT_EXPLICIT}" == "1" && "${ANYTLS_PORT}"   != "${existing_port}" ]]; then
    die "AnyTLS 已使用端口 ${existing_port}，不能直接改为 ${ANYTLS_PORT}；请先迁移节点。"
  fi
  validate_port "${port}" || die "AnyTLS 端口不合法：${port}"
  if [[ "${SITE_PROFILE_EXPLICIT}" == "1" ]]; then
    site_profile="${SITE_PROFILE}"
  else
    site_profile="${existing_site_profile:-${SITE_PROFILE}}"
  fi
  node_name="${existing_name:-ANYTLS-$(site_brand "${domain}")}"

  node_json="$(jq -n \
    --arg domain "${domain}" \
    --arg password "${password}" \
    --arg node_name "${node_name}" \
    --argjson port "${port}" \
    --arg site_profile "${site_profile}" \
    '{domain:$domain, password:$password, node_name:$node_name, port:$port, site_profile:$site_profile, site_variant:3}')"
  set_new_state_node "anytls" "${node_json}"
}

prepare_snell_node() {
  local existing existing_host existing_port existing_psk existing_name
  local host port psk node_name node_json
  existing="$(jq -c '.snell // null' "${NEW_STATE_FILE}")"
  existing_host="$(jq -r 'if . == null then empty else .host // empty end' <<<"${existing}")"
  existing_port="$(jq -r 'if . == null then 0 else .port // 0 end' <<<"${existing}")"
  existing_psk="$(jq -r 'if . == null then empty else .psk // empty end' <<<"${existing}")"
  existing_name="$(jq -r 'if . == null then empty else .node_name // empty end' <<<"${existing}")"

  host="${SNELL_HOST:-${existing_host}}"
  validate_snell_host "${host}" || die "Snell 服务器地址格式不合法：${host}"

  if [[ "${existing_port}"   != "0" && "${SNELL_PORT_EXPLICIT}" == "1" && "${SNELL_PORT}"   != "${existing_port}" ]]; then
    die "Snell 已使用端口 ${existing_port}，不能直接改为 ${SNELL_PORT}；请先卸载后重新安装。"
  fi
  port="${SNELL_PORT}"
  if [[ "${existing_port}"   != "0" ]]; then
    port="${existing_port}"
  fi
  validate_port "${port}" || die "Snell 端口不合法：${port}"

  if [[ -n "${existing_psk}" && "${ROTATE_SNELL_PSK}" != "1" ]]; then
    if [[ -n "${SNELL_PSK}" && "${SNELL_PSK}"   != "${existing_psk}" ]]; then
      die "Snell 已存在，不能直接更改 PSK；如需轮换请传入 --rotate-snell-psk。"
    fi
    psk="${existing_psk}"
  else
    psk="${SNELL_PSK:-$(openssl rand -hex 32)}"
  fi
  validate_snell_psk "${psk}" || die "Snell PSK 长度必须为 12-255，且只能包含字母、数字和 ._~!@%+=:-。"

  node_name="${existing_name:-SNELL-${host}}"
  node_json="$(jq -n \
    --arg host "${host}" \
    --arg node_name "${node_name}" \
    --arg psk "${psk}" \
    --argjson port "${port}" \
    '{host:$host, node_name:$node_name, port:$port, psk:$psk, version:5}')"
  set_new_state_node "snell" "${node_json}"
}

prepare_naiveproxy_node() {
  local existing existing_domain existing_username existing_password existing_name existing_port
  local domain username password node_name port node_json other_domain
  existing="$(jq -c '.naiveproxy // null' "${NEW_STATE_FILE}")"
  existing_domain="$(jq -r 'if . == null then empty else .domain // empty end' <<<"${existing}")"
  domain="${NAIVE_DOMAIN:-${existing_domain}}"
  validate_domain "${domain}" || die "NaiveProxy 域名格式不合法：${domain}"

  for other_domain in \
    "$(jq -r '.xhttp.domain // empty' "${NEW_STATE_FILE}")" \
    "$(jq -r '.reality.domain // empty' "${NEW_STATE_FILE}")" \
    "$(jq -r '.xhttp_reality.domain // empty' "${NEW_STATE_FILE}")" \
    "$(jq -r '.anytls.domain // empty' "${NEW_STATE_FILE}")"; do
    [[ -z "${other_domain}" || "${other_domain}"   != "${domain}" ]] \
      || die "NaiveProxy 不能与其它节点使用同一个域名：${domain}"
  done

  existing_username="$(jq -r 'if . == null then empty else .username // empty end' <<<"${existing}")"
  existing_password="$(jq -r 'if . == null then empty else .password // empty end' <<<"${existing}")"
  existing_name="$(jq -r 'if . == null then empty else .node_name // empty end' <<<"${existing}")"
  existing_port="$(jq -r 'if . == null then 0 else .port // 0 end' <<<"${existing}")"

  if [[ -n "${existing_username}" ]]; then
    [[ -z "${NAIVE_USERNAME}" || "${NAIVE_USERNAME}" == "${existing_username}" ]] \
      || die "NaiveProxy 已存在，不能直接更改用户名。"
    username="${existing_username}"
  else
    username="${NAIVE_USERNAME:-proxy-$(openssl rand -hex 4)}"
  fi
  validate_naive_username "${username}" || die "NaiveProxy 用户名格式不合法。"

  if [[ -n "${existing_password}" && "${ROTATE_NAIVE_PASSWORD}" != "1" ]]; then
    if [[ -n "${NAIVE_PASSWORD}" && "${NAIVE_PASSWORD}"   != "${existing_password}" ]]; then
      die "NaiveProxy 已存在，不能直接更改密码；如需轮换请传入 --rotate-naive-password。"
    fi
    password="${existing_password}"
  else
    password="${NAIVE_PASSWORD:-$(openssl rand -hex 16)}"
  fi
  validate_naive_password "${password}" \
    || die "NaiveProxy 密码长度必须为 12-128，且只能包含字母、数字和._~!@%+=:-。"

  if [[ "${existing_port}"   != "0" && "${NAIVE_PORT_EXPLICIT}" == "1" && "${NAIVE_PORT}"   != "${existing_port}" ]]; then
    die "NaiveProxy 已使用端口 ${existing_port}，不能直接改为 ${NAIVE_PORT}；请先迁移节点。"
  fi
  port="${existing_port}"
  if [[ "${port}" == "0" ]]; then
    port="${NAIVE_PORT}"
  fi
  validate_port "${port}" || die "NaiveProxy 后端端口不合法：${port}"
  node_name="${existing_name:-NAIVE-$(site_brand "${domain}")}"

  node_json="$(jq -n \
    --arg domain "${domain}" \
    --arg username "${username}" \
    --arg password "${password}" \
    --arg node_name "${node_name}" \
    --argjson port "${port}" \
    '{domain:$domain, username:$username, password:$password, node_name:$node_name, port:$port, site_profile:"advisory", site_variant:5}')"
  set_new_state_node "naiveproxy" "${node_json}"
}

render_naive_server_json() {
  local node username password port
  node="$(jq -c '.naiveproxy // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  username="$(jq -r '.username' <<<"${node}")"
  password="$(jq -r '.password' <<<"${node}")"
  port="$(jq -r '.port' <<<"${node}")"
  jq -n \
    --arg username "${username}" \
    --arg password "${password}" \
    --argjson port "${port}" \
    '{
      listen: "127.0.0.1:\($port)",
      proxy: "https://\($username):\($password)@127.0.0.1:443"
    }' >"${NAIVE_CONFIG}"
  chmod 0600 "${NAIVE_CONFIG}"
  info "已写入 NaiveProxy 服务端配置 ${NAIVE_CONFIG}"
}

render_caddy_naivefile() {
  local node domain username password port
  node="$(jq -c '.naiveproxy // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  username="$(jq -r '.username' <<<"${node}")"
  password="$(jq -r '.password' <<<"${node}")"
  port="$(jq -r '.port' <<<"${node}")"
  tmp="$(mktemp "${CADDY_CONFIG_DIR}/.Caddyfile.XXXXXX")"
  cat >"${tmp}" <<CADDY_NAIVE
{
  order forward_proxy before file_server
  log {
    exclude http.log.error
  }
}

:443, ${domain} {
  tls /etc/letsencrypt/live/${domain}/fullchain.pem /etc/letsencrypt/live/${domain}/privkey.pem
  encode
  forward_proxy {
    basic_auth ${username} ${password}
    hide_ip
    hide_via
    probe_resistance
    upstream https://127.0.0.1:${port}
  }
  file_server {
    root ${WEB_ROOT}/${domain}
  }
}
CADDY_NAIVE
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${CADDY_CONFIG}"
  info "已写入 Caddy NaiveProxy 配置 ${CADDY_CONFIG}"
}

write_naive_service() {
  local tmp
  tmp="$(mktemp "/etc/systemd/system/.${NAIVE_SERVICE_NAME}.XXXXXX")"
  cat >"${tmp}" <<NAIVE_SERVICE
[Unit]
Description=NaiveProxy server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${NAIVE_USER}
Group=${NAIVE_USER}
ExecStart=${NAIVE_BIN} ${NAIVE_CONFIG}
Restart=on-failure
RestartSec=2s
NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=true
UMask=0077

[Install]
WantedBy=multi-user.target
NAIVE_SERVICE
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${NAIVE_SERVICE_FILE}"
}

write_caddy_service() {
  local tmp
  tmp="$(mktemp "/etc/systemd/system/.${CADDY_SERVICE_NAME}.XXXXXX")"
  cat >"${tmp}" <<CADDY_SERVICE
[Unit]
Description=Caddy NaiveProxy frontend
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
Group=root
ExecStart=${CADDY_BIN} run --config ${CADDY_CONFIG} --adapter caddyfile
Restart=on-failure
RestartSec=2s
NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/var/lib/caddy-naive /var/log/caddy-naive
UMask=0077

[Install]
WantedBy=multi-user.target
CADDY_SERVICE
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${CADDY_SERVICE_FILE}"
}

render_naive_yaml() {
  local node domain username password node_name node_name_yaml
  node="$(jq -c '.naiveproxy // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  username="$(jq -r '.username' <<<"${node}")"
  password="$(jq -r '.password' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  node_name_yaml="$(jq -Rn --arg value "${node_name}" '$value')"
  cat <<NAIVE_YAML
  - name: ${node_name_yaml}
    type: naive
    server: ${domain}
    port: 443
    username: ${username}
    password: ${password}
    udp-over-tcp: true
    skip-cert-verify: false
NAIVE_YAML
}

write_naive_client() {
  local node domain file tmp
  node="$(jq -c '.naiveproxy // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  file="${CLIENT_DIR}/naive-${domain}.yaml"
  tmp="$(mktemp "${CLIENT_DIR}/.naive.XXXXXX")"
  {
    printf 'proxies:\n'
    render_naive_yaml
  } >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${file}"
}

render_xhttp_nginx() {
  local node domain path port file symlink listen_line fallback_listen_line http2_line
  node="$(jq -c '.xhttp // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  path="$(jq -r '.path' <<<"${node}")"
  port="$(jq -r '.port' <<<"${node}")"
  validate_domain "${domain}" || die "XHTTP 状态中的域名不合法。"
  file="${NGINX_SITES_AVAILABLE}/proxy-stack-xhttp-${domain}.conf"
  symlink="${NGINX_SITES_ENABLED}/proxy-stack-xhttp-${domain}.conf"

  listen_line="listen 127.0.0.1:${NGINX_HTTPS_PORT} ssl proxy_protocol;"
  fallback_listen_line="listen 127.0.0.1:${NGINX_HTTPS_FALLBACK_PORT} ssl;"
  http2_line="http2 on;"
  if ! dpkg --compare-versions "${NGINX_VER}" ge "1.25.1"; then
    listen_line="listen 127.0.0.1:${NGINX_HTTPS_PORT} ssl http2 proxy_protocol;"
    fallback_listen_line="listen 127.0.0.1:${NGINX_HTTPS_FALLBACK_PORT} ssl http2;"
    http2_line=""
  fi

  local tmp
  tmp="$(mktemp "${NGINX_SITES_AVAILABLE}/.proxy-stack-xhttp.XXXXXX")"
  cat >"${tmp}" <<NGINX_XHTTP
server {
    listen 80;
    listen [::]:80;
    server_name ${domain};
    server_tokens off;

    location ^~ /.well-known/acme-challenge/ {
        root ${ACME_ROOT};
        default_type text/plain;
    }

    location / {
        return 301 https://\$host\$request_uri;
    }
}

server {
    ${listen_line}
    ${fallback_listen_line}
    ${http2_line}
    server_name ${domain};
    server_tokens off;

    set_real_ip_from 127.0.0.1;
    set_real_ip_from ::1;
    real_ip_header proxy_protocol;
    real_ip_recursive on;

    ssl_certificate /etc/letsencrypt/live/${domain}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${domain}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_timeout 1d;
    ssl_session_tickets off;

    root ${WEB_ROOT}/${domain};
    index index.html;
    autoindex off;

    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    add_header Content-Security-Policy "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; script-src 'none'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'" always;
    add_header Permissions-Policy "geolocation=(), microphone=(), camera=()" always;

    error_page 404 /404.html;

    location ^~ ${path} {
        access_log off;
        client_max_body_size 0;
        proxy_pass http://127.0.0.1:${port};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Proxy-Stack-Client-IP \$remote_addr;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Connection "";
        proxy_request_buffering off;
        proxy_buffering off;
        proxy_read_timeout 1h;
        proxy_send_timeout 1h;
        proxy_socket_keepalive on;
        proxy_intercept_errors off;
    }

    location ~* \.(?:css|js|svg|ico|png|jpg|jpeg|webp|woff2)$ {
        try_files \$uri =404;
        expires 7d;
    }

    location / {
        try_files \$uri \$uri/ =404;
    }

    location = /404.html {
        internal;
    }
}
NGINX_XHTTP
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${file}"
  ln -sfn "${file}" "${symlink}"
  info "已写入 XHTTP Nginx 配置 ${file}"
}

render_reality_nginx() {
  local node domain file symlink listen_line fallback_listen_line http2_line
  node="$(jq -c '.reality // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  validate_domain "${domain}" || die "REALITY 状态中的域名不合法。"
  file="${NGINX_SITES_AVAILABLE}/proxy-stack-reality-${domain}.conf"
  symlink="${NGINX_SITES_ENABLED}/proxy-stack-reality-${domain}.conf"

  listen_line="listen 127.0.0.1:${NGINX_HTTPS_PORT} ssl proxy_protocol;"
  fallback_listen_line="listen 127.0.0.1:${NGINX_HTTPS_FALLBACK_PORT} ssl;"
  http2_line="http2 on;"
  if ! dpkg --compare-versions "${NGINX_VER}" ge "1.25.1"; then
    listen_line="listen 127.0.0.1:${NGINX_HTTPS_PORT} ssl http2 proxy_protocol;"
    fallback_listen_line="listen 127.0.0.1:${NGINX_HTTPS_FALLBACK_PORT} ssl http2;"
    http2_line=""
  fi

  local tmp
  tmp="$(mktemp "${NGINX_SITES_AVAILABLE}/.proxy-stack-reality.XXXXXX")"
  cat >"${tmp}" <<NGINX_REALITY
server {
    listen 80;
    listen [::]:80;
    server_name ${domain};
    server_tokens off;

    location ^~ /.well-known/acme-challenge/ {
        root ${ACME_ROOT};
        default_type text/plain;
    }

    location / {
        return 301 https://\$host\$request_uri;
    }
}

server {
    ${listen_line}
    ${fallback_listen_line}
    ${http2_line}
    server_name ${domain};
    server_tokens off;

    set_real_ip_from 127.0.0.1;
    set_real_ip_from ::1;
    real_ip_header proxy_protocol;
    real_ip_recursive on;

    ssl_certificate /etc/letsencrypt/live/${domain}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${domain}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_timeout 1d;
    ssl_session_tickets off;

    root ${WEB_ROOT}/${domain};
    index index.html;
    autoindex off;

    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    add_header Content-Security-Policy "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; script-src 'none'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'" always;
    add_header Permissions-Policy "geolocation=(), microphone=(), camera=()" always;

    error_page 404 /404.html;

    location ~* \.(?:css|js|svg|ico|png|jpg|jpeg|webp|woff2)$ {
        try_files \$uri =404;
        expires 7d;
    }

    location / {
        try_files \$uri \$uri/ =404;
    }

    location = /404.html {
        internal;
    }
}
NGINX_REALITY
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${file}"
  ln -sfn "${file}" "${symlink}"
  info "已写入 REALITY Nginx 配置 ${file}"
}

render_xhttp_reality_nginx() {
  local node domain file symlink fallback_listen_line http2_line tmp
  node="$(jq -c '.xhttp_reality // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  validate_domain "${domain}" || die "XHTTP + REALITY 状态中的域名不合法。"
  file="${NGINX_SITES_AVAILABLE}/proxy-stack-xhttp-reality-${domain}.conf"
  symlink="${NGINX_SITES_ENABLED}/proxy-stack-xhttp-reality-${domain}.conf"

  fallback_listen_line="listen 127.0.0.1:${NGINX_HTTPS_FALLBACK_PORT} ssl;"
  http2_line="http2 on;"
  if ! dpkg --compare-versions "${NGINX_VER}" ge "1.25.1"; then
    fallback_listen_line="listen 127.0.0.1:${NGINX_HTTPS_FALLBACK_PORT} ssl http2;"
    http2_line=""
  fi

  tmp="$(mktemp "${NGINX_SITES_AVAILABLE}/.proxy-stack-xhttp-reality.XXXXXX")"
  cat >"${tmp}" <<NGINX_XHTTP_REALITY
server {
    listen 80;
    listen [::]:80;
    server_name ${domain};
    server_tokens off;

    location ^~ /.well-known/acme-challenge/ {
        root ${ACME_ROOT};
        default_type text/plain;
    }

    location / {
        return 301 https://\$host\$request_uri;
    }
}

server {
    ${fallback_listen_line}
    ${http2_line}
    server_name ${domain};
    server_tokens off;

    ssl_certificate /etc/letsencrypt/live/${domain}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${domain}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_timeout 1d;
    ssl_session_tickets off;

    root ${WEB_ROOT}/${domain};
    index index.html;
    autoindex off;

    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    add_header Content-Security-Policy "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; script-src 'none'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'" always;
    add_header Permissions-Policy "geolocation=(), microphone=(), camera=()" always;

    error_page 404 /404.html;

    location ~* \.(?:css|js|svg|ico|png|jpg|jpeg|webp|woff2)$ {
        try_files \$uri =404;
        expires 7d;
    }

    location / {
        try_files \$uri \$uri/ =404;
    }

    location = /404.html {
        internal;
    }
}
NGINX_XHTTP_REALITY
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${file}"
  ln -sfn "${file}" "${symlink}"
  info "已写入 XHTTP + REALITY 回落站点配置 ${file}"
}

copy_anytls_certificates() {
  local domain="$1"
  local fullchain="/etc/letsencrypt/live/${domain}/fullchain.pem"
  local privkey="/etc/letsencrypt/live/${domain}/privkey.pem"
  [[ -s "${fullchain}" && -s "${privkey}" ]] || die "AnyTLS 证书文件不完整：${domain}"
  ensure_sing_box_cert_dir
  install -m 0640 -o root -g "${SING_BOX_USER}" "${fullchain}" "${SING_BOX_CERT_FILE}"
  install -m 0640 -o root -g "${SING_BOX_USER}" "${privkey}" "${SING_BOX_KEY_FILE}"
}

render_anytls_http_site() {
  local node domain file symlink tmp
  node="$(jq -c '.anytls // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  validate_domain "${domain}" || die "AnyTLS 状态中的域名不合法。"
  file="${NGINX_SITES_AVAILABLE}/proxy-stack-anytls-${domain}.conf"
  symlink="${NGINX_SITES_ENABLED}/proxy-stack-anytls-${domain}.conf"

  tmp="$(mktemp "${NGINX_SITES_AVAILABLE}/.proxy-stack-anytls.XXXXXX")"
  cat >"${tmp}" <<NGINX_ANYTLS_HTTP
server {
    listen 80;
    listen [::]:80;
    server_name ${domain};
    server_tokens off;

    root ${WEB_ROOT}/${domain};
    index index.html;
    autoindex off;

    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header Content-Security-Policy "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; script-src 'none'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'" always;
    add_header Permissions-Policy "geolocation=(), microphone=(), camera=()" always;

    error_page 404 /404.html;

    location ^~ /.well-known/acme-challenge/ {
        root ${ACME_ROOT};
        default_type text/plain;
    }

    location ~* \.(?:css|js|svg|ico|png|jpg|jpeg|webp|woff2)$ {
        try_files \$uri =404;
        expires 7d;
    }

    location / {
        try_files \$uri \$uri/ =404;
    }

    location = /404.html {
        internal;
    }
}
NGINX_ANYTLS_HTTP
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${file}"
  ln -sfn "${file}" "${symlink}"
  info "已写入 AnyTLS HTTP 站点 ${file}"
}

render_default_https_site() {
  local domain file symlink tmp listen_line fallback_listen_line http2_line
  domain="$(jq -r '
    if .xhttp != null then .xhttp.domain
    elif .reality != null then .reality.domain
    elif .xhttp_reality != null then .xhttp_reality.domain
    elif .anytls != null then .anytls.domain
    else empty end
  ' "${NEW_STATE_FILE}")"
  [[ -n "${domain}" ]] || return 0
  validate_domain "${domain}" || die "默认 HTTPS 站点域名不合法：${domain}"

  file="${NGINX_SITES_AVAILABLE}/proxy-stack-default.conf"
  symlink="${NGINX_SITES_ENABLED}/proxy-stack-default.conf"
  listen_line="listen 127.0.0.1:${NGINX_HTTPS_PORT} ssl default_server proxy_protocol;"
  fallback_listen_line=""
  if install_uses_https_fallback; then
    fallback_listen_line="listen 127.0.0.1:${NGINX_HTTPS_FALLBACK_PORT} ssl default_server;"
  fi
  http2_line="http2 on;"
  if ! dpkg --compare-versions "${NGINX_VER}" ge "1.25.1"; then
    listen_line="listen 127.0.0.1:${NGINX_HTTPS_PORT} ssl default_server http2 proxy_protocol;"
    if [[ -n "${fallback_listen_line}" ]]; then
      fallback_listen_line="listen 127.0.0.1:${NGINX_HTTPS_FALLBACK_PORT} ssl default_server http2;"
    fi
    http2_line=""
  fi

  tmp="$(mktemp "${NGINX_SITES_AVAILABLE}/.proxy-stack-default.XXXXXX")"
  cat >"${tmp}" <<NGINX_DEFAULT
server {
    ${listen_line}
    ${fallback_listen_line}
    ${http2_line}
    server_name _;
    server_tokens off;

    set_real_ip_from 127.0.0.1;
    set_real_ip_from ::1;
    real_ip_header proxy_protocol;
    real_ip_recursive on;

    ssl_certificate /etc/letsencrypt/live/${domain}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${domain}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_timeout 1d;
    ssl_session_tickets off;

    root ${WEB_ROOT}/${domain};
    index index.html;
    autoindex off;

    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header Content-Security-Policy "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; script-src 'none'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'" always;
    add_header Permissions-Policy "geolocation=(), microphone=(), camera=()" always;

    error_page 404 /404.html;
    location / {
        try_files \$uri \$uri/ =404;
    }
    location = /404.html {
        internal;
    }
}
NGINX_DEFAULT
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${file}"
  ln -sfn "${file}" "${symlink}"
  info "已写入默认 HTTPS 伪装站 ${file}"
}

build_anytls_config_json() {
  local domain="$1"
  local password="$2"
  local port="$3"
  local cert="$4"
  local key="$5"
  jq -n \
    --arg domain "${domain}" \
    --arg password "${password}" \
    --argjson port "${port}" \
    --arg cert "${cert}" \
    --arg key "${key}" \
    '{
      log: {level: "warn", timestamp: true},
      inbounds: [{
        type: "anytls",
        tag: "anytls-in",
        listen: "127.0.0.1",
        listen_port: $port,
        users: [{name: "anytls", password: $password}],
        tls: {
          enabled: true,
          server_name: $domain,
          certificate_path: $cert,
          key_path: $key,
          alpn: ["h2", "http/1.1"]
        }
      }],
      outbounds: [{type: "direct", tag: "direct"}],
      route: {final: "direct"}
    }'
}

render_anytls_config() {
  local node domain password port tmp
  node="$(jq -c '.anytls // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  password="$(jq -r '.password' <<<"${node}")"
  port="$(jq -r '.port' <<<"${node}")"
  validate_domain "${domain}" || die "AnyTLS 状态中的域名不合法。"
  validate_port "${port}" || die "AnyTLS 状态中的端口不合法。"

  install -d -m 0750 -o root -g "${SING_BOX_USER}" "${SING_BOX_CONFIG_DIR}"
  tmp="$(mktemp "${SING_BOX_CONFIG_DIR}/.anytls.XXXXXX")"
  build_anytls_config_json "${domain}" "${password}" "${port}" \
    "${SING_BOX_CERT_FILE}" "${SING_BOX_KEY_FILE}" >"${tmp}"
  install -m 0640 -o root -g "${SING_BOX_USER}" "${tmp}" "${SING_BOX_CONFIG}"
  rm -f "${tmp}"
}

write_sing_box_service() {
  local service_dir tmp
  service_dir="${SING_BOX_SERVICE_FILE%/*}"
  install -d -m 0755 "${service_dir}"
  tmp="$(mktemp "${service_dir}/.sing-box-anytls.XXXXXX")"
  cat >"${tmp}" <<SING_BOX_SERVICE
[Unit]
Description=sing-box AnyTLS proxy for the Nginx proxy stack
After=network-online.target nss-lookup.target
Wants=network-online.target
StartLimitIntervalSec=60
StartLimitBurst=5

[Service]
Type=simple
User=${SING_BOX_USER}
Group=${SING_BOX_USER}
ExecStart=${SING_BOX_BIN} run -c ${SING_BOX_CONFIG}
Restart=on-failure
RestartSec=2s
RestartPreventExitStatus=23
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
PrivateDevices=true
ProtectClock=true
ProtectHostname=true
ProtectKernelLogs=true
ProtectKernelModules=true
ProtectKernelTunables=true
ProtectControlGroups=true
RestrictSUIDSGID=true
RemoveIPC=true
LockPersonality=true
CapabilityBoundingSet=
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK
UMask=0077
LimitNPROC=10000
LimitNOFILE=1000000

[Install]
WantedBy=multi-user.target
SING_BOX_SERVICE
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${SING_BOX_SERVICE_FILE}"
}

# 客户端配置渲染函数只输出到 stdout，部署写文件与导出打印共用同一份实现。
render_anytls_yaml() {
  local node domain password node_name node_name_yaml password_yaml
  node="$(jq -c '.anytls // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  password="$(jq -r '.password' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  node_name_yaml="$(jq -Rn --arg v "${node_name}" '$v')"
  password_yaml="$(jq -Rn --arg v "${password}" '$v')"
  cat <<CLIENT_ANYTLS
  - name: ${node_name_yaml}
    type: anytls
    server: ${domain}
    port: 443
    password: ${password_yaml}
    udp: true
    client-fingerprint: chrome
    sni: ${domain}
    alpn:
      - h2
      - http/1.1
    idle-session-check-interval: 30
    idle-session-timeout: 30
    min-idle-session: 0
    skip-cert-verify: false
CLIENT_ANYTLS
}

render_anytls_uri() {
  local node domain password node_name password_encoded node_name_encoded uri
  node="$(jq -c '.anytls // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  password="$(jq -r '.password' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  password_encoded="$(printf '%s' "${password}" | jq -sRr @uri)"
  node_name_encoded="$(printf '%s' "${node_name}" | jq -sRr @uri)"
  uri="anytls://${password_encoded}@${domain}:443?security=tls&sni=${domain}&fp=chrome#${node_name_encoded}"
  printf '%s\n' "${uri}"
}

write_anytls_client() {
  local node domain file uri_file tmp
  node="$(jq -c '.anytls // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  file="${CLIENT_DIR}/anytls-${domain}.yaml"
  uri_file="${CLIENT_DIR}/anytls-${domain}.uri"
  tmp="$(mktemp "${CLIENT_DIR}/.anytls.XXXXXX")"
  {
    printf 'proxies:\n'
    render_anytls_yaml
  } >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${file}"
  tmp="$(mktemp "${CLIENT_DIR}/.anytls-uri.XXXXXX")"
  render_anytls_uri >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${uri_file}"
}

render_snell_config() {
  local node port psk
  node="$(jq -c '.snell // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  port="$(jq -r '.port' <<<"${node}")"
  psk="$(jq -r '.psk' <<<"${node}")"
  validate_port "${port}" || die "Snell 状态中的端口不合法：${port}"
  validate_snell_psk "${psk}" || die "Snell 状态中的 PSK 格式不合法。"
  cat <<SNELL_CONFIG
[snell-server]
listen = 0.0.0.0:${port}
ipv6 = true
psk = ${psk}
SNELL_CONFIG
}

render_snell_surge_line() {
  local node host port node_name psk version
  node="$(jq -c '.snell // empty' "${NEW_STATE_FILE}" 2>/dev/null || true)"
  if [[ -z "${node}" && -f "${STATE_FILE}" && "${STATE_FILE}"   != "${NEW_STATE_FILE}" ]]; then
    node="$(jq -c '.snell // empty' "${STATE_FILE}" 2>/dev/null || true)"
  fi
  [[ -n "${node}" ]] || return 0
  host="$(jq -r '.host // empty' <<<"${node}")"
  port="$(jq -r '.port' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  psk="$(jq -r '.psk' <<<"${node}")"
  version="$(jq -r '.version // 5' <<<"${node}")"
  validate_snell_host "${host}" || die "Snell 状态中的服务器地址不合法：${host}"
  validate_port "${port}" || die "Snell 状态中的端口不合法：${port}"
  validate_snell_psk "${psk}" || die "Snell 状态中的 PSK 格式不合法。"
  printf '%s = snell, %s, %s, psk=%s, version=%s\n' \
    "${node_name}" "${host}" "${port}" "${psk}" "${version}"
}

render_snell_yaml() {
  local node host port psk version node_name node_name_yaml psk_yaml
  node="$(jq -c '.snell // empty' "${NEW_STATE_FILE}" 2>/dev/null || true)"
  if [[ -z "${node}" && -f "${STATE_FILE}" && "${STATE_FILE}"   != "${NEW_STATE_FILE}" ]]; then
    node="$(jq -c '.snell // empty' "${STATE_FILE}" 2>/dev/null || true)"
  fi
  [[ -n "${node}" ]] || return 0
  host="$(jq -r '.host // empty' <<<"${node}")"
  port="$(jq -r '.port' <<<"${node}")"
  psk="$(jq -r '.psk' <<<"${node}")"
  version="$(jq -r '.version // 5' <<<"${node}")"
  node_name="$(jq -r '.node_name // empty' <<<"${node}")"
  validate_snell_host "${host}" || die "Snell 状态中的服务器地址不合法：${host}"
  validate_port "${port}" || die "Snell 状态中的端口不合法：${port}"
  validate_snell_psk "${psk}" || die "Snell 状态中的 PSK 格式不合法。"
  [[ "${version}" == "5" ]] || die "Snell 状态中的协议版本不合法：${version}"
  node_name="${node_name:-SNELL-${host}}"
  node_name_yaml="$(jq -Rn --arg v "${node_name}" '$v')"
  psk_yaml="$(jq -Rn --arg v "${psk}" '$v')"
  cat <<CLIENT_SNELL
  - name: ${node_name_yaml}
    type: snell
    server: ${host}
    port: ${port}
    psk: ${psk_yaml}
    version: ${version}
    udp: true
CLIENT_SNELL
}

render_naiveproxy_yaml() {
  local node domain username password node_name node_name_yaml
  node="$(jq -c '.naiveproxy // empty' "${NEW_STATE_FILE}" 2>/dev/null || true)"
  if [[ -z "${node}" && -f "${STATE_FILE}" && "${STATE_FILE}" != "${NEW_STATE_FILE}" ]]; then
    node="$(jq -c '.naiveproxy // empty' "${STATE_FILE}" 2>/dev/null || true)"
  fi
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  username="$(jq -r '.username' <<<"${node}")"
  password="$(jq -r '.password' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  node_name_yaml="$(jq -Rn --arg v "${node_name}" '$v')"
  cat <<CLIENT_NAIVE
  - name: ${node_name_yaml}
    type: naive
    server: ${domain}
    port: 443
    username: ${username}
    password: ${password}
    udp-over-tcp: true
    skip-cert-verify: false
CLIENT_NAIVE
}

render_naiveproxy_uri() {
  local node domain username password node_name username_encoded password_encoded node_name_encoded
  node="$(jq -c '.naiveproxy // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  username="$(jq -r '.username' <<<"${node}")"
  password="$(jq -r '.password' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  username_encoded="$(printf '%s' "${username}" | jq -sRr @uri)"
  password_encoded="$(printf '%s' "${password}" | jq -sRr @uri)"
  node_name_encoded="$(printf '%s' "${node_name}" | jq -sRr @uri)"
  printf 'naive://%s:%s@%s:443#%s\n' "${username_encoded}" "${password_encoded}" "${domain}" "${node_name_encoded}"
}

render_naiveproxy_surge_line() {
  local node domain username password node_name
  node="$(jq -c '.naiveproxy // empty' "${NEW_STATE_FILE}" 2>/dev/null || true)"
  if [[ -z "${node}" && -f "${STATE_FILE}" && "${STATE_FILE}" != "${NEW_STATE_FILE}" ]]; then
    node="$(jq -c '.naiveproxy // empty' "${STATE_FILE}" 2>/dev/null || true)"
  fi
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  username="$(jq -r '.username' <<<"${node}")"
  password="$(jq -r '.password' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  printf '%s = naive, %s, 443, username=%s, password=%s, tls=true, sni=%s\n' \
    "${node_name}" "${domain}" "${username}" "${password}" "${domain}"
}

write_naiveproxy_config() {
  local node domain username password port file tmp
  node="$(jq -c '.naiveproxy // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  username="$(jq -r '.username' <<<"${node}")"
  password="$(jq -r '.password' <<<"${node}")"
  port="$(jq -r '.port' <<<"${node}")"
  validate_domain "${domain}" || die "NaiveProxy 状态中的域名不合法。"
  validate_port "${port}" || die "NaiveProxy 状态中的端口不合法。"
  validate_naive_username "${username}" || die "NaiveProxy 状态中的用户名不合法。"
  validate_naive_password "${password}" || die "NaiveProxy 状态中的密码不合法。"
  file="${CLIENT_DIR}/naive-${domain}.yaml"
  tmp="$(mktemp "${CLIENT_DIR}/.naive.XXXXXX")"
  {
    printf 'proxies:\n'
    render_naiveproxy_yaml
  } >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${file}"
  tmp="$(mktemp "${CLIENT_DIR}/.naive-uri.XXXXXX")"
  render_naiveproxy_uri >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${file%.yaml}.uri"
}

write_snell_config() {
  local tmp
  tmp="$(mktemp "${SNELL_CONFIG_DIR}/.snell-server.XXXXXX")"
  render_snell_config >"${tmp}"
  chown "root:${SNELL_USER}" "${tmp}"
  chmod 0640 "${tmp}"
  mv -f "${tmp}" "${SNELL_CONFIG}"
}

write_snell_service() {
  local service_dir tmp
  service_dir="${SNELL_SERVICE_FILE%/*}"
  install -d -m 0755 "${service_dir}"
  tmp="$(mktemp "${service_dir}/.snell-server.XXXXXX")"
  cat >"${tmp}" <<SNELL_SERVICE
[Unit]
Description=Snell v5 proxy server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${SNELL_USER}
Group=${SNELL_USER}
ExecStart=${SNELL_BIN} -c ${SNELL_CONFIG}
Restart=on-failure
RestartSec=2
LimitNOFILE=65536
NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
SNELL_SERVICE
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${SNELL_SERVICE_FILE}"
}

write_snell_client() {
  local node host file tmp
  node="$(jq -c '.snell // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  host="$(jq -r '.host' <<<"${node}")"
  validate_snell_host "${host}" || die "Snell 状态中的服务器地址不合法：${host}"
  file="${CLIENT_DIR}/snell-${host}.surge"
  tmp="$(mktemp "${CLIENT_DIR}/.snell-client.XXXXXX")"
  {
    printf '[Proxy]\n'
    render_snell_surge_line
  } >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${file}"
}

xhttp_extra_json() {
  jq -cn \
    --argjson max_connections "${XHTTP_MAX_CONNECTIONS}" \
    --arg h_max_reusable_secs "${XHTTP_H_MAX_REUSABLE_SECS}" \
    --arg h_max_request_times "${XHTTP_H_MAX_REQUEST_TIMES}" \
    --argjson h_keep_alive_period "${XHTTP_H_KEEP_ALIVE_PERIOD}" \
    '{xmux:{maxConnections:$max_connections,hMaxReusableSecs:$h_max_reusable_secs,hMaxRequestTimes:$h_max_request_times,hKeepAlivePeriod:$h_keep_alive_period}}'
}

render_xhttp_yaml() {
  local node domain uuid path node_name node_name_yaml vless_encryption encryption_yaml mode
  node="$(jq -c '.xhttp // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  uuid="$(jq -r '.uuid' <<<"${node}")"
  path="$(jq -r '.path' <<<"${node}")"
  mode="$(jq -r '.mode // "packet-up"' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  node_name_yaml="$(jq -Rn --arg v "${node_name}" '$v')"
  vless_encryption="$(jq -r '.encryption // empty' <<<"${node}")"
  encryption_yaml=""
  if [[ -n "${vless_encryption}" ]]; then
    encryption_yaml="encryption: ${vless_encryption}"
  fi
  cat <<CLIENT_XHTTP
  - name: ${node_name_yaml}
    type: vless
    server: ${domain}
    port: 443
    uuid: ${uuid}
    ${encryption_yaml}
    udp: true
    tls: true
    servername: ${domain}
    network: xhttp
    client-fingerprint: chrome
    alpn:
      - h2
    xhttp-opts:
      host: ${domain}
      path: ${path}
      mode: ${mode}
      reuse-settings:
        max-connections: "${XHTTP_MAX_CONNECTIONS}"
        h-max-reusable-secs: "${XHTTP_H_MAX_REUSABLE_SECS}"
        h-max-request-times: "${XHTTP_H_MAX_REQUEST_TIMES}"
        h-keep-alive-period: ${XHTTP_H_KEEP_ALIVE_PERIOD}
CLIENT_XHTTP
}

render_xhttp_uri() {
  local node domain uuid path node_name node_name_encoded path_encoded uri mode
  local vless_encryption encryption_encoded xhttp_extra extra_encoded
  node="$(jq -c '.xhttp // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  uuid="$(jq -r '.uuid' <<<"${node}")"
  path="$(jq -r '.path' <<<"${node}")"
  mode="$(jq -r '.mode // "packet-up"' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  vless_encryption="$(jq -r '.encryption // empty' <<<"${node}")"
  node_name_encoded="$(printf '%s' "${node_name}" | jq -sRr @uri)"
  path_encoded="$(printf '%s' "${path}" | jq -sRr @uri)"
  encryption_encoded="$(printf '%s' "${vless_encryption:-none}" | jq -sRr @uri)"
  xhttp_extra="$(xhttp_extra_json)"
  extra_encoded="$(printf '%s' "${xhttp_extra}" | jq -sRr @uri)"
  uri="vless://${uuid}@${domain}:443?encryption=${encryption_encoded}&security=tls&sni=${domain}&fp=chrome&type=xhttp&host=${domain}&path=${path_encoded}&mode=${mode}&alpn=h2&extra=${extra_encoded}#${node_name_encoded}"
  printf '%s\n' "${uri}"
}

write_xhttp_client() {
  local node domain file uri_file tmp
  node="$(jq -c '.xhttp // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  file="${CLIENT_DIR}/xhttp-${domain}.yaml"
  uri_file="${CLIENT_DIR}/xhttp-${domain}.uri"
  tmp="$(mktemp "${CLIENT_DIR}/.xhttp.XXXXXX")"
  {
    printf 'proxies:\n'
    render_xhttp_yaml
  } >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${file}"
  tmp="$(mktemp "${CLIENT_DIR}/.xhttp-uri.XXXXXX")"
  render_xhttp_uri >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${uri_file}"
}

render_xhttp_reality_yaml() {
  local node domain uuid path node_name public_key short_id node_name_yaml mode
  local vless_encryption encryption_yaml
  node="$(jq -c '.xhttp_reality // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  uuid="$(jq -r '.uuid' <<<"${node}")"
  path="$(jq -r '.path' <<<"${node}")"
  mode="$(jq -r '.mode // "packet-up"' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  public_key="$(jq -r '.public_key' <<<"${node}")"
  short_id="$(jq -r '.short_id' <<<"${node}")"
  node_name_yaml="$(jq -Rn --arg v "${node_name}" '$v')"
  vless_encryption="$(jq -r '.encryption // empty' <<<"${node}")"
  encryption_yaml=""
  if [[ -n "${vless_encryption}" ]]; then
    encryption_yaml="encryption: ${vless_encryption}"
  fi
  cat <<CLIENT_XHTTP_REALITY
  - name: ${node_name_yaml}
    type: vless
    server: ${domain}
    port: 443
    uuid: ${uuid}
    ${encryption_yaml}
    udp: true
    tls: true
    servername: ${domain}
    network: xhttp
    client-fingerprint: chrome
    alpn:
      - h2
    reality-opts:
      public-key: ${public_key}
      short-id: ${short_id}
      support-x25519mlkem768: ${REALITY_SUPPORT_MLKEM}
    xhttp-opts:
      host: ${domain}
      path: ${path}
      mode: ${mode}
      reuse-settings:
        max-connections: "${XHTTP_MAX_CONNECTIONS}"
        h-max-reusable-secs: "${XHTTP_H_MAX_REUSABLE_SECS}"
        h-max-request-times: "${XHTTP_H_MAX_REQUEST_TIMES}"
        h-keep-alive-period: ${XHTTP_H_KEEP_ALIVE_PERIOD}
CLIENT_XHTTP_REALITY
}

render_xhttp_reality_uri() {
  local node domain uuid path node_name public_key short_id node_name_encoded path_encoded uri mode
  local vless_encryption encryption_encoded xhttp_extra extra_encoded
  node="$(jq -c '.xhttp_reality // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  uuid="$(jq -r '.uuid' <<<"${node}")"
  path="$(jq -r '.path' <<<"${node}")"
  mode="$(jq -r '.mode // "packet-up"' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  public_key="$(jq -r '.public_key' <<<"${node}")"
  short_id="$(jq -r '.short_id' <<<"${node}")"
  vless_encryption="$(jq -r '.encryption // empty' <<<"${node}")"
  node_name_encoded="$(printf '%s' "${node_name}" | jq -sRr @uri)"
  path_encoded="$(printf '%s' "${path}" | jq -sRr @uri)"
  encryption_encoded="$(printf '%s' "${vless_encryption:-none}" | jq -sRr @uri)"
  xhttp_extra="$(xhttp_extra_json)"
  extra_encoded="$(printf '%s' "${xhttp_extra}" | jq -sRr @uri)"
  uri="vless://${uuid}@${domain}:443?encryption=${encryption_encoded}&security=reality&sni=${domain}&fp=chrome&pbk=${public_key}&sid=${short_id}&spx=%2F&support-x25519mlkem768=${REALITY_SUPPORT_MLKEM}&type=xhttp&host=${domain}&path=${path_encoded}&mode=${mode}&alpn=h2&extra=${extra_encoded}#${node_name_encoded}"
  printf '%s\n' "${uri}"
}

write_xhttp_reality_client() {
  local node domain file uri_file tmp
  node="$(jq -c '.xhttp_reality // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  file="${CLIENT_DIR}/xhttp-reality-${domain}.yaml"
  uri_file="${CLIENT_DIR}/xhttp-reality-${domain}.uri"
  tmp="$(mktemp "${CLIENT_DIR}/.xhttp-reality.XXXXXX")"
  {
    printf 'proxies:\n'
    render_xhttp_reality_yaml
  } >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${file}"
  tmp="$(mktemp "${CLIENT_DIR}/.xhttp-reality-uri.XXXXXX")"
  render_xhttp_reality_uri >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${uri_file}"
}

render_reality_yaml() {
  local node domain uuid node_name public_key short_id flow node_name_yaml
  node="$(jq -c '.reality // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  uuid="$(jq -r '.uuid' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  public_key="$(jq -r '.public_key' <<<"${node}")"
  short_id="$(jq -r '.short_id' <<<"${node}")"
  flow="$(jq -r '.flow' <<<"${node}")"
  node_name_yaml="$(jq -Rn --arg v "${node_name}" '$v')"
  cat <<CLIENT_REALITY
  - name: ${node_name_yaml}
    type: vless
    server: ${domain}
    port: 443
    uuid: ${uuid}
    udp: true
    tls: true
    flow: ${flow}
    servername: ${domain}
    network: tcp
    client-fingerprint: chrome
    reality-opts:
      public-key: ${public_key}
      short-id: ${short_id}
      support-x25519mlkem768: ${REALITY_SUPPORT_MLKEM}
CLIENT_REALITY
}

render_reality_uri() {
  local node domain uuid node_name public_key short_id flow node_name_encoded uri
  node="$(jq -c '.reality // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  uuid="$(jq -r '.uuid' <<<"${node}")"
  node_name="$(jq -r '.node_name' <<<"${node}")"
  public_key="$(jq -r '.public_key' <<<"${node}")"
  short_id="$(jq -r '.short_id' <<<"${node}")"
  flow="$(jq -r '.flow' <<<"${node}")"
  node_name_encoded="$(printf '%s' "${node_name}" | jq -sRr @uri)"
  uri="vless://${uuid}@${domain}:443?encryption=none&flow=${flow}&security=reality&sni=${domain}&fp=chrome&pbk=${public_key}&sid=${short_id}&spx=%2F&support-x25519mlkem768=${REALITY_SUPPORT_MLKEM}&type=tcp#${node_name_encoded}"
  printf '%s\n' "${uri}"
}

write_reality_client() {
  local node domain file uri_file tmp
  node="$(jq -c '.reality // empty' "${NEW_STATE_FILE}")"
  [[ -n "${node}" ]] || return 0
  domain="$(jq -r '.domain' <<<"${node}")"
  file="${CLIENT_DIR}/reality-${domain}.yaml"
  uri_file="${CLIENT_DIR}/reality-${domain}.uri"
  tmp="$(mktemp "${CLIENT_DIR}/.reality.XXXXXX")"
  {
    printf 'proxies:\n'
    render_reality_yaml
  } >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${file}"
  tmp="$(mktemp "${CLIENT_DIR}/.reality-uri.XXXXXX")"
  render_reality_uri >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${uri_file}"
}

deploy_state_nodes() {
  local xhttp_domain reality_domain xhttp_reality_domain anytls_domain node variant site_profile
  if jq -e '.xhttp != null' "${NEW_STATE_FILE}" >/dev/null && protocol_is_requested xhttp; then
    xhttp_domain="$(jq -r '.xhttp.domain' "${NEW_STATE_FILE}")"
    node="$(jq -c '.xhttp' "${NEW_STATE_FILE}")"
    variant="$(jq -r '.site_variant // 1' <<<"${node}")"
    site_profile="$(jq -r '.site_profile // "auto"' <<<"${node}")"
    ensure_certificate "${xhttp_domain}"
    ensure_static_site "${xhttp_domain}" "${variant}" "${site_profile}" "$(site_profile_needs_rewrite xhttp "${site_profile}")"
    render_xhttp_nginx
    write_xhttp_client
  fi

  if jq -e '.reality != null' "${NEW_STATE_FILE}" >/dev/null && protocol_is_requested reality; then
    reality_domain="$(jq -r '.reality.domain' "${NEW_STATE_FILE}")"
    node="$(jq -c '.reality' "${NEW_STATE_FILE}")"
    variant="$(jq -r '.site_variant // 2' <<<"${node}")"
    site_profile="$(jq -r '.site_profile // "auto"' <<<"${node}")"
    ensure_certificate "${reality_domain}"
    ensure_static_site "${reality_domain}" "${variant}" "${site_profile}" "$(site_profile_needs_rewrite reality "${site_profile}")"
    render_reality_nginx
    write_reality_client
  fi

  if jq -e '.xhttp_reality != null' "${NEW_STATE_FILE}" >/dev/null && protocol_is_requested xhttp-reality; then
    xhttp_reality_domain="$(jq -r '.xhttp_reality.domain' "${NEW_STATE_FILE}")"
    node="$(jq -c '.xhttp_reality' "${NEW_STATE_FILE}")"
    variant="$(jq -r '.site_variant // 4' <<<"${node}")"
    site_profile="$(jq -r '.site_profile // "auto"' <<<"${node}")"
    ensure_certificate "${xhttp_reality_domain}"
    ensure_static_site "${xhttp_reality_domain}" "${variant}" "${site_profile}" "$(site_profile_needs_rewrite xhttp-reality "${site_profile}")"
    render_xhttp_reality_nginx
    write_xhttp_reality_client
  fi

  if jq -e '.anytls != null' "${NEW_STATE_FILE}" >/dev/null && protocol_is_requested anytls; then
    anytls_domain="$(jq -r '.anytls.domain' "${NEW_STATE_FILE}")"
    node="$(jq -c '.anytls' "${NEW_STATE_FILE}")"
    variant="$(jq -r '.site_variant // 3' <<<"${node}")"
    site_profile="$(jq -r '.site_profile // "auto"' <<<"${node}")"
    ensure_certificate "${anytls_domain}"
    ensure_static_site "${anytls_domain}" "${variant}" "${site_profile}" "$(site_profile_needs_rewrite anytls "${site_profile}")"
    copy_anytls_certificates "${anytls_domain}"
    render_anytls_http_site
    render_anytls_config
    write_sing_box_service
    write_anytls_client
  fi
}

deploy_snell_node() {
  jq -e '.snell != null' "${NEW_STATE_FILE}" >/dev/null \
    || die "状态文件中没有可部署的 Snell 节点。"
  write_snell_config
  write_snell_service
  write_snell_client
  systemctl daemon-reload
  systemctl enable "${SNELL_SERVICE_NAME}.service" >/dev/null 2>&1
  systemctl restart "${SNELL_SERVICE_NAME}.service"
  systemctl is-active --quiet "${SNELL_SERVICE_NAME}.service" \
    || die "Snell 未能正常运行，请检查 journalctl -u ${SNELL_SERVICE_NAME}。"
}

build_xray_config_json() {
  local state_file="$1"
  jq -n --slurpfile state "${state_file}" --arg fallback_port "${NGINX_HTTPS_FALLBACK_PORT}" --arg min_client_ver "${REALITY_MIN_CLIENT_VER}" '
    ($state[0]) as $s |
    {
      log: {loglevel: "warning"},
      inbounds: [
        ($s.xhttp | select(. != null) | {
          tag: "xhttp-in",
          listen: "127.0.0.1",
          port: .port,
          protocol: "vless",
          settings: {
            clients: [{id: .uuid, flow: ""}],
            decryption: (.decryption // "none")
          },
          streamSettings: {
            network: "xhttp",
            security: "none",
            sockopt: {
              trustedXForwardedFor: ["X-Proxy-Stack-Client-IP"]
            },
            xhttpSettings: {
              path: .path,
              mode: (.mode // "packet-up")
            }
          }
        }),
        ($s.xhttp_reality | select(. != null) | {
          tag: "xhttp-reality-in",
          listen: "127.0.0.1",
          port: .port,
          protocol: "vless",
          settings: {
            clients: [{id: .uuid, flow: ""}],
            decryption: (.decryption // "none")
          },
          streamSettings: {
            network: "xhttp",
            security: "reality",
            sockopt: {
              acceptProxyProtocol: true
            },
            xhttpSettings: {
              path: .path,
              mode: (.mode // "packet-up")
            },
            realitySettings: {
              dest: ("127.0.0.1:" + $fallback_port),
              serverNames: [.domain],
              privateKey: .private_key,
              minClientVer: $min_client_ver,
              shortIds: [.short_id],
              spiderX: "/",
              show: false
            }
          }
        }),
        ($s.reality | select(. != null) | {
          tag: "reality-in",
          listen: "127.0.0.1",
          port: .port,
          protocol: "vless",
          settings: {
            clients: [{id: .uuid, flow: .flow}],
            decryption: "none"
          },
          streamSettings: {
            network: "tcp",
            security: "reality",
            sockopt: {
              acceptProxyProtocol: true
            },
            realitySettings: {
              dest: ("127.0.0.1:" + $fallback_port),
              serverNames: [.domain],
              privateKey: .private_key,
              minClientVer: $min_client_ver,
              shortIds: [.short_id],
              spiderX: "/",
              show: false
            }
          }
        })
      ],
      outbounds: [
        {protocol: "freedom", tag: "direct"},
        {protocol: "blackhole", tag: "blocked"}
      ]
    }
  '
}

render_xray_config() {
  local tmp
  tmp="$(mktemp /usr/local/etc/xray/.proxy-stack.XXXXXX)"
  build_xray_config_json "${NEW_STATE_FILE}" >"${tmp}"
  install -m 0640 -o root -g "${XRAY_USER}" "${tmp}" "${XRAY_CONFIG}"
  rm -f "${tmp}"
}

write_xray_service() {
  local service_dir tmp
  service_dir="${XRAY_SERVICE_FILE%/*}"
  install -d -m 0755 "${service_dir}"
  tmp="$(mktemp "${service_dir}/.xray-proxy-stack.XXXXXX")"
  cat >"${tmp}" <<XRAY_SERVICE
[Unit]
Description=Xray proxy stack for XHTTP, REALITY and XHTTP + REALITY
After=network-online.target nss-lookup.target
Wants=network-online.target
StartLimitIntervalSec=60
StartLimitBurst=5

[Service]
Type=simple
User=${XRAY_USER}
Group=${XRAY_USER}
ExecStart=/usr/local/bin/xray run -config ${XRAY_CONFIG}
Restart=on-failure
RestartSec=2s
RestartPreventExitStatus=23
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
PrivateDevices=true
ProtectClock=true
ProtectHostname=true
ProtectKernelLogs=true
ProtectKernelModules=true
ProtectKernelTunables=true
ProtectControlGroups=true
RestrictSUIDSGID=true
RemoveIPC=true
LockPersonality=true
CapabilityBoundingSet=
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
UMask=0077
LimitNPROC=10000
LimitNOFILE=1000000

[Install]
WantedBy=multi-user.target
XRAY_SERVICE
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${XRAY_SERVICE_FILE}"
}

render_stream_config() {
  local xhttp_domain reality_domain xhttp_reality_domain anytls_domain reality_port xhttp_reality_port anytls_port tmp
  xhttp_domain="$(jq -r '.xhttp.domain // empty' "${NEW_STATE_FILE}")"
  reality_domain="$(jq -r '.reality.domain // empty' "${NEW_STATE_FILE}")"
  xhttp_reality_domain="$(jq -r '.xhttp_reality.domain // empty' "${NEW_STATE_FILE}")"
  anytls_domain="$(jq -r '.anytls.domain // empty' "${NEW_STATE_FILE}")"
  reality_port="$(jq -r '.reality.port // empty' "${NEW_STATE_FILE}")"
  xhttp_reality_port="$(jq -r '.xhttp_reality.port // empty' "${NEW_STATE_FILE}")"
  anytls_port="$(jq -r '.anytls.port // empty' "${NEW_STATE_FILE}")"
  [[ -n "${xhttp_domain}${reality_domain}${xhttp_reality_domain}${anytls_domain}" ]] || die "没有可部署的节点状态。"
  if [[ -n "${xhttp_domain}" ]]; then
    validate_domain "${xhttp_domain}" || die "XHTTP 状态中的域名不合法。"
    validate_xhttp_mode "$(jq -r '.xhttp.mode // "packet-up"' "${NEW_STATE_FILE}")" \
      || die "XHTTP 状态中的上行模式不合法。"
  fi
  if [[ -n "${reality_domain}" ]]; then
    validate_domain "${reality_domain}" || die "REALITY 状态中的域名不合法。"
    validate_port "${reality_port}" || die "REALITY 状态中的端口不合法。"
  fi
  if [[ -n "${xhttp_reality_domain}" ]]; then
    validate_domain "${xhttp_reality_domain}" || die "XHTTP + REALITY 状态中的域名不合法。"
    validate_port "${xhttp_reality_port}" || die "XHTTP + REALITY 状态中的端口不合法。"
    validate_xhttp_mode "$(jq -r '.xhttp_reality.mode // "packet-up"' "${NEW_STATE_FILE}")" \
      || die "XHTTP + REALITY 状态中的上行模式不合法。"
  fi
  if [[ -n "${anytls_domain}" ]]; then
    validate_domain "${anytls_domain}" || die "AnyTLS 状态中的域名不合法。"
    validate_port "${anytls_port}" || die "AnyTLS 状态中的端口不合法。"
  fi

  install -d -m 0755 "$(dirname "${STREAM_LOG}")"
  if [[ ! -e "${STREAM_LOG}" ]]; then
    install -m 0640 /dev/null "${STREAM_LOG}"
  fi
  install -d -m 0755 "${NGINX_STREAM_DIR}"
  tmp="$(mktemp "${NGINX_STREAM_DIR}/.stream.XXXXXX")"
  {
    printf 'stream {\n'
    printf "    log_format proxy_stack '\$remote_addr - [\$time_local] sni=\$ssl_preread_server_name upstream=\$tls_backend status=\$status sent=\$bytes_sent received=\$bytes_received duration=\$session_time';\n"
    if [[ "${STREAM_CONN_LIMIT}"   != "0" ]]; then
      printf "    limit_conn_zone \$binary_remote_addr zone=proxy_stack_per_ip:10m;\n"
    fi
    printf "    map \$ssl_preread_server_name \$tls_backend {\n"
    if [[ -n "${xhttp_domain}" ]]; then
      printf '        %s 127.0.0.1:%s;\n' "${xhttp_domain}" "${NGINX_HTTPS_PORT}"
    fi
    if [[ -n "${reality_domain}" ]]; then
      printf '        %s 127.0.0.1:%s;\n' "${reality_domain}" "${reality_port}"
    fi
    if [[ -n "${xhttp_reality_domain}" ]]; then
      printf '        %s 127.0.0.1:%s;\n' "${xhttp_reality_domain}" "${xhttp_reality_port}"
    fi
    if [[ -n "${anytls_domain}" ]]; then
      printf '        %s 127.0.0.1:%s;\n' "${anytls_domain}" "${ANYTLS_RELAY_PORT}"
    fi
    cat <<STREAM_REST
        default 127.0.0.1:${NGINX_HTTPS_PORT};
    }

    server {
        listen 443;
        listen [::]:443;

        ssl_preread on;
        proxy_protocol on;
        proxy_connect_timeout 5s;
        proxy_timeout 1h;
        proxy_socket_keepalive on;
        proxy_pass \$tls_backend;
        access_log ${STREAM_LOG} proxy_stack;
STREAM_REST
    if [[ "${STREAM_CONN_LIMIT}"   != "0" ]]; then
      printf '        limit_conn proxy_stack_per_ip %s;\n' "${STREAM_CONN_LIMIT}"
    fi
    cat <<STREAM_REST
    }
STREAM_REST
    if [[ -n "${anytls_domain}" ]]; then
      cat <<STREAM_ANYTLS

    # sing-box 1.13+ 已移除入站 PROXY protocol 支持。该 relay 消费公网入口
    # 发来的 PROXY 头，再将原始 TLS 流转发给 AnyTLS；真实 IP 保留在入口日志中。
    server {
        listen 127.0.0.1:${ANYTLS_RELAY_PORT} proxy_protocol;
        proxy_connect_timeout 5s;
        proxy_timeout 1h;
        proxy_socket_keepalive on;
        proxy_pass 127.0.0.1:${anytls_port};
    }
STREAM_ANYTLS
    fi
    cat <<STREAM_REST
}
STREAM_REST
  } >"${tmp}"
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${NGINX_STREAM_FILE}"
  info "已写入 SNI 分流配置 ${NGINX_STREAM_FILE}"
}

ensure_stream_include() {
  local include_line="include ${NGINX_STREAM_FILE};"
  if grep -Fxq "${include_line}" "${NGINX_CONF}"; then
    return
  fi

  cp -a "${NGINX_CONF}" "${BACKUP_DIR}/nginx/nginx.conf.before-include"
  {
    printf '\n# BEGIN proxy-stack managed stream include\n'
    printf '%s\n' "${include_line}"
    printf '# END proxy-stack managed stream include\n'
  } >>"${NGINX_CONF}"
  info "已将 stream 配置加入 ${NGINX_CONF}"
}

install_certbot_hook() {
  install -d -m 0755 /etc/letsencrypt/renewal-hooks/deploy
  cat >"${CERT_HOOK}" <<CERT_HOOK_BODY
#!/usr/bin/env bash
set -euo pipefail
if [[ -f "${STATE_FILE}" ]] && jq -e '.naiveproxy != null' "${STATE_FILE}" >/dev/null 2>&1; then
  if ! systemctl try-restart "${CADDY_SERVICE_NAME}.service"; then
    echo "警告：NaiveProxy 证书已更新，但 Caddy 重启失败。" >&2
    exit 1
  fi
else
  nginx -t
  systemctl reload nginx
fi
if [[ -f "${STATE_FILE}" ]]; then
  domain="\$(jq -r '.anytls.domain // empty' "${STATE_FILE}" 2>/dev/null || true)"
  if [[ -n "\${domain}" && -s "/etc/letsencrypt/live/\${domain}/fullchain.pem" ]]; then
    install -d -m 0750 -o root -g "${SING_BOX_USER}" "${SING_BOX_CERT_ROOT}" "${SING_BOX_CERT_DIR}"
    install -m 0640 -o root -g "${SING_BOX_USER}" \
      "/etc/letsencrypt/live/\${domain}/fullchain.pem" "${SING_BOX_CERT_FILE}"
    install -m 0640 -o root -g "${SING_BOX_USER}" \
      "/etc/letsencrypt/live/\${domain}/privkey.pem" "${SING_BOX_KEY_FILE}"
    if ! systemctl try-restart "${SING_BOX_SERVICE_NAME}.service"; then
      echo "警告：AnyTLS 证书已更新，但 sing-box 重启失败。" >&2
      exit 1
    fi
  fi
fi
CERT_HOOK_BODY
  chmod 0755 "${CERT_HOOK}"
  systemctl enable --now certbot.timer
}

test_generated_configs() {
  if xray_is_in_scope && state_has_xray_nodes "${NEW_STATE_FILE}"; then
    info "校验 Xray 配置"
    /usr/local/bin/xray run -test -config "${XRAY_CONFIG}" || die "Xray 配置校验失败。"
  fi

  if anytls_is_in_scope && state_has_node anytls; then
    info "校验 sing-box AnyTLS 配置"
    "${SING_BOX_BIN}" check -c "${SING_BOX_CONFIG}" || die "sing-box 配置校验失败。"
  fi

  info "校验 Nginx 配置"
  nginx -t || die "Nginx 配置校验失败。备份位于 ${BACKUP_DIR}"
}

activate_services() {
  local state_file="$1"
  local manage_xray=0 manage_anytls=0

  if xray_is_in_scope; then
    manage_xray=1
  fi
  if anytls_is_in_scope; then
    manage_anytls=1
  fi
  systemctl daemon-reload

  if ((manage_xray == 1)); then
    if jq -e '.xhttp != null or .reality != null or .xhttp_reality != null' "${state_file}" >/dev/null; then
      systemctl enable "${XRAY_SERVICE_NAME}.service"
      systemctl restart "${XRAY_SERVICE_NAME}.service"
    else
      systemctl disable --now "${XRAY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    fi
  fi

  if ((manage_anytls == 1)); then
    if jq -e '.anytls != null' "${state_file}" >/dev/null; then
      systemctl enable "${SING_BOX_SERVICE_NAME}.service"
      systemctl restart "${SING_BOX_SERVICE_NAME}.service"
    else
      systemctl disable --now "${SING_BOX_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    fi
  fi

  nginx -t
  systemctl reload nginx

  systemctl is-active --quiet nginx || die "Nginx 未能正常运行。"
  if ((manage_xray == 1)) && jq -e '.xhttp != null or .reality != null or .xhttp_reality != null' "${state_file}" >/dev/null; then
    systemctl is-active --quiet "${XRAY_SERVICE_NAME}.service" \
      || die "Xray 未能正常运行，请检查 journalctl -u ${XRAY_SERVICE_NAME}。"
  fi
  if ((manage_anytls == 1)) && jq -e '.anytls != null' "${state_file}" >/dev/null; then
    systemctl is-active --quiet "${SING_BOX_SERVICE_NAME}.service" \
      || die "sing-box AnyTLS 未能正常运行，请检查 journalctl -u ${SING_BOX_SERVICE_NAME}。"
  fi
}

show_nodes() {
  require_root
  if [[ ! -f "${STATE_FILE}" ]]; then
    echo "尚未部署 XHTTP、REALITY、XHTTP + REALITY、AnyTLS 或 Snell。"
    return
  fi
  command -v jq >/dev/null 2>&1 || die "未安装 jq，无法读取状态文件。"

  echo "================ 全部节点信息 ================"

  if jq -e '.xhttp != null' "${STATE_FILE}" >/dev/null; then
    local xhttp_domain xhttp_uuid xhttp_path xhttp_name xhttp_port cert_file xhttp_encryption xhttp_decryption xhttp_uri xhttp_mode
    xhttp_domain="$(jq -r '.xhttp.domain' "${STATE_FILE}")"
    xhttp_uuid="$(jq -r '.xhttp.uuid' "${STATE_FILE}")"
    xhttp_path="$(jq -r '.xhttp.path' "${STATE_FILE}")"
    xhttp_name="$(jq -r '.xhttp.node_name' "${STATE_FILE}")"
    xhttp_port="$(jq -r '.xhttp.port' "${STATE_FILE}")"
    xhttp_mode="$(jq -r '.xhttp.mode // "packet-up"' "${STATE_FILE}")"
    cert_file="/etc/letsencrypt/live/${xhttp_domain}/fullchain.pem"

    echo
    echo "---------- XHTTP ----------"
    echo "名称:          ${xhttp_name}"
    echo "域名:          ${xhttp_domain}"
    echo "公网端口:      443"
    echo "传输协议:      XHTTP"
    echo "上行模式:      ${xhttp_mode}"
    if [[ -n "$(jq -r '.xhttp.encryption // empty' "${STATE_FILE}")" ]]; then
      xhttp_auth="$(jq -r '.xhttp.vless_auth // "mlkem"' "${STATE_FILE}")"
      echo "VLESS 加密: 已启用（认证：${xhttp_auth}）"
      xhttp_encryption="$(jq -r '.xhttp.encryption' "${STATE_FILE}")"
      xhttp_decryption="$(jq -r '.xhttp.decryption' "${STATE_FILE}")"
      echo "Encryption: $(display_secret "${xhttp_encryption}")"
      echo "Decryption: $(display_secret "${xhttp_decryption}")"
    else
      echo "VLESS 加密: 未启用（decryption: none，仅依赖 TLS）"
    fi
    echo "UUID:          $(display_secret "${xhttp_uuid}")"
    echo "路径:          ${xhttp_path}"
    echo "SNI:           ${xhttp_domain}"
    echo "ALPN:          h2"
    echo "内部端口:      127.0.0.1:${xhttp_port}"
    if [[ -f "${cert_file}" ]]; then
      echo "证书到期:      $(openssl x509 -in "${cert_file}" -noout -enddate 2>/dev/null | sed 's/^notAfter=//')"
    fi
    echo "客户端 YAML:   ${CLIENT_DIR}/xhttp-${xhttp_domain}.yaml"
    xhttp_uri="$(cat "${CLIENT_DIR}/xhttp-${xhttp_domain}.uri" 2>/dev/null || true)"
    echo "VLESS URI:     $(display_secret "${xhttp_uri}")"
  else
    echo
    echo "---------- XHTTP ----------"
    echo "未安装"
  fi

  if jq -e '.reality != null' "${STATE_FILE}" >/dev/null; then
    local reality_domain reality_uuid reality_name reality_port reality_public reality_short reality_flow cert_file
    reality_domain="$(jq -r '.reality.domain' "${STATE_FILE}")"
    reality_uuid="$(jq -r '.reality.uuid' "${STATE_FILE}")"
    reality_name="$(jq -r '.reality.node_name' "${STATE_FILE}")"
    reality_port="$(jq -r '.reality.port' "${STATE_FILE}")"
    reality_public="$(jq -r '.reality.public_key' "${STATE_FILE}")"
    reality_short="$(jq -r '.reality.short_id' "${STATE_FILE}")"
    reality_flow="$(jq -r '.reality.flow' "${STATE_FILE}")"
    cert_file="/etc/letsencrypt/live/${reality_domain}/fullchain.pem"

    echo
    echo "---------- REALITY ----------"
    echo "名称:          ${reality_name}"
    echo "域名:          ${reality_domain}"
    echo "公网端口:      443"
    echo "传输协议:      VLESS TCP + REALITY"
    echo "UUID:          $(display_secret "${reality_uuid}")"
    echo "Flow:          ${reality_flow}"
    echo "SNI:           ${reality_domain}"
    echo "公钥:          ${reality_public}"
    echo "ShortId:       ${reality_short}"
    echo "内部端口:      127.0.0.1:${reality_port}"
    if [[ -f "${cert_file}" ]]; then
      echo "证书到期:      $(openssl x509 -in "${cert_file}" -noout -enddate 2>/dev/null | sed 's/^notAfter=//')"
    fi
    echo "客户端 YAML:   ${CLIENT_DIR}/reality-${reality_domain}.yaml"
    local reality_uri
    reality_uri="$(cat "${CLIENT_DIR}/reality-${reality_domain}.uri" 2>/dev/null || true)"
    echo "VLESS URI:     $(display_secret "${reality_uri}")"
  else
    echo
    echo "---------- REALITY ----------"
    echo "未安装"
  fi

  if jq -e '.xhttp_reality != null' "${STATE_FILE}" >/dev/null; then
    local xr_domain xr_uuid xr_path xr_name xr_port xr_public xr_short xr_uri cert_file
    local xr_encryption xr_decryption xr_auth xr_mode
    xr_domain="$(jq -r '.xhttp_reality.domain' "${STATE_FILE}")"
    xr_uuid="$(jq -r '.xhttp_reality.uuid' "${STATE_FILE}")"
    xr_path="$(jq -r '.xhttp_reality.path' "${STATE_FILE}")"
    xr_name="$(jq -r '.xhttp_reality.node_name' "${STATE_FILE}")"
    xr_port="$(jq -r '.xhttp_reality.port' "${STATE_FILE}")"
    xr_public="$(jq -r '.xhttp_reality.public_key' "${STATE_FILE}")"
    xr_short="$(jq -r '.xhttp_reality.short_id' "${STATE_FILE}")"
    xr_mode="$(jq -r '.xhttp_reality.mode // "packet-up"' "${STATE_FILE}")"
    cert_file="/etc/letsencrypt/live/${xr_domain}/fullchain.pem"

    echo
    echo "---------- XHTTP + REALITY ----------"
    echo "名称:          ${xr_name}"
    echo "域名:          ${xr_domain}"
    echo "公网端口:      443"
    echo "传输协议:      VLESS XHTTP + REALITY"
    echo "上行模式:      ${xr_mode}"
    if [[ -n "$(jq -r '.xhttp_reality.encryption // empty' "${STATE_FILE}")" ]]; then
      xr_auth="$(jq -r '.xhttp_reality.vless_auth // "mlkem"' "${STATE_FILE}")"
      xr_encryption="$(jq -r '.xhttp_reality.encryption' "${STATE_FILE}")"
      xr_decryption="$(jq -r '.xhttp_reality.decryption' "${STATE_FILE}")"
      echo "VLESS 加密:    已启用（认证：${xr_auth}）"
      echo "Encryption:    $(display_secret "${xr_encryption}")"
      echo "Decryption:    $(display_secret "${xr_decryption}")"
    else
      echo "VLESS 加密:    未启用（decryption: none）"
    fi
    echo "UUID:          $(display_secret "${xr_uuid}")"
    echo "路径:          ${xr_path}"
    echo "SNI:           ${xr_domain}"
    echo "公钥:          ${xr_public}"
    echo "ShortId:       ${xr_short}"
    echo "内部端口:      127.0.0.1:${xr_port}"
    echo "本地回落:      127.0.0.1:${NGINX_HTTPS_FALLBACK_PORT} -> Nginx 静态站"
    if [[ -f "${cert_file}" ]]; then
      echo "证书到期:      $(openssl x509 -in "${cert_file}" -noout -enddate 2>/dev/null | sed 's/^notAfter=//')"
    fi
    echo "客户端 YAML:   ${CLIENT_DIR}/xhttp-reality-${xr_domain}.yaml"
    xr_uri="$(cat "${CLIENT_DIR}/xhttp-reality-${xr_domain}.uri" 2>/dev/null || true)"
    echo "VLESS URI:     $(display_secret "${xr_uri}")"
  else
    echo
    echo "---------- XHTTP + REALITY ----------"
    echo "未安装"
  fi

  if jq -e '.anytls != null' "${STATE_FILE}" >/dev/null; then
    local anytls_domain anytls_name anytls_port anytls_password cert_file
    anytls_domain="$(jq -r '.anytls.domain' "${STATE_FILE}")"
    anytls_name="$(jq -r '.anytls.node_name' "${STATE_FILE}")"
    anytls_port="$(jq -r '.anytls.port' "${STATE_FILE}")"
    anytls_password="$(jq -r '.anytls.password' "${STATE_FILE}")"
    cert_file="/etc/letsencrypt/live/${anytls_domain}/fullchain.pem"

    echo
    echo "---------- ANYTLS ----------"
    echo "名称:          ${anytls_name}"
    echo "域名:          ${anytls_domain}"
    echo "公网端口:      443"
    echo "传输协议:      AnyTLS over TLS"
    echo "密码:          $(display_secret "${anytls_password}")"
    echo "SNI:           ${anytls_domain}"
    echo "ALPN:          h2, http/1.1"
    echo "内部端口:      127.0.0.1:${anytls_port}"
    if [[ -f "${cert_file}" ]]; then
      echo "证书到期:      $(openssl x509 -in "${cert_file}" -noout -enddate 2>/dev/null | sed 's/^notAfter=//')"
    fi
    echo "客户端 YAML:   ${CLIENT_DIR}/anytls-${anytls_domain}.yaml"
    local anytls_uri
    anytls_uri="$(cat "${CLIENT_DIR}/anytls-${anytls_domain}.uri" 2>/dev/null || true)"
    echo "ANYTLS URI:    $(display_secret "${anytls_uri}")"
    echo "回落说明:      sing-box 当前不支持 HTTPS 回落，仅提供 HTTP 静态站"
  else
    echo
    echo "---------- ANYTLS ----------"
    echo "未安装"
  fi

  if jq -e '.snell != null' "${STATE_FILE}" >/dev/null; then
    local snell_host snell_port snell_name snell_psk snell_version
    snell_host="$(jq -r '.snell.host' "${STATE_FILE}")"
    snell_port="$(jq -r '.snell.port' "${STATE_FILE}")"
    snell_name="$(jq -r '.snell.node_name' "${STATE_FILE}")"
    snell_psk="$(jq -r '.snell.psk' "${STATE_FILE}")"
    snell_version="$(jq -r '.snell.version // 5' "${STATE_FILE}")"

    echo
    echo "---------- SNELL ----------"
    echo "名称:          ${snell_name}"
    echo "服务器:        ${snell_host}:${snell_port}"
    echo "协议:          Snell v${snell_version}"
    echo "PSK:           $(display_secret "${snell_psk}")"
    echo "客户端配置:    ${CLIENT_DIR}/snell-${snell_host}.surge"
    echo "协议说明:      TCP 代理，UDP relay/QUIC Proxy Mode 使用同端口 UDP"
  else
    echo
    echo "---------- SNELL ----------"
    echo "未安装"
  fi

  echo
  echo "服务状态:      xray-proxy-stack=$(systemctl is-active "${XRAY_SERVICE_NAME}.service" 2>/dev/null || true)"
  echo "               sing-box-anytls=$(systemctl is-active "${SING_BOX_SERVICE_NAME}.service" 2>/dev/null || true)"
  echo "               snell-server=$(systemctl is-active "${SNELL_SERVICE_NAME}.service" 2>/dev/null || true)"
  echo "=============================================="
}

install_shortcut() {
  local source_script="${SCRIPT_PATH}"
  local source_common="${SCRIPT_DIR}/lib/common.sh"
  local source_lib="${SCRIPT_DIR}/lib/static-site.sh"
  local source_version="${VERSION_FILE}"
  local target_script="${CLI_INSTALL_DIR}/deploy-nginx-proxy-stack.sh"
  local target_common="${CLI_INSTALL_DIR}/lib/common.sh"
  local target_lib="${CLI_INSTALL_DIR}/lib/static-site.sh"
  local target_version="${CLI_INSTALL_DIR}/VERSION"

  [[ -f "${source_common}" ]] || { warn "找不到共享模块：${source_common}"; return 1; }
  [[ -f "${source_lib}" ]] || { warn "找不到静态站模块：${source_lib}"; return 1; }
  [[ -f "${source_version}" ]] || { warn "找不到版本文件：${source_version}"; return 1; }
  install -d -m 0755 "${CLI_INSTALL_DIR}" "${CLI_INSTALL_DIR}/lib" "$(dirname "${CLI_BIN}")" || return 1
  if [[ "$(readlink -f "${source_script}" 2>/dev/null || printf '%s' "${source_script}")" != \
        "$(readlink -f "${target_script}" 2>/dev/null || printf '%s' "${target_script}")" ]]; then
    install -m 0755 "${source_script}" "${target_script}" || return 1
  fi
  if [[ "$(readlink -f "${source_lib}" 2>/dev/null || printf '%s' "${source_lib}")" != \
        "$(readlink -f "${target_lib}" 2>/dev/null || printf '%s' "${target_lib}")" ]]; then
    install -m 0644 "${source_lib}" "${target_lib}" || return 1
  fi
  if [[ "$(readlink -f "${source_common}" 2>/dev/null || printf '%s' "${source_common}")" != \
        "$(readlink -f "${target_common}" 2>/dev/null || printf '%s' "${target_common}")" ]]; then
    install -m 0644 "${source_common}" "${target_common}" || return 1
  fi
  if [[ "$(readlink -f "${source_version}" 2>/dev/null || printf '%s' "${source_version}")" != \
        "$(readlink -f "${target_version}" 2>/dev/null || printf '%s' "${target_version}")" ]]; then
    install -m 0644 "${source_version}" "${target_version}" || return 1
  fi

  local wrapper_tmp wrapper_dir
  wrapper_dir="$(dirname "${CLI_BIN}")"
  wrapper_tmp="$(mktemp "${wrapper_dir}/.${CLI_NAME}.XXXXXX")"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'set -euo pipefail\n'
    printf 'exec bash %q "$@"\n' "${target_script}"
  } >"${wrapper_tmp}" || { rm -f "${wrapper_tmp}"; return 1; }
  chmod 0755 "${wrapper_tmp}" || { rm -f "${wrapper_tmp}"; return 1; }
  mv -f "${wrapper_tmp}" "${CLI_BIN}" || { rm -f "${wrapper_tmp}"; return 1; }
  info "快捷命令已安装：${CLI_BIN}"
  info "使用示例：sudo ${CLI_NAME} status"
}

export_clash_content() {
  local body
  body="$(
    render_xhttp_yaml
    render_xhttp_reality_yaml
    render_reality_yaml
    render_anytls_yaml
    render_snell_yaml
    render_naiveproxy_yaml
  )"
  if [[ -z "${body}" ]]; then
    printf 'proxies: []\n'
    return 0
  fi
  printf 'proxies:\n%s\n' "${body}"
}

export_surge_content() {
  local node domain uuid password node_name encryption path public_key short_id flow mode
  if jq -e '.xhttp != null' "${STATE_FILE}" >/dev/null; then
    node="$(jq -c '.xhttp' "${STATE_FILE}")"
    domain="$(jq -r '.domain' <<<"${node}")"
    uuid="$(jq -r '.uuid' <<<"${node}")"
    node_name="$(jq -r '.node_name' <<<"${node}")"
    encryption="$(jq -r '.encryption // empty' <<<"${node}")"
    path="$(jq -r '.path' <<<"${node}")"
    mode="$(jq -r '.mode // "packet-up"' <<<"${node}")"
    printf '%s = vless, %s, 443, username=%s, ' "${node_name}" "${domain}" "${uuid}"
    [[ -n "${encryption}" ]] && printf 'encryption=%s, ' "${encryption}"
    printf 'tls=true, sni=%s, alpn=h2, client-fingerprint=chrome, xhttp=true, xhttp-path=%s, xhttp-host=%s, xhttp-mode=%s, xhttp-xmux-max-connections=1, xhttp-xmux-max-reusable-secs=300, xhttp-xmux-max-request-times=1000, xhttp-xmux-keep-alive=30\n' \
      "${domain}" "${path}" "${domain}" "${mode}"
  fi
  if jq -e '.xhttp_reality != null' "${STATE_FILE}" >/dev/null; then
    node="$(jq -c '.xhttp_reality' "${STATE_FILE}")"
    domain="$(jq -r '.domain' <<<"${node}")"
    uuid="$(jq -r '.uuid' <<<"${node}")"
    node_name="$(jq -r '.node_name' <<<"${node}")"
    path="$(jq -r '.path' <<<"${node}")"
    public_key="$(jq -r '.public_key' <<<"${node}")"
    short_id="$(jq -r '.short_id' <<<"${node}")"
    encryption="$(jq -r '.encryption // empty' <<<"${node}")"
    mode="$(jq -r '.mode // "packet-up"' <<<"${node}")"
    printf '%s = vless, %s, 443, username=%s, ' "${node_name}" "${domain}" "${uuid}"
    [[ -n "${encryption}" ]] && printf 'encryption=%s, ' "${encryption}"
    printf 'sni=%s, reality-public-key=%s, reality-short-id=%s, client-fingerprint=chrome, xhttp=true, xhttp-path=%s, xhttp-host=%s, xhttp-mode=%s\n' \
      "${domain}" "${public_key}" "${short_id}" "${path}" "${domain}" "${mode}"
  fi

  if jq -e '.reality != null' "${STATE_FILE}" >/dev/null; then
    node="$(jq -c '.reality' "${STATE_FILE}")"
    domain="$(jq -r '.domain' <<<"${node}")"
    uuid="$(jq -r '.uuid' <<<"${node}")"
    node_name="$(jq -r '.node_name' <<<"${node}")"
    public_key="$(jq -r '.public_key' <<<"${node}")"
    short_id="$(jq -r '.short_id' <<<"${node}")"
    flow="$(jq -r '.flow' <<<"${node}")"
    printf '%s = vless, %s, 443, username=%s, flow=%s, sni=%s, reality-public-key=%s, reality-short-id=%s, client-fingerprint=chrome\n' \
      "${node_name}" "${domain}" "${uuid}" "${flow}" "${domain}" "${public_key}" "${short_id}"
  fi
  if jq -e '.anytls != null' "${STATE_FILE}" >/dev/null; then
    node="$(jq -c '.anytls' "${STATE_FILE}")"
    domain="$(jq -r '.domain' <<<"${node}")"
    password="$(jq -r '.password' <<<"${node}")"
    node_name="$(jq -r '.node_name' <<<"${node}")"
    printf '%s = anytls, %s, 443, password=%s, sni=%s, client-fingerprint=chrome\n' \
      "${node_name}" "${domain}" "${password}" "${domain}"
  fi
  if jq -e '.snell != null' "${STATE_FILE}" >/dev/null; then
    render_snell_surge_line
  fi
}

export_uri_content() {
  render_xhttp_uri
  render_xhttp_reality_uri
  render_reality_uri
  render_anytls_uri
  render_naiveproxy_uri
}

export_json_content() {
  jq '{
    generated_at: (now | todate),
    xhttp: (if .xhttp == null then null else {
      name: .xhttp.node_name,
      protocol: "xhttp",
      domain: .xhttp.domain,
      port: 443,
      uuid: .xhttp.uuid,
      encryption: (.xhttp.encryption // null),
      path: .xhttp.path,
      mode: (.xhttp.mode // "packet-up"),
      alpn: ["h2"]
    } end),
    xhttp_reality: (if .xhttp_reality == null then null else {
      name: .xhttp_reality.node_name,
      protocol: "xhttp-reality",
      domain: .xhttp_reality.domain,
      port: 443,
      uuid: .xhttp_reality.uuid,
      encryption: (.xhttp_reality.encryption // null),
      path: .xhttp_reality.path,
      mode: (.xhttp_reality.mode // "packet-up"),
      public_key: .xhttp_reality.public_key,
      short_id: .xhttp_reality.short_id,
      fallback: ("127.0.0.1:" + (.https_fallback_port // 8446 | tostring))
    } end),
    reality: (if .reality == null then null else {
      name: .reality.node_name,
      protocol: "reality",
      domain: .reality.domain,
      port: 443,
      uuid: .reality.uuid,
      flow: .reality.flow,
      public_key: .reality.public_key,
      short_id: .reality.short_id
    } end),
    anytls: (if .anytls == null then null else {
      name: .anytls.node_name,
      protocol: "anytls",
      domain: .anytls.domain,
      port: 443,
      password: .anytls.password
    } end),
    snell: (if .snell == null then null else {
      name: .snell.node_name,
      protocol: "snell",
      host: .snell.host,
      port: .snell.port,
      psk: .snell.psk,
      version: (.snell.version // 5)
    } end),
    naiveproxy: (if.naiveproxy == null then null else {
      name:.naiveproxy.node_name,
      protocol: "naive",
      domain:.naiveproxy.domain,
      port: 443,
      username:.naiveproxy.username,
      password:.naiveproxy.password,
      udp_over_tcp: true
    } end)
  }' "${STATE_FILE}"
}

export_list_content() {
  export_uri_content
  render_snell_surge_line
  NEW_STATE_FILE="${STATE_FILE}" render_naiveproxy_surge_line
}

export_client_config() {
  require_root
  [[ -f "${STATE_FILE}" ]] || die "尚未部署节点，找不到状态文件：${STATE_FILE}"
  command -v jq >/dev/null 2>&1 || die "未安装 jq。"

  # 导出直接从状态文件在内存中渲染并打印，不写任何文件。
  local previous_new_state="${NEW_STATE_FILE}"
  NEW_STATE_FILE="${STATE_FILE}"
  case "${EXPORT_FORMAT}" in
    clash) export_clash_content ;;
    surge) export_surge_content ;;
    uri) export_uri_content ;;
    json) export_json_content ;;
    list) export_list_content ;;
    *) die "未知导出格式：${EXPORT_FORMAT}" ;;
  esac
  NEW_STATE_FILE="${previous_new_state}"
}

DOCTOR_FAILED=0
DOCTOR_WARNED=0

doctor_ok() {
  printf '[OK] %s\n' "$*"
}

doctor_warn() {
  DOCTOR_WARNED=$((DOCTOR_WARNED + 1))
  printf '[WARN] %s\n' "$*"
}

doctor_fail() {
  DOCTOR_FAILED=$((DOCTOR_FAILED + 1))
  printf '[FAIL] %s\n' "$*" >&2
}

doctor_command() {
  local command_name="$1"
  if command -v "${command_name}" >/dev/null 2>&1; then
    doctor_ok "命令可用：${command_name}"
  else
    doctor_fail "缺少命令：${command_name}"
  fi
}

doctor_certificate() {
  local protocol="$1"
  local domain="$2"
  local cert="/etc/letsencrypt/live/${domain}/fullchain.pem"
  local key="/etc/letsencrypt/live/${domain}/privkey.pem"
  if certificate_is_usable "${cert}" "${key}" "${domain}" "${CERT_MIN_VALID_DAYS}"; then
    doctor_ok "${protocol} 证书有效且剩余时间大于 ${CERT_MIN_VALID_DAYS} 天：${domain}"
  elif certificate_is_usable "${cert}" "${key}" "${domain}" 0; then
    doctor_warn "${protocol} 证书将在 ${CERT_MIN_VALID_DAYS} 天内到期：${domain}"
  else
    doctor_fail "${protocol} 证书无效、过期或与私钥不匹配：${domain}"
  fi
  if certificate_renewal_is_configured "${domain}"; then
    doctor_ok "${protocol} Certbot 自动续期配置有效：${domain}"
  else
    doctor_fail "${protocol} Certbot 自动续期配置缺失或无效：${domain}"
  fi
}

doctor_http_route() {
  local domain="$1"
  local code
  code="$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' \
    -H "Host: ${domain}" \
    "http://127.0.0.1/.well-known/acme-challenge/doctor-check" 2>/dev/null || true)"
  if [[ -n "${code}" && "${code}"   != "000" ]]; then
    doctor_ok "HTTP/80 ACME 路由可达：${domain}（HTTP ${code}）"
  else
    doctor_fail "HTTP/80 ACME 路由不可达：${domain}"
  fi
}

doctor_https_fallback() {
  local protocol="$1"
  local domain="$2"
  local code
  code="$(curl -sS --max-time 8 -o /dev/null -w '%{http_code}' \
    --resolve "${domain}:443:127.0.0.1" \
    "https://${domain}/" 2>/dev/null || true)"
  if [[ "${code}" =~ ^[23][0-9][0-9]$ ]]; then
    doctor_ok "${protocol} HTTPS 回落正常：${domain}（HTTP ${code}）"
  else
    doctor_fail "${protocol} HTTPS 回落异常：${domain}（HTTP ${code:-000}）"
  fi
}

show_doctor() {
  require_root
  local tmpdir domain state_https_port state_fallback_port state_relay_port
  local state_xhttp_port state_reality_port state_xhttp_reality_port state_anytls_port
  local doctor_stack=1 doctor_snell=0 snell_host snell_port snell_psk snell_version
  tmpdir="$(mktemp -d)"
  DOCTOR_FAILED=0
  DOCTOR_WARNED=0

  echo "================ Proxy Stack Doctor ================"
  if [[ -f "${STATE_FILE}" ]] && jq -e '.naiveproxy != null' "${STATE_FILE}" >/dev/null 2>&1; then
    for cmd in jq openssl systemctl curl ss; do doctor_command "${cmd}"; done
    domain="$(jq -r '.naiveproxy.domain' "${STATE_FILE}")"
    state_anytls_port="$(jq -r '.naiveproxy.port' "${STATE_FILE}")"
    if [[ -x "${NAIVE_BIN}" ]] && [[ -x "${CADDY_BIN}" ]]; then doctor_ok "NaiveProxy 二进制可用"; else doctor_fail "NaiveProxy 二进制缺失"; fi
    if systemctl is-active --quiet "${NAIVE_SERVICE_NAME}.service"; then doctor_ok "NaiveProxy 服务运行中"; else doctor_fail "NaiveProxy 服务未运行"; fi
    if systemctl is-active --quiet "${CADDY_SERVICE_NAME}.service"; then doctor_ok "Caddy 服务运行中"; else doctor_fail "Caddy 服务未运行"; fi
    if grep -Fq "forward_proxy" "${CADDY_CONFIG}" 2>/dev/null; then doctor_ok "Caddy forward_proxy 配置存在"; else doctor_fail "Caddy forward_proxy 配置缺失"; fi
    if port_is_listening "${state_anytls_port}"; then doctor_ok "NaiveProxy 后端监听正常：${state_anytls_port}"; else doctor_fail "NaiveProxy 后端未监听：${state_anytls_port}"; fi
    if port_is_listening 443; then doctor_ok "Caddy HTTPS 443 监听正常"; else doctor_fail "Caddy HTTPS 443 未监听"; fi
    doctor_certificate naiveproxy "${domain}"
    doctor_https_fallback naiveproxy "${domain}"
    if [[ -f "${WEB_ROOT}/${domain}/index.html" ]]; then doctor_ok "静态站存在"; else doctor_fail "静态站缺失"; fi
    rm -rf -- "${tmpdir}"
    if ((DOCTOR_FAILED > 0)); then echo "结果：失败 ${DOCTOR_FAILED} 项，警告 ${DOCTOR_WARNED} 项"; return 1; fi
    echo "结果：全部通过，警告 ${DOCTOR_WARNED} 项"; return 0
  fi
  if [[ -f "${STATE_FILE}" ]] && jq -e '.' "${STATE_FILE}" >/dev/null 2>&1; then
    if jq -e '.xhttp != null or .reality != null or .xhttp_reality != null or .anytls != null' \
      "${STATE_FILE}" >/dev/null; then
      doctor_stack=1
    else
      doctor_stack=0
    fi
    if jq -e '.snell != null' "${STATE_FILE}" >/dev/null; then
      doctor_snell=1
    fi
  fi
  local cmd
  for cmd in jq openssl systemctl; do
    doctor_command "${cmd}"
  done
  if ((doctor_stack == 1)); then
    for cmd in curl nginx certbot; do
      doctor_command "${cmd}"
    done
  fi
  if ((doctor_snell == 1)); then
    doctor_command ss
  fi

  if [[ ! -f "${STATE_FILE}" ]]; then
    doctor_fail "状态文件不存在：${STATE_FILE}"
  elif ! jq -e '.' "${STATE_FILE}" >/dev/null 2>&1; then
    doctor_fail "状态文件损坏：${STATE_FILE}"
  else
    doctor_ok "状态文件有效：${STATE_FILE}"
    state_https_port="$(jq -r '.https_port // empty' "${STATE_FILE}")"
    state_fallback_port="$(jq -r '.https_fallback_port // empty' "${STATE_FILE}")"
    state_relay_port="$(jq -r '.anytls_relay_port // empty' "${STATE_FILE}")"
    state_xhttp_port="$(jq -r '.xhttp.port // empty' "${STATE_FILE}")"
    state_reality_port="$(jq -r '.reality.port // empty' "${STATE_FILE}")"
    state_xhttp_reality_port="$(jq -r '.xhttp_reality.port // empty' "${STATE_FILE}")"
    state_anytls_port="$(jq -r '.anytls.port // empty' "${STATE_FILE}")"
    state_https_port="${state_https_port:-${NGINX_HTTPS_PORT}}"
    state_fallback_port="${state_fallback_port:-${NGINX_HTTPS_FALLBACK_PORT}}"
    state_relay_port="${state_relay_port:-${ANYTLS_RELAY_PORT}}"
    state_xhttp_port="${state_xhttp_port:-${XHTTP_PORT}}"
    state_reality_port="${state_reality_port:-${REALITY_PORT}}"
    state_xhttp_reality_port="${state_xhttp_reality_port:-${XHTTP_REALITY_PORT}}"
    state_anytls_port="${state_anytls_port:-${ANYTLS_PORT}}"
  fi

  if [[ -f "${STATE_FILE}" ]] && jq -e '.' "${STATE_FILE}" >/dev/null 2>&1; then
    local state_mode
    if jq -e '.xhttp != null' "${STATE_FILE}" >/dev/null; then
      state_mode="$(jq -r '.xhttp.mode // "packet-up"' "${STATE_FILE}")"
      if validate_xhttp_mode "${state_mode}"; then
        doctor_ok "XHTTP 上行模式：${state_mode}"
      else
        doctor_fail "XHTTP 上行模式不合法：${state_mode}"
      fi
    fi
    if jq -e '.xhttp_reality != null' "${STATE_FILE}" >/dev/null; then
      state_mode="$(jq -r '.xhttp_reality.mode // "packet-up"' "${STATE_FILE}")"
      if validate_xhttp_mode "${state_mode}"; then
        doctor_ok "XHTTP + REALITY 上行模式：${state_mode}"
      else
        doctor_fail "XHTTP + REALITY 上行模式不合法：${state_mode}"
      fi
    fi
    if jq -e '.snell != null' "${STATE_FILE}" >/dev/null; then
      snell_host="$(jq -r '.snell.host // empty' "${STATE_FILE}")"
      snell_port="$(jq -r '.snell.port // empty' "${STATE_FILE}")"
      snell_psk="$(jq -r '.snell.psk // empty' "${STATE_FILE}")"
      snell_version="$(jq -r '.snell.version // 5' "${STATE_FILE}")"
      if validate_snell_host "${snell_host}" && validate_port "${snell_port}" \
        && validate_snell_psk "${snell_psk}" && [[ "${snell_version}" == "5" ]]; then
        doctor_ok "Snell 状态有效：v${snell_version} ${snell_host}:${snell_port}"
      else
        doctor_fail "Snell 状态不合法。"
      fi
    fi
  fi

  if [[ "${DOCTOR_FAILED}" -eq 0 ]]; then
    if ((doctor_stack == 1)); then
      if nginx -t >"${tmpdir}/nginx.log" 2>&1; then
        doctor_ok "Nginx 配置校验通过"
      else
        doctor_fail "Nginx 配置校验失败"
        sed 's/^/       /' "${tmpdir}/nginx.log" >&2
      fi
    fi

    if jq -e '.xhttp != null or .reality != null or .xhttp_reality != null' "${STATE_FILE}" >/dev/null; then
      if /usr/local/bin/xray run -test -config "${XRAY_CONFIG}" >"${tmpdir}/xray.log" 2>&1; then
        doctor_ok "Xray 配置校验通过"
      else
        doctor_fail "Xray 配置校验失败"
        sed 's/^/       /' "${tmpdir}/xray.log" >&2
      fi
      if systemctl is-active --quiet "${XRAY_SERVICE_NAME}.service"; then
        doctor_ok "Xray 服务运行中"
      else
        doctor_fail "Xray 服务未运行"
      fi
    fi

    if jq -e '.anytls != null' "${STATE_FILE}" >/dev/null; then
      if "${SING_BOX_BIN}" check -c "${SING_BOX_CONFIG}" >"${tmpdir}/sing-box.log" 2>&1; then
        doctor_ok "sing-box 配置校验通过"
      else
        doctor_fail "sing-box 配置校验失败"
        sed 's/^/       /' "${tmpdir}/sing-box.log" >&2
      fi
      if systemctl is-active --quiet "${SING_BOX_SERVICE_NAME}.service"; then
        doctor_ok "sing-box 服务运行中"
      else
        doctor_fail "sing-box 服务未运行"
      fi
    fi

    if jq -e '.snell != null' "${STATE_FILE}" >/dev/null; then
      if [[ -x "${SNELL_BIN}" ]]; then
        snell_version="$(snell_installed_version)"
        if [[ "${snell_version}" == "5.0.1" ]]; then
          doctor_ok "Snell 二进制版本：v${snell_version}"
        else
          doctor_fail "Snell 二进制版本不符合要求：${snell_version:-unknown}"
        fi
      else
        doctor_fail "Snell 二进制不存在：${SNELL_BIN}"
      fi
      if [[ -f "${SNELL_CONFIG}" ]] && grep -Fq '[snell-server]' "${SNELL_CONFIG}" \
        && grep -Fq "listen = 0.0.0.0:${snell_port}" "${SNELL_CONFIG}" \
        && grep -Fq "psk = ${snell_psk}" "${SNELL_CONFIG}"; then
        doctor_ok "Snell 配置与状态一致"
      else
        doctor_fail "Snell 配置缺失或与状态不一致：${SNELL_CONFIG}"
      fi
      if systemctl is-active --quiet "${SNELL_SERVICE_NAME}.service"; then
        doctor_ok "Snell 服务运行中"
      else
        doctor_fail "Snell 服务未运行"
      fi
      if port_is_listening "${snell_port}"; then
        doctor_ok "Snell TCP 端口监听正常：${snell_port}"
      else
        doctor_fail "Snell TCP 端口未监听：${snell_port}"
      fi
      if udp_port_is_listening "${snell_port}"; then
        doctor_ok "Snell UDP 端口监听正常：${snell_port}"
      else
        doctor_fail "Snell UDP 端口未监听：${snell_port}"
      fi
    fi

    if ((doctor_stack == 1)); then
      if systemctl is-active --quiet nginx; then
        doctor_ok "Nginx 服务运行中"
      else
        doctor_fail "Nginx 服务未运行"
      fi

      local port
      for port in 80 443; do
        if port_is_listening "${port}"; then
          doctor_ok "公网端口监听正常：${port}"
        else
          doctor_fail "公网端口未监听：${port}"
        fi
      done
      if jq -e '.xhttp != null or .reality != null or .xhttp_reality != null or .anytls != null' "${STATE_FILE}" >/dev/null; then
        if port_is_listening "${state_https_port}"; then
          doctor_ok "默认 HTTPS 伪装站端口监听正常：${state_https_port}"
        else
          doctor_fail "默认 HTTPS 伪装站端口未监听：${state_https_port}"
        fi
      fi
    if jq -e '.xhttp != null or .reality != null or .xhttp_reality != null' "${STATE_FILE}" >/dev/null; then
      if port_is_listening "${state_fallback_port}"; then
        doctor_ok "HTTPS 回落后端端口监听正常：${state_fallback_port}"
      else
        doctor_fail "HTTPS 回落后端端口未监听：${state_fallback_port}"
      fi
    fi
    if jq -e '.anytls != null' "${STATE_FILE}" >/dev/null; then
      if port_is_listening "${state_relay_port}"; then
        doctor_ok "AnyTLS PROXY relay 端口监听正常：${state_relay_port}"
      else
        doctor_fail "AnyTLS PROXY relay 端口未监听：${state_relay_port}"
      fi
    fi
    if jq -e '.xhttp != null' "${STATE_FILE}" >/dev/null; then
      if port_is_listening "${state_xhttp_port}"; then
        doctor_ok "XHTTP 内部端口监听正常：${state_xhttp_port}"
      else
        doctor_fail "XHTTP 内部端口未监听：${state_xhttp_port}"
      fi
    fi
    if jq -e '.xhttp_reality != null' "${STATE_FILE}" >/dev/null; then
      if port_is_listening "${state_xhttp_reality_port}"; then
        doctor_ok "XHTTP + REALITY 内部端口监听正常：${state_xhttp_reality_port}"
      else
        doctor_fail "XHTTP + REALITY 内部端口未监听：${state_xhttp_reality_port}"
      fi
    fi
    if jq -e '.reality != null' "${STATE_FILE}" >/dev/null; then
      if port_is_listening "${state_reality_port}"; then
        doctor_ok "REALITY 内部端口监听正常：${state_reality_port}"
      else
        doctor_fail "REALITY 内部端口未监听：${state_reality_port}"
      fi
    fi
    if jq -e '.anytls != null' "${STATE_FILE}" >/dev/null; then
      if port_is_listening "${state_anytls_port}"; then
        doctor_ok "AnyTLS 内部端口监听正常：${state_anytls_port}"
      else
        doctor_fail "AnyTLS 内部端口未监听：${state_anytls_port}"
      fi
    fi

    if grep -Fq 'proxy_protocol on;' "${NGINX_STREAM_FILE}" 2>/dev/null; then
      doctor_ok "公网 443 已启用 PROXY protocol"
    else
      doctor_fail "公网 443 未启用 PROXY protocol"
    fi
    if grep -Fq 'trustedXForwardedFor' "${XRAY_CONFIG}" 2>/dev/null \
      || grep -Fq 'acceptProxyProtocol' "${XRAY_CONFIG}" 2>/dev/null; then
      doctor_ok "Xray 已启用真实客户端 IP 传递"
    elif jq -e '.xhttp != null or .reality != null or .xhttp_reality != null' "${STATE_FILE}" >/dev/null; then
      doctor_fail "Xray 未启用真实客户端 IP 传递"
    fi

    while IFS=$'\t' read -r protocol domain; do
      [[ -n "${protocol}" && -n "${domain}" ]] || continue
      doctor_certificate "${protocol}" "${domain}"
      doctor_http_route "${domain}"
      if [[ "${protocol}" == "xhttp" || "${protocol}" == "reality" || "${protocol}" == "xhttp-reality" ]]; then
        doctor_https_fallback "${protocol}" "${domain}"
      else
        doctor_ok "AnyTLS HTTPS 回落不适用；HTTP 静态站已检查"
      fi
      if getent ahosts "${domain}" | awk 'NR == 1 { found=1 } END { exit(found ? 0 : 1) }'; then
        doctor_ok "DNS 可解析：${domain}"
      else
        doctor_warn "DNS 无法解析：${domain}"
      fi
    done < <(jq -r '
      [
        (if .xhttp != null then ["xhttp", .xhttp.domain] else empty end),
        (if .reality != null then ["reality", .reality.domain] else empty end),
        (if .xhttp_reality != null then ["xhttp-reality", .xhttp_reality.domain] else empty end),
        (if .anytls != null then ["anytls", .anytls.domain] else empty end)
      ][] | @tsv
    ' "${STATE_FILE}")

      if systemctl is-active --quiet certbot.timer; then
        doctor_ok "certbot.timer 运行中"
      else
        doctor_fail "certbot.timer 未运行"
      fi
    fi

    local disk_usage
    disk_usage="$(df -P / | awk 'NR == 2 { gsub(/%/, "", $5); print $5 }')"
    if [[ "${disk_usage}" =~ ^[0-9]+$ ]]; then
      if ((disk_usage >= 90)); then
        doctor_fail "根分区使用率过高：${disk_usage}%"
      elif ((disk_usage >= 80)); then
        doctor_warn "根分区使用率较高：${disk_usage}%"
      else
        doctor_ok "根分区剩余空间正常：已使用 ${disk_usage}%"
      fi
    fi
  fi

  echo "===================================================="
  if ((DOCTOR_FAILED > 0)); then
    echo "结果：失败 ${DOCTOR_FAILED} 项，警告 ${DOCTOR_WARNED} 项"
    rm -rf -- "${tmpdir}"
    return 1
  fi
  echo "结果：全部通过，警告 ${DOCTOR_WARNED} 项"
  rm -rf -- "${tmpdir}"
  return 0
}

show_status() {
  require_root
  if [[ ! -f "${STATE_FILE}" ]]; then
    echo "尚未部署 XHTTP、REALITY、XHTTP + REALITY、AnyTLS 或 Snell。"
    return
  fi
  command -v jq >/dev/null 2>&1 || die "未安装 jq，无法读取状态文件。"

  echo "================ 节点状态 ================"
  jq -r --arg show "${SHOW_SECRETS}" --arg hidden '<已隐藏，使用 --show-secrets 查看>' '
    def secret($value): if $show == "1" then $value else $hidden end;
    if .xhttp != null then
      "XHTTP\n 域名: \(.xhttp.domain)\n 上行模式: \(.xhttp.mode // "packet-up")\n UUID: \(secret(.xhttp.uuid))\n 路径: \(.xhttp.path)\n 内部端口: \(.xhttp.port)\n VLESS 加密: "
      + (if (.xhttp.decryption // "none")   != "none" then "已启用" else "未启用" end)
    else "XHTTP\n  未安装" end,
    if .reality != null then
      "REALITY\n  域名: \(.reality.domain)\n  UUID: \(secret(.reality.uuid))\n  ShortId: \(.reality.short_id)\n  内部端口: \(.reality.port)"
    else "REALITY\n  未安装" end,
    if .xhttp_reality != null then
      "XHTTP + REALITY\n  域名: \(.xhttp_reality.domain)\n  上行模式: \(.xhttp_reality.mode // "packet-up")\n  UUID: \(secret(.xhttp_reality.uuid))\n  路径: \(.xhttp_reality.path)\n  ShortId: \(.xhttp_reality.short_id)\n  内部端口: \(.xhttp_reality.port)\n  本地回落: 127.0.0.1:" + (.https_fallback_port // 8446 | tostring)
      + "\n  VLESS 加密: " + (if (.xhttp_reality.decryption // "none")   != "none" then "已启用（认证：" + (.xhttp_reality.vless_auth // "mlkem") + "）" else "未启用" end)
    else "XHTTP + REALITY\n  未安装" end,
    if .anytls != null then
      "ANYTLS\n  域名: \(.anytls.domain)\n  密码: \(secret(.anytls.password))\n  内部端口: \(.anytls.port)"
    else "ANYTLS\n  未安装" end,
    if .snell != null then
      "SNELL\n  服务器: \(.snell.host):\(.snell.port)\n  协议版本: v\(.snell.version // 5)\n  PSK: \(secret(.snell.psk))"
    else "SNELL\n 未安装" end,
    if.naiveproxy!= null then
      "NAIVEPROXY\n 域名: \(.naiveproxy.domain)\n 用户名: \(.naiveproxy.username)\n 密码: \(secret(.naiveproxy.password))\n 后端端口: \(.naiveproxy.port)\n 公网入口: Caddy HTTPS 443"
    else "NAIVEPROXY\n 未安装" end
  ' "${STATE_FILE}"

  echo
  echo "================ 服务状态 ================"
  printf 'nginx: %s\n' "$(systemctl is-active nginx 2>/dev/null || true)"
  printf '%s: %s\n' "${XRAY_SERVICE_NAME}" "$(systemctl is-active "${XRAY_SERVICE_NAME}.service" 2>/dev/null || true)"
  printf '%s: %s\n' "${SING_BOX_SERVICE_NAME}" "$(systemctl is-active "${SING_BOX_SERVICE_NAME}.service" 2>/dev/null || true)"
  printf '%s: %s\n' "${SNELL_SERVICE_NAME}" "$(systemctl is-active "${SNELL_SERVICE_NAME}.service" 2>/dev/null || true)"
  printf '%s: %s\n' "${NAIVE_SERVICE_NAME}" "$(systemctl is-active "${NAIVE_SERVICE_NAME}.service" 2>/dev/null || true)"
  printf '%s: %s\n' "${CADDY_SERVICE_NAME}" "$(systemctl is-active "${CADDY_SERVICE_NAME}.service" 2>/dev/null || true)"
  printf 'certbot.timer: %s\n' "$(systemctl is-active certbot.timer 2>/dev/null || true)"

  local domain
  while IFS= read -r domain; do
    [[ -n "${domain}" ]] || continue
    if [[ -f "/etc/letsencrypt/live/${domain}/fullchain.pem" ]]; then
      printf '证书 %s: %s\n' "${domain}" "$(openssl x509 -in "/etc/letsencrypt/live/${domain}/fullchain.pem" -noout -enddate 2>/dev/null)"
    fi
  done < <(jq -r '[.xhttp.domain // empty, .reality.domain // empty, .xhttp_reality.domain // empty, .anytls.domain // empty,.naiveproxy.domain // empty][]' "${STATE_FILE}")

  echo
  echo "================ 监听端口 ================"
  if command -v ss >/dev/null 2>&1; then
    local -a ports=(80 443)
    local port port_regex
    while IFS= read -r port; do
      [[ -n "${port}" ]] && ports+=("${port}")
    done < <(jq -r '[.https_port, .https_fallback_port, .anytls_relay_port, .xhttp.port, .reality.port, .xhttp_reality.port, .anytls.port, .snell.port,.naiveproxy.port][] | select(. != null) | tostring' "${STATE_FILE}")
    port_regex="$(printf '%s\n' "${ports[@]}" | sort -u | paste -sd '|' -)"
    ss -lntp | awk -v ports="${port_regex}" 'NR == 1 || $4 ~ ":(" ports ")$"'
  fi

  echo
  echo "客户端配置目录: ${CLIENT_DIR}"
}

print_install_summary() {
  local xhttp_domain reality_domain xhttp_reality_domain xhttp_reality_state_port xhttp_reality_vless_auth anytls_domain xhttp_mode xhttp_reality_mode
  xhttp_domain="$(jq -r '.xhttp.domain // empty' "${STATE_FILE}")"
  reality_domain="$(jq -r '.reality.domain // empty' "${STATE_FILE}")"
  xhttp_reality_domain="$(jq -r '.xhttp_reality.domain // empty' "${STATE_FILE}")"
  xhttp_reality_state_port="$(jq -r '.xhttp_reality.port // empty' "${STATE_FILE}")"
  anytls_domain="$(jq -r '.anytls.domain // empty' "${STATE_FILE}")"
  xhttp_mode="$(jq -r '.xhttp.mode // empty' "${STATE_FILE}")"
  xhttp_reality_mode="$(jq -r '.xhttp_reality.mode // empty' "${STATE_FILE}")"

  echo
  echo "================ 部署完成 ================"
  if [[ -n "${xhttp_domain}" ]]; then
    echo "XHTTP 域名:      ${xhttp_domain}"
    echo "XHTTP 上行模式:  ${xhttp_mode:-packet-up}"
    echo "XHTTP 客户端:    ${CLIENT_DIR}/xhttp-${xhttp_domain}.yaml"
    echo "XHTTP URI:       ${CLIENT_DIR}/xhttp-${xhttp_domain}.uri"
    xhttp_decryption="$(jq -r 'if .xhttp.decryption == null or .xhttp.decryption == "none" then empty else .xhttp.decryption end' "${STATE_FILE}")"
    if [[ -n "${xhttp_decryption}" ]]; then
      echo "XHTTP VLESS 加密: 已启用（建议 mihomo >= 1.19.13 或 Xray 内核客户端）"
    else
      echo "XHTTP VLESS 加密: 未启用"
    fi
  fi
  if [[ -n "${reality_domain}" ]]; then
    echo "REALITY 域名:    ${reality_domain}"
    echo "REALITY 客户端:  ${CLIENT_DIR}/reality-${reality_domain}.yaml"
    echo "REALITY URI:     ${CLIENT_DIR}/reality-${reality_domain}.uri"
  fi
  if [[ -n "${xhttp_reality_domain}" ]]; then
    echo "XHTTP+REALITY 域名: ${xhttp_reality_domain}"
    echo "XHTTP+REALITY 上行模式: ${xhttp_reality_mode:-packet-up}"
    echo "XHTTP+REALITY 客户端: ${CLIENT_DIR}/xhttp-reality-${xhttp_reality_domain}.yaml"
    echo "XHTTP+REALITY URI: ${CLIENT_DIR}/xhttp-reality-${xhttp_reality_domain}.uri"
    echo "XHTTP+REALITY 内部端口: 127.0.0.1:${xhttp_reality_state_port:-${XHTTP_REALITY_PORT}}"
    xhttp_reality_vless_auth="$(jq -r 'if .xhttp_reality.decryption == null or .xhttp_reality.decryption == "none" then empty else .xhttp_reality.vless_auth // "mlkem" end' "${STATE_FILE}")"
    if [[ -n "${xhttp_reality_vless_auth}" ]]; then
      echo "XHTTP+REALITY VLESS 加密: 已启用（认证：${xhttp_reality_vless_auth}）"
    else
      echo "XHTTP+REALITY VLESS 加密: 未启用"
    fi
  fi
  if [[ -n "${anytls_domain}" ]]; then
    echo "AnyTLS 域名:     ${anytls_domain}"
    echo "AnyTLS 客户端:   ${CLIENT_DIR}/anytls-${anytls_domain}.yaml"
    echo "AnyTLS URI:      ${CLIENT_DIR}/anytls-${anytls_domain}.uri"
  fi
  local snell_host snell_port
  snell_host="$(jq -r '.snell.host // empty' "${STATE_FILE}")"
  snell_port="$(jq -r '.snell.port // empty' "${STATE_FILE}")"
  if [[ -n "${snell_host}" ]]; then
    echo "Snell 服务器:    ${snell_host}:${snell_port}"
    echo "Snell 客户端:    ${CLIENT_DIR}/snell-${snell_host}.surge"
  fi
  echo "公网监听:        Nginx stream :443"
  if [[ -n "${xhttp_domain}${reality_domain}${xhttp_reality_domain}" ]]; then
    echo "内部 HTTPS:      127.0.0.1:${NGINX_HTTPS_PORT}"
    echo "HTTPS 回落:      127.0.0.1:${NGINX_HTTPS_FALLBACK_PORT}"
    echo "Xray 服务:       ${XRAY_SERVICE_NAME}.service"
  fi
  if [[ -n "${anytls_domain}" ]]; then
    echo "AnyTLS relay:    127.0.0.1:${ANYTLS_RELAY_PORT}"
    echo "AnyTLS 服务:     ${SING_BOX_SERVICE_NAME}.service"
  fi
  echo "真实 IP 日志:    ${STREAM_LOG}"
  echo "配置备份:        ${BACKUP_DIR}"
  echo "防火墙放行:      SSH、80/TCP、443/TCP"
  echo
  echo "查看状态: sudo ${CLI_NAME} status"
  echo "全部节点: sudo ${CLI_NAME} nodes"
  echo "健康检查: sudo ${CLI_NAME} doctor"
  echo "补齐其它协议:   再次运行本脚本并选择安装方式"
  echo "=========================================="
}

print_snell_install_summary() {
  local host port
  host="$(jq -r '.snell.host' "${STATE_FILE}")"
  port="$(jq -r '.snell.port' "${STATE_FILE}")"
  echo
  echo "================ Snell 部署完成 ================"
  echo "协议版本:        Snell v5"
  echo "服务器地址:      ${host}:${port}"
  echo "客户端配置:      ${CLIENT_DIR}/snell-${host}.surge"
  echo "服务:            ${SNELL_SERVICE_NAME}.service"
  echo "防火墙放行:      ${port}/TCP、${port}/UDP"
  echo "查看凭据:        sudo ${CLI_NAME} nodes --show-secrets"
  echo "配置备份:        ${BACKUP_DIR}"
  echo "================================================"
}

run_snell_install() {
  install_snell_dependencies
  init_state
  validate_snell_ports
  resolve_snell_host
  prepare_snell_node
  check_snell_port_availability
  create_snell_backup
  INSTALL_TX_ACTIVE=1
  INSTALL_TX_KIND="snell"
  TMP_RUNTIME="$(mktemp -d)"

  install_snell_binary
  ensure_snell_user
  deploy_snell_node
  install -m 0600 "${NEW_STATE_FILE}" "${STATE_FILE}"
  INSTALL_COMMITTED=1

  if [[ "${INSTALL_CLI}" == "1" ]]; then
    if ! install_shortcut; then
      warn "proxy-stack 快捷命令安装失败，但 Snell 部署已完成。"
    fi
  fi

  print_snell_install_summary
}

run_naiveproxy_install() {
  require_naiveproxy_exclusive_host
  validate_ports
  install_naiveproxy_dependencies
  init_state
  create_naiveproxy_backup
  INSTALL_TX_ACTIVE=1
  INSTALL_TX_KIND="naiveproxy"
  resolve_domains
  prepare_naiveproxy_node

  local port domain
  domain="$(jq -r '.naiveproxy.domain' "${NEW_STATE_FILE}")"
  port="$(jq -r '.naiveproxy.port' "${NEW_STATE_FILE}")"
  if port_is_listening "${port}" \
    && ! { systemctl is-active --quiet "${NAIVE_SERVICE_NAME}.service" 2>/dev/null \
      && [[ -f "${NAIVE_CONFIG}" ]]; }; then
    die "NaiveProxy 后端端口 ${port} 已被占用。"
  fi
  if port_is_listening 443 \
    && ! { systemctl is-active --quiet "${CADDY_SERVICE_NAME}.service" 2>/dev/null \
      && [[ -f "${CADDY_CONFIG}" ]]; }; then
    die "公网 443 已被其它服务占用。"
  fi

  TMP_RUNTIME="$(mktemp -d)"
  install_naive_binary
  install_caddy_naive_binary
  ensure_naive_user
  ensure_caddy_user
  ensure_certificate "${domain}"
  ensure_static_site "${domain}" 5 advisory 1
  render_naive_server_json
  render_caddy_naivefile
  write_naive_service
  write_caddy_service
  write_naive_client

  if ! "${CADDY_BIN}" validate --config "${CADDY_CONFIG}" --adapter caddyfile; then
    die "Caddy NaiveProxy 配置校验失败"
  fi
  systemctl daemon-reload
  systemctl enable "${NAIVE_SERVICE_NAME}.service" >/dev/null 2>&1
  systemctl restart "${NAIVE_SERVICE_NAME}.service"
  systemctl enable "${CADDY_SERVICE_NAME}.service" >/dev/null 2>&1
  systemctl restart "${CADDY_SERVICE_NAME}.service"
  systemctl is-active --quiet "${NAIVE_SERVICE_NAME}.service" \
    || die "NaiveProxy 服务未运行。"
  systemctl is-active --quiet "${CADDY_SERVICE_NAME}.service" \
    || die "Caddy NaiveProxy 服务未运行。"
  port_is_listening "${port}" || die "NaiveProxy 后端端口未监听。"
  port_is_listening 443 || die "Caddy HTTPS 443 未监听。"
  install -m 0600 "${NEW_STATE_FILE}" "${STATE_FILE}"
  install_certbot_hook
  INSTALL_COMMITTED=1

  if [[ "${INSTALL_CLI}" == "1" ]]; then
    if ! install_shortcut; then
      warn "代理栈快捷命令安装失败，但 NaiveProxy 已部署。"
    fi
  fi

  echo
  echo "================ NaiveProxy 部署完成 ================"
  echo "域名: ${domain}"
  echo "公网入口: Caddy HTTPS 443"
  echo "后端: 127.0.0.1:${port}"
  echo "客户端配置: ${CLIENT_DIR}/naive-${domain}.yaml"
  echo "URI: ${CLIENT_DIR}/naive-${domain}.uri"
  echo "服务: ${NAIVE_SERVICE_NAME}.service、${CADDY_SERVICE_NAME}.service"
  echo "查看凭据: sudo ${CLI_NAME} nodes --show-secrets"
  echo "配置备份: ${BACKUP_DIR}"
  echo "===================================================="
}

cleanup_runtime() {
  if [[ -n "${NEW_STATE_FILE}" && -f "${NEW_STATE_FILE}" ]]; then
    rm -f "${NEW_STATE_FILE}"
  fi
  if [[ -n "${TMP_RUNTIME}" && -d "${TMP_RUNTIME}" ]]; then
    rm -rf "${TMP_RUNTIME}"
  fi
}

main() {
  parse_args "$@"

  if [[ "${ACTION}" == "status" ]]; then
    show_status
    return
  fi
  if [[ "${ACTION}" == "nodes" || "${ACTION}" == "info" ]]; then
    show_nodes
    return
  fi
  if [[ "${ACTION}" == "doctor" ]]; then
    show_doctor
    return $?
  fi
  if [[ "${ACTION}" == "export" ]]; then
    require_root
    acquire_kp_lock "${LOCK_FILE}" "${LOCK_TIMEOUT}"
    export_client_config
    return $?
  fi
  if [[ "${ACTION}" == "install-cli" ]]; then
    require_root
    acquire_kp_lock "${LOCK_FILE}" "${LOCK_TIMEOUT}"
    install_shortcut || die "proxy-stack 快捷命令安装失败。"
    return 0
  fi

  require_root
  acquire_kp_lock "${LOCK_FILE}" "${LOCK_TIMEOUT}"
  trap watch_install_exit EXIT
  require_debian_like
  validate_flags

  if [[ "${ACTION}" == "interactive" ]]; then
    INTERACTIVE=1
    choose_interactive_mode
  elif [[ -z "${MODE}" ]]; then
    if [[ -t 0 ]]; then
      INTERACTIVE=1
      choose_interactive_mode
    else
      die "非交互运行必须提供 --mode all|xhttp|reality|xhttp-reality|anytls|snell|naiveproxy。"
    fi
  elif [[ "${ACTION}" == "install" && -t 0 ]]; then
    INTERACTIVE=1
  fi

  case "${MODE}" in
    all|xhttp|reality|xhttp-reality|anytls|snell|naiveproxy)
      ;;
    *)
      die "--mode 只能是 all、xhttp、reality、xhttp-reality、anytls、snell 或 naiveproxy。"
      ;;
  esac
  if [[ "${MODE}" == "snell" ]]; then
    run_snell_install
    return
  fi
  if [[ "${MODE}" == "naiveproxy" ]]; then
    run_naiveproxy_install
    return
  fi
  validate_ports

  preflight_environment
  install_dependencies
  init_state
  check_port_availability
  create_backup
  INSTALL_TX_ACTIVE=1
  resolve_domains
  choose_static_site_profile

  if [[ "${MODE}" == "all" || "${MODE}" == "xhttp" ]]; then
    choose_xhttp_vless_encryption
  fi
  if [[ "${MODE}" == "all" || "${MODE}" == "xhttp-reality" ]]; then
    choose_xhttp_reality_vless_encryption
  fi

  if [[ "${INTERACTIVE}" == "1" && -z "${CERT_EMAIL}" && -t 0 ]]; then
    local email_input
    read -r -p "Let's Encrypt 邮箱，可留空: " email_input
    CERT_EMAIL="${email_input}"
  fi

  TMP_RUNTIME="$(mktemp -d)"

  if xray_is_in_scope; then
    install_xray_binary
    ensure_xray_user
  fi
  if anytls_is_in_scope; then
    install_sing_box_binary
    ensure_sing_box_user
  fi
  write_http_bootstrap

  case "${MODE}" in
    all)
      prepare_xhttp_node
      prepare_reality_node
      prepare_xhttp_reality_node
      prepare_anytls_node
      ;;
    xhttp)
      prepare_xhttp_node
      ;;
    reality)
      prepare_reality_node
      ;;
    xhttp-reality)
      prepare_xhttp_reality_node
      ;;
    anytls)
      prepare_anytls_node
      ;;
  esac

  validate_unselected_nodes
  deploy_state_nodes
  render_default_https_site
  if xray_is_in_scope && state_has_xray_nodes "${NEW_STATE_FILE}"; then
    render_xray_config
    write_xray_service
  fi
  render_stream_config
  ensure_stream_include
  test_generated_configs

  activate_services "${NEW_STATE_FILE}"
  install -m 0600 "${NEW_STATE_FILE}" "${STATE_FILE}"
  install_certbot_hook
  INSTALL_COMMITTED=1

  if [[ "${SKIP_CERT_DRY_RUN}" != "1" ]]; then
    info "验证本脚本管理域名的证书自动续期"
    local dry_run_failed=0 dry_run_rc domain
    while IFS= read -r domain; do
      [[ -n "${domain}" ]] || continue
      if (umask 022; timeout --kill-after=10s "${CERT_DRY_RUN_TIMEOUT}s" \
        certbot renew --dry-run --cert-name "${domain}" \
          --non-interactive --no-random-sleep-on-renew --no-directory-hooks); then
        continue
      else
        dry_run_rc=$?
      fi
      dry_run_failed=1
      if [[ "${dry_run_rc}" == "124" || "${dry_run_rc}" == "137" ]]; then
        warn "证书续期 dry-run 超时（${CERT_DRY_RUN_TIMEOUT}s）：${domain}"
      else
        warn "证书续期 dry-run 失败（退出码 ${dry_run_rc}）：${domain}"
      fi
    done < <(managed_domains_for_mode "${STATE_FILE}")
    if ((dry_run_failed == 1)); then
      if [[ "${CERT_DRY_RUN_STRICT}" == "1" ]]; then
        die "证书续期验证未通过。部署配置已生成，请检查 /var/log/letsencrypt/letsencrypt.log。"
      fi
      warn "证书续期验证未全部通过；部署本身已完成。请检查 /var/log/letsencrypt/letsencrypt.log。"
    fi
  fi

  if [[ "${INSTALL_CLI}" == "1" ]]; then
    if ! install_shortcut; then
      warn "proxy-stack 快捷命令安装失败，但节点部署已完成。"
    fi
  fi

  print_install_summary
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
