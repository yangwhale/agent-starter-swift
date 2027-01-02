#!/bin/bash
# iPhone 耗电对照测试，全自动（2026-12-19）。在连着 iPhone 的 Mac 上跑（tommy），手机全程不用人碰。
#
# 用法：UITests/run-power-ab.sh <xctestrun 文件> <设备硬件 UDID>
#   环境变量（都有默认值）：
#     SCENARIOS="S0 S7 S1 S7-sleep"   顺序跑；要单/双连接对照就加上 S7-dual（多约 15 分钟）
#     BG_MIN=10        每组后台录制分钟数
#     COOL_MIN=2       组间冷却分钟数（冷却时 App 关掉、黑屏 host 在前台）
#     SETTLE_S=30      App 进后台后等多少秒再开录（避开切后台那一下的尖峰）
#     OUT=~/power-ios-ab-<日期>
#     GCS=gs://chrisya-gpu-pg-uc1/power-ios     传不上就 scp 到 SCP_DEST
#     SCP_DEST=cc-tw:~/tmp/ios-power-20261219/results/
#     WITH_LOCK=0      1 ＝ 最后加一组「锁屏」S7-lock（锁了就没法再跑测试：收尾要等 Chris 解锁后 FINISH_ONLY=1 再跑一次）
#     FINISH_ONLY=0    1 ＝ 只做收尾（测后快照、恢复 App、拉数据、汇总、上传），用在 WITH_LOCK 之后
#     DRY=0            1 ＝ 每组只录 1 分钟、不冷却，用来先走通流程（4 组约 15 分钟）
#
# 预计时长（默认 4 组、BG 10、冷却 2）：前置约 3 分钟 ＋ S0 约 13 分钟 ＋ 其余每组约 15 分钟（摆场景 1–2.5 ＋ 等 0.5 ＋ 录 10
#   ＋ 查 0.5 ＋ 冷却 2.5）× 3 − 最后一组不冷却 2.5 ＋ 收尾汇总约 5 分钟 ≈ 63–68 分钟；加 S7-dual ≈ 80 分钟。
#
# 场景（App 侧参数见 VoiceAgent/Modules/CrabFoundation/Rules/CCPowerTest.swift；测试见 UITests/CCChatUITests/CCPowerUITests.swift）：
#   S0        App 不运行（底数）
#   S7        连服务端名单里全部房间（-ccPowerRooms all）
#   S1        只连当前房间（-ccPowerRooms active）
#   S7-sleep  全部房间 ＋ 闲置休眠 1 分钟（-ccPowerIdleMinutes 1）：期望进后台 1 分钟后断开、交还音频、被 iOS 挂起
#   S7-dual   全部房间 ＋ 关掉单 PeerConnection（-ccPowerDualPC YES）
# App 带 -ccPowerTest YES 时不写任何房间 / 休眠设置（只覆盖读），所以没有「恢复设置」这一步；
# 测前测后各拍一次持久化原值（testPowerSnapshot），summary.md 里比对。
set -u
XCRUN="${1:?用法: $0 <xctestrun> <UDID>}"
DEV="${2:?用法: $0 <xctestrun> <UDID>}"
HERE="$(cd "$(dirname "$0")" && pwd)"
BID="com.higcp.closecrab.voice"
HOST_BID="com.higcp.closecrab.uitesthost"
RUNNER_BID="com.higcp.closecrab.chatuitests.xctrunner"
SCENARIOS="${SCENARIOS:-S0 S7 S1 S7-sleep}"
BG_MIN="${BG_MIN:-10}"; COOL_MIN="${COOL_MIN:-2}"; SETTLE_S="${SETTLE_S:-30}"
if [ "${DRY:-0}" = "1" ]; then BG_MIN=1; COOL_MIN=0; SETTLE_S=10; fi
DAY=$(TZ=Asia/Hong_Kong date +%Y%m%d)
OUT="${OUT:-$HOME/power-ios-ab-$DAY}"
GCS="${GCS:-gs://chrisya-gpu-pg-uc1/power-ios}"
SCP_DEST="${SCP_DEST:-cc-tw:~/tmp/ios-power-20261219/results/}"
mkdir -p "$OUT/traces" "$OUT/meter" "$OUT/logs" "$OUT/shots"
LOG="$OUT/run.log"
START_EPOCH=$(date +%s)

say() { echo "[$(TZ=Asia/Hong_Kong date +%H:%M:%S)] $*" | tee -a "$LOG"; }
utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
unlocked() { xcrun devicectl device info lockState --device "$DEV" 2>&1 < /dev/null | grep -q 'passcodeRequired: false'; }
# 用 devicectl 脱离 XCTest 生命周期拉起黑屏防锁屏 host 到前台（覆盖但不杀 VoiceAgent）
hold_host() {
  xcrun devicectl device process launch --terminate-existing --activate --device "$DEV" \
    "$HOST_BID" -- -ccPowerHold YES < /dev/null > /dev/null 2>&1 \
    || say "  ⚠️ hold_host 拉起黑屏 host 失败"
}

# 跑一个 XCUITest；额外环境变量用 KEY=VAL 形式跟在后面（自动加 TEST_RUNNER_ 前缀）。输出进 logs/，返回 CCPOWER_ 行
ui() {
  local t="$1"; shift
  local name="$t-$(date +%H%M%S)"
  local envs=()
  for kv in "$@"; do envs+=("TEST_RUNNER_$kv"); done
  env ${envs[@]+"${envs[@]}"} xcodebuild test-without-building -xctestrun "$XCRUN" \
    -only-testing:"CCChatUITests/CCPowerUITests/$t" -destination "id=$DEV" \
    > "$OUT/logs/$name.log" 2>&1 < /dev/null
  echo "RC=$?" >> "$OUT/logs/$name.log"
  grep -E '^CCPOWER_' "$OUT/logs/$name.log" | tail -1
}

pull_shots() {
  xcrun devicectl device copy from --device "$DEV" --domain-type appDataContainer --domain-identifier "$RUNNER_BID" \
    --source Documents/ccui-shots --destination "$OUT/shots" < /dev/null > /dev/null 2>&1 || true
}

pull_meter() {
  local tmp="$OUT/meter/.pull"; rm -rf "$tmp"; mkdir -p "$tmp"
  local s ok=0
  for s in $SCENARIOS S7-lock; do
    [ "$s" = "S0" ] && continue
    if xcrun devicectl device copy from --device "$DEV" --domain-type appDataContainer --domain-identifier "$BID" \
         --source "Documents/power-meter-$s.jsonl" --destination "$tmp/power-meter-$s.jsonl" < /dev/null > /dev/null 2>&1; then
      ok=1
    fi
  done
  if [ "$ok" = "0" ]; then   # 单文件拷不动就整个 Documents 拷下来再挑
    xcrun devicectl device copy from --device "$DEV" --domain-type appDataContainer --domain-identifier "$BID" \
      --source Documents --destination "$tmp/docs" < /dev/null > /dev/null 2>&1 || true
  fi
  find "$tmp" -name 'power-meter-*.jsonl' -type f -exec cp {} "$OUT/meter/" \;
  rm -rf "$tmp"
  say "打点文件：$(ls "$OUT/meter" | tr '\n' ' ')"
}

# 录一段；Power Profiler 模板里的 Location Energy Model 不支持 --all-processes，
# 改为直接挂 --instrument 'Power Profiler' --all-processes（仍含 SystemPowerLevel / ProcessSubsystemPowerImpact 等全部功耗表）。
# 仍不行再回退 --template + --attach。
record() {
  local sc="$1" secs="$2" out="$OUT/traces/$1.trace" target rc
  rm -rf "$out"
  unlocked > /dev/null 2>&1 || true   # 唤醒有线 CoreDevice tunnel，避免 SETTLE_S 后 xctrace 判 Offline
  if [ "$TEMPLATE" = "Power Profiler" ]; then
    xcrun xctrace record --instrument "Power Profiler" --instrument "Activity Monitor" \
      --device "$DEV" --all-processes --time-limit "${secs}s" \
      --output "$out" $NOPROMPT > "$OUT/logs/xctrace-$sc.log" 2>&1 < /dev/null
    rc=$?
  else
    xcrun xctrace record --template "$TEMPLATE" --device "$DEV" --all-processes --time-limit "${secs}s" \
      --output "$out" $NOPROMPT > "$OUT/logs/xctrace-$sc.log" 2>&1 < /dev/null
    rc=$?
  fi
  if [ "$rc" != "0" ] || [ ! -e "$out" ]; then
    if [ "$sc" = "S0" ]; then target="CCChatUITestHost"; else target="VoiceAgent"; fi
    say "  xctrace --all-processes 失败（rc=${rc}），改 --attach ${target} 重录"
    rm -rf "$out"
    xcrun xctrace record --template "$TEMPLATE" --device "$DEV" --attach "$target" --time-limit "${secs}s" \
      --output "$out" $NOPROMPT >> "$OUT/logs/xctrace-$sc.log" 2>&1 < /dev/null
    rc=$?
  fi
  [ -e "$out" ] && return 0 || return 1
}

finish() {
  say "== 收尾：测后快照 → App 按正常方式重启 → 拉数据 → 汇总"
  local post
  post=$(ui testPowerSnapshot CC_POWER_SNAP=post)
  say "测后快照：$post"
  echo "$post" | sed -n 's/.* VALUE=//p' > "$OUT/snapshot-post.txt"
  say "$(ui testPowerFinish)"
  pull_meter
  pull_shots
  say "== 汇总（xctrace export 可能要几分钟）"
  python3 "$HERE/power_summary.py" "$OUT" > "$OUT/logs/summary.log" 2>&1 || say "汇总脚本出错，见 logs/summary.log"
  local tgz="$HOME/power-ios-ab-$DAY.tgz"
  tar -czf "$tgz" -C "$(dirname "$OUT")" "$(basename "$OUT")"
  if gcloud storage cp "$tgz" "$GCS/" > /dev/null 2>&1 && gcloud storage cp "$OUT/summary.md" "$GCS/power-ios-ab-$DAY-summary.md" > /dev/null 2>&1; then
    say "已上传 $GCS/$(basename "$tgz")"
  elif scp -q "$tgz" "$OUT/summary.md" "$SCP_DEST"; then
    say "GCS 传不上，已 scp 到 $SCP_DEST"
  else
    say "⚠️ GCS 和 scp 都失败，结果留在本机 $tgz"
  fi
  say "总用时 $(( ($(date +%s) - START_EPOCH) / 60 )) 分钟。summary：$OUT/summary.md"
}

if [ "${FINISH_ONLY:-0}" = "1" ]; then
  unlocked || { say "手机还锁着，收尾要先解锁"; exit 1; }
  TEMPLATE="$(cat "$OUT/template.txt" 2>/dev/null || echo 'Power Profiler')"
  finish; exit 0
fi

# ------------------------------------------------------------------ 前置
say "== 前置检查 → $OUT"
unlocked || { say "⛔ 手机锁着（devicectl lockState passcodeRequired 不是 false），请 Chris 解锁后重跑"; exit 1; }
xcrun xctrace list devices 2>&1 | awk '/^== Devices ==$/{on=1;next} /^== /{on=0} on' | grep -q "$DEV" \
  || { say "⛔ xctrace list devices 的 == Devices == 段里没有 ${DEV}（未有线连接或离线；要硬件 UDID，不是 CoreDevice ID）"; exit 1; }
TEMPLATES="$(xcrun xctrace list templates 2>&1)"
if echo "$TEMPLATES" | grep -q 'Power Profiler'; then TEMPLATE="Power Profiler"
elif echo "$TEMPLATES" | grep -q 'Activity Monitor'; then TEMPLATE="Activity Monitor"
else say "⛔ 没有 Power Profiler 也没有 Activity Monitor 模板"; exit 1; fi
echo "$TEMPLATE" > "$OUT/template.txt"
NOPROMPT=""; xcrun xctrace help record 2>&1 | grep -q -- '--no-prompt' && NOPROMPT="--no-prompt"
{
  echo "日期 $DAY  开始 $(TZ=Asia/Hong_Kong date '+%F %T') HKT"
  echo "Xcode: $(xcodebuild -version 2>/dev/null | tr '\n' ' ')"
  echo "xctrace: $(xcrun xctrace version 2>&1)  模板: $TEMPLATE"
  echo "场景: $SCENARIOS  后台 ${BG_MIN} 分钟/组  冷却 ${COOL_MIN} 分钟  开录前等 ${SETTLE_S}s  WITH_LOCK=${WITH_LOCK:-0}"
  xcrun devicectl device info details --device "$DEV" < /dev/null 2>/dev/null \
    | grep -iE 'osVersion|productType|marketingName|batteryLevel|batteryState|name:' | head -8
} > "$OUT/meta.txt"
cat "$OUT/meta.txt" | tee -a "$LOG"

pre=$(ui testPowerSnapshot CC_POWER_SNAP=pre)
say "测前快照：$pre"
echo "$pre" | sed -n 's/.* VALUE=//p' > "$OUT/snapshot-pre.txt"
case "$pre" in *NO_PROBE*|"") say "⛔ App 没有 cc.power 探针 —— 装的不是带耗电测试钩子的 Debug 构建，停"; exit 1;; esac

# 防锁屏自检：黑屏 host 由 devicectl 拉起到前台（脱离 XCTest teardown），等 60 秒，手机必须还没锁
say "$(ui testPowerPrepare CC_POWER_SCENARIO=S0)"
hold_host
sleep 60
unlocked || { say "⛔ 黑屏 host 在前台 60 秒后手机锁了 —— 防锁屏没生效，后面没法全自动，停（请 Chris 解锁，回报 jarvis）"; exit 1; }
say "防锁屏自检通过（60 秒未锁）"

: > "$OUT/scenarios.jsonl"
run_one() {
  local sc="$1" envs=() prep check bs be ok
  case "$sc" in
    S0)        envs=(CC_POWER_SCENARIO=S0) ;;
    S1)        envs=(CC_POWER_SCENARIO=S1 CC_POWER_ROOMS=active) ;;
    S7)        envs=(CC_POWER_SCENARIO=S7 CC_POWER_ROOMS=all) ;;
    S7-sleep)  envs=(CC_POWER_SCENARIO=S7-sleep CC_POWER_ROOMS=all CC_POWER_IDLE=1) ;;
    S7-dual)   envs=(CC_POWER_SCENARIO=S7-dual CC_POWER_ROOMS=all CC_POWER_DUAL=1) ;;
    S7-lock)   envs=(CC_POWER_SCENARIO=S7-lock CC_POWER_ROOMS=all) ;;
    *) say "未知场景 ${sc}，跳过"; return ;;
  esac
  unlocked || { say "⛔ ${sc} 开始前手机锁了，停"; return 1; }
  say "== ${sc}：摆场景"
  prep=$(ui testPowerPrepare "${envs[@]}")
  say "  $prep"
  if [ "$sc" = "S7-lock" ]; then
    say "  $(ui testPowerLock)"
  else
    hold_host
  fi
  sleep "$SETTLE_S"
  bs=$(utc)
  say "  开录 $TEMPLATE ${BG_MIN} 分钟"
  if record "$sc" $((BG_MIN * 60)); then ok=true; else ok=false; say "  ⚠️ $sc 录制失败，见 logs/xctrace-$sc.log"; fi
  be=$(utc)
  if [ "$sc" = "S7-lock" ]; then
    check="(锁屏，不查)"
  else
    check=$(ui testPowerCheck CC_POWER_SCENARIO="$sc" | sed 's/^CCPOWER_CHECK //')
    hold_host
  fi
  say "  结束时：$check"
  python3 - "$OUT/scenarios.jsonl" "$sc" "$bs" "$be" "$prep" "$check" "$TEMPLATE" "$ok" <<'PY'
import json, sys
f, sc, bs, be, prep, check, tpl, ok = sys.argv[1:]
lab = next((p.split("=", 1)[1] for p in prep.split() if p.startswith("LABEL=")), prep[:40])
app = next((p.split("=", 1)[1] for p in prep.split() if p.startswith("APP=")), "")
with open(f, "a") as fh:
    fh.write(json.dumps({"name": sc, "bg_start": bs, "bg_end": be, "prep": f"{lab} (进后台后 App={app})",
                         "prep_raw": prep, "check": check, "template": tpl, "trace_ok": ok == "true"},
                        ensure_ascii=False) + "\n")
PY
}

last=$(echo $SCENARIOS | awk '{print $NF}')
for sc in $SCENARIOS; do
  if ! run_one "$sc"; then
    pull_meter
    say "⛔ 手机锁了，停在 $sc 之前，没做收尾。请 Chris 解锁后执行：FINISH_ONLY=1 OUT=$OUT $0 $XCRUN $DEV"
    exit 1
  fi
  if [ "$sc" != "$last" ] && [ "$COOL_MIN" -gt 0 ]; then
    say "  冷却 ${COOL_MIN} 分钟（App 关掉、黑屏 host 在前台）"
    ui testPowerPrepare CC_POWER_SCENARIO=S0 > /dev/null
    hold_host
    sleep $((COOL_MIN * 60))
  fi
done

if [ "${WITH_LOCK:-0}" = "1" ]; then
  [ "$COOL_MIN" -gt 0 ] && { ui testPowerPrepare CC_POWER_SCENARIO=S0 > /dev/null; hold_host; sleep $((COOL_MIN * 60)); }
  run_one S7-lock
  pull_meter
  say "⚠️ S7-lock 跑完手机是锁着的，App 还带着测试参数在跑（不会写坏设置，但房间勾选是测试值）。"
  say "   请 Chris 解锁后执行：FINISH_ONLY=1 OUT=$OUT $0 $XCRUN $DEV"
  exit 0
fi

finish
