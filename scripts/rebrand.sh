#!/bin/sh
# 一次性品牌/符号清洗：把迁入的四处源里 CLASHIC / clashic / Clashic 痕迹换成 CLASHIC 口径
# （含 C ABI 导出符号与文件名）。
# 两条硬规矩：
#   1) 绝对路径先整体扣下、清洗后原样回填 —— 磁盘目录名不是品牌，改了就断链；
#   2) 第三方许可原文（resources/rawfile/licenses）与二进制一律不碰。
# 幂等：洗完再跑输出"改写 0 个"。
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

SCOPE="app/entry/src app/entry/oh-package.json5 app/entry/oh-package-lock.json5 app/entry/build-profile.json5 app/entry/obfuscation-rules.txt app/tools app/AppScope app/hvigor app/hvigorfile.ts app/oh-package.json5
       app/oh-package-lock.json5 app/build-profile.json5 app/code-linter.json5
       app/entry/*.json5 app-cj/src app-cj/kernel_api app-cj/entry app-cj/hvigor app-cj/hvigorfile.ts
       app-cj/oh-package.json5 app-cj/build-profile.json5 app-cj/cjpm.toml
       core native adapter third_party/quictls scripts"

python3 - $SCOPE <<'PY'
import os, re, sys

scope = sys.argv[1:]
SKIP_DIR = {"licenses", "__pycache__", "target", "node_modules", "build", ".git",
            ".hvigor", "oh_modules", ".cxx"}
EXT = {".cj", ".c", ".h", ".ets", ".ts", ".mjs", ".js", ".json", ".json5", ".toml",
       ".md", ".sh", ".py", ".txt", ".yaml", ".yml", ".properties", ".cfg", ".in",
       ".ps1", ".psm1", ".go", ".mod", ".sum", ".h.in", ""}
# 顺序即优先级：先专名/长串，后通用词
MAP = [
    ("org.example.mihomoharbornova", "tgw.clashic.mutsumi"),
    ("org.example.mihomoharbor", "tgw.clashic.mutsumi"),
    ("org.example.miaomeng.harbor", "tgw.clashic.mutsumi"),
    ("HarborGoSocketProbe", "ClashicSocketProbe"),
    ("mihomoharbor_app", "clashic_app"),
    # 首轮漏了小写裸串，harbor->clashic 先跑会把 package 拼成 mihomoclashic
    ("mihomoclashic", "clashic"),
    ("mihomoharbor", "clashic"),
    ("MihomoHarbor", "CLASHIC"),
    ("Mihomo Harbor", "CLASHIC"),
    ("FlClash", "Clashic"),
    ("flclash", "clashic"),
    ("HARBOR", "CLASHIC"),
    ("Harbor", "Clashic"),
    ("harbor", "clashic"),
    ("MIHOMO", "CLASHIC"),
    ("MiaoMeng", "mutsumi"),
    ("MIAOMENG", "MUTSUMI"),
    ("miaomeng", "mutsumi"),
    # 裸 mihomo：只改"指代本产品内核"的用法；Clash/Mihomo 作为 YAML 方言名是外部事实，保留
    ("Managed core (mihomo)", "Managed core"),
    ("mihomo's default socket hook", "the kernel default socket hook"),
    ("Mihomo raw decoder", "内核 raw decoder"),
    ("替代 Go mihomo 内核", "替代旧 Go 内核"),
    ("内核本体（mihomo）", "内核本体（mutsumi）"),
]
PATH = re.compile(r"/home/zen/[\w.\-/]*")

changed = 0
held_total = 0
files = []
for base in scope:
    if os.path.isfile(base):
        files.append(base)
        continue
    for d, sub, fs in os.walk(base):
        sub[:] = [s for s in sub if s not in SKIP_DIR]
        for f in fs:
            if os.path.splitext(f)[1] in EXT:
                files.append(os.path.join(d, f))

for p in sorted(set(files)):
    if p.endswith("rebrand.sh"):   # 本脚本自身含品牌串，边跑边改会让 bash 读到半截
        continue
    try:
        with open(p, encoding="utf-8") as fh:
            src = fh.read()
    except (UnicodeDecodeError, OSError):
        continue
    held = []

    def hold(m):
        held.append(m.group(0))
        return "\x01%d\x02" % (len(held) - 1)

    body = PATH.sub(hold, src)
    held_total += len(held)
    for a, b in MAP:
        body = body.replace(a, b)
    for i, raw in enumerate(held):
        body = body.replace("\x01%d\x02" % i, raw)
    if body != src:
        with open(p, "w", encoding="utf-8") as fh:
            fh.write(body)
        changed += 1

print("REBRAND: 改写 %d 个文本文件（绝对路径 %d 处原样保留）" % (changed, held_total))
PY

echo "--- 残留 bare mihomo（需按语义逐条判：格式名保留 / 标识符改名）"
grep -rnI 'mihomo\|Mihomo' $SCOPE 2>/dev/null | head -30 || echo "（零残留）"
echo "--- 残留旧仓指向（脚本必须改成 CLASHIC 相对）"
grep -rnI 'MiaoMeng/miaomeng\|/home/zen/MihomoHarbor\|harbor-core-cj\|harbor-ohos' $SCOPE 2>/dev/null | head -20 || echo "（零残留）"
