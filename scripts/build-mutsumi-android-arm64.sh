#!/usr/bin/env bash
# Build 16KB-aligned Android arm64 libmutsumi.so from CLASHIC/mutsumi three-family layout.
# Does NOT rebuild OpenSSL or modify the source repository.
#
# Environment overrides:
#   CLASHIC_ROOT          default: parent directory of scripts/
#   MUTSUMI_SRC           default: $CLASHIC_ROOT/mutsumi
#   CANGJIE_ANDROID_ROOT  default: $TOOLCHAIN_ROOT/cangjie-android-1.2.1/cangjie (TOOLCHAIN_ROOT must be set)
#   ANDROID_NDK_ROOT      default: $ANDROID_HOME/ndk/27.3.13750724
#   ANDROID_API           default: 31
#   DEPS_LIB_DIR          required: dir with libquictlsbridge.so, libssl.so, libcrypto.so
#   OUT_SO                default: $DEPS_LIB_DIR/libmutsumi.so
#   BUILD_ROOT            default: mktemp dir (removed on exit)
#   MUTSUMI_STD_MODE      default: $ANDROID_DEFAULT_STD_MODE from build-abi-matrix.env (static-std)
#   MUTSUMI_LINK_FLAGS    default: -z max-page-size=16384 -Bsymbolic --gc-sections
#   MUTSUMI_VERSION_SCRIPT  default: $SCRIPT_DIR/mutsumi-embed.map (set empty to disable --version-script)
#   MUTSUMI_DISABLE_REFLECT  default: 1 (set to 0 to omit --disable-reflection)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/build-abi-matrix.env"
CLASHIC_ROOT="${CLASHIC_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
MUTSUMI_SRC="${MUTSUMI_SRC:-$CLASHIC_ROOT/mutsumi}"
TOOLCHAIN_ROOT="${TOOLCHAIN_ROOT:-}"
CANGJIE_ANDROID_ROOT="${CANGJIE_ANDROID_ROOT:-${TOOLCHAIN_ROOT:+$TOOLCHAIN_ROOT/cangjie-android-1.2.1/cangjie}}"
ANDROID_HOME="${ANDROID_HOME:-}"
ANDROID_NDK_ROOT="${ANDROID_NDK_ROOT:-${ANDROID_HOME:+$ANDROID_HOME/ndk/27.3.13750724}}"
ANDROID_API="${ANDROID_API:-31}"
if [ -z "${DEPS_LIB_DIR:-}" ]; then
    for cand in \
        "${OPENSSL_SLIM_ANDROID_LIB:-}" \
        "${TOOLCHAIN_ROOT:+$TOOLCHAIN_ROOT/openssl-slim/android/lib}" \
        "$CLASHIC_ROOT/../toolchain/openssl-slim/android/lib" \
        "$CLASHIC_ROOT/toolchain/openssl-slim/android/lib"; do
        if [ -n "$cand" ] && [ -f "$cand/libquictlsbridge.so" ] && [ -f "$cand/libssl.so" ] && [ -f "$cand/libcrypto.so" ]; then
            DEPS_LIB_DIR="$cand"
            break
        fi
    done
fi
DEPS_LIB_DIR="${DEPS_LIB_DIR:?Set DEPS_LIB_DIR to the dir containing slim libssl.so/libcrypto.so and libquictlsbridge.so}"
OUT_SO="${OUT_SO:-$DEPS_LIB_DIR/libmutsumi.so}"
BUILD_ROOT="${BUILD_ROOT:-$(mktemp -d "${TMPDIR:-/tmp}/mutsumi-android-build.XXXXXX")}"
MUTSUMI_STD_MODE="${MUTSUMI_STD_MODE:-$ANDROID_DEFAULT_STD_MODE}"
MUTSUMI_LINK_FLAGS="${MUTSUMI_LINK_FLAGS:--z max-page-size=16384 -Bsymbolic --gc-sections}"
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

TARGET_TRIPLE="aarch64-linux-android${ANDROID_API}"
NDK_LLVM="$ANDROID_NDK_ROOT/toolchains/llvm/prebuilt/linux-x86_64"
NDK_SYSROOT="$NDK_LLVM/sysroot"
NDK_BIN="$NDK_LLVM/bin"
READELF="$NDK_BIN/llvm-readelf"
NM="$NDK_BIN/llvm-nm"

cleanup() {
    rm -rf "$BUILD_ROOT"
}
trap cleanup EXIT

for req in \
    "$MUTSUMI_SRC/modules" \
    "$MUTSUMI_SRC/cjpm.toml" \
    "$CANGJIE_ANDROID_ROOT/envsetup.sh" \
    "$NDK_SYSROOT" \
    "$READELF" \
    "$NM" \
    "$DEPS_LIB_DIR/libquictlsbridge.so" \
    "$DEPS_LIB_DIR/libssl.so" \
    "$DEPS_LIB_DIR/libcrypto.so"; do
    if [ ! -e "$req" ]; then
        echo "ERROR: missing required path: $req" >&2
        exit 1
    fi
done

echo "[1/4] Staging mutsumi three-family sources into $BUILD_ROOT/src"
rm -rf "$BUILD_ROOT"
mkdir -p "$BUILD_ROOT/src/mutsumi_so/src"
cp -a "$MUTSUMI_SRC/modules" "$BUILD_ROOT/src/modules"
cp -a "$MUTSUMI_SRC/cjpm.toml" "$BUILD_ROOT/src/cjpm.toml"
if [ -f "$MUTSUMI_SRC/cjpm.lock" ]; then
    cp -a "$MUTSUMI_SRC/cjpm.lock" "$BUILD_ROOT/src/cjpm.lock"
fi

cat > "$BUILD_ROOT/src/mutsumi_so/cjpm.toml" << EOF
[package]
cjc-version = "1.2.1"
name = "mutsumi_so"
description = "Android arm64 shared library wrapper for mutsumi"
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

[target.${TARGET_TRIPLE}]
compile-option = "-O2 --${MUTSUMI_STD_MODE} --lto=thin ${MUTSUMI_REFLECT_FLAGS:+$MUTSUMI_REFLECT_FLAGS }-s --sysroot=${NDK_SYSROOT} -B ${NDK_BIN}"
link-option = "-L${DEPS_LIB_DIR} -lquictlsbridge -lssl -lcrypto -ldl -lm $MUTSUMI_LINK_FLAGS"
EOF

if [ "$MUTSUMI_DISABLE_REFLECT" = "1" ]; then
    python3 - "$BUILD_ROOT/src/modules" "$TARGET_TRIPLE" <<'PY'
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

cat > "$BUILD_ROOT/src/mutsumi_so/src/mutsumi_so.cj" << 'EOF'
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

echo "[2/4] Cross-compiling ${TARGET_TRIPLE} libmutsumi_so.so"
# shellcheck source=/dev/null
source "$CANGJIE_ANDROID_ROOT/envsetup.sh"
export PATH="$NDK_BIN:$PATH"
export LIBRARY_PATH="$DEPS_LIB_DIR:${LIBRARY_PATH:-}"

(
    cd "$BUILD_ROOT/src/mutsumi_so"
    cjpm build --target="$TARGET_TRIPLE"
)

SO_PATH="$(find "$BUILD_ROOT/src/mutsumi_so/target" -name "libmutsumi_so.so" | head -n 1)"
if [ -z "$SO_PATH" ] || [ ! -f "$SO_PATH" ]; then
    echo "ERROR: libmutsumi_so.so not produced" >&2
    exit 1
fi

echo "[3/4] Verifying ${ANDROID_EXPECTED_PAGE_SIZE}-byte LOAD alignment, C ABI exports, and OpenSSL isolation"
PAGE_HEX="$(printf '0x%x' "$ANDROID_EXPECTED_PAGE_SIZE")"
NON_16K_LOAD="$("$READELF" -l "$SO_PATH" | awk -v want="$PAGE_HEX" '/LOAD/{if ($NF != want) print}' | wc -l)"
MUTSUMI_CJ_COUNT="$("$NM" -D --defined-only "$SO_PATH" | grep -c " T mutsumi_cj_" || true)"
OPENSSL_SYM_RE=" (T|D|B|R|W) (SSL_|TLS_|EVP_|CRYPTO_|BIO_|X509_|PEM_|OPENSSL_|ERR_|BN_|EC_|RSA_|AES_|SHA)"
OPENSSL_LEAK_COUNT="$("$NM" -D --defined-only "$SO_PATH" | grep -Ec "$OPENSSL_SYM_RE" || true)"
DT_NEEDED="$("$READELF" -dW "$SO_PATH" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')"
OPENSSL_NEEDED_SSL="$(printf '%s\n' "$DT_NEEDED" | grep -c '^libssl\.so$' || true)"
OPENSSL_NEEDED_CRYPTO="$(printf '%s\n' "$DT_NEEDED" | grep -c '^libcrypto\.so$' || true)"
OPENSSL_OTHER_NEEDED="$(printf '%s\n' "$DT_NEEDED" | awk '/^lib(ssl|crypto)/ && !/^lib(ssl|crypto)\.so$/ {n++} END {print n+0}')"
REFLECT_NEEDED_COUNT="$(printf '%s\n' "$DT_NEEDED" | grep -c '^libcangjie-std-reflect\.so' || true)"
PROCESS_NEEDED_COUNT="$(printf '%s\n' "$DT_NEEDED" | grep -c '^libcangjie-std-process\.so' || true)"

echo "NON_16K_LOAD=$NON_16K_LOAD"
echo "MUTSUMI_CJ_COUNT=$MUTSUMI_CJ_COUNT"
echo "OPENSSL_LEAK_COUNT=$OPENSSL_LEAK_COUNT"
echo "OPENSSL_NEEDED_SSL=$OPENSSL_NEEDED_SSL"
echo "OPENSSL_NEEDED_CRYPTO=$OPENSSL_NEEDED_CRYPTO"
echo "OPENSSL_OTHER_NEEDED=$OPENSSL_OTHER_NEEDED"
echo "REFLECT_NEEDED_COUNT=$REFLECT_NEEDED_COUNT"
echo "PROCESS_NEEDED_COUNT=$PROCESS_NEEDED_COUNT"

if [ "$NON_16K_LOAD" -ne 0 ] || [ "$MUTSUMI_CJ_COUNT" -ne "$MUTSUMI_EXPECTED_CABI_COUNT" ] || [ "$OPENSSL_LEAK_COUNT" -ne 0 ] \
    || [ "$PROCESS_NEEDED_COUNT" -ne 0 ] \
    || [ "$OPENSSL_NEEDED_SSL" -ne 1 ] || [ "$OPENSSL_NEEDED_CRYPTO" -ne 1 ] || [ "$OPENSSL_OTHER_NEEDED" -ne 0 ]; then
    echo "ERROR: verification gate failed!" >&2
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
