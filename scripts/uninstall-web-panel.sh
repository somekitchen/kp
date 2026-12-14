#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

INSTALL_ROOT="${KP_INSTALL_DIR:-/usr/local/lib/kp}"
WEB_INSTALL_DIR="${KP_WEB_INSTALL_DIR:-${INSTALL_ROOT}/web}"
CONFIG_DIR="${KP_WEB_CONFIG_DIR:-/etc/kp-web}"
STATE_DIR="${KP_WEB_STATE_DIR:-/var/lib/kp-web}"
LOG_DIR="${KP_WEB_LOG_DIR:-/var/log/kp-web}"
SERVICE_FILE="${KP_WEB_SERVICE_FILE:-/etc/systemd/system/kp-web.service}"
ALLOW_NONROOT="${KP_ALLOW_NONROOT:-0}"
SKIP_SYSTEMD="${KP_WEB_SKIP_SYSTEMD:-0}"

ASSUME_YES=0
PURGE=0

info() { printf '==> %s\n' "$*"; }
warn() { printf '警告：%s\n' "$*" >&2; }
die() { printf '错误：%s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'USAGE'
卸载 kp Web 管理面板。

用法：
  sudo bash /usr/local/lib/kp/scripts/uninstall-web-panel.sh [--yes] [--purge]

参数：
  -y, --yes    跳过确认
  --purge      同时删除管理员凭据、配置、任务记录和日志
  -h, --help   显示帮助
USAGE
}

parse_args() {
  while (($#)); do
    case "$1" in
      -y|--yes) ASSUME_YES=1; shift ;;
      --purge) PURGE=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "未知参数：$1" ;;
    esac
  done
}

require_root() {
  [[ "${EUID}" -eq 0 || "${ALLOW_NONROOT}" == "1" ]] || die "请以 root 运行：sudo bash /usr/local/lib/kp/scripts/uninstall-web-panel.sh"
}

confirm() {
  ((ASSUME_YES == 1)) && return 0
  [[ -t 0 ]] || die "非交互执行必须添加 --yes。"
  local answer
  read -r -p "确认卸载 kp Web 管理面板？输入 REMOVE: " answer
  [[ "${answer}" == "REMOVE" ]] || die "已取消。"
}

main() {
  parse_args "$@"
  require_root
  confirm

  info "停止 kp-web.service"
  if [[ "${SKIP_SYSTEMD}" != "1" ]] && command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now kp-web.service >/dev/null 2>&1 || true
  fi

  info "删除服务与面板程序"
  rm -f "${SERVICE_FILE}"
  rm -rf -- "${WEB_INSTALL_DIR}"
  if [[ "${SKIP_SYSTEMD}" != "1" ]] && command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload
    systemctl reset-failed kp-web.service >/dev/null 2>&1 || true
  fi

  if ((PURGE == 1)); then
    info "删除管理员凭据、配置、任务记录和日志"
    rm -rf -- "${CONFIG_DIR}" "${STATE_DIR}" "${LOG_DIR}"
  else
    info "保留管理员凭据和配置：${CONFIG_DIR}"
    info "保留任务记录：${STATE_DIR}"
  fi

  echo "Web 管理面板卸载完成。代理节点未做任何修改。"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
