#!/usr/bin/env bash
# Build 16KB-aligned Android arm64 libmutsumi.so from CLASHIC/mutsumi three-family layout.
# Does NOT rebuild OpenSSL or modify the source repository.
#
# Environment overrides:
#   CLASHIC_ROOT          default: parent directory of scripts/
#   MUTSUMI_SRC           default: $CLASHIC_ROOT/mutsumi
#   CANGJIE_ANDROID_ROOT  default: /home/antigravity/toolchain/android-arm64/cangjie-android/cangjie
#   ANDROID_NDK_ROOT      default: /opt/android-sdk/ndk/27.3.13750724
#   ANDROID_API           default: 31
#   DEPS_LIB_DIR          default: /home/antigravity/toolchain/android-arm64/deps/lib
#   OUT_SO                default: $DEPS_LIB_DIR/libmutsumi.so
#   BUILD_ROOT            default: /tmp/mutsumi-android-rebuild
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLASHIC_ROOT="${CLASHIC_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
MUTSUMI_SRC="${MUTSUMI_SRC:-$CLASHIC_ROOT/mutsumi}"
CANGJIE_ANDROID_ROOT="${CANGJIE_ANDROID_ROOT:-/home/antigravity/toolchain/android-arm64/cangjie-android/cangjie}"
ANDROID_NDK_ROOT="${ANDROID_NDK_ROOT:-/opt/android-sdk/ndk/27.3.13750724}"
ANDROID_API="${ANDROID_API:-31}"
DEPS_LIB_DIR="${DEPS_LIB_DIR:-/home/antigravity/toolchain/android-arm64/deps/lib}"
OUT_SO="${OUT_SO:-$DEPS_LIB_DIR/libmutsumi.so}"
BUILD_ROOT="${BUILD_ROOT:-/tmp/mutsumi-android-rebuild}"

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
    "$DEPS_LIB_DIR/libssl.a" \
    "$DEPS_LIB_DIR/libcrypto.a"; do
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
compile-option = "-O2 --sysroot=${NDK_SYSROOT} -B ${NDK_BIN}"
link-option = "-L${DEPS_LIB_DIR} -lquictlsbridge -lssl -lcrypto -ldl -lm -z max-page-size=16384 -Bsymbolic --exclude-libs=libssl.a,libcrypto.a"
EOF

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

echo "[3/4] Verifying 16KB LOAD alignment, C ABI exports, and OpenSSL isolation"
NON_16K_LOAD="$("$READELF" -l "$SO_PATH" | awk '/LOAD/{if ($NF != "0x4000") print}' | wc -l)"
MUTSUMI_CJ_COUNT="$("$NM" -D --defined-only "$SO_PATH" | grep -c " T mutsumi_cj_" || true)"
OPENSSL_SYM_RE=" (T|D|B|R|W) (SSL_|TLS_|EVP_|CRYPTO_|BIO_|X509_|PEM_|OPENSSL_|ERR_|BN_|EC_|RSA_|AES_|SHA)"
OPENSSL_LEAK_COUNT="$("$NM" -D --defined-only "$SO_PATH" | grep -Ec "$OPENSSL_SYM_RE" || true)"
UNDEF_OPENSSL_COUNT="$("$NM" -D -u "$SO_PATH" | grep -Ec " (SSL_|TLS_|EVP_|CRYPTO_|BIO_|X509_|PEM_|OPENSSL_|ERR_|BN_|EC_|RSA_|AES_|SHA)" || true)"

echo "NON_16K_LOAD=$NON_16K_LOAD"
echo "MUTSUMI_CJ_COUNT=$MUTSUMI_CJ_COUNT"
echo "OPENSSL_LEAK_COUNT=$OPENSSL_LEAK_COUNT"
echo "UNDEF_OPENSSL_COUNT=$UNDEF_OPENSSL_COUNT"

if [ "$NON_16K_LOAD" -ne 0 ] || [ "$MUTSUMI_CJ_COUNT" -ne 11 ] || [ "$OPENSSL_LEAK_COUNT" -ne 0 ] || [ "$UNDEF_OPENSSL_COUNT" -ne 0 ]; then
    echo "ERROR: verification gate failed!" >&2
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
