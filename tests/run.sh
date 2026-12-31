#!/usr/bin/env bash
set -Eeuo pipefail
# Subshell assignments are intentional: each test gets an isolated environment.
# shellcheck disable=SC2030,SC2031

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_ROOT="$(mktemp -d)"
TESTS=0
FAILURES=0
CURRENT_TEST=""

cleanup() {
  rm -rf -- "${TMP_ROOT}"
}
trap cleanup EXIT

pass() {
  printf 'ok - %s\n' "${CURRENT_TEST}"
}

fail() {
  printf 'not ok - %s: %s\n' "${CURRENT_TEST}" "$*" >&2
  exit 1
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  [[ "${expected}" == "${actual}" ]] || fail "expected '${expected}', got '${actual}'"
}

assert_file_contains() {
  local file="$1"
  local expected="$2"
  [[ -f "${file}" ]] || fail "missing file: ${file}"
  grep -Fq -- "${expected}" "${file}" || fail "${file} does not contain '${expected}'"
}

run_test() {
  local name="$1"
  shift
  TESTS=$((TESTS + 1))
  CURRENT_TEST="${name}"
  if ("$@"); then
    pass
  else
    FAILURES=$((FAILURES + 1))
    printf 'not ok - %s: test command failed\n' "${CURRENT_TEST}" >&2
  fi
}

write_fake_sshd() {
  local path="$1"
  cat >"${path}" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
mode=""
ssh_user=""
args=("$@")
i=0
while (( i < ${#args[@]} )); do
  case "${args[$i]}" in
    -t) mode="test" ;;
    -T) mode="show" ;;
    -C)
      i=$((i + 1))
      spec="${args[$i]}"
      ssh_user="${spec#user=}"
      ssh_user="${ssh_user%%,*}"
      ;;
  esac
  i=$((i + 1))
done
[[ -n "${mode}" ]] || { echo "unexpected sshd args: $*" >&2; exit 2; }
if [[ "${mode}" == "test" ]]; then
  [[ ! -f "${FAKE_SSHD_BROKEN:-}" ]] || { echo "fake sshd: bad config" >&2; exit 1; }
  exit 0
fi
pw="yes"
pk="yes"
kb="yes"
ep="no"
am="any"
prl="prohibit-password"
apply() {
  local file="$1"
  [[ -f "${file}" ]] || return 0
  if grep -Eiq '^[[:space:]]*PasswordAuthentication[[:space:]]+no[[:space:]]*$' "${file}"; then pw="no"; fi
  if grep -Eiq '^[[:space:]]*PasswordAuthentication[[:space:]]+yes[[:space:]]*$' "${file}"; then pw="yes"; fi
  if grep -Eiq '^[[:space:]]*PubkeyAuthentication[[:space:]]+yes[[:space:]]*$' "${file}"; then pk="yes"; fi
  if grep -Eiq '^[[:space:]]*KbdInteractiveAuthentication[[:space:]]+no[[:space:]]*$' "${file}"; then kb="no"; fi
  if grep -Eiq '^[[:space:]]*ChallengeResponseAuthentication[[:space:]]+no[[:space:]]*$' "${file}"; then kb="no"; fi
  if grep -Eiq '^[[:space:]]*PermitEmptyPasswords[[:space:]]+no[[:space:]]*$' "${file}"; then ep="no"; fi
  if grep -Eiq '^[[:space:]]*AuthenticationMethods[[:space:]]+publickey[[:space:]]*$' "${file}"; then am="publickey"; fi
  if grep -Eiq '^[[:space:]]*PermitRootLogin[[:space:]]+yes[[:space:]]*$' "${file}"; then prl="yes"; fi
  if grep -Eiq '^[[:space:]]*PermitRootLogin[[:space:]]+(prohibit-password|without-password|no)[[:space:]]*$' "${file}"; then prl="without-password"; fi
  return 0
}
if [[ "${FAKE_SSHD_INCLUDE_DROPIN:-1}" == "1" ]]; then
  apply "${FAKE_SSHD_DROPIN}"
fi
apply "${FAKE_SSHD_CONFIG}"
if [[ -n "${ssh_user}" && "${FAKE_SSHD_PASSWORD_USER:-}" == "${ssh_user}" ]]; then
  pw="yes"
  kb="yes"
  am="any"
fi
printf 'passwordauthentication %s\n' "${pw}"
printf 'pubkeyauthentication %s\n' "${pk}"
printf 'kbdinteractiveauthentication %s\n' "${kb}"
printf 'permitemptypasswords %s\n' "${ep}"
printf 'authenticationmethods %s\n' "${am}"
printf 'permitrootlogin %s\n' "${prl}"
printf 'strictmodes yes\n'
SCRIPT
  chmod 0755 "${path}"
}

prepare_ssh_test_env() {
  local base="$1" current_user
  mkdir -p "${base}/bin" "${base}/etc/sshd_config.d" "${base}/ssh"
  ssh-keygen -q -t ed25519 -N "" -f "${base}/id"
  cp "${base}/id.pub" "${base}/ssh/authorized_keys"
  chmod 600 "${base}/ssh/authorized_keys"
  printf 'Include %s/etc/sshd_config.d/*.conf\n#PasswordAuthentication yes\n' "${base}" \
    >"${base}/etc/sshd_config"
  write_fake_sshd "${base}/bin/sshd"
  current_user="$(id -un)"
  export FAKE_SSHD_CONFIG="${base}/etc/sshd_config"
  export FAKE_SSHD_DROPIN="${base}/etc/sshd_config.d/00-kp-key-only.conf"
  export KP_ALLOW_NONROOT=1
  export KP_SSHD_BIN="${base}/bin/sshd"
  export KP_SSHD_CONFIG="${base}/etc/sshd_config"
  export KP_SSH_AUTHORIZED_KEYS="${base}/ssh/authorized_keys"
  export KP_SSH_USER="${current_user}"
  export KP_SSH_RELOAD_CMD="echo reload >> '${base}/reload.log'"
  export EXPECTED_SSH_USER="${current_user}"
}

test_shell_syntax() {
  local file
  for file in "${ROOT_DIR}"/install.sh "${ROOT_DIR}"/scripts/*.sh "${ROOT_DIR}"/scripts/lib/*.sh; do
    bash -n "${file}" || fail "syntax error in ${file}"
  done
}

test_version() {
  local expected actual
  expected="$(tr -d '[:space:]' <"${ROOT_DIR}/VERSION")"
  actual="$(bash "${ROOT_DIR}/scripts/kp.sh" version)"
  assert_eq "kp ${expected}" "${actual}"
}

test_local_installer_manifest() {
  local base="${TMP_ROOT}/installer"
  local fake_bin="${base}/bin"
  mkdir -p "${fake_bin}"
  cat >"${fake_bin}/flock" <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT
  chmod 0755 "${fake_bin}/flock"

  PATH="${fake_bin}:${PATH}" \
    KP_ALLOW_NONROOT=1 \
    KP_INSTALL_DIR="${base}/lib/kp" \
    KP_BIN="${base}/bin/kp" \
    KP_LOCK_FILE="${base}/kp.lock" \
    bash "${ROOT_DIR}/install.sh" >/dev/null

  [[ -x "${base}/bin/kp" ]]
  [[ -f "${base}/lib/kp/scripts/lib/common.sh" ]]
  [[ -f "${base}/lib/kp/VERSION" ]]
  [[ -x "${base}/lib/kp/web/server.py" ]]
  [[ -x "${base}/lib/kp/scripts/install-web-panel.sh" ]]
  [[ -x "${base}/lib/kp/scripts/uninstall-web-panel.sh" ]]
  [[ -x "${base}/lib/kp/scripts/bbr-network-tune.sh" ]]
  [[ -x "${base}/lib/kp/scripts/ssh-key-only.sh" ]]
  [[ -x "${base}/lib/kp/scripts/update-kp.sh" ]]
  [[ -x "${base}/lib/kp/scripts/fail2ban.sh" ]]
  assert_eq "kp $(tr -d '[:space:]' <"${ROOT_DIR}/VERSION")" "$("${base}/bin/kp" version)"

  printf '%s\n' 'installed-layout-password' >"${base}/panel-password"
  KP_ALLOW_NONROOT=1 \
    KP_WEB_SKIP_DEPS=1 \
    KP_INSTALL_DIR="${base}/lib/kp" \
    KP_WEB_INSTALL_DIR="${base}/lib/kp/web" \
    KP_WEB_CONFIG_DIR="${base}/etc/kp-web" \
    KP_WEB_STATE_DIR="${base}/var/lib/kp-web" \
    KP_WEB_LOG_DIR="${base}/var/log/kp-web" \
    KP_WEB_SERVICE_FILE="${base}/systemd/kp-web.service" \
    bash "${base}/lib/kp/scripts/install-web-panel.sh" \
      --non-interactive \
      --listen 127.0.0.1:18789 \
      --username admin \
      --password-file "${base}/panel-password" >/dev/null
  [[ -x "${base}/lib/kp/web/server.py" ]]
  [[ -f "${base}/etc/kp-web/auth.json" ]]
}

test_web_ui_assets() {
  local file
  for file in web/index.html web/styles.css web/app.js web/README.md; do
    [[ -s "${ROOT_DIR}/${file}" ]] || fail "missing web asset: ${file}"
  done
  grep -Fq './styles.css' "${ROOT_DIR}/web/index.html" || fail "stylesheet is not linked"
  grep -Fq './app.js' "${ROOT_DIR}/web/index.html" || fail "app script is not linked"
  grep -Fq 'data-view="deploy"' "${ROOT_DIR}/web/index.html" || fail "deployment view is missing"
  if command -v node >/dev/null 2>&1; then
    node --check "${ROOT_DIR}/web/app.js"
  fi
}

test_web_installer_noninteractive() {
  (
    local base="${TMP_ROOT}/web-installer"
    local password_file="${base}/password"
    mkdir -p "${base}"
    printf '%s\n' 'correct-horse-battery-staple' >"${password_file}"
    KP_ALLOW_NONROOT=1 \
      KP_WEB_SKIP_DEPS=1 \
      KP_INSTALL_DIR="${base}/lib/kp" \
      KP_WEB_INSTALL_DIR="${base}/lib/kp/web" \
      KP_WEB_CONFIG_DIR="${base}/etc/kp-web" \
      KP_WEB_STATE_DIR="${base}/var/lib/kp-web" \
      KP_WEB_LOG_DIR="${base}/var/log/kp-web" \
      KP_WEB_SERVICE_FILE="${base}/systemd/kp-web.service" \
      bash "${ROOT_DIR}/scripts/install-web-panel.sh" \
        --non-interactive \
        --listen 127.0.0.1:18787 \
        --username admin \
        --password-file "${password_file}" >/dev/null
    [[ -x "${base}/lib/kp/web/server.py" ]]
    [[ -f "${base}/lib/kp/web/index.html" ]]
    [[ -f "${base}/etc/kp-web/config.json" ]]
    [[ -f "${base}/etc/kp-web/auth.json" ]]
    [[ -f "${base}/systemd/kp-web.service" ]]
    python3 - "${base}/etc/kp-web/auth.json" "${base}/lib/kp/web/server.py" <<'PY'
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("server", sys.argv[2])
server = importlib.util.module_from_spec(spec)
spec.loader.exec_module(server)
with open(sys.argv[1], encoding="utf-8") as handle:
    auth = json.load(handle)
assert server.verify_password(auth, "admin", "correct-horse-battery-staple")
PY
    if grep -Fq 'correct-horse-battery-staple' "${base}/etc/kp-web/auth.json"; then
      fail "plaintext password was stored"
    fi

    KP_ALLOW_NONROOT=1 \
      KP_WEB_SKIP_SYSTEMD=1 \
      KP_INSTALL_DIR="${base}/lib/kp" \
      KP_WEB_INSTALL_DIR="${base}/lib/kp/web" \
      KP_WEB_CONFIG_DIR="${base}/etc/kp-web" \
      KP_WEB_STATE_DIR="${base}/var/lib/kp-web" \
      KP_WEB_LOG_DIR="${base}/var/log/kp-web" \
      KP_WEB_SERVICE_FILE="${base}/systemd/kp-web.service" \
      bash "${ROOT_DIR}/scripts/uninstall-web-panel.sh" --yes >/dev/null
    [[ ! -d "${base}/lib/kp/web" ]]
    [[ -f "${base}/etc/kp-web/auth.json" ]]

    KP_ALLOW_NONROOT=1 \
      KP_WEB_SKIP_SYSTEMD=1 \
      KP_WEB_CONFIG_DIR="${base}/etc/kp-web" \
      KP_WEB_STATE_DIR="${base}/var/lib/kp-web" \
      KP_WEB_LOG_DIR="${base}/var/log/kp-web" \
      bash "${ROOT_DIR}/scripts/uninstall-web-panel.sh" --yes --purge >/dev/null
    [[ ! -d "${base}/etc/kp-web" ]]
  )
}

test_web_installer_generated_credentials() {
  (
    local base="${TMP_ROOT}/web-generated"
    local output="${base}/output"
    mkdir -p "${base}"
    KP_ALLOW_NONROOT=1 \
      KP_WEB_SKIP_DEPS=1 \
      KP_INSTALL_DIR="${base}/lib/kp" \
      KP_WEB_INSTALL_DIR="${base}/lib/kp/web" \
      KP_WEB_CONFIG_DIR="${base}/etc/kp-web" \
      KP_WEB_STATE_DIR="${base}/var/lib/kp-web" \
      KP_WEB_LOG_DIR="${base}/var/log/kp-web" \
      KP_WEB_SERVICE_FILE="${base}/systemd/kp-web.service" \
      bash "${ROOT_DIR}/scripts/install-web-panel.sh" \
        --non-interactive \
        --listen 127.0.0.1:18788 >"${output}"
    grep -Fq '管理员账号：kp-' "${output}" || fail "generated username missing"
    grep -Fq '管理员密码：' "${output}" || fail "generated password missing"
    python3 - "${base}/etc/kp-web/auth.json" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as handle:
    auth = json.load(handle)
assert auth["username"].startswith("kp-")
assert auth["password_algo"] == "scrypt"
PY
  )
}

test_web_server_tests() {
  python3 "${ROOT_DIR}/tests/test_web_server.py"
  python3 "${ROOT_DIR}/tests/test_web_api.py"
}

test_kp_error_propagation() {
  local fake
  fake="${TMP_ROOT}/fake-deploy.sh"
  cat >"${fake}" <<'SCRIPT'
#!/usr/bin/env bash
exit 7
SCRIPT
  chmod 0755 "${fake}"

  local rc
  set +e
  KP_DEPLOY_SCRIPT="${fake}" bash -c 'source "$1"; run_deploy_action install' _ "${ROOT_DIR}/scripts/kp.sh" >/dev/null 2>&1
  rc=$?
  set -e
  assert_eq 7 "${rc}"
}

test_uninstall_error_propagation() {
  local fake
  fake="${TMP_ROOT}/fake-uninstall.sh"
  cat >"${fake}" <<'SCRIPT'
#!/usr/bin/env bash
exit 9
SCRIPT
  chmod 0755 "${fake}"

  local rc
  set +e
  KP_UNINSTALL_SCRIPT="${fake}" bash -c 'source "$1"; run_uninstall_action --mode xhttp' _ "${ROOT_DIR}/scripts/kp.sh" >/dev/null 2>&1
  rc=$?
  set -e
  assert_eq 9 "${rc}"
}

test_install_requires_target() {
  local output rc
  set +e
  output="$(bash "${ROOT_DIR}/scripts/kp.sh" install 2>&1)"
  rc=$?
  set -e
  assert_eq 1 "${rc}"
  grep -Fq 'kp install 必须指定目标' <<<"${output}" || fail "missing required-target error"
}

test_install_target_routing() {
  local fake_deploy="${TMP_ROOT}/route-deploy.sh"
  local args_file="${TMP_ROOT}/route-deploy-args"
  cat >"${fake_deploy}" <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${KP_ARGS_FILE}"
SCRIPT
  chmod 0755 "${fake_deploy}"

  KP_ARGS_FILE="${args_file}" KP_DEPLOY_SCRIPT="${fake_deploy}" \
    bash "${ROOT_DIR}/scripts/kp.sh" install xhttp --repair-existing
  assert_eq $'install\n--mode\nxhttp\n--no-install-cli\n--repair-existing' "$(cat "${args_file}")"

  local xr_args_file="${TMP_ROOT}/route-xhttp-reality-args"
  KP_ARGS_FILE="${xr_args_file}" KP_DEPLOY_SCRIPT="${fake_deploy}" \
    bash "${ROOT_DIR}/scripts/kp.sh" install xhttp-reality \
      --xhttp-reality-domain xr.example.com \
      --xhttp-reality-vless-encryption 1 \
      --xhttp-reality-vless-auth mlkem
  assert_eq $'install\n--mode\nxhttp-reality\n--no-install-cli\n--xhttp-reality-domain\nxr.example.com\n--xhttp-reality-vless-encryption\n1\n--xhttp-reality-vless-auth\nmlkem' "$(cat "${xr_args_file}")"

  local snell_args_file="${TMP_ROOT}/route-snell-args"
  KP_ARGS_FILE="${snell_args_file}" KP_DEPLOY_SCRIPT="${fake_deploy}" \
    bash "${ROOT_DIR}/scripts/kp.sh" install snell \
      --snell-host 203.0.113.10 --snell-port 6160
  assert_eq $'install\n--mode\nsnell\n--no-install-cli\n--snell-host\n203.0.113.10\n--snell-port\n6160' "$(cat "${snell_args_file}")"

  local output rc
  set +e
  output="$(bash "${ROOT_DIR}/scripts/kp.sh" install web 2>&1)"
  rc=$?
  set -e
  assert_eq 1 "${rc}"
  grep -Fq '未知安装目标：web' <<<"${output}" || fail "kp install web was not removed"
}

test_kp_mode_routing() {
  local fake_deploy="${TMP_ROOT}/route-mode-deploy.sh"
  local args_file="${TMP_ROOT}/route-mode-args"
  cat >"${fake_deploy}" <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${KP_ARGS_FILE}"
SCRIPT
  chmod 0755 "${fake_deploy}"

  KP_ARGS_FILE="${args_file}" KP_DEPLOY_SCRIPT="${fake_deploy}" \
    bash "${ROOT_DIR}/scripts/kp.sh" mode xhttp stream-up </dev/null
  assert_eq $'install\n--mode\nxhttp\n--xhttp-mode\nstream-up\n--no-install-cli' "$(cat "${args_file}")"

  KP_ARGS_FILE="${args_file}" KP_DEPLOY_SCRIPT="${fake_deploy}" \
    bash "${ROOT_DIR}/scripts/kp.sh" mode xhttp-reality auto </dev/null
  assert_eq $'install\n--mode\nxhttp-reality\n--xhttp-reality-mode\nauto\n--no-install-cli' "$(cat "${args_file}")"

  local output rc
  set +e
  output="$(bash "${ROOT_DIR}/scripts/kp.sh" mode reality stream-up 2>&1)"
  rc=$?
  set -e
  assert_eq 1 "${rc}"
  grep -Fq '上行模式仅支持' <<<"${output}" || fail "reality mode switch was not rejected"

  set +e
  output="$(bash "${ROOT_DIR}/scripts/kp.sh" mode xhttp bogus 2>&1)"
  rc=$?
  set -e
  assert_eq 1 "${rc}"
  grep -Fq '上行模式只能是' <<<"${output}" || fail "invalid mode was accepted"
}

test_install_rejects_legacy_mode() {
  local output rc
  set +e
  output="$(bash "${ROOT_DIR}/scripts/kp.sh" install --mode xhttp 2>&1)"
  rc=$?
  set -e
  assert_eq 1 "${rc}"
  grep -Fq '要求位置参数' <<<"${output}" || fail "legacy --mode was not rejected"
}

test_bbr_target_routing() {
  local fake_bbr="${TMP_ROOT}/route-bbr.sh"
  local args_file="${TMP_ROOT}/route-bbr-args"
  cat >"${fake_bbr}" <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${KP_ARGS_FILE}"
SCRIPT
  chmod 0755 "${fake_bbr}"

  KP_ARGS_FILE="${args_file}" KP_BBR_SCRIPT="${fake_bbr}" \
    bash "${ROOT_DIR}/scripts/kp.sh" bbr plan
  assert_eq 'plan' "$(cat "${args_file}")"

  KP_ARGS_FILE="${args_file}" KP_BBR_SCRIPT="${fake_bbr}" \
    bash "${ROOT_DIR}/scripts/kp.sh" bbr enable
  assert_eq 'apply' "$(cat "${args_file}")"

  KP_ARGS_FILE="${args_file}" KP_BBR_SCRIPT="${fake_bbr}" \
    bash "${ROOT_DIR}/scripts/kp.sh" bbr
  assert_eq 'status' "$(cat "${args_file}")"

  KP_ARGS_FILE="${args_file}" KP_BBR_SCRIPT="${fake_bbr}" \
    bash "${ROOT_DIR}/scripts/kp.sh" b custom-param
  assert_eq 'custom-param' "$(cat "${args_file}")"
}

test_ssh_target_routing() {
  local fake_ssh="${TMP_ROOT}/route-ssh.sh"
  local args_file="${TMP_ROOT}/route-ssh-args"
  cat >"${fake_ssh}" <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${KP_ARGS_FILE}"
SCRIPT
  chmod 0755 "${fake_ssh}"

  KP_ARGS_FILE="${args_file}" KP_SSH_SCRIPT="${fake_ssh}" \
    bash "${ROOT_DIR}/scripts/kp.sh" ssh status --user alice
  assert_eq 'status' "$(sed -n '1p' "${args_file}")"
  assert_eq '--user' "$(sed -n '2p' "${args_file}")"
  assert_eq 'alice' "$(sed -n '3p' "${args_file}")"

  KP_ARGS_FILE="${args_file}" KP_SSH_SCRIPT="${fake_ssh}" \
    bash "${ROOT_DIR}/scripts/kp.sh" ssh key-only
  assert_eq 'key-only' "$(cat "${args_file}")"

  KP_ARGS_FILE="${args_file}" KP_SSH_SCRIPT="${fake_ssh}" \
    bash "${ROOT_DIR}/scripts/kp.sh" ssh password
  assert_eq 'password' "$(cat "${args_file}")"

  bash "${ROOT_DIR}/scripts/kp.sh" help | grep -Fq 'kp ssh key-only' \
    || fail "kp help does not mention kp ssh key-only"
}

test_ssh_key_only_flow() {
  local base="${TMP_ROOT}/ssh-key-only-flow"
  local output
  prepare_ssh_test_env "${base}"
  cp "${base}/etc/sshd_config" "${base}/sshd_config.orig"

  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" status)"
  grep -Fq '结论：未关闭密码登录' <<<"${output}" || fail "fresh status should not report key-only"
  grep -Eq '^PasswordAuthentication[[:space:]]+yes$' <<<"${output}" || fail "fresh status should show password auth enabled"

  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" key-only --user "${EXPECTED_SSH_USER}" >/dev/null
  [[ -f "${FAKE_SSHD_DROPIN}" ]] || fail "key-only drop-in was not written"
  assert_file_contains "${FAKE_SSHD_DROPIN}" 'PasswordAuthentication no'
  assert_file_contains "${FAKE_SSHD_DROPIN}" 'KbdInteractiveAuthentication no'
  assert_file_contains "${FAKE_SSHD_DROPIN}" 'AuthenticationMethods publickey'
  assert_file_contains "${base}/reload.log" 'reload'

  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" status)"
  grep -Fq '结论：已关闭密码登录，仅允许公钥认证。' <<<"${output}" || fail "status should report key-only after enable"

  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" key-only >/dev/null
  [[ "$(grep -cF '# kp-ssh-auth: managed by kp' "${FAKE_SSHD_DROPIN}")" -eq 1 ]] \
    || fail "repeated enable duplicated the drop-in marker"
  assert_eq '2' "$(wc -l <"${base}/reload.log" | tr -d ' ')"

  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" password >/dev/null
  assert_file_contains "${FAKE_SSHD_DROPIN}" 'PasswordAuthentication yes'
  assert_file_contains "${FAKE_SSHD_DROPIN}" 'KbdInteractiveAuthentication yes'
  assert_file_contains "${FAKE_SSHD_DROPIN}" 'AuthenticationMethods any'
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" status)"
  grep -Fq '结论：未关闭密码登录（密码登录已开启，公钥登录保留）。' <<<"${output}" \
    || fail "status should report password login enabled after password command"
  assert_eq '3' "$(wc -l <"${base}/reload.log" | tr -d ' ')"

  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" cancel >/dev/null
  [[ ! -e "${FAKE_SSHD_DROPIN}" ]] || fail "cancel did not remove the drop-in"
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" status)"
  grep -Fq '结论：未关闭密码登录' <<<"${output}" || fail "status should report password login allowed after cancel"
  assert_eq '4' "$(wc -l <"${base}/reload.log" | tr -d ' ')"

  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" key-only >/dev/null
  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" revert >/dev/null
  [[ ! -e "${FAKE_SSHD_DROPIN}" ]] || fail "revert did not remove the drop-in"
  cmp -s "${base}/sshd_config.orig" "${base}/etc/sshd_config" \
    || fail "drop-in flow unexpectedly changed main sshd_config"
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" status)"
  grep -Fq '结论：未关闭密码登录' <<<"${output}" || fail "status should report password login allowed after revert"
  assert_eq '6' "$(wc -l <"${base}/reload.log" | tr -d ' ')"
}

test_ssh_password_login_command() {
  local base="${TMP_ROOT}/ssh-password-login"
  local output
  prepare_ssh_test_env "${base}"
  cp "${base}/etc/sshd_config" "${base}/sshd_config.orig"

  # Simulate a drop-in written by the previous kp release (legacy marker).
  cat >"${FAKE_SSHD_DROPIN}" <<'DROPIN'
# kp-ssh-key-only: managed by kp
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
AuthenticationMethods publickey
DROPIN
  chmod 644 "${FAKE_SSHD_DROPIN}"
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" status)"
  grep -Fq '结论：已关闭密码登录，仅允许公钥认证。' <<<"${output}" || fail "legacy drop-in should be recognized as key-only"
  grep -Fq 'kp drop-in：已写入' <<<"${output}" || fail "legacy drop-in should be recognized as kp-managed"

  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" password >/dev/null
  assert_file_contains "${FAKE_SSHD_DROPIN}" '# kp-ssh-auth: managed by kp'
  assert_file_contains "${FAKE_SSHD_DROPIN}" 'PasswordAuthentication yes'
  assert_file_contains "${FAKE_SSHD_DROPIN}" 'AuthenticationMethods any'
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" status)"
  grep -Fq '密码登录已开启' <<<"${output}" || fail "password command should enable password login over legacy config"

  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" key-only >/dev/null
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" status)"
  grep -Fq '结论：已关闭密码登录，仅允许公钥认证。' <<<"${output}" \
    || fail "key-only should replace an enabled password login config"

  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" revert >/dev/null
  [[ ! -e "${FAKE_SSHD_DROPIN}" ]] || fail "revert did not remove the auth drop-in"
  cmp -s "${base}/sshd_config.orig" "${base}/etc/sshd_config" || fail "main config changed in the password flow"

  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" password --user root >/dev/null
  assert_file_contains "${FAKE_SSHD_DROPIN}" 'PermitRootLogin yes'
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" status)"
  grep -Eq '^PermitRootLogin[[:space:]]+yes$' <<<"${output}" \
    || fail "password --user root should write PermitRootLogin yes"
  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" revert >/dev/null
  cmp -s "${base}/sshd_config.orig" "${base}/etc/sshd_config" || fail "root password flow changed main config"
}

test_ssh_key_only_guards() {
  local base="${TMP_ROOT}/ssh-key-only-guards"
  local output rc current_user
  prepare_ssh_test_env "${base}"
  current_user="${EXPECTED_SSH_USER}"
  cp "${base}/etc/sshd_config" "${base}/sshd_config.orig"

  export KP_SSH_AUTHORIZED_KEYS="${base}/does-not-exist"
  set +e
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" key-only 2>&1)"
  rc=$?
  set -e
  [[ "${rc}" -ne 0 ]] || fail "key-only should refuse when authorized_keys is missing"
  grep -Fq '未做任何修改' <<<"${output}" || fail "missing-key error should promise no changes"
  [[ ! -e "${FAKE_SSHD_DROPIN}" ]] || fail "drop-in was written without an authorized key"
  cmp -s "${base}/sshd_config.orig" "${base}/etc/sshd_config" || fail "main config changed without an authorized key"

  export KP_SSH_AUTHORIZED_KEYS="${base}/insecure-keys"
  cp "${base}/id.pub" "${base}/insecure-keys"
  chmod 666 "${base}/insecure-keys"
  set +e
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" key-only 2>&1)"
  rc=$?
  set -e
  [[ "${rc}" -ne 0 ]] || fail "key-only should refuse group/world-writable authorized_keys"
  grep -Fq '同组或其他用户可写' <<<"${output}" || fail "permission error is not explicit"
  [[ ! -e "${FAKE_SSHD_DROPIN}" ]] || fail "drop-in was written with insecure authorized_keys permissions"

  export KP_SSH_AUTHORIZED_KEYS="${base}/ssh/authorized_keys"
  export FAKE_SSHD_PASSWORD_USER="${current_user}"
  set +e
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" key-only 2>&1)"
  rc=$?
  set -e
  [[ "${rc}" -ne 0 ]] || fail "key-only should refuse when a Match rule still allows passwords"
  grep -Fq 'Match 规则覆盖' <<<"${output}" || fail "Match override error is not explicit"
  [[ ! -e "${FAKE_SSHD_DROPIN}" ]] || fail "drop-in was not rolled back after Match override failure"
  cmp -s "${base}/sshd_config.orig" "${base}/etc/sshd_config" || fail "main config changed after Match override failure"
  unset FAKE_SSHD_PASSWORD_USER

  touch "${base}/broken"
  export FAKE_SSHD_BROKEN="${base}/broken"
  set +e
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" key-only 2>&1)"
  rc=$?
  set -e
  [[ "${rc}" -ne 0 ]] || fail "key-only should fail when sshd -t rejects the config"
  grep -Fq '已回滚' <<<"${output}" || fail "syntax failure should report rollback"
  [[ ! -e "${FAKE_SSHD_DROPIN}" ]] || fail "drop-in was not rolled back after sshd -t failure"
  cmp -s "${base}/sshd_config.orig" "${base}/etc/sshd_config" || fail "main config changed after sshd -t failure"
  unset FAKE_SSHD_BROKEN
  rm -f "${base}/broken"

  export KP_SSH_RELOAD_CMD="false"
  set +e
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" key-only 2>&1)"
  rc=$?
  set -e
  [[ "${rc}" -ne 0 ]] || fail "key-only should fail when sshd cannot be reloaded"
  grep -Fq '重新加载失败' <<<"${output}" || fail "reload failure should be reported"
  [[ ! -e "${FAKE_SSHD_DROPIN}" ]] || fail "drop-in was not rolled back after reload failure"
  cmp -s "${base}/sshd_config.orig" "${base}/etc/sshd_config" || fail "main config changed after reload failure"
}

test_ssh_key_only_fallback() {
  local base="${TMP_ROOT}/ssh-key-only-fallback"
  local output
  prepare_ssh_test_env "${base}"
  cp "${base}/etc/sshd_config" "${base}/sshd_config.orig"
  export FAKE_SSHD_INCLUDE_DROPIN=0

  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" key-only >/dev/null
  [[ ! -e "${FAKE_SSHD_DROPIN}" ]] || fail "drop-in should be removed when sshd does not include it"
  assert_eq '# kp-ssh-auth: begin' "$(sed -n '1p' "${base}/etc/sshd_config")"
  assert_file_contains "${base}/etc/sshd_config" '# kp-ssh-auth: end'
  assert_file_contains "${base}/etc/sshd_config" 'AuthenticationMethods publickey'

  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" status)"
  grep -Fq '结论：已关闭密码登录，仅允许公钥认证。' <<<"${output}" || fail "status should report key-only via the main config block"

  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" password >/dev/null
  assert_file_contains "${base}/etc/sshd_config" 'PasswordAuthentication yes'
  assert_file_contains "${base}/etc/sshd_config" 'AuthenticationMethods any'
  output="$(bash "${ROOT_DIR}/scripts/ssh-key-only.sh" status)"
  grep -Fq '密码登录已开启' <<<"${output}" || fail "password command should replace the main-config block"

  bash "${ROOT_DIR}/scripts/ssh-key-only.sh" revert >/dev/null
  cmp -s "${base}/sshd_config.orig" "${base}/etc/sshd_config" \
    || fail "revert did not restore main sshd_config after main-block fallback"
  [[ ! -e "${FAKE_SSHD_DROPIN}" ]] || fail "revert left a drop-in behind"
}

test_kp_update_routing() {
  local fake_update="${TMP_ROOT}/route-update.sh"
  local args_file="${TMP_ROOT}/route-update-args"
  cat >"${fake_update}" <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${KP_ARGS_FILE}"
SCRIPT
  chmod 0755 "${fake_update}"

  KP_ARGS_FILE="${args_file}" KP_UPDATE_SCRIPT="${fake_update}" \
    bash "${ROOT_DIR}/scripts/kp.sh" update --help
  assert_eq '--help' "$(cat "${args_file}")"

  bash "${ROOT_DIR}/scripts/kp.sh" help | grep -Fq 'sudo kp update' \
    || fail "kp help does not mention kp update"
  bash "${ROOT_DIR}/scripts/update-kp.sh" --help | grep -Fq 'sudo kp update' \
    || fail "update-kp.sh --help does not show usage"
}

test_kp_update() {
  local base="${TMP_ROOT}/kp-update"
  local fake_bin="${base}/fake-bin"
  local install_dir="${base}/lib/kp"
  local bin_path="${base}/bin/kp"
  local lock_file="${base}/kp.lock"
  local archive="${base}/kp-new.tar.gz"
  local stage="${base}/archive"
  local output rc checksum

  mkdir -p "${fake_bin}" "${base}/bin"
  cat >"${fake_bin}/flock" <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT
  cat >"${fake_bin}/curl" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
out=""
while (($# > 0)); do
  if [[ "$1" == "-o" ]]; then
    shift
    out="${1:-}"
  fi
  shift || true
done
[[ -n "${out}" ]] || exit 2
if [[ "${FAKE_CURL_FAIL:-0}" == "1" ]]; then
  echo "fake curl download failure" >&2
  exit 22
fi
cp "${FAKE_CURL_ARCHIVE}" "${out}"
SCRIPT
  chmod 0755 "${fake_bin}/flock" "${fake_bin}/curl"

  PATH="${fake_bin}:${PATH}" \
    KP_ALLOW_NONROOT=1 \
    KP_INSTALL_DIR="${install_dir}" \
    KP_BIN="${bin_path}" \
    KP_LOCK_FILE="${lock_file}" \
    bash "${ROOT_DIR}/install.sh" >/dev/null
  assert_eq "kp $(tr -d '[:space:]' <"${ROOT_DIR}/VERSION")" "$(bash "${bin_path}" version)"

  mkdir -p "${stage}/kp-upgrade-test"
  cp -R "${ROOT_DIR}/scripts" "${ROOT_DIR}/web" "${stage}/kp-upgrade-test/"
  cp "${ROOT_DIR}/install.sh" "${ROOT_DIR}/VERSION" "${stage}/kp-upgrade-test/"
  printf '9.9.9\n' >"${stage}/kp-upgrade-test/VERSION"
  tar -czf "${archive}" -C "${stage}" "kp-upgrade-test"
  rm -rf "${stage}"
  checksum="$(sha256sum "${archive}" | awk '{print $1}')"

  output="$(PATH="${base}/bin:${fake_bin}:${PATH}" \
    KP_ALLOW_NONROOT=1 \
    KP_LOCK_FILE="${lock_file}" \
    KP_UPDATE_URL="https://example.invalid/kp-main.tar.gz" \
    KP_ARCHIVE_SHA256="${checksum}" \
    FAKE_CURL_ARCHIVE="${archive}" \
    bash "${bin_path}" update 2>&1)"
  grep -Fq 'kp 已更新' <<<"${output}" || fail "kp update did not report success"
  assert_eq 'kp 9.9.9' "$(bash "${bin_path}" version)"
  [[ -x "${install_dir}/scripts/update-kp.sh" ]] || fail "update-kp.sh missing after update"

  set +e
  output="$(PATH="${base}/bin:${fake_bin}:${PATH}" \
    KP_ALLOW_NONROOT=1 \
    KP_LOCK_FILE="${lock_file}" \
    KP_UPDATE_URL="https://example.invalid/kp-main.tar.gz" \
    KP_ARCHIVE_SHA256="${checksum}" \
    FAKE_CURL_ARCHIVE="${archive}" \
    FAKE_CURL_FAIL=1 \
    bash "${bin_path}" update 2>&1)"
  rc=$?
  set -e
  [[ "${rc}" -ne 0 ]] || fail "kp update should fail when the archive cannot be downloaded"
  grep -Fq '下载 kp 更新包失败' <<<"${output}" || fail "download failure was not reported"
  assert_eq 'kp 9.9.9' "$(bash "${bin_path}" version)"
}

test_fail2ban_routing() {
  local fake_f2b="${TMP_ROOT}/route-fail2ban.sh"
  local args_file="${TMP_ROOT}/route-fail2ban-args"
  cat >"${fake_f2b}" <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${KP_ARGS_FILE}"
SCRIPT
  chmod 0755 "${fake_f2b}"

  KP_ARGS_FILE="${args_file}" KP_FAIL2BAN_SCRIPT="${fake_f2b}" \
    bash "${ROOT_DIR}/scripts/kp.sh" fail2ban install
  assert_eq 'install' "$(cat "${args_file}")"

  KP_ARGS_FILE="${args_file}" KP_FAIL2BAN_SCRIPT="${fake_f2b}" \
    bash "${ROOT_DIR}/scripts/kp.sh" fail2ban status
  assert_eq 'status' "$(cat "${args_file}")"

  KP_ARGS_FILE="${args_file}" KP_FAIL2BAN_SCRIPT="${fake_f2b}" \
    bash "${ROOT_DIR}/scripts/kp.sh" fail2ban banned
  assert_eq 'banned' "$(cat "${args_file}")"

  bash "${ROOT_DIR}/scripts/kp.sh" help | grep -Fq 'kp fail2ban install' \
    || fail "kp help does not mention kp fail2ban install"
  bash "${ROOT_DIR}/scripts/fail2ban.sh" --help | grep -Fq 'kp fail2ban banned' \
    || fail "fail2ban.sh --help does not mention banned"
}

test_fail2ban_install_and_banned() {
  local base="${TMP_ROOT}/fail2ban-install"
  local fake_bin="${base}/fake-bin"
  local output rc

  mkdir -p "${fake_bin}"
  cat >"${fake_bin}/flock" <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT
  cat >"${fake_bin}/systemctl" <<'SCRIPT'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >>"${FAKE_F2B_LOG}"
case "${1:-}" in
  is-active) echo active ;;
  restart) [[ "${FAKE_SYSTEMCTL_RESTART_FAIL:-0}" == "1" ]] && exit 1 ;;
esac
exit 0
SCRIPT
  cat >"${fake_bin}/fail2ban-client" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
printf 'fail2ban-client %s\n' "$*" >>"${FAKE_F2B_LOG}"
case "${1:-}" in
  -t)
    [[ "${FAKE_F2B_TEST_FAIL:-0}" != "1" ]] || { echo "ERROR Invalid config" >&2; exit 1; }
    echo "OK: configuration test is successful"
    ;;
  status)
    [[ "${FAKE_F2B_STATUS_FAIL:-0}" != "1" ]] || { echo "ERROR cannot read jail" >&2; exit 1; }
    if [[ "${FAKE_F2B_NO_BANS:-0}" == "1" ]]; then
      cat <<'OUT'
Status for the jail: sshd
|- Filter
|  |- Currently failed: 0
|  `- Total failed: 1
`- Actions
   |- Currently banned: 0
   |- Total banned: 0
   `- Banned IP list:
OUT
    else
      cat <<'OUT'
Status for the jail: sshd
|- Filter
|  |- Currently failed: 2
|  `- Total failed: 7
`- Actions
   |- Currently banned: 2
   |- Total banned: 4
   `- Banned IP list: 203.0.113.9 198.51.100.7
OUT
    fi
    ;;
esac
SCRIPT
  chmod 0755 "${fake_bin}/flock" "${fake_bin}/systemctl" "${fake_bin}/fail2ban-client"

  export FAKE_F2B_LOG="${base}/calls.log"
  export PATH="${fake_bin}:${PATH}"
  export KP_ALLOW_NONROOT=1
  export KP_FAIL2BAN_SKIP_DEPS=1
  export KP_FAIL2BAN_JAIL_DIR="${base}/jail.d"
  export KP_FAIL2BAN_JAIL_FILE="${base}/jail.d/kp-sshd.local"
  export KP_FAIL2BAN_SERVICE="fail2ban"
  export KP_LOCK_FILE="${base}/kp.lock"

  bash "${ROOT_DIR}/scripts/fail2ban.sh" install >/dev/null
  assert_file_contains "${KP_FAIL2BAN_JAIL_FILE}" '# kp-fail2ban: managed by kp'
  assert_file_contains "${KP_FAIL2BAN_JAIL_FILE}" '[sshd]'
  assert_file_contains "${KP_FAIL2BAN_JAIL_FILE}" 'enabled = true'
  assert_file_contains "${KP_FAIL2BAN_JAIL_FILE}" 'backend = systemd'
  assert_file_contains "${KP_FAIL2BAN_JAIL_FILE}" 'maxretry = 5'
  assert_file_contains "${KP_FAIL2BAN_JAIL_FILE}" 'findtime = 10m'
  assert_file_contains "${KP_FAIL2BAN_JAIL_FILE}" 'bantime = 1h'
  assert_file_contains "${FAKE_F2B_LOG}" 'systemctl enable fail2ban'
  assert_file_contains "${FAKE_F2B_LOG}" 'systemctl restart fail2ban'

  output="$(bash "${ROOT_DIR}/scripts/fail2ban.sh" status)"
  grep -Fq '服务：active' <<<"${output}" || fail "fail2ban status should show service state"
  grep -Fq '当前封禁：2 个' <<<"${output}" || fail "fail2ban status should show current banned count"
  grep -Fq '累计封禁：4 个' <<<"${output}" || fail "fail2ban status should show total banned count"
  grep -Fq '封禁 IP：203.0.113.9 198.51.100.7' <<<"${output}" || fail "fail2ban status should list banned IPs"

  output="$(bash "${ROOT_DIR}/scripts/fail2ban.sh" banned)"
  assert_eq $'203.0.113.9\n198.51.100.7' "${output}"

  output="$(FAKE_F2B_NO_BANS=1 bash "${ROOT_DIR}/scripts/fail2ban.sh" status)"
  grep -Fq '封禁 IP：无' <<<"${output}" || fail "fail2ban status should say no banned IP"
  output="$(FAKE_F2B_NO_BANS=1 bash "${ROOT_DIR}/scripts/fail2ban.sh" banned)"
  grep -Fq '当前没有封禁的 IP' <<<"${output}" || fail "fail2ban banned should handle empty list"

  cp -p "${KP_FAIL2BAN_JAIL_FILE}" "${base}/jail.good"
  set +e
  output="$(FAKE_F2B_TEST_FAIL=1 bash "${ROOT_DIR}/scripts/fail2ban.sh" install 2>&1)"
  rc=$?
  set -e
  [[ "${rc}" -ne 0 ]] || fail "fail2ban install should fail when configuration test fails"
  grep -Fq '配置校验失败' <<<"${output}" || fail "fail2ban config test failure should be reported"
  cmp -s "${base}/jail.good" "${KP_FAIL2BAN_JAIL_FILE}" || fail "fail2ban install did not restore previous jail config"
}

test_bbr_benchmark_helpers() {
  (
    local functions_file="${TMP_ROOT}/bbr-functions.sh"
    local report_file="${TMP_ROOT}/bbr-benchmark.md"
    awk '/^action=/{exit} {print}' "${ROOT_DIR}/scripts/bbr-network-tune.sh" >"${functions_file}"
    # shellcheck disable=SC1090
    source "${functions_file}"

    assert_eq '+20.00%' "$(benchmark_change_pct 100 120)"
    assert_eq '-25.00%' "$(benchmark_change_pct 100 75)"
    assert_eq 'N/A' "$(benchmark_change_pct '' 75)"
    assert_eq '3.00' "$(benchmark_median 1 5 3 4 2)"
    assert_eq '2.50' "$(benchmark_median 1 4 2 3)"
    benchmark_verdict 100 120 50 55 | grep -Fq '吞吐有提升'
    benchmark_verdict 100 120 100 80 | grep -Fq '吞吐下降'

    export CPU_CORES=2
    export MEM_TOTAL_MB=3392
    export TARGET_HOST='223.5.5.5'
    export TUNING_MODE='BDP 自动计算'
    export TUNING_REASON='带宽 × RTT × 175%'
    export BENCH_BASELINE_SOURCE='规划阶段实测'
    export CC='bbr'
    export QDISC='fq'
    export RMEM_MB=16
    export WMEM_MB=21
    export TX_QUEUELEN=10000
    export NETDEV_BACKLOG=16384
    export SOMAXCONN=8192
    export TCP_MAX_SYN_BACKLOG=8192
    export BENCH_BEFORE_DOWN_MBPS=100
    export BENCH_AFTER_DOWN_MBPS=120
    export BENCH_BEFORE_UP_MBPS=50
    export BENCH_AFTER_UP_MBPS=55
    export BENCH_BEFORE_RTT_MS=160
    export BENCH_AFTER_RTT_MS=158
    write_benchmark_report "${report_file}"
    assert_file_contains "${report_file}" '| 下载吞吐 | 100.00 Mbps | 120.00 Mbps | +20.00% |'
    assert_file_contains "${report_file}" 'netdev_max_backlog：16384'
    assert_file_contains "${report_file}" '吞吐有提升'
  )
}

test_legacy_deploy_bbr_removed() {
  local output rc
  set +e
  output="$(bash "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh" bbr 2>&1)"
  rc=$?
  set -e
  [[ "${rc}" -ne 0 ]] || fail "legacy deploy BBR command still succeeds"
  grep -Fq '未知命令：bbr' <<<"${output}" || fail "legacy deploy BBR command is not rejected"
}

test_uninstall_requires_target() {
  local output rc
  set +e
  output="$(bash "${ROOT_DIR}/scripts/kp.sh" uninstall 2>&1)"
  rc=$?
  set -e
  assert_eq 1 "${rc}"
  grep -Fq 'kp uninstall 必须指定目标' <<<"${output}" || fail "missing uninstall target error"
}

test_uninstall_target_routing() {
  local fake_uninstall="${TMP_ROOT}/route-uninstall.sh"
  local args_file="${TMP_ROOT}/route-uninstall-args"
  cat >"${fake_uninstall}" <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${KP_ARGS_FILE}"
SCRIPT
  chmod 0755 "${fake_uninstall}"
  KP_ARGS_FILE="${args_file}" KP_UNINSTALL_SCRIPT="${fake_uninstall}" \
    bash "${ROOT_DIR}/scripts/kp.sh" uninstall xhttp --yes
  assert_eq $'--mode\nxhttp\n--yes' "$(cat "${args_file}")"

  local xr_args_file="${TMP_ROOT}/route-xhttp-reality-uninstall-args"
  KP_ARGS_FILE="${xr_args_file}" KP_UNINSTALL_SCRIPT="${fake_uninstall}" \
    bash "${ROOT_DIR}/scripts/kp.sh" uninstall xhttp-reality --yes
  assert_eq $'--mode\nxhttp-reality\n--yes' "$(cat "${xr_args_file}")"

  local snell_args_file="${TMP_ROOT}/route-snell-uninstall-args"
  KP_ARGS_FILE="${snell_args_file}" KP_UNINSTALL_SCRIPT="${fake_uninstall}" \
    bash "${ROOT_DIR}/scripts/kp.sh" uninstall snell --yes
  assert_eq $'--mode\nsnell\n--yes' "$(cat "${snell_args_file}")"

  local output rc
  set +e
  output="$(bash "${ROOT_DIR}/scripts/kp.sh" uninstall web --yes 2>&1)"
  rc=$?
  set -e
  assert_eq 1 "${rc}"
  grep -Fq '未知卸载目标：web' <<<"${output}" || fail "kp uninstall web was not removed"
}

test_uninstall_rejects_legacy_mode() {
  local output rc
  set +e
  output="$(bash "${ROOT_DIR}/scripts/kp.sh" uninstall --mode xhttp 2>&1)"
  rc=$?
  set -e
  assert_eq 1 "${rc}"
  grep -Fq '要求位置参数' <<<"${output}" || fail "legacy uninstall --mode was not rejected"
}

test_secret_redaction() {
  (
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/lib/common.sh"
    SHOW_SECRETS=0
    assert_eq '<已隐藏，使用 --show-secrets 查看>' "$(display_secret 'secret-value')"
    SHOW_SECRETS=1
    assert_eq 'secret-value' "$(display_secret 'secret-value')"
    absolute_path_is_safe /var/www
    if absolute_path_is_safe /var/www/..; then
      fail "parent traversal path was accepted"
    fi
    if absolute_path_is_safe /; then
      fail "root path was accepted as a managed directory"
    fi
    assert_eq "${ROOT_DIR}/VERSION" "$(kp_find_version_file "${ROOT_DIR}/scripts")"
  )
}

test_process_lock() {
  (
    command -v flock >/dev/null 2>&1 || return 0
    local lock_file="${TMP_ROOT}/process.lock"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/lib/common.sh"
    die() { return 42; }
    exec 8>"${lock_file}"
    flock -n 8
    if acquire_kp_lock "${lock_file}" 1; then
      fail "acquired an already-held lock"
    fi
    KP_LOCK_HELD=1 acquire_kp_lock "${lock_file}" 1
  )
}

test_certificate_renewal_detection() {
  (
    local renewal_dir="${TMP_ROOT}/renewal"
    local fake_bin="${TMP_ROOT}/certbot-bin"
    mkdir -p "${renewal_dir}" "${fake_bin}"
    printf '[renewalparams]\n' >"${renewal_dir}/x.example.com.conf"
    cat >"${fake_bin}/certbot" <<'SCRIPT'
#!/usr/bin/env bash
printf 'Certificate Name: x.example.com\n'
SCRIPT
    chmod 0755 "${fake_bin}/certbot"
    export PATH="${fake_bin}:${PATH}"
    export CERTBOT_RENEWAL_DIR="${renewal_dir}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    certificate_renewal_is_configured x.example.com
    rm -f "${renewal_dir}/x.example.com.conf"
    if certificate_renewal_is_configured x.example.com; then
      fail "missing renewal file was accepted"
    fi
  )
}

test_config_builders() {
  (
    local state="${TMP_ROOT}/state.json"
    jq -n '{
      version: 2,
      https_port: 8443,
      https_fallback_port: 8446,
      anytls_relay_port: 8447,
      xhttp: {
        domain: "x.example.com",
        uuid: "11111111-1111-4111-8111-111111111111",
        path: "/abc/",
        node_name: "X",
        port: 10880,
        mode: "packet-up",
        site_variant: 1,
        decryption: "none"
      },
      reality: {
        domain: "r.example.com",
        uuid: "22222222-2222-4222-8222-222222222222",
        node_name: "R",
        port: 8444,
        private_key: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
        public_key: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
        short_id: "abcd",
        flow: "xtls-rprx-vision",
        site_variant: 2
      },
      xhttp_reality: {
        domain: "xr.example.com",
        uuid: "33333333-3333-4333-8333-333333333333",
        node_name: "XR",
        port: 8448,
        path: "/xr/",
        private_key: "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC",
        public_key: "DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD",
        short_id: "aabb",
        encryption: "mlkem768x25519plus.test-client",
        decryption: "mlkem768x25519plus.test-server",
        vless_auth: "mlkem",
        site_variant: 4
      },
      anytls: {
        domain: "a.example.com",
        password: "abcdefghijklmnopqrstuvwx",
        node_name: "A",
        port: 8445,
        site_variant: 3
      }
    }' >"${state}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    build_xray_config_json "${state}" | jq -e '.inbounds | length == 3' >/dev/null
    build_xray_config_json "${state}" | jq -e '
      .inbounds[] | select(.tag == "xhttp-reality-in") |
      .streamSettings.network == "xhttp" and
      .streamSettings.security == "reality" and
      .streamSettings.xhttpSettings.path == "/xr/" and
      .streamSettings.realitySettings.dest == "127.0.0.1:8446"
    ' >/dev/null
    build_anytls_config_json a.example.com secret1234567890 8445 /tmp/full.pem /tmp/key.pem \
      | jq -e '.inbounds[0].type == "anytls"' >/dev/null
  )
}

test_xhttp_reality_client() {
  (
    local state="${TMP_ROOT}/xhttp-reality-state.json"
    local clients="${TMP_ROOT}/xhttp-reality-clients"
    local uri
    mkdir -p "${clients}"
    jq -n '{
      xhttp_reality: {
        domain: "xr.example.com",
        uuid: "33333333-3333-4333-8333-333333333333",
        node_name: "XR",
        port: 8448,
        path: "/xr/",
        public_key: "DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD",
        short_id: "aabb",
        encryption: "mlkem768x25519plus.test-client",
        decryption: "mlkem768x25519plus.test-server",
        vless_auth: "mlkem"
      }
    }' >"${state}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    NEW_STATE_FILE="${state}"
    CLIENT_DIR="${clients}"
    write_xhttp_reality_client
    uri="$(cat "${clients}/xhttp-reality-xr.example.com.uri")"
    grep -Fq 'security=reality' <<<"${uri}"
    grep -Fq 'type=xhttp' <<<"${uri}"
    grep -Fq 'encryption=mlkem768x25519plus.test-client' <<<"${uri}"
    if grep -Fq 'flow=xtls-rprx-vision' <<<"${uri}"; then
      fail "XHTTP + REALITY client unexpectedly uses Vision"
    fi
    grep -Fq 'reality-opts:' "${clients}/xhttp-reality-xr.example.com.yaml"
    grep -Fq 'network: xhttp' "${clients}/xhttp-reality-xr.example.com.yaml"
    grep -Fq 'encryption: mlkem768x25519plus.test-client' "${clients}/xhttp-reality-xr.example.com.yaml"
  )
}

test_xhttp_reality_encryption_reuse() {
  (
    local existing
    existing='{"domain":"xr.example.com","uuid":"33333333-3333-4333-8333-333333333333","encryption":"mlkem768x25519plus.test-client","decryption":"mlkem768x25519plus.test-server","vless_auth":"mlkem"}'
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    XHTTP_REALITY_VLESS_ENCRYPTION=1
    XHTTP_REALITY_VLESS_AUTH_EXPLICIT=0
    FORCE_XHTTP_REALITY_KEY_ROTATION=0
    assert_eq "${existing}" "$(prepare_xhttp_reality_vless_encryption "${existing}")"

    local rc
    set +e
    (
      XHTTP_REALITY_VLESS_ENCRYPTION=0
      FORCE_XHTTP_REALITY_KEY_ROTATION=0
      prepare_xhttp_reality_vless_encryption "${existing}" >/dev/null 2>&1
    )
    rc=$?
    set -e
    assert_eq 1 "${rc}"

    XHTTP_REALITY_VLESS_ENCRYPTION=0
    FORCE_XHTTP_REALITY_KEY_ROTATION=1
    prepare_xhttp_reality_vless_encryption "${existing}" \
      | jq -e '.encryption == null and .decryption == null and .vless_auth == null' >/dev/null
  )
}

test_xhttp_reality_nginx() {
  (
    local base="${TMP_ROOT}/xhttp-reality-nginx"
    local state="${base}/state.json"
    local sites_available="${base}/sites-available"
    local sites_enabled="${base}/sites-enabled"
    local config
    mkdir -p "${sites_available}" "${sites_enabled}" "${base}/www" "${base}/acme"
    jq -n '{xhttp_reality:{domain:"xr.example.com",port:8448}}' >"${state}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    dpkg() { return 0; }
    NEW_STATE_FILE="${state}"
    NGINX_SITES_AVAILABLE="${sites_available}"
    NGINX_SITES_ENABLED="${sites_enabled}"
    NGINX_HTTPS_FALLBACK_PORT=8446
    NGINX_VER=1.26.0
    WEB_ROOT="${base}/www"
    ACME_ROOT="${base}/acme"
    render_xhttp_reality_nginx >/dev/null
    config="${sites_available}/proxy-stack-xhttp-reality-xr.example.com.conf"
    grep -Fq 'listen 127.0.0.1:8446 ssl;' "${config}"
    grep -Fq 'server_name xr.example.com;' "${config}"
    grep -Fq "root ${WEB_ROOT}/xr.example.com;" "${config}"
    if grep -Fq 'proxy_protocol' "${config}"; then
      fail "XHTTP + REALITY local Nginx fallback must not require PROXY protocol"
    fi
  )
}

test_client_uri_completeness() {
  (
    local state="${TMP_ROOT}/uri-complete-state.json"
    local clients="${TMP_ROOT}/uri-complete-clients"
    local xhttp_uri reality_uri xr_uri extra_enc extra_json xr_extra_enc
    mkdir -p "${clients}"
    jq -n '{
      xhttp: {
        domain: "x.example.com",
        uuid: "11111111-1111-4111-8111-111111111111",
        node_name: "X",
        port: 10880,
        path: "/x/"
      },
      reality: {
        domain: "r.example.com",
        uuid: "22222222-2222-4222-8222-222222222222",
        node_name: "R",
        port: 8444,
        private_key: "PRIVATE",
        public_key: "DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD",
        short_id: "aabbccdd",
        flow: "xtls-rprx-vision"
      },
      xhttp_reality: {
        domain: "xr.example.com",
        uuid: "33333333-3333-4333-8333-333333333333",
        node_name: "XR",
        port: 8448,
        path: "/xr/",
        public_key: "EEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEE",
        short_id: "11223344"
      }
    }' >"${state}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    NEW_STATE_FILE="${state}"
    CLIENT_DIR="${clients}"
    write_xhttp_client
    write_reality_client
    write_xhttp_reality_client

    xhttp_uri="$(cat "${clients}/xhttp-x.example.com.uri")"
    grep -Fq 'fp=chrome' <<<"${xhttp_uri}" || fail "xhttp uri is missing fp"
    grep -Fq 'alpn=h2' <<<"${xhttp_uri}" || fail "xhttp uri is missing alpn"
    grep -Fq 'mode=packet-up' <<<"${xhttp_uri}" || fail "xhttp uri is missing mode"

    extra_enc="$(grep -o 'extra=[^&#]*' <<<"${xhttp_uri}" | cut -d= -f2-)"
    [[ -n "${extra_enc}" ]] || fail "xhttp uri is missing extra"
    extra_json="$(python3 -c 'import sys, urllib.parse; sys.stdout.write(urllib.parse.unquote(sys.argv[1]))' "${extra_enc}")"
    assert_eq "1" "$(jq -r '.xmux.maxConnections' <<<"${extra_json}")"
    assert_eq "300" "$(jq -r '.xmux.hMaxReusableSecs' <<<"${extra_json}")"
    assert_eq "1000" "$(jq -r '.xmux.hMaxRequestTimes' <<<"${extra_json}")"
    assert_eq "30" "$(jq -r '.xmux.hKeepAlivePeriod' <<<"${extra_json}")"
    assert_file_contains "${clients}/xhttp-x.example.com.yaml" 'max-connections: "1"'

    reality_uri="$(cat "${clients}/reality-r.example.com.uri")"
    grep -Fq 'spx=%2F' <<<"${reality_uri}" || fail "reality uri is missing spx"
    grep -Fq 'support-x25519mlkem768=true' <<<"${reality_uri}" || fail "reality uri is missing support-x25519mlkem768"
    grep -Fq 'fp=chrome' <<<"${reality_uri}" || fail "reality uri is missing fp"
    grep -Fq 'flow=xtls-rprx-vision' <<<"${reality_uri}" || fail "reality uri is missing flow"
    grep -Fq 'security=reality' <<<"${reality_uri}" || fail "reality uri is missing security"

    xr_uri="$(cat "${clients}/xhttp-reality-xr.example.com.uri")"
    grep -Fq 'spx=%2F' <<<"${xr_uri}" || fail "xhttp-reality uri is missing spx"
    grep -Fq 'support-x25519mlkem768=true' <<<"${xr_uri}" || fail "xhttp-reality uri is missing support-x25519mlkem768"
    grep -Fq 'fp=chrome' <<<"${xr_uri}" || fail "xhttp-reality uri is missing fp"

    xr_extra_enc="$(grep -o 'extra=[^&#]*' <<<"${xr_uri}" | cut -d= -f2-)"
    [[ -n "${xr_extra_enc}" ]] || fail "xhttp-reality uri is missing extra"
    assert_eq "${extra_json}" "$(python3 -c 'import sys, urllib.parse; sys.stdout.write(urllib.parse.unquote(sys.argv[1]))' "${xr_extra_enc}")"
  )
}

test_list_export() {
  (
    local state="${TMP_ROOT}/list-export-state.json"
    local output
    jq -n '{
      xhttp: {domain: "x.example.com", uuid: "11111111-1111-4111-8111-111111111111", node_name: "X", port: 10880, path: "/x/"},
      xhttp_reality: {domain: "xr.example.com", uuid: "33333333-3333-4333-8333-333333333333", node_name: "XR", port: 8448, path: "/xr/", public_key: "EEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEE", short_id: "11223344"},
      reality: {domain: "r.example.com", uuid: "22222222-2222-4222-8222-222222222222", node_name: "R", port: 8444, public_key: "DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD", short_id: "aabbccdd", flow: "xtls-rprx-vision"},
      anytls: {domain: "a.example.com", password: "pw", node_name: "A", port: 8445}
    }' >"${state}"

    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    NEW_STATE_FILE="${state}"
    output="$(export_list_content)"

    assert_eq "4" "$(printf '%s\n' "${output}" | wc -l | tr -d ' ')"
    [[ "$(printf '%s\n' "${output}" | sed -n '1p')" == *"@x.example.com:443"* ]] || fail "list export: xhttp not first"
    [[ "$(printf '%s\n' "${output}" | sed -n '2p')" == *"@xr.example.com:443"* ]] || fail "list export: xhttp-reality not second"
    [[ "$(printf '%s\n' "${output}" | sed -n '3p')" == *"@r.example.com:443"* ]] || fail "list export: reality not third"
    [[ "$(printf '%s\n' "${output}" | sed -n '4p')" == anytls://*"@a.example.com:443"* ]] || fail "list export: anytls not fourth"
  )
}

test_export_stateless() {
  (
    local base="${TMP_ROOT}/export-stateless"
    local state="${base}/state.json"
    local clients="${base}/clients-never-used"
    local output
    mkdir -p "${base}"
    jq -n '{
      xhttp: {domain: "x.example.com", uuid: "11111111-1111-4111-8111-111111111111", node_name: "X", port: 10880, path: "/x/"}
    }' >"${state}"

    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    require_root() { :; }
    STATE_FILE="${state}"
    CLIENT_DIR="${clients}"

    EXPORT_FORMAT=list
    output="$(export_client_config)"
    [[ -n "${output}" ]] || fail "list export produced no output"
    [[ "${output}" == vless://* ]] || fail "list export output is not a uri"
    [[ ! -e "${clients}" ]] || fail "export created CLIENT_DIR"

    EXPORT_FORMAT=clash
    output="$(export_client_config)"
    grep -Fq 'proxies:' <<<"${output}" || fail "clash export missing proxies header"
    grep -Fq 'network: xhttp' <<<"${output}" || fail "clash export missing xhttp proxy"
    [[ ! -e "${clients}" ]] || fail "clash export created CLIENT_DIR"
  )
}

test_protocol_scope() {
  (
    local state="${TMP_ROOT}/scope-state.json"
    local anytls_state="${TMP_ROOT}/scope-anytls-state.json"
    local xhttp_reality_state="${TMP_ROOT}/scope-xhttp-reality-state.json"
    printf '%s\n' '{"xhttp":{"domain":"x.example.com"},"reality":null,"anytls":null}' >"${state}"
    printf '%s\n' '{"xhttp":null,"reality":null,"anytls":{"domain":"a.example.com"}}' >"${anytls_state}"
    printf '%s\n' '{"xhttp":null,"reality":null,"xhttp_reality":{"domain":"xr.example.com"},"anytls":null}' >"${xhttp_reality_state}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    NEW_STATE_FILE="${state}"
    MODE=anytls
    REPAIR_EXISTING=0
    if xray_is_in_scope; then
      fail "AnyTLS-only install unexpectedly manages Xray"
    fi
    anytls_is_in_scope || fail "AnyTLS-only install should manage AnyTLS"
    REPAIR_EXISTING=1
    xray_is_in_scope || fail "repair-existing should include existing Xray nodes"

    NEW_STATE_FILE="${anytls_state}"
    MODE=xhttp
    REPAIR_EXISTING=0
    xray_is_in_scope || fail "XHTTP install should manage Xray"
    if anytls_is_in_scope; then
      fail "XHTTP-only install unexpectedly manages AnyTLS"
    fi
    REPAIR_EXISTING=1
    anytls_is_in_scope || fail "repair-existing should include existing AnyTLS nodes"

    NEW_STATE_FILE="${xhttp_reality_state}"
    STATE_FILE="${xhttp_reality_state}"
    MODE=xhttp-reality
    REPAIR_EXISTING=0
    xray_is_in_scope || fail "XHTTP + REALITY install should manage Xray"
    install_uses_protocol xhttp-reality || fail "XHTTP + REALITY protocol scope is missing"
    install_uses_https_fallback || fail "XHTTP + REALITY should use the local HTTPS fallback"
    assert_eq "xr.example.com" "$(managed_domains_for_mode "${xhttp_reality_state}")"
    if anytls_is_in_scope; then
      fail "XHTTP + REALITY-only install unexpectedly manages AnyTLS"
    fi
  )
}

test_uninstall_xhttp_reality_state() {
  (
    local dir="${TMP_ROOT}/uninstall-xhttp-reality"
    mkdir -p "${dir}"
    STATE_DIR="${dir}"
    STATE_FILE="${dir}/state.json"
    printf '%s\n' '{"xhttp":null,"reality":null,"xhttp_reality":{"domain":"xr.example.com"},"anytls":null}' >"${STATE_FILE}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/uninstall-nginx-xhttp-reality.sh"
    state_has xhttp-reality || fail "xhttp-reality state key was not resolved"
    assert_eq "xr.example.com" "$(state_domain xhttp-reality)"
    MODE=xhttp-reality
    update_state_after_removal
    jq -e '.xhttp_reality == null' "${STATE_FILE}" >/dev/null
  )
}

test_uninstall_backup_restore() {
  (
    local base="${TMP_ROOT}/uninstall"
    local fake_bin="${TMP_ROOT}/system-bin"
    mkdir -p "${fake_bin}"
    cat >"${fake_bin}/systemctl" <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT
    cat >"${fake_bin}/nginx" <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT
    chmod 0755 "${fake_bin}/systemctl" "${fake_bin}/nginx"
    export PATH="${fake_bin}:${PATH}"

    export STATE_DIR="${base}/etc/state"
    export STATE_FILE="${STATE_DIR}/state.json"
    export BACKUP_ROOT="${base}/backups"
    export CLIENT_DIR="${base}/clients"
    export WEB_ROOT="${base}/www"
    export NGINX_CONF="${base}/nginx/nginx.conf"
    export NGINX_SITES_AVAILABLE="${base}/nginx/sites-available"
    export NGINX_SITES_ENABLED="${base}/nginx/sites-enabled"
    export NGINX_STREAM_DIR="${base}/nginx/stream"
    export NGINX_STREAM_FILE="${NGINX_STREAM_DIR}/stream.conf"
    export XRAY_CONFIG="${base}/xray/proxy-stack.json"
    export XRAY_SERVICE_FILE="${base}/systemd/xray-proxy-stack.service"
    export SING_BOX_CONFIG="${base}/sing-box/anytls.json"
    export SING_BOX_SERVICE_FILE="${base}/systemd/sing-box-anytls.service"
    export SING_BOX_SERVICE_DROPIN_DIR="${SING_BOX_SERVICE_FILE}.d"
    export SING_BOX_CERT_DIR="${base}/sing-box/certs"
    export CERT_HOOK="${base}/letsencrypt/10-reload.sh"
    export PURGE_SITE=1

    mkdir -p \
      "${STATE_DIR}" "${CLIENT_DIR}" "${WEB_ROOT}/x.example.com" \
      "${NGINX_SITES_AVAILABLE}" "${NGINX_SITES_ENABLED}" "${NGINX_STREAM_DIR}" \
      "${XRAY_CONFIG%/*}" "${XRAY_SERVICE_FILE%/*}" "${SING_BOX_CONFIG%/*}" \
      "${SING_BOX_SERVICE_DROPIN_DIR}" "${SING_BOX_CERT_DIR}" "${CERT_HOOK%/*}"
    printf '%s\n' '{"xhttp":{"domain":"x.example.com"},"reality":null,"anytls":null}' >"${STATE_FILE}"
    printf '%s\n' 'events {}' >"${NGINX_CONF}"
    printf '%s\n' 'stream {}' >"${NGINX_STREAM_FILE}"
    printf '%s\n' 'site-config' >"${NGINX_SITES_AVAILABLE}/proxy-stack-xhttp-x.example.com.conf"
    printf '%s\n' 'enabled-config' >"${NGINX_SITES_ENABLED}/proxy-stack-xhttp-x.example.com.conf"
    printf '%s\n' 'xray-config' >"${XRAY_CONFIG}"
    printf '%s\n' 'xray-service' >"${XRAY_SERVICE_FILE}"
    printf '%s\n' 'sing-box-config' >"${SING_BOX_CONFIG}"
    printf '%s\n' 'sing-box-service' >"${SING_BOX_SERVICE_FILE}"
    printf '%s\n' 'dropin' >"${SING_BOX_SERVICE_DROPIN_DIR}/override.conf"
    printf '%s\n' 'anytls-cert' >"${SING_BOX_CERT_DIR}/fullchain.pem"
    printf '%s\n' 'hook' >"${CERT_HOOK}"
    printf '%s\n' 'client' >"${CLIENT_DIR}/xhttp-x.example.com.yaml"
    printf '%s\n' 'static-site' >"${WEB_ROOT}/x.example.com/index.html"

    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/uninstall-nginx-xhttp-reality.sh"
    XHTTP_DOMAIN="x.example.com"
    REALITY_DOMAIN=""
    ANYTLS_DOMAIN=""
    create_backup >/dev/null

    printf '%s\n' 'mutated' >"${STATE_FILE}"
    printf '%s\n' 'mutated' >"${NGINX_CONF}"
    rm -f "${NGINX_SITES_AVAILABLE}/proxy-stack-xhttp-x.example.com.conf" \
      "${NGINX_SITES_ENABLED}/proxy-stack-xhttp-x.example.com.conf" \
      "${XRAY_CONFIG}" "${XRAY_SERVICE_FILE}" "${SING_BOX_CONFIG}" \
      "${SING_BOX_SERVICE_FILE}" "${CERT_HOOK}" "${CLIENT_DIR}/xhttp-x.example.com.yaml"
    rm -rf -- "${SING_BOX_CERT_DIR}"
    rm -rf -- "${WEB_ROOT}/x.example.com"

    restore_uninstall_backup >/dev/null 2>&1
    assert_file_contains "${STATE_FILE}" 'x.example.com'
    assert_file_contains "${NGINX_CONF}" 'events {}'
    assert_file_contains "${NGINX_SITES_AVAILABLE}/proxy-stack-xhttp-x.example.com.conf" 'site-config'
    assert_file_contains "${XRAY_CONFIG}" 'xray-config'
    assert_file_contains "${SING_BOX_CERT_DIR}/fullchain.pem" 'anytls-cert'
    assert_file_contains "${CLIENT_DIR}/xhttp-x.example.com.yaml" 'client'
    assert_file_contains "${WEB_ROOT}/x.example.com/index.html" 'static-site'
  )
}

test_uninstall_failure_triggers_restore() {
  (
    local marker="${TMP_ROOT}/restore-called"
    local rc
    set +e
    (
      # shellcheck disable=SC1091
      source "${ROOT_DIR}/scripts/uninstall-nginx-xhttp-reality.sh"
      # shellcheck disable=SC2329
      restore_uninstall_backup() { printf 'restored\n' >"${marker}"; }
      UNINSTALL_TX_ACTIVE=1
      UNINSTALL_COMMITTED=0
      trap watch_uninstall_exit EXIT
      false
    )
    rc=$?
    set -e
    [[ "${rc}" -eq 1 ]] || fail "expected failed uninstall to return 1, got ${rc}"
  )
  [[ -f "${TMP_ROOT}/restore-called" ]]
}

test_xhttp_mode() {
  (
    local state="${TMP_ROOT}/mode-state.json"
    local clients="${TMP_ROOT}/mode-clients"
    local uri
    mkdir -p "${clients}"
    jq -n '{
      xhttp: {
        domain: "x.example.com",
        uuid: "11111111-1111-4111-8111-111111111111",
        path: "/abc/",
        node_name: "X",
        port: 10880,
        mode: "stream-up"
      },
      xhttp_reality: {
        domain: "xr.example.com",
        uuid: "33333333-3333-4333-8333-333333333333",
        node_name: "XR",
        port: 8448,
        path: "/xr/",
        mode: "auto",
        private_key: "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC",
        public_key: "DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD",
        short_id: "aabb"
      },
      reality: null,
      anytls: null
    }' >"${state}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"

    validate_xhttp_mode packet-up || fail "packet-up was rejected"
    validate_xhttp_mode stream-up || fail "stream-up was rejected"
    validate_xhttp_mode auto || fail "auto was rejected"
    if validate_xhttp_mode bogus; then fail "bogus mode was accepted"; fi

    build_xray_config_json "${state}" | jq -e '
      .inbounds[] | select(.tag == "xhttp-in") |
      .streamSettings.xhttpSettings.mode == "stream-up"
    ' >/dev/null || fail "xhttp inbound did not use state mode"
    build_xray_config_json "${state}" | jq -e '
      .inbounds[] | select(.tag == "xhttp-reality-in") |
      .streamSettings.xhttpSettings.mode == "auto"
    ' >/dev/null || fail "xhttp-reality inbound did not use state mode"

    NEW_STATE_FILE="${state}"
    CLIENT_DIR="${clients}"
    write_xhttp_client
    write_xhttp_reality_client
    uri="$(cat "${clients}/xhttp-x.example.com.uri")"
    grep -Fq 'mode=stream-up' <<<"${uri}" || fail "xhttp uri kept the default mode"
    grep -Fq 'mode: stream-up' "${clients}/xhttp-x.example.com.yaml" || fail "xhttp yaml kept the default mode"
    uri="$(cat "${clients}/xhttp-reality-xr.example.com.uri")"
    grep -Fq 'mode=auto' <<<"${uri}" || fail "xhttp-reality uri kept the default mode"
    grep -Fq 'mode: auto' "${clients}/xhttp-reality-xr.example.com.yaml" || fail "xhttp-reality yaml kept the default mode"

    STATE_FILE="${state}"
    export_json_content | jq -e '.xhttp.mode == "stream-up" and .xhttp_reality.mode == "auto"' >/dev/null \
      || fail "json export did not use state mode"
    export_surge_content >"${TMP_ROOT}/mode-surge.conf"
    grep -Fq 'xhttp-mode=stream-up' "${TMP_ROOT}/mode-surge.conf" || fail "surge export did not use state mode"

    STATE_DIR="${TMP_ROOT}"
    NEW_STATE_FILE="${TMP_ROOT}/mode-new-state.json"
    cp "${state}" "${NEW_STATE_FILE}"
    XHTTP_VLESS_ENCRYPTION=0
    XHTTP_MODE_EXPLICIT=0
    XHTTP_MODE=packet-up
    prepare_xhttp_node
    jq -e '.xhttp.mode == "stream-up"' "${NEW_STATE_FILE}" >/dev/null \
      || fail "install without --xhttp-mode reset the stored mode"
    XHTTP_MODE_EXPLICIT=1
    XHTTP_MODE=auto
    prepare_xhttp_node
    jq -e '.xhttp.mode == "auto"' "${NEW_STATE_FILE}" >/dev/null \
      || fail "install with --xhttp-mode did not apply the new mode"

    XHTTP_REALITY_VLESS_ENCRYPTION=0
    XHTTP_REALITY_MODE_EXPLICIT=0
    XHTTP_REALITY_MODE=packet-up
    prepare_xhttp_reality_node
    jq -e '.xhttp_reality.mode == "auto"' "${NEW_STATE_FILE}" >/dev/null \
      || fail "install without --xhttp-reality-mode reset the stored mode"
    XHTTP_REALITY_MODE_EXPLICIT=1
    XHTTP_REALITY_MODE=stream-up
    prepare_xhttp_reality_node
    jq -e '.xhttp_reality.mode == "stream-up"' "${NEW_STATE_FILE}" >/dev/null \
      || fail "install with --xhttp-reality-mode did not apply the new mode"
  )
}

test_snell_config_and_export() {
  (
    local base="${TMP_ROOT}/snell"
    local state="${base}/state.json"
    local new_state="${base}/new-state.json"
    local clients="${base}/clients"
    local config surge_line old_psk new_psk
    mkdir -p "${base}" "${clients}"
    jq -n '{
      version: 2,
      https_port: 8443,
      https_fallback_port: 8446,
      anytls_relay_port: 8447,
      xhttp: null,
      reality: null,
      xhttp_reality: null,
      anytls: null,
      snell: null
    }' >"${state}"
    cp "${state}" "${new_state}"

    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    parse_args install --mode snell \
      --snell-host 203.0.113.10 \
      --snell-port 6160 \
      --snell-psk 0123456789abcdef
    assert_eq "snell" "${MODE}"
    assert_eq "203.0.113.10" "${SNELL_HOST}"
    assert_eq "6160" "${SNELL_PORT}"

    STATE_DIR="${base}"
    STATE_FILE="${state}"
    NEW_STATE_FILE="${new_state}"
    CLIENT_DIR="${clients}"
    prepare_snell_node
    jq -e '.snell.host == "203.0.113.10" and .snell.port == 6160 and .snell.version == 5 and .snell.psk == "0123456789abcdef"' \
      "${new_state}" >/dev/null || fail "snell state was not generated"

    config="$(render_snell_config)"
    grep -Fq '[snell-server]' <<<"${config}" || fail "snell config missing section"
    grep -Fq 'listen = 0.0.0.0:6160' <<<"${config}" || fail "snell config missing listen"
    grep -Fq 'psk = 0123456789abcdef' <<<"${config}" || fail "snell config missing psk"

    write_snell_client
    assert_file_contains "${clients}/snell-203.0.113.10.surge" \
      'SNELL-203.0.113.10 = snell, 203.0.113.10, 6160, psk=0123456789abcdef, version=5'

    cp "${new_state}" "${state}"
    STATE_FILE="${state}"
    NEW_STATE_FILE="${state}"
    surge_line="$(render_snell_surge_line)"
    assert_eq "SNELL-203.0.113.10 = snell, 203.0.113.10, 6160, psk=0123456789abcdef, version=5" "${surge_line}"
    export_surge_content | grep -Fq 'version=5' || fail "surge export missing snell"
    export_clash_content | grep -F 'type: snell' >/dev/null || fail "clash export missing snell"
    export_clash_content | grep -F 'psk: "0123456789abcdef"' >/dev/null || fail "clash export missing snell psk"
    export_list_content | grep -Fq 'SNELL-203.0.113.10 = snell, 203.0.113.10, 6160' \
      || fail "list export missing snell"
    export_json_content | jq -e '.snell.protocol == "snell" and .snell.port == 6160 and .snell.version == 5' >/dev/null \
      || fail "json export missing snell"

    NEW_STATE_FILE="${new_state}"
    old_psk="$(jq -r '.snell.psk' "${new_state}")"
    SNELL_PSK=""
    SNELL_PORT_EXPLICIT=0
    SNELL_PORT=6160
    ROTATE_SNELL_PSK=0
    prepare_snell_node
    assert_eq "${old_psk}" "$(jq -r '.snell.psk' "${new_state}")"

    ROTATE_SNELL_PSK=1
    prepare_snell_node
    new_psk="$(jq -r '.snell.psk' "${new_state}")"
    [[ "${new_psk}" != "${old_psk}" ]] || fail "snell PSK rotation did not change key"
    validate_snell_psk "${new_psk}" || fail "rotated snell PSK is invalid"

    set +e
    validate_snell_host 'bad host'
    local rc=$?
    set -e
    [[ "${rc}" -ne 0 ]] || fail "invalid snell host was accepted"
  )
}

test_snell_auto_host() {
  (
    local base="${TMP_ROOT}/snell-auto"
    local fake_bin="${TMP_ROOT}/snell-auto-bin"
    local detected
    mkdir -p "${base}" "${fake_bin}"
    cat >"${fake_bin}/curl" <<'SCRIPT'
#!/usr/bin/env bash
printf '203.0.113.20\n'
SCRIPT
    chmod 0755 "${fake_bin}/curl"
    export PATH="${fake_bin}:${PATH}"

    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    STATE_DIR="${base}"
    STATE_FILE="${base}/state.json"
    printf '%s\n' '{"snell":null}' >"${STATE_FILE}"
    SNELL_HOST=""
    INTERACTIVE=0

    detected="$(detect_snell_public_ipv4)"
    assert_eq "203.0.113.20" "${detected}"
    resolve_snell_host >/dev/null
    assert_eq "203.0.113.20" "${SNELL_HOST}"

    SNELL_HOST="snell.example.com"
    resolve_snell_host >/dev/null
    assert_eq "snell.example.com" "${SNELL_HOST}"
  )
}

test_naiveproxy_uninstall_state() {
  (
    local dir="${TMP_ROOT}/naive-uninstall"
    mkdir -p "${dir}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/uninstall-nginx-xhttp-reality.sh"
    STATE_DIR="${dir}"
    STATE_FILE="${dir}/state.json"
    printf '%s\n' '{"xhttp":null,"reality":null,"xhttp_reality":null,"anytls":null,"snell":null,"naiveproxy":{"domain":"n.example.com","port":8449}}' >"${STATE_FILE}"
    state_has naiveproxy || fail "naiveproxy state missing"
    MODE=naiveproxy
    validate_mode || fail "naiveproxy mode must be valid"
    choose_mode <<<"6"
    [[ "${MODE}" == "naiveproxy" ]] || fail "uninstall menu option 6 must select naiveproxy"
    choose_mode <<<"7"
    [[ "${MODE}" == "all" ]] || fail "uninstall menu option 7 must select all"
    update_state_after_removal
    jq -e '.naiveproxy == null' "${STATE_FILE}" >/dev/null || fail "naive state not cleared"
    STATE_FILE="${dir}/missing-state.json"
    require_root() { :; }
    require_tools() { :; }
    acquire_kp_lock() { :; }
    main --mode naiveproxy --yes >/dev/null 2>&1 || fail "uninstalling naiveproxy without state must be a no-op"
  )
}

test_naiveproxy_uninstall_stops_caddy() {
  (
    local base="${TMP_ROOT}/naive-stop"
    local fake_bin="${base}/bin"
    local log="${base}/systemctl.log"
    mkdir -p "${base}" "${fake_bin}"
    cat >"${fake_bin}/systemctl" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_SYSTEMCTL_LOG}"
exit 0
SH
    chmod 0755 "${fake_bin}/systemctl"
    export PATH="${fake_bin}:${PATH}"
    export FAKE_SYSTEMCTL_LOG="${log}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/uninstall-nginx-xhttp-reality.sh"
    CADDY_CONFIG_DIR="${base}/caddy"
    CADDY_CONFIG="${CADDY_CONFIG_DIR}/Caddyfile"
    CADDY_SERVICE_FILE="${base}/caddy-naive.service"
    NAIVE_CONFIG_DIR="${base}/naive"
    NAIVE_CONFIG="${NAIVE_CONFIG_DIR}/server.json"
    NAIVE_SERVICE_FILE="${base}/naiveproxy.service"
    SING_BOX_SERVICE_FILE="${base}/sing-box.service"
    SING_BOX_CONFIG="${base}/sing-box.json"
    SING_BOX_SERVICE_DROPIN_DIR="${base}/sing-box.service.d"
    SING_BOX_CERT_DIR="${base}/certs"
    SING_BOX_CONFIG_DIR="${base}"
    mkdir -p "${CADDY_CONFIG_DIR}" "${NAIVE_CONFIG_DIR}"
    : >"${CADDY_CONFIG}"
    : >"${CADDY_SERVICE_FILE}"
    : >"${NAIVE_CONFIG}"
    : >"${NAIVE_SERVICE_FILE}"
    remove_anytls_runtime
    [[ -f "${CADDY_CONFIG}" && -f "${CADDY_SERVICE_FILE}" ]] || fail "anytls removal deleted caddy files"
    remove_naive_runtime
    grep -Fxq 'stop caddy-naive.service' "${log}" || fail "caddy-naive stop missing"
    grep -Fxq 'disable caddy-naive.service' "${log}" || fail "caddy-naive disable missing"
    [[ ! -e "${CADDY_CONFIG}" && ! -e "${CADDY_SERVICE_FILE}" ]] || fail "caddy files not removed"
  )
}

test_snell_uninstall_state() {
  (
    local dir="${TMP_ROOT}/snell-uninstall"
    mkdir -p "${dir}"
    STATE_DIR="${dir}"
    STATE_FILE="${dir}/state.json"
    printf '%s\n' '{"xhttp":null,"reality":null,"anytls":null,"snell":{"host":"203.0.113.10","port":6160,"psk":"0123456789abcdef","version":5}}' >"${STATE_FILE}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/uninstall-nginx-xhttp-reality.sh"
    state_has snell || fail "snell state key was not resolved"
    assert_eq "203.0.113.10" "$(jq -r '.snell.host' "${STATE_FILE}")"
    MODE=snell
    update_state_after_removal
    jq -e '.snell == null' "${STATE_FILE}" >/dev/null
    remaining_mode >/dev/null
  )
}

test_snell_install_flow() {
  (
    local base="${TMP_ROOT}/snell-flow"
    local fake_bin="${base}/bin"
    local output
    mkdir -p "${fake_bin}"
    cat >"${fake_bin}/systemctl" <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT
    cat >"${fake_bin}/chown" <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT
    chmod 0755 "${fake_bin}/systemctl" "${fake_bin}/chown"
    export PATH="${fake_bin}:${PATH}"

    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    STATE_DIR="${base}/state"
    STATE_FILE="${STATE_DIR}/state.json"
    BACKUP_ROOT="${base}/backups"
    CLIENT_DIR="${base}/clients"
    SNELL_BIN="${base}/bin/snell-server"
    SNELL_CONFIG_DIR="${base}/etc/snell"
    SNELL_CONFIG="${SNELL_CONFIG_DIR}/snell-server.conf"
    SNELL_SERVICE_NAME="snell-server"
    SNELL_SERVICE_FILE="${base}/systemd/snell-server.service"
    INSTALL_CLI=0
    MODE=snell
    ACTION=install
    INTERACTIVE=0
    SNELL_HOST="203.0.113.10"
    SNELL_PORT=6160
    SNELL_PORT_EXPLICIT=0
    SNELL_PSK=""
    ROTATE_SNELL_PSK=0
    FORCE_SNELL_INSTALL=0

    install_snell_dependencies() { :; }
    ensure_snell_user() { install -d -m 0750 "${SNELL_CONFIG_DIR}"; }
    install_snell_binary() {
      cat >"${SNELL_BIN}" <<'SCRIPT'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
  printf 'snell-server v5.0.1\n'
elif [[ "${1:-}" == "-c" ]]; then
  exit 0
fi
SCRIPT
      chmod 0755 "${SNELL_BIN}"
    }

    output="$(run_snell_install)"
    grep -Fq 'Snell 部署完成' <<<"${output}" || fail "snell summary missing"
    jq -e '.snell.host == "203.0.113.10" and .snell.port == 6160 and .snell.version == 5 and (.snell.psk | length == 64)' \
      "${STATE_FILE}" >/dev/null || fail "snell install flow generated invalid state"
    assert_file_contains "${SNELL_CONFIG}" 'listen = 0.0.0.0:6160'
    assert_file_contains "${SNELL_SERVICE_FILE}" 'ExecStart='
    assert_file_contains "${SNELL_SERVICE_FILE}" 'User=snell'
    assert_file_contains "${CLIENT_DIR}/snell-203.0.113.10.surge" 'version=5'
    assert_eq "5.0.1" "$(snell_installed_version)"

    create_snell_backup >/dev/null
    printf '%s\n' 'broken-config' >"${SNELL_CONFIG}"
    printf '%s\n' 'broken-client' >"${CLIENT_DIR}/snell-203.0.113.10.surge"
    restore_snell_backup >/dev/null 2>&1
    assert_file_contains "${SNELL_CONFIG}" 'listen = 0.0.0.0:6160'
    assert_file_contains "${CLIENT_DIR}/snell-203.0.113.10.surge" 'version=5'
    cleanup_runtime
  )
}

test_uninstall_preserves_snell() {
  (
    local base="${TMP_ROOT}/snell-preserve"
    local fake_bin="${TMP_ROOT}/snell-preserve-bin"
    mkdir -p "${fake_bin}"
    cat >"${fake_bin}/systemctl" <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT
    cat >"${fake_bin}/nginx" <<'SCRIPT'
#!/usr/bin/env bash
exit 0
SCRIPT
    chmod 0755 "${fake_bin}/systemctl" "${fake_bin}/nginx"
    export PATH="${fake_bin}:${PATH}"

    export STATE_DIR="${base}/state"
    export STATE_FILE="${STATE_DIR}/state.json"
    export BACKUP_ROOT="${base}/backups"
    export CLIENT_DIR="${base}/clients"
    export WEB_ROOT="${base}/www"
    export NGINX_CONF="${base}/nginx/nginx.conf"
    export NGINX_SITES_AVAILABLE="${base}/nginx/sites-available"
    export NGINX_SITES_ENABLED="${base}/nginx/sites-enabled"
    export NGINX_STREAM_DIR="${base}/nginx/stream"
    export NGINX_STREAM_FILE="${NGINX_STREAM_DIR}/stream.conf"
    export XRAY_CONFIG="${base}/xray/proxy-stack.json"
    export XRAY_SERVICE_FILE="${base}/systemd/xray-proxy-stack.service"
    export SING_BOX_CONFIG="${base}/sing-box/anytls.json"
    export SING_BOX_SERVICE_FILE="${base}/systemd/sing-box-anytls.service"
    export SING_BOX_SERVICE_DROPIN_DIR="${SING_BOX_SERVICE_FILE}.d"
    export SING_BOX_CERT_DIR="${base}/sing-box/certs"
    export SNELL_CONFIG_DIR="${base}/snell"
    export SNELL_CONFIG="${SNELL_CONFIG_DIR}/snell-server.conf"
    export SNELL_SERVICE_FILE="${base}/systemd/snell-server.service"
    export CERT_HOOK="${base}/letsencrypt/10-reload.sh"

    mkdir -p "${STATE_DIR}" "${CLIENT_DIR}" "${NGINX_SITES_AVAILABLE}" \
      "${NGINX_SITES_ENABLED}" "${NGINX_STREAM_DIR}" "${XRAY_CONFIG%/*}" \
      "${XRAY_SERVICE_FILE%/*}" "${SNELL_CONFIG_DIR}" "${SNELL_SERVICE_FILE%/*}" \
      "${CERT_HOOK%/*}"
    printf '%s\n' '{"xhttp":{"domain":"x.example.com"},"snell":{"host":"203.0.113.10","port":6160,"psk":"0123456789abcdef","version":5}}' >"${STATE_FILE}"
    printf '%s\n' 'events {}' >"${NGINX_CONF}"
    printf '%s\n' 'stream {}' >"${NGINX_STREAM_FILE}"
    printf '%s\n' 'xray' >"${XRAY_CONFIG}"
    printf '%s\n' '[snell-server]' >"${SNELL_CONFIG}"
    printf '%s\n' 'snell-service' >"${SNELL_SERVICE_FILE}"
    printf '%s\n' 'xhttp-client' >"${CLIENT_DIR}/xhttp-x.example.com.yaml"
    printf '%s\n' 'snell-client' >"${CLIENT_DIR}/snell-203.0.113.10.surge"

    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/uninstall-nginx-xhttp-reality.sh"
    MODE=xhttp
    update_state_after_removal
    full_uninstall 1 >/dev/null

    [[ -f "${SNELL_CONFIG}" ]] || fail "snell config was removed"
    [[ -f "${SNELL_SERVICE_FILE}" ]] || fail "snell service was removed"
    [[ -f "${CLIENT_DIR}/snell-203.0.113.10.surge" ]] || fail "snell client was removed"
    [[ -f "${STATE_FILE}" ]] || fail "state file was removed"
    jq -e '.snell != null and .xhttp == null' "${STATE_FILE}" >/dev/null \
      || fail "snell state was not preserved"
    [[ ! -e "${XRAY_CONFIG}" ]] || fail "xray config was not removed"
    [[ ! -e "${CLIENT_DIR}/xhttp-x.example.com.yaml" ]] || fail "xhttp client was not removed"
  )
}

test_static_site_profiles() {
  (
    local base="${TMP_ROOT}/static-site-profiles"
    export WEB_ROOT="${base}/www"
    BACKUP_DIR="${base}/backups"
    FORCE_SITE_REWRITE=0
    STATIC_SITE_SOURCE_ROOT=""
    STATIC_SITE_SEED="profile-test"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"

    assert_eq "" "$(static_site_profile_theme auto)"
    assert_eq "0" "$(static_site_profile_theme studio)"
    assert_eq "5" "$(static_site_profile_theme docs)"
    validate_static_site_profile notes || fail "valid site profile rejected"
    if validate_static_site_profile unknown-profile 2>/dev/null; then
      fail "invalid site profile accepted"
    fi

    ensure_static_site software.example.com 2 software 1 >/dev/null
    assert_file_contains "${WEB_ROOT}/software.example.com/index.html" \
      "Tools that remove friction from everyday work."
    assert_file_contains "${WEB_ROOT}/software.example.com/features/index.html" "Shared plans"
    assert_file_contains "${WEB_ROOT}/software.example.com/sitemap.xml" "/features/"

    ensure_static_site notes.example.com 2 notes 1 >/dev/null
    assert_file_contains "${WEB_ROOT}/notes.example.com/index.html" \
      "Notes on software, systems, and the work around them."
    assert_file_contains "${WEB_ROOT}/notes.example.com/archive/index.html" "Operational foundations"

    ensure_static_site software.example.com 2 notes 0 >/dev/null
    assert_file_contains "${WEB_ROOT}/software.example.com/index.html" \
      "Tools that remove friction from everyday work."
    ensure_static_site software.example.com 2 notes 1 >/dev/null
    assert_file_contains "${WEB_ROOT}/software.example.com/index.html" \
      "Notes on software, systems, and the work around them."
    assert_file_contains "${WEB_ROOT}/software.example.com/archive/index.html" "Field notes"

    ensure_static_site auto.example.com 2 auto 1 >/dev/null
    [[ -f "${WEB_ROOT}/auto.example.com/index.html" ]] || fail "auto site was not generated"

    mkdir -p "${base}/custom-sources/custom.example.com"
    printf '%s\n' '<p>custom-marker</p>' >"${base}/custom-sources/custom.example.com/index.html"
    STATIC_SITE_SOURCE_ROOT="${base}/custom-sources"
    ensure_static_site custom.example.com 2 studio 1 >/dev/null
    assert_file_contains "${WEB_ROOT}/custom.example.com/index.html" "custom-marker"

    if (ensure_static_site invalid.example.com 2 unknown-profile 1 >/dev/null 2>&1); then
      fail "invalid site profile was generated"
    fi
  )
}

test_site_profile_cli_and_state() {
  (
    local base="${TMP_ROOT}/site-profile-state"
    mkdir -p "${base}/state"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    STATE_DIR="${base}/state"
    STATE_FILE="${STATE_DIR}/state.json"
    BACKUP_ROOT="${base}/backups"
    jq -n '{
      version: 2,
      https_port: 8443,
      https_fallback_port: 8446,
      anytls_relay_port: 8447,
      xhttp: null,
      reality: {
        domain: "reality.example.com",
        uuid: "22222222-2222-4222-8222-222222222222",
        node_name: "R",
        port: 8444,
        private_key: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
        public_key: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
        short_id: "abcd",
        flow: "xtls-rprx-vision",
        site_profile: "studio",
        site_variant: 2
      },
      xhttp_reality: null,
      anytls: null,
      snell: null
    }' >"${STATE_FILE}"
    NEW_STATE_FILE="$(mktemp "${STATE_DIR}/state.new.XXXXXX")"
    cp "${STATE_FILE}" "${NEW_STATE_FILE}"

    assert_eq "1" "$(site_profile_needs_rewrite reality notes)"
    assert_eq "0" "$(site_profile_needs_rewrite reality studio)"

    parse_args install --mode reality --reality-domain reality.example.com --site-profile notes
    assert_eq "install" "${ACTION}"
    assert_eq "reality" "${MODE}"
    assert_eq "notes" "${SITE_PROFILE}"
    assert_eq "1" "${SITE_PROFILE_EXPLICIT}"

    prepare_reality_node
    jq -e '.reality.site_profile == "notes"' "${NEW_STATE_FILE}" >/dev/null \
      || fail "selected site profile was not stored"

    SITE_PROFILE="auto"
    SITE_PROFILE_EXPLICIT=0
    REALITY_DOMAIN=""
    prepare_reality_node
    jq -e '.reality.site_profile == "notes"' "${NEW_STATE_FILE}" >/dev/null \
      || fail "existing site profile was not preserved"
  )
}

run_test 'shell syntax' test_shell_syntax
run_test 'version command' test_version
run_test 'local installer manifest' test_local_installer_manifest
run_test 'web ui assets' test_web_ui_assets
run_test 'web installer noninteractive' test_web_installer_noninteractive
run_test 'web installer generated credentials' test_web_installer_generated_credentials
run_test 'web server unit tests' test_web_server_tests
run_test 'static site profiles' test_static_site_profiles
run_test 'site profile CLI and state' test_site_profile_cli_and_state
run_test 'kp deploy error propagation' test_kp_error_propagation
run_test 'kp uninstall error propagation' test_uninstall_error_propagation
run_test 'kp install requires target' test_install_requires_target
run_test 'kp install target routing' test_install_target_routing
run_test 'kp mode routing' test_kp_mode_routing
run_test 'kp install rejects legacy mode' test_install_rejects_legacy_mode
run_test 'kp bbr target routing' test_bbr_target_routing
run_test 'kp ssh target routing' test_ssh_target_routing
run_test 'ssh key-only flow' test_ssh_key_only_flow
run_test 'ssh password login command' test_ssh_password_login_command
run_test 'ssh key-only guards' test_ssh_key_only_guards
run_test 'ssh key-only main-config fallback' test_ssh_key_only_fallback
run_test 'kp update routing' test_kp_update_routing
run_test 'kp update' test_kp_update
run_test 'kp fail2ban routing' test_fail2ban_routing
run_test 'kp fail2ban install and banned list' test_fail2ban_install_and_banned
run_test 'BBR benchmark helpers' test_bbr_benchmark_helpers
run_test 'legacy deploy BBR removed' test_legacy_deploy_bbr_removed
run_test 'kp uninstall requires target' test_uninstall_requires_target
run_test 'kp uninstall target routing' test_uninstall_target_routing
run_test 'kp uninstall rejects legacy mode' test_uninstall_rejects_legacy_mode
run_test 'secret redaction' test_secret_redaction
run_test 'process lock' test_process_lock
run_test 'certificate renewal detection' test_certificate_renewal_detection
run_test 'config builders' test_config_builders
run_test 'xhttp mode selection' test_xhttp_mode
run_test 'snell config and export' test_snell_config_and_export
run_test 'snell auto host detection' test_snell_auto_host
run_test 'snell uninstall state' test_snell_uninstall_state
run_test 'naiveproxy uninstall state' test_naiveproxy_uninstall_state
run_test 'naiveproxy uninstall stops caddy' test_naiveproxy_uninstall_stops_caddy
run_test 'snell install flow' test_snell_install_flow
run_test 'uninstall preserves snell' test_uninstall_preserves_snell
run_test 'xhttp reality client' test_xhttp_reality_client
run_test 'xhttp reality encryption reuse' test_xhttp_reality_encryption_reuse
run_test 'xhttp reality nginx fallback' test_xhttp_reality_nginx
run_test 'client uri completeness' test_client_uri_completeness
run_test 'list export' test_list_export
run_test 'export is stateless' test_export_stateless
run_test 'protocol scope' test_protocol_scope
run_test 'uninstall xhttp reality state' test_uninstall_xhttp_reality_state
run_test 'uninstall backup restore' test_uninstall_backup_restore
run_test 'uninstall failure triggers restore' test_uninstall_failure_triggers_restore

test_naiveproxy_config_and_scope() {
  (
    local base="${TMP_ROOT}/naiveproxy"
    local state="${base}/state.json"
    local new_state="${base}/new-state.json"
    local clients="${base}/clients"
    local caddy
    mkdir -p "${base}" "${clients}"
    jq -n '{version:2, xhttp:null, reality:null, xhttp_reality:null, anytls:null, snell:null, naiveproxy:null}' >"${state}"
    cp "${state}" "${new_state}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    STATE_DIR="${base}"
    STATE_FILE="${state}"
    NEW_STATE_FILE="${new_state}"
    CLIENT_DIR="${clients}"
    CADDY_CONFIG_DIR="${base}/etc/caddy"
    CADDY_CONFIG="${CADDY_CONFIG_DIR}/Caddyfile"
    CADDY_SERVICE_FILE="${base}/etc/systemd/caddy-naive.service"
    CADDY_BIN="/usr/local/bin/caddy-naive"
    MODE="all"
    if install_uses_protocol naiveproxy; then fail "all must not include naiveproxy"; fi
    MODE="naiveproxy"
    install_uses_protocol naiveproxy || fail "naiveproxy scope missing"
    parse_args install --mode naiveproxy --naive-domain n.example.com --naive-username alice --naive-password '0123456789abcdef'
    assert_eq "n.example.com" "${NAIVE_DOMAIN}"
    assert_eq "alice" "${NAIVE_USERNAME}"
    prepare_naiveproxy_node
    jq -e '.naiveproxy.domain == "n.example.com" and .naiveproxy.username == "alice" and .naiveproxy.password == "0123456789abcdef"' "${new_state}" >/dev/null || fail "naive state missing"
    jq -e '.naiveproxy.port == null' "${new_state}" >/dev/null || fail "naive state must not contain a backend port"
    mkdir -p "${CADDY_CONFIG_DIR}" "${clients}" "$(dirname "${CADDY_SERVICE_FILE}")"
    render_caddy_naivefile >/dev/null
    grep -Fq 'forward_proxy {' "${CADDY_CONFIG}" || fail "caddy forward_proxy missing"
    grep -Fq 'auto_https off' "${CADDY_CONFIG}" || fail "caddy auto_https must be disabled"
    grep -Fq 'storage file_system /var/lib/caddy-naive' "${CADDY_CONFIG}" || fail "caddy storage must be writable"
    grep -Fq 'persist_config off' "${CADDY_CONFIG}" || fail "caddy persist_config must be off"
    grep -Fq 'basic_auth alice 0123456789abcdef' "${CADDY_CONFIG}" || fail "caddy basic_auth missing"
    grep -Fq 'probe_resistance' "${CADDY_CONFIG}" || fail "caddy probe_resistance missing"
    if grep -Fq 'upstream' "${CADDY_CONFIG}"; then fail "caddy config must not point at a local naive backend"; fi
    grep -Fq ":443, n.example.com {" "${CADDY_CONFIG}" || fail "caddy 443 site missing"
    write_naiveproxy_config
    grep -Fq 'type: naive' "${clients}/naive-n.example.com.yaml" || fail "naive client yaml missing"
    grep -Fq 'naive://alice:' "${clients}/naive-n.example.com.uri" || fail "naive client uri missing"
    write_caddy_service
    grep -Fq "ExecStart=${CADDY_BIN} run --config ${CADDY_CONFIG} --adapter caddyfile" "${CADDY_SERVICE_FILE}" || fail "caddy service ExecStart invalid"
    grep -Fq 'Environment=HOME=/var/lib/caddy-naive' "${CADDY_SERVICE_FILE}" || fail "caddy service HOME invalid"
    if grep -Fq 'naive-server' "${CADDY_SERVICE_FILE}"; then fail "caddy service must not reference naive-server"; fi
    cp "${new_state}" "${state}"
    STATE_FILE="${state}"
    NEW_STATE_FILE="${state}"
    mkdir -p "${base}/backups"
    BACKUP_ROOT="${base}/backups"
    create_naiveproxy_backup >/dev/null || fail "naiveproxy backup failed"
    [[ -f "${BACKUP_DIR}/naive/Caddyfile" ]] || fail "naiveproxy backup missing Caddyfile"
    [[ -f "${BACKUP_DIR}/naive/naive-n.example.com.yaml" ]] || fail "naiveproxy backup missing client config"
    export_clash_content | grep -F 'type: naive' >/dev/null || fail "clash export missing naive"
    export_uri_content | grep -Fq 'naive://alice:' || fail "uri export missing naive"
    export_json_content | jq -e '.naiveproxy.protocol == "naive"' >/dev/null || fail "json export missing naive"
  )
}

test_naiveproxy_requires_exclusive_host() {
  (
    local base="${TMP_ROOT}/naive-exclusive"
    local fake_bin="${base}/bin"
    mkdir -p "${base}" "${fake_bin}"
    printf '%s\n' '#!/usr/bin/env bash' 'exit 1' >"${fake_bin}/systemctl"
    chmod 0755 "${fake_bin}/systemctl"
    export PATH="${fake_bin}:${PATH}"
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/scripts/deploy-nginx-proxy-stack.sh"
    STATE_FILE="${base}/state.json"
    printf '%s\n' '{"xhttp":{"domain":"x.example.com"},"naiveproxy":null}' >"${STATE_FILE}"
    if (require_naiveproxy_exclusive_host) >/dev/null 2>&1; then
      fail "existing xhttp should block naiveproxy"
    fi
    local own_bin="${base}/own-bin"
    mkdir -p "${own_bin}"
    cat >"${own_bin}/systemctl" <<'SH'
#!/usr/bin/env bash
[[ "$*" == *"caddy-naive"* ]] && exit 0
exit 1
SH
    chmod 0755 "${own_bin}/systemctl"
    printf '%s\n' '{"naiveproxy":{"domain":"n.example.com"}}' >"${STATE_FILE}"
    if ! (PATH="${own_bin}:${PATH}"; require_naiveproxy_exclusive_host) >/dev/null 2>&1; then
      fail "active own caddy-naive should allow naiveproxy reinstall"
    fi
  )
}

test_naiveproxy_domain_prompt() {
  python3 - "${ROOT_DIR}" <<'PY'
import os
import pty
import select
import subprocess
import sys
import time

script = os.path.join(sys.argv[1], "scripts/deploy-nginx-proxy-stack.sh")
master, slave = pty.openpty()
process = subprocess.Popen(
    ["bash", "-c", f'source "{script}"; stty -echo; prompt_domain naiveproxy ""'],
    stdin=slave,
    stdout=slave,
    stderr=slave,
    close_fds=True,
)
os.close(slave)
time.sleep(0.2)
os.write(master, b"n.example.com\n")
output = b""
deadline = time.time() + 5
while time.time() < deadline:
    ready, _, _ = select.select([master], [], [], 0.1)
    if ready:
        try:
            chunk = os.read(master, 4096)
        except OSError:
            break
        if not chunk:
            break
        output += chunk
    if process.poll() is not None:
        break
returncode = process.wait(timeout=5)
os.close(master)
assert returncode == 0, output.decode("utf-8", "replace")
assert output.endswith(b"n.example.com"), output.decode("utf-8", "replace")
PY
}

run_test 'naiveproxy config and scope' test_naiveproxy_config_and_scope
run_test 'naiveproxy requires exclusive host' test_naiveproxy_requires_exclusive_host
run_test 'naiveproxy domain prompt' test_naiveproxy_domain_prompt

printf '\n%d tests, %d failures\n' "${TESTS}" "${FAILURES}"
((FAILURES == 0))
