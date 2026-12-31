#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
set -Eeuo pipefail
umask 077

# 卸载 deploy-nginx-proxy-stack.sh 部署的节点。
#
# 用法：
#   sudo bash uninstall-nginx-xhttp-reality.sh
#   sudo bash uninstall-nginx-xhttp-reality.sh --mode xhttp --yes
#   sudo bash uninstall-nginx-xhttp-reality.sh --mode reality --yes
#   sudo bash uninstall-nginx-xhttp-reality.sh --mode xhttp-reality --yes
#   sudo bash uninstall-nginx-xhttp-reality.sh --mode anytls --yes
#   sudo bash uninstall-nginx-xhttp-reality.sh --mode all --yes
#
# 可选：
#   --purge-cert      删除对应域名的 Let's Encrypt 证书
#   --purge-site      删除对应域名的静态站目录
#   --purge-xray      全部卸载时同时删除 /usr/local/bin/xray
#   --purge-sing-box  全部卸载时同时删除 /usr/local/bin/sing-box

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${STATE_DIR:-/etc/nginx-proxy-stack}"
STATE_FILE="${STATE_FILE:-${STATE_DIR}/state.json}"
BACKUP_ROOT="${BACKUP_ROOT:-/root/proxy-stack-uninstall-backups}"
CLIENT_DIR="${CLIENT_DIR:-/root/proxy-stack-clients}"
WEB_ROOT="${WEB_ROOT:-/var/www}"
NGINX_CONF="${NGINX_CONF:-/etc/nginx/nginx.conf}"
NGINX_SITES_AVAILABLE="${NGINX_SITES_AVAILABLE:-/etc/nginx/sites-available}"
NGINX_SITES_ENABLED="${NGINX_SITES_ENABLED:-/etc/nginx/sites-enabled}"
NGINX_STREAM_DIR="${NGINX_STREAM_DIR:-/etc/nginx/proxy-stack}"
NGINX_STREAM_FILE="${NGINX_STREAM_FILE:-${NGINX_STREAM_DIR}/stream.conf}"
XRAY_CONFIG="${XRAY_CONFIG:-/usr/local/etc/xray/proxy-stack.json}"
XRAY_SERVICE_NAME="${XRAY_SERVICE_NAME:-xray-proxy-stack}"
XRAY_SERVICE_FILE="${XRAY_SERVICE_FILE:-/etc/systemd/system/${XRAY_SERVICE_NAME}.service}"
XRAY_BIN="${XRAY_BIN:-/usr/local/bin/xray}"
SING_BOX_CONFIG_DIR="${SING_BOX_CONFIG_DIR:-/usr/local/etc/sing-box}"
SING_BOX_CONFIG="${SING_BOX_CONFIG:-${SING_BOX_CONFIG_DIR}/anytls.json}"
SING_BOX_SERVICE_NAME="${SING_BOX_SERVICE_NAME:-sing-box-anytls}"
SING_BOX_SERVICE_FILE="${SING_BOX_SERVICE_FILE:-/etc/systemd/system/${SING_BOX_SERVICE_NAME}.service}"
SING_BOX_SERVICE_DROPIN_DIR="${SING_BOX_SERVICE_DROPIN_DIR:-${SING_BOX_SERVICE_FILE}.d}"
SING_BOX_BIN="${SING_BOX_BIN:-/usr/local/bin/sing-box}"
SING_BOX_CERT_DIR="${SING_BOX_CERT_DIR:-/etc/sing-box/anytls}"
SNELL_BIN="${SNELL_BIN:-/usr/local/bin/snell-server}"
SNELL_CONFIG_DIR="${SNELL_CONFIG_DIR:-/etc/snell}"
SNELL_CONFIG="${SNELL_CONFIG:-${SNELL_CONFIG_DIR}/snell-server.conf}"
SNELL_SERVICE_NAME="${SNELL_SERVICE_NAME:-snell-server}"
SNELL_SERVICE_FILE="${SNELL_SERVICE_FILE:-/etc/systemd/system/${SNELL_SERVICE_NAME}.service}"
NAIVE_BIN="${NAIVE_BIN:-/usr/local/bin/naive-server}"
NAIVE_CONFIG_DIR="${NAIVE_CONFIG_DIR:-/etc/naiveproxy}"
NAIVE_CONFIG="${NAIVE_CONFIG:-${NAIVE_CONFIG_DIR}/server.json}"
NAIVE_SERVICE_NAME="naiveproxy"
NAIVE_SERVICE_FILE="/etc/systemd/system/${NAIVE_SERVICE_NAME}.service"
CADDY_BIN="${CADDY_BIN:-/usr/local/bin/caddy-naive}"
CADDY_CONFIG_DIR="${CADDY_CONFIG_DIR:-/etc/caddy-naive}"
CADDY_CONFIG="${CADDY_CONFIG:-${CADDY_CONFIG_DIR}/Caddyfile}"
CADDY_SERVICE_NAME="caddy-naive"
CADDY_SERVICE_FILE="/etc/systemd/system/${CADDY_SERVICE_NAME}.service"
CERT_HOOK="${CERT_HOOK:-/etc/letsencrypt/renewal-hooks/deploy/10-proxy-stack-reload-nginx.sh}"
DEPLOY_SCRIPT="${DEPLOY_SCRIPT:-${SCRIPT_DIR}/deploy-nginx-proxy-stack.sh}"
VERSION_FILE="${KP_VERSION_FILE:-}"
LOCK_FILE="${KP_LOCK_FILE:-/run/kp-proxy-stack.lock}"
LOCK_TIMEOUT="${KP_LOCK_TIMEOUT:-30}"

MODE="${MODE:-}"
ASSUME_YES="${ASSUME_YES:-0}"
PURGE_CERT="${PURGE_CERT:-0}"
PURGE_SITE="${PURGE_SITE:-0}"
PURGE_XRAY="${PURGE_XRAY:-0}"
PURGE_SING_BOX="${PURGE_SING_BOX:-0}"
PURGE_SNELL="${PURGE_SNELL:-0}"
PURGE_NAIVE="${PURGE_NAIVE:-0}"
BACKUP_KEEP="${BACKUP_KEEP:-10}"
BACKUP_DIR=""
UNINSTALL_TX_ACTIVE=0
UNINSTALL_COMMITTED=0
XHTTP_DOMAIN=""
REALITY_DOMAIN=""
XHTTP_REALITY_DOMAIN=""
ANYTLS_DOMAIN=""
SNELL_HOST=""
SNELL_PORT=""
NAIVE_DOMAIN=""

info() { printf '==> %s\n' "$*"; }
warn() { printf '警告：%s\n' "$*" >&2; }
die() { printf '错误：%s\n' "$*" >&2; exit 1; }

# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
if [[ -z "${VERSION_FILE}" ]]; then
  VERSION_FILE="$(kp_find_version_file "${SCRIPT_DIR}" || true)"
fi

usage() {
  cat <<'USAGE'
卸载 XHTTP / REALITY / XHTTP + REALITY / AnyTLS / Snell / NaiveProxy 节点。

交互模式：
  sudo bash uninstall-nginx-xhttp-reality.sh

指定模式：
  sudo bash uninstall-nginx-xhttp-reality.sh --mode xhttp --yes
  sudo bash uninstall-nginx-xhttp-reality.sh --mode reality --yes
  sudo bash uninstall-nginx-xhttp-reality.sh --mode xhttp-reality --yes
  sudo bash uninstall-nginx-xhttp-reality.sh --mode anytls --yes
  sudo bash uninstall-nginx-xhttp-reality.sh --mode snell --yes
  sudo bash uninstall-nginx-xhttp-reality.sh --mode naiveproxy --yes
  sudo bash uninstall-nginx-xhttp-reality.sh --mode all --yes

参数：
  --mode xhttp|reality|xhttp-reality|anytls|snell|naiveproxy|all
  -y, --yes
  --purge-cert
  --purge-site
  --purge-xray
  --purge-sing-box
  --purge-snell
  --purge-naive
  --version
  -h, --help

默认行为：
  - 删除选中节点的 Nginx、Xray/sing-box/Snell 状态和客户端配置
  - 删除节点后自动重建剩余节点配置并重载服务
  - 全部卸载时停止并移除 xray-proxy-stack.service、sing-box-anytls.service、snell-server.service 及其 drop-in
  - 保留证书、静态站和内核二进制，除非指定 purge 参数
  - 删除前备份到 /root/proxy-stack-uninstall-backups
  - 部分卸载重建失败时自动恢复到卸载前配置
USAGE
}

parse_args() {
  while (($#)); do
    case "$1" in
      --mode)
        (($# >= 2)) || die "--mode 缺少参数。"
        MODE="$2"
        shift 2
        ;;
      -y|--yes)
        ASSUME_YES=1
        shift
        ;;
      --purge-cert)
        PURGE_CERT=1
        shift
        ;;
      --purge-site)
        PURGE_SITE=1
        shift
        ;;
      --purge-xray)
        PURGE_XRAY=1
        shift
        ;;
      --purge-sing-box)
        PURGE_SING_BOX=1
        shift
        ;;
      --purge-snell)
        PURGE_SNELL=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      --version)
        printf 'kp %s\n' "$(kp_read_version "${VERSION_FILE}")"
        exit 0
        ;;
      *)
        die "未知参数：$1"
        ;;
    esac
  done
}

require_root() {
  [[ "${EUID}" -eq 0 ]] || die "请以 root 运行：sudo bash ${BASH_SOURCE[0]}"
}

require_tools() {
  command -v jq >/dev/null 2>&1 || die "未安装 jq。"
  command -v python3 >/dev/null 2>&1 || die "未安装 python3。"
  command -v flock >/dev/null 2>&1 || die "未安装 flock，请安装 util-linux。"
  command -v systemctl >/dev/null 2>&1 || die "当前系统没有 systemd。"
  if ! [[ "${WEB_ROOT}" =~ ^/[A-Za-z0-9._/-]+$ ]] || ! absolute_path_is_safe "${WEB_ROOT}"; then
    die "WEB_ROOT 路径不合法：${WEB_ROOT}"
  fi
  [[ "${BACKUP_KEEP}" =~ ^[1-9][0-9]*$ ]] || die "BACKUP_KEEP 必须是正整数。"
}

preflight_uninstall() {
  local needs_rebuild=0 candidate
  if [[ "${MODE}" != "all" && "${MODE}" != "snell" && "${MODE}" != "naiveproxy" ]]; then
    for candidate in xhttp reality xhttp-reality anytls; do
      [[ "${candidate}" == "${MODE}" ]] && continue
      if state_has "${candidate}"; then
        needs_rebuild=1
        break
      fi
    done
  fi
  case "${MODE}" in
    xhttp|reality|xhttp-reality|anytls)
      command -v nginx >/dev/null 2>&1 || die "未安装 nginx。"
      ;;
  esac
  if ((needs_rebuild == 1)); then
    [[ -f "${DEPLOY_SCRIPT}" ]] \
      || die "找不到部署脚本 ${DEPLOY_SCRIPT}，为避免删除后无法重建剩余节点，卸载已取消。"
    [[ -f "${SCRIPT_DIR}/lib/common.sh" && -f "${SCRIPT_DIR}/lib/static-site.sh" ]] \
      || die "部署脚本依赖不完整，为避免卸载后无法重建剩余节点，卸载已取消。"
  fi
  if [[ "${PURGE_CERT}" == "1" ]] && ! command -v certbot >/dev/null 2>&1; then
    die "指定了 --purge-cert，但未找到 certbot。"
  fi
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

choose_mode() {
  local choice
  cat <<'MENU'
请选择要卸载的节点
  1. 卸载 XHTTP
  2. 卸载 REALITY
  3. 卸载 AnyTLS
  4. 卸载 XHTTP + REALITY
  5. 卸载 Snell
  6. 卸载 NaiveProxy
  7. 全部卸载
  8. 退出
MENU
  read -r -p "请输入选项 [1-8]: " choice
  case "${choice}" in
    1) MODE="xhttp" ;;
    2) MODE="reality" ;;
    3) MODE="anytls" ;;
    4) MODE="xhttp-reality" ;;
    5) MODE="snell" ;;
    6) MODE="naiveproxy" ;;
    7) MODE="all" ;;
    8) exit 0 ;;
    *) die "无效选项：${choice}" ;;
  esac
}

validate_mode() {
  case "${MODE}" in
    xhttp|reality|xhttp-reality|anytls|snell|naiveproxy|all) ;;
    *) die "--mode 只能是 xhttp、reality、xhttp-reality、anytls、snell、naiveproxy 或 all。" ;;
  esac
}

state_protocol_key() {
  case "$1" in
    xhttp-reality|xhttp_reality) printf 'xhttp_reality' ;;
    *) printf '%s' "$1" ;;
  esac
}

state_has() {
  local protocol="$1" state_key
  state_key="$(state_protocol_key "${protocol}")"
  [[ -f "${STATE_FILE}" ]] || return 1
  [[ "$(jq -r --arg p "${state_key}" '.[$p] != null' "${STATE_FILE}" 2>/dev/null)" == "true" ]]
}

state_domain() {
  local protocol="$1" state_key
  state_key="$(state_protocol_key "${protocol}")"
  [[ -f "${STATE_FILE}" ]] || return 0
  jq -r --arg p "${state_key}" '.[$p].domain // empty' "${STATE_FILE}" 2>/dev/null || true
}

validate_domain() {
  [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]
}

resolve_targets() {
  if [[ "${MODE}" == "all" || "${MODE}" == "xhttp" ]]; then
    XHTTP_DOMAIN="$(state_domain xhttp)"
  fi
  if [[ "${MODE}" == "all" || "${MODE}" == "reality" ]]; then
    REALITY_DOMAIN="$(state_domain reality)"
  fi
  if [[ "${MODE}" == "all" || "${MODE}" == "xhttp-reality" ]]; then
    XHTTP_REALITY_DOMAIN="$(state_domain xhttp-reality)"
  fi
  if [[ "${MODE}" == "all" || "${MODE}" == "anytls" ]]; then
    ANYTLS_DOMAIN="$(state_domain anytls)"
  fi
  if [[ "${MODE}" == "all" || "${MODE}" == "snell" ]] && state_has snell; then
    SNELL_HOST="$(jq -r '.snell.host // empty' "${STATE_FILE}")"
    SNELL_PORT="$(jq -r '.snell.port // empty' "${STATE_FILE}")"
  fi
  if [[ "${MODE}" == "all" || "${MODE}" == "naiveproxy" ]] && state_has naiveproxy; then
    NAIVE_DOMAIN="$(jq -r '.naiveproxy.domain // empty' "${STATE_FILE}")"
      fi

  if [[ -n "${XHTTP_DOMAIN}" ]]; then
    validate_domain "${XHTTP_DOMAIN}" || die "状态文件中的 XHTTP 域名不合法。"
  fi
  if [[ -n "${REALITY_DOMAIN}" ]]; then
    validate_domain "${REALITY_DOMAIN}" || die "状态文件中的 REALITY 域名不合法。"
  fi
  if [[ -n "${XHTTP_REALITY_DOMAIN}" ]]; then
    validate_domain "${XHTTP_REALITY_DOMAIN}" || die "状态文件中的 XHTTP + REALITY 域名不合法。"
  fi
  if [[ -n "${ANYTLS_DOMAIN}" ]]; then
    validate_domain "${ANYTLS_DOMAIN}" || die "状态文件中的 AnyTLS 域名不合法。"
  fi
  if [[ -n "${NAIVE_DOMAIN}" ]]; then
    validate_domain "${NAIVE_DOMAIN}" || die "状态文件中的 NaiveProxy 域名不合法。"
  fi
}

confirm_removal() {
  ((ASSUME_YES == 1)) && return 0
  [[ -t 0 ]] || die "非交互执行必须添加 --yes。"
  local answer
  printf '将卸载：%s\n' "${MODE}"
  [[ -n "${XHTTP_DOMAIN}" ]] && printf '  XHTTP:   %s\n' "${XHTTP_DOMAIN}"
  [[ -n "${REALITY_DOMAIN}" ]] && printf '  REALITY: %s\n' "${REALITY_DOMAIN}"
  [[ -n "${XHTTP_REALITY_DOMAIN}" ]] && printf '  XHTTP+REALITY: %s\n' "${XHTTP_REALITY_DOMAIN}"
  [[ -n "${ANYTLS_DOMAIN}" ]] && printf '  AnyTLS:  %s\n' "${ANYTLS_DOMAIN}"
  [[ -n "${SNELL_HOST}" ]] && printf '  Snell:   %s:%s\n' "${SNELL_HOST}" "${SNELL_PORT}"
  [[ "${PURGE_CERT}" == "1" ]] && printf '  同时删除证书\n'
  [[ "${PURGE_SITE}" == "1" ]] && printf '  同时删除静态站目录\n'
  [[ "${PURGE_XRAY}" == "1" ]] && printf '  同时删除 Xray 二进制\n'
  read -r -p '输入 REMOVE 确认卸载: ' answer
  [[ "${answer}" == "REMOVE" ]] || die "已取消。"
}

create_backup() {
  local stamp file domain site_root
  stamp="$(date +%Y%m%d-%H%M%S)"
  install -d -m 0700 "${BACKUP_ROOT}"
  BACKUP_DIR="$(mktemp -d "${BACKUP_ROOT}/${stamp}.XXXXXX")"
  install -d -m 0700 \
    "${BACKUP_DIR}/nginx/sites-available" \
    "${BACKUP_DIR}/nginx/sites-enabled" \
    "${BACKUP_DIR}/xray" \
    "${BACKUP_DIR}/snell" \
    "${BACKUP_DIR}/naive" \
    "${BACKUP_DIR}/clients" \
    "${BACKUP_DIR}/static-sites"

  [[ -f "${STATE_FILE}" ]] && cp -a "${STATE_FILE}" "${BACKUP_DIR}/state.json"
  [[ -f "${NGINX_CONF}" ]] && cp -a "${NGINX_CONF}" "${BACKUP_DIR}/nginx/nginx.conf"
  [[ -d "${NGINX_STREAM_DIR}" ]] && cp -a "${NGINX_STREAM_DIR}" "${BACKUP_DIR}/nginx/"
  [[ -f "${XRAY_CONFIG}" ]] && cp -a "${XRAY_CONFIG}" "${BACKUP_DIR}/xray/"
  [[ -f "${XRAY_SERVICE_FILE}" ]] && cp -a "${XRAY_SERVICE_FILE}" "${BACKUP_DIR}/xray/"
  [[ -f "${SING_BOX_CONFIG}" ]] && cp -a "${SING_BOX_CONFIG}" "${BACKUP_DIR}/xray/"
  [[ -f "${SING_BOX_SERVICE_FILE}" ]] && cp -a "${SING_BOX_SERVICE_FILE}" "${BACKUP_DIR}/xray/"
  [[ -f "${SNELL_CONFIG}" ]] && cp -a "${SNELL_CONFIG}" "${BACKUP_DIR}/snell/server.conf"
  [[ -f "${SNELL_SERVICE_FILE}" ]] && cp -a "${SNELL_SERVICE_FILE}" "${BACKUP_DIR}/snell/snell-server.service"
  [[ -f "${NAIVE_CONFIG}" ]] && cp -a "${NAIVE_CONFIG}" "${BACKUP_DIR}/naive/server.json"
  [[ -f "${NAIVE_SERVICE_FILE}" ]] && cp -a "${NAIVE_SERVICE_FILE}" "${BACKUP_DIR}/naive/naiveproxy.service"
  [[ -f "${CADDY_CONFIG}" ]] && cp -a "${CADDY_CONFIG}" "${BACKUP_DIR}/naive/Caddyfile"
  [[ -f "${CADDY_SERVICE_FILE}" ]] && cp -a "${CADDY_SERVICE_FILE}" "${BACKUP_DIR}/naive/caddy-naive.service"
  [[ -d "${SING_BOX_SERVICE_DROPIN_DIR}" ]] && cp -a "${SING_BOX_SERVICE_DROPIN_DIR}" "${BACKUP_DIR}/xray/"
  [[ -d "${SING_BOX_CERT_DIR}" ]] && cp -a "${SING_BOX_CERT_DIR}" "${BACKUP_DIR}/xray/sing-box-certs"
  [[ -f "${CERT_HOOK}" ]] && cp -a "${CERT_HOOK}" "${BACKUP_DIR}/cert-hook.sh"

  shopt -s nullglob
  for file in "${NGINX_SITES_AVAILABLE}"/proxy-stack-*; do
    cp -a "${file}" "${BACKUP_DIR}/nginx/sites-available/"
  done
  for file in "${NGINX_SITES_ENABLED}"/proxy-stack-*; do
    cp -a "${file}" "${BACKUP_DIR}/nginx/sites-enabled/"
  done
  for file in "${CLIENT_DIR}"/*; do
    cp -a "${file}" "${BACKUP_DIR}/clients/" 2>/dev/null || true
  done
  shopt -u nullglob

  if [[ "${PURGE_SITE}" == "1" ]]; then
    for domain in "${XHTTP_DOMAIN}" "${REALITY_DOMAIN}" "${XHTTP_REALITY_DOMAIN}" "${ANYTLS_DOMAIN}" "${NAIVE_DOMAIN}"; do
      [[ -n "${domain}" ]] || continue
      site_root="${WEB_ROOT}/${domain}"
      [[ -d "${site_root}" ]] || continue
      cp -a -- "${site_root}" "${BACKUP_DIR}/static-sites/${domain}"
    done
  fi
  prune_backups
  info "卸载前配置已备份到 ${BACKUP_DIR}"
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

restore_uninstall_backup() {
  local file site domain stream_backup xray_config_backup xray_service_backup
  local sing_box_config_backup sing_box_service_backup dropin_backup
  stream_backup="${NGINX_STREAM_DIR##*/}"
  xray_config_backup="${XRAY_CONFIG##*/}"
  xray_service_backup="${XRAY_SERVICE_FILE##*/}"
  sing_box_config_backup="${SING_BOX_CONFIG##*/}"
  sing_box_service_backup="${SING_BOX_SERVICE_FILE##*/}"
  dropin_backup="${SING_BOX_SERVICE_DROPIN_DIR##*/}"

  warn "卸载失败，正在从 ${BACKUP_DIR} 恢复卸载前配置。"
  if command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now "${XRAY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl disable --now "${SING_BOX_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl disable --now "${CADDY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl disable --now "${NAIVE_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  fi

  restore_file_from_backup "${BACKUP_DIR}/nginx/nginx.conf" "${NGINX_CONF}"
  rm -rf -- "${NGINX_STREAM_DIR}"
  if [[ -d "${BACKUP_DIR}/nginx/${stream_backup}" ]]; then
    cp -a "${BACKUP_DIR}/nginx/${stream_backup}" "${NGINX_STREAM_DIR}"
  fi

  rm -f "${NGINX_SITES_AVAILABLE}"/proxy-stack-* "${NGINX_SITES_ENABLED}"/proxy-stack-*
  shopt -s nullglob
  for file in "${BACKUP_DIR}/nginx/sites-available"/proxy-stack-*; do
    cp -a "${file}" "${NGINX_SITES_AVAILABLE}/"
  done
  for file in "${BACKUP_DIR}/nginx/sites-enabled"/proxy-stack-*; do
    cp -a "${file}" "${NGINX_SITES_ENABLED}/"
  done
  shopt -u nullglob

  restore_file_from_backup "${BACKUP_DIR}/xray/${xray_config_backup}" "${XRAY_CONFIG}"
  restore_file_from_backup "${BACKUP_DIR}/xray/${xray_service_backup}" "${XRAY_SERVICE_FILE}"
  restore_file_from_backup "${BACKUP_DIR}/xray/${sing_box_config_backup}" "${SING_BOX_CONFIG}"
  restore_file_from_backup "${BACKUP_DIR}/xray/${sing_box_service_backup}" "${SING_BOX_SERVICE_FILE}"
  rm -rf -- "${SING_BOX_SERVICE_DROPIN_DIR}"
  if [[ -d "${BACKUP_DIR}/xray/${dropin_backup}" ]]; then
    cp -a "${BACKUP_DIR}/xray/${dropin_backup}" "${SING_BOX_SERVICE_DROPIN_DIR}"
  fi
  rm -rf -- "${SING_BOX_CERT_DIR}"
  if [[ -d "${BACKUP_DIR}/xray/sing-box-certs" ]]; then
    cp -a "${BACKUP_DIR}/xray/sing-box-certs" "${SING_BOX_CERT_DIR}"
  fi
  restore_file_from_backup "${BACKUP_DIR}/cert-hook.sh" "${CERT_HOOK}"

  rm -rf -- "${CLIENT_DIR}"
  install -d -m 0700 "${CLIENT_DIR}"
  shopt -s nullglob
  for file in "${BACKUP_DIR}/clients"/*; do
    cp -a "${file}" "${CLIENT_DIR}/"
  done
  shopt -u nullglob

  shopt -s nullglob
  for site in "${BACKUP_DIR}/static-sites"/*; do
    domain="${site##*/}"
    validate_domain "${domain}" || die "备份中的静态站域名不合法：${domain}"
    rm -rf -- "${WEB_ROOT:?}/${domain}"
    cp -a -- "${site}" "${WEB_ROOT}/${domain}"
  done
  shopt -u nullglob

  restore_file_from_backup "${BACKUP_DIR}/state.json" "${STATE_FILE}"
  restore_file_from_backup "${BACKUP_DIR}/snell/server.conf" "${SNELL_CONFIG}"
  restore_file_from_backup "${BACKUP_DIR}/snell/snell-server.service" "${SNELL_SERVICE_FILE}"
  restore_file_from_backup "${BACKUP_DIR}/naive/server.json" "${NAIVE_CONFIG}"
  restore_file_from_backup "${BACKUP_DIR}/naive/naiveproxy.service" "${NAIVE_SERVICE_FILE}"
  restore_file_from_backup "${BACKUP_DIR}/naive/Caddyfile" "${CADDY_CONFIG}"
  restore_file_from_backup "${BACKUP_DIR}/naive/caddy-naive.service" "${CADDY_SERVICE_FILE}"

  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    if [[ -f "${STATE_FILE}" ]] && jq -e '.snell != null' "${STATE_FILE}" >/dev/null 2>&1; then
      systemctl enable "${SNELL_SERVICE_NAME}.service" >/dev/null 2>&1 || true
      systemctl restart "${SNELL_SERVICE_NAME}.service" >/dev/null 2>&1 \
        || warn "旧 Snell 服务恢复失败。"
    fi
    if [[ -f "${STATE_FILE}" ]] && jq -e '.xhttp != null or .reality != null or .xhttp_reality != null' "${STATE_FILE}" >/dev/null 2>&1; then
      systemctl enable "${XRAY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
      systemctl restart "${XRAY_SERVICE_NAME}.service" >/dev/null 2>&1 \
        || warn "旧 Xray 服务恢复失败。"
    fi
    if [[ -f "${STATE_FILE}" ]] && jq -e '.anytls != null' "${STATE_FILE}" >/dev/null 2>&1; then
      systemctl enable "${SING_BOX_SERVICE_NAME}.service" >/dev/null 2>&1 || true
      systemctl restart "${SING_BOX_SERVICE_NAME}.service" >/dev/null 2>&1 \
        || warn "旧 sing-box 服务恢复失败。"
    fi
  fi

  if command -v nginx >/dev/null 2>&1; then
    if nginx -t >/dev/null 2>&1; then
      systemctl reload nginx >/dev/null 2>&1 || systemctl restart nginx >/dev/null 2>&1 \
        || warn "旧 Nginx 配置恢复后重载失败。"
    else
      warn "旧 Nginx 配置恢复后未通过 nginx -t，请立即检查 ${BACKUP_DIR}。"
    fi
  fi
  warn "卸载前配置回滚完成；备份仍保留在 ${BACKUP_DIR}。"
}

watch_uninstall_exit() {
  local rc=$?
  trap - EXIT
  set +e
  if ((rc != 0 && UNINSTALL_TX_ACTIVE == 1 && UNINSTALL_COMMITTED == 0)); then
    restore_uninstall_backup
  fi
  exit "${rc}"
}

remove_site_config() {
  local protocol="$1"
  local domain="$2"
  [[ -n "${domain}" ]] || return 0
  rm -f \
    "${NGINX_SITES_ENABLED}/proxy-stack-${protocol}-${domain}.conf" \
    "${NGINX_SITES_AVAILABLE}/proxy-stack-${protocol}-${domain}.conf"
}

remove_clients() {
  local protocol="$1"
  local domain="$2"
  [[ -n "${domain}" ]] || return 0
  rm -f \
    "${CLIENT_DIR}/${protocol}-${domain}.yaml" \
    "${CLIENT_DIR}/${protocol}-${domain}.uri" \
    "${CLIENT_DIR}/${protocol}-${domain}.surge" \
    "${CLIENT_DIR}/${protocol}-${domain}.json"
}

purge_certificate() {
  local domain="$1"
  [[ "${PURGE_CERT}" == "1" && -n "${domain}" ]] || return 0
  if command -v certbot >/dev/null 2>&1; then
    info "删除证书 ${domain}"
    certbot delete --cert-name "${domain}" --non-interactive || warn "证书 ${domain} 删除失败或不存在。"
  fi
}

purge_static_site() {
  local domain="$1"
  [[ "${PURGE_SITE}" == "1" && -n "${domain}" ]] || return 0
  validate_domain "${domain}" || die "拒绝删除非法站点域名：${domain}"
  info "删除静态站 ${WEB_ROOT}/${domain}"
  rm -rf -- "${WEB_ROOT:?}/${domain}"
}

update_state_after_removal() {
  local tmp
  tmp="$(mktemp "${STATE_DIR}/.state.remove.XXXXXX")"
  jq \
    --arg mode "${MODE}" \
    'if $mode == "all" then .xhttp = null | .reality = null | .xhttp_reality = null | .anytls = null | .snell = null | .naiveproxy = null
     elif $mode == "xhttp" then .xhttp = null
     elif $mode == "reality" then .reality = null
     elif $mode == "xhttp-reality" then .xhttp_reality = null
     elif $mode == "anytls" then .anytls = null
     elif $mode == "snell" then .snell = null
     elif $mode == "naiveproxy" then .naiveproxy = null
     else . end' \
    "${STATE_FILE}" >"${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${STATE_FILE}"
}

remaining_mode() {
  local has_x=0 has_r=0 has_xr=0 has_a=0 has_n=0
  state_has xhttp && has_x=1
  state_has reality && has_r=1
  state_has xhttp-reality && has_xr=1
  state_has anytls && has_a=1
  state_has naiveproxy && has_n=1
  if ((has_x == 1)); then
    printf 'xhttp'
  elif ((has_r == 1)); then
    printf 'reality'
  elif ((has_xr == 1)); then
    printf 'xhttp-reality'
  elif ((has_a == 1)); then
    printf 'anytls'
  elif ((has_n == 1)); then
    printf 'naiveproxy'
  fi
}

invoke_remaining_deployment() {
  local mode remaining_x remaining_r remaining_xr remaining_a
  mode="$(remaining_mode)"
  [[ -n "${mode}" ]] || return 1
  [[ -f "${DEPLOY_SCRIPT}" ]] || die "找不到部署脚本 ${DEPLOY_SCRIPT}，无法重建剩余节点。"

  remaining_x="$(state_domain xhttp)"
  remaining_r="$(state_domain reality)"
  remaining_xr="$(state_domain xhttp-reality)"
  remaining_a="$(state_domain anytls)"
  local -a args=(install --mode "${mode}" --no-install-cli)
  [[ -n "${remaining_x}" ]] && args+=(--xhttp-domain "${remaining_x}")
  [[ -n "${remaining_r}" ]] && args+=(--reality-domain "${remaining_r}")
  [[ -n "${remaining_xr}" ]] && args+=(--xhttp-reality-domain "${remaining_xr}")
  [[ -n "${remaining_a}" ]] && args+=(--anytls-domain "${remaining_a}")

  info "重建剩余节点配置：${mode}"
  KP_LOCK_HELD=1 SKIP_CERT_DRY_RUN=1 bash "${DEPLOY_SCRIPT}" "${args[@]}"
}

remove_anytls_runtime() {
  if command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now "${SING_BOX_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  fi
  rm -f "${SING_BOX_SERVICE_FILE}" "${SING_BOX_CONFIG}"
  rm -f "${CADDY_SERVICE_FILE}" "${CADDY_CONFIG}" "${NAIVE_SERVICE_FILE}" "${NAIVE_CONFIG}"
  rm -rf -- "${SING_BOX_SERVICE_DROPIN_DIR}" "${SING_BOX_CERT_DIR}"
  rmdir "${SING_BOX_CONFIG_DIR}" 2>/dev/null || true
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload
    systemctl reset-failed "${SING_BOX_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl reset-failed "${NAIVE_SERVICE_NAME}.service" "${CADDY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  fi
}

remove_snell_runtime() {
  if command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now "${SNELL_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  fi
  rm -f "${SNELL_SERVICE_FILE}" "${SNELL_CONFIG}"
  rmdir "${SNELL_CONFIG_DIR}" 2>/dev/null || true
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload
    systemctl reset-failed "${SNELL_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  fi
}

remove_naive_runtime() {
  if command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now "${CADDY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl disable --now "${NAIVE_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  fi
  rm -f "${CADDY_SERVICE_FILE}" "${CADDY_CONFIG}" "${NAIVE_SERVICE_FILE}" "${NAIVE_CONFIG}"
  rmdir "${CADDY_CONFIG_DIR}" "${NAIVE_CONFIG_DIR}" 2>/dev/null || true
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload
    systemctl reset-failed "${CADDY_SERVICE_NAME}.service" "${NAIVE_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  fi
}

remove_stream_include() {
  [[ -f "${NGINX_CONF}" ]] || return 0
  python3 - "${NGINX_CONF}" "${NGINX_STREAM_FILE}" <<'PY'
import re
import sys
from pathlib import Path
path = Path(sys.argv[1])
include_path = sys.argv[2]
text = path.read_text(encoding="utf-8")
text = re.sub(
    r"\n# BEGIN proxy-stack managed stream include\n"
    r"include " + re.escape(include_path) + r";\n"
    r"# END proxy-stack managed stream include\n",
    "\n",
    text,
)
path.write_text(text, encoding="utf-8")
PY
}

full_uninstall() {
  local keep_snell="${1:-0}"
  info "停止并移除 Xray、sing-box 和 NaiveProxy 服务"
  if command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now "${XRAY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl disable --now "${SING_BOX_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl disable --now "${CADDY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl disable --now "${NAIVE_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl disable --now nginx >/dev/null 2>&1 || true
  fi
  rm -f "${XRAY_SERVICE_FILE}" "${XRAY_CONFIG}"
  rm -f "${SING_BOX_SERVICE_FILE}" "${SING_BOX_CONFIG}"
  rm -rf -- "${SING_BOX_SERVICE_DROPIN_DIR}" "${SING_BOX_CERT_DIR}"
  rmdir "${SING_BOX_CONFIG_DIR}" 2>/dev/null || true
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload
    systemctl reset-failed "${SING_BOX_SERVICE_NAME}.service" >/dev/null 2>&1 || true
    systemctl reset-failed "${NAIVE_SERVICE_NAME}.service" "${CADDY_SERVICE_NAME}.service" >/dev/null 2>&1 || true
  fi
  if ((keep_snell == 0)); then
    remove_snell_runtime
  fi

  info "移除 Nginx 分流和站点配置"
  remove_stream_include
  rm -f "${NGINX_STREAM_FILE}"
  rmdir "${NGINX_STREAM_DIR}" 2>/dev/null || true

  shopt -s nullglob
  local file
  for file in "${NGINX_SITES_ENABLED}"/proxy-stack-* "${NGINX_SITES_AVAILABLE}"/proxy-stack-*; do
    rm -f "${file}"
  done
  shopt -u nullglob

  rm -f "${CERT_HOOK}"
  if ((keep_snell == 1)); then
    shopt -s nullglob
    for file in "${CLIENT_DIR}"/*; do
      case "${file##*/}" in
        snell-*) continue ;;
      esac
      rm -f "${file}"
    done
    shopt -u nullglob
  else
    shopt -s nullglob
    for file in "${CLIENT_DIR}"/*; do
      rm -f "${file}"
    done
    shopt -u nullglob
    rmdir "${CLIENT_DIR}" 2>/dev/null || true
    rm -f "${STATE_FILE}"
  fi

  if command -v nginx >/dev/null 2>&1 && [[ -f "${NGINX_CONF}" ]]; then
    nginx -t
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet nginx; then
      systemctl reload nginx
    fi
  fi
}

main() {
  parse_args "$@"
  require_root
  require_tools

  if [[ -z "${MODE}" ]]; then
    (($# == 0)) || die "非交互指定参数时必须提供 --mode。"
    choose_mode
  fi
  validate_mode
  acquire_kp_lock "${LOCK_FILE}" "${LOCK_TIMEOUT}"
  trap watch_uninstall_exit EXIT

  if [[ ! -f "${STATE_FILE}" ]]; then
    if [[ "${MODE}" == "all" ]]; then
      warn "未找到状态文件，将按全部卸载流程清理残留配置。"
    else
      info "未找到状态文件，${MODE} 未安装，无需卸载。"
      return 0
    fi
  fi

  resolve_targets
  local needed=0 remaining full_teardown=0
  if [[ "${MODE}" == "all" ]]; then
    needed=1
  elif [[ "${MODE}" == "xhttp" ]] && state_has xhttp; then
    needed=1
  elif [[ "${MODE}" == "reality" ]] && state_has reality; then
    needed=1
  elif [[ "${MODE}" == "xhttp-reality" ]] && state_has xhttp-reality; then
    needed=1
  elif [[ "${MODE}" == "anytls" ]] && state_has anytls; then
    needed=1
  elif [[ "${MODE}" == "snell" ]] && state_has snell; then
    needed=1
  elif [[ "${MODE}" == "naiveproxy" ]] && state_has naiveproxy; then
    needed=1
  fi

  if ((needed == 0)); then
    info "${MODE} 节点未安装，无需卸载。"
    return 0
  fi

  preflight_uninstall
  confirm_removal
  create_backup
  UNINSTALL_TX_ACTIVE=1

  if [[ "${MODE}" == "xhttp" || "${MODE}" == "all" ]]; then
    remove_site_config xhttp "${XHTTP_DOMAIN}"
    remove_clients xhttp "${XHTTP_DOMAIN}"
  fi
  if [[ "${MODE}" == "reality" || "${MODE}" == "all" ]]; then
    remove_site_config reality "${REALITY_DOMAIN}"
    remove_clients reality "${REALITY_DOMAIN}"
  fi
  if [[ "${MODE}" == "xhttp-reality" || "${MODE}" == "all" ]]; then
    remove_site_config xhttp-reality "${XHTTP_REALITY_DOMAIN}"
    remove_clients xhttp-reality "${XHTTP_REALITY_DOMAIN}"
  fi
  if [[ "${MODE}" == "anytls" || "${MODE}" == "all" ]]; then
    remove_site_config anytls "${ANYTLS_DOMAIN}"
    remove_clients anytls "${ANYTLS_DOMAIN}"
    remove_anytls_runtime
  fi
  if [[ "${MODE}" == "snell" || "${MODE}" == "all" ]]; then
    remove_clients snell "${SNELL_HOST}"
    remove_snell_runtime
  fi
  if [[ "${MODE}" == "naiveproxy" || "${MODE}" == "all" ]]; then
    rm -f "${CLIENT_DIR}/naive-${NAIVE_DOMAIN}.yaml" "${CLIENT_DIR}/naive-${NAIVE_DOMAIN}.uri"
    remove_naive_runtime
  fi

  if [[ "${MODE}" == "all" ]]; then
    full_uninstall
    full_teardown=1
  else
    [[ -f "${STATE_FILE}" ]] || die "状态文件遗失，无法继续移除节点。"
    update_state_after_removal
    remaining="$(remaining_mode)"

    if [[ "${MODE}" == "naiveproxy" ]]; then
      if [[ -z "${remaining}" ]]; then
        info "已无剩余节点，移除 NaiveProxy。"
        full_uninstall
        full_teardown=1
      else
        info "NaiveProxy 已卸载，其它节点保持不变。"
      fi
    elif [[ "${MODE}" == "snell" ]]; then
      if [[ -z "${remaining}" ]]; then
        info "已无剩余节点，移除共享代理栈。"
        full_uninstall
        full_teardown=1
      else
        info "Snell 已卸载，Nginx 代理栈保持不变。"
      fi
    elif [[ -z "${remaining}" ]] && state_has snell; then
      info "已无 Nginx 协议节点，移除 Nginx/Xray/sing-box，保留 Snell。"
      full_uninstall 1
    elif [[ "${remaining}" == "naiveproxy" ]]; then
      info "Nginx 协议已卸载，保留独立 Caddy NaiveProxy。"
      full_uninstall 1
    elif [[ -z "${remaining}" ]]; then
      info "已无剩余节点，移除共享代理栈。"
      full_uninstall
      full_teardown=1
    else
      invoke_remaining_deployment
    fi
  fi

  UNINSTALL_COMMITTED=1
  if [[ "${MODE}" == "xhttp" || "${MODE}" == "all" ]]; then
    purge_certificate "${XHTTP_DOMAIN}"
    purge_static_site "${XHTTP_DOMAIN}" || warn "XHTTP 静态站清理失败：${XHTTP_DOMAIN}"
  fi
  if [[ "${MODE}" == "reality" || "${MODE}" == "all" ]]; then
    purge_certificate "${REALITY_DOMAIN}"
    purge_static_site "${REALITY_DOMAIN}" || warn "REALITY 静态站清理失败：${REALITY_DOMAIN}"
  fi
  if [[ "${MODE}" == "xhttp-reality" || "${MODE}" == "all" ]]; then
    purge_certificate "${XHTTP_REALITY_DOMAIN}"
    purge_static_site "${XHTTP_REALITY_DOMAIN}" || warn "XHTTP + REALITY 静态站清理失败：${XHTTP_REALITY_DOMAIN}"
  fi
  if [[ "${MODE}" == "anytls" || "${MODE}" == "all" ]]; then
    purge_certificate "${ANYTLS_DOMAIN}"
    purge_static_site "${ANYTLS_DOMAIN}" || warn "AnyTLS 静态站清理失败：${ANYTLS_DOMAIN}"
  fi
  if [[ "${MODE}" == "naiveproxy" || "${MODE}" == "all" ]]; then
    purge_certificate "${NAIVE_DOMAIN}"
    purge_static_site "${NAIVE_DOMAIN}" || warn "NaiveProxy 静态站清理失败：${NAIVE_DOMAIN}"
  fi
  if ((full_teardown == 1)) && [[ "${PURGE_XRAY}" == "1" ]]; then
    info "删除 Xray 二进制"
    rm -f "${XRAY_BIN}" || warn "Xray 二进制删除失败：${XRAY_BIN}"
  fi
  if ((full_teardown == 1)) && [[ "${PURGE_SING_BOX}" == "1" ]]; then
    info "删除 sing-box 二进制"
    rm -f "${SING_BOX_BIN}" || warn "sing-box 二进制删除失败：${SING_BOX_BIN}"
  fi
  if [[ "${MODE}" == "snell" || "${MODE}" == "all" ]] && [[ "${PURGE_SNELL}" == "1" ]]; then
    info "删除 Snell 二进制"
    rm -f "${SNELL_BIN}" || warn "Snell 二进制删除失败：${SNELL_BIN}"
  fi
  if [[ "${MODE}" == "naiveproxy" || "${MODE}" == "all" ]] && [[ "${PURGE_NAIVE}" == "1" ]]; then
    info "删除 NaiveProxy 二进制"
    rm -f "${NAIVE_BIN}" "${CADDY_BIN}" || warn "NaiveProxy 二进制删除失败"
  fi

  info "节点卸载完成。配置备份：${BACKUP_DIR}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
