#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_SCRIPT="${KL_DEPLOY_SCRIPT:-${SCRIPT_DIR}/deploy-nginx-proxy-stack.sh}"
UNINSTALL_SCRIPT="${KL_UNINSTALL_SCRIPT:-${SCRIPT_DIR}/uninstall-nginx-xhttp-reality.sh}"

usage() {
  cat <<'USAGE'
kl - kp 代理栈管理

命令：
  sudo kl install [--mode MODE] [--repair-existing]
  sudo kl uninstall [--mode MODE] [--yes]
  sudo kl status
  sudo kl nodes
  sudo kl doctor
  kl bbr [status|enable]
  sudo kl export --format FORMAT [--output FILE]

参数：
  MODE: all / xhttp / reality / anytls
  FORMAT: clash / surge / uri / json
  默认 --mode all；bbr 状态可直接查看，开启需要 sudo

别名：
  i=install  u=uninstall  s=status
  n=nodes    d=doctor     b=bbr  e=export

示例：
  sudo kl install --mode xhttp --repair-existing
  sudo kl export --format clash --output ./clash.yaml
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
  help|h|-h|--help)
    usage
    ;;
  install|i)
    shift
    [[ -x "${DEPLOY_SCRIPT}" || -f "${DEPLOY_SCRIPT}" ]] || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; exit 1; }
    if ((has_mode == 0)); then
      exec bash "${DEPLOY_SCRIPT}" install --mode all --no-install-cli "$@"
    fi
    exec bash "${DEPLOY_SCRIPT}" install --no-install-cli "$@"
    ;;
  uninstall|u)
    shift
    [[ -f "${UNINSTALL_SCRIPT}" ]] || { echo "错误：找不到 ${UNINSTALL_SCRIPT}" >&2; exit 1; }
    if ((has_mode == 0)); then
      exec bash "${UNINSTALL_SCRIPT}" --mode all "$@"
    fi
    exec bash "${UNINSTALL_SCRIPT}" "$@"
    ;;
  status|s)
    shift
    [[ -f "${DEPLOY_SCRIPT}" ]] || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; exit 1; }
    exec bash "${DEPLOY_SCRIPT}" status "$@"
    ;;
  nodes|n)
    shift
    [[ -f "${DEPLOY_SCRIPT}" ]] || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; exit 1; }
    exec bash "${DEPLOY_SCRIPT}" nodes "$@"
    ;;
  doctor|d)
    shift
    [[ -f "${DEPLOY_SCRIPT}" ]] || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; exit 1; }
    exec bash "${DEPLOY_SCRIPT}" doctor "$@"
    ;;
  bbr|b)
    shift
    [[ -f "${DEPLOY_SCRIPT}" ]] || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; exit 1; }
    exec bash "${DEPLOY_SCRIPT}" bbr "$@"
    ;;
  export|e)
    shift
    [[ -f "${DEPLOY_SCRIPT}" ]] || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; exit 1; }
    exec bash "${DEPLOY_SCRIPT}" export "$@"
    ;;
  "")
    usage
    ;;
  *)
    [[ -f "${DEPLOY_SCRIPT}" ]] || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; exit 1; }
    exec bash "${DEPLOY_SCRIPT}" "$@"
    ;;
esac
