#!/usr/bin/env bash
# 纯逻辑类型检查关卡：把只 import Foundation 的源文件放在一起做一次 `swiftc -typecheck`。
#
# 为什么：这台 Linux 开发机编不了 SwiftUI / UIKit / LiveKit，能验的只有纯逻辑。单个测试只编它自己的几个依赖，
# 这道关卡把全部纯逻辑文件一起编 —— 谁让纯逻辑文件用上了界面、LiveKit、系统服务或者别的非纯文件里的名字，这里立刻报错。
# 架构搬家（docs/architecture.md 第六节）每批都跑，和 tools/run-offline-tests.py、tools/arch-deps.py check 一起构成 Linux 上的关卡。
#
# 文件按**文件名**在仓库里找（不写路径），搬目录不用改这里。新写的纯 Foundation 文件要加进下面的清单；
# 脚本会把「只 import Foundation 却不在清单里」的文件列出来提醒（不算失败），清单里的文件一旦 import 了别的框架则算失败。
#
# 用法：tools/typecheck-rules.sh            # Linux 上走 docker（swift:6.2-noble），macOS 上走 xcrun swiftc
#       tools/typecheck-rules.sh --list     # 只列出解析到的路径
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="${SWIFT_IMAGE:-swift:6.2-noble}"
FLAGS=(-typecheck -swift-version 6 -default-isolation MainActor)

# 不纳入的两个（2027-01-02 审计实测，见 docs/architecture.md 第七节）：
#   CCEndpoint.swift —— 用 URLSession / HTTPURLResponse，Linux 上在 FoundationNetworking 里；
#                       还引用了 CCStore（配置层）、CCTokenError、CCDeviceAuthRules（用 CryptoKit），都不在纯逻辑层。
#   CCPTTPause.swift —— 按住说话时暂停播放，直接点名 CCRoomSlot、CCLocalReplyPlayer、CCCardAudio、CCPlaySyncDriver 等，
#                       这正是反向依赖 R3；R3 做完（第 10 批）应该能纳入。
#   CCTokenError.swift —— 引用 CCDeviceAuthRules.ErrorKind（该文件 import CryptoKit，Linux 未纳入）。
EXCLUDED=(CCEndpoint.swift CCPTTPause.swift CCTokenError.swift)

# 纳入的 74 个（2027-01-02 基线：一起类型检查 0 个错误）
FILES=(
  CCA2UIRemoteImageRules.swift
  CCActiveTurns.swift
  CCAskNotifyPolicy.swift
  CCAttachRules.swift
  CCAttentionRules.swift
  CCAudioRecoveryRules.swift
  CCBotProfileRules.swift
  CCBubbleWidth.swift
  CCChatHistory.swift
  CCChatListRules.swift
  CCChatStore.swift
  CCChatSyncRules.swift
  CCChatText.swift
  CCChatTime.swift
  CCContract.swift
  CCCopyRules.swift
  CCDiagLog.swift
  CCDiagLogRules.swift
  CCDiagUploadRules.swift
  CCEmojiCatalog.swift
  CCEmojiData.swift
  CCExternalMicRules.swift
  CCFaceGrokEyes.swift
  CCFaceMood.swift
  CCFaceMotion.swift
  CCFileViewerRules.swift
  CCFileViewerSyntax.swift
  CCHeadsetMuteRules.swift
  CCHighlightJS.swift
  CCHistoryAudioRules.swift
  CCHitRules.swift
  CCIdleSleepPolicy.swift
  CCInputLogRules.swift
  CCInputPickRules.swift
  CCLectureStageRules.swift
  CCLinkSafetyRules.swift
  CCLiveActivityPolicy.swift
  CCLiveActivityState.swift
  CCLocalStackRules.swift
  CCLocationRules.swift
  CCLook.swift
  CCMacColumns.swift
  CCMarkdownBlocks.swift
  CCMarkedJS.swift
  CCMessageMenuRules.swift
  CCMotionPolicy.swift
  CCPTTAudioRules.swift
  CCPlaySync.swift
  CCPlaybackPollPolicy.swift
  CCPlaybackRules.swift
  CCPowerCount.swift
  CCPowerTest.swift
  CCPresence.swift
  CCQuickReply.swift
  CCQuoteRules.swift
  CCReactionRules.swift
  CCReconnectPolicy.swift
  CCReplyCacheRules.swift
  CCReplyMeta.swift
  CCReplyQueueRules.swift
  CCRoomSelection.swift
  CCSelectMenuRules.swift
  CCSendFeedbackRules.swift
  CCSidebarRules.swift
  CCSlashCommandRules.swift
  CCStatusLine.swift
  CCStepDetail.swift
  CCStepsTabs.swift
  CCTermLines.swift
  CCTextFitRules.swift
  CCTurnSteps.swift
  CCTurnTitle.swift
  CCUIMockCards.swift
  CCVoiceBundleRules.swift
  CCVoiceMeterRules.swift
  CCVoiceNoteRules.swift
  CCWatchProtocol.swift
  CCWindowID.swift
  CCWittyTips.swift
  CCWittyTipsRules.swift
  CCWorkingCardRules.swift
  HeadGestureAnswer.swift
  HeadGestureClassifier.swift
  HeadGestureConfig.swift
  HeadGestureFilters.swift
  HeadGestureGait.swift
  HeadGestureTelemetry.swift
)

list_only=0
[[ "${1:-}" == "--list" ]] && list_only=1

# 仓库里所有源文件（不含测试、界面测试、第三方、工具）
# 兼容 macOS 自带的 bash 3.2（不用 mapfile / declare -A）
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/typecheck-rules.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT
INDEX_FILE="$TMP_DIR/index.tsv"
LISTED_FILE="$TMP_DIR/listed.txt"
: > "$INDEX_FILE"
: > "$LISTED_FILE"

ALL=()
while IFS= read -r p; do
  [[ -n "$p" ]] || continue
  ALL+=("$p")
  printf '%s\t%s\n' "${p##*/}" "$p" >> "$INDEX_FILE"
done < <(cd "$REPO" && find . -name '*.swift' \
  -not -path './.git/*' -not -path './Tests/*' -not -path './UITests/*' -not -path './Vendor/*' \
  -not -path './tools/*' -not -path './docs/*' -not -path '*/DerivedData/*' -not -path '*/build/*' | sed 's#^\./##' | sort)

imports_of() { grep -hoE '^[[:space:]]*(@[A-Za-z]+[[:space:]]+)?import[[:space:]]+[A-Za-z_]+' "$REPO/$1" | awk '{print $NF}' | sort -u; }
is_pure() { local i; for i in $(imports_of "$1"); do [[ "$i" == Foundation || "$i" == CoreGraphics ]] || return 1; done; return 0; }

fail=0
paths=()
for f in "${FILES[@]}"; do
  printf '%s\n' "$f" >> "$LISTED_FILE"
  matches=()
  while IFS= read -r mp; do
    [[ -n "$mp" ]] && matches+=("$mp")
  done < <(awk -F'\t' -v k="$f" '$1 == k { print $2 }' "$INDEX_FILE")
  if (( ${#matches[@]} == 0 )); then echo "❌ 清单里的 $f 在仓库里找不到（改名或删了？同步改清单）"; fail=1; continue; fi
  if (( ${#matches[@]} > 1 )); then echo "❌ $f 有多个同名文件，按文件名找不唯一"; fail=1; continue; fi
  p="${matches[0]}"
  if ! is_pure "$p"; then echo "❌ $p 不再只 import Foundation：$(imports_of "$p" | paste -sd' ')"; fail=1; fi
  paths+=("$p")
done
for f in "${EXCLUDED[@]}"; do printf '%s\n' "$f" >> "$LISTED_FILE"; done

new=()
for p in "${ALL[@]}"; do
  b="${p##*/}"
  grep -Fxq "$b" "$LISTED_FILE" && continue
  is_pure "$p" && new+=("$p")
done

if (( list_only )); then printf '%s\n' "${paths[@]}"; exit $fail; fi

echo "纳入 ${#paths[@]} 个文件（$(cd "$REPO" && cat "${paths[@]}" | wc -l) 行），排除 ${#EXCLUDED[@]} 个：${EXCLUDED[*]}"
if (( ${#new[@]} )); then
  echo "⚠️  下面这些只 import Foundation 但不在清单里，确认是纯逻辑后加进 FILES："
  printf '     %s\n' "${new[@]}"
fi

if [[ "$(uname)" == Darwin ]]; then
  out="$(cd "$REPO" && xcrun swiftc "${FLAGS[@]}" "${paths[@]}" 2>&1)" && rc=0 || rc=$?
else
  out="$(docker run --rm -v "$REPO":/repo:ro -w /repo "$IMAGE" swiftc "${FLAGS[@]}" "${paths[@]}" 2>&1)" && rc=0 || rc=$?
fi

errs="$(grep -cE '^[^ ].*:[0-9]+:[0-9]+: error:' <<<"$out" || true)"
if (( rc != 0 )); then
  echo "$out" | grep -E '^[^ ].*:[0-9]+:[0-9]+: error:' | head -50
  echo "❌ 类型检查失败：$errs 个错误（按文件：$(grep -oE '^[^ :]+\.swift:[0-9]+:[0-9]+: error' <<<"$out" | sed 's/:.*//' | sort | uniq -c | awk '{printf "%s×%s ", $2, $1}')）"
  exit 1
fi
(( fail )) && { echo "❌ 清单检查没过（见上）"; exit 1; }
echo "✅ 类型检查通过，0 个错误"
