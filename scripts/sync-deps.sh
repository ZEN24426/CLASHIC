#!/bin/sh
# 按唯一真值源 adapter/kernel.path 重新生成各 cjpm.toml 的内核依赖块与链接块。
#
# 合入 perf/wave3 后的操作：改 adapter/kernel.path 一行（或同行前缀赋 CLASHIC_KERNEL_ROOT），
# 跑本脚本，然后必须复跑 scripts/verify-bridge.sh 与 docs/mutsumi-ohos-gaps.md §1.1/§2.1 的文件:行锚点
# ——文档里所有结论都钉在 v1.0.0-rc1 上，切指即作废。
#
#   --check   只校验现盘与真值源是否一致，不写文件（构建脚本据此拒绝带旧指向编译）
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
KERNEL=${CLASHIC_KERNEL_ROOT:-$(grep -v '^[[:space:]]*#' "$ROOT/adapter/kernel.path" | grep -v '^[[:space:]]*$' | head -1)}
CHECK=0
if [ "${1:-}" = "--check" ]; then CHECK=1; fi

MODS="mortis_ctl mutsumi_base mutsumi_contract mutsumi_core mutsumi_inbound mutsumi_log mutsumi_outbound mutsumi_proto mutsumi_schema"
BEGIN='# <<<CLASHIC-KERNEL-BEGIN>>>'
END='# <<<CLASHIC-KERNEL-END>>>'
LBEGIN='# <<<CLASHIC-LINK-BEGIN>>>'
LEND='# <<<CLASHIC-LINK-END>>>'
OBEGIN='# <<<CLASHIC-OHOSLINK-BEGIN>>>'
OEND='# <<<CLASHIC-OHOSLINK-END>>>'

if [ ! -d "$KERNEL/modules/mutsumi_core" ]; then
  echo "错误：内核根不存在或缺模块：$KERNEL" >&2
  exit 1
fi
# 隔离红线：绝不允许把指向挪回旧内核仓（那是另一条工作线，且本会话不得触碰）
case "$KERNEL" in
  */miaomeng|*/miaomeng/*) echo "错误：指向了旧内核仓 $KERNEL，本仓只允许指 mutsumi 工作树/快照" >&2; exit 1 ;;
esac

QUIC="$ROOT/third_party/quictls"
OPENSSL_HOST_LIB=${CLASHIC_HOST_SSL_LIB:-/usr/lib}
OHOS_NATIVE=${DEVECO_OH_NATIVE_HOME:-}
OHOS_SSL=${CLASHIC_OHOS_SSL_LIB:-$ROOT/third_party/openssl-ohos/lib}

dep_block() {
  printf '%s 本块由 scripts/sync-deps.sh 按 adapter/kernel.path 生成，勿手改\n' "$BEGIN"
  for m in $MODS; do
    printf '%s = { path = "%s/modules/%s" }\n' "$m" "$KERNEL" "$m"
  done
  printf '%s\n' "$END"
}

link_block() {
  printf '%s 本块由 scripts/sync-deps.sh 生成，机器相关（换机或换内核指向后重跑）\n' "$LBEGIN"
  printf 'link-option = "-l:libssl.so.4 -l:libcrypto.so.4 -L%s -L%s -l:libquictlsbridge.so -rpath=%s"\n' \
    "$OPENSSL_HOST_LIB" "$QUIC" "$QUIC"
  printf '%s\n' "$LEND"
}

ohos_link_block() {
  printf '%s 本块由 scripts/sync-deps.sh 生成，机器相关（需 DevEco native SDK + 交叉编好的 OpenSSL/桥）\n' "$OBEGIN"
  if [ -z "$OHOS_NATIVE" ]; then
    printf '# 待接线：DEVECO_OH_NATIVE_HOME 未设，无法生成 --sysroot 段（缺口 N-3）\n'
  else
    printf 'link-option = '"'"'--sysroot=${DEVECO_OH_NATIVE_HOME}/sysroot -L${DEVECO_OH_NATIVE_HOME}/sysroot/usr/lib/aarch64-linux-ohos -L%s -l:libssl.so.4 -l:libcrypto.so.4 -L%s/ohos -l:libquictlsbridge.so'"'"'\n' \
      "$OHOS_SSL" "$QUIC"
  fi
  printf '%s\n' "$OEND"
}

replace_block() {  # toml begin end newblock
  toml="$1"; begin="$2"; end="$3"; new="$4"
  nb=$(grep -cF "$begin" "$toml" || true); ne=$(grep -cF "$end" "$toml" || true)
  if [ "$nb" != 1 ] || [ "$ne" != 1 ]; then
    echo "错误：${toml#$ROOT/} 标记块枚数异常（$begin: $nb, $end: $ne，须各 1）" >&2
    exit 1
  fi
  awk -v b="$begin" -v e="$end" -v new="$new" '
    index($0,b)>0 { p=1; print new; next }
    index($0,e)>0 { p=0; next }
    p==0 { print }
  ' "$toml"
}

gen_one() {  # toml begin end newblock
  t="$1"; begin="$2"; end="$3"; new="$4"
  if [ "$CHECK" = 1 ]; then
    nb=$(grep -cF "$begin" "$t" || true)
    [ "$nb" = 1 ] || { echo "CHECK 失败：${t#$ROOT/} 缺标记块 $begin" >&2; return 1; }
    return 0
  fi
  replace_block "$t" "$begin" "$end" "$new" > "$tmp/out"
  if cmp -s "$tmp/out" "$t"; then
    echo "未变: ${t#$ROOT/}"
  else
    cp "$tmp/out" "$t"; changed=$((changed+1)); echo "已重写: ${t#$ROOT/}"
  fi
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
changed=0

DEP=$(dep_block)
gen_one "$ROOT/adapter/cjpm.toml" "$BEGIN" "$END" "$DEP"
gen_one "$ROOT/core/cjpm.toml"    "$BEGIN" "$END" "$DEP"
gen_one "$ROOT/native/cjpm.toml"  "$BEGIN" "$END" "$DEP"
gen_one "$ROOT/core/cjpm.toml"    "$LBEGIN" "$LEND" "$(link_block)"
gen_one "$ROOT/native/cjpm.toml"  "$OBEGIN" "$OEND" "$(ohos_link_block)"

echo "SYNCDEPS: OK 内核根 $KERNEL｜模块 $(echo $MODS | wc -w) 个｜改写 $changed 处标记块"
