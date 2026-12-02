#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_SCRIPT="${KL_DEPLOY_SCRIPT:-${SCRIPT_DIR}/deploy-nginx-proxy-stack.sh}"
UNINSTALL_SCRIPT="${KL_UNINSTALL_SCRIPT:-${SCRIPT_DIR}/uninstall-nginx-xhttp-reality.sh}"

usage() {
  cat <<'USAGE'
kl - kp 代理栈快捷命令

用法：
  sudo kl install                 安装全部协议
  sudo kl install --mode xhttp    只安装指定协议
  sudo kl uninstall               卸载全部协议
  sudo kl uninstall --mode xhttp  只卸载指定协议
  sudo kl status                  查看状态
  sudo kl doctor                  健康检查
  sudo kl nodes                   查看节点信息
  sudo kl export --format clash   导出客户端配置
  kl help                         显示帮助

说明：
  install 默认 --mode all
  uninstall 默认 --mode all
  其它命令原样转发给 deploy-nginx-proxy-stack.sh
USAGE
}

has_mode=0
for arg in "$@"; do
  if [[ "${arg}" == "--mode" || "${arg}" == --mode=* ]]; then
    has_mode=1
    break
  fi
done

case "${1:-help}" in
  help|-h|--help)
    usage
    ;;
  install)
    shift
    [[ -x "${DEPLOY_SCRIPT}" || -f "${DEPLOY_SCRIPT}" ]] || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; exit 1; }
    if ((has_mode == 0)); then
      exec bash "${DEPLOY_SCRIPT}" install --mode all --no-install-cli "$@"
    fi
    exec bash "${DEPLOY_SCRIPT}" install --no-install-cli "$@"
    ;;
  uninstall)
    shift
    [[ -f "${UNINSTALL_SCRIPT}" ]] || { echo "错误：找不到 ${UNINSTALL_SCRIPT}" >&2; exit 1; }
    if ((has_mode == 0)); then
      exec bash "${UNINSTALL_SCRIPT}" --mode all "$@"
    fi
    exec bash "${UNINSTALL_SCRIPT}" "$@"
    ;;
  "")
    usage
    ;;
  *)
    [[ -f "${DEPLOY_SCRIPT}" ]] || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; exit 1; }
    exec bash "${DEPLOY_SCRIPT}" "$@"
    ;;
esac
