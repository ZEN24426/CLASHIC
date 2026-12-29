#!/usr/bin/env bash
# Dual/multi-device USB adb smoke & diagnostic collector for CLASHIC Android.
# Logs and collected diagnostics are written ONLY to /tmp/clashic-adb-smoke-<timestamp>/
# (never inside the repository). Review collected files for redaction before sharing.
set -euo pipefail

APP_ID="com.clashic.android"
MAIN_ACTIVITY="com.clashic.android.MainActivity"
MODE="smoke" # "smoke" or "collect"
APK_PATH=""
SERIALS_ARG=""
CONTROLLER_PORT="19090"
CONTROLLER_PORT_EXPLICIT=0
WAIT_SEC="5"
OUT_ROOT=""

usage() {
    cat << 'EOF'
Usage: scripts/adb-smoke-dual.sh [OPTIONS]

Modes:
  (default)              Install APK (if --apk given), clear logcat, launch MainActivity,
                         verify process survival & scan for FATAL EXCEPTION / SIGSEGV / ANR.
  --collect              Harvest live/post-manual-test diagnostics from devices:
                         - forward controller port & fetch GET /version and GET /raana/report
                         - capture filtered logcat (app/clashic_jni/AndroidRuntime/DEBUG)
                         - pull last_native_stage.log & last_startup_trace.log via run-as (best-effort)

Options:
  --serials <s1,s2,...>  Comma-separated adb serials (default: all USB devices in "device" state)
  --apk <path>           Path to APK to install via "adb install -r" (smoke mode)
  --controller-port <p>  Local controller port to forward & probe (default: 19090)
  --wait <seconds>       Wait time after launch before checking survival (default: 5)
  --out-dir <path>       Override output directory (default: /tmp/clashic-adb-smoke-<timestamp>)
  -h, --help             Show this help message and exit

Note:
  Collected logs stay in /tmp/clashic-adb-smoke-<timestamp>/<serial>/.
  Always verify redaction before sharing collected files externally.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --collect) MODE="collect"; shift ;;
        --serials) SERIALS_ARG="${2:-}"; shift 2 ;;
        --apk) APK_PATH="${2:-}"; shift 2 ;;
        --controller-port) CONTROLLER_PORT="${2:-}"; CONTROLLER_PORT_EXPLICIT=1; shift 2 ;;
        --wait) WAIT_SEC="${2:-}"; shift 2 ;;
        --out-dir) OUT_ROOT="${2:-}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if ! command -v adb >/dev/null 2>&1; then
    echo "ERROR: adb not found in PATH" >&2
    exit 1
fi

if [[ "$MODE" == "smoke" && -n "$APK_PATH" && ! -f "$APK_PATH" ]]; then
    echo "ERROR: APK not found: $APK_PATH" >&2
    exit 1
fi

TS="$(date -u +%Y%m%d-%H%M%SZ)"
OUT_ROOT="${OUT_ROOT:-/tmp/clashic-adb-smoke-${TS}}"
mkdir -p "$OUT_ROOT"

declare -a SERIALS=()
if [[ -n "$SERIALS_ARG" ]]; then
    IFS=',' read -r -a SERIALS <<< "$SERIALS_ARG"
else
    while IFS=$'\t' read -r ser state; do
        if [[ "$state" == "device" && -n "$ser" ]]; then
            SERIALS+=("$ser")
        fi
    done < <(adb devices | tr -d '\r' | tail -n +2)
fi

if [[ ${#SERIALS[@]} -eq 0 ]]; then
    echo "ERROR: no adb devices in 'device' state found" >&2
    exit 1
fi

echo "Mode=$MODE | Devices=${#SERIALS[@]} (${SERIALS[*]}) | Out=$OUT_ROOT"
echo "--------------------------------------------------------------------------------"

run_device_smoke() {
    local ser="$1"
    local ddir="$OUT_ROOT/$ser"
    mkdir -p "$ddir"

    local model api abi install_res="SKIP" alive="NO" crashes=0
    model="$(adb -s "$ser" shell getprop ro.product.model 2>/dev/null | tr -d '\r' || echo "unknown")"
    api="$(adb -s "$ser" shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r' || echo "unknown")"
    abi="$(adb -s "$ser" shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r' || echo "unknown")"
    echo "model=$model api=$api abi=$abi" > "$ddir/device_info.txt"

    if [[ -n "$APK_PATH" ]]; then
        if adb -s "$ser" install -r "$APK_PATH" > "$ddir/install.log" 2>&1; then
            install_res="OK"
        else
            install_res="FAIL"
        fi
    fi

    adb -s "$ser" logcat -c >/dev/null 2>&1 || true
    adb -s "$ser" shell am start -n "${APP_ID}/${MAIN_ACTIVITY}" > "$ddir/launch.log" 2>&1 || true
    sleep "$WAIT_SEC"

    if adb -s "$ser" shell pidof "$APP_ID" >/dev/null 2>&1; then
        alive="YES"
    fi

    adb -s "$ser" logcat -d -v time > "$ddir/logcat_full.log" 2>&1 || true
    grep -E "CLASHIC|clashic_jni|AndroidRuntime|FATAL EXCEPTION|SIGSEGV|ANR in ${APP_ID}|DEBUG" "$ddir/logcat_full.log" > "$ddir/logcat_filtered.log" || true
    crashes="$(grep -Ec "FATAL EXCEPTION|SIGSEGV|ANR in ${APP_ID}" "$ddir/logcat_filtered.log" || true)"

    printf "%s\t%s\tAPI%s\t%s\tINSTALL=%s\tALIVE=%s\tCRASHES=%s\n" \
        "$ser" "$model" "$api" "$abi" "$install_res" "$alive" "$crashes" > "$ddir/summary.tsv"
}

run_device_collect() {
    local ser="$1"
    local ddir="$OUT_ROOT/$ser"
    mkdir -p "$ddir"

    local model api abi alive="NO" crashes=0 ver_summary="unavailable" skipped_cnt="-"
    model="$(adb -s "$ser" shell getprop ro.product.model 2>/dev/null | tr -d '\r' || echo "unknown")"
    api="$(adb -s "$ser" shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r' || echo "unknown")"
    abi="$(adb -s "$ser" shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r' || echo "unknown")"
    echo "model=$model api=$api abi=$abi" > "$ddir/device_info.txt"

    if adb -s "$ser" shell pidof "$APP_ID" >/dev/null 2>&1; then
        alive="YES"
    fi

    # Probe local controller via ephemeral host port forward
    local local_port=$((19100 + (RANDOM % 900)))
    local target_port="$CONTROLLER_PORT"
    if [[ "$CONTROLLER_PORT_EXPLICIT" -eq 0 ]]; then
        local trace_out=""
        local detected_port=""
        trace_out="$(adb -s "$ser" shell "run-as ${APP_ID} cat files/last_startup_trace.log" 2>/dev/null | tr -d '\r' || true)"
        detected_port="$(printf '%s\n' "$trace_out" \
            | sed -n 's/.*控制面首次就绪 (127\.0\.0\.1:\([0-9][0-9]*\)).*/\1/p' \
            | tail -n 1 || true)"
        if [[ -z "$detected_port" ]]; then
            detected_port="$(printf '%s\n' "$trace_out" \
                | sed -n 's/.*controller=127\.0\.0\.1:\([0-9][0-9]*\).*/\1/p' \
                | tail -n 1 || true)"
        fi
        if [[ -n "$detected_port" ]]; then
            target_port="$detected_port"
        else
            local cand
            for cand in 9090 19090; do
                if adb -s "$ser" forward "tcp:${local_port}" "tcp:${cand}" >/dev/null 2>&1; then
                    if curl -fsS --max-time 2 "http://127.0.0.1:${local_port}/version" >/dev/null 2>&1; then
                        target_port="$cand"
                        adb -s "$ser" forward --remove "tcp:${local_port}" >/dev/null 2>&1 || true
                        break
                    fi
                    adb -s "$ser" forward --remove "tcp:${local_port}" >/dev/null 2>&1 || true
                fi
            done
        fi
    fi
    if adb -s "$ser" forward "tcp:${local_port}" "tcp:${target_port}" >/dev/null 2>&1; then
        if curl -fsS --max-time 3 "http://127.0.0.1:${local_port}/version" > "$ddir/version.json" 2>/dev/null; then
            if command -v jq >/dev/null 2>&1; then
                ver_summary="$(jq -r '"\(.version // "?")/raana:\(.raana // "?")/snap:\(.snapshot_schema_version // "-")/xhttp:\(.xhttp // "-")"' "$ddir/version.json" 2>/dev/null || echo "parse_err")"
            else
                ver_summary="ok"
            fi
        fi
        if curl -fsS --max-time 3 "http://127.0.0.1:${local_port}/raana/report" > "$ddir/raana_report.json" 2>/dev/null; then
            if command -v jq >/dev/null 2>&1; then
                skipped_cnt="$(jq -r '.skipped_proxies | length' "$ddir/raana_report.json" 2>/dev/null || echo "?")"
            else
                skipped_cnt="ok"
            fi
        fi
        adb -s "$ser" forward --remove "tcp:${local_port}" >/dev/null 2>&1 || true
    fi

    # Capture filtered logcat
    adb -s "$ser" logcat -d -v time > "$ddir/logcat_full.log" 2>&1 || true
    grep -E "CLASHIC|clashic_jni|AndroidRuntime|FATAL EXCEPTION|SIGSEGV|ANR in ${APP_ID}|DEBUG" "$ddir/logcat_full.log" > "$ddir/logcat_filtered.log" || true
    crashes="$(grep -Ec "FATAL EXCEPTION|SIGSEGV|ANR in ${APP_ID}" "$ddir/logcat_filtered.log" || true)"

    # Best-effort pull of blackbox trace files via run-as (gracefully skipped on non-debuggable builds)
    adb -s "$ser" exec-out run-as "$APP_ID" cat files/last_native_stage.log > "$ddir/last_native_stage.log" 2>/dev/null || rm -f "$ddir/last_native_stage.log"
    adb -s "$ser" exec-out run-as "$APP_ID" cat files/last_startup_trace.log > "$ddir/last_startup_trace.log" 2>/dev/null || rm -f "$ddir/last_startup_trace.log"

    printf "%s\t%s\tAPI%s\t%s\tALIVE=%s\tCRASHES=%s\tVER=%s\tSKIPPED=%s\n" \
        "$ser" "$model" "$api" "$abi" "$alive" "$crashes" "$ver_summary" "$skipped_cnt" > "$ddir/summary.tsv"
}

declare -a PIDS=()
for ser in "${SERIALS[@]}"; do
    if [[ "$MODE" == "collect" ]]; then
        run_device_collect "$ser" &
    else
        run_device_smoke "$ser" &
    fi
    PIDS+=("$!")
done

FAIL=0
for pid in "${PIDS[@]}"; do
    if ! wait "$pid"; then
        FAIL=1
    fi
done

echo "Summary:"
for ser in "${SERIALS[@]}"; do
    if [[ -f "$OUT_ROOT/$ser/summary.tsv" ]]; then
        cat "$OUT_ROOT/$ser/summary.tsv"
    fi
done
echo "--------------------------------------------------------------------------------"
echo "Artifacts saved under: $OUT_ROOT"
echo "Reminder: review collected logs/reports for redaction before sharing externally."

exit "$FAIL"
