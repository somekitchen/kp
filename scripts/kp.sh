#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_SCRIPT="${KP_DEPLOY_SCRIPT:-${KL_DEPLOY_SCRIPT:-${SCRIPT_DIR}/deploy-nginx-proxy-stack.sh}}"
UNINSTALL_SCRIPT="${KP_UNINSTALL_SCRIPT:-${KL_UNINSTALL_SCRIPT:-${SCRIPT_DIR}/uninstall-nginx-xhttp-reality.sh}}"
BBR_SCRIPT="${KP_BBR_SCRIPT:-${KL_BBR_SCRIPT:-${SCRIPT_DIR}/bbr-network-tune.sh}}"
SSH_SCRIPT="${KP_SSH_SCRIPT:-${SCRIPT_DIR}/ssh-key-only.sh}"
UPDATE_SCRIPT="${KP_UPDATE_SCRIPT:-${SCRIPT_DIR}/update-kp.sh}"
FAIL2BAN_SCRIPT="${KP_FAIL2BAN_SCRIPT:-${SCRIPT_DIR}/fail2ban.sh}"
LOCK_FILE="${KP_LOCK_FILE:-/run/kp-proxy-stack.lock}"
LOCK_TIMEOUT="${KP_LOCK_TIMEOUT:-30}"
STATE_FILE="${KP_STATE_FILE:-${KL_STATE_FILE:-/etc/nginx-proxy-stack/state.json}}"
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
  sudo kp mode TARGET MODE
  sudo kp uninstall TARGET [OPTIONS]
  sudo kp status
  sudo kp nodes
  sudo kp nodes --show-secrets
  sudo kp doctor
  sudo kp ssh status
  sudo kp ssh key-only [--user USER]
  sudo kp ssh password
  sudo kp ssh revert
  sudo kp ssh cancel
  sudo kp update
  sudo kp fail2ban install
  sudo kp fail2ban status
  sudo kp fail2ban banned
  kp bbr [plan|apply|status|rollback]
  kp bbr enable              enable 是 apply 的兼容别名
  sudo kp export --format FORMAT
  导出固定打印到标准输出，不写任何文件
  kp version

参数：
  TARGET: all / xhttp / reality / xhttp-reality / anytls / snell / naiveproxy
  all 不包含 Snell 与 NaiveProxy，两者需要显式指定
  NaiveProxy 使用独立 Caddy:443，安装前必须卸载其它协议
  MODE:   packet-up / stream-up / auto（仅 xhttp 和 xhttp-reality 支持）
  SITE:   auto / studio / software / notes / advisory / products / docs
          kp install 的 --site-profile 参数，选择生成式伪装站点内容（仅 Nginx 协议）
  FORMAT: clash / surge / uri / json / list
  kp install/uninstall 必须指定 TARGET；kp bbr 默认查看状态，apply/plan/rollback 需要 sudo
  kp ssh 默认查看状态；key-only 关闭密码登录仅允许公钥，password 开启密码登录，cancel/revert 取消
  kp fail2ban install 安装并启用 sshd 防爆破，status 查看状态和封禁 IP，banned 仅列出封禁 IP

别名：
  i=install  u=uninstall  s=status
  n=nodes    d=doctor     b=bbr  e=export
  m=menu

示例：
  sudo kp install xhttp --repair-existing
  sudo kp install xhttp-reality --xhttp-reality-domain xr.example.com
  sudo kp install snell
  sudo kp install naiveproxy --naive-domain n.example.com --email you@example.com
  sudo kp mode xhttp stream-up
  sudo kp mode xhttp-reality auto
  sudo kp install all
  sudo kp uninstall xhttp --yes
  sudo kp uninstall all --yes
  sudo kp bbr plan
  sudo kp bbr apply
  sudo kp bbr rollback
  sudo kp export --format clash
  sudo kp ssh key-only
  sudo kp update
  sudo kp fail2ban install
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

run_ssh_action() {
  [[ -f "${SSH_SCRIPT}" ]] || die "找不到 SSH 配置脚本：${SSH_SCRIPT}"
  if bash "${SSH_SCRIPT}" "$@"; then
    return 0
  else
    local rc=$?
    echo "操作失败，退出码：${rc}" >&2
    return "${rc}"
  fi
}

run_update_action() {
  [[ -f "${UPDATE_SCRIPT}" ]] || die "找不到更新脚本：${UPDATE_SCRIPT}"
  if bash "${UPDATE_SCRIPT}" "$@"; then
    return 0
  else
    local rc=$?
    echo "操作失败，退出码：${rc}" >&2
    return "${rc}"
  fi
}

run_fail2ban_action() {
  [[ -f "${FAIL2BAN_SCRIPT}" ]] || die "找不到 fail2ban 脚本：${FAIL2BAN_SCRIPT}"
  if bash "${FAIL2BAN_SCRIPT}" "$@"; then
    return 0
  else
    local rc=$?
    echo "操作失败，退出码：${rc}" >&2
    return "${rc}"
  fi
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
  1. 安装或更新全部 Nginx 协议
  2. 安装 / 修复 XHTTP
  3. 安装 / 修复 REALITY
  4. 安装 / 修复 AnyTLS
  5. 安装 / 修复 XHTTP + REALITY
  6. 安装 / 修复 Snell v5
  7. 安装 NaiveProxy（独立 Caddy）
  8. 自动修复 Nginx 协议
  0. 返回主菜单
MENU
    read -r -p "请选择 [0-8]: " choice || return 0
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
        if require_deploy_script; then
          run_deploy_action install --mode snell --no-install-cli || true
        fi
        menu_pause
        ;;
      7)
        if require_deploy_script; then
          run_deploy_action install --mode naiveproxy --no-install-cli || true
        fi
menu_pause;;
      8)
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

menu_ssh() {
  local choice confirm
  while true; do
    cat <<'MENU'

========== SSH 登录认证 ==========
  1. 查看 SSH 登录状态
  2. 关闭密码登录，仅允许密钥
  3. 开启密码登录（保留公钥登录）
  4. 取消 kp 的 SSH 认证配置（恢复原配置）
  0. 返回主菜单
MENU
    read -r -p "请选择 [0-4]: " choice || return 0
    case "${choice}" in
      1) run_ssh_action status || true; menu_pause ;;
      2)
        echo "将关闭 SSH 密码登录和键盘交互认证，仅允许公钥登录。"
        echo "请确认当前账号已部署可用的 SSH 公钥，并保留一个已登录的 SSH 会话。"
        read -r -p "输入 yes 确认执行：" confirm || return 0
        if [[ "${confirm}" == "yes" ]]; then
          run_ssh_action key-only || true
        else
          echo "已取消。"
        fi
        menu_pause
        ;;
      3)
        echo "将开启 SSH 密码登录，同时保留公钥登录。"
        read -r -p "输入 yes 确认执行：" confirm || return 0
        if [[ "${confirm}" == "yes" ]]; then
          run_ssh_action password || true
        else
          echo "已取消。"
        fi
        menu_pause
        ;;
      4) run_ssh_action revert || true; menu_pause ;;
      0) return 0 ;;
      *) echo "无效选项：${choice}" >&2 ;;
    esac
  done
}

menu_fail2ban() {
  local choice
  while true; do
    cat <<'MENU'

========== fail2ban SSH 防爆破 ==========
  1. 安装并启用 fail2ban
  2. 查看状态和封禁 IP
  3. 仅列出当前封禁 IP
  0. 返回主菜单
MENU
    read -r -p "请选择 [0-3]: " choice || return 0
    case "${choice}" in
      1) run_fail2ban_action install || true; menu_pause ;;
      2) run_fail2ban_action status || true; menu_pause ;;
      3) run_fail2ban_action banned || true; menu_pause ;;
      0) return 0 ;;
      *) echo "无效选项：${choice}" >&2 ;;
    esac
  done
}

menu_export() {
  local choice
  while true; do
    cat <<MENU

========== 导出客户端配置（直接打印到终端，不写文件） ==========
  1. Clash
  2. Surge
  3. URI（不含 Snell）
  4. JSON
  5. List（URI + Snell，每行一个）
  6. 依次打印全部格式
  0. 返回主菜单
MENU
    read -r -p "请选择 [0-7]: " choice || return 0
    if ! require_deploy_script; then
      menu_pause
      continue
    fi
    case "${choice}" in
      1) run_deploy_action export --format clash || true; menu_pause ;;
      2) run_deploy_action export --format surge || true; menu_pause ;;
      3) run_deploy_action export --format uri || true; menu_pause ;;
      4) run_deploy_action export --format json || true; menu_pause ;;
      5) run_deploy_action export --format list || true; menu_pause ;;
      6)
        local format
        for format in clash surge uri json list; do
          printf '\n===== %s =====\n' "${format}" >&2
          run_deploy_action export --format "${format}" || true
        done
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
  5. 卸载 Snell
  6. 卸载 NaiveProxy
  7. 卸载全部协议
  0. 返回主菜单
MENU
    read -r -p "请选择 [0-7]: " choice || return 0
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
        if menu_confirm_uninstall "Snell"; then
          run_uninstall_action --mode snell --yes || true
        fi
        menu_pause
        ;;
      6)
        if menu_confirm_uninstall "NaiveProxy"; then
          run_uninstall_action --mode naiveproxy --yes || true
        fi
menu_pause;;
      7)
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

menu_mode() {
  local choice target mode
  while true; do
    cat <<'MENU'

========== XHTTP 上行模式 ==========
  1. XHTTP -> packet-up
  2. XHTTP -> stream-up
  3. XHTTP -> auto
  4. XHTTP + REALITY -> packet-up
  5. XHTTP + REALITY -> stream-up
  6. XHTTP + REALITY -> auto
  0. 返回主菜单
MENU
    read -r -p "请选择 [0-7]: " choice || return 0
    target=""
    mode=""
    case "${choice}" in
      1) target="xhttp"; mode="packet-up" ;;
      2) target="xhttp"; mode="stream-up" ;;
      3) target="xhttp"; mode="auto" ;;
      4) target="xhttp-reality"; mode="packet-up" ;;
      5) target="xhttp-reality"; mode="stream-up" ;;
      6) target="xhttp-reality"; mode="auto" ;;
      0) return 0 ;;
      *) echo "无效选项：${choice}" >&2; continue ;;
    esac
    if require_deploy_script; then
      SKIP_CERT_DRY_RUN=1 run_deploy_action install --mode "${target}" "--${target}-mode" "${mode}" --no-install-cli </dev/null || true
    fi
    menu_pause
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
  6. 切换 XHTTP 上行模式
  7. SSH 登录认证
  8. 更新 kp
  9. fail2ban SSH 防爆破
  0. 退出
MENU
    read -r -p "请输入数字 [0-9]: " choice || return 0
    case "${choice}" in
      1) menu_install ;;
      2) menu_view ;;
      3) menu_bbr ;;
      4) menu_export ;;
      5) menu_uninstall ;;
      6) menu_mode ;;
      7) menu_ssh ;;
      8) run_update_action || true; menu_pause ;;
      9) menu_fail2ban ;;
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
      echo "错误：kp install 必须指定目标：all、xhttp、reality、xhttp-reality、anytls、snell 或 naiveproxy。" >&2
      echo "示例：sudo kp install all" >&2
      exit 1
    fi
    if [[ "${target}" == "--mode" || "${target}" == --mode=* ]]; then
      echo "错误：kp install 现在要求位置参数，请使用：kp install all|xhttp|reality|xhttp-reality|anytls|snell|naiveproxy" >&2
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
      all|xhttp|reality|xhttp-reality|anytls|snell|naiveproxy)
        [[ -x "${DEPLOY_SCRIPT}" || -f "${DEPLOY_SCRIPT}" ]] \
          || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; exit 1; }
        exec bash "${DEPLOY_SCRIPT}" install --mode "${target}" --no-install-cli "$@"
        ;;
      *)
        echo "错误：未知安装目标：${target}" >&2
        echo "可选目标：all、xhttp、reality、xhttp-reality、anytls、snell。" >&2
        exit 1
        ;;
    esac
    ;;
  mode)
    shift
    target="${1:-}"
    local_mode="${2:-}"
    if [[ -z "${target}" || -z "${local_mode}" ]]; then
      echo "错误：kp mode 需要协议和上行模式：kp mode xhttp|xhttp-reality packet-up|stream-up|auto。" >&2
      exit 1
    fi
    case "${target}" in
      xhttp|xhttp-reality) ;;
      *)
        echo "错误：上行模式仅支持 xhttp 和 xhttp-reality，收到：${target}" >&2
        exit 1
        ;;
    esac
    case "${local_mode}" in
      packet-up|stream-up|auto) ;;
      *)
        echo "错误：上行模式只能是 packet-up、stream-up 或 auto，收到：${local_mode}" >&2
        exit 1
        ;;
    esac
    shift 2
    [[ -f "${DEPLOY_SCRIPT}" ]] || { echo "错误：找不到 ${DEPLOY_SCRIPT}" >&2; exit 1; }
    SKIP_CERT_DRY_RUN="${SKIP_CERT_DRY_RUN:-1}" \
      exec bash "${DEPLOY_SCRIPT}" install --mode "${target}" "--${target}-mode" "${local_mode}" --no-install-cli "$@" </dev/null
    ;;
  uninstall|u)
    shift
    target="${1:-}"
    if [[ -z "${target}" ]]; then
      echo "错误：kp uninstall 必须指定目标：all、xhttp、reality、xhttp-reality、anytls、snell 或 naiveproxy。" >&2
      echo "示例：sudo kp uninstall all --yes" >&2
      exit 1
    fi
    if [[ "${target}" == "--mode" || "${target}" == --mode=* ]]; then
      echo "错误：kp uninstall 现在要求位置参数，请使用：kp uninstall all|xhttp|reality|xhttp-reality|anytls|snell|naiveproxy" >&2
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
      all|xhttp|reality|xhttp-reality|anytls|snell|naiveproxy)
        [[ -f "${UNINSTALL_SCRIPT}" ]] \
          || { echo "错误：找不到 ${UNINSTALL_SCRIPT}" >&2; exit 1; }
        exec bash "${UNINSTALL_SCRIPT}" --mode "${target}" "$@"
        ;;
      *)
        echo "错误：未知卸载目标：${target}" >&2
        echo "可选目标：all、xhttp、reality、xhttp-reality、anytls、snell。" >&2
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
  ssh)
    shift
    run_ssh_action "$@"
    exit $?
    ;;
  update)
    shift
    run_update_action "$@"
    exit $?
    ;;
  fail2ban|f2b)
    shift
    run_fail2ban_action "$@"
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
