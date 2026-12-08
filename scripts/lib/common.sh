#!/usr/bin/env bash
# Shared helpers for kp's Bash entry points.

acquire_kp_lock() {
  local lock_file="$1"
  local timeout="${2:-30}"

  # The uninstaller may invoke the deployer while already holding this lock.
  if [[ "${KP_LOCK_HELD:-0}" == "1" ]]; then
    return 0
  fi

  command -v flock >/dev/null 2>&1 || die "缺少 flock，请安装 util-linux。"
  [[ "${timeout}" =~ ^[1-9][0-9]*$ ]] || die "锁等待时间必须是正整数：${timeout}"
  install -d -m 0755 "$(dirname "${lock_file}")"
  exec 9>"${lock_file}"
  flock -w "${timeout}" 9 || die "另一个 kp 部署或卸载操作正在运行，等待 ${timeout}s 后仍未获得锁。"
}

kp_read_version() {
  local version_file="${1:-}"
  if [[ -n "${version_file}" && -r "${version_file}" ]]; then
    tr -d '[:space:]' <"${version_file}"
  else
    printf 'unknown'
  fi
}

kp_find_version_file() {
  local script_dir="$1"
  local candidate parent_dir
  parent_dir="$(cd -- "${script_dir}/.." && pwd)"
  for candidate in "${script_dir}/VERSION" "${parent_dir}/VERSION"; do
    if [[ -r "${candidate}" ]]; then
      printf '%s' "${candidate}"
      return 0
    fi
  done
  return 1
}

display_secret() {
  local value="${1:-}"
  if [[ "${SHOW_SECRETS:-0}" == "1" ]]; then
    printf '%s' "${value}"
  else
    printf '<已隐藏，使用 --show-secrets 查看>'
  fi
}

absolute_path_is_safe() {
  local path="${1:-}"
  [[ "${path}" == /* ]] || return 1
  [[ "${path}" == "/" ]] && return 1
  case "${path}" in
    *"/../"*|*"/.."|*"/./"*|*"/.") return 1 ;;
  esac
}
