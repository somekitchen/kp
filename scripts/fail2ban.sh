#!/usr/bin/env bash
set -Eeuo pipefail
umask 022

# Install and configure fail2ban for SSH brute-force protection.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
JAIL_DIR="${KP_FAIL2BAN_JAIL_DIR:-/etc/fail2ban/jail.d}"
JAIL_FILE="${KP_FAIL2BAN_JAIL_FILE:-${JAIL_DIR}/kp-sshd.local}"
SERVICE_NAME="${KP_FAIL2BAN_SERVICE:-fail2ban}"
ALLOW_NONROOT="${KP_ALLOW_NONROOT:-0}"
SKIP_DEPS="${KP_FAIL2BAN_SKIP_DEPS:-0}"
LOCK_FILE="${KP_LOCK_FILE:-/run/kp-proxy-stack.lock}"
LOCK_TIMEOUT="${KP_LOCK_TIMEOUT:-30}"

JAIL_MARKER="# kp-fail2ban: managed by kp"
TMP_DIR=""

info() { printf '==> %s\n' "$*"; }
warn() { printf '警告：%s\n' "$*" >&2; }
die() { printf '错误：%s\n' "$*" >&2; exit 1; }

# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

cleanup() {
  if [[ -n "${TMP_DIR}" && -d "${TMP_DIR}" ]]; then
    rm -rf -- "${TMP_DIR}"
  fi
}
trap cleanup EXIT

usage() {
  cat <<'USAGE'
用法：
  sudo kp fail2ban install
  sudo kp fail2ban status
  sudo kp fail2ban banned

命令：
  install  安装 fail2ban 并启用 sshd 防爆破（sshd jail）
  status   查看 fail2ban 服务状态、封禁数量和封禁 IP 列表
  banned   仅列出 sshd jail 当前封禁的 IP

install 会写入 /etc/fail2ban/jail.d/kp-sshd.local：
  [sshd] enabled = true
  backend = systemd
  maxretry = 5
  findtime = 10m
  bantime = 1h

环境变量：
  KP_FAIL2BAN_SKIP_DEPS=1  跳过 apt-get，仅写入配置并重启 fail2ban
  KP_FAIL2BAN_SERVICE      服务名，默认 fail2ban
  KP_FAIL2BAN_JAIL_DIR     jail.d 目录，默认 /etc/fail2ban/jail.d
USAGE
}

require_root() {
  if [[ "${EUID}" -eq 0 || "${ALLOW_NONROOT}" == "1" ]]; then
    return 0
  fi
  die "需要 root 权限，请使用 sudo kp fail2ban $1。"
}

require_systemctl() {
  command -v systemctl >/dev/null 2>&1 || die "找不到 systemctl；此功能需要 systemd。"
}

needs_install() {
  command -v fail2ban-client >/dev/null 2>&1 || return 0
  python3 -c 'import systemd.journal' >/dev/null 2>&1 || return 0
  return 1
}

jail_config() {
  cat <<'JAIL'
# kp-fail2ban: managed by kp
[sshd]
enabled = true
filter = sshd
port = ssh
backend = systemd
maxretry = 5
findtime = 10m
bantime = 1h
JAIL
}

write_jail_config() {
  local mode="0644" tmp
  install -d -m 0755 "${JAIL_DIR}" || die "无法创建 ${JAIL_DIR}。"
  tmp="$(mktemp "${JAIL_DIR}/.kp-sshd.XXXXXX")" || die "无法在 ${JAIL_DIR} 创建临时文件。"
  if ! jail_config >"${tmp}"; then
    rm -f -- "${tmp}"
    die "无法写入 fail2ban 配置。"
  fi
  if ! chmod "${mode}" "${tmp}"; then
    rm -f -- "${tmp}"
    die "无法设置 fail2ban 配置权限。"
  fi
  if ! mv -f -- "${tmp}" "${JAIL_FILE}"; then
    rm -f -- "${tmp}"
    die "无法写入 ${JAIL_FILE}。"
  fi
}

wait_for_sshd_jail() {
  local attempt=0
  while (( attempt < 10 )); do
    if fail2ban-client status sshd >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
    attempt=$((attempt + 1))
  done
  return 1
}

jail_field() {
  local output="$1" field="$2"
  printf '%s\n' "${output}" | awk -v field="${field}" '
    index($0, field ":") {
      sub(/^.*:[[:space:]]*/, "")
      print
      exit
    }
  '
}

read_sshd_jail() {
  local output
  if ! output="$(fail2ban-client status sshd 2>&1)"; then
    printf '%s\n' "${output}" >&2
    return 1
  fi
  printf '%s\n' "${output}"
}

install_fail2ban() {
  local had_config=0 config_backup="" config_restored=0

  require_root install
  require_systemctl
  acquire_kp_lock "${LOCK_FILE}" "${LOCK_TIMEOUT}"

  if [[ "${SKIP_DEPS}" != "1" ]] && needs_install; then
    command -v apt-get >/dev/null 2>&1 || die "找不到 apt-get；此功能支持 Debian/Ubuntu。"
    info "安装 fail2ban 和 python3-systemd..."
    if ! DEBIAN_FRONTEND=noninteractive apt-get update -qq; then
      die "apt-get update 失败，请检查网络后重试。"
    fi
    if ! DEBIAN_FRONTEND=noninteractive apt-get install -y fail2ban python3-systemd; then
      die "安装 fail2ban 失败。"
    fi
  fi

  command -v fail2ban-client >/dev/null 2>&1 \
    || die "找不到 fail2ban-client，fail2ban 可能未安装成功。"

  TMP_DIR="$(mktemp -d)" || die "无法创建临时目录。"
  if [[ -e "${JAIL_FILE}" ]]; then
    if ! grep -qF -- "${JAIL_MARKER}" "${JAIL_FILE}" 2>/dev/null; then
      die "已存在非 kp 管理的配置：${JAIL_FILE}。未做任何修改。"
    fi
    config_backup="${TMP_DIR}/jail.orig"
    cp -p "${JAIL_FILE}" "${config_backup}" || die "无法备份已有 fail2ban 配置。"
    had_config=1
  fi

  write_jail_config

  if ! fail2ban-client -t >/dev/null 2>&1; then
    if [[ "${had_config}" == "1" ]]; then
      cp -p "${config_backup}" "${JAIL_FILE}"
    else
      rm -f -- "${JAIL_FILE}"
    fi
    fail2ban-client -t 2>&1 >/dev/null | tail -n 5 >&2 || true
    die "fail2ban 配置校验失败，已恢复原配置。"
  fi

  if ! systemctl enable "${SERVICE_NAME}" >/dev/null 2>&1; then
    warn "无法设置 fail2ban 开机自启；将继续尝试启动服务。"
  fi

  if ! systemctl restart "${SERVICE_NAME}"; then
    if [[ "${had_config}" == "1" ]]; then
      cp -p "${config_backup}" "${JAIL_FILE}"
      config_restored=1
    else
      rm -f -- "${JAIL_FILE}"
      config_restored=1
    fi
    if [[ "${config_restored}" == "1" ]]; then
      systemctl restart "${SERVICE_NAME}" >/dev/null 2>&1 || true
    fi
    die "fail2ban 服务重启失败，已恢复原配置。请查看：journalctl -u ${SERVICE_NAME} -n 50 --no-pager"
  fi

  if ! wait_for_sshd_jail; then
    if [[ "${had_config}" == "1" ]]; then
      cp -p "${config_backup}" "${JAIL_FILE}"
    else
      rm -f -- "${JAIL_FILE}"
    fi
    systemctl restart "${SERVICE_NAME}" >/dev/null 2>&1 || true
    die "fail2ban 已启动，但 sshd jail 未就绪；已恢复原配置。请查看：journalctl -u ${SERVICE_NAME} -n 50 --no-pager"
  fi

  info "fail2ban 已安装并启用。"
  info "  配置文件：${JAIL_FILE}"
  info "  sshd jail：10 分钟内失败 5 次，封禁 1 小时"
  info "  查看状态：sudo kp fail2ban status"
}

status_fail2ban() {
  local service_state jail_output currently_banned total_banned banned_list

  require_root status
  info "=== fail2ban 状态 ==="

  if ! command -v fail2ban-client >/dev/null 2>&1; then
    info "fail2ban：未安装"
    return 1
  fi

  service_state="$(systemctl is-active "${SERVICE_NAME}" 2>/dev/null || true)"
  info "服务：${service_state:-unknown}"

  if [[ -f "${JAIL_FILE}" ]] && grep -qF -- "${JAIL_MARKER}" "${JAIL_FILE}" 2>/dev/null; then
    info "kp sshd 配置：${JAIL_FILE}"
  else
    info "kp sshd 配置：未写入"
  fi

  if ! jail_output="$(read_sshd_jail)"; then
    warn "无法读取 sshd jail 状态；请确认 fail2ban 正在运行。"
    return 1
  fi

  currently_banned="$(jail_field "${jail_output}" "Currently banned")"
  total_banned="$(jail_field "${jail_output}" "Total banned")"
  banned_list="$(jail_field "${jail_output}" "Banned IP list")"

  info "sshd jail：已启用"
  info "  当前封禁：${currently_banned:-0} 个"
  info "  累计封禁：${total_banned:-0} 个"
  if [[ -n "${banned_list}" ]]; then
    info "  封禁 IP：${banned_list}"
  else
    info "  封禁 IP：无"
  fi
  return 0
}

banned_fail2ban() {
  local jail_output banned_list

  require_root banned
  command -v fail2ban-client >/dev/null 2>&1 || die "fail2ban 未安装。"

  if ! jail_output="$(read_sshd_jail)"; then
    die "无法读取 sshd jail 状态；请确认 fail2ban 正在运行。"
  fi
  banned_list="$(jail_field "${jail_output}" "Banned IP list")"
  if [[ -z "${banned_list}" ]]; then
    info "当前没有封禁的 IP。"
    return 0
  fi
  printf '%s\n' "${banned_list}" | tr ' ' '\n' | sed '/^$/d'
}

action="${1:-status}"
case "${action}" in
  install)
    install_fail2ban
    ;;
  status)
    status_fail2ban
    ;;
  banned)
    banned_fail2ban
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    usage >&2
    exit 1
    ;;
esac
