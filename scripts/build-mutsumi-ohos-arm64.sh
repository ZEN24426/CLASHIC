#!/usr/bin/env bash
# Build OHOS arm64 libclashic_core.so (C ABI wrapper over mortis_ctl.embed) with cjc 1.2.1.
#
# Environment:
#   CLASHIC_ROOT          default: parent directory of scripts/
#   MUTSUMI_SRC           default: $CLASHIC_ROOT/mutsumi
#   CANGJIE_OHOS_ROOT     required (or DEVECO_OH_CANGJIE_ROOT): cangjie OHOS SDK root containing envsetup.sh
#   DEVECO_OH_NATIVE_HOME required: OHOS native SDK root (llvm/bin, sysroot)
#   OHOS_CRT_DIR          default: $DEVECO_OH_NATIVE_HOME/sysroot/usr/lib/aarch64-linux-ohos
#   OPENSSL_OHOS_DIR      required: prefix containing lib/{libquictlsbridge.so,libssl.so.4,libcrypto.so.4}
#   OUT_SO                required: destination path for libclashic_core.so
#   BUILD_ROOT            default: mktemp dir (removed on exit unless KEEP_BUILD_ROOT=1)
#   MUTSUMI_STD_MODE      default: dy-std (or static-std)
#   MUTSUMI_OPT_FLAGS     default: -O2 --lto=thin -s
#   MUTSUMI_LINK_FLAGS    default: --gc-sections -Bsymbolic
#   MUTSUMI_VERSION_SCRIPT  default: $SCRIPT_DIR/mutsumi-embed.map (set empty to disable --version-script)
#   MUTSUMI_DISABLE_REFLECT  default: 1 (set to 0 to omit --disable-reflection)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/build-abi-matrix.env
source "$SCRIPT_DIR/build-abi-matrix.env"
CLASHIC_ROOT="${CLASHIC_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
MUTSUMI_SRC="${MUTSUMI_SRC:-$CLASHIC_ROOT/mutsumi}"
CANGJIE_OHOS_ROOT="${CANGJIE_OHOS_ROOT:-${DEVECO_OH_CANGJIE_ROOT:-}}"
OHOS_NATIVE="${DEVECO_OH_NATIVE_HOME:-}"
OPENSSL_OHOS_DIR="${OPENSSL_OHOS_DIR:?Set OPENSSL_OHOS_DIR to slim OpenSSL+bridge prefix}"
OUT_SO="${OUT_SO:?Set OUT_SO to target libclashic_core.so path}"

[ -n "$CANGJIE_OHOS_ROOT" ] || { echo "ERROR: CANGJIE_OHOS_ROOT is required" >&2; exit 1; }
[ -n "$OHOS_NATIVE" ] || { echo "ERROR: DEVECO_OH_NATIVE_HOME is required" >&2; exit 1; }

OHOS_CRT_DIR="${OHOS_CRT_DIR:-$OHOS_NATIVE/sysroot/usr/lib/aarch64-linux-ohos}"
BUILD_ROOT="${BUILD_ROOT:-$(mktemp -d "${TMPDIR:-/tmp}/mutsumi-ohos-build.XXXXXX")}"
MUTSUMI_STD_MODE="${MUTSUMI_STD_MODE:-$OHOS_DEFAULT_STD_MODE}"
MUTSUMI_OPT_FLAGS="${MUTSUMI_OPT_FLAGS:--O2 --lto=thin -s}"
MUTSUMI_LINK_FLAGS="${MUTSUMI_LINK_FLAGS:---gc-sections -Bsymbolic}"
MUTSUMI_VERSION_SCRIPT="${MUTSUMI_VERSION_SCRIPT-$SCRIPT_DIR/mutsumi-embed.map}"
if [ -n "$MUTSUMI_VERSION_SCRIPT" ]; then
    [ -f "$MUTSUMI_VERSION_SCRIPT" ] || { echo "ERROR: missing version script: $MUTSUMI_VERSION_SCRIPT" >&2; exit 1; }
    MUTSUMI_LINK_FLAGS="$MUTSUMI_LINK_FLAGS --version-script=$MUTSUMI_VERSION_SCRIPT"
fi
MUTSUMI_DISABLE_REFLECT="${MUTSUMI_DISABLE_REFLECT:-$MUTSUMI_DEFAULT_DISABLE_REFLECT}"
MUTSUMI_REFLECT_FLAGS=""
if [ "$MUTSUMI_DISABLE_REFLECT" = "1" ]; then
    MUTSUMI_REFLECT_FLAGS="--disable-reflection"
fi
KEEP_BUILD_ROOT="${KEEP_BUILD_ROOT:-0}"

LLVM_HOME="$OHOS_NATIVE/llvm"
LLVM_BIN="$LLVM_HOME/bin"
SYSROOT="$OHOS_NATIVE/sysroot"

cleanup() {
    if [ "$KEEP_BUILD_ROOT" != "1" ]; then
        rm -rf "$BUILD_ROOT"
    fi
}
trap cleanup EXIT

for req in \
    "$MUTSUMI_SRC/modules" \
    "$MUTSUMI_SRC/cjpm.toml" \
    "$CANGJIE_OHOS_ROOT/envsetup.sh" \
    "$LLVM_BIN/clang" \
    "$LLVM_BIN/llvm-nm" \
    "$LLVM_BIN/llvm-readelf" \
    "$OPENSSL_OHOS_DIR/lib/libquictlsbridge.so" \
    "$OPENSSL_OHOS_DIR/lib/libssl.so.4" \
    "$OPENSSL_OHOS_DIR/lib/libcrypto.so.4"; do
    if [ ! -e "$req" ]; then
        echo "ERROR: missing required path: $req" >&2
        exit 1
    fi
done

echo "[1/4] Staging mutsumi sources into $BUILD_ROOT/src"
rm -rf "$BUILD_ROOT"
mkdir -p "$BUILD_ROOT/src/mutsumi_so/src"
cp -a "$MUTSUMI_SRC/modules" "$BUILD_ROOT/src/modules"
cp -a "$MUTSUMI_SRC/cjpm.toml" "$BUILD_ROOT/src/cjpm.toml"
if [ -f "$MUTSUMI_SRC/cjpm.lock" ]; then
    cp -a "$MUTSUMI_SRC/cjpm.lock" "$BUILD_ROOT/src/cjpm.lock"
fi

cat > "$BUILD_ROOT/src/mutsumi_so/cjpm.toml" <<EOF
[package]
cjc-version = "1.2.1"
name = "mutsumi_so"
description = "OHOS arm64 shared library wrapper for mutsumi"
version = "1.0.0"
output-type = "dynamic"

[dependencies]
raana_pal = { path = "../modules/raana/pal" }
raana_clash = { path = "../modules/raana/clash" }
mortis_ctl = { path = "../modules/mortis/ctl" }
mutsumi_base = { path = "../modules/mutsumi/base" }
mutsumi_core = { path = "../modules/mutsumi/core" }
mutsumi_outbound = { path = "../modules/mutsumi/outbound" }
mutsumi_inbound = { path = "../modules/mutsumi/inbound" }
mutsumi_proto = { path = "../modules/mutsumi/proto" }
mutsumi_schema = { path = "../modules/mutsumi/schema" }
mutsumi_contract = { path = "../modules/mutsumi/contract" }
mutsumi_log = { path = "../modules/mutsumi/log" }

[target.aarch64-linux-ohos]
compile-option = "$MUTSUMI_OPT_FLAGS ${MUTSUMI_REFLECT_FLAGS:+$MUTSUMI_REFLECT_FLAGS }--$MUTSUMI_STD_MODE --sysroot=$SYSROOT -B $OHOS_CRT_DIR"
link-option = "-L$SYSROOT/usr/lib/aarch64-linux-ohos -L$LLVM_HOME/lib/aarch64-linux-ohos -L$LLVM_HOME/lib/clang/15.0.4/lib/aarch64-linux-ohos -L$OPENSSL_OHOS_DIR/lib -lquictlsbridge -lssl -lcrypto -ldl -lm $MUTSUMI_LINK_FLAGS"
EOF

if [ "$MUTSUMI_DISABLE_REFLECT" = "1" ]; then
    python3 - "$BUILD_ROOT/src/modules" "aarch64-linux-ohos" <<'PY'
import glob
import os
import sys

modules_root, triple = sys.argv[1], sys.argv[2]
target_header = f"[target.{triple}]"
for path in glob.glob(os.path.join(modules_root, "**", "cjpm.toml"), recursive=True):
    lines = open(path).read().splitlines()
    out = []
    in_target = False
    found_target = False
    found_co = False

    for line in lines:
        if line.startswith("["):
            if in_target and not found_co:
                out.append('compile-option = "--disable-reflection"')
            in_target = False
            found_co = False
            if line == target_header:
                in_target = True
                found_target = True
        if in_target and line.startswith("compile-option") and not line.startswith("#"):
            found_co = True
            if "--disable-reflection" not in line:
                line = line.rstrip('"') + ' --disable-reflection"'
        out.append(line)
    if in_target and not found_co:
        out.append('compile-option = "--disable-reflection"')
    if not found_target:
        if out and out[-1] != "":
            out.append("")
        out.append(target_header)
        out.append('compile-option = "--disable-reflection"')
    with open(path, "w") as f:
        f.write("\n".join(out) + "\n")
PY
fi

cat > "$BUILD_ROOT/src/mutsumi_so/src/mutsumi_so.cj" <<'EOF'
package mutsumi_so

import mortis_ctl.embed.*

public func mutsumiSoKeep(): Unit {
    let _ = mutsumi_cj_create
    let _ = mutsumi_cj_start
    let _ = mutsumi_cj_reload
    let _ = mutsumi_cj_stop
    let _ = mutsumi_cj_destroy
    let _ = mutsumi_cj_attach_tun_fd
    let _ = mutsumi_cj_push_packet
    let _ = mutsumi_cj_on_network_changed
    let _ = mutsumi_cj_status_json
    let _ = mutsumi_cj_free_str
    let _ = mutsumi_cj_set_dns_servers
}
EOF

echo "[2/4] Cross-compiling aarch64-linux-ohos libclashic_core.so ($MUTSUMI_STD_MODE, $MUTSUMI_OPT_FLAGS)"
# 宿主仓颉环境会经 CANGJIE_HOME/LIBRARY_PATH/LD_LIBRARY_PATH 串库（且 envsetup.sh 在
# CANGJIE_HOME 已设而 LD_LIBRARY_PATH 未设时，set -u 会报 unbound variable）⇒ 加载前清空三变量。
unset CANGJIE_HOME LIBRARY_PATH LD_LIBRARY_PATH
# shellcheck source=/dev/null
source "$CANGJIE_OHOS_ROOT/envsetup.sh"
export PATH="$LLVM_BIN:$PATH"

(
    cd "$BUILD_ROOT/src/mutsumi_so"
    cjpm build --target=aarch64-linux-ohos
)

SO_PATH="$(find "$BUILD_ROOT/src/mutsumi_so/target" -name "libmutsumi_so.so" -type f | head -n 1)"
if [ -z "$SO_PATH" ] || [ ! -f "$SO_PATH" ]; then
    echo "ERROR: libmutsumi_so.so not produced" >&2
    exit 1
fi

echo "[3/4] Verifying C ABI exports and DT_NEEDED"
NM_OUT="$("$LLVM_BIN/llvm-nm" -D --defined-only "$SO_PATH")"
MUTSUMI_CJ_COUNT="$(printf '%s\n' "$NM_OUT" | grep -c " T mutsumi_cj_" || true)"
DT_NEEDED="$("$LLVM_BIN/llvm-readelf" -dW "$SO_PATH" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')"
STD_NEEDED_COUNT="$(printf '%s\n' "$DT_NEEDED" | grep -c '^libcangjie-std' || true)"
SSL_NEEDED_COUNT="$(printf '%s\n' "$DT_NEEDED" | grep -Ec '^lib(ssl|crypto)\.so\.4$' || true)"
BRIDGE_NEEDED_COUNT="$(printf '%s\n' "$DT_NEEDED" | grep -c '^libquictlsbridge\.so$' || true)"
REFLECT_NEEDED_COUNT="$(printf '%s\n' "$DT_NEEDED" | grep -c '^libcangjie-std-reflect\.so' || true)"
PROCESS_NEEDED_COUNT="$(printf '%s\n' "$DT_NEEDED" | grep -c '^libcangjie-std-process\.so' || true)"
REGEX_NEEDED_COUNT="$(printf '%s\n' "$DT_NEEDED" | grep -Ec 'libcangjie-std-regex|libpcre2' || true)"

echo "MUTSUMI_CJ_COUNT=$MUTSUMI_CJ_COUNT"
echo "STD_NEEDED_COUNT=$STD_NEEDED_COUNT"
echo "SSL_NEEDED_COUNT=$SSL_NEEDED_COUNT"
echo "BRIDGE_NEEDED_COUNT=$BRIDGE_NEEDED_COUNT"
echo "REFLECT_NEEDED_COUNT=$REFLECT_NEEDED_COUNT"
echo "PROCESS_NEEDED_COUNT=$PROCESS_NEEDED_COUNT"
echo "REGEX_NEEDED_COUNT=$REGEX_NEEDED_COUNT"

if [ "$MUTSUMI_CJ_COUNT" -ne "$MUTSUMI_EXPECTED_CABI_COUNT" ] || [ "$SSL_NEEDED_COUNT" -ne 2 ] || [ "$BRIDGE_NEEDED_COUNT" -ne 1 ] || [ "$PROCESS_NEEDED_COUNT" -ne 0 ] || [ "$REGEX_NEEDED_COUNT" -ne 0 ]; then
    echo "ERROR: verification gate failed!" >&2
    exit 1
fi
if [ "$MUTSUMI_STD_MODE" = "static-std" ] && [ "$STD_NEEDED_COUNT" -ne 0 ]; then
    echo "ERROR: static-std still has $STD_NEEDED_COUNT libcangjie-std DT_NEEDED" >&2
    exit 1
fi
if [ "$MUTSUMI_DISABLE_REFLECT" = "1" ] && [ "$REFLECT_NEEDED_COUNT" -ne 0 ]; then
    echo "ERROR: --disable-reflection still has $REFLECT_NEEDED_COUNT libcangjie-std-reflect DT_NEEDED" >&2
    exit 1
fi

echo "[4/4] Installing to $OUT_SO"
mkdir -p "$(dirname "$OUT_SO")"
cp -f "$SO_PATH" "$OUT_SO"
SIZE="$(stat -c%s "$OUT_SO")"
SHA="$(sha256sum "$OUT_SO" | awk '{print $1}')"
echo "OUT_SO=$OUT_SO"
echo "SIZE_BYTES=$SIZE"
echo "SHA256=$SHA"
