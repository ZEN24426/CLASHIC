#!/bin/sh
# 校验 QuicTLS C 桥的符号面是否覆盖内核声明的每一个 qh_tls_*（docs/mutsumi-ohos-gaps.md §4）。
#
# 切指内核（改 adapter/kernel.path 或跑 scripts/sync-deps.sh）之后必须复跑本脚本：
# 内核新增/改名一个 qh_tls_* 而桥库没跟着重建，故障形态是运行期 dlsym 取不到符号，
# 而不是编译期报错——所以这里只做集合比对，不做"看起来差不多"的比例判断。
#
# 判定口径：两侧差集必须为空；计数一律现取，不写死上一批的数（任何"15 个"这种字面量都不许进判定行）。
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
KERNEL=${CLASHIC_KERNEL_ROOT:-$(grep -v '^[[:space:]]*#' "$ROOT/adapter/kernel.path" | grep -v '^[[:space:]]*$' | head -1)}
QUIC="$ROOT/third_party/quictls"

die() { printf 'BRIDGE: FATAL %s\n' "$1" >&2; exit 1; }

[ -d "$KERNEL/modules" ] || die "内核根不存在：$KERNEL"
[ -f "$QUIC/quic_tls_bridge.c" ] || die "缺桥源：$QUIC/quic_tls_bridge.c"
[ -f "$QUIC/libquictlsbridge.so" ] || die "缺 host 桥库：$QUIC/libquictlsbridge.so"
[ -f "$QUIC/ohos/libquictlsbridge.so" ] || die "缺 OHOS 桥库：$QUIC/ohos/libquictlsbridge.so"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 声明侧：内核 .cj 里出现过的 qh_tls_* 全集（以 cjc 的 @CImport/符号串为准）
grep -rhoE 'qh_tls_[A-Za-z0-9_]+' "$KERNEL/modules" --include='*.cj' | sort -u > "$tmp/decl"
nd=$(wc -l < "$tmp/decl" | tr -d ' ')
[ "$nd" -gt 0 ] || die "声明侧空集（尺子没抓到任何 qh_tls_*，判定无效）"

# 导出侧：动态符号表里的定义（readelf 跨架构可用，nm 对 aarch64 目标不一定）
dyn_syms() {  # so out
  readelf --dyn-syms -W "$1" 2>/dev/null | awk '$8 ~ /^qh_tls_/ { print $8 }' | sort -u > "$2"
}
arch_of() { readelf -h "$1" 2>/dev/null | awk -F: '/Machine/ { sub(/^[[:space:]]*/, "", $2); print $2 }'; }

dyn_syms "$QUIC/libquictlsbridge.so" "$tmp/host"
dyn_syms "$QUIC/ohos/libquictlsbridge.so" "$tmp/ohos"
nh=$(wc -l < "$tmp/host" | tr -d ' ')
no=$(wc -l < "$tmp/ohos" | tr -d ' ')
[ "$nh" -gt 0 ] || die "host 桥库导出 0 个 qh_tls_*（库是空的或符号被 strip 了）"
[ "$no" -gt 0 ] || die "OHOS 桥库导出 0 个 qh_tls_*（库是空的或符号被 strip 了）"

miss_h=$(comm -23 "$tmp/decl" "$tmp/host" | tee "$tmp/miss_h" | wc -l | tr -d ' ')
miss_o=$(comm -23 "$tmp/decl" "$tmp/ohos" | tee "$tmp/miss_o" | wc -l | tr -d ' ')
if [ "$miss_h" != 0 ] || [ "$miss_o" != 0 ]; then
  printf 'BRIDGE: FATAL 内核声明而桥未导出：host %s 个 / ohos %s 个\n' "$miss_h" "$miss_o" >&2
  sed 's/^/  缺 /' "$tmp/miss_h" "$tmp/miss_o" >&2
  exit 1
fi

# 架构面：两枚库不得互为巧合副本（host=x86_64、ohos=AArch64），否则说明切指后忘了交叉重编
ah=$(arch_of "$QUIC/libquictlsbridge.so")
ao=$(arch_of "$QUIC/ohos/libquictlsbridge.so")
sha_h=$(sha256sum "$QUIC/libquictlsbridge.so" | cut -c1-12)
sha_o=$(sha256sum "$QUIC/ohos/libquictlsbridge.so" | cut -c1-12)
[ "$sha_h" != "$sha_o" ] || die "两枚桥库 sha256 相同（$sha_h）：OHOS 那枚不是交叉编译产物"

echo "BRIDGE: OK 内核根 $KERNEL｜声明 $nd 个 qh_tls_*｜host 导出 $nh（缺 $miss_h，$ah $sha_h）｜ohos 导出 $no（缺 $miss_o，$ao $sha_o）｜桥源 $(wc -l < "$QUIC/quic_tls_bridge.c" | tr -d ' ') 行"
