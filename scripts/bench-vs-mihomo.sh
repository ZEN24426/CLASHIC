#!/usr/bin/env bash
# CLASHIC mutsumi vs mihomo Linux 同机公平对拍（工单 C-63）。
#
# 用法：
#   scripts/bench-vs-mihomo.sh [--mutsumi-bin <path>] [--mihomo-bin <path>] [--skip-fetch]
#
# 环境变量：
#   MUTSUMI_CORE_BIN   mutsumi/clashic-core 可执行文件（默认探测 core/target/release/bin/main）
#   MIHOMO_BIN         mihomo 可执行文件；未提供时探测 PATH；再缺失时经代理单次尝试拉取最新 release
#   BENCH_PROXY        拉取 mihomo 使用的代理（默认 http://127.0.0.1:7890）
#   BENCH_MIXED_PORT   被测 mixed-port（默认 27896）
#   BENCH_CTRL_PORT    被测 external-controller 端口（默认 29098）
#   BENCH_TARGET_PORT  回环 HTTP 靶机端口（默认 27899）
#   BENCH_PAYLOAD_MB   吞吐靶标大小 MiB（默认 32）
#   BENCH_SAMPLES      冷启动/优雅退出重复次数（默认 3）
#   RULE_COUNT         规则条数（默认 10000：DOMAIN-SUFFIX/2 + IP-CIDR,no-resolve/2 + MATCH,DIRECT；0 表示仅 MATCH）
#   BENCH_CONNECT_REF  设为 1 时附加 CONNECT 32MiB 隧道吞吐参考（不改明文 HTTP 主表，默认 0）
#   BENCH_FETCH_DIR    临时下载/解压目录（默认 mktemp）
set -euo pipefail
ulimit -Sc 0 2>/dev/null || true
if [ -n "${CLASHIC_ENV_SCRIPT:-}" ] && [ -f "$CLASHIC_ENV_SCRIPT" ]; then
    # shellcheck source=/dev/null
    source "$CLASHIC_ENV_SCRIPT"
fi

MUTSUMI_BIN="${MUTSUMI_CORE_BIN:-}"
MIHOMO_BIN="${MIHOMO_BIN:-}"
SKIP_FETCH=0
while [ $# -gt 0 ]; do
    case "$1" in
        --mutsumi-bin) shift; [ $# -gt 0 ] || { echo "ERROR: --mutsumi-bin 需要路径" >&2; exit 2; }; MUTSUMI_BIN="$1" ;;
        --mihomo-bin) shift; [ $# -gt 0 ] || { echo "ERROR: --mihomo-bin 需要路径" >&2; exit 2; }; MIHOMO_BIN="$1" ;;
        --skip-fetch) SKIP_FETCH=1 ;;
        --connect-ref) CONNECT_REF=1 ;;
        -h|--help) awk 'NR==1{next} /^#/{sub(/^# ?/,""); print; next} {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
        *) echo "ERROR: 未知参数: $1" >&2; exit 2 ;;
    esac
    shift
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MIXED_PORT="${BENCH_MIXED_PORT:-27896}"
CTRL_PORT="${BENCH_CTRL_PORT:-29098}"
TARGET_PORT="${BENCH_TARGET_PORT:-27899}"
PAYLOAD_MB="${BENCH_PAYLOAD_MB:-32}"
SAMPLES="${BENCH_SAMPLES:-3}"
RULE_COUNT="${RULE_COUNT:-10000}"
CONNECT_REF="${CONNECT_REF:-${BENCH_CONNECT_REF:-0}}"
PROXY="${BENCH_PROXY:-http://127.0.0.1:7890}"

case "$RULE_COUNT" in
    ''|*[!0-9]*) echo "ERROR: RULE_COUNT 必须是非负整数: ${RULE_COUNT}" >&2; exit 2 ;;
esac

if [ -z "$MUTSUMI_BIN" ]; then
    for c in "$REPO_ROOT/core/target/release/bin/main" "$REPO_ROOT/core/target/release/clashic-core"; do
        if [ -x "$c" ]; then MUTSUMI_BIN="$c"; break; fi
    done
fi
if [ -z "$MIHOMO_BIN" ] && command -v mihomo >/dev/null 2>&1; then
    MIHOMO_BIN="$(command -v mihomo)"
fi

if [ -z "${BENCH_FETCH_DIR:-}" ]; then
    FETCH_DIR="$(mktemp -d "${TMPDIR:-/tmp}/bench-vs-mihomo.XXXXXX")"
else
    mkdir -p "$BENCH_FETCH_DIR"
    FETCH_DIR="$BENCH_FETCH_DIR"
fi
PAYLOAD_DIR="$FETCH_DIR/payload"
mkdir -p "$PAYLOAD_DIR"
RULES_INC="$FETCH_DIR/rules.inc"
: >"$RULES_INC"
if [ "$RULE_COUNT" -eq 0 ]; then
    echo "  - MATCH,DIRECT" >>"$RULES_INC"
else
    domain_count=$(( RULE_COUNT / 2 ))
    ip_count=$(( RULE_COUNT - domain_count ))
    for ((i=0; i<domain_count; i++)); do
        printf '  - DOMAIN-SUFFIX,bench%05d.example.test,DIRECT\n' "$i" >>"$RULES_INC"
    done
    for ((i=0; i<ip_count; i++)); do
        printf '  - IP-CIDR,10.%d.%d.0/24,DIRECT,no-resolve\n' "$((i / 256))" "$((i % 256))" >>"$RULES_INC"
    done
    echo "  - MATCH,DIRECT" >>"$RULES_INC"
fi

if [ -z "$MIHOMO_BIN" ] && [ "$SKIP_FETCH" -eq 0 ]; then
    echo "mihomo 未在 PATH 中找到，经 ${PROXY} 单次尝试拉取 GitHub 最新 mihomo-linux-amd64 release ..." >&2
    api_json="$FETCH_DIR/mihomo-release.json"
    if curl --max-time 30 -fsSL -x "$PROXY" -o "$api_json" \
        "https://api.github.com/repos/MetaCubeX/mihomo/releases/latest" 2>"$FETCH_DIR/fetch.err"; then
        asset_url="$(python3 - "$api_json" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding='utf-8') as f:
        d = json.load(f)
    assets = d.get('assets', [])
    for prefix in ('mihomo-linux-amd64-v3-v', 'mihomo-linux-amd64-v3-', 'mihomo-linux-amd64-v'):
        for a in assets:
            n = a.get('name', '')
            if prefix == 'mihomo-linux-amd64-v3-' and '-go' in n:
                continue
            if n.startswith(prefix) and n.endswith('.gz'):
                print(a.get('browser_download_url', ''))
                raise SystemExit
except Exception:
    pass
PY
)"
        if [ -n "$asset_url" ]; then
            echo "下载 ${asset_url}" >&2
            if curl --max-time 30 -fsSL -x "$PROXY" -o "$FETCH_DIR/mihomo.gz" "$asset_url" 2>>"$FETCH_DIR/fetch.err"; then
                if gzip -dc "$FETCH_DIR/mihomo.gz" > "$FETCH_DIR/mihomo" 2>>"$FETCH_DIR/fetch.err"; then
                    chmod 755 "$FETCH_DIR/mihomo"
                    if [ -x "$FETCH_DIR/mihomo" ]; then
                        MIHOMO_BIN="$FETCH_DIR/mihomo"
                    fi
                fi
            fi
        fi
    fi
    if [ -z "$MIHOMO_BIN" ]; then
        echo "mihomo 拉取/解压失败（不重试），将仅对 mutsumi 完成实测。原因：" >&2
        sed -n '1,5p' "$FETCH_DIR/fetch.err" >&2 2>/dev/null || true
    fi
fi

echo "mutsumi 二进制: ${MUTSUMI_BIN:-<缺失>}"
echo "mihomo 二进制:  ${MIHOMO_BIN:-<缺失/未获取>}"
echo "端口: mixed=${MIXED_PORT} controller=${CTRL_PORT} target=${TARGET_PORT}"
echo "规则数: RULE_COUNT=${RULE_COUNT}（另含 MATCH,DIRECT，共 $((RULE_COUNT + 1)) 条）"

PIDS=()
cleanup() {
    for p in "${PIDS[@]:-}"; do
        if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
            kill -TERM "$p" 2>/dev/null || true
        fi
    done
    sleep 0.1
    for p in "${PIDS[@]:-}"; do
        if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
            kill -KILL "$p" 2>/dev/null || true
        fi
    done
    if [ -z "${BENCH_FETCH_DIR:-}" ]; then
        rm -rf "$FETCH_DIR"
    fi
}
trap cleanup EXIT

port_in_use() {
    ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$1\$"
}
for p in "$MIXED_PORT" "$CTRL_PORT" "$TARGET_PORT"; do
    if port_in_use "$p"; then
        echo "ERROR: 测试端口 ${p} 已被占用" >&2
        exit 1
    fi
done

# 32 MiB 回环靶机
dd if=/dev/zero of="$PAYLOAD_DIR/payload.bin" bs=1M count="$PAYLOAD_MB" status=none
python3 -m http.server "$TARGET_PORT" --bind 127.0.0.1 --directory "$PAYLOAD_DIR" >/dev/null 2>&1 &
TARGET_PID=$!
PIDS+=("$TARGET_PID")
for _ in $(seq 1 100); do
    port_in_use "$TARGET_PORT" && break
    sleep 0.02
done

write_config() {
    local path="$1"
    cat >"$path" <<EOF
mixed-port: ${MIXED_PORT}
allow-lan: false
bind-address: 127.0.0.1
mode: rule
log-level: warning
external-controller: 127.0.0.1:${CTRL_PORT}
secret: ""
proxies: []
proxy-groups: []
rules:
EOF
    cat "$RULES_INC" >>"$path"
}

start_engine() {
    local kind="$1" cfg="$2" log="$3" home="$4"
    if [ "$kind" = "mutsumi" ]; then
        (cd "$home" && exec "$MUTSUMI_BIN" --standalone "$cfg") >"$log" 2>&1 &
    else
        (cd "$home" && exec "$MIHOMO_BIN" -d "$home" -f "$cfg") >"$log" 2>&1 &
    fi
    ENGINE_PID=$!
    PIDS+=("$ENGINE_PID")
}

wait_ready() {
    local deadline_ns="$1" code
    while [ "$(date +%s%N)" -lt "$deadline_ns" ]; do
        if [ ! -d "/proc/$ENGINE_PID" ]; then return 1; fi
        code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 1 "http://127.0.0.1:${CTRL_PORT}/version" 2>/dev/null || true)"
        if [ "$code" = "200" ]; then return 0; fi
        sleep 0.005
    done
    return 1
}

wait_mixed_ready() {
    local deadline_ns="$1"
    python3 - "$MIXED_PORT" "$deadline_ns" <<'PY'
import socket, sys, time
port = int(sys.argv[1])
deadline = int(sys.argv[2]) / 1e9
while time.time() < deadline:
    s = socket.socket()
    s.settimeout(0.05)
    try:
        s.connect(("127.0.0.1", port))
        s.close()
        sys.exit(0)
    except Exception:
        s.close()
        time.sleep(0.005)
sys.exit(1)
PY
}

stop_engine() {
    # 结果写 STOP_RC / STOP_MS
    local t0 t1 state exited=0 i
    STOP_RC=0; STOP_MS=0
    t0="$(date +%s%N)"
    kill -TERM "$ENGINE_PID" 2>/dev/null || true
    for i in $(seq 1 1500); do
        if [ ! -r "/proc/$ENGINE_PID/stat" ]; then exited=1; break; fi
        state="$(awk '{print $3}' "/proc/$ENGINE_PID/stat" 2>/dev/null || echo "")"
        if [ "$state" = "Z" ]; then exited=1; break; fi
        sleep 0.002
    done
    if [ "$exited" -ne 1 ]; then kill -KILL "$ENGINE_PID" 2>/dev/null || true; fi
    set +e
    wait "$ENGINE_PID" 2>/dev/null
    STOP_RC=$?
    set -e
    t1="$(date +%s%N)"
    STOP_MS=$(( (t1 - t0) / 1000000 ))
    ENGINE_PID=""
    local waited=0
    while port_in_use "$MIXED_PORT" || port_in_use "$CTRL_PORT"; do
        [ "$waited" -ge 2000 ] && break
        sleep 0.02
        waited=$((waited + 20))
    done
}

median() {
    python3 - "$@" <<'PY'
import sys
vals = sorted(float(x) for x in sys.argv[1:])
n = len(vals)
if n == 0:
    print('N/A')
elif n % 2:
    print(f"{vals[n//2]:.3f}")
else:
    print(f"{(vals[n//2-1]+vals[n//2])/2:.3f}")
PY
}

bench_one() {
    local kind="$1" bin="$2"
    local label="$kind"
    RESULT_LABEL="$label"
    RESULT_COLD_START_MED="N/A"
    RESULT_READY_SAMPLES=""
    RESULT_IDLE_RSS_KB=0
    RESULT_IDLE_HWM_KB=0
    RESULT_IDLE_THREADS=0
    RESULT_CPU_TICKS=0
    RESULT_CPU_MS="N/A"
    RESULT_EXIT_MED="N/A"
    RESULT_EXIT_RC="N/A"
    RESULT_EXIT_SAMPLES=""
    RESULT_WX_CNT=0
    RESULT_CTRL_AVG_MS="N/A"
    RESULT_CTRL_COUNT=0
    RESULT_TP_MIB_S="N/A"
    RESULT_TP_SEC="N/A"
    RESULT_TP_RSS_KB=0
    RESULT_TP_HWM_KB=0
    RESULT_TP_SETTLE_RSS_KB=0
    RESULT_TP_SETTLE_HWM_KB=0
    RESULT_CONNECT_TP_MIB_S="N/A"
    RESULT_CONNECT_TP_SEC="N/A"
    RESULT_CONNECT_NOTE=""
    RESULT_NOTE=""
    if [ -z "$bin" ] || [ ! -x "$bin" ]; then
        RESULT_NOTE="binary missing"
        return 0
    fi
    local work="$FETCH_DIR/run-$kind"
    mkdir -p "$work/home"
    local cfg="$work/config.yaml"
    write_config "$cfg"

    local starts=() exits=() s idx
    for idx in $(seq 1 "$SAMPLES"); do
        local log="$work/start-${idx}.log"
        local t0 t1 state rc
        t0="$(date +%s%N)"
        start_engine "$kind" "$cfg" "$log" "$work/home"
        if ! wait_ready "$((t0 + 5000 * 1000000))"; then
            RESULT_NOTE="cold start timeout (log: $log)"
            kill -KILL "$ENGINE_PID" 2>/dev/null || true
            wait "$ENGINE_PID" 2>/dev/null || true
            ENGINE_PID=""
            return 0
        fi
        t1="$(date +%s%N)"
        starts+=("$(( (t1 - t0) / 1000000 ))")
        if ! wait_mixed_ready "$((t0 + 5000 * 1000000))"; then
            RESULT_NOTE="${RESULT_NOTE:+${RESULT_NOTE}; }mixed-port not ready (log: $log)"
            kill -KILL "$ENGINE_PID" 2>/dev/null || true
            wait "$ENGINE_PID" 2>/dev/null || true
            ENGINE_PID=""
            return 0
        fi

        if [ "$idx" -eq "$SAMPLES" ]; then
            # 空载稳态：启动后 5s 读 VmRSS/VmHWM/Threads 与 CPU ticks 增量
            local u0 s0 u1 s1 hz cpu_delta
            read -r u0 s0 < <(awk '{print $14, $15}' "/proc/$ENGINE_PID/stat")
            sleep 5
            read -r u1 s1 < <(awk '{print $14, $15}' "/proc/$ENGINE_PID/stat")
            RESULT_IDLE_RSS_KB="$(awk '/^VmRSS:/{print $2}' "/proc/$ENGINE_PID/status" 2>/dev/null || echo 0)"
            RESULT_IDLE_HWM_KB="$(awk '/^VmHWM:/{print $2}' "/proc/$ENGINE_PID/status" 2>/dev/null || echo 0)"
            RESULT_IDLE_THREADS="$(awk '/^Threads:/{print $2}' "/proc/$ENGINE_PID/status" 2>/dev/null || echo 0)"
            cpu_delta=$(( (u1 + s1) - (u0 + s0) ))
            RESULT_CPU_TICKS="$cpu_delta"
            hz="$(getconf CLK_TCK)"
            RESULT_CPU_MS="$(awk -v d="$cpu_delta" -v h="$hz" 'BEGIN{printf "%.1f", d*1000/h}')"
            RESULT_WX_CNT="$(awk 'NR>1 && $2 ~ /rwxp/ {c++} END{print c+0}' "/proc/$ENGINE_PID/maps" 2>/dev/null || echo 0)"

            # 控制面：100 次 GET /version 平均耗时
            local cpfile="$work/ctrl.txt"
            : >"$cpfile"
            local c
            for c in $(seq 1 100); do
                curl -s -o /dev/null -w '%{time_total}\n' --max-time 2 \
                    "http://127.0.0.1:${CTRL_PORT}/version" >>"$cpfile" || true
            done
            RESULT_CTRL_COUNT="$(wc -l <"$cpfile" | tr -d ' ')"
            RESULT_CTRL_AVG_MS="$(awk '{sum+=$1; n++} END{if(n>0) printf "%.3f", sum/n*1000; else print "N/A"}' "$cpfile")"
        fi

        stop_engine
        exits+=("$STOP_MS")
        RESULT_EXIT_RC="$STOP_RC"
        if [ "$STOP_RC" -ne 0 ]; then
            RESULT_NOTE="${RESULT_NOTE:+${RESULT_NOTE}; }SIGTERM rc=${STOP_RC}"
        fi
    done
    RESULT_READY_SAMPLES="${starts[*]}"
    RESULT_COLD_START_MED="$(median "${starts[@]}")"
    RESULT_EXIT_MED="$(median "${exits[@]}")"
    RESULT_EXIT_SAMPLES="${exits[*]}"

    # 吞吐：独立新进程，经 mixed-port 拉 32MiB 回环靶标，并立即记录 VmRSS/VmHWM
    local tlog="$work/throughput.log"
    start_engine "$kind" "$cfg" "$tlog" "$work/home"
    if wait_ready "$(( $(date +%s%N) + 5000 * 1000000 ))" && \
        wait_mixed_ready "$(( $(date +%s%N) + 5000 * 1000000 ))"; then
        local out tp_sec tp_bytes
        out="$(NO_PROXY= no_proxy= curl --noproxy '' -s -x "http://127.0.0.1:${MIXED_PORT}" \
            -o /dev/null --max-time 60 \
            -w '%{time_total} %{size_download}' \
            "http://127.0.0.1:${TARGET_PORT}/payload.bin" 2>"$work/curl.err" || true)"
        RESULT_TP_RSS_KB="$(awk '/^VmRSS:/{print $2}' "/proc/$ENGINE_PID/status" 2>/dev/null || echo 0)"
        RESULT_TP_HWM_KB="$(awk '/^VmHWM:/{print $2}' "/proc/$ENGINE_PID/status" 2>/dev/null || echo 0)"
        sleep 5
        RESULT_TP_SETTLE_RSS_KB="$(awk '/^VmRSS:/{print $2}' "/proc/$ENGINE_PID/status" 2>/dev/null || echo 0)"
        RESULT_TP_SETTLE_HWM_KB="$(awk '/^VmHWM:/{print $2}' "/proc/$ENGINE_PID/status" 2>/dev/null || echo 0)"
        tp_sec="${out%% *}"
        tp_bytes="${out##* }"
        if [ -n "$tp_sec" ] && [ -n "$tp_bytes" ] && [ "$tp_bytes" != "$out" ]; then
            RESULT_TP_SEC="$tp_sec"
            RESULT_TP_MIB_S="$(awk -v b="$tp_bytes" -v t="$tp_sec" 'BEGIN{if(t>0) printf "%.1f", (b/1048576)/t; else print "N/A"}')"
        else
            RESULT_NOTE="${RESULT_NOTE:+${RESULT_NOTE}; }throughput failed: $(head -n1 "$work/curl.err" 2>/dev/null || true)"
        fi
        stop_engine
        if [ "$STOP_RC" -ne 0 ]; then
            RESULT_NOTE="${RESULT_NOTE:+${RESULT_NOTE}; }throughput SIGTERM rc=${STOP_RC}"
        fi
    else
        RESULT_NOTE="${RESULT_NOTE:+${RESULT_NOTE}; }throughput cold/mixed start timeout"
        kill -KILL "$ENGINE_PID" 2>/dev/null || true
        wait "$ENGINE_PID" 2>/dev/null || true
        ENGINE_PID=""
    fi

    # 可选 CONNECT 32MiB 隧道吞吐参考（独立新进程，不改写上方明文 HTTP 主表）
    if [ "$CONNECT_REF" -eq 1 ]; then
        local clog="$work/connect-ref.log"
        start_engine "$kind" "$cfg" "$clog" "$work/home"
        if wait_ready "$(( $(date +%s%N) + 5000 * 1000000 ))" && \
            wait_mixed_ready "$(( $(date +%s%N) + 5000 * 1000000 ))"; then
            local cout ccsec ccbytes
            cout="$(NO_PROXY= no_proxy= curl --noproxy '' -s -p -x "http://127.0.0.1:${MIXED_PORT}" \
                -o /dev/null --max-time 60 \
                -w '%{time_total} %{size_download}' \
                "http://127.0.0.1:${TARGET_PORT}/payload.bin" 2>"$work/connect-curl.err" || true)"
            ccsec="${cout%% *}"
            ccbytes="${cout##* }"
            if [ -n "$ccsec" ] && [ -n "$ccbytes" ] && [ "$ccbytes" != "$cout" ]; then
                RESULT_CONNECT_TP_SEC="$ccsec"
                RESULT_CONNECT_TP_MIB_S="$(awk -v b="$ccbytes" -v t="$ccsec" 'BEGIN{if(t>0) printf "%.1f", (b/1048576)/t; else print "N/A"}')"
            else
                RESULT_CONNECT_NOTE="connect throughput failed: $(head -n1 "$work/connect-curl.err" 2>/dev/null || true)"
            fi
            stop_engine
            if [ "$STOP_RC" -ne 0 ]; then
                RESULT_CONNECT_NOTE="${RESULT_CONNECT_NOTE:+${RESULT_CONNECT_NOTE}; }connect SIGTERM rc=${STOP_RC}"
            fi
        else
            RESULT_CONNECT_NOTE="connect ref cold/mixed start timeout"
            kill -KILL "$ENGINE_PID" 2>/dev/null || true
            wait "$ENGINE_PID" 2>/dev/null || true
            ENGINE_PID=""
        fi
    fi
}

echo "开始实测（mutsumi 与 mihomo 使用同一份最小配置、同一组端口与同一 32MiB 回环靶标）..."
ENGINE_PID=""
bench_one mutsumi "$MUTSUMI_BIN"
M_LABEL="$RESULT_LABEL"
M_COLD="$RESULT_COLD_START_MED"
M_READY_SAMPLES="$RESULT_READY_SAMPLES"
M_RSS="$RESULT_IDLE_RSS_KB"
M_HWM="$RESULT_IDLE_HWM_KB"
M_THREADS="$RESULT_IDLE_THREADS"
M_CPU_TICKS="$RESULT_CPU_TICKS"
M_CPU_MS="$RESULT_CPU_MS"
M_EXIT="$RESULT_EXIT_MED"
M_EXIT_RC="$RESULT_EXIT_RC"
M_EXIT_SAMPLES="$RESULT_EXIT_SAMPLES"
M_WX="$RESULT_WX_CNT"
M_CTRL_AVG="$RESULT_CTRL_AVG_MS"
M_CTRL_N="$RESULT_CTRL_COUNT"
M_TP="$RESULT_TP_MIB_S"
M_TP_SEC="$RESULT_TP_SEC"
M_TP_RSS="$RESULT_TP_RSS_KB"
M_TP_HWM="$RESULT_TP_HWM_KB"
M_TP_SETTLE_RSS="$RESULT_TP_SETTLE_RSS_KB"
M_TP_SETTLE_HWM="$RESULT_TP_SETTLE_HWM_KB"
M_CONNECT_TP="$RESULT_CONNECT_TP_MIB_S"
M_CONNECT_SEC="$RESULT_CONNECT_TP_SEC"
M_CONNECT_NOTE="$RESULT_CONNECT_NOTE"
M_NOTE="$RESULT_NOTE"

if [ -n "$MIHOMO_BIN" ] && [ -x "$MIHOMO_BIN" ]; then
    bench_one mihomo "$MIHOMO_BIN"
    X_LABEL="$RESULT_LABEL"
    X_COLD="$RESULT_COLD_START_MED"
    X_READY_SAMPLES="$RESULT_READY_SAMPLES"
    X_RSS="$RESULT_IDLE_RSS_KB"
    X_HWM="$RESULT_IDLE_HWM_KB"
    X_THREADS="$RESULT_IDLE_THREADS"
    X_CPU_TICKS="$RESULT_CPU_TICKS"
    X_CPU_MS="$RESULT_CPU_MS"
    X_EXIT="$RESULT_EXIT_MED"
    X_EXIT_RC="$RESULT_EXIT_RC"
    X_EXIT_SAMPLES="$RESULT_EXIT_SAMPLES"
    X_WX="$RESULT_WX_CNT"
    X_CTRL_AVG="$RESULT_CTRL_AVG_MS"
    X_CTRL_N="$RESULT_CTRL_COUNT"
    X_TP="$RESULT_TP_MIB_S"
    X_TP_SEC="$RESULT_TP_SEC"
    X_TP_RSS="$RESULT_TP_RSS_KB"
    X_TP_HWM="$RESULT_TP_HWM_KB"
    X_TP_SETTLE_RSS="$RESULT_TP_SETTLE_RSS_KB"
    X_TP_SETTLE_HWM="$RESULT_TP_SETTLE_HWM_KB"
    X_CONNECT_TP="$RESULT_CONNECT_TP_MIB_S"
    X_CONNECT_SEC="$RESULT_CONNECT_TP_SEC"
    X_CONNECT_NOTE="$RESULT_CONNECT_NOTE"
    X_NOTE="$RESULT_NOTE"
else
    X_LABEL="mihomo"
    X_COLD="N/A"; X_READY_SAMPLES=""; X_RSS="N/A"; X_HWM="N/A"; X_THREADS="N/A"
    X_CPU_TICKS="N/A"; X_CPU_MS="N/A"; X_EXIT="N/A"; X_EXIT_RC="N/A"; X_EXIT_SAMPLES=""
    X_WX="N/A"; X_CTRL_AVG="N/A"; X_CTRL_N="0"; X_TP="N/A"; X_TP_SEC="N/A"
    X_TP_RSS="N/A"; X_TP_HWM="N/A"; X_TP_SETTLE_RSS="N/A"; X_TP_SETTLE_HWM="N/A"
    X_CONNECT_TP="N/A"; X_CONNECT_SEC="N/A"; X_CONNECT_NOTE=""
    X_NOTE="mihomo unavailable"
fi

mib() { awk -v k="$1" 'BEGIN{if (k=="N/A" || k=="") print "N/A"; else printf "%.1f", k/1024}'; }

echo
echo "== 对拍结果（单位：时间 ms，内存 MiB，吞吐 MiB/s，CPU ticks 为 5s 空载增量）=="
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "指标" "mutsumi" "mihomo" "测量口径" "样本"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "------------------" "----------------" "------------------" "------------------" "------------------"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "冷启动就绪(中位)" "${M_COLD} ms" "${X_COLD} ms" "到 /version 200" "mut=[${M_READY_SAMPLES}] mih=[${X_READY_SAMPLES}]"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "空载 VmRSS" "$(mib "$M_RSS") MiB" "$(mib "$X_RSS") MiB" "启动后 5s /proc/status" "mut=${M_RSS}kB mih=${X_RSS}kB"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "空载 VmHWM" "$(mib "$M_HWM") MiB" "$(mib "$X_HWM") MiB" "启动后 5s /proc/status" "mut=${M_HWM}kB mih=${X_HWM}kB"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "空载线程数" "${M_THREADS}" "${X_THREADS}" "启动后 5s /proc/status" "Threads"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "空载 5s CPU 增量" "${M_CPU_TICKS} ticks/${M_CPU_MS}ms" "${X_CPU_TICKS} ticks/${X_CPU_MS}ms" "/proc/stat utime+stime" "Δ5s"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "优雅退出(中位)" "${M_EXIT} ms (rc=${M_EXIT_RC})" "${X_EXIT} ms (rc=${X_EXIT_RC})" "SIGTERM→退出码0" "mut=[${M_EXIT_SAMPLES}] mih=[${X_EXIT_SAMPLES}]"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "控制面平均延迟" "${M_CTRL_AVG} ms" "${X_CTRL_AVG} ms" "100x GET /version" "mut=${M_CTRL_N} mih=${X_CTRL_N}"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "回环吞吐(32MiB)" "${M_TP} MiB/s" "${X_TP} MiB/s" "经 mixed-port DIRECT" "mut=${M_TP_SEC}s mih=${X_TP_SEC}s"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "吞吐后 VmRSS" "$(mib "$M_TP_RSS") MiB" "$(mib "$X_TP_RSS") MiB" "32MiB 传输后立即" "mut=${M_TP_RSS}kB mih=${X_TP_RSS}kB"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "吞吐后 VmHWM" "$(mib "$M_TP_HWM") MiB" "$(mib "$X_TP_HWM") MiB" "32MiB 传输后立即" "mut=${M_TP_HWM}kB mih=${X_TP_HWM}kB"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "吞吐后静置5s VmRSS" "$(mib "$M_TP_SETTLE_RSS") MiB" "$(mib "$X_TP_SETTLE_RSS") MiB" "传输后静置 5s" "mut=${M_TP_SETTLE_RSS}kB mih=${X_TP_SETTLE_RSS}kB"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "静置5s RSS回落" "$(awk -v a="$M_TP_RSS" -v b="$M_TP_SETTLE_RSS" 'BEGIN{if(a==0||a=="N/A")print "N/A"; else printf "%.1f MiB", (a-b)/1024}')" "$(awk -v a="$X_TP_RSS" -v b="$X_TP_SETTLE_RSS" 'BEGIN{if(a==0||a=="N/A"||b=="N/A")print "N/A"; else printf "%.1f MiB", (a-b)/1024}')" "立即 RSS − 静置5s RSS" "mut=${M_TP_RSS}→${M_TP_SETTLE_RSS}kB mih=${X_TP_RSS}→${X_TP_SETTLE_RSS}kB"
printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "W^X rwxp 映射" "${M_WX}" "${X_WX}" "/proc/pid/maps" "0=合规"
echo
echo "备注：mutsumi=${M_NOTE:-none}；mihomo=${X_NOTE:-none}"
echo "说明：QUIC/hysteria 不在本次轻量对拍范围内（未启用出口节点）。"
if [ "$CONNECT_REF" -eq 1 ]; then
    echo
    echo "== CONNECT 32MiB 隧道吞吐参考（独立进程，不计入上方明文 HTTP 主表）=="
    printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "指标" "mutsumi" "mihomo" "测量口径" "样本"
    printf '%-18s | %-16s | %-18s | %-18s | %-18s\n' "CONNECT 吞吐(32MiB)" "${M_CONNECT_TP} MiB/s" "${X_CONNECT_TP} MiB/s" "经 mixed-port CONNECT 隧道" "mut=${M_CONNECT_SEC}s mih=${X_CONNECT_SEC}s"
    echo "备注：mutsumi=${M_CONNECT_NOTE:-none}；mihomo=${X_CONNECT_NOTE:-none}"
fi
