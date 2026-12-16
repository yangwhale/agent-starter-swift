#!/bin/bash
# 真机 iPhone 跑界面回归：等解锁 → 逐个跑测试 → 只收开跑后新产生的 JSON → 传 GCS。
# 用法：[NOWAIT=1] UITests/run-iphone.sh <xctestrun 文件> <设备 UDID> <gs://结果目录> <测试名>...
#   测试名例：CCChatUITests/testU5BlankIphone5Rounds  CCChatUITests/testU1U11SendIphone5Rounds
# 签名、编译见 Tests/README.md「界面回归」。本脚本不含任何证书 / 描述文件 / 团队号。
set -u
XCRUN="$1"; DEV="$2"; G="$3"; shift 3
BID="com.higcp.closecrab.voice"
TS=$(date +%Y%m%d-%H%M%S)

wait_unlocked() {
  local waited=0
  while ! xcrun devicectl device info lockState --device "$DEV" 2>&1 < /dev/null | grep -q 'passcodeRequired: false'; do
    [ "$waited" -ge 3600 ] && { echo "等解锁超时"; return 1; }
    [ $((waited % 60)) -eq 0 ] && echo "等设备解锁（已等 ${waited}s）"
    sleep 5; waited=$((waited + 5))
  done
}

for T in "$@"; do
  NAME=$(basename "$T")
  LOG="/tmp/ccui-$NAME-$TS.log"
  if [ "${NOWAIT:-0}" = "1" ]; then
    # 不长等解锁：每 10 秒查一次，最多 LOCKWAIT 秒（默认 120）；还锁着就报「锁屏」、不跑。
    # 测试一启动 App 就会关自动锁屏，关键只在开头这几秒（Chris 的手机受 MDM 管，几分钟就自动锁）。
    waited=0
    until xcrun devicectl device info lockState --device "$DEV" 2>&1 < /dev/null | grep -q 'passcodeRequired: false'; do
      if [ "$waited" -ge "${LOCKWAIT:-120}" ]; then break; fi
      sleep 10; waited=$((waited + 10))
    done
    if ! xcrun devicectl device info lockState --device "$DEV" 2>&1 < /dev/null | grep -q 'passcodeRequired: false'; then
      echo "CCUI_ALL STEP=precheck LABEL=LOCKED VALUE=等了 ${waited}s 仍锁屏，没跑" | tee "$LOG"; gcloud storage cp "$LOG" "$G/$NAME.log"; continue
    fi
  else
    wait_unlocked > "$LOG" || { gcloud storage cp "$LOG" "$G/$NAME.log"; continue; }
  fi
  START=$(date +%s)
  xcodebuild test-without-building -xctestrun "$XCRUN" -only-testing:"CCChatUITests/$T" \
    -destination "id=$DEV" >> "$LOG" 2>&1 < /dev/null
  echo "=== RC=$? ===" >> "$LOG"
  gcloud storage cp "$LOG" "$G/$NAME.log"
  D="/tmp/ccui-docs-$NAME-$TS"; rm -rf "$D"; mkdir -p "$D"
  xcrun devicectl device copy from --device "$DEV" --domain-type appDataContainer --domain-identifier "$BID" \
    --source Documents --destination "$D" < /dev/null > /dev/null 2>&1 || true
  find "$D" \( -name 'uitest-*.json' -o -name 'spike-*.json' \) -print0 | while IFS= read -r -d '' f; do
    [ "$(stat -f '%m' "$f")" -ge "$START" ] && gcloud storage cp "$f" "$G/$NAME/$(basename "$f")"
  done
  # Runner 自己容器里的截图（真数据冒烟写在 Documents/ccui-shots/）
  RB=$(xcrun devicectl device info apps --device "$DEV" 2>/dev/null < /dev/null | grep -o 'com\.higcp\.closecrab\.chatuitests\.xctrunner' | head -1)
  if [ -n "$RB" ]; then
    S="/tmp/ccui-shots-$NAME-$TS"; rm -rf "$S"; mkdir -p "$S"
    xcrun devicectl device copy from --device "$DEV" --domain-type appDataContainer --domain-identifier "$RB" \
      --source Documents/ccui-shots --destination "$S" < /dev/null > /dev/null 2>&1 || true
    find "$S" -name '*.png' -print0 | while IFS= read -r -d '' f; do
      gcloud storage cp "$f" "$G/$NAME/shots/$(basename "$f")"
    done
  fi
  grep -E '^(CCUI|SPIKE)_' "$LOG" | sed 's/ VALUE=.*//'
done
