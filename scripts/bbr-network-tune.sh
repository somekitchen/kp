#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

# Adaptive BBR/fq tuning for Debian/Ubuntu VPS proxy servers.
# The profile is intentionally balanced; it does not use the project's extreme settings.

CONFIG_FILE="${CONFIG_FILE:-/etc/sysctl.d/99-zz-bbrv3-optimized.conf}"
SERVICE_FILE="${SERVICE_FILE:-/etc/systemd/system/bbrv3-network-tune.service}"
HELPER_FILE="${HELPER_FILE:-/usr/local/sbin/bbrv3-network-tune}"
BACKUP_ROOT="${BACKUP_ROOT:-/root/network-tuning-backups}"

QDISC="${QDISC:-fq}"
CC="${CC:-bbr}"
TX_QUEUELEN="${TX_QUEUELEN:-auto}"
NETDEV_BACKLOG="${NETDEV_BACKLOG:-auto}"
SOMAXCONN="${SOMAXCONN:-auto}"
TCP_MAX_SYN_BACKLOG="${TCP_MAX_SYN_BACKLOG:-auto}"
PORT_RANGE="${PORT_RANGE:-10000 65535}"
NOTSENT_LOWAT="${NOTSENT_LOWAT:-262144}"
TCP_LIMIT_OUTPUT="${TCP_LIMIT_OUTPUT:-4194304}"
TCP_FASTOPEN="${TCP_FASTOPEN:-3}"
TCP_MTU_PROBING="${TCP_MTU_PROBING:-1}"
TCP_ECN="${TCP_ECN:-2}"

# AUTO mode measures bandwidth and RTT. TCP_BUFFER_MB can override both sides.
TCP_BUFFER_MB="${TCP_BUFFER_MB:-auto}"
DOWN_MBPS="${DOWN_MBPS:-auto}"
UP_MBPS="${UP_MBPS:-auto}"
TARGET_HOST="${TARGET_HOST:-223.5.5.5}"
TARGET_RTT_MS="${TARGET_RTT_MS:-auto}"
AUTO_SPEEDTEST="${AUTO_SPEEDTEST:-1}"
AUTO_BENCHMARK="${AUTO_BENCHMARK:-${AUTO_SPEEDTEST}}"
BENCHMARK_ROUNDS="${BENCHMARK_ROUNDS:-5}"
BENCHMARK_WAIT_SECONDS="${BENCHMARK_WAIT_SECONDS:-2}"
BENCHMARK_ROUND_INTERVAL="${BENCHMARK_ROUND_INTERVAL:-1}"
BENCHMARK_DOWN_BYTES="${BENCHMARK_DOWN_BYTES:-50000000}"
BENCHMARK_UP_BYTES="${BENCHMARK_UP_BYTES:-20000000}"
BDP_HEADROOM_PCT="${BDP_HEADROOM_PCT:-175}"
BDP_MIN_MB="${BDP_MIN_MB:-16}"
SPEEDTEST_DOWN_BYTES="${SPEEDTEST_DOWN_BYTES:-50000000}"
SPEEDTEST_UP_BYTES="${SPEEDTEST_UP_BYTES:-20000000}"
SPEEDTEST_MAX_TIME="${SPEEDTEST_MAX_TIME:-40}"

CPU_CORES=1
MEM_TOTAL_MB=0
MEMORY_CAP_MB=32
RMEM_MB=32
WMEM_MB=32
MEASURED_RTT_MS=""
MEASURED_DOWN_MBPS=""
MEASURED_UP_MBPS=""
PLAN_RTT_MEASURED=0
PLAN_DOWN_MEASURED=0
PLAN_UP_MEASURED=0
BENCH_BEFORE_RTT_MS=""
BENCH_BEFORE_DOWN_MBPS=""
BENCH_BEFORE_UP_MBPS=""
BENCH_AFTER_RTT_MS=""
BENCH_AFTER_DOWN_MBPS=""
BENCH_AFTER_UP_MBPS=""
BENCH_BASELINE_SOURCE=""
BENCH_BEFORE_DOWN_SAMPLES=()
BENCH_BEFORE_UP_SAMPLES=()
BENCH_BEFORE_RTT_SAMPLES=()
BENCH_AFTER_DOWN_SAMPLES=()
BENCH_AFTER_UP_SAMPLES=()
BENCH_AFTER_RTT_SAMPLES=()
TUNING_MODE=""
TUNING_REASON=""

usage() {
  cat <<'EOF'
用法：
  bbrv3-network-tune.sh plan      只检测并展示推荐参数，不修改系统
  bbrv3-network-tune.sh apply     自动检测、应用调优并生成前后性能对比
  bbrv3-network-tune.sh status    查看当前状态
  bbrv3-network-tune.sh rollback  回滚最近一次调优
  bbrv3-network-tune.sh rollback /root/network-tuning-backups/某个目录
  bbrv3-network-tune.sh --help

自动检测：
  - CPU 核心数和内存容量
  - 默认路由出口网卡
  - BBR 拥塞控制算法支持
  - fq 队列算法支持
  - Cloudflare 短时上下行带宽
  - 到 TARGET_HOST 的 RTT
  - 按 BDP 和内存上限计算 TCP 缓冲
  - 带宽或 RTT 检测失败时回退到内存分档策略
  - apply 时执行前后短时测速，并生成 Markdown 性能报告

常用环境变量：
  TARGET_HOST=223.5.5.5        RTT 检测目标，可换成实际业务目标
  TARGET_RTT_MS=160            手动指定 RTT，跳过 ping
  DOWN_MBPS=1000               手动指定下行带宽，跳过下载测速
  UP_MBPS=500                  手动指定上行带宽，跳过上传测速
  AUTO_SPEEDTEST=0             禁止规划阶段自动测速
  AUTO_BENCHMARK=1             apply 时执行前后对比，默认跟随 AUTO_SPEEDTEST
  BENCHMARK_ROUNDS=5           应用前后各测速多少轮，默认 5 轮
  BENCHMARK_WAIT_SECONDS=2     应用参数后等待多少秒再测速
  BENCHMARK_ROUND_INTERVAL=1   每轮测速之间的间隔秒数
  BENCHMARK_DOWN_BYTES=50000000 每轮下载测速数据量
  BENCHMARK_UP_BYTES=20000000   每轮上传测速数据量
  默认 5 轮、前后共 10 轮，预计消耗约 700 MB 测试流量
  TCP_BUFFER_MB=32             手动锁定收发缓冲上限，跳过 BDP 计算
  BDP_HEADROOM_PCT=175         BDP 安全余量，默认 175%
  TX_QUEUELEN=10000            手动指定发送队列长度
  QDISC=fq                     手动指定队列算法
  CC=bbr                       手动指定拥塞控制算法

内存回退策略（测速或 RTT 不可用时）：
  < 1 GB：16 MB
  < 2 GB：24 MB
  >= 2 GB：32 MB

内存硬上限（BDP 计算结果也受此限制）：
  < 1 GB：16 MB
  < 2 GB：32 MB
  < 8 GB：64 MB
  >= 8 GB：128 MB
EOF
}

log() { printf '%s\n' "$*"; }
die() { printf '错误：%s\n' "$*" >&2; exit 1; }

is_number() {
  [[ "${1:-}" =~ ^[0-9]+([.][0-9]+)?$ ]]
}

is_positive_number() {
  is_number "${1:-}" && awk -v n="$1" 'BEGIN {exit !(n > 0)}'
}

clamp_int() {
  local value="$1" min="$2" max="$3"
  (( value < min )) && value="$min"
  (( value > max )) && value="$max"
  printf '%s\n' "$value"
}

ceil_int() {
  awk -v value="$1" 'BEGIN {printf "%.0f\n", int(value + 0.999999)}'
}

require_root() {
  [[ "$(id -u)" -eq 0 ]] || die "请使用 root 运行：sudo bash $0 ${1:-apply}"
}

require_linux() {
  [[ "$(uname -s)" == "Linux" ]] || die "此脚本只支持 Linux"
  command -v sysctl >/dev/null 2>&1 || die "缺少 sysctl"
  command -v ip >/dev/null 2>&1 || die "缺少 iproute2"
  command -v tc >/dev/null 2>&1 || die "缺少 tc"
  command -v systemctl >/dev/null 2>&1 || die "缺少 systemd"
  command -v awk >/dev/null 2>&1 || die "缺少 awk"
}

detect_host_profile() {
  local mem_kb fallback_mb

  CPU_CORES=$(getconf _NPROCESSORS_ONLN 2>/dev/null || nproc 2>/dev/null || printf '1')
  [[ "$CPU_CORES" =~ ^[0-9]+$ ]] && (( CPU_CORES > 0 )) || CPU_CORES=1

  mem_kb=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || true)
  if [[ "$mem_kb" =~ ^[0-9]+$ ]]; then
    MEM_TOTAL_MB=$((mem_kb / 1024))
  else
    MEM_TOTAL_MB=0
  fi

  if (( MEM_TOTAL_MB < 1024 )); then
    MEMORY_CAP_MB=16
    fallback_mb=16
  elif (( MEM_TOTAL_MB < 2048 )); then
    MEMORY_CAP_MB=32
    fallback_mb=24
  elif (( MEM_TOTAL_MB < 8192 )); then
    MEMORY_CAP_MB=64
    fallback_mb=32
  else
    MEMORY_CAP_MB=128
    fallback_mb=64
  fi

  FALLBACK_BUFFER_MB="${FALLBACK_BUFFER_MB:-$fallback_mb}"

  if [[ "$TX_QUEUELEN" == "auto" ]]; then
    TX_QUEUELEN=$(clamp_int $((CPU_CORES * 5000)) 5000 20000)
  fi
  if [[ "$NETDEV_BACKLOG" == "auto" ]]; then
    NETDEV_BACKLOG=$(clamp_int $((CPU_CORES * 8192)) 8192 65536)
  fi
  if [[ "$SOMAXCONN" == "auto" ]]; then
    SOMAXCONN=$(clamp_int $((CPU_CORES * 4096)) 8192 16384)
  fi
  if [[ "$TCP_MAX_SYN_BACKLOG" == "auto" ]]; then
    TCP_MAX_SYN_BACKLOG=$(clamp_int $((CPU_CORES * 4096)) 8192 32768)
  fi
}

get_default_interfaces() {
  {
    ip -o route show default 2>/dev/null || true
    ip -o -6 route show default 2>/dev/null || true
  } | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") print $(i + 1)}' | sort -u
}

preflight_features() {
  local available

  if ! get_default_interfaces | grep -q .; then
    die "未找到默认路由出口网卡"
  fi

  command -v modprobe >/dev/null 2>&1 || die "缺少 modprobe，无法检查内核模块"
  [[ "$QDISC" =~ ^[A-Za-z0-9_]+$ ]] || die "QDISC 名称不合法：$QDISC"
  [[ "$CC" =~ ^[A-Za-z0-9_]+$ ]] || die "CC 名称不合法：$CC"

  if [[ "$CC" == "bbr" ]]; then
    modprobe tcp_bbr >/dev/null 2>&1 || true
  fi
  available=$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null || true)
  if ! printf '%s\n' "$available" | tr ' ' '\n' | grep -qx "$CC"; then
    die "当前内核不支持或无法加载拥塞控制算法 $CC，已停止，未修改任何配置"
  fi

  if ! modprobe "sch_$QDISC" >/dev/null 2>&1; then
    builtin_file="/lib/modules/$(uname -r)/modules.builtin"
    if ! grep -qw "sch_$QDISC" /proc/modules 2>/dev/null       && ! { [[ -r "$builtin_file" ]] && grep -qE "/sch_${QDISC}\.ko$" "$builtin_file"; }; then
      die "当前内核不支持或无法加载队列算法 $QDISC，已停止，未修改任何配置"
    fi
  fi

  for key in \
    net.core.default_qdisc \
    net.ipv4.tcp_congestion_control \
    net.core.rmem_max \
    net.core.wmem_max \
    net.ipv4.tcp_rmem \
    net.ipv4.tcp_wmem \
    net.ipv4.tcp_limit_output_bytes \
    net.ipv4.tcp_slow_start_after_idle \
    net.ipv4.tcp_notsent_lowat \
    net.ipv4.tcp_fastopen \
    net.ipv4.tcp_ecn \
    net.ipv4.tcp_mtu_probing \
    net.core.netdev_max_backlog \
    net.core.somaxconn \
    net.ipv4.tcp_max_syn_backlog \
    net.ipv4.ip_local_port_range; do
    sysctl -n "$key" >/dev/null 2>&1 || die "当前内核缺少 sysctl 参数：$key"
  done

  is_positive_number "$TX_QUEUELEN" || die "TX_QUEUELEN 必须是正整数"
  is_positive_number "$NETDEV_BACKLOG" || die "NETDEV_BACKLOG 必须是正整数"
  is_positive_number "$SOMAXCONN" || die "SOMAXCONN 必须是正整数"
  is_positive_number "$TCP_MAX_SYN_BACKLOG" || die "TCP_MAX_SYN_BACKLOG 必须是正整数"
  is_positive_number "$BDP_HEADROOM_PCT" || die "BDP_HEADROOM_PCT 必须是正数"
  is_positive_number "$BDP_MIN_MB" || die "BDP_MIN_MB 必须是正数"
  is_positive_number "$FALLBACK_BUFFER_MB" || die "FALLBACK_BUFFER_MB 必须是正数"

  local numeric_name numeric_value
  for numeric_name in     NOTSENT_LOWAT TCP_LIMIT_OUTPUT TCP_FASTOPEN TCP_MTU_PROBING TCP_ECN     SPEEDTEST_DOWN_BYTES SPEEDTEST_UP_BYTES SPEEDTEST_MAX_TIME; do
    numeric_value="${!numeric_name}"
    [[ "$numeric_value" =~ ^[0-9]+$ ]] || die "$numeric_name 必须是非负整数"
  done
  [[ "$PORT_RANGE" =~ ^[0-9]+[[:space:]]+[0-9]+$ ]] || die "PORT_RANGE 格式应为 '起始端口 结束端口'"
  [[ "$AUTO_SPEEDTEST" == "0" || "$AUTO_SPEEDTEST" == "1" ]] || die "AUTO_SPEEDTEST 只能是 0 或 1"
  [[ "$AUTO_BENCHMARK" == "0" || "$AUTO_BENCHMARK" == "1" ]] || die "AUTO_BENCHMARK 只能是 0 或 1"
  [[ "$BENCHMARK_ROUNDS" =~ ^[1-9][0-9]*$ ]] || die "BENCHMARK_ROUNDS 必须是正整数"
  [[ "$BENCHMARK_WAIT_SECONDS" =~ ^[0-9]+$ ]] || die "BENCHMARK_WAIT_SECONDS 必须是非负整数"
  [[ "$BENCHMARK_ROUND_INTERVAL" =~ ^[0-9]+$ ]] || die "BENCHMARK_ROUND_INTERVAL 必须是非负整数"
  is_positive_number "$BENCHMARK_DOWN_BYTES" || die "BENCHMARK_DOWN_BYTES 必须大于 0"
  is_positive_number "$BENCHMARK_UP_BYTES" || die "BENCHMARK_UP_BYTES 必须大于 0"
  [[ "$TCP_FASTOPEN" -le 3 ]] || die "TCP_FASTOPEN 不能大于 3"
  [[ "$TCP_ECN" -le 2 ]] || die "TCP_ECN 不能大于 2"
  [[ "$TCP_MTU_PROBING" -le 2 ]] || die "TCP_MTU_PROBING 不能大于 2"
  is_positive_number "$SPEEDTEST_DOWN_BYTES" || die "SPEEDTEST_DOWN_BYTES 必须大于 0"
  is_positive_number "$SPEEDTEST_UP_BYTES" || die "SPEEDTEST_UP_BYTES 必须大于 0"
  is_positive_number "$SPEEDTEST_MAX_TIME" || die "SPEEDTEST_MAX_TIME 必须大于 0"

  if [[ "$TCP_BUFFER_MB" != "auto" ]]; then
    is_positive_number "$TCP_BUFFER_MB" || die "TCP_BUFFER_MB 必须是正整数或 auto"
  fi
  if [[ "$DOWN_MBPS" != "auto" ]]; then
    is_positive_number "$DOWN_MBPS" || die "DOWN_MBPS 必须是正数或 auto"
  fi
  if [[ "$UP_MBPS" != "auto" ]]; then
    is_positive_number "$UP_MBPS" || die "UP_MBPS 必须是正数或 auto"
  fi
  if [[ "$TARGET_RTT_MS" != "auto" ]]; then
    is_positive_number "$TARGET_RTT_MS" || die "TARGET_RTT_MS 必须是正数或 auto"
  fi
}

measure_download_mbps() {
  local speed byte_count="${1:-$SPEEDTEST_DOWN_BYTES}"
  command -v curl >/dev/null 2>&1 || return 1
  speed=$(curl -L --max-time "$SPEEDTEST_MAX_TIME" -sS -o /dev/null \
    -w '%{speed_download}' \
    "https://speed.cloudflare.com/__down?bytes=${byte_count}&cache=$(date +%s)" 2>/dev/null) || return 1
  awk -v bps="$speed" 'BEGIN {if (bps <= 0) exit 1; printf "%.2f\n", bps * 8 / 1000000}'
}

measure_upload_mbps() {
  local speed byte_count="${1:-$SPEEDTEST_UP_BYTES}"
  command -v curl >/dev/null 2>&1 || return 1
  speed=$(head -c "$byte_count" /dev/zero | \
    curl --max-time "$SPEEDTEST_MAX_TIME" -sS -o /dev/null \
      -X POST -H 'Content-Type: application/octet-stream' --data-binary @- \
      -w '%{speed_upload}' \
      "https://speed.cloudflare.com/__up?cache=$(date +%s)" 2>/dev/null) || return 1
  awk -v bps="$speed" 'BEGIN {if (bps <= 0) exit 1; printf "%.2f\n", bps * 8 / 1000000}'
}

measure_rtt_ms() {
  local output avg
  if [[ "$TARGET_RTT_MS" != "auto" ]]; then
    printf '%s\n' "$TARGET_RTT_MS"
    return 0
  fi
  command -v ping >/dev/null 2>&1 || return 1
  output=$(ping -c 3 -W 1 "$TARGET_HOST" 2>/dev/null) || return 1
  avg=$(printf '%s\n' "$output" | awk -F'=' '
    /rtt min\/avg\/max\/mdev/ {gsub(/ /, "", $2); split($2, a, "/"); print a[2]; exit}
  ')
  [[ -n "$avg" ]] || return 1
  printf '%s\n' "$avg"
}

calc_bdp_mb() {
  local mbps="$1" rtt_ms="$2" headroom="$3"
  awk -v mbps="$mbps" -v rtt="$rtt_ms" -v pct="$headroom" 'BEGIN {
    bdp = mbps * rtt / 8000;
    target = bdp * pct / 100;
    printf "%.0f\n", int(target + 0.999999);
  }'
}

prepare_tuning_plan() {
  local rtt down up rmem_target wmem_target manual_cap
  PLAN_RTT_MEASURED=0
  PLAN_DOWN_MEASURED=0
  PLAN_UP_MEASURED=0
  detect_host_profile
  preflight_features

  if [[ "$TCP_BUFFER_MB" != "auto" ]]; then
    manual_cap=$(ceil_int "$TCP_BUFFER_MB")
    (( manual_cap <= 128 )) || die "TCP_BUFFER_MB 不能超过 128 MB"
    RMEM_MB="$manual_cap"
    WMEM_MB="$manual_cap"
    TUNING_MODE="手动缓冲上限"
    TUNING_REASON="TCP_BUFFER_MB=$manual_cap"
    return 0
  fi

  if ! rtt=$(measure_rtt_ms); then
    RMEM_MB="$FALLBACK_BUFFER_MB"
    WMEM_MB="$FALLBACK_BUFFER_MB"
    TUNING_MODE="内存回退"
    TUNING_REASON="RTT 检测失败（目标 $TARGET_HOST）"
    return 0
  fi
  MEASURED_RTT_MS="$rtt"
  PLAN_RTT_MEASURED=1

  if [[ "$DOWN_MBPS" != "auto" ]]; then
    down="$DOWN_MBPS"
  elif [[ "$AUTO_SPEEDTEST" == "1" ]]; then
    down=$(measure_download_mbps || true)
    is_positive_number "$down" && PLAN_DOWN_MEASURED=1
  else
    down=""
  fi

  if [[ "$UP_MBPS" != "auto" ]]; then
    up="$UP_MBPS"
  elif [[ "$AUTO_SPEEDTEST" == "1" ]]; then
    up=$(measure_upload_mbps || true)
    is_positive_number "$up" && PLAN_UP_MEASURED=1
  else
    up=""
  fi

  is_positive_number "$down" && MEASURED_DOWN_MBPS="$down"
  is_positive_number "$up" && MEASURED_UP_MBPS="$up"
  if ! is_positive_number "$down" || ! is_positive_number "$up"; then
    RMEM_MB="$FALLBACK_BUFFER_MB"
    WMEM_MB="$FALLBACK_BUFFER_MB"
    TUNING_MODE="内存回退"
    TUNING_REASON="上下行带宽检测不完整"
    return 0
  fi
  rmem_target=$(calc_bdp_mb "$down" "$rtt" "$BDP_HEADROOM_PCT")
  wmem_target=$(calc_bdp_mb "$up" "$rtt" "$BDP_HEADROOM_PCT")
  RMEM_MB=$(clamp_int "$rmem_target" "$(ceil_int "$BDP_MIN_MB")" "$MEMORY_CAP_MB")
  WMEM_MB=$(clamp_int "$wmem_target" "$(ceil_int "$BDP_MIN_MB")" "$MEMORY_CAP_MB")
  TUNING_MODE="BDP 自动计算"
  TUNING_REASON="带宽 × RTT × ${BDP_HEADROOM_PCT}%"
}

print_tuning_plan() {
  printf '=== 机器配置 ===\n'
  printf '%-28s %s\n' 'CPU 核心数' "$CPU_CORES"
  printf '%-28s %s MB\n' '内存' "$MEM_TOTAL_MB"
  printf '%-28s %s MB\n' 'BDP 内存硬上限' "$MEMORY_CAP_MB"

  printf '\n=== 线路检测 ===\n'
  printf '%-28s %s\n' '模式' "$TUNING_MODE"
  printf '%-28s %s\n' '原因' "$TUNING_REASON"
  printf '%-28s %s\n' 'RTT 目标' "$TARGET_HOST"
  printf '%-28s %s\n' 'RTT' "${MEASURED_RTT_MS:-未使用/不可用} ms"
  printf '%-28s %s\n' '下行带宽' "${MEASURED_DOWN_MBPS:-未使用/不可用} Mbps"
  printf '%-28s %s\n' '上行带宽' "${MEASURED_UP_MBPS:-未使用/不可用} Mbps"

  printf '\n=== 推荐参数 ===\n'
  printf '%-28s %s / %s MB\n' 'TCP rmem/wmem 上限' "$RMEM_MB" "$WMEM_MB"
  printf '%-28s %s\n' '拥塞控制 / 队列' "$CC / $QDISC"
  printf '%-28s %s\n' 'txqueuelen' "$TX_QUEUELEN"
  printf '%-28s %s\n' 'netdev_max_backlog' "$NETDEV_BACKLOG"
  printf '%-28s %s\n' 'somaxconn' "$SOMAXCONN"
  printf '%-28s %s\n' 'tcp_max_syn_backlog' "$TCP_MAX_SYN_BACKLOG"
}

benchmark_value() {
  if is_positive_number "${1:-}"; then
    printf '%.2f' "$1"
  else
    printf 'N/A'
  fi
}

benchmark_change_pct() {
  local before="${1:-}" after="${2:-}"
  if ! is_positive_number "$before" || ! is_positive_number "$after"; then
    printf 'N/A'
    return
  fi
  awk -v before="$before" -v after="$after" 'BEGIN {
    printf "%+.2f%%", (after - before) * 100 / before
  }'
}

benchmark_median() {
  local -a values=()
  local value
  for value in "$@"; do
    is_positive_number "$value" && values+=("$value")
  done
  if ((${#values[@]} == 0)); then
    printf 'N/A'
    return
  fi
  printf '%s\n' "${values[@]}" | sort -n | awk '
    { sample[NR] = $1 }
    END {
      if (NR % 2 == 1) {
        printf "%.2f", sample[(NR + 1) / 2]
      } else {
        printf "%.2f", (sample[NR / 2] + sample[NR / 2 + 1]) / 2
      }
    }
  '
}

benchmark_verdict() {
  local bd="$1" ad="$2" bu="$3" au="$4"
  if ! is_positive_number "$bd" || ! is_positive_number "$ad" \
    || ! is_positive_number "$bu" || ! is_positive_number "$au"; then
    printf '本轮测速样本不足，无法判断吞吐变化。'
    return
  fi
  awk -v bd="$bd" -v ad="$ad" -v bu="$bu" -v au="$au" 'BEGIN {
    down = (ad - bd) * 100 / bd;
    up = (au - bu) * 100 / bu;
    if ((down >= 5 && up >= -2) || (up >= 5 && down >= -2)) {
      printf "吞吐有提升（下载 %+.1f%%，上传 %+.1f%%）。", down, up;
    } else if (down <= -5 || up <= -5) {
      printf "本轮吞吐下降（下载 %+.1f%%，上传 %+.1f%%）。", down, up;
    } else {
      printf "吞吐基本持平（下载 %+.1f%%，上传 %+.1f%%）。", down, up;
    }
  }'
}

capture_baseline_benchmark() {
  local round=0 down up rtt
  local -a samples_down=() samples_up=() samples_rtt=()
  BENCH_BASELINE_SOURCE="apply 前实测 ${BENCHMARK_ROUNDS} 轮"

  if [[ "$PLAN_RTT_MEASURED" == "1" && "$PLAN_DOWN_MEASURED" == "1" \
    && "$PLAN_UP_MEASURED" == "1" \
    && "$SPEEDTEST_DOWN_BYTES" == "$BENCHMARK_DOWN_BYTES" \
    && "$SPEEDTEST_UP_BYTES" == "$BENCHMARK_UP_BYTES" ]]; then
    samples_down+=("$MEASURED_DOWN_MBPS")
    samples_up+=("$MEASURED_UP_MBPS")
    samples_rtt+=("$MEASURED_RTT_MS")
    round=1
    BENCH_BASELINE_SOURCE="规划阶段 1 轮 + apply 前 $((BENCHMARK_ROUNDS - 1)) 轮"
  fi

  while ((round < BENCHMARK_ROUNDS)); do
    round=$((round + 1))
    log "应用前测速：第 ${round}/${BENCHMARK_ROUNDS} 轮"
    down=$(measure_download_mbps "$BENCHMARK_DOWN_BYTES" || true)
    up=$(measure_upload_mbps "$BENCHMARK_UP_BYTES" || true)
    rtt=$(measure_rtt_ms || true)
    samples_down+=("$down")
    samples_up+=("$up")
    samples_rtt+=("$rtt")
    if ((round < BENCHMARK_ROUNDS)); then
      sleep "$BENCHMARK_ROUND_INTERVAL"
    fi
  done

  BENCH_BEFORE_DOWN_SAMPLES=("${samples_down[@]}")
  BENCH_BEFORE_UP_SAMPLES=("${samples_up[@]}")
  BENCH_BEFORE_RTT_SAMPLES=("${samples_rtt[@]}")
  BENCH_BEFORE_DOWN_MBPS=$(benchmark_median "${BENCH_BEFORE_DOWN_SAMPLES[@]}")
  BENCH_BEFORE_UP_MBPS=$(benchmark_median "${BENCH_BEFORE_UP_SAMPLES[@]}")
  BENCH_BEFORE_RTT_MS=$(benchmark_median "${BENCH_BEFORE_RTT_SAMPLES[@]}")
  log "基线来源：$BENCH_BASELINE_SOURCE"
}

capture_after_benchmark() {
  local round down up rtt
  BENCH_AFTER_DOWN_SAMPLES=()
  BENCH_AFTER_UP_SAMPLES=()
  BENCH_AFTER_RTT_SAMPLES=()

  log "等待 ${BENCHMARK_WAIT_SECONDS}s 后执行应用后性能测速..."
  sleep "$BENCHMARK_WAIT_SECONDS"
  for ((round = 1; round <= BENCHMARK_ROUNDS; round++)); do
    log "应用后测速：第 ${round}/${BENCHMARK_ROUNDS} 轮"
    down=$(measure_download_mbps "$BENCHMARK_DOWN_BYTES" || true)
    up=$(measure_upload_mbps "$BENCHMARK_UP_BYTES" || true)
    rtt=$(measure_rtt_ms || true)
    BENCH_AFTER_DOWN_SAMPLES+=("$down")
    BENCH_AFTER_UP_SAMPLES+=("$up")
    BENCH_AFTER_RTT_SAMPLES+=("$rtt")
    if ((round < BENCHMARK_ROUNDS)); then
      sleep "$BENCHMARK_ROUND_INTERVAL"
    fi
  done

  BENCH_AFTER_DOWN_MBPS=$(benchmark_median "${BENCH_AFTER_DOWN_SAMPLES[@]}")
  BENCH_AFTER_UP_MBPS=$(benchmark_median "${BENCH_AFTER_UP_SAMPLES[@]}")
  BENCH_AFTER_RTT_MS=$(benchmark_median "${BENCH_AFTER_RTT_SAMPLES[@]}")
}

print_benchmark_comparison() {
  local down_change up_change rtt_change verdict
  down_change=$(benchmark_change_pct "$BENCH_BEFORE_DOWN_MBPS" "$BENCH_AFTER_DOWN_MBPS")
  up_change=$(benchmark_change_pct "$BENCH_BEFORE_UP_MBPS" "$BENCH_AFTER_UP_MBPS")
  rtt_change=$(benchmark_change_pct "$BENCH_BEFORE_RTT_MS" "$BENCH_AFTER_RTT_MS")
  verdict=$(benchmark_verdict "$BENCH_BEFORE_DOWN_MBPS" "$BENCH_AFTER_DOWN_MBPS" \
    "$BENCH_BEFORE_UP_MBPS" "$BENCH_AFTER_UP_MBPS")

  printf '\n=== 性能对比（%s 轮中位数） ===\n' "$BENCHMARK_ROUNDS"
  printf '%-18s %14s %14s %12s\n' '指标' '应用前' '应用后' '变化'
  printf '%-18s %14s %14s %12s\n' '下载吞吐(Mbps)' \
    "$(benchmark_value "$BENCH_BEFORE_DOWN_MBPS")" \
    "$(benchmark_value "$BENCH_AFTER_DOWN_MBPS")" "$down_change"
  printf '%-18s %14s %14s %12s\n' '上传吞吐(Mbps)' \
    "$(benchmark_value "$BENCH_BEFORE_UP_MBPS")" \
    "$(benchmark_value "$BENCH_AFTER_UP_MBPS")" "$up_change"
  printf '%-18s %14s %14s %12s\n' "RTT(${TARGET_HOST})" \
    "$(benchmark_value "$BENCH_BEFORE_RTT_MS")" \
    "$(benchmark_value "$BENCH_AFTER_RTT_MS")" "$rtt_change"
  printf '结论：%s\n' "$verdict"
  printf '说明：已对多轮结果取中位数，但仍建议结合实际代理流量观察。\n'
}

write_benchmark_report() {
  local report_file="$1"
  local down_change up_change rtt_change verdict timestamp rounds_table row
  timestamp=$(date '+%Y-%m-%d %H:%M:%S %Z')
  rounds_table=""
  for ((row = 0; row < BENCHMARK_ROUNDS; row++)); do
    rounds_table+="| $((row + 1)) | $(benchmark_value "${BENCH_BEFORE_DOWN_SAMPLES[row]:-}") | $(benchmark_value "${BENCH_AFTER_DOWN_SAMPLES[row]:-}") | $(benchmark_value "${BENCH_BEFORE_UP_SAMPLES[row]:-}") | $(benchmark_value "${BENCH_AFTER_UP_SAMPLES[row]:-}") | $(benchmark_value "${BENCH_BEFORE_RTT_SAMPLES[row]:-}") | $(benchmark_value "${BENCH_AFTER_RTT_SAMPLES[row]:-}") |"$'\n'
  done
  down_change=$(benchmark_change_pct "$BENCH_BEFORE_DOWN_MBPS" "$BENCH_AFTER_DOWN_MBPS")
  up_change=$(benchmark_change_pct "$BENCH_BEFORE_UP_MBPS" "$BENCH_AFTER_UP_MBPS")
  rtt_change=$(benchmark_change_pct "$BENCH_BEFORE_RTT_MS" "$BENCH_AFTER_RTT_MS")
  verdict=$(benchmark_verdict "$BENCH_BEFORE_DOWN_MBPS" "$BENCH_AFTER_DOWN_MBPS" \
    "$BENCH_BEFORE_UP_MBPS" "$BENCH_AFTER_UP_MBPS")

  cat > "$report_file" <<EOF
# BBR 网络调优性能对比报告

- 时间：$timestamp
- 主机：$(hostname 2>/dev/null || printf 'unknown')
- 内核：$(uname -r 2>/dev/null || printf 'unknown')
- CPU：$CPU_CORES 核
- 内存：$MEM_TOTAL_MB MB
- RTT 目标：$TARGET_HOST
- 测速轮次：$BENCHMARK_ROUNDS 轮
- 测速数据量：每轮下载 ${BENCHMARK_DOWN_BYTES} bytes / 上传 ${BENCHMARK_UP_BYTES} bytes
- 调优模式：$TUNING_MODE
- 调优原因：$TUNING_REASON
- 基线来源：$BENCH_BASELINE_SOURCE
- 拥塞控制 / 队列：$CC / $QDISC
- TCP rmem/wmem 上限：$RMEM_MB MB / $WMEM_MB MB
- txqueuelen：$TX_QUEUELEN
- netdev_max_backlog：$NETDEV_BACKLOG
- somaxconn：$SOMAXCONN
- tcp_max_syn_backlog：$TCP_MAX_SYN_BACKLOG

## 中位数结果

| 指标 | 应用前 | 应用后 | 变化 |
| --- | ---: | ---: | ---: |
| 下载吞吐 | $(benchmark_value "$BENCH_BEFORE_DOWN_MBPS") Mbps | $(benchmark_value "$BENCH_AFTER_DOWN_MBPS") Mbps | $down_change |
| 上传吞吐 | $(benchmark_value "$BENCH_BEFORE_UP_MBPS") Mbps | $(benchmark_value "$BENCH_AFTER_UP_MBPS") Mbps | $up_change |
| RTT | $(benchmark_value "$BENCH_BEFORE_RTT_MS") ms | $(benchmark_value "$BENCH_AFTER_RTT_MS") ms | $rtt_change |

## 每轮明细

| 轮次 | 前下载 | 后下载 | 前上传 | 后上传 | 前 RTT | 后 RTT |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
${rounds_table}
## 结论

$verdict

> 本报告使用 ${BENCHMARK_ROUNDS} 轮 Cloudflare 短时测速并取中位数，仍会受到节点、缓存、机器负载和线路波动影响。
EOF
  chmod 0600 "$report_file"
}


backup_sysctl_values() {
  local backup_dir="$1"
  local key value
  : > "$backup_dir/before-sysctl.tsv"

  for key in \
    net.core.default_qdisc \
    net.ipv4.tcp_congestion_control \
    net.core.rmem_max \
    net.core.wmem_max \
    net.ipv4.tcp_rmem \
    net.ipv4.tcp_wmem \
    net.ipv4.tcp_limit_output_bytes \
    net.ipv4.tcp_slow_start_after_idle \
    net.ipv4.tcp_notsent_lowat \
    net.ipv4.tcp_fastopen \
    net.ipv4.tcp_ecn \
    net.ipv4.tcp_mtu_probing \
    net.core.netdev_max_backlog \
    net.core.somaxconn \
    net.ipv4.tcp_max_syn_backlog \
    net.ipv4.ip_local_port_range; do
    value=$(sysctl -n "$key" 2>/dev/null | tr '\n' ' ' | tr -s '[:space:]' ' ' || true)
    printf '%s\t%s\n' "$key" "${value% }" >> "$backup_dir/before-sysctl.tsv"
  done
}

backup_interface_state() {
  local backup_dir="$1"
  local iface qdisc qlen
  : > "$backup_dir/before-links.tsv"

  while IFS= read -r iface; do
    [[ -n "$iface" ]] || continue
    qdisc=$(tc qdisc show dev "$iface" 2>/dev/null | awk '/^qdisc/ {print $2; exit}')
    qlen=$(cat "/sys/class/net/$iface/tx_queue_len" 2>/dev/null || printf '1000')
    printf '%s\t%s\t%s\n' "$iface" "${qdisc:-pfifo_fast}" "$qlen" >> "$backup_dir/before-links.tsv"
  done < <(get_default_interfaces)
}

write_rollback_script() {
  local backup_dir="$1"

  cat > "$backup_dir/rollback.sh" <<'ROLLBACK'
#!/usr/bin/env bash
set -euo pipefail

CONFIG_FILE="__CONFIG_FILE__"
SERVICE_FILE="__SERVICE_FILE__"
HELPER_FILE="__HELPER_FILE__"
backup_dir=$(cd -- "$(dirname -- "$0")" && pwd)

systemctl disable --now bbrv3-network-tune.service >/dev/null 2>&1 || true
rm -f "$CONFIG_FILE" "$SERVICE_FILE" "$HELPER_FILE"

if [[ -f "$backup_dir/original-config" ]]; then
  install -m 0644 "$backup_dir/original-config" "$CONFIG_FILE"
fi

systemctl daemon-reload >/dev/null 2>&1 || true
sysctl --system >/dev/null 2>&1 || true

if [[ -f "$backup_dir/before-sysctl.tsv" ]]; then
  while IFS=$'\t' read -r key value; do
    [[ -n "$key" ]] || continue
    sysctl -w "$key=$value" >/dev/null 2>&1 || true
  done < "$backup_dir/before-sysctl.tsv"
fi

if [[ -f "$backup_dir/before-links.tsv" ]]; then
  while IFS=$'\t' read -r iface qdisc qlen; do
    [[ -n "$iface" ]] || continue
    if [[ -n "$qdisc" && "$qdisc" != "noqueue" ]]; then
      tc qdisc replace dev "$iface" root "$qdisc" >/dev/null 2>&1 || true
    fi
    [[ -n "$qlen" ]] && ip link set dev "$iface" txqueuelen "$qlen" >/dev/null 2>&1 || true
  done < "$backup_dir/before-links.tsv"
fi

echo "回滚完成：$backup_dir"
ROLLBACK
  sed -i "s|__CONFIG_FILE__|$CONFIG_FILE|g; s|__SERVICE_FILE__|$SERVICE_FILE|g; s|__HELPER_FILE__|$HELPER_FILE|g" "$backup_dir/rollback.sh"

  chmod 0700 "$backup_dir/rollback.sh"
}

write_helper() {
  local tmp
  tmp=$(mktemp)
  cat > "$tmp" <<'HELPER'
#!/usr/bin/env bash
set -euo pipefail

# Managed by bbrv3-network-tune.sh
modprobe sch___QDISC__ 2>/dev/null || true

for ((i = 0; i < 30; i++)); do
  ip route show default 2>/dev/null | grep -q '^default' && break
  sleep 1
done

while IFS= read -r iface; do
  [[ -n "$iface" ]] || continue
  tc qdisc replace dev "$iface" root __QDISC__ 2>/dev/null || true
  ip link set dev "$iface" txqueuelen __TX_QUEUELEN__ 2>/dev/null || true
done < <({
  ip -o route show default 2>/dev/null || true
  ip -o -6 route show default 2>/dev/null || true
} | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") print $(i + 1)}' | sort -u)
HELPER
  sed -i "s/__QDISC__/$QDISC/g; s/__TX_QUEUELEN__/$TX_QUEUELEN/g" "$tmp"
  install -m 0755 "$tmp" "$HELPER_FILE"
  rm -f "$tmp"
}

write_service() {
  local tmp
  tmp=$(mktemp)
  cat > "$tmp" <<'SERVICE'
[Unit]
Description=Apply adaptive BBR/fq qdisc and txqueuelen
After=network-online.target
Wants=network-online.target
# Managed by bbrv3-network-tune.sh

[Service]
Type=oneshot
ExecStart=__HELPER_FILE__
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
SERVICE
  sed -i "s|__HELPER_FILE__|$HELPER_FILE|g" "$tmp"
  install -m 0644 "$tmp" "$SERVICE_FILE"
  rm -f "$tmp"
}

write_sysctl_config() {
  local rmem_mb="$1" wmem_mb="$2"
  local rmem_bytes=$((rmem_mb * 1024 * 1024))
  local wmem_bytes=$((wmem_mb * 1024 * 1024))
  local tmp
  tmp=$(mktemp)

  cat > "$tmp" <<EOF
# Adaptive BBR/fq tuning generated by bbrv3-network-tune.sh
# Mode: $TUNING_MODE ($TUNING_REASON)
# Machine: CPU=${CPU_CORES}, RAM=${MEM_TOTAL_MB}MB
# Path: RTT=${MEASURED_RTT_MS:-n/a}ms, down=${MEASURED_DOWN_MBPS:-n/a}Mbps, up=${MEASURED_UP_MBPS:-n/a}Mbps
# Rollback: bash $BACKUP_ROOT/<timestamp>-pid/rollback.sh

net.core.default_qdisc = $QDISC
net.ipv4.tcp_congestion_control = $CC

net.core.rmem_max = $rmem_bytes
net.core.wmem_max = $wmem_bytes
net.ipv4.tcp_rmem = 4096 131072 $rmem_bytes
net.ipv4.tcp_wmem = 4096 65536 $wmem_bytes
net.ipv4.tcp_limit_output_bytes = $TCP_LIMIT_OUTPUT

net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_notsent_lowat = $NOTSENT_LOWAT
net.ipv4.tcp_fastopen = $TCP_FASTOPEN
net.ipv4.tcp_mtu_probing = $TCP_MTU_PROBING
net.ipv4.tcp_ecn = $TCP_ECN

net.core.netdev_max_backlog = $NETDEV_BACKLOG
net.core.somaxconn = $SOMAXCONN
net.ipv4.tcp_max_syn_backlog = $TCP_MAX_SYN_BACKLOG
net.ipv4.ip_local_port_range = $PORT_RANGE
EOF

  install -m 0644 "$tmp" "$CONFIG_FILE"
  rm -f "$tmp"
}

apply_tuning() {
  local backup_dir iface benchmark_report

  require_root apply
  require_linux
  prepare_tuning_plan
  print_tuning_plan

  install -d -m 0700 "$BACKUP_ROOT"
  backup_dir="$BACKUP_ROOT/$(date +%Y%m%d-%H%M%S)-$$"
  install -d -m 0700 "$backup_dir"

  if [[ -f "$CONFIG_FILE" ]]; then
    cp -a "$CONFIG_FILE" "$backup_dir/original-config"
  else
    touch "$backup_dir/original-config.absent"
  fi

  backup_sysctl_values "$backup_dir"
  backup_interface_state "$backup_dir"
  write_rollback_script "$backup_dir"

  log ""
  log "备份目录：$backup_dir"

  if [[ "$AUTO_BENCHMARK" == "1" ]]; then
    capture_baseline_benchmark
  fi

  write_sysctl_config "$RMEM_MB" "$WMEM_MB"
  write_helper
  write_service

  sysctl -p "$CONFIG_FILE" >/dev/null
  systemctl daemon-reload
  systemctl enable --now bbrv3-network-tune.service >/dev/null

  while IFS= read -r iface; do
    [[ -n "$iface" ]] || continue
    tc qdisc replace dev "$iface" root "$QDISC" 2>/dev/null || log "警告：$iface 设置 $QDISC 失败"
    ip link set dev "$iface" txqueuelen "$TX_QUEUELEN" 2>/dev/null || log "警告：$iface 设置 txqueuelen 失败"
  done < <(get_default_interfaces)

  log "调优已应用并持久化。"
  log "回滚命令：bash $backup_dir/rollback.sh"

  if [[ "$AUTO_BENCHMARK" == "1" ]]; then
    capture_after_benchmark
    benchmark_report="$backup_dir/benchmark.md"
    write_benchmark_report "$benchmark_report"
    print_benchmark_comparison
    log "性能报告：$benchmark_report"
  else
    log "已跳过前后性能对比（AUTO_BENCHMARK=0）。"
  fi

  printf '\n'
  status_tuning
}

plan_tuning() {
  require_root plan
  require_linux
  prepare_tuning_plan
  print_tuning_plan
  printf '\n未修改系统配置。\n'
}

status_tuning() {
  require_linux
  local iface

  printf '=== 当前调优状态 ===\n'
  printf '%-42s %s\n' '拥塞控制' "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo NA)"
  printf '%-42s %s\n' '默认队列' "$(sysctl -n net.core.default_qdisc 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'rmem_max' "$(sysctl -n net.core.rmem_max 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'wmem_max' "$(sysctl -n net.core.wmem_max 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'tcp_rmem' "$(sysctl -n net.ipv4.tcp_rmem 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'tcp_wmem' "$(sysctl -n net.ipv4.tcp_wmem 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'tcp_slow_start_after_idle' "$(sysctl -n net.ipv4.tcp_slow_start_after_idle 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'tcp_notsent_lowat' "$(sysctl -n net.ipv4.tcp_notsent_lowat 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'tcp_fastopen' "$(sysctl -n net.ipv4.tcp_fastopen 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'tcp_mtu_probing' "$(sysctl -n net.ipv4.tcp_mtu_probing 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'netdev_max_backlog' "$(sysctl -n net.core.netdev_max_backlog 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'somaxconn' "$(sysctl -n net.core.somaxconn 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'tcp_max_syn_backlog' "$(sysctl -n net.ipv4.tcp_max_syn_backlog 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'ip_local_port_range' "$(sysctl -n net.ipv4.ip_local_port_range 2>/dev/null || echo NA)"
  printf '%-42s %s\n' 'systemd 服务' "$(systemctl is-enabled bbrv3-network-tune.service 2>/dev/null || echo not-installed) / $(systemctl is-active bbrv3-network-tune.service 2>/dev/null || echo inactive)"

  while IFS= read -r iface; do
    [[ -n "$iface" ]] || continue
    printf '\n=== %s ===\n' "$iface"
    tc qdisc show dev "$iface" 2>/dev/null | head -1 || true
    printf 'txqueuelen: %s\n' "$(cat "/sys/class/net/$iface/tx_queue_len" 2>/dev/null || echo NA)"
  done < <(get_default_interfaces)
}

rollback_tuning() {
  require_root rollback
  require_linux

  local backup_dir="${1:-}"
  if [[ -z "$backup_dir" ]]; then
    backup_dir=$(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20*' 2>/dev/null | sort | tail -1)
  fi
  [[ -n "$backup_dir" && -d "$backup_dir" ]] || die "找不到回滚备份目录"
  [[ -x "$backup_dir/rollback.sh" ]] || die "备份目录中没有 rollback.sh：$backup_dir"

  bash "$backup_dir/rollback.sh"
  printf '\n'
  status_tuning
}

action="${1:-apply}"
case "$action" in
  plan) plan_tuning ;;
  apply) apply_tuning ;;
  status) status_tuning ;;
  rollback) rollback_tuning "${2:-}" ;;
  -h|--help|help) usage ;;
  *) usage; exit 1 ;;
esac
