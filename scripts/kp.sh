#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_SCRIPT="${KP_DEPLOY_SCRIPT:-${KL_DEPLOY_SCRIPT:-${SCRIPT_DIR}/deploy-nginx-proxy-stack.sh}}"
UNINSTALL_SCRIPT="${KP_UNINSTALL_SCRIPT:-${KL_UNINSTALL_SCRIPT:-${SCRIPT_DIR}/uninstall-nginx-xhttp-reality.sh}}"
BBR_SCRIPT="${KP_BBR_SCRIPT:-${KL_BBR_SCRIPT:-${SCRIPT_DIR}/bbr-network-tune.sh}}"
LOCK_FILE="${KP_LOCK_FILE:-/run/kp-proxy-stack.lock}"
LOCK_TIMEOUT="${KP_LOCK_TIMEOUT:-30}"
STATE_FILE="${KP_STATE_FILE:-${KL_STATE_FILE:-/etc/nginx-proxy-stack/state.json}}"
EXPORT_DIR="${KP_EXPORT_DIR:-${KL_EXPORT_DIR:-/root/kp-exports}}"
VERSION_FILE="${KP_VERSION_FILE:-}"

source "${SCRIPT_DIR}/lib/common.sh"
if [[ -z "${VERSION_FILE}" ]]; then
  VERSION_FILE="$(kp_find_version_file "${SCRIPT_DIR}" || true)"
fi

usage() {
  cat <<'USAGE'
kp - 代理栈管理

交互菜单：
  sudo kp
  sudo kp menu

命令：
  sudo kp install TARGET [OPTIONS]
  sudo kp uninstall TARGET [OPTIONS]
  sudo kp status
  sudo kp nodes
  sudo kp nodes --show-secrets
  sudo kp doctor
  kp bbr [plan|apply|status|rollback]
  kp bbr enable              enable 是 apply 的兼容别名
  sudo kp export --format FORMAT [--output FILE]
  默认打印到终端，不写文件；仅 --output FILE 时落盘（权限 0600）
  kp version

参数：
  TARGET: all / xhttp / reality / xhttp-reality / anytls
  FORMAT: clash / surge / uri / json / list
  kp install/uninstall 必须指定 TARGET；kp bbr 默认查看状态，apply/plan/rollback 需要 sudo

别名：
  i=install  u=uninstall  s=status
  n=nodes    d=doctor     b=bbr  e=export
  m=menu

示例：
  sudo kp install xhttp --repair-existing
  sudo kp install xhttp-reality --xhttp-reality-domain xr.example.com
  sudo kp install all
  sudo kp uninstall xhttp --yes
  sudo kp uninstall all --yes
  sudo kp bbr plan
  sudo kp bbr apply
  sudo kp bbr rollback
  sudo kp export --format clash --output ./clash.yaml
USAGE
}

require_deploy_script() {
  [[ -f "${DEPLOY_SCRIPT}" ]] || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; return 1; }
}

require_uninstall_script() {
  [[ -f "${UNINSTALL_SCRIPT}" ]] || { echo "错误：找不到 ${UNINSTALL_SCRIPT}" >&2; return 1; }
}

die() {
  printf '错误：%s\n' "$*" >&2
  exit 1
}

run_bbr_action() {
  local -a args=("$@")
  ((${#args[@]} > 0)) || args=(status)
  case "${args[0]}" in
    enable|on) args[0]="apply" ;;
  esac

  [[ -f "${BBR_SCRIPT}" ]] || die "找不到网络调优脚本：${BBR_SCRIPT}"

  (
    case "${args[0]}" in
      apply|rollback)
        if [[ "${EUID}" -eq 0 ]]; then
          acquire_kp_lock "${LOCK_FILE}" "${LOCK_TIMEOUT}"
        fi
        ;;
    esac
    exec bash "${BBR_SCRIPT}" "${args[@]}"
  )
}

menu_pause() {
  printf '\n按 Enter 返回菜单...'
  read -r _ || true
}

run_deploy_action() {
  if bash "${DEPLOY_SCRIPT}" "$@"; then
    return 0
  else
    local rc=$?
    echo "操作失败，退出码：${rc}" >&2
    return "${rc}"
  fi
}

run_uninstall_action() {
  if bash "${UNINSTALL_SCRIPT}" "$@"; then
    return 0
  else
    local rc=$?
    echo "操作失败，退出码：${rc}" >&2
    return "${rc}"
  fi
}

menu_install() {
  local choice installed_mode
  while true; do
    cat <<'MENU'

========== 安装 / 修复 ==========
  1. 安装或更新全部协议
  2. 安装 / 修复 XHTTP
  3. 安装 / 修复 REALITY
  4. 安装 / 修复 AnyTLS
  5. 安装 / 修复 XHTTP + REALITY
  6. 自动修复所有已安装协议
  0. 返回主菜单
MENU
    read -r -p "请选择 [0-6]: " choice || return 0
    case "${choice}" in
      1)
        if require_deploy_script; then
          run_deploy_action install --mode all --repair-existing --no-install-cli || true
        fi
        menu_pause
        ;;
      2|3|4|5)
        case "${choice}" in
          2) installed_mode="xhttp" ;;
          3) installed_mode="reality" ;;
          4) installed_mode="anytls" ;;
          5) installed_mode="xhttp-reality" ;;
        esac
        if require_deploy_script; then
          run_deploy_action install --mode "${installed_mode}" --repair-existing --no-install-cli || true
        fi
        menu_pause
        ;;
      6)
        if command -v jq >/dev/null 2>&1 && require_deploy_script; then
          installed_mode="$(jq -r 'if .xhttp != null then "xhttp" elif .reality != null then "reality" elif .xhttp_reality != null then "xhttp-reality" elif .anytls != null then "anytls" else empty end' "${STATE_FILE}" 2>/dev/null || true)"
          if [[ -n "${installed_mode}" ]]; then
            run_deploy_action install --mode "${installed_mode}" --repair-existing --no-install-cli || true
          else
            echo "未找到已安装节点。" >&2
          fi
        fi
        menu_pause
        ;;
      0) return 0 ;;
      *) echo "无效选项：${choice}" >&2 ;;
    esac
  done
}

menu_view() {
  local choice
  while true; do
    cat <<'MENU'

========== 查看状态 ==========
  1. 总体状态
  2. 节点和客户端配置
  3. 健康检查
  0. 返回主菜单
MENU
    read -r -p "请选择 [0-3]: " choice || return 0
    case "${choice}" in
      1) require_deploy_script && run_deploy_action status || true; menu_pause ;;
      2) require_deploy_script && run_deploy_action nodes || true; menu_pause ;;
      3) require_deploy_script && run_deploy_action doctor || true; menu_pause ;;
      0) return 0 ;;
      *) echo "无效选项：${choice}" >&2 ;;
    esac
  done
}

menu_bbr() {
  local choice
  while true; do
    cat <<'MENU'

========== BBR / 网络调优 ==========
  1. 查看当前状态
  2. 仅检测并预览推荐参数
  3. 自动测速并应用调优
  4. 回滚最近一次调优
  0. 返回主菜单
MENU
    read -r -p "请选择 [0-4]: " choice || return 0
    case "${choice}" in
      1) run_bbr_action status || true; menu_pause ;;
      2) run_bbr_action plan || true; menu_pause ;;
      3) run_bbr_action apply || true; menu_pause ;;
      4) run_bbr_action rollback || true; menu_pause ;;
      0) return 0 ;;
      *) echo "无效选项：${choice}" >&2 ;;
    esac
  done
}

export_menu_file() {
  local format="$1"
  local output="$2"
  install -d -m 0700 "${EXPORT_DIR}"
  if run_deploy_action export --format "${format}" --output "${output}"; then
    echo "已导出：${output}"
  fi
}

menu_export() {
  local choice
  while true; do
    cat <<MENU

========== 导出客户端配置 ==========
  1. Clash   -> ${EXPORT_DIR}/clash.yaml
  2. Surge   -> ${EXPORT_DIR}/surge.conf
  3. URI     -> ${EXPORT_DIR}/nodes.uri
  4. JSON    -> ${EXPORT_DIR}/nodes.json
  5. List    -> ${EXPORT_DIR}/nodes.list（仅 URI，每行一个）
  6. 全部导出
  0. 返回主菜单
MENU
    read -r -p "请选择 [0-6]: " choice || return 0
    if ! require_deploy_script; then
      menu_pause
      continue
    fi
    case "${choice}" in
      1) export_menu_file clash "${EXPORT_DIR}/clash.yaml" || true; menu_pause ;;
      2) export_menu_file surge "${EXPORT_DIR}/surge.conf" || true; menu_pause ;;
      3) export_menu_file uri "${EXPORT_DIR}/nodes.uri" || true; menu_pause ;;
      4) export_menu_file json "${EXPORT_DIR}/nodes.json" || true; menu_pause ;;
      5) export_menu_file list "${EXPORT_DIR}/nodes.list" || true; menu_pause ;;
      6)
        export_menu_file clash "${EXPORT_DIR}/clash.yaml" || true
        export_menu_file surge "${EXPORT_DIR}/surge.conf" || true
        export_menu_file uri "${EXPORT_DIR}/nodes.uri" || true
        export_menu_file json "${EXPORT_DIR}/nodes.json" || true
        export_menu_file list "${EXPORT_DIR}/nodes.list" || true
        menu_pause
        ;;
      0) return 0 ;;
      *) echo "无效选项：${choice}" >&2 ;;
    esac
  done
}

menu_confirm_uninstall() {
  local target="$1"
  local choice
  cat <<MENU

确认卸载：${target}
  1. 确认卸载
  0. 取消
MENU
  read -r -p "请选择 [0-1]: " choice || return 1
  [[ "${choice}" == "1" ]]
}

menu_uninstall() {
  local choice
  while true; do
    cat <<'MENU'

========== 卸载节点 ==========
  1. 卸载 XHTTP
  2. 卸载 REALITY
  3. 卸载 AnyTLS
  4. 卸载 XHTTP + REALITY
  5. 卸载全部协议
  0. 返回主菜单
MENU
    read -r -p "请选择 [0-5]: " choice || return 0
    if ! require_uninstall_script; then
      menu_pause
      continue
    fi
    case "${choice}" in
      1)
        if menu_confirm_uninstall "XHTTP"; then
          run_uninstall_action --mode xhttp --yes || true
        fi
        menu_pause
        ;;
      2)
        if menu_confirm_uninstall "REALITY"; then
          run_uninstall_action --mode reality --yes || true
        fi
        menu_pause
        ;;
      3)
        if menu_confirm_uninstall "AnyTLS"; then
          run_uninstall_action --mode anytls --yes || true
        fi
        menu_pause
        ;;
      4)
        if menu_confirm_uninstall "XHTTP + REALITY"; then
          run_uninstall_action --mode xhttp-reality --yes || true
        fi
        menu_pause
        ;;
      5)
        if menu_confirm_uninstall "全部协议"; then
          run_uninstall_action --mode all --yes || true
        fi
        menu_pause
        ;;
      0) return 0 ;;
      *) echo "无效选项：${choice}" >&2 ;;
    esac
  done
}

interactive_menu() {
  if [[ "${EUID}" -ne 0 ]]; then
    echo "交互菜单需要 root 权限，请运行：sudo kp" >&2
    return 1
  fi
  local choice
  while true; do
    cat <<'MENU'

================ kp 代理栈 ================
  1. 安装 / 修复节点
  2. 查看运行状态
  3. BBR 管理
  4. 导出客户端配置
  5. 卸载节点
  0. 退出
MENU
    read -r -p "请输入数字 [0-5]: " choice || return 0
    case "${choice}" in
      1) menu_install ;;
      2) menu_view ;;
      3) menu_bbr ;;
      4) menu_export ;;
      5) menu_uninstall ;;
      0) echo "已退出。" ; return 0 ;;
      *) echo "无效选项：${choice}" >&2 ;;
    esac
  done
}

kp_main() {
  if (($# == 0)); then
    if [[ -t 0 && -t 1 ]]; then
      interactive_menu
    else
      usage
    fi
    exit $?
  fi

  case "${1:-help}" in
  menu|m)
    interactive_menu
    ;;
  help|h|-h|--help)
    usage
    ;;
  version|--version)
    printf 'kp %s\n' "$(kp_read_version "${VERSION_FILE}")"
    ;;
  install|i)
    shift
    target="${1:-}"
    if [[ -z "${target}" ]]; then
      echo "错误：kp install 必须指定目标：all、xhttp、reality、xhttp-reality 或 anytls。" >&2
      echo "示例：sudo kp install all" >&2
      exit 1
    fi
    if [[ "${target}" == "--mode" || "${target}" == --mode=* ]]; then
      echo "错误：kp install 现在要求位置参数，请使用：kp install all|xhttp|reality|xhttp-reality|anytls" >&2
      exit 1
    fi
    shift
    for arg in "$@"; do
      if [[ "${arg}" == "--mode" || "${arg}" == --mode=* ]]; then
        echo "错误：请直接使用 kp install ${target}，不要再传入 --mode。" >&2
        exit 1
      fi
    done
    case "${target}" in
      -h|--help|help)
        usage
        return 0
        ;;
      all|xhttp|reality|xhttp-reality|anytls)
        [[ -x "${DEPLOY_SCRIPT}" || -f "${DEPLOY_SCRIPT}" ]] \
          || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; exit 1; }
        exec bash "${DEPLOY_SCRIPT}" install --mode "${target}" --no-install-cli "$@"
        ;;
      *)
        echo "错误：未知安装目标：${target}" >&2
        echo "可选目标：all、xhttp、reality、xhttp-reality、anytls。" >&2
        exit 1
        ;;
    esac
    ;;
  uninstall|u)
    shift
    target="${1:-}"
    if [[ -z "${target}" ]]; then
      echo "错误：kp uninstall 必须指定目标：all、xhttp、reality、xhttp-reality 或 anytls。" >&2
      echo "示例：sudo kp uninstall all --yes" >&2
      exit 1
    fi
    if [[ "${target}" == "--mode" || "${target}" == --mode=* ]]; then
      echo "错误：kp uninstall 现在要求位置参数，请使用：kp uninstall all|xhttp|reality|xhttp-reality|anytls" >&2
      exit 1
    fi
    shift
    for arg in "$@"; do
      if [[ "${arg}" == "--mode" || "${arg}" == --mode=* ]]; then
        echo "错误：请直接使用 kp uninstall ${target}，不要再传入 --mode。" >&2
        exit 1
      fi
    done
    case "${target}" in
      -h|--help|help)
        usage
        return 0
        ;;
      all|xhttp|reality|xhttp-reality|anytls)
        [[ -f "${UNINSTALL_SCRIPT}" ]] \
          || { echo "错误：找不到 ${UNINSTALL_SCRIPT}" >&2; exit 1; }
        exec bash "${UNINSTALL_SCRIPT}" --mode "${target}" "$@"
        ;;
      *)
        echo "错误：未知卸载目标：${target}" >&2
        echo "可选目标：all、xhttp、reality、xhttp-reality、anytls。" >&2
        exit 1
        ;;
    esac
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
    run_bbr_action "$@"
    exit $?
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
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  kp_main "$@"
fi
