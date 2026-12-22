#!/usr/bin/env bash
set -Eeuo pipefail
umask 022

ARCHIVE_URL="${KP_ARCHIVE_URL:-https://github.com/somekitchen/kp/archive/refs/heads/main.tar.gz}"
ARCHIVE_SHA256="${KP_ARCHIVE_SHA256:-}"
INSTALL_DIR="${KP_INSTALL_DIR:-/usr/local/lib/kp}"
BIN_PATH="${KP_BIN:-/usr/local/bin/kp}"
ALLOW_NONROOT="${KP_ALLOW_NONROOT:-0}"
LOCK_FILE="${KP_LOCK_FILE:-/run/kp-proxy-stack.lock}"
LOCK_TIMEOUT="${KP_LOCK_TIMEOUT:-30}"

info() { printf '==> %s\n' "$*"; }
warn() { printf '警告：%s\n' "$*" >&2; }
die() { printf '错误：%s\n' "$*" >&2; exit 1; }

if [[ "${EUID}" -ne 0 && "${ALLOW_NONROOT}" != "1" ]]; then
  die "请使用 sudo 执行安装。"
fi

for cmd in curl tar install flock sha256sum; do
  command -v "${cmd}" >/dev/null 2>&1 || die "缺少命令：${cmd}"
done

[[ "${LOCK_TIMEOUT}" =~ ^[1-9][0-9]*$ ]] || die "KP_LOCK_TIMEOUT 必须是正整数。"
[[ -z "${ARCHIVE_SHA256}" || "${ARCHIVE_SHA256}" =~ ^[0-9A-Fa-f]{64}$ ]] \
  || die "KP_ARCHIVE_SHA256 必须是 64 位十六进制 SHA-256。"

install -d -m 0755 "$(dirname "${LOCK_FILE}")"
exec 9>"${LOCK_FILE}"
flock -w "${LOCK_TIMEOUT}" 9 || die "另一个 kp 操作正在运行，等待 ${LOCK_TIMEOUT}s 后仍未获得锁。"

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
  if [[ -n "${ARCHIVE_SHA256}" ]]; then
    printf '%s  %s\n' "${ARCHIVE_SHA256}" "${TMP_DIR}/kp.tar.gz" | sha256sum -c - >/dev/null
    info "安装包 SHA-256 校验通过"
  else
    warn "未指定 KP_ARCHIVE_SHA256；生产环境建议使用固定版本 URL 并校验摘要。"
  fi
  mkdir -p "${TMP_DIR}/source"
  tar -xzf "${TMP_DIR}/kp.tar.gz" -C "${TMP_DIR}/source" --strip-components=1
  SOURCE_DIR="${TMP_DIR}/source"
fi

for file in \
  scripts/bbr-network-tune.sh \
  scripts/deploy-nginx-proxy-stack.sh \
  scripts/fail2ban.sh \
  scripts/install-web-panel.sh \
  scripts/kp.sh \
  scripts/lib/common.sh \
  scripts/lib/static-site.sh \
  scripts/ssh-key-only.sh \
  scripts/uninstall-web-panel.sh \
  scripts/uninstall-nginx-xhttp-reality.sh \
  scripts/update-kp.sh \
  web/app.js \
  web/index.html \
  web/server.py \
  web/styles.css \
  VERSION; do
  [[ -f "${SOURCE_DIR}/${file}" ]] || die "安装包缺少文件：${file}"
done

install -d -m 0755 "${INSTALL_DIR}" "${INSTALL_DIR}/scripts/lib" "${INSTALL_DIR}/web" "$(dirname "${BIN_PATH}")"
install -m 0755 "${SOURCE_DIR}/scripts/bbr-network-tune.sh" "${INSTALL_DIR}/scripts/"
install -m 0755 "${SOURCE_DIR}/scripts/deploy-nginx-proxy-stack.sh" "${INSTALL_DIR}/scripts/"
install -m 0755 "${SOURCE_DIR}/scripts/fail2ban.sh" "${INSTALL_DIR}/scripts/"
install -m 0755 "${SOURCE_DIR}/scripts/install-web-panel.sh" "${INSTALL_DIR}/scripts/"
install -m 0755 "${SOURCE_DIR}/scripts/kp.sh" "${INSTALL_DIR}/scripts/"
install -m 0755 "${SOURCE_DIR}/scripts/ssh-key-only.sh" "${INSTALL_DIR}/scripts/"
install -m 0755 "${SOURCE_DIR}/scripts/uninstall-web-panel.sh" "${INSTALL_DIR}/scripts/"
install -m 0755 "${SOURCE_DIR}/scripts/uninstall-nginx-xhttp-reality.sh" "${INSTALL_DIR}/scripts/"
install -m 0755 "${SOURCE_DIR}/scripts/update-kp.sh" "${INSTALL_DIR}/scripts/"
install -m 0644 "${SOURCE_DIR}/scripts/lib/common.sh" "${INSTALL_DIR}/scripts/lib/"
install -m 0644 "${SOURCE_DIR}/scripts/lib/static-site.sh" "${INSTALL_DIR}/scripts/lib/"
install -m 0755 "${SOURCE_DIR}/web/server.py" "${INSTALL_DIR}/web/server.py"
install -m 0644 "${SOURCE_DIR}/web/index.html" "${INSTALL_DIR}/web/index.html"
install -m 0644 "${SOURCE_DIR}/web/styles.css" "${INSTALL_DIR}/web/styles.css"
install -m 0644 "${SOURCE_DIR}/web/app.js" "${INSTALL_DIR}/web/app.js"
install -m 0644 "${SOURCE_DIR}/VERSION" "${INSTALL_DIR}/VERSION"

tmp_wrapper="$(mktemp "$(dirname "${BIN_PATH}")/.kp.XXXXXX")"
{
  printf '#!/usr/bin/env bash\n'
  printf 'set -euo pipefail\n'
  printf 'exec bash %q "$@"\n' "${INSTALL_DIR}/scripts/kp.sh"
} >"${tmp_wrapper}"
chmod 0755 "${tmp_wrapper}"
mv -f "${tmp_wrapper}" "${BIN_PATH}"
rm -f "${INSTALL_DIR}/scripts/kl.sh"

LEGACY_BIN="${KP_LEGACY_BIN:-$(dirname "${BIN_PATH}")/kl}"
if [[ "${LEGACY_BIN}" != "${BIN_PATH}" ]]; then
  if [[ -e "${LEGACY_BIN}" && ! -L "${LEGACY_BIN}" ]]; then
    if grep -qE 'scripts/k[pl]\.sh' "${LEGACY_BIN}" 2>/dev/null; then
      rm -f "${LEGACY_BIN}"
    else
      warn "已存在非本工具安装的 ${LEGACY_BIN}，未覆盖。"
    fi
  fi
  if [[ ! -e "${LEGACY_BIN}" && ! -L "${LEGACY_BIN}" ]]; then
    if ln -s "${BIN_PATH}" "${LEGACY_BIN}" 2>/dev/null; then
      info "兼容旧命令：${LEGACY_BIN} -> ${BIN_PATH}"
    else
      warn "无法创建兼容链接 ${LEGACY_BIN}。"
    fi
  fi
fi

info "安装完成：${BIN_PATH}"
info "安装目录：${INSTALL_DIR}"
info "安装全部协议：sudo kp install all"
info "卸载全部协议：sudo kp uninstall all"
info "网络调优：sudo kp bbr plan；sudo kp bbr apply"
info "查看帮助：kp help"
