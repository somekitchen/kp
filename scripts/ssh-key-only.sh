#!/usr/bin/env bash
set -Eeuo pipefail
umask 022

# SSH authentication policy for kp: key-only or password login.
# Writes a dedicated sshd drop-in (or, if sshd does not include the drop-in
# directory, a marked block at the top of sshd_config) and verifies the
# effective configuration with `sshd -T` before (re)loading sshd.
# Key-only mode is refused unless the invoking SSH user already has a usable key.

SSHD_CONFIG="${KP_SSHD_CONFIG:-/etc/ssh/sshd_config}"
SSHD_CONFIG_DIR="${KP_SSHD_CONFIG_DIR:-$(dirname -- "${SSHD_CONFIG}")/sshd_config.d}"
AUTH_DROPIN="${KP_SSH_DROPIN:-${SSHD_CONFIG_DIR}/00-kp-key-only.conf}"
SSHD_BIN="${KP_SSHD_BIN:-}"
ALLOW_NONROOT="${KP_ALLOW_NONROOT:-0}"
RELOAD_CMD="${KP_SSH_RELOAD_CMD:-}"

DROPIN_MARKER="# kp-ssh-auth: managed by kp"
LEGACY_DROPIN_MARKER="# kp-ssh-key-only: managed by kp"
BLOCK_BEGIN="# kp-ssh-auth: begin"
BLOCK_END="# kp-ssh-auth: end"
LEGACY_BLOCK_BEGIN="# kp-ssh-key-only: begin"
LEGACY_BLOCK_END="# kp-ssh-key-only: end"

SSH_TMP_DIR=""

usage() {
  cat <<'EOF'
用法：
  kp ssh status [--user USER]
  sudo kp ssh key-only [--user USER]
  sudo kp ssh password [--user USER]
  sudo kp ssh revert
  sudo kp ssh cancel

命令：
  status    查看 sshd 当前生效的认证配置和 kp 写入的配置
  key-only  关闭密码登录和键盘交互登录，仅允许 SSH 公钥认证
  password  开启密码登录，同时保留公钥登录；--user root 时一并允许 root 密码登录
  revert    移除 kp 写入的 SSH 认证配置，恢复原有 sshd 配置
  cancel    同 revert，取消 kp 的 SSH 认证配置

--user 用于校验公钥或 Match 规则的 SSH 登录用户；默认取 sudo 调用者，没有时取当前用户。
key-only 启用前会检查该用户的 authorized_keys 是否存在、包含有效公钥、权限符合
sshd StrictModes；检查失败不会修改任何配置。

kp 优先写入 /etc/ssh/sshd_config.d/00-kp-key-only.conf（文件名沿用首版，内容随策略更新）。如果当前 sshd
没有加载这个目录，则会在 /etc/ssh/sshd_config 顶部写入带标记的托管块。
EOF
}

info() {
  printf '%s\n' "$*"
}

warn() {
  printf '警告：%s\n' "$*" >&2
}

die() {
  printf '错误：%s\n' "$*" >&2
  exit 1
}

cleanup() {
  if [[ -n "${SSH_TMP_DIR}" && -d "${SSH_TMP_DIR}" ]]; then
    rm -rf -- "${SSH_TMP_DIR}"
  fi
}
trap cleanup EXIT

require_root() {
  if [[ "${EUID}" -eq 0 || "${ALLOW_NONROOT}" == "1" ]]; then
    return 0
  fi
  die "需要 root 权限，请使用 sudo kp ssh $1。"
}

require_sshd() {
  if [[ -z "${SSHD_BIN}" ]]; then
    SSHD_BIN="$(command -v sshd 2>/dev/null || true)"
    if [[ -z "${SSHD_BIN}" && -x /usr/sbin/sshd ]]; then
      SSHD_BIN="/usr/sbin/sshd"
    fi
  fi
  [[ -n "${SSHD_BIN}" && -x "${SSHD_BIN}" ]] \
    || die "找不到 sshd 可执行文件，请确认已安装 OpenSSH Server。"
  [[ -f "${SSHD_CONFIG}" ]] || die "找不到 sshd 配置文件：${SSHD_CONFIG}"
}

# Print `sshd -T` output. With a user, evaluate Match blocks for that user.
read_effective_config() {
  local user="${1:-}"
  local output
  if [[ -n "${user}" ]]; then
    output="$("${SSHD_BIN}" -T -f "${SSHD_CONFIG}" -C "user=${user},host=localhost,addr=127.0.0.1" 2>/dev/null)" \
      || return 1
  else
    output="$("${SSHD_BIN}" -T -f "${SSHD_CONFIG}" 2>/dev/null)" || return 1
  fi
  printf '%s\n' "${output}"
}

config_value() {
  local output="$1" key="$2"
  printf '%s\n' "${output}" | awk -v key="${key}" '$1 == key { $1 = ""; sub(/^ /, ""); print; exit }'
}

config_is_key_only() {
  local output="$1"
  grep -Eq '^passwordauthentication no$' <<<"${output}" || return 1
  grep -Eq '^pubkeyauthentication yes$' <<<"${output}" || return 1
  grep -Eq '^(kbdinteractiveauthentication|challengeresponseauthentication) no$' <<<"${output}" || return 1
  grep -Eq '^permitemptypasswords no$' <<<"${output}" || return 1
  grep -Eq '^authenticationmethods publickey$' <<<"${output}" || return 1
  return 0
}

config_allows_password() {
  local output="$1"
  grep -Eq '^passwordauthentication yes$' <<<"${output}" || return 1
  grep -Eq '^pubkeyauthentication yes$' <<<"${output}" || return 1
  grep -Eq '^(kbdinteractiveauthentication|challengeresponseauthentication) yes$' <<<"${output}" || return 1
  grep -Eq '^permitemptypasswords no$' <<<"${output}" || return 1
  grep -Eq '^authenticationmethods any$' <<<"${output}" || return 1
  return 0
}

config_allows_password_root() {
  local output="$1"
  config_allows_password "${output}" || return 1
  grep -Eq '^permitrootlogin yes$' <<<"${output}" || return 1
  return 0
}

is_managed_dropin() {
  grep -qF -e "${DROPIN_MARKER}" -e "${LEGACY_DROPIN_MARKER}" -- "$1" 2>/dev/null
}

validate_user_name() {
  local user="$1"
  [[ "${user}" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*[$]?$ ]] || die "用户名不合法：${user}"
  id -u "${user}" >/dev/null 2>&1 || die "用户不存在：${user}"
}

resolve_user() {
  local explicit="${1:-}" current
  if [[ -n "${explicit}" ]]; then
    validate_user_name "${explicit}"
    printf '%s' "${explicit}"
    return 0
  fi
  if [[ -n "${KP_SSH_USER:-}" ]]; then
    validate_user_name "${KP_SSH_USER}"
    printf '%s' "${KP_SSH_USER}"
    return 0
  fi
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    validate_user_name "${SUDO_USER}"
    printf '%s' "${SUDO_USER}"
    return 0
  fi
  current="${USER:-$(id -un)}"
  validate_user_name "${current}"
  printf '%s' "${current}"
}

home_dir_for_user() {
  local user="$1" home=""
  if command -v getent >/dev/null 2>&1; then
    home="$(getent passwd "${user}" 2>/dev/null | head -n 1 | cut -d: -f6)"
  fi
  if [[ -z "${home}" ]]; then
    home="$(awk -F: -v user="${user}" '$1 == user { print $6; exit }' /etc/passwd 2>/dev/null || true)"
  fi
  [[ "${home}" == /* ]] || return 1
  printf '%s' "${home}"
}

authorized_keys_path() {
  local user="$1" home
  if [[ -n "${KP_SSH_AUTHORIZED_KEYS:-}" ]]; then
    printf '%s' "${KP_SSH_AUTHORIZED_KEYS}"
    return 0
  fi
  home="$(home_dir_for_user "${user}")" || die "无法确定用户 ${user} 的家目录；可用 KP_SSH_AUTHORIZED_KEYS 指定 authorized_keys 路径。"
  printf '%s/.ssh/authorized_keys' "${home}"
}

file_owner() {
  stat -c '%u' "$1" 2>/dev/null || stat -f '%u' "$1" 2>/dev/null
}

file_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null
}

check_secure_directory() {
  local dir="$1" uid="$2" label="$3" owner mode
  [[ -d "${dir}" ]] || die "${label}不存在：${dir}。未做任何修改。"
  owner="$(file_owner "${dir}")"
  mode="$(file_mode "${dir}")"
  [[ -n "${owner}" && -n "${mode}" ]] || die "无法读取 ${label} 的权限信息：${dir}。未做任何修改。"
  if [[ "${owner}" != "${uid}" && "${owner}" != "0" ]]; then
    die "${label}的所有者不是用户或 root（${dir}），sshd StrictModes 会拒绝公钥登录。未做任何修改。"
  fi
  if (( (8#${mode} & 8#022) != 0 )); then
    die "${label}权限为 ${mode}，同组或其他用户可写（${dir}），sshd StrictModes 会拒绝公钥登录。未做任何修改。"
  fi
}

check_authorized_keys() {
  local user="$1" file="$2" strict_modes="$3"
  local uid owner mode dir home

  if [[ ! -e "${file}" ]]; then
    die "用户 ${user} 没有 authorized_keys（${file}）。为避免关闭密码登录后无法登录，未做任何修改。请先用 ssh-copy-id 部署公钥。"
  fi
  if [[ ! -f "${file}" ]]; then
    die "authorized_keys 不是普通文件：${file}。未做任何修改。"
  fi
  if command -v ssh-keygen >/dev/null 2>&1; then
    if ! ssh-keygen -l -f "${file}" >/dev/null 2>&1; then
      die "authorized_keys 中没有有效公钥：${file}。未做任何修改。"
    fi
  elif ! grep -Eq '(^|[[:space:]])(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)([[:space:]]|$)' "${file}"; then
    die "authorized_keys 中没有有效公钥：${file}。未做任何修改。"
  fi

  if [[ "${strict_modes}" != "no" ]]; then
    uid="$(id -u "${user}")"
    owner="$(file_owner "${file}")"
    mode="$(file_mode "${file}")"
    [[ -n "${owner}" && -n "${mode}" ]] || die "无法读取 authorized_keys 的权限信息：${file}。未做任何修改。"
    if [[ "${owner}" != "${uid}" && "${owner}" != "0" ]]; then
      die "authorized_keys 所有者不是 ${user} 或 root，sshd StrictModes 会拒绝该公钥：${file}。未做任何修改。"
    fi
    if (( (8#${mode} & 8#022) != 0 )); then
      die "authorized_keys 权限为 ${mode}，同组或其他用户可写：${file}。请执行 chmod 600 ${file} 后重试；未做任何修改。"
    fi

    dir="$(dirname -- "${file}")"
    check_secure_directory "${dir}" "${uid}" "authorized_keys 所在目录"
    if [[ -z "${KP_SSH_AUTHORIZED_KEYS:-}" ]]; then
      home="$(home_dir_for_user "${user}" || true)"
      if [[ -n "${home}" && "${file}" == "${home}/.ssh/authorized_keys" ]]; then
        check_secure_directory "${home}" "${uid}" "用户家目录"
      fi
    fi
  fi
}

detect_kbd_keyword() {
  local output="$1"
  if grep -q '^kbdinteractiveauthentication ' <<<"${output}"; then
    printf 'KbdInteractiveAuthentication'
  else
    printf 'ChallengeResponseAuthentication'
  fi
}

config_body() {
  local policy="$1" keyword="$2" root_password="${3:-0}"
  printf 'PubkeyAuthentication yes\n'
  if [[ "${policy}" == "key-only" ]]; then
    printf 'PasswordAuthentication no\n'
    printf '%s no\n' "${keyword}"
    printf 'PermitEmptyPasswords no\n'
    printf 'AuthenticationMethods publickey\n'
  else
    printf 'PasswordAuthentication yes\n'
    printf '%s yes\n' "${keyword}"
    printf 'PermitEmptyPasswords no\n'
    printf 'AuthenticationMethods any\n'
    if [[ "${root_password}" == "1" ]]; then
      printf 'PermitRootLogin yes\n'
    fi
  fi
}

main_config_target() {
  local target="${SSHD_CONFIG}"
  if [[ -L "${target}" ]]; then
    target="$(readlink -f "${target}" 2>/dev/null || true)"
    [[ -n "${target}" ]] || die "无法解析 sshd 主配置符号链接：${SSHD_CONFIG}"
  fi
  printf '%s' "${target}"
}

write_atomic() {
  local target="$1" mode="$2" source="$3"
  local dir tmp
  dir="$(dirname -- "${target}")"
  tmp="$(mktemp "${dir}/.kp-ssh.XXXXXX")" || return 1
  if ! cat "${source}" > "${tmp}"; then
    rm -f "${tmp}"
    return 1
  fi
  if ! chmod "${mode}" "${tmp}"; then
    rm -f "${tmp}"
    return 1
  fi
  if ! mv -f "${tmp}" "${target}"; then
    rm -f "${tmp}"
    return 1
  fi
}

validate_managed_block() {
  if ! awk -v begin="${BLOCK_BEGIN}" -v end="${BLOCK_END}" \
    -v old_begin="${LEGACY_BLOCK_BEGIN}" -v old_end="${LEGACY_BLOCK_END}" '
    $0 == begin || $0 == old_begin {
      if (inside) bad = 1
      inside = 1
      next
    }
    $0 == end || $0 == old_end {
      if (!inside) bad = 1
      inside = 0
      next
    }
    END {
      if (inside || bad) exit 1
    }
  ' "${SSHD_CONFIG}"; then
    die "sshd 配置中的 kp 托管块不完整，请手动检查后重试：${SSHD_CONFIG}"
  fi
}

has_managed_block() {
  grep -qF -e "${BLOCK_BEGIN}" -e "${LEGACY_BLOCK_BEGIN}" -- "${SSHD_CONFIG}" 2>/dev/null
}

strip_managed_block() {
  local dest="$1"
  awk -v begin="${BLOCK_BEGIN}" -v end="${BLOCK_END}" \
    -v old_begin="${LEGACY_BLOCK_BEGIN}" -v old_end="${LEGACY_BLOCK_END}" '
    $0 == begin || $0 == old_begin { skip = 1; next }
    $0 == end || $0 == old_end { skip = 0; next }
    !skip { print }
  ' "${SSHD_CONFIG}" > "${dest}"
}

build_main_with_block() {
  local policy="$1" keyword="$2" root_password="$3" dest="$4"
  local stripped="${SSH_TMP_DIR}/sshd_config.stripped"
  strip_managed_block "${stripped}"
  {
    printf '%s\n' "${BLOCK_BEGIN}"
    config_body "${policy}" "${keyword}" "${root_password}"
    printf '%s\n' "${BLOCK_END}"
    cat "${stripped}"
  } > "${dest}"
}

test_sshd_config() {
  local output
  if ! output="$("${SSHD_BIN}" -t -f "${SSHD_CONFIG}" 2>&1)"; then
    printf '%s\n' "${output}" >&2
    return 1
  fi
  return 0
}

# Restore files from the backup directory used by enable/revert.
restore_config_files() {
  local backup_dir="$1" had_dropin="$2" dropin_changed="$3" main_changed="$4"
  if [[ "${dropin_changed}" == "1" ]]; then
    if [[ "${had_dropin}" == "1" ]]; then
      cp -p "${backup_dir}/dropin.orig" "${AUTH_DROPIN}"
    else
      rm -f -- "${AUTH_DROPIN}"
    fi
  fi
  if [[ "${main_changed}" == "1" ]]; then
    cp -p "${backup_dir}/sshd_config.orig" "$(main_config_target)"
  fi
}

reload_sshd() {
  local candidate unit

  if [[ -n "${RELOAD_CMD}" ]]; then
    if bash -c "${RELOAD_CMD}"; then
      info "  SSH 服务已重新加载"
      return 0
    fi
    return 1
  fi

  if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
    unit=""
    for candidate in ssh.service sshd.service; do
      if systemctl is-active --quiet "${candidate}" 2>/dev/null; then
        unit="${candidate}"
        break
      fi
    done
    if [[ -n "${unit}" ]]; then
      if systemctl reload "${unit}" 2>/dev/null; then
        info "  SSH 服务已重新加载（${unit}）"
        return 0
      fi
      warn "systemctl reload ${unit} 失败。"
      return 1
    fi
    for candidate in ssh.socket sshd.socket; do
      if systemctl is-active --quiet "${candidate}" 2>/dev/null; then
        info "  ${candidate} 使用 socket 激活，新连接会读取更新后的 sshd 配置。"
        return 0
      fi
    done
    warn "未检测到运行中的 SSH 服务；配置会在 SSH 服务启动时生效。"
    return 0
  fi

  if command -v service >/dev/null 2>&1; then
    for candidate in ssh sshd; do
      if service "${candidate}" reload >/dev/null 2>&1; then
        info "  SSH 服务已重新加载（${candidate}）"
        return 0
      fi
    done
  fi

  if [[ -s /run/sshd.pid ]]; then
    local sshd_pid
    sshd_pid="$(cat /run/sshd.pid 2>/dev/null || true)"
    if [[ "${sshd_pid}" =~ ^[0-9]+$ ]] && kill -HUP "${sshd_pid}" 2>/dev/null; then
      info "  SSH 服务已重新加载"
      return 0
    fi
  fi

  warn "未能通知 sshd 重新加载配置（可能未安装或未运行）；配置会在 SSH 服务下次启动时生效。"
  return 0
}

apply_auth_policy() {
  local policy="$1"
  local explicit_user="${2:-}"
  local user current_output strict_modes authorized_keys keyword
  local tmp had_dropin=0 dropin_changed=0 main_changed=0
  local global_output user_output method=""
  local verifier="config_is_key_only"
  local label="仅密钥登录"
  local root_password=0

  if [[ "${policy}" == "password" ]]; then
    verifier="config_allows_password"
    label="密码登录"
  fi

  require_root "${policy}"
  require_sshd

  user="$(resolve_user "${explicit_user}")" || exit 1

  if [[ "${policy}" == "password" && "${user}" == "root" ]]; then
    root_password=1
    verifier="config_allows_password_root"
  fi

  if ! current_output="$(read_effective_config)"; then
    die "无法读取 sshd 当前生效配置，请先确认 sshd 能正常启动（可运行 sudo sshd -t 查看原因）。未做任何修改。"
  fi

  if [[ "${policy}" == "key-only" ]]; then
    strict_modes="$(config_value "${current_output}" strictmodes)"
    [[ -n "${strict_modes}" ]] || strict_modes="yes"
    authorized_keys="$(authorized_keys_path "${user}")" || exit 1
    check_authorized_keys "${user}" "${authorized_keys}" "${strict_modes}"
  fi

  keyword="$(detect_kbd_keyword "${current_output}")"

  SSH_TMP_DIR="$(mktemp -d)" || die "无法创建临时目录。"
  tmp="${SSH_TMP_DIR}"
  cp -p "${SSHD_CONFIG}" "${tmp}/sshd_config.orig" || die "无法备份 sshd 配置。"
  if [[ -e "${AUTH_DROPIN}" ]]; then
    if ! is_managed_dropin "${AUTH_DROPIN}"; then
      die "已存在非 kp 管理的文件：${AUTH_DROPIN}。未做任何修改。"
    fi
    cp -p "${AUTH_DROPIN}" "${tmp}/dropin.orig" || die "无法备份已有 drop-in。"
    had_dropin=1
  fi
  validate_managed_block

  # First try the dedicated drop-in (the normal Debian/Ubuntu layout).
  {
    printf '%s\n' "${DROPIN_MARKER}"
    config_body "${policy}" "${keyword}" "${root_password}"
  } > "${tmp}/dropin.new"
  if ! install -d -m 0755 "${SSHD_CONFIG_DIR}"; then
    die "无法创建 ${SSHD_CONFIG_DIR}，未做任何修改。"
  fi
  if ! write_atomic "${AUTH_DROPIN}" 0644 "${tmp}/dropin.new"; then
    die "无法写入 ${AUTH_DROPIN}，未做任何修改。"
  fi
  dropin_changed=1

  if ! test_sshd_config; then
    restore_config_files "${tmp}" "${had_dropin}" "${dropin_changed}" 0
    dropin_changed=0
    die "sshd 配置校验失败，已回滚。未启用${label}。"
  fi

  if ! global_output="$(read_effective_config)"; then
    restore_config_files "${tmp}" "${had_dropin}" "${dropin_changed}" 0
    dropin_changed=0
    die "写入后无法读取 sshd 生效配置，已回滚。未启用${label}。"
  fi

  if "${verifier}" "${global_output}"; then
    if ! user_output="$(read_effective_config "${user}")"; then
      restore_config_files "${tmp}" "${had_dropin}" "${dropin_changed}" 0
      dropin_changed=0
      die "无法读取用户 ${user} 的 sshd 生效配置，已回滚。未启用${label}。"
    fi
    if ! "${verifier}" "${user_output}"; then
      restore_config_files "${tmp}" "${had_dropin}" "${dropin_changed}" 0
      dropin_changed=0
      die "用户 ${user} 的 sshd 生效配置未达到目标状态（可能被 Match 规则覆盖），已回滚。未启用${label}。"
    fi
    method="dropin"
  else
    # The drop-in directory is not included (or an earlier setting wins):
    # fall back to a marked block at the top of the main sshd_config.
    restore_config_files "${tmp}" "${had_dropin}" "${dropin_changed}" 0
    dropin_changed=0

    local main_target main_mode
    main_target="$(main_config_target)"
    main_mode="$(file_mode "${SSHD_CONFIG}")"
    [[ -n "${main_mode}" ]] || main_mode="0644"
    build_main_with_block "${policy}" "${keyword}" "${root_password}" "${tmp}/main.new"
    if ! write_atomic "${main_target}" "${main_mode}" "${tmp}/main.new"; then
      die "无法写入 ${SSHD_CONFIG}，未做任何修改。"
    fi
    main_changed=1

    if ! test_sshd_config; then
      restore_config_files "${tmp}" "${had_dropin}" 0 "${main_changed}"
      main_changed=0
      die "sshd 配置校验失败，已回滚。未启用${label}。"
    fi
    if ! global_output="$(read_effective_config)" || ! "${verifier}" "${global_output}"; then
      restore_config_files "${tmp}" "${had_dropin}" 0 "${main_changed}"
      main_changed=0
      die "sshd 没有采用目标 SSH 认证配置（请检查 sshd_config 中覆盖它的设置），已回滚。未启用${label}。"
    fi
    if ! user_output="$(read_effective_config "${user}")" || ! "${verifier}" "${user_output}"; then
      restore_config_files "${tmp}" "${had_dropin}" 0 "${main_changed}"
      main_changed=0
      die "用户 ${user} 的 sshd 配置被 Match 规则覆盖，已回滚。未启用${label}。"
    fi
    method="main"
  fi

  if ! reload_sshd; then
    restore_config_files "${tmp}" "${had_dropin}" "${dropin_changed}" "${main_changed}"
    dropin_changed=0
    main_changed=0
    die "SSH 服务重新加载失败，已回滚本次配置。可运行 sudo sshd -t 检查并手动重载 sshd。"
  fi

  if [[ "${policy}" == "key-only" ]]; then
    info "已启用 SSH 仅密钥登录。"
    info "  验证用户：${user}"
    info "  公钥文件：${authorized_keys}"
  else
    info "已开启 SSH 密码登录（同时保留公钥登录）。"
    info "  登录用户：${user}"
    if [[ "${root_password}" == "1" ]]; then
      info "  已允许 root 使用密码登录（PermitRootLogin yes）。"
    fi
  fi
  if [[ "${method}" == "dropin" ]]; then
    info "  配置文件：${AUTH_DROPIN}"
  else
    info "  配置文件：${SSHD_CONFIG}（kp 托管块）"
  fi
  if [[ "${policy}" == "key-only" ]]; then
    info "  已关闭：PasswordAuthentication、KbdInteractiveAuthentication、PermitEmptyPasswords"
    info "  仅允许：publickey（PubkeyAuthentication yes）"
    info "当前已建立的 SSH 会话不会被断开；请保留当前会话，另开一个窗口确认公钥登录可用。"
    info "取消：sudo kp ssh cancel（或 sudo kp ssh revert）"
  else
    info "  已开启：PasswordAuthentication yes、KbdInteractiveAuthentication yes"
    info "  同时保留 PubkeyAuthentication yes，仍禁止空密码（PermitEmptyPasswords no）"
    info "  请另开一个窗口确认密码登录可用；不再需要时执行 sudo kp ssh cancel 恢复原配置。"
  fi
}

revert_auth_config() {
  local tmp main_target main_mode
  local dropin_changed=0 main_changed=0

  require_root "revert"
  require_sshd

  SSH_TMP_DIR="$(mktemp -d)" || die "无法创建临时目录。"
  tmp="${SSH_TMP_DIR}"
  cp -p "${SSHD_CONFIG}" "${tmp}/sshd_config.orig" || die "无法备份 sshd 配置。"
  validate_managed_block

  if [[ -e "${AUTH_DROPIN}" ]]; then
    if is_managed_dropin "${AUTH_DROPIN}"; then
      cp -p "${AUTH_DROPIN}" "${tmp}/dropin.orig" || die "无法备份 drop-in。"
      dropin_changed=1
    else
      warn "忽略非 kp 管理的文件：${AUTH_DROPIN}"
    fi
  fi
  if has_managed_block; then
    main_changed=1
  fi

  if [[ "${dropin_changed}" == "0" && "${main_changed}" == "0" ]]; then
    info "未发现 kp 写入的 SSH 认证配置，无需撤销。"
    return 0
  fi

  # Prepare the stripped main config before deleting anything.
  if [[ "${main_changed}" == "1" ]]; then
    main_target="$(main_config_target)"
    main_mode="$(file_mode "${SSHD_CONFIG}")"
    [[ -n "${main_mode}" ]] || main_mode="0644"
    if ! strip_managed_block "${tmp}/sshd_config.stripped"; then
      die "无法生成移除托管块后的 sshd 配置，未做任何修改。"
    fi
  fi

  if [[ "${main_changed}" == "1" ]]; then
    if ! write_atomic "${main_target}" "${main_mode}" "${tmp}/sshd_config.stripped"; then
      restore_config_files "${tmp}" 1 0 1
      die "无法写入 ${SSHD_CONFIG}，未做任何修改。"
    fi
  fi
  if [[ "${dropin_changed}" == "1" ]]; then
    if ! rm -f -- "${AUTH_DROPIN}"; then
      restore_config_files "${tmp}" 1 0 "${main_changed}"
      die "无法删除 ${AUTH_DROPIN}，已回滚。"
    fi
  fi

  if ! test_sshd_config; then
    restore_config_files "${tmp}" 1 "${dropin_changed}" "${main_changed}"
    die "sshd 配置校验失败，已回滚。"
  fi
  if ! reload_sshd; then
    restore_config_files "${tmp}" 1 "${dropin_changed}" "${main_changed}"
    die "SSH 服务重新加载失败，已回滚。"
  fi

  info "已撤销 kp 写入的 SSH 认证配置，并重新加载 sshd。"
  info "提示：其它配置文件中的认证设置现在重新生效，请用 sudo kp ssh status 确认。"
}

status_ssh() {
  local explicit_user="${1:-}"
  local user output strict password pubkey kbvalue empty methods rootlogin
  local keyword dropin_state main_state keys_state
  local authorized_keys

  require_sshd
  if ! output="$(read_effective_config)"; then
    die "无法读取 sshd 生效配置；请使用 sudo kp ssh status，并检查 sshd -t 是否通过。"
  fi

  password="$(config_value "${output}" passwordauthentication)"
  pubkey="$(config_value "${output}" pubkeyauthentication)"
  if grep -q '^kbdinteractiveauthentication ' <<<"${output}"; then
    keyword="KbdInteractiveAuthentication"
    kbvalue="$(config_value "${output}" kbdinteractiveauthentication)"
  else
    keyword="ChallengeResponseAuthentication"
    kbvalue="$(config_value "${output}" challengeresponseauthentication)"
  fi
  empty="$(config_value "${output}" permitemptypasswords)"
  methods="$(config_value "${output}" authenticationmethods)"
  strict="$(config_value "${output}" strictmodes)"
  rootlogin="$(config_value "${output}" permitrootlogin)"

  info "=== SSH 登录认证状态 ==="
  printf '%-32s %s\n' 'PasswordAuthentication' "${password:-unknown}"
  printf '%-32s %s\n' "${keyword}" "${kbvalue:-unknown}"
  printf '%-32s %s\n' 'PubkeyAuthentication' "${pubkey:-unknown}"
  printf '%-32s %s\n' 'PermitEmptyPasswords' "${empty:-unknown}"
  printf '%-32s %s\n' 'AuthenticationMethods' "${methods:-unknown}"
  printf '%-32s %s\n' 'PermitRootLogin' "${rootlogin:-unknown}"
  printf '%-32s %s\n' 'StrictModes' "${strict:-unknown}"

  dropin_state="未写入"
  if [[ -e "${AUTH_DROPIN}" ]]; then
    if is_managed_dropin "${AUTH_DROPIN}"; then
      dropin_state="已写入 ${AUTH_DROPIN}"
    else
      dropin_state="存在非 kp 管理的文件 ${AUTH_DROPIN}"
    fi
  fi
  main_state="未写入"
  if has_managed_block; then
    main_state="已写入 ${SSHD_CONFIG} 顶部托管块"
  fi
  info "kp drop-in：${dropin_state}"
  info "kp 主配置块：${main_state}"

  if config_is_key_only "${output}"; then
    info "结论：已关闭密码登录，仅允许公钥认证。"
  elif config_allows_password "${output}"; then
    info "结论：未关闭密码登录（密码登录已开启，公钥登录保留）。"
  else
  info "结论：未关闭密码登录（当前认证配置未匹配 kp 预设）。"
  fi
  if config_allows_password "${output}" && [[ "${rootlogin}" != "yes" ]]; then
    info "提示：PermitRootLogin 为 ${rootlogin:-unknown}，root 用户仍不能使用密码登录；需要时运行 sudo kp ssh password --user root。"
  fi

  user="$(resolve_user "${explicit_user}")" || exit 1
  authorized_keys="$(authorized_keys_path "${user}")" || exit 1
  if [[ ! -f "${authorized_keys}" ]]; then
    keys_state="未找到 ${authorized_keys}"
  elif command -v ssh-keygen >/dev/null 2>&1; then
    local key_count
    key_count="$(ssh-keygen -l -f "${authorized_keys}" 2>/dev/null | wc -l | tr -d ' ')"
    if [[ "${key_count}" == "0" ]]; then
      keys_state="没有有效公钥：${authorized_keys}"
    else
      keys_state="${key_count} 个有效公钥：${authorized_keys}"
    fi
  else
    keys_state="已找到 ${authorized_keys}"
  fi
  info "登录用户：${user}"
  info "可用公钥：${keys_state}"
}

main() {
  local action="${1:-status}"
  local option_user=""
  if (($# > 0)); then
    shift
  fi

  case "${action}" in
    status|key-only|enable|password|revert|restore|cancel)
      while (($# > 0)); do
        case "$1" in
          --user)
            (($# >= 2)) || die "--user 需要一个用户名。"
            option_user="$2"
            shift 2
            ;;
          --user=*)
            option_user="${1#--user=}"
            shift
            ;;
          -h|--help|help)
            usage
            return 0
            ;;
          *)
            die "未知参数：$1"
            ;;
        esac
      done
      ;;
    -h|--help|help)
      usage
      return 0
      ;;
    *)
      usage >&2
      return 1
      ;;
  esac

  case "${action}" in
    status) status_ssh "${option_user}" ;;
    key-only|enable) apply_auth_policy key-only "${option_user}" ;;
    password) apply_auth_policy password "${option_user}" ;;
    revert|restore|cancel) revert_auth_config ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
