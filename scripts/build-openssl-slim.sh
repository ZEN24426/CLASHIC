#!/usr/bin/env bash
# Build slim OpenSSL 4.0.0 shared+static libraries and quic_tls_bridge for OHOS or Android arm64.
#
# Usage:
#   PLATFORM=ohos|android OPENSSL_SRC_DIR=<openssl-4.0.0-src> OPENSSL_SLIM_OUT=<out-dir> \
#     [DEVECO_OH_NATIVE_HOME=<ohos-native-sdk> | ANDROID_NDK_ROOT=<ndk>] \
#     [ANDROID_API=31] [JOBS=8] [OPENSSL_EXTRA_NO_OPTS="..."] \
#     ./scripts/build-openssl-slim.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLASHIC_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

PLATFORM="${PLATFORM:?PLATFORM must be ohos or android}"
OPENSSL_SRC_DIR="${OPENSSL_SRC_DIR:?OPENSSL_SRC_DIR is required (OpenSSL 4.0.0 source dir)}"
OPENSSL_SLIM_OUT="${OPENSSL_SLIM_OUT:?OPENSSL_SLIM_OUT is required (output prefix dir)}"
OPENSSL_SLIM_WORK="${OPENSSL_SLIM_WORK:-${TMPDIR:-/tmp}/openssl-slim-build-$PLATFORM}"
BRIDGE_SRC="${BRIDGE_SRC:-$CLASHIC_ROOT/third_party/quictls/quic_tls_bridge.c}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 8)}"
ANDROID_API="${ANDROID_API:-31}"
MAKE_BIN="${MAKE:-$(command -v make || true)}"
if [ -z "$MAKE_BIN" ] && [ -n "${ANDROID_NDK_ROOT:-}" ] && [ -x "$ANDROID_NDK_ROOT/prebuilt/linux-x86_64/bin/make" ]; then
    MAKE_BIN="$ANDROID_NDK_ROOT/prebuilt/linux-x86_64/bin/make"
fi
[ -n "$MAKE_BIN" ] || { echo "ERROR: GNU make not found; pass MAKE=<path-to-make>" >&2; exit 1; }

# Deprecated APIs are disabled: AES/hostname verification all go through non-deprecated EVP/X509 APIs.
NO_OPTS="${OPENSSL_NO_OPTS:-no-deprecated no-legacy no-tests no-apps no-docs no-cms no-ocsp no-ts no-srp no-engine no-dso no-comp no-gost no-aria no-bf no-blake2 no-camellia no-cast no-idea no-md2 no-md4 no-mdc2 no-rc2 no-rc4 no-rc5 no-rmd160 no-seed no-sm2 no-sm3 no-sm4 no-whirlpool no-siphash no-scrypt no-psk no-ssl3 no-tls1 no-tls1_1 no-dsa no-ec2m no-ct no-nextprotoneg no-rfc3779 no-filenames no-ui-console no-async}"

[ -f "$OPENSSL_SRC_DIR/Configure" ] || { echo "ERROR: missing $OPENSSL_SRC_DIR/Configure" >&2; exit 1; }
OPENSSL_SRC_DIR="$(cd "$OPENSSL_SRC_DIR" && pwd)"
BRIDGE_SRC="$(cd "$(dirname "$BRIDGE_SRC")" && pwd)/$(basename "$BRIDGE_SRC")"
[ -f "$BRIDGE_SRC" ] || { echo "ERROR: missing $BRIDGE_SRC" >&2; exit 1; }

rm -rf "$OPENSSL_SLIM_WORK" "$OPENSSL_SLIM_OUT"
mkdir -p "$OPENSSL_SLIM_WORK/build" "$OPENSSL_SLIM_OUT"

cd "$OPENSSL_SLIM_WORK/build"
if [ "$PLATFORM" = "ohos" ]; then
    OHOS_NATIVE="${DEVECO_OH_NATIVE_HOME:-${OHOS_NATIVE_HOME:-}}"
    [ -n "$OHOS_NATIVE" ] || { echo "ERROR: DEVECO_OH_NATIVE_HOME is required for ohos" >&2; exit 1; }
    LLVM_BIN="$OHOS_NATIVE/llvm/bin"
    SYSROOT="$OHOS_NATIVE/sysroot"
    "$LLVM_BIN/clang" --version | head -1
    "$OPENSSL_SRC_DIR/Configure" linux-aarch64 \
        CC="$LLVM_BIN/clang --target=aarch64-linux-ohos --sysroot=$SYSROOT" \
        AR="$LLVM_BIN/llvm-ar" RANLIB="$LLVM_BIN/llvm-ranlib" \
        --prefix="$OPENSSL_SLIM_OUT" --openssldir="$OPENSSL_SLIM_OUT/ssl" \
        shared CFLAGS="-Os -ffunction-sections -fdata-sections" \
        LDFLAGS="-Wl,--gc-sections" \
        $NO_OPTS ${OPENSSL_EXTRA_NO_OPTS:-}
    "$MAKE_BIN" -j"$JOBS" build_libs
    "$MAKE_BIN" install_sw
    STRIP="$LLVM_BIN/llvm-strip"
    NM="$LLVM_BIN/llvm-nm"
    READELF="$LLVM_BIN/llvm-readelf"
    "$STRIP" "$OPENSSL_SLIM_OUT/lib/libssl.so.4" "$OPENSSL_SLIM_OUT/lib/libcrypto.so.4"
    "$LLVM_BIN/clang" --target=aarch64-linux-ohos --sysroot="$SYSROOT" \
        -O2 -fPIC -shared -Wall -Wextra -Werror \
        -I"$OPENSSL_SLIM_OUT/include" "$BRIDGE_SRC" \
        -L"$OPENSSL_SLIM_OUT/lib" -lssl -lcrypto \
        -Wl,-rpath,\$ORIGIN \
        -o "$OPENSSL_SLIM_OUT/lib/libquictlsbridge.so"
    "$STRIP" "$OPENSSL_SLIM_OUT/lib/libquictlsbridge.so"
elif [ "$PLATFORM" = "android" ]; then
    NDK="${ANDROID_NDK_ROOT:-}"
    [ -n "$NDK" ] || { echo "ERROR: ANDROID_NDK_ROOT is required for android" >&2; exit 1; }
    NDK_BIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
    export PATH="$NDK_BIN:$PATH"
    "$NDK_BIN/aarch64-linux-android${ANDROID_API}-clang" --version | head -1
    ANDROID_NDK_ROOT="$NDK" "$OPENSSL_SRC_DIR/Configure" android-arm64 \
        --prefix="$OPENSSL_SLIM_OUT" --openssldir="$OPENSSL_SLIM_OUT/ssl" \
        shared CFLAGS="-Os -ffunction-sections -fdata-sections" \
        LDFLAGS="-Wl,--gc-sections -Wl,-z,max-page-size=16384" \
        $NO_OPTS ${OPENSSL_EXTRA_NO_OPTS:-}
    "$MAKE_BIN" -j"$JOBS" build_libs
    "$MAKE_BIN" install_sw
    STRIP="$NDK_BIN/llvm-strip"
    NM="$NDK_BIN/llvm-nm"
    READELF="$NDK_BIN/llvm-readelf"
    "$STRIP" "$OPENSSL_SLIM_OUT/lib/libssl.so" "$OPENSSL_SLIM_OUT/lib/libcrypto.so"
    "$NDK_BIN/aarch64-linux-android${ANDROID_API}-clang" \
        -O2 -fPIC -shared -Wall -Wextra -Werror \
        -I"$OPENSSL_SLIM_OUT/include" "$BRIDGE_SRC" \
        -L"$OPENSSL_SLIM_OUT/lib" -lssl -lcrypto -ldl \
        -Wl,-z,max-page-size=16384 \
        -o "$OPENSSL_SLIM_OUT/lib/libquictlsbridge.so"
    "$STRIP" "$OPENSSL_SLIM_OUT/lib/libquictlsbridge.so"
else
    echo "ERROR: PLATFORM must be ohos or android" >&2
    exit 1
fi

QH_COUNT="$("$NM" -D --defined-only "$OPENSSL_SLIM_OUT/lib/libquictlsbridge.so" | awk '$3 ~ /^qh_tls_/ && $2=="T" {n++} END {print n+0}')"
[ "$QH_COUNT" = "16" ] || { echo "ERROR: bridge exported $QH_COUNT qh_tls_* (want 16)" >&2; exit 1; }

if [ "$PLATFORM" = "android" ]; then
    for so in "$OPENSSL_SLIM_OUT/lib/libssl.so" "$OPENSSL_SLIM_OUT/lib/libcrypto.so" "$OPENSSL_SLIM_OUT/lib/libquictlsbridge.so"; do
        non16k="$("$READELF" -l "$so" | awk '/LOAD/{if ($NF != "0x4000") c++} END {print c+0}')"
        [ "$non16k" = "0" ] || { echo "ERROR: NON_16K_LOAD=$non16k on $so" >&2; exit 1; }
    done
fi

echo "OPENSSL_SLIM_OK platform=$PLATFORM out=$OPENSSL_SLIM_OUT"
ls -l "$OPENSSL_SLIM_OUT/lib/"libssl.* "$OPENSSL_SLIM_OUT/lib/"libcrypto.* "$OPENSSL_SLIM_OUT/lib/libquictlsbridge.so"
