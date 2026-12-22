#!/usr/bin/env bash
set -Eeuo pipefail
umask 022

# Self-update for kp: download the latest source archive, then run the
# archive's own installer against the current installation directory.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="${KP_INSTALL_DIR:-$(cd -- "${SCRIPT_DIR}/.." && pwd)}"
ARCHIVE_URL="${KP_UPDATE_URL:-${KP_ARCHIVE_URL:-https://github.com/somekitchen/kp/archive/refs/heads/main.tar.gz}}"
ARCHIVE_SHA256="${KP_ARCHIVE_SHA256:-}"
ALLOW_NONROOT="${KP_ALLOW_NONROOT:-0}"
TMP_DIR=""

info() {
  printf '==> %s\n' "$*"
}

warn() {
  printf '警告：%s\n' "$*" >&2
}

die() {
  printf '错误：%s\n' "$*" >&2
  exit 1
}

cleanup() {
  if [[ -n "${TMP_DIR}" && -d "${TMP_DIR}" ]]; then
    rm -rf -- "${TMP_DIR}"
  fi
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
用法：
  sudo kp update

从 kp 的 main 分支下载最新源码归档，并用归档内的安装器覆盖更新当前已安装的
kp 程序文件。不会改动代理节点、状态文件、证书或 SSH 配置。

环境变量：
  KP_UPDATE_URL     更新包地址，默认使用 main 分支源码归档
  KP_ARCHIVE_URL    兼容安装器的更新包地址（未设置 KP_UPDATE_URL 时使用）
  KP_ARCHIVE_SHA256 更新包 SHA-256；设置后会在解压前校验
  KP_BIN            当前 kp 可执行文件路径；默认自动定位，否则使用安装器默认值
  KP_INSTALL_DIR    当前 kp 安装目录；默认自动定位
EOF
}

case "${1:-}" in
  -h|--help|help)
    usage
    exit 0
    ;;
  "")
    ;;
  *)
    usage >&2
    die "未知参数：${1}"
    ;;
esac

if [[ "${EUID}" -ne 0 && "${ALLOW_NONROOT}" != "1" ]]; then
  die "请使用 sudo 执行更新：sudo kp update"
fi

for cmd in curl tar; do
  command -v "${cmd}" >/dev/null 2>&1 || die "缺少命令：${cmd}"
done

[[ -z "${ARCHIVE_SHA256}" || "${ARCHIVE_SHA256}" =~ ^[0-9A-Fa-f]{64}$ ]] \
  || die "KP_ARCHIVE_SHA256 必须是 64 位十六进制 SHA-256。"

[[ -f "${INSTALL_DIR}/scripts/kp.sh" ]] \
  || die "未找到已安装的 kp：${INSTALL_DIR}"

resolve_bin_path() {
  local candidate resolved script_real
  if [[ -n "${KP_BIN:-}" ]]; then
    printf '%s' "${KP_BIN}"
    return 0
  fi
  candidate="$(type -P kp 2>/dev/null || true)"
  if [[ -n "${candidate}" ]]; then
    resolved="$(readlink -f "${candidate}" 2>/dev/null || true)"
    script_real="$(readlink -f "${SCRIPT_DIR}/kp.sh" 2>/dev/null || true)"
    if [[ -n "${resolved}" && "${resolved}" != "${script_real}" ]] \
      && grep -Fq -- "${INSTALL_DIR}/scripts/kp.sh" "${candidate}" 2>/dev/null; then
      printf '%s' "${candidate}"
      return 0
    fi
  fi
  return 1
}

old_version="unknown"
if [[ -f "${INSTALL_DIR}/VERSION" ]]; then
  old_version="$(tr -d '[:space:]' <"${INSTALL_DIR}/VERSION")"
fi

bin_path="$(resolve_bin_path || true)"
if [[ -z "${bin_path}" ]]; then
  info "未定位到 kp 可执行文件，将使用安装器默认路径；可用 KP_BIN 指定。"
fi

TMP_DIR="$(mktemp -d)" || die "无法创建临时目录。"
info "当前版本：${old_version}"
info "正在下载 kp 最新版本..."

if ! curl -fsSL --retry 3 --connect-timeout 15 --proto '=https' --tlsv1.2 \
  -o "${TMP_DIR}/kp.tar.gz" "${ARCHIVE_URL}"; then
  die "下载 kp 更新包失败：${ARCHIVE_URL}"
fi

if [[ -n "${ARCHIVE_SHA256}" ]]; then
  command -v sha256sum >/dev/null 2>&1 || die "缺少命令：sha256sum"
  if ! printf '%s  %s\n' "${ARCHIVE_SHA256}" "${TMP_DIR}/kp.tar.gz" | sha256sum -c - >/dev/null; then
    die "更新包 SHA-256 校验失败，未修改已安装的 kp。"
  fi
  info "更新包 SHA-256 校验通过"
else
  warn "未指定 KP_ARCHIVE_SHA256；生产环境建议固定版本 URL 并校验摘要。"
fi

mkdir -p "${TMP_DIR}/source"
if ! tar -xzf "${TMP_DIR}/kp.tar.gz" -C "${TMP_DIR}/source" --strip-components=1; then
  die "解压 kp 更新包失败，未修改已安装的 kp。"
fi

[[ -f "${TMP_DIR}/source/install.sh" ]] || die "更新包缺少 install.sh，未修改已安装的 kp。"
[[ -f "${TMP_DIR}/source/VERSION" ]] || die "更新包缺少 VERSION，未修改已安装的 kp。"

new_version="$(tr -d '[:space:]' <"${TMP_DIR}/source/VERSION")"
info "目标版本：${new_version}"

if [[ -n "${bin_path}" ]]; then
  if KP_INSTALL_DIR="${INSTALL_DIR}" KP_BIN="${bin_path}" bash "${TMP_DIR}/source/install.sh"; then
    :
  else
    rc=$?
    die "kp 更新失败，安装器退出码：${rc}"
  fi
else
  if KP_INSTALL_DIR="${INSTALL_DIR}" bash "${TMP_DIR}/source/install.sh"; then
    :
  else
    rc=$?
    die "kp 更新失败，安装器退出码：${rc}"
  fi
fi

if [[ "${old_version}" == "${new_version}" ]]; then
  info "kp 已更新，版本号未变化：${new_version}"
else
  info "kp 已更新：${old_version} -> ${new_version}"
fi
