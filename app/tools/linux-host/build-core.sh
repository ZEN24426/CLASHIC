#!/bin/sh
# 构建 CLASHIC Linux 内核宿主（core/，仓颉实现，链冻结版 mutsumi 静态库）。
#
# 产物：build-linux/clashic-core（可执行；Unix socket JSON IPC 反向连接宿主）。
# 内核指向只在 adapter/kernel.path 一处，改动后先跑 scripts/sync-deps.sh。
#
# 用法：
#   ./build-core.sh [输出目录]        # 默认 ../../../build-linux
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
CORE_SRC="$ROOT/core"
OUT_DIR=${1:-"$ROOT/build-linux"}
OUT="$OUT_DIR/clashic-core"

[ -d "$CORE_SRC" ] || { echo "错误：找不到内核宿主工程 $CORE_SRC" >&2; exit 1; }
sh "$ROOT/scripts/sync-deps.sh" --check >/dev/null || {
  echo "错误：cjpm.toml 的内核指向与 adapter/kernel.path 不一致，先跑 scripts/sync-deps.sh" >&2
  exit 1
}
if ! command -v cjpm >/dev/null 2>&1; then
  # shellcheck disable=SC1091
  . "$HOME/cangjie/cangjie/envsetup.sh" >/dev/null 2>&1
fi

mkdir -p "$OUT_DIR"
# 重建会生成新文件（setcap 能力丢失），这里检测并自动补回。
PREV_CAPS=$(getcap "$OUT" 2>/dev/null || true)

(
  cd "$CORE_SRC"
  cjpm build
)
cp "$CORE_SRC/target/release/bin/main" "$OUT"
chmod 755 "$OUT"

if [ -n "$PREV_CAPS" ]; then
  echo "检测到原有能力位，重新应用: $PREV_CAPS"
  setcap ${PREV_CAPS#* = } "$OUT" 2>/dev/null \
    || echo "警告：setcap 失败（TUN 模式需手动执行）" >&2
fi

echo "已构建 $OUT（mutsumi 内核）"
