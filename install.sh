#!/usr/bin/env bash
set -Eeuo pipefail
umask 022

ARCHIVE_URL="${KP_ARCHIVE_URL:-https://github.com/somekitchen/kp/archive/refs/heads/main.tar.gz}"
INSTALL_DIR="${KP_INSTALL_DIR:-/usr/local/lib/kp}"
BIN_PATH="${KP_BIN:-/usr/local/bin/kl}"
ALLOW_NONROOT="${KP_ALLOW_NONROOT:-0}"

info() { printf '==> %s\n' "$*"; }
warn() { printf '警告：%s\n' "$*" >&2; }
die() { printf '错误：%s\n' "$*" >&2; exit 1; }

if [[ "${EUID}" -ne 0 && "${ALLOW_NONROOT}" != "1" ]]; then
  die "请使用 sudo 执行安装。"
fi

for cmd in curl tar install; do
  command -v "${cmd}" >/dev/null 2>&1 || die "缺少命令：${cmd}"
done

SCRIPT_SOURCE="${BASH_SOURCE[0]:-}"
SCRIPT_DIR=""
if [[ -n "${SCRIPT_SOURCE}" ]]; then
  SCRIPT_DIR="$(cd -- "$(dirname -- "${SCRIPT_SOURCE}")" 2>/dev/null && pwd || true)"
fi
TMP_DIR=""

cleanup() {
  if [[ -n "${TMP_DIR}" && -d "${TMP_DIR}" ]]; then
    rm -rf -- "${TMP_DIR}"
  fi
}
trap cleanup EXIT

if [[ -n "${SCRIPT_DIR}" && -f "${SCRIPT_DIR}/scripts/deploy-nginx-proxy-stack.sh" ]]; then
  SOURCE_DIR="${SCRIPT_DIR}"
  info "使用当前目录安装 kp"
else
  TMP_DIR="$(mktemp -d)"
  info "下载 kp 最新版本"
  curl -fsSL --retry 3 --connect-timeout 15 --proto '=https' --tlsv1.2 \
    -o "${TMP_DIR}/kp.tar.gz" "${ARCHIVE_URL}"
  mkdir -p "${TMP_DIR}/source"
  tar -xzf "${TMP_DIR}/kp.tar.gz" -C "${TMP_DIR}/source" --strip-components=1
  SOURCE_DIR="${TMP_DIR}/source"
fi

for file in \
  scripts/deploy-nginx-proxy-stack.sh \
  scripts/kl.sh \
  scripts/lib/static-site.sh \
  scripts/uninstall-nginx-xhttp-reality.sh; do
  [[ -f "${SOURCE_DIR}/${file}" ]] || die "安装包缺少文件：${file}"
done

install -d -m 0755 "${INSTALL_DIR}" "${INSTALL_DIR}/scripts/lib" "$(dirname "${BIN_PATH}")"
install -m 0755 "${SOURCE_DIR}/scripts/deploy-nginx-proxy-stack.sh" "${INSTALL_DIR}/scripts/"
install -m 0755 "${SOURCE_DIR}/scripts/kl.sh" "${INSTALL_DIR}/scripts/"
install -m 0755 "${SOURCE_DIR}/scripts/uninstall-nginx-xhttp-reality.sh" "${INSTALL_DIR}/scripts/"
install -m 0644 "${SOURCE_DIR}/scripts/lib/static-site.sh" "${INSTALL_DIR}/scripts/lib/"

tmp_wrapper="$(mktemp "$(dirname "${BIN_PATH}")/.kl.XXXXXX")"
{
  printf '#!/usr/bin/env bash\n'
  printf 'set -euo pipefail\n'
  printf 'exec bash %q "$@"\n' "${INSTALL_DIR}/scripts/kl.sh"
} >"${tmp_wrapper}"
chmod 0755 "${tmp_wrapper}"
mv -f "${tmp_wrapper}" "${BIN_PATH}"

info "安装完成：${BIN_PATH}"
info "安装目录：${INSTALL_DIR}"
info "安装全部协议：sudo kl install"
info "卸载全部协议：sudo kl uninstall"
info "查看帮助：kl help"
