#!/bin/bash
# 在 Linux 上用 hvigor 构建 HAP（unsigned）。签名需华为 AGC 调试证书/Profile。
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
export DEVECO_SDK_HOME=${DEVECO_SDK_HOME:-/home/zen/DevEco-Studio/sdk}
cd "$ROOT/app"
node node_modules/@ohos/hvigor/bin/hvigor.js --mode module -p product=default assembleHap --no-daemon
echo "产物: app/entry/build/default/outputs/default/entry-default-unsigned.hap"
