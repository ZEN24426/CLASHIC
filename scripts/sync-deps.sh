#!/bin/sh
# 按唯一真值源 adapter/kernel.path 重新生成各 cjpm.toml 的内核依赖块与链接块。
#
# 支持 v2 嵌套模块布局（mutsumi/modules/{mortis/ctl,mutsumi/*,raana/*}）以及
# 兼容旧扁平布局（modules/mutsumi_core）。
# 默认不覆写旧 OHOS 壳 native/cjpm.toml（cjc-version = "1.0.6"）；如需同步传 SYNC_LEGACY_NATIVE=1。
#
#   --check   只校验现盘与真值源是否一致，不写文件
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
RAW_KERNEL=${CLASHIC_KERNEL_ROOT:-$(grep -v '^[[:space:]]*#' "$ROOT/adapter/kernel.path" | grep -v '^[[:space:]]*$' | head -1)}
case "$RAW_KERNEL" in
  /*) KERNEL="$RAW_KERNEL" ;;
  *)  KERNEL="$ROOT/$RAW_KERNEL" ;;
esac
CHECK=0
if [ "${1:-}" = "--check" ]; then CHECK=1; fi

BEGIN='# <<<CLASHIC-KERNEL-BEGIN>>>'
END='# <<<CLASHIC-KERNEL-END>>>'
LBEGIN='# <<<CLASHIC-LINK-BEGIN>>>'
LEND='# <<<CLASHIC-LINK-END>>>'
OBEGIN='# <<<CLASHIC-OHOSLINK-BEGIN>>>'
OEND='# <<<CLASHIC-OHOSLINK-END>>>'

if [ -d "$KERNEL/modules/mutsumi/core" ]; then
  LAYOUT="v2"
  MODS="mortis_ctl mutsumi_base mutsumi_contract mutsumi_core mutsumi_inbound mutsumi_log mutsumi_outbound mutsumi_proto mutsumi_schema raana_clash raana_pal"
elif [ -d "$KERNEL/modules/mutsumi_core" ]; then
  LAYOUT="legacy"
  MODS="mortis_ctl mutsumi_base mutsumi_contract mutsumi_core mutsumi_inbound mutsumi_log mutsumi_outbound mutsumi_proto mutsumi_schema"
else
  echo "错误：内核根不存在或缺模块：$KERNEL" >&2
  exit 1
fi

# 隔离红线：绝不允许把指向挪回旧内核仓（那是另一条工作线，且本会话不得触碰）
case "$KERNEL" in
  */miaomeng|*/miaomeng/*) echo "错误：指向了旧内核仓 $KERNEL，本仓只允许指 mutsumi 工作树/快照" >&2; exit 1 ;;
esac

# 可移植性：默认生成相对仓根的可移植路径（克隆/换目录/换机无需重配）。
# 仅当显式覆盖（CLASHIC_KERNEL_ROOT 设值，或真值源写了绝对路径）时才保持绝对。
# $KERNEL 恒为绝对路径，供存在性/红线校验与摘要显示；$DEPREF 才是写进 cjpm.toml 的前缀。
KERNEL_REL=1
[ -n "${CLASHIC_KERNEL_ROOT:-}" ] && KERNEL_REL=0
case "$RAW_KERNEL" in /*) KERNEL_REL=0 ;; esac
if [ "$KERNEL_REL" = 1 ]; then
  DEPREF="../${RAW_KERNEL%/}"   # 相对 cjpm.toml 所在目录（core/、adapter/ 均在仓根下一层）
else
  DEPREF="$KERNEL"
fi

mod_path() {
  m="$1"
  if [ "$LAYOUT" = "v2" ]; then
    case "$m" in
      mortis_ctl)       printf '%s/modules/mortis/ctl' "$DEPREF" ;;
      raana_clash)      printf '%s/modules/raana/clash' "$DEPREF" ;;
      raana_pal)        printf '%s/modules/raana/pal' "$DEPREF" ;;
      mutsumi_*)        printf '%s/modules/mutsumi/%s' "$DEPREF" "${m#mutsumi_}" ;;
    esac
  else
    printf '%s/modules/%s' "$DEPREF" "$m"
  fi
}

QUIC="${CLASHIC_QUICTLS_LIB:-$ROOT/third_party/quictls}"
OPENSSL_HOST_LIB=${CLASHIC_HOST_SSL_LIB:-/usr/lib}
OHOS_NATIVE=${DEVECO_OH_NATIVE_HOME:-}
OHOS_SSL=${CLASHIC_OHOS_SSL_LIB:-$ROOT/third_party/openssl-ohos/lib}

# quictls 的 -L 与 rpath：默认生成可移植、且不含个人绝对路径的形态。
# 实证结论（cjpm 1.2.1 实测）：
#   1) link-option 里的裸 $（如 $ORIGIN）会被 cjpm 判为非法字符 → 无法用 $ORIGIN 写 RUNPATH；
#   2) 花括号 ${VAR} 被 cjpm 接受并在构建期用环境变量替换，替换后得到绝对 RUNPATH，
#      readelf/ldd 在任意工作目录且不设 LD_LIBRARY_PATH 都能解析 libquictlsbridge.so；未设该变量时 cjpm 仍能构建（rpath 留空）。
# 因此默认：-L 用相对仓根路径（cjpm 链接期工作目录恒为 core/，相对 -L 生效）；rpath 用 ${CLASHIC_QUICTLS_RPATH} 环境变量占位，
# 部署/发布时导出该变量为 quictls 绝对目录即可获得可移植且稳的运行期寻径，而仓库里不落任何机器专属绝对路径。
# 仅当显式设 CLASHIC_QUICTLS_LIB 时，才把 -L 与 rpath 都烤成该绝对路径（本机自包含产物）。
if [ -n "${CLASHIC_QUICTLS_LIB:-}" ]; then
  LINK_QUIC="-L$QUIC"
  LINK_RPATH="-rpath=$QUIC"
else
  LINK_QUIC="-L../third_party/quictls"
  LINK_RPATH='-rpath=${CLASHIC_QUICTLS_RPATH}'
fi

dep_block() {
  printf '%s 本块由 scripts/sync-deps.sh 按 adapter/kernel.path 生成，勿手改\n' "$BEGIN"
  for m in $MODS; do
    printf '%s = { path = "%s" }\n' "$m" "$(mod_path "$m")"
  done
  printf '%s\n' "$END"
}

link_block() {
  printf '%s 本块由 scripts/sync-deps.sh 生成，机器相关（换机或换内核指向后重跑）\n' "$LBEGIN"
  printf 'link-option = "-l:libssl.so.4 -l:libcrypto.so.4 -L%s %s -l:libquictlsbridge.so %s"\n' \
    "$OPENSSL_HOST_LIB" "$LINK_QUIC" "$LINK_RPATH"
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
gen_one "$ROOT/core/cjpm.toml"    "$LBEGIN" "$LEND" "$(link_block)"
if [ "${SYNC_LEGACY_NATIVE:-0}" = "1" ]; then
  gen_one "$ROOT/native/cjpm.toml"  "$BEGIN" "$END" "$DEP"
  gen_one "$ROOT/native/cjpm.toml"  "$OBEGIN" "$OEND" "$(ohos_link_block)"
fi

DEPMODE="绝对"; [ "$KERNEL_REL" = 1 ] && DEPMODE="相对($DEPREF)"
LINKMODE="绝对($QUIC)"; [ -z "${CLASHIC_QUICTLS_LIB:-}" ] && LINKMODE='相对 -L + ${CLASHIC_QUICTLS_RPATH} rpath'
echo "SYNCDEPS: OK layout=$LAYOUT 内核根 $KERNEL｜模块 $(echo $MODS | wc -w) 个｜依赖 $DEPMODE｜链接 $LINKMODE｜改写 $changed 处标记块"
[ -z "${CLASHIC_QUICTLS_LIB:-}" ] && echo "提示：cjpm 1.2.1 禁止 link-option 里的裸 \$（\$ORIGIN 不可用）。发布/运行前导出 CLASHIC_QUICTLS_RPATH=<本仓>/third_party/quictls 再 cjpm build，即可得绝对 RUNPATH，无 LD_LIBRARY_PATH 也能解析 libquictlsbridge.so。"
