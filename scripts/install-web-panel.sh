#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
INSTALL_ROOT="${KP_INSTALL_DIR:-/usr/local/lib/kp}"
WEB_INSTALL_DIR="${KP_WEB_INSTALL_DIR:-${INSTALL_ROOT}/web}"
CONFIG_DIR="${KP_WEB_CONFIG_DIR:-/etc/kp-web}"
STATE_DIR="${KP_WEB_STATE_DIR:-/var/lib/kp-web}"
LOG_DIR="${KP_WEB_LOG_DIR:-/var/log/kp-web}"
SERVICE_FILE="${KP_WEB_SERVICE_FILE:-/etc/systemd/system/kp-web.service}"
AUTH_FILE="${CONFIG_DIR}/auth.json"
CONFIG_FILE="${CONFIG_DIR}/config.json"
KP_BIN="${KP_BIN:-/usr/local/bin/kp}"
PYTHON_BIN="${KP_WEB_PYTHON:-python3}"
LOCK_FILE="${KP_LOCK_FILE:-/run/kp-proxy-stack.lock}"
LOCK_TIMEOUT="${KP_LOCK_TIMEOUT:-30}"
SKIP_DEPS="${KP_WEB_SKIP_DEPS:-0}"
ALLOW_NONROOT="${KP_ALLOW_NONROOT:-0}"

NON_INTERACTIVE=0
LISTEN_HOST=""
LISTEN_PORT="8787"
PUBLIC_HTTP=0
USERNAME=""
PASSWORD=""
PASSWORD_FILE=""
PASSWORD_GENERATED=0
USERNAME_GENERATED=0

info() { printf '==> %s\n' "$*"; }
warn() { printf '警告：%s\n' "$*" >&2; }
die() { printf '错误：%s\n' "$*" >&2; exit 1; }

# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

usage() {
  cat <<'USAGE'
安装 kp Web 管理面板。

交互安装：
  sudo bash /usr/local/lib/kp/scripts/install-web-panel.sh

非交互安装：
  sudo bash /usr/local/lib/kp/scripts/install-web-panel.sh --non-interactive \
    --listen 127.0.0.1:8787 \
    --username admin \
    --password-file /root/panel-password

参数：
  --non-interactive
  --listen HOST:PORT
  --public-http            允许非本机 HTTP 监听
  --username USER
  --password-file FILE
  -h, --help

说明：
  交互模式中账号和密码留空会自动生成安全随机值。
  公网 HTTP 模式必须明确选择并确认。
USAGE
}

require_root() {
  [[ "${EUID}" -eq 0 || "${ALLOW_NONROOT}" == "1" ]] || die "请以 root 运行：sudo bash /usr/local/lib/kp/scripts/install-web-panel.sh"
}

parse_args() {
  while (($#)); do
    case "$1" in
      --non-interactive) NON_INTERACTIVE=1; shift ;;
      --listen)
        (($# >= 2)) || die "--listen 缺少参数。"
        LISTEN_HOST="${2%:*}"
        LISTEN_PORT="${2##*:}"
        [[ "${2}" == *:* && -n "${LISTEN_HOST}" && -n "${LISTEN_PORT}" ]] \
          || die "--listen 必须是 HOST:PORT。"
        shift 2
        ;;
      --public-http) PUBLIC_HTTP=1; shift ;;
      --username)
        (($# >= 2)) || die "--username 缺少参数。"
        USERNAME="$2"
        shift 2
        ;;
      --password-file)
        (($# >= 2)) || die "--password-file 缺少参数。"
        PASSWORD_FILE="$2"
        shift 2
        ;;
      -h|--help) usage; exit 0 ;;
      *) die "未知参数：$1" ;;
    esac
  done
}

generate_username() {
  "${PYTHON_BIN}" -c 'import secrets; print("kp-" + secrets.token_hex(4))'
}

generate_password() {
  "${PYTHON_BIN}" -c 'import secrets; a="ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#%+=-_"; print("".join(secrets.choice(a) for _ in range(28)))'
}

prompt_admin() {
  if [[ -f "${AUTH_FILE}" ]]; then
    local reuse=""
    read -r -p "检测到已有管理员凭据，是否保留？[Y/n]: " reuse || reuse="y"
    case "${reuse}" in
      ""|y|Y|yes|YES) return 0 ;;
      *) ;;
    esac
  fi

  if [[ "${NON_INTERACTIVE}" == "1" ]]; then
    if [[ -z "${USERNAME}" ]]; then
      USERNAME="$(generate_username)"
      USERNAME_GENERATED=1
    fi
    if [[ -z "${PASSWORD}" && -n "${PASSWORD_FILE}" ]]; then
      [[ -r "${PASSWORD_FILE}" ]] || die "无法读取密码文件：${PASSWORD_FILE}"
      PASSWORD="$(<"${PASSWORD_FILE}")"
    fi
    if [[ -z "${PASSWORD}" ]]; then
      PASSWORD="$(generate_password)"
      PASSWORD_GENERATED=1
    fi
    return 0
  fi

  if [[ -z "${USERNAME}" ]]; then
    read -r -p "管理员账号（留空自动生成）: " USERNAME
  fi
  if [[ -z "${USERNAME}" ]]; then
    USERNAME="$(generate_username)"
    USERNAME_GENERATED=1
  fi

  if [[ -z "${PASSWORD}" && -n "${PASSWORD_FILE}" ]]; then
    [[ -r "${PASSWORD_FILE}" ]] || die "无法读取密码文件：${PASSWORD_FILE}"
    PASSWORD="$(<"${PASSWORD_FILE}")"
  fi
  if [[ -z "${PASSWORD}" ]]; then
    local first second
    read -r -s -p "管理员密码（留空自动生成，输入不显示）: " first || true
    printf '\n'
    if [[ -z "${first}" ]]; then
      PASSWORD="$(generate_password)"
      PASSWORD_GENERATED=1
    else
      read -r -s -p "确认管理员密码: " second || true
      printf '\n'
      [[ "${first}" == "${second}" ]] || die "两次输入的密码不一致。"
      PASSWORD="${first}"
    fi
  fi
}

choose_access_mode() {
  if [[ -n "${LISTEN_HOST}" ]]; then
    return 0
  fi
  [[ "${NON_INTERACTIVE}" == "0" ]] || die "非交互安装必须提供 --listen。"
  cat <<'MENU'

请选择面板访问方式：
  1. 仅本机访问（推荐，通过 SSH 隧道）
  2. 公网 HTTP 访问（不加密，存在安全风险）

MENU
  local choice
  read -r -p "请选择 [1-2，直接回车为 1]: " choice || choice="1"
  case "${choice}" in
    ""|1)
      LISTEN_HOST="127.0.0.1"
      ;;
    2)
      LISTEN_HOST="0.0.0.0"
      PUBLIC_HTTP=1
      warn "公网 HTTP 不会加密账号、密码和登录会话。"
      local confirm=""
      read -r -p "确认使用公网 HTTP？输入 YES 继续: " confirm || confirm=""
      [[ "${confirm}" == "YES" ]] || die "已取消公网 HTTP 安装。"
      ;;
    *) die "无效选项：${choice}" ;;
  esac
  read -r -p "面板端口 [8787]: " LISTEN_PORT || LISTEN_PORT="8787"
  LISTEN_PORT="${LISTEN_PORT:-8787}"
}

validate_access_mode() {
  [[ "${LISTEN_PORT}" =~ ^[0-9]+$ ]] || die "面板端口不合法：${LISTEN_PORT}"
  ((LISTEN_PORT >= 1024 && LISTEN_PORT <= 65535)) || die "面板端口必须在 1024-65535。"
  if [[ "${LISTEN_HOST}" != "127.0.0.1" && "${LISTEN_HOST}" != "::1" && "${LISTEN_HOST}" != "localhost" ]]; then
    [[ "${PUBLIC_HTTP}" == "1" ]] || die "非本机监听必须显式传入 --public-http。"
  fi
}

write_auth_file() {
  if [[ -f "${AUTH_FILE}" ]] && [[ -z "${USERNAME}" || -z "${PASSWORD}" ]]; then
    info "保留现有管理员凭据"
    return
  fi
  [[ -n "${USERNAME}" && -n "${PASSWORD}" ]] || die "管理员账号和密码不能为空。"
  [[ "${USERNAME}" =~ ^[A-Za-z0-9._-]{3,64}$ ]] \
    || die "管理员账号必须为 3-64 位字母、数字、点、下划线或短横线。"
  (( ${#PASSWORD} >= 12 )) || die "管理员密码至少需要 12 位。"
  install -d -m 0700 "${CONFIG_DIR}"
  local tmp
  tmp="$(mktemp "${CONFIG_DIR}/.auth.XXXXXX")"
  printf '%s\n%s\n' "${USERNAME}" "${PASSWORD}" \
    | "${PYTHON_BIN}" -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from server import hash_password
username = sys.stdin.readline().rstrip("\n")
password = sys.stdin.readline().rstrip("\n")
print(json.dumps(hash_password(password, username), ensure_ascii=False, indent=2))
' "${SOURCE_DIR}/web" >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${AUTH_FILE}"
}

write_config_file() {
  install -d -m 0700 "${CONFIG_DIR}"
  local tmp
  tmp="$(mktemp "${CONFIG_DIR}/.config.XXXXXX")"
  "${PYTHON_BIN}" -c '
import json, sys
host, port, public = sys.argv[1], int(sys.argv[2]), sys.argv[3] == "1"
print(json.dumps({
  "version": 1,
  "listen_host": host,
  "listen_port": port,
  "tls_mode": "http",
  "allow_insecure_http": public or host in ("127.0.0.1", "::1", "localhost"),
  "secure_cookie": False,
  "session_hours": 12
}, ensure_ascii=False, indent=2))
' "${LISTEN_HOST}" "${LISTEN_PORT}" "${PUBLIC_HTTP}" >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${CONFIG_FILE}"
}

install_dependencies() {
  if [[ "${SKIP_DEPS}" == "1" ]]; then
    return
  fi
  if ! command -v "${PYTHON_BIN}" >/dev/null 2>&1; then
    command -v apt-get >/dev/null 2>&1 || die "缺少 python3，且当前系统不支持 apt-get。"
    info "安装 Python 运行环境"
    apt-get update -y
    DEBIAN_FRONTEND=noninteractive apt-get install -y python3
  fi
  command -v curl >/dev/null 2>&1 || {
    command -v apt-get >/dev/null 2>&1 || die "缺少 curl。"
    DEBIAN_FRONTEND=noninteractive apt-get install -y curl
  }
}

install_files() {
  install -d -m 0755 "${WEB_INSTALL_DIR}" "${STATE_DIR}" "${LOG_DIR}"
  install_if_different "${SOURCE_DIR}/web/server.py" "${WEB_INSTALL_DIR}/server.py" 0755
  install_if_different "${SOURCE_DIR}/web/index.html" "${WEB_INSTALL_DIR}/index.html" 0644
  install_if_different "${SOURCE_DIR}/web/styles.css" "${WEB_INSTALL_DIR}/styles.css" 0644
  install_if_different "${SOURCE_DIR}/web/app.js" "${WEB_INSTALL_DIR}/app.js" 0644
  install_if_different "${SOURCE_DIR}/VERSION" "${INSTALL_ROOT}/VERSION" 0644
}

install_if_different() {
  local source="$1"
  local destination="$2"
  local mode="$3"
  if [[ -f "${destination}" ]] && cmp -s "${source}" "${destination}"; then
    return 0
  fi
  install -m "${mode}" "${source}" "${destination}"
}

write_service() {
  install -d -m 0755 "$(dirname "${SERVICE_FILE}")"
  local tmp
  tmp="$(mktemp "$(dirname "${SERVICE_FILE}")/.kp-web.service.XXXXXX")"
  cat >"${tmp}" <<SERVICE
[Unit]
Description=kp Web management panel
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
Group=root
WorkingDirectory=${WEB_INSTALL_DIR}
Environment=KP_WEB_CONFIG=${CONFIG_FILE}
Environment=KP_WEB_AUTH=${AUTH_FILE}
Environment=KP_WEB_JOB_DIR=${STATE_DIR}/jobs
Environment=KP_BIN=${KP_BIN}
Environment=PYTHONUNBUFFERED=1
ExecStart=${PYTHON_BIN} ${WEB_INSTALL_DIR}/server.py
Restart=on-failure
RestartSec=2s
NoNewPrivileges=true
PrivateTmp=true
UMask=0077

[Install]
WantedBy=multi-user.target
SERVICE
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${SERVICE_FILE}"
}

health_check() {
  for _ in $(seq 1 20); do
    if curl -fsS --max-time 2 "http://127.0.0.1:${LISTEN_PORT}/healthz" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.5
  done
  return 1
}

main() {
  parse_args "$@"
  require_root
  [[ "${SKIP_DEPS}" == "1" ]] || command -v flock >/dev/null 2>&1 || die "缺少 flock，请安装 util-linux。"
  [[ "${SKIP_DEPS}" == "1" ]] || acquire_kp_lock "${LOCK_FILE}" "${LOCK_TIMEOUT}"
  install_dependencies

  if [[ -f "${SERVICE_FILE}" ]] && systemctl is-active --quiet kp-web.service 2>/dev/null; then
    die "kp-web.service 已在运行。请先执行 sudo bash /usr/local/lib/kp/scripts/uninstall-web-panel.sh。"
  fi

  choose_access_mode
  validate_access_mode
  prompt_admin
  install_files
  write_auth_file
  write_config_file
  write_service
  if [[ "${SKIP_DEPS}" != "1" ]]; then
    systemctl daemon-reload
    systemctl enable --now kp-web.service
    health_check || die "面板启动后健康检查失败，请检查 journalctl -u kp-web.service。"
  fi

  echo
  echo "================ 安装完成 ================"
  echo "管理员账号：${USERNAME:-现有账号}"
  if [[ "${USERNAME_GENERATED}" == "1" || "${PASSWORD_GENERATED}" == "1" ]]; then
    echo "管理员密码：${PASSWORD}"
    echo "请立即保存以上凭据，关闭后无法再次查看明文密码。"
  elif [[ -n "${PASSWORD}" ]]; then
    echo "管理员密码：已按输入设置"
  else
    echo "管理员密码：沿用现有凭据"
  fi
  if [[ "${LISTEN_HOST}" == "0.0.0.0" || "${LISTEN_HOST}" == "::" ]]; then
    echo "访问地址：http://<服务器公网IP>:${LISTEN_PORT}"
    echo "警告：当前为公网 HTTP 模式，账号密码不会加密传输。"
  else
    echo "本机地址：http://127.0.0.1:${LISTEN_PORT}"
    echo "远程访问建议：ssh -L ${LISTEN_PORT}:127.0.0.1:${LISTEN_PORT} 用户@服务器"
  fi
  echo "服务管理：systemctl status kp-web.service"
  echo "=========================================="
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
