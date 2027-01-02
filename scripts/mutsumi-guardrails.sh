#!/usr/bin/env bash
# CLASHIC mutsumi 红线守门员（工单 C-63）。
#
# 用法：
#   scripts/mutsumi-guardrails.sh --quick [--ohos-so <path>] [--android-so <path>] [--bridge-so <path>]
#   scripts/mutsumi-guardrails.sh --full  [--ohos-so <path>] [--android-so <path>] [--bridge-so <path>]
#
# 模式：
#   --quick  静态扫描闸 + 运行时快速闸（若传入 .so 路径则同时跑 ABI/体积闸；不跑单测）。
#   --full   静态扫描闸 + 严格串行单测闸 + ABI/体积闸 + 运行时快速闸。
#
# 环境变量（全部可用相对路径/注入，不硬编码个人路径）：
#   GUARDRAILS_REPO_ROOT        仓根，默认 scripts/ 的上一级目录
#   GUARDRAILS_ENV_SCRIPT       可选：运行前 source 的环境脚本（如仓颉/桥库环境）
#   CORE_BIN                    运行时闸被测的 clashic-core 可执行文件
#   GUARDRAILS_OHOS_SO          OHOS libclashic_core.so
#   GUARDRAILS_ANDROID_SO       Android libmutsumi.so
#   GUARDRAILS_BRIDGE_SO        libquictlsbridge.so（校验 qh_tls_* 导出 = 16）
#   GUARDRAILS_NM / GUARDRAILS_READELF  符号/ELF 工具（默认 llvm-nm/llvm-readelf 或 nm/readelf）
#   GUARDRAILS_UNIT_MODULES     --full 单测模块清单（空格分隔 path:timeout_sec）
#   GUARDRAILS_TEST_WARN_RE     单测日志 warning 判定正则（大小写不敏感）
#   GUARDRAILS_LOG_DIR          保留单测日志的目录（默认临时目录，随退出清理）
#   GUARDRAILS_IDLE_RSS_MAX_MB  空载 VmRSS 上限（MiB，默认 256）
#   GUARDRAILS_COLD_START_MS_MAX 冷启动到 /version 200 上限（ms，默认 5000）
#   GUARDRAILS_EXIT_MS_MAX      SIGTERM 优雅退出上限（ms，默认 500）
#   GUARDRAILS_SO_SIZE_WARN_BYTES  core .so 体积红线告警阈值（字节，默认 32 MiB）
#   GUARDRAILS_MIXED_PORT / GUARDRAILS_CONTROLLER_PORT  运行时闸端口（默认 27896 / 29098）
#   GUARDRAILS_MAX_TRACKED_BYTES  已跟踪单文件体积上限（字节，默认 2000000）
set -euo pipefail

MODE=""
OHOS_SO="${GUARDRAILS_OHOS_SO:-}"
ANDROID_SO="${GUARDRAILS_ANDROID_SO:-}"
BRIDGE_SO="${GUARDRAILS_BRIDGE_SO:-}"

usage() {
    sed -n '2,32p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --quick) MODE="quick" ;;
        --full) MODE="full" ;;
        --ohos-so) shift; [ $# -gt 0 ] || { echo "ERROR: --ohos-so 需要路径" >&2; exit 2; }; OHOS_SO="$1" ;;
        --android-so) shift; [ $# -gt 0 ] || { echo "ERROR: --android-so 需要路径" >&2; exit 2; }; ANDROID_SO="$1" ;;
        --bridge-so) shift; [ $# -gt 0 ] || { echo "ERROR: --bridge-so 需要路径" >&2; exit 2; }; BRIDGE_SO="$1" ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: 未知参数: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done
[ -n "$MODE" ] || { echo "ERROR: 必须指定 --quick 或 --full" >&2; usage >&2; exit 2; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${GUARDRAILS_REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
if [ -n "${GUARDRAILS_ENV_SCRIPT:-}" ]; then
    # shellcheck source=/dev/null
    source "$GUARDRAILS_ENV_SCRIPT"
fi
ulimit -Sc 0 2>/dev/null || true

if [ -f "$REPO_ROOT/scripts/build-abi-matrix.env" ]; then
    # shellcheck source=scripts/build-abi-matrix.env
    source "$REPO_ROOT/scripts/build-abi-matrix.env"
fi
EXPECTED_CABI="${MUTSUMI_EXPECTED_CABI_COUNT:-11}"
EXPECTED_BRIDGE="${QUICTLS_EXPECTED_BRIDGE_COUNT:-16}"
ANDROID_PAGE="${ANDROID_EXPECTED_PAGE_SIZE:-16384}"
MAX_TRACKED_BYTES="${GUARDRAILS_MAX_TRACKED_BYTES:-2000000}"
UNIT_WARN_RE="${GUARDRAILS_TEST_WARN_RE:-(^|[^A-Za-z0-9_])warning([^A-Za-z0-9_]|$)}"
LOG_DIR="${GUARDRAILS_LOG_DIR:-}"
if [ -z "$LOG_DIR" ]; then
    TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mutsumi-guardrails.XXXXXX")"
    LOG_DIR="$TMP_DIR"
else
    mkdir -p "$LOG_DIR"
    TMP_DIR="$LOG_DIR"
fi
RUNTIME_PID=""
cleanup() {
    if [ -n "$RUNTIME_PID" ] && kill -0 "$RUNTIME_PID" 2>/dev/null; then
        kill -TERM "$RUNTIME_PID" 2>/dev/null || true
        sleep 0.2
        kill -KILL "$RUNTIME_PID" 2>/dev/null || true
    fi
    if [ -z "${GUARDRAILS_LOG_DIR:-}" ]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

FAIL_COUNT=0
WARN_COUNT=0

say() { printf '%s\n' "$*"; }
fail() { say "  [FAIL] $*"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
warn() { say "  [WARN] $*"; WARN_COUNT=$((WARN_COUNT + 1)); }
ok() { say "  [OK] $*"; }

# ---- 闸 1：静态扫描（零新增 std.reflect/std.regex/移动端 std.process、零弃用 OpenSSL、
#            零硬编码个人绝对路径、零提交大二进制）----
gate_static() {
    say "== 闸 1：静态扫描 =="
    local out rc=0
    set +e
    out="$(python3 - "$REPO_ROOT" "$MAX_TRACKED_BYTES" <<'PY'
import os
import re
import subprocess
import sys

root, max_bytes = sys.argv[1], int(sys.argv[2])
violations = []

def git_list(extra=()):
    try:
        cmd = ["git", "-C", root, "ls-files"] + list(extra)
        r = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if r.returncode != 0:
            return None
        return [x for x in r.stdout.splitlines() if x]
    except Exception:
        return None

tracked = git_list()
if tracked is None:
    tracked = []
    for dp, dns, fns in os.walk(root):
        dns[:] = [d for d in dns if d != ".git"]
        for fn in fns:
            tracked.append(os.path.relpath(os.path.join(dp, fn), root))
work = git_list(["--cached", "--others", "--exclude-standard"])
if work is None:
    work = tracked

def read_lines(rel):
    try:
        with open(os.path.join(root, rel), "r", encoding="utf-8", errors="replace") as f:
            return f.read().splitlines()
    except OSError:
        return []

def is_comment(trimmed):
    return (trimmed.startswith("//") or trimmed.startswith("/*") or
            trimmed.startswith("*") or trimmed.startswith("<!--"))

# 1a. std.reflect / std.regex / 移动端 std.process
process_guard = re.compile(r'^@When\[\s*env\s*!=\s*"ohos"\s*&&\s*env\s*!=\s*"android"\s*\]$')
for rel in work:
    if not rel.endswith(".cj"):
        continue
    lines = read_lines(rel)
    for i, line in enumerate(lines):
        t = line.strip()
        if is_comment(t):
            continue
        if re.search(r'\bstd\.(reflect|regex)\b', line):
            violations.append(f"{rel}:{i+1}: 禁止使用 std.reflect/std.regex: {t[:120]}")
        if re.search(r'\bstd\.process\b', line):
            allowed = False
            if re.match(r'^import\s+std\.process\b', t):
                j = i - 1
                while j >= 0 and lines[j].strip() == "":
                    j -= 1
                if j >= 0 and process_guard.match(lines[j].strip()):
                    allowed = True
            if not allowed:
                violations.append(f"{rel}:{i+1}: 移动端/未受 @When 保护的 std.process: {t[:120]}")

# 1b. 弃用 OpenSSL C 符号（EVP_* 现代接口不在此列）
deprecated_openssl = re.compile(
    r'\b(MD5_Init|MD5_Update|MD5_Final|SHA1_Init|SHA1_Update|SHA1_Final|'
    r'SHA256_Init|SHA256_Update|SHA256_Final|SHA512_Init|SHA512_Update|SHA512_Final|'
    r'HMAC_CTX_new|HMAC_CTX_free|RSA_new|RSA_free|RSA_public_encrypt|RSA_private_decrypt|'
    r'EC_KEY_new|EC_KEY_new_by_curve_name|EC_KEY_free|ECDSA_SIG_new|ECDSA_SIG_free|'
    r'EVP_MD_CTX_create|EVP_MD_CTX_destroy|EVP_PKEY_get1_RSA|X509_STORE_CTX_cleanup|'
    r'SSL_CTX_set_ecdh_auto|SSLv23_method|SSLv23_client_method|SSLv23_server_method|'
    r'TLSv1_method|TLSv1_client_method|TLSv1_server_method|AES_set_encrypt_key|'
    r'AES_set_decrypt_key|AES_encrypt|AES_decrypt|DES_set_key|DES_ecb_encrypt|RC4_set_key|'
    r'CRYPTO_set_locking_callback|CRYPTO_num_locks|OPENSSL_add_all_algorithms|'
    r'OPENSSL_add_all_ciphers|OPENSSL_add_all_digests|ERR_error_string|ERR_free_strings|'
    r'SSLeay|SSLeay_version)\s*\('
)
for rel in work:
    if not re.search(r'\.(cj|c|cc|cpp|h|hpp)$', rel):
        continue
    lines = read_lines(rel)
    for i, line in enumerate(lines):
        t = line.strip()
        if is_comment(t):
            continue
        m = deprecated_openssl.search(line)
        if m:
            violations.append(f"{rel}:{i+1}: 弃用 OpenSSL 符号 {m.group(1)}: {t[:120]}")

# 1c. 个人绝对路径（排除 docs/、冻结遗留 native/ app-cj/ 与自净脚本 rebrand.sh）
personal_re = re.compile(r'(/home/[A-Za-z0-9_.-]+/|/Users/[A-Za-z0-9_.-]+/|[A-Za-z]:\\Users\\[^\\\s]+)')
code_ext = re.compile(r'\.(cj|ets|ts|tsx|js|mjs|cjs|sh|bash|zsh|ps1|bat|cmd|toml|json|json5|yaml|yml|py|c|cc|cpp|h|hpp|kt|java|rs|go|gradle|swift)$')
exclude_prefixes = ("docs/", "native/", "app-cj/", ".git/")
exclude_exact = {"scripts/rebrand.sh"}
for rel in work:
    if rel in exclude_exact or rel.startswith(exclude_prefixes) or not code_ext.search(rel):
        continue
    lines = read_lines(rel)
    for i, line in enumerate(lines):
        t = line.strip()
        if t.startswith(("//", "#", "*", "/*", "<!--")):
            continue
        m = personal_re.search(line)
        if m:
            violations.append(f"{rel}:{i+1}: 硬编码个人绝对路径 {m.group(0)}: {t[:120]}")

# 1d. 已跟踪二进制与大文件
binary_ext = re.compile(r'\.(so|dll|apk|hap|exe|dylib|a|lib|bin|o|obj|jar|class|wasm)$', re.IGNORECASE)
for rel in tracked:
    if binary_ext.search(rel):
        violations.append(f"{rel}: 已跟踪二进制/库文件")
    try:
        sz = os.path.getsize(os.path.join(root, rel))
    except OSError:
        continue
    if sz > max_bytes:
        violations.append(f"{rel}: 已跟踪文件超过大小上限 {max_bytes} 字节（实际 {sz}）")

for v in violations:
    print(v)
print(f"STATIC_VIOLATIONS={len(violations)}")
PY
)"
    rc=$?
    set -e
    if [ "$rc" -ne 0 ]; then
        fail "静态扫描执行异常（python3 rc=$rc）"
        return 1
    fi
    local count
    count="$(printf '%s\n' "$out" | sed -n 's/^STATIC_VIOLATIONS=//p' | tail -n1)"
    if [ -z "$count" ]; then
        fail "静态扫描未产出计数"
        return 1
    fi
    if [ "$count" -ne 0 ]; then
        printf '%s\n' "$out" | sed '$d' | sed 's/^/    /'
        fail "静态扫描命中 ${count} 项"
        return 1
    fi
    ok "std.reflect/std.regex/移动端 std.process=0、弃用 OpenSSL=0、个人绝对路径=0、已跟踪二进制/大文件=0"
    return 0
}

# ---- 闸 2：严格串行单测（去 ANSI 后全量日志 0 warning）----
gate_unit_tests() {
    say "== 闸 2：串行单测（-j 1 --parallel 1，0 warning）=="
    local specs=()
    if [ -n "${GUARDRAILS_UNIT_MODULES:-}" ]; then
        # shellcheck disable=SC2206
        specs=(${GUARDRAILS_UNIT_MODULES})
    else
        specs=(
            "mutsumi/modules/mortis/ctl:180"
            "mutsumi/modules/mutsumi/base:240"
            "mutsumi/modules/mutsumi/contract:240"
            "mutsumi/modules/mutsumi/core:240"
            "mutsumi/modules/mutsumi/inbound:240"
            "mutsumi/modules/mutsumi/log:240"
            "mutsumi/modules/mutsumi/outbound:240"
            "mutsumi/modules/mutsumi/proto:240"
            "mutsumi/modules/mutsumi/schema:240"
            "mutsumi/modules/raana/pal:240"
            "mutsumi/modules/raana/clash:240"
            "core:90"
        )
    fi
    local spec mod to t0 t1 dur rc log plain warn_n failed=0
    for spec in "${specs[@]}"; do
        mod="${spec%%:*}"
        to="${spec##*:}"
        if [ ! -d "$REPO_ROOT/$mod" ]; then
            fail "单测模块目录不存在: $mod"
            failed=$((failed + 1))
            continue
        fi
        log="$LOG_DIR/unit-$(printf '%s' "$mod" | tr '/' '_').log"
        plain="$log.plain"
        t0="$(date +%s%N)"
        set +e
        (cd "$REPO_ROOT/$mod" && timeout --signal=TERM --kill-after=5s "${to}s" \
            cjpm test --no-progress --no-color -j 1 --parallel 1) >"$log" 2>&1
        rc=$?
        set -e
        t1="$(date +%s%N)"
        dur=$(( (t1 - t0) / 1000000 ))
        sed -E 's/\x1B\[[0-9;]*[A-Za-z]//g' "$log" >"$plain" || true
        warn_n="$(grep -ciE "$UNIT_WARN_RE" "$plain" || true)"
        if [ "$rc" -ne 0 ]; then
            fail "模块 ${mod} 单测失败 rc=${rc}（${dur} ms，日志 ${log}）"
            sed -n '1,40p' "$plain" | sed 's/^/      /'
            failed=$((failed + 1))
            continue
        fi
        if [ "$warn_n" -ne 0 ]; then
            fail "模块 ${mod} 日志仍有 ${warn_n} 条 warning（日志 ${plain}）"
            grep -inE "$UNIT_WARN_RE" "$plain" | head -n 10 | sed 's/^/      /'
            failed=$((failed + 1))
            continue
        fi
        ok "模块 ${mod} rc=0 warning=0（${dur} ms）"
    done
    if [ "$failed" -ne 0 ]; then
        fail "串行单测失败模块数=${failed}"
        return 1
    fi
    return 0
}

# ---- 闸 3：ABI 与体积（--full 或传入 .so 时）----
gate_abi() {
    say "== 闸 3：ABI 与体积 =="
    local nm_bin="${GUARDRAILS_NM:-}"
    local readelf_bin="${GUARDRAILS_READELF:-}"
    if [ -z "$nm_bin" ]; then
        if command -v llvm-nm >/dev/null 2>&1; then nm_bin="llvm-nm"; else nm_bin="nm"; fi
    fi
    if [ -z "$readelf_bin" ]; then
        if command -v llvm-readelf >/dev/null 2>&1; then readelf_bin="llvm-readelf"; else readelf_bin="readelf"; fi
    fi
    if ! command -v "$nm_bin" >/dev/null 2>&1 || ! command -v "$readelf_bin" >/dev/null 2>&1; then
        fail "缺少 ABI 检查工具：nm=${nm_bin} readelf=${readelf_bin}"
        return 1
    fi
    local failed=0 size_warn="${GUARDRAILS_SO_SIZE_WARN_BYTES:-33554432}"

    check_bridge() {
        local bso="$1"
        if [ -z "$bso" ]; then
            local base=""
            [ -n "$OHOS_SO" ] && base="$(dirname "$OHOS_SO")"
            for cand in "$base/libquictlsbridge.so" "$(dirname "${ANDROID_SO:-/nonexistent}")/libquictlsbridge.so"; do
                if [ -n "$cand" ] && [ -f "$cand" ]; then bso="$cand"; break; fi
            done
        fi
        if [ -z "$bso" ] || [ ! -f "$bso" ]; then
            fail "未找到 libquictlsbridge.so（用 GUARDRAILS_BRIDGE_SO 或 --bridge-so 指定）"
            return 1
        fi
        local qh
        qh="$("$nm_bin" -D --defined-only "$bso" 2>/dev/null | grep -c ' qh_tls_' || true)"
        if [ "$qh" -ne "$EXPECTED_BRIDGE" ]; then
            fail "bridge ${bso}: qh_tls_*= ${qh}（期望 ${EXPECTED_BRIDGE}）"
            return 1
        fi
        ok "bridge ${bso}: qh_tls_*= ${qh}"
        return 0
    }

    check_common() {
        local so="$1" tag="$2"
        local cj_cnt needed_dump r_cnt p_cnt x_cnt
        cj_cnt="$("$nm_bin" -D --defined-only "$so" 2>/dev/null | grep -c ' T mutsumi_cj_' || true)"
        needed_dump="$("$readelf_bin" -dW "$so" 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')"
        r_cnt="$(printf '%s\n' "$needed_dump" | grep -c '^libcangjie-std-reflect' || true)"
        p_cnt="$(printf '%s\n' "$needed_dump" | grep -c '^libcangjie-std-process' || true)"
        x_cnt="$(printf '%s\n' "$needed_dump" | grep -Ec 'libcangjie-std-regex|libpcre2' || true)"
        if [ "$cj_cnt" -ne "$EXPECTED_CABI" ]; then
            fail "${tag}: MUTSUMI_CJ_COUNT=${cj_cnt}（期望 ${EXPECTED_CABI}）"
            failed=$((failed + 1))
        else
            ok "${tag}: MUTSUMI_CJ_COUNT=${cj_cnt}"
        fi
        if [ "$r_cnt" -ne 0 ] || [ "$p_cnt" -ne 0 ] || [ "$x_cnt" -ne 0 ]; then
            fail "${tag}: REFLECT/PROCESS/REGEX_NEEDED_COUNT=${r_cnt}/${p_cnt}/${x_cnt}（期望 0/0/0）"
            failed=$((failed + 1))
        else
            ok "${tag}: REFLECT/PROCESS/REGEX_NEEDED_COUNT=0/0/0"
        fi
        local sz
        sz="$(stat -c%s "$so" 2>/dev/null || echo 0)"
        if [ "$sz" -gt "$size_warn" ]; then
            warn "${tag}: 体积 ${sz} B 超过告警阈值 ${size_warn} B"
        else
            ok "${tag}: 体积 ${sz} B（告警阈值 ${size_warn} B）"
        fi
    }

    if [ -n "$OHOS_SO" ]; then
        if [ ! -f "$OHOS_SO" ]; then
            fail "OHOS .so 不存在: $OHOS_SO"
            failed=$((failed + 1))
        else
            check_common "$OHOS_SO" "OHOS"
            local std_cnt ssl_cnt br_cnt
            local needed_dump
            needed_dump="$("$readelf_bin" -dW "$OHOS_SO" 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')"
            std_cnt="$(printf '%s\n' "$needed_dump" | grep -c '^libcangjie-std' || true)"
            ssl_cnt="$(printf '%s\n' "$needed_dump" | grep -Ec '^lib(ssl|crypto)\.so\.4$' || true)"
            br_cnt="$(printf '%s\n' "$needed_dump" | grep -c '^libquictlsbridge\.so$' || true)"
            if [ "$std_cnt" -gt 16 ]; then
                fail "OHOS: STD_NEEDED_COUNT=${std_cnt}（要求 <=16）"
                failed=$((failed + 1))
            else
                ok "OHOS: STD_NEEDED_COUNT=${std_cnt}（<=16）"
            fi
            if [ "$ssl_cnt" -ne 2 ] || [ "$br_cnt" -ne 1 ]; then
                fail "OHOS: SSL/BRIDGE DT_NEEDED=${ssl_cnt}/${br_cnt}（期望 2/1）"
                failed=$((failed + 1))
            else
                ok "OHOS: SSL/BRIDGE DT_NEEDED=${ssl_cnt}/${br_cnt}"
            fi
            if ! check_bridge "$BRIDGE_SO"; then
                failed=$((failed + 1))
            fi
        fi
    fi

    if [ -n "$ANDROID_SO" ]; then
        if [ ! -f "$ANDROID_SO" ]; then
            fail "Android .so 不存在: $ANDROID_SO"
            failed=$((failed + 1))
        else
            check_common "$ANDROID_SO" "Android"
            local page_hex non16k leak_cnt needed_dump
            page_hex="$(printf '0x%x' "$ANDROID_PAGE")"
            non16k="$("$readelf_bin" -lW "$ANDROID_SO" 2>/dev/null | awk -v want="$page_hex" '/LOAD/{if ($NF != want) c++} END{print c+0}')"
            local openssl_re=' (T|D|B|R|W) (SSL_|TLS_|EVP_|CRYPTO_|BIO_|X509_|PEM_|OPENSSL_|ERR_|BN_|EC_|RSA_|AES_|SHA)'
            leak_cnt="$("$nm_bin" -D --defined-only "$ANDROID_SO" 2>/dev/null | grep -Ec "$openssl_re" || true)"
            needed_dump="$("$readelf_bin" -dW "$ANDROID_SO" 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')"
            local os_ssl os_crypto os_other
            os_ssl="$(printf '%s\n' "$needed_dump" | grep -c '^libssl\.so$' || true)"
            os_crypto="$(printf '%s\n' "$needed_dump" | grep -c '^libcrypto\.so$' || true)"
            os_other="$(printf '%s\n' "$needed_dump" | awk '/^lib(ssl|crypto)/ && !/^lib(ssl|crypto)\.so$/ {n++} END {print n+0}')"
            if [ "$non16k" -ne 0 ]; then
                fail "Android: NON_16K_LOAD=${non16k}（期望 0，页对齐要求 ${page_hex}）"
                failed=$((failed + 1))
            else
                ok "Android: NON_16K_LOAD=0（${page_hex}）"
            fi
            if [ "$leak_cnt" -ne 0 ]; then
                fail "Android: OPENSSL_LEAK_COUNT=${leak_cnt}（期望 0）"
                failed=$((failed + 1))
            else
                ok "Android: OPENSSL_LEAK_COUNT=0"
            fi
            if [ "$os_ssl" -ne 1 ] || [ "$os_crypto" -ne 1 ] || [ "$os_other" -ne 0 ]; then
                fail "Android: OPENSSL_NEEDED=${os_ssl}/${os_crypto}/other=${os_other}（期望 1/1/0）"
                failed=$((failed + 1))
            else
                ok "Android: OPENSSL_NEEDED=1/1/other=0"
            fi
            if ! check_bridge "$BRIDGE_SO"; then
                failed=$((failed + 1))
            fi
        fi
    fi

    if [ -z "$OHOS_SO" ] && [ -z "$ANDROID_SO" ]; then
        ok "未提供 .so（快速模式跳过 ABI/体积检查）"
    fi
    if [ "$failed" -ne 0 ]; then
        return 1
    fi
    return 0
}

# ---- 闸 4：运行时快速闸（冷启动、空载 VmRSS、SIGTERM <500ms、W^X 零 rwxp）----
gate_runtime() {
    say "== 闸 4：运行时快速闸 =="
    local core="${CORE_BIN:-}"
    if [ -z "$core" ]; then
        local cand
        for cand in "$REPO_ROOT/core/target/release/bin/main" "$REPO_ROOT/core/target/release/clashiccore" "$REPO_ROOT/core/target/release/bin/clashiccore"; do
            if [ -f "$cand" ] && [ -x "$cand" ]; then core="$cand"; break; fi
        done
    fi
    if [ -z "$core" ] && [ -d "$REPO_ROOT/core/target" ]; then
        core="$(find "$REPO_ROOT/core/target" -type f -name main -perm -u+x 2>/dev/null | head -n1 || true)"
    fi
    if [ -z "$core" ] || [ ! -x "$core" ]; then
        if [ "$MODE" = "full" ]; then
            fail "未找到 clashic-core 可执行文件（用 CORE_BIN 指定）"
            return 1
        fi
        say "  [SKIP] 未找到 clashic-core 可执行文件（用 CORE_BIN 指定后可跑运行时闸）"
        return 0
    fi
    local mixed_port="${GUARDRAILS_MIXED_PORT:-27896}"
    local ctrl_port="${GUARDRAILS_CONTROLLER_PORT:-29098}"
    local rss_max_mb="${GUARDRAILS_IDLE_RSS_MAX_MB:-256}"
    local cold_max_ms="${GUARDRAILS_COLD_START_MS_MAX:-5000}"
    local exit_max_ms="${GUARDRAILS_EXIT_MS_MAX:-500}"

    port_in_use() {
        ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$1\$"
    }
    if port_in_use "$mixed_port" || port_in_use "$ctrl_port"; then
        fail "测试端口已被占用（mixed=${mixed_port} controller=${ctrl_port}），拒绝打扰既有进程"
        return 1
    fi
    local run_dir="$TMP_DIR/runtime"
    mkdir -p "$run_dir"
    local cfg="$run_dir/config.yaml"
    cat >"$cfg" <<EOF
mixed-port: ${mixed_port}
allow-lan: false
bind-address: 127.0.0.1
mode: rule
log-level: warning
external-controller: 127.0.0.1:${ctrl_port}
secret: ""
proxies: []
proxy-groups: []
rules:
  - MATCH,DIRECT
EOF
    local log="$run_dir/core.log"
    local start_ns end_ns
    start_ns="$(date +%s%N)"
    "$core" --standalone "$cfg" >"$log" 2>&1 &
    RUNTIME_PID=$!
    local ready=0 i code
    for i in $(seq 1 500); do
        if [ ! -d "/proc/$RUNTIME_PID" ]; then
            break
        fi
        code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 1 "http://127.0.0.1:${ctrl_port}/version" 2>/dev/null || true)"
        if [ "$code" = "200" ]; then
            ready=1
            break
        fi
        sleep 0.01
    done
    end_ns="$(date +%s%N)"
    local cold_ms=$(( (end_ns - start_ns) / 1000000 ))
    if [ "$ready" -ne 1 ]; then
        fail "冷启动失败：5s 内 /version 未返回 200（日志见 $log）"
        sed -n '1,20p' "$log" | sed 's/^/      /' || true
        return 1
    fi
    if [ "$cold_ms" -gt "$cold_max_ms" ]; then
        fail "冷启动 ${cold_ms} ms 超过上限 ${cold_max_ms} ms"
    else
        ok "冷启动到首个 /version 200：${cold_ms} ms（上限 ${cold_max_ms} ms）"
    fi

    sleep 1
    local rss_kb hwm_kb threads
    rss_kb="$(awk '/^VmRSS:/{print $2}' "/proc/$RUNTIME_PID/status" 2>/dev/null || echo 0)"
    hwm_kb="$(awk '/^VmHWM:/{print $2}' "/proc/$RUNTIME_PID/status" 2>/dev/null || echo 0)"
    threads="$(awk '/^Threads:/{print $2}' "/proc/$RUNTIME_PID/status" 2>/dev/null || echo 0)"
    if [ "${rss_kb:-0}" -gt $((rss_max_mb * 1024)) ]; then
        fail "空载 VmRSS=${rss_kb} kB 超过上限 ${rss_max_mb} MiB"
    else
        ok "空载 VmRSS=${rss_kb} kB（$(awk -v k="${rss_kb:-0}" 'BEGIN{printf "%.1f", k/1024}') MiB，上限 ${rss_max_mb} MiB）VmHWM=${hwm_kb} kB Threads=${threads}"
    fi
    local wx_cnt
    wx_cnt="$(awk 'NR>1 && $2 ~ /rwxp/ {c++} END{print c+0}' "/proc/$RUNTIME_PID/maps" 2>/dev/null || echo 0)"
    if [ "${wx_cnt:-0}" -ne 0 ]; then
        fail "W^X 违规：发现 ${wx_cnt} 个 rwxp 映射"
    else
        ok "W^X：rwxp 映射数=0"
    fi

    local t0 t1 rc exited=0 state
    t0="$(date +%s%N)"
    kill -TERM "$RUNTIME_PID" 2>/dev/null || true
    for i in $(seq 1 1000); do
        if [ ! -r "/proc/$RUNTIME_PID/stat" ]; then
            exited=1
            break
        fi
        state="$(awk '{print $3}' "/proc/$RUNTIME_PID/stat" 2>/dev/null || echo "")"
        if [ "$state" = "Z" ]; then
            exited=1
            break
        fi
        sleep 0.002
    done
    if [ "$exited" -ne 1 ]; then
        kill -KILL "$RUNTIME_PID" 2>/dev/null || true
    fi
    set +e
    wait "$RUNTIME_PID" 2>/dev/null
    rc=$?
    set -e
    t1="$(date +%s%N)"
    local exit_ms=$(( (t1 - t0) / 1000000 ))
    RUNTIME_PID=""
    if [ "$exited" -ne 1 ]; then
        fail "SIGTERM 后 2s 内未退出（已 KILL）"
    elif [ "$rc" -ne 0 ]; then
        fail "SIGTERM 后退出码=${rc}（期望 0，耗时 ${exit_ms} ms）"
    elif [ "$exit_ms" -gt "$exit_max_ms" ]; then
        fail "SIGTERM 优雅退出耗时 ${exit_ms} ms 超过 ${exit_max_ms} ms"
    else
        ok "SIGTERM → 退出码 0，耗时 ${exit_ms} ms（上限 ${exit_max_ms} ms）"
    fi
    local wait_ms=0
    while port_in_use "$mixed_port" || port_in_use "$ctrl_port"; do
        if [ "$wait_ms" -ge 2000 ]; then
            fail "退出后测试端口仍未释放（mixed=${mixed_port} controller=${ctrl_port}）"
            return 1
        fi
        sleep 0.02
        wait_ms=$((wait_ms + 20))
    done
    return 0
}

# ---- 主流程 ----
say "mutsumi-guardrails: mode=${MODE} repo=${REPO_ROOT}"
GATE_FAILED=0
if ! gate_static; then GATE_FAILED=$((GATE_FAILED + 1)); fi

if [ "$MODE" = "full" ] || [ "${GUARDRAILS_RUN_TESTS:-0}" = "1" ]; then
    if ! gate_unit_tests; then GATE_FAILED=$((GATE_FAILED + 1)); fi
else
    say "== 闸 2：串行单测 =="
    say "  [SKIP] --quick 不跑单测（--full 或 GUARDRAILS_RUN_TESTS=1 启用）"
fi

if [ "$MODE" = "full" ] || [ -n "$OHOS_SO" ] || [ -n "$ANDROID_SO" ]; then
    if [ "$MODE" = "full" ] && [ -z "$OHOS_SO" ] && [ -z "$ANDROID_SO" ]; then
        say "== 闸 3：ABI 与体积 =="
        fail "--full 需要提供 --ohos-so / --android-so（或 GUARDRAILS_OHOS_SO / GUARDRAILS_ANDROID_SO）"
        GATE_FAILED=$((GATE_FAILED + 1))
    else
        if ! gate_abi; then GATE_FAILED=$((GATE_FAILED + 1)); fi
    fi
else
    say "== 闸 3：ABI 与体积 =="
    say "  [SKIP] --quick 未传入 .so（--full 或 --ohos-so/--android-so 启用）"
fi

if ! gate_runtime; then GATE_FAILED=$((GATE_FAILED + 1)); fi

say "== 汇总 =="
if [ "$GATE_FAILED" -ne 0 ] || [ "$FAIL_COUNT" -ne 0 ]; then
    say "GUARDRAILS: FAIL（失败闸=${GATE_FAILED}，失败项=${FAIL_COUNT}，告警=${WARN_COUNT}）"
    exit 1
fi
say "GUARDRAILS: OK（mode=${MODE}，失败项=0，告警=${WARN_COUNT}）"
exit 0
