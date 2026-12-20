#!/usr/bin/env bash
# LiveKit Swift SDK（client-sdk-swift）fork 升级助手 —— cc-tw（Linux，无 Xcode）上能自动化的那一半。
#
# 完整流程、为什么用 fork、每个补丁的来龙去脉、真机验证清单和版本记录见：
#     docs/livekit-sdk-upgrade.md
# ⚠️ 每次升级或改补丁之后，必须同步更新本脚本顶部的「当前状态」变量和那份文档的版本记录表。
#
# 用法：
#   tools/livekit-sdk-upgrade.sh <上游新版本> [选项]
#   tools/livekit-sdk-upgrade.sh 2.21.0                 # 默认 dry-run：只看、只在临时目录里试
#   tools/livekit-sdk-upgrade.sh 2.21.0 --test          # 再加 docker 跑补丁单测
#   tools/livekit-sdk-upgrade.sh 2.21.0 --test --push   # 单测过了就把新分支推到 fork
#   tools/livekit-sdk-upgrade.sh 2.21.0 --push --pin-app  # 推分支并把 App 改钉到新提交（不提交）
#   tools/livekit-sdk-upgrade.sh --pin-commit <提交号>     # 只把 App 改钉到 fork 上已有的某个提交
#                                                       # （手工解决冲突推完后用；回退到旧 fork 提交也用它）
#
# 选项：
#   --test         在 docker（swift:6.2）里编补丁相关源码并跑 OnDemandAttachmentTests
#   --push         把新分支推到 fork（分支已存在就停）
#   --pin-app      改 App 的 project.pbxproj 和 Package.resolved 到新提交，打印 git diff，不自动提交
#                  （每次 cherry-pick 提交号都会变，所以必须和 --push 一起用）
#   --pin-commit SHA  跳过 1–5 步，只做第 6 步：把 App 改钉到 fork 上已存在的 SHA
#   --workdir DIR  临时克隆放这里（默认 mktemp）；脚本结束后保留，方便手工解决冲突
#   -h, --help     显示本说明
#
# dry-run（不带 --push / --pin-app）时：克隆、fetch、列上游提交、在临时克隆里试 cherry-pick 都照做
# （全在临时目录里，不碰 fork 远端，也不碰 App 仓库），然后打印 --push / --pin-app 会做什么。
set -euo pipefail

# ============================================================================
# 当前状态 —— 每次升级后维护这一段（同时更新 docs/livekit-sdk-upgrade.md 的版本记录）
# ============================================================================
FORK_URL="https://github.com/yangwhale/client-sdk-swift"
UPSTREAM_URL="https://github.com/livekit/client-sdk-swift"
CURRENT_BASE_TAG="2.17.0"                                          # 当前 fork 分支基于的上游 tag
CURRENT_BASE_COMMIT="f07831a7f06bca9e2fc2e136db591b7b42f16d8d"
CURRENT_FORK_BRANCH="closecrab/on-demand-audio-renderer"
CURRENT_FORK_COMMIT="cf47515934c18b0c5df5cf336946ce1ce284afe1"     # App 现在钉的提交
BRANCH_PREFIX="closecrab/"                                         # 新分支名 = closecrab/<上游版本>

# 我们自己的补丁，按顺序 cherry-pick。格式「完整提交号|一句话说明」。
# 升级成功后把这里换成新分支上的提交号（脚本最后会打印）。上游已含等价修复的补丁直接删掉。
PATCHES=(
  "2c7cbce5d40b66868789fbcc50abf6806a4ebdf2|RemoteAudioTrack 渲染器按需挂载（OnDemandAttachment）+ MulticastDelegate.notify 空订阅早退"
  "cf47515934c18b0c5df5cf336946ce1ce284afe1|音轨销毁时的摘除改回走 SDK 并发释放队列（park），不排在串行 RTC 执行器后面"
)

# 上游这些路径的改动可能跟补丁相关（等价修复 / 冲突 / 语义变化），会逐条列出给人看
WATCH_PATHS=(
  "Sources/LiveKit/Track/Remote/RemoteAudioTrack.swift"
  "Sources/LiveKit/Support/MulticastDelegate.swift"
  "Sources/LiveKit/Protocols/AudioRenderer.swift"
  "Sources/LiveKit/Core/RTCMediaTrack.swift"
  "Sources/LiveKit/Core/RTC.swift"
  "Sources/LiveKit/Audio"
)
# 提交标题里出现这些词也列出来（大小写不敏感）
WATCH_KEYWORDS="RemoteAudioTrack|AudioRenderer|MulticastDelegate|renderer|audio engine|AudioEngine|AudioManager|sink"

# docker 单测用的镜像（本机已有 swift:6.2-noble；没有就退到 swift:6.2）
DOCKER_IMAGES=("swift:6.2-noble" "swift:6.2")

# ============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
PBXPROJ="$APP_REPO/VoiceAgent.xcodeproj/project.pbxproj"
RESOLVED="$APP_REPO/VoiceAgent.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"

usage() { sed -n '2,/^set -euo pipefail/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }

c_bold=$'\033[1m'; c_red=$'\033[31m'; c_grn=$'\033[32m'; c_ylw=$'\033[33m'; c_off=$'\033[0m'
[[ -t 1 ]] || { c_bold=""; c_red=""; c_grn=""; c_ylw=""; c_off=""; }
step() { printf '\n%s== %s ==%s\n' "$c_bold" "$*" "$c_off"; }
info() { printf '   %s\n' "$*"; }
ok()   { printf '   %s✔ %s%s\n' "$c_grn" "$*" "$c_off"; }
warn() { printf '   %s⚠ %s%s\n' "$c_ylw" "$*" "$c_off"; }
die()  { printf '%s✘ %s%s\n' "$c_red" "$*" "$c_off" >&2; exit 1; }

# ---------------------------------------------------------------- 参数
NEW_VERSION=""; DO_TEST=0; DO_PUSH=0; DO_PIN=0; WORKDIR=""; PIN_COMMIT=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --test) DO_TEST=1 ;;
    --push) DO_PUSH=1 ;;
    --pin-app) DO_PIN=1 ;;
    --workdir) [[ $# -ge 2 ]] || die "--workdir 要跟目录"; WORKDIR="$2"; shift ;;
    --pin-commit) [[ $# -ge 2 ]] || die "--pin-commit 要跟提交号"; PIN_COMMIT="$2"; shift ;;
    -*) die "不认识的选项：$1（看 --help）" ;;
    *) [[ -z "$NEW_VERSION" ]] || die "只接受一个版本号"; NEW_VERSION="${1#v}" ;;
  esac
  shift
done
if [[ -n "$PIN_COMMIT" ]]; then
  [[ -z "$NEW_VERSION" && $DO_TEST == 0 && $DO_PUSH == 0 && $DO_PIN == 0 ]] || die "--pin-commit 单独用，不跟版本号和其他选项"
  [[ "$PIN_COMMIT" =~ ^[0-9a-f]{40}$ ]] || die "--pin-commit 要完整 40 位提交号（pbxproj 里钉的是全长）"
else
  [[ -n "$NEW_VERSION" ]] || { usage; echo; die "缺上游新版本号，例如：$0 2.21.0"; }
  [[ "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "版本号格式应为 X.Y.Z：$NEW_VERSION"
  [[ $DO_PIN == 0 || $DO_PUSH == 1 ]] || die "--pin-app 要和 --push 一起用（只改钉已推的提交用 --pin-commit）"
fi
NEW_BRANCH="${BRANCH_PREFIX}${NEW_VERSION}"
DRY_RUN=$(( DO_PUSH == 0 && DO_PIN == 0 ? 1 : 0 ))

for cmd in git python3; do command -v "$cmd" >/dev/null || die "缺命令：$cmd"; done

if [[ -z "$WORKDIR" ]]; then WORKDIR="$(mktemp -d /tmp/livekit-sdk-upgrade.XXXXXX)"; else mkdir -p "$WORKDIR"; fi
SDK="$WORKDIR/client-sdk-swift"

# ---------------------------------------------------------------- 公共函数
pick_image() {
  command -v docker >/dev/null || return 1
  local img
  for img in "${DOCKER_IMAGES[@]}"; do
    docker image inspect "$img" >/dev/null 2>&1 && { echo "$img"; return 0; }
  done
  echo "${DOCKER_IMAGES[-1]}"  # 本机没有就让 docker 去拉
}

components_pin() {  # 打印 App 现在钉的 components-swift 的 <字段>（version / revision）
  python3 - "$RESOLVED" "$1" <<'EOF'
import json, sys
pins = json.load(open(sys.argv[1]))["pins"]
print(next((p["state"].get(sys.argv[2], "") for p in pins if p["identity"] == "components-swift"), ""))
EOF
}

show_constraints() {  # 看 components-swift 对 SDK 的约束、新 SDK 自己的依赖
  local comp_rev comp_ver
  comp_rev="$(components_pin revision)"; comp_ver="$(components_pin version)"
  info "components-swift 对 client-sdk-swift 的约束（根工程钉 revision 会覆盖它，但要看大版本是否兼容）："
  if [[ -n "$comp_rev" ]] && command -v curl >/dev/null; then
    curl -sfL "https://raw.githubusercontent.com/livekit/components-swift/$comp_rev/Package.swift" \
      | grep -n 'client-sdk-swift' | sed "s/^/      components-swift $comp_ver: /" || warn "取不到 components-swift 的 Package.swift"
  fi
  info "$1 的 SDK 自己的依赖（Package.resolved 里这些 pin 也可能要跟着变）："
  git -C "$SDK" show "$1:Package.swift" | grep -E '\.package\(url' | sed 's/^ */      /'
}

pin_pbxproj() {  # 精确替换 XCRemoteSwiftPackageReference "client-sdk-swift" 那一块
  python3 - "$PBXPROJ" "$FORK_URL" "$1" <<'EOF'
import re, sys
path, url, rev = sys.argv[1:]
s = open(path, encoding="utf-8").read()
pat = re.compile(
    r'(/\* XCRemoteSwiftPackageReference "client-sdk-swift" \*/ = \{\n'
    r'\s*isa = XCRemoteSwiftPackageReference;\n'
    r'(\s*)repositoryURL = ")[^"]*(";\n'
    r'\s*requirement = \{\n)(.*?)(\n\s*\};\n\s*\};)', re.S)
m = list(pat.finditer(s))
if len(m) != 1:
    sys.exit(f"pbxproj 里 client-sdk-swift 块匹配到 {len(m)} 处，格式变了，手工改")
ind = m[0].group(2) + "\t"
new = (m[0].group(1) + url + m[0].group(3)
       + f"{ind}kind = revision;\n{ind}revision = {rev};" + m[0].group(5))
s = s[:m[0].start()] + new + s[m[0].end():]
open(path, "w", encoding="utf-8").write(s)
EOF
}

resolve_with_docker() {  # 在 docker 里用 SwiftPM 解一次依赖，拿到新的全套 pin
  local r="$WORKDIR/resolve" img comp_ver
  comp_ver="$(components_pin version)"
  img="$(pick_image)" || return 1
  rm -rf "$r"; mkdir -p "$r/Sources/Probe"
  echo "" >"$r/Sources/Probe/Probe.swift"
  cat >"$r/Package.swift" <<EOF
// swift-tools-version:5.9
// 模拟 App 根工程的两条依赖：fork 的 SDK 钉 revision、components-swift 钉现在的版本。
import PackageDescription
let package = Package(
    name: "Probe",
    dependencies: [
        .package(url: "$FORK_URL", revision: "$1"),
        .package(url: "https://github.com/livekit/components-swift", exact: "$comp_ver"),
    ],
    targets: [.target(name: "Probe")]
)
EOF
  info "docker（$img）里 swift package resolve …" >&2
  docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$r":/work -w /work "$img" \
    swift package resolve >"$WORKDIR/resolve.log" 2>&1 \
    || { tail -20 "$WORKDIR/resolve.log" | sed 's/^/      /' >&2; return 1; }
  [[ -f "$r/Package.resolved" ]] || return 1
  echo "$r/Package.resolved"
}

write_resolved() {  # 把 App 的 Package.resolved 换成新 pin（保留 originHash，Xcode 打开时会自己刷新）
  python3 - "$RESOLVED" "$FORK_URL" "$1" "${2:-}" <<'EOF'
import json, sys
path, url, rev, probe = sys.argv[1:5]
app = json.load(open(path))
if probe:
    new = {p["identity"]: p for p in json.load(open(probe))["pins"]}
    sdk = [p for p in new.values() if p["identity"] == "client-sdk-swift"]
    if len(sdk) != 1 or sdk[0]["location"].rstrip("/").removesuffix(".git") != url:
        sys.exit("解出来的 client-sdk-swift 不是 fork 那一条，components-swift 可能把官方版拉进来了，手工查")
    old = {p["identity"]: p for p in app["pins"]}
    for k in sorted(set(old) | set(new)):
        o, n = old.get(k), new.get(k)
        if o != n:
            print(f"      pin {k}: {o and o['state']} -> {n and n['state']}")
    app["pins"] = sorted(new.values(), key=lambda p: p["identity"])
else:
    for p in app["pins"]:
        if p["identity"] == "client-sdk-swift":
            p["location"] = url
            p["state"] = {"revision": rev}
with open(path, "w") as f:
    f.write(json.dumps(app, indent=2, separators=(",", " : "), ensure_ascii=False) + "\n")
EOF
}

pin_app() {  # 把 App 改钉到 fork 上的提交 $1，打印 diff，不提交
  local sha="$1" probe
  [[ -z "$(git -C "$APP_REPO" status --porcelain -- "$PBXPROJ" "$RESOLVED")" ]] \
    || die "App 的 pbxproj / Package.resolved 有未提交改动，先处理"
  pin_pbxproj "$sha"
  if probe="$(resolve_with_docker "$sha")"; then
    write_resolved "$sha" "$probe"
    ok "Package.resolved 按 SwiftPM 解出的全套 pin 更新"
  else
    warn "docker 解依赖失败（日志 $WORKDIR/resolve.log），只改了 client-sdk-swift 这一条 pin；其他 pin（webrtc-xcframework 等）等 tommy 在 Xcode 里 Resolve Package Versions 后再提交"
    write_resolved "$sha" ""
  fi
  step "App 改动（未提交，核对后按文档第 ⑤ 步提交）"
  git -C "$APP_REPO" --no-pager diff --stat -- "$PBXPROJ" "$RESOLVED"
  git -C "$APP_REPO" --no-pager diff -- "$PBXPROJ" "$RESOLVED"
}

# ---------------------------------------------------------------- 只改钉（--pin-commit）
if [[ -n "$PIN_COMMIT" ]]; then
  step "只改钉 App 到 fork 提交 $PIN_COMMIT"
  info "临时目录：$WORKDIR"
  [[ -d "$SDK/.git" ]] || git clone -q --filter=blob:none "$FORK_URL" "$SDK"
  git -C "$SDK" fetch -q origin
  git -C "$SDK" cat-file -e "$PIN_COMMIT^{commit}" 2>/dev/null || die "fork 上没有提交 $PIN_COMMIT"
  branches="$(git -C "$SDK" branch -r --contains "$PIN_COMMIT" | sed 's/^ *//' | tr '\n' ' ')"
  [[ -n "$branches" ]] || die "$PIN_COMMIT 不在 fork 的任何分支上（Xcode 按 revision 拉要能从分支够到），先推分支"
  ok "在 fork 分支上：$branches"
  show_constraints "$PIN_COMMIT"
  pin_app "$PIN_COMMIT"
  info "提醒：同步更新脚本顶部 CURRENT_FORK_* 和 docs/livekit-sdk-upgrade.md 的版本记录"
  exit 0
fi

step "参数"
info "上游新版本：$NEW_VERSION    新分支：$NEW_BRANCH"
info "当前：基线 $CURRENT_BASE_TAG ($CURRENT_BASE_COMMIT)，fork 分支 $CURRENT_FORK_BRANCH @ ${CURRENT_FORK_COMMIT:0:7}"
info "模式：$([[ $DRY_RUN == 1 ]] && echo 'dry-run（不推分支、不改 App）' || echo '执行')  test=$DO_TEST push=$DO_PUSH pin-app=$DO_PIN"
info "临时目录：$WORKDIR"

# ---------------------------------------------------------------- 1. 克隆 + fetch
step "1. 克隆 fork、加 upstream、fetch tag"
if [[ -d "$SDK/.git" ]]; then
  info "复用已有克隆 $SDK"
else
  git clone -q --filter=blob:none "$FORK_URL" "$SDK"
fi
git -C "$SDK" remote get-url upstream >/dev/null 2>&1 || git -C "$SDK" remote add upstream "$UPSTREAM_URL"
git -C "$SDK" fetch -q --tags upstream
git -C "$SDK" fetch -q origin
git -C "$SDK" rev-parse -q --verify "refs/tags/$NEW_VERSION^{commit}" >/dev/null \
  || die "上游没有 tag $NEW_VERSION。最近的 tag：$(git -C "$SDK" tag --sort=-v:refname | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | head -5 | tr '\n' ' ')"
NEW_TAG_COMMIT="$(git -C "$SDK" rev-parse "$NEW_VERSION^{commit}")"
LATEST_TAG="$(git -C "$SDK" tag --sort=-v:refname | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | head -1)"
ok "$NEW_VERSION = $NEW_TAG_COMMIT（$(git -C "$SDK" log -1 --format=%cs "$NEW_TAG_COMMIT")）；上游最新 tag：$LATEST_TAG"
[[ "$(git -C "$SDK" rev-parse "$CURRENT_BASE_TAG^{commit}")" == "$CURRENT_BASE_COMMIT" ]] \
  || warn "顶部 CURRENT_BASE_COMMIT 跟上游 tag $CURRENT_BASE_TAG 对不上，先核对顶部变量"
for p in "${PATCHES[@]}"; do
  sha="${p%%|*}"
  git -C "$SDK" cat-file -e "$sha^{commit}" 2>/dev/null || die "fork 上找不到补丁提交 $sha（顶部 PATCHES 过期了？）"
done
if git -C "$SDK" merge-base --is-ancestor "$NEW_TAG_COMMIT" "$CURRENT_BASE_COMMIT" 2>/dev/null; then
  warn "$NEW_VERSION 不比当前基线 $CURRENT_BASE_TAG 新（下面的「上游改动」会是空的），按重新打补丁处理"
fi

# ---------------------------------------------------------------- 2. 上游改动
step "2. 上游 $CURRENT_BASE_TAG..$NEW_VERSION 碰过补丁相关文件的提交（看有没有等价修复 / 会不会冲突）"
RANGE="$CURRENT_BASE_TAG..$NEW_VERSION"
info "全部提交数：$(git -C "$SDK" rev-list --count "$RANGE")"
path_hits="$(git -C "$SDK" log --format='%h %cs %s' "$RANGE" -- "${WATCH_PATHS[@]}" || true)"
if [[ -n "$path_hits" ]]; then
  info "按路径（${WATCH_PATHS[*]}）："
  while IFS= read -r l; do info "  $l"; done <<<"$path_hits"
else
  ok "按路径：没有提交碰过这些文件"
fi
kw_hits="$(git -C "$SDK" log --format='%h %cs %s' -i -E --grep="$WATCH_KEYWORDS" "$RANGE" || true)"
if [[ -n "$kw_hits" ]]; then
  info "按标题关键词（$WATCH_KEYWORDS）："
  while IFS= read -r l; do info "  $l"; done <<<"$kw_hits"
fi
info "每条提交的改动：git -C $SDK show <提交号>；CHANGELOG：git -C $SDK diff $RANGE -- CHANGELOG.md"

step "2b. 新版本里补丁针对的两处代码现在长什么样（人眼判断上游是否已修）"
rat="Sources/LiveKit/Track/Remote/RemoteAudioTrack.swift"
mcd="Sources/LiveKit/Support/MulticastDelegate.swift"
if git -C "$SDK" cat-file -e "$NEW_VERSION:$rat" 2>/dev/null; then
  info "--- $NEW_VERSION:$rat（init / deinit / add / remove）"
  git -C "$SDK" show "$NEW_VERSION:$rat" | grep -n -E 'init\(|deinit|add\(|remove\(|blocking|park|OnDemand' | sed 's/^/      /'
  if git -C "$SDK" show "$NEW_VERSION:$rat" | grep -q 'OnDemandAttachment'; then
    ok "RemoteAudioTrack 已经有 OnDemandAttachment —— 像是我们的补丁已在上游，仔细核对"
  elif git -C "$SDK" show "$NEW_VERSION:$rat" | awk '/init\(name:/,/^    }$/' | grep -q 'add(adapter)'; then
    warn "RemoteAudioTrack.init 里仍无条件 add(adapter) —— 上游没修补丁 1 的问题，补丁要保留"
  else
    warn "RemoteAudioTrack.init 不再无条件 add(adapter) —— 上游可能已改，逐行核对再决定丢不丢补丁 1"
  fi
else
  warn "新版本里没有 $rat（文件挪了？）—— 补丁要手工移植"
fi
if git -C "$SDK" cat-file -e "$NEW_VERSION:$mcd" 2>/dev/null; then
  info "--- $NEW_VERSION:$mcd（notify）"
  git -C "$SDK" show "$NEW_VERSION:$mcd" | awk '/func notify\(label/,/^    }$/' | sed 's/^/      /'
  if git -C "$SDK" show "$NEW_VERSION:$mcd" | awk '/func notify\(label/,/^    }$/' | grep -q 'isEmpty'; then
    ok "notify 里已有 isEmpty 判断 —— 上游可能已含空订阅早退"
  else
    warn "notify 仍无空订阅早退 —— 补丁 1 的这一半要保留"
  fi
fi

# ---------------------------------------------------------------- 3. 建分支 + cherry-pick（临时克隆里）
step "3. 基于 $NEW_VERSION 建 $NEW_BRANCH 并 cherry-pick 补丁（只在临时克隆里）"
if git -C "$SDK" ls-remote --exit-code --heads origin "$NEW_BRANCH" >/dev/null 2>&1; then
  warn "fork 上已经有分支 $NEW_BRANCH：$(git -C "$SDK" ls-remote --heads origin "$NEW_BRANCH" | cut -c1-12)"
  REMOTE_BRANCH_EXISTS=1
else
  REMOTE_BRANCH_EXISTS=0
fi
git -C "$SDK" cherry-pick --abort >/dev/null 2>&1 || true
git -C "$SDK" checkout -q -B "$NEW_BRANCH" "$NEW_TAG_COMMIT"
strip_ai_trailers() {  # 提交说明里不留 AI 署名（规矩：所有提交不带 AI 署名）
  local msg; msg="$(git -C "$SDK" log -1 --format=%B)"
  if grep -q -i -E 'Co-Authored-By: *Claude|noreply@anthropic\.com|Generated with \[?Claude' <<<"$msg"; then
    grep -v -i -E 'Co-Authored-By: *Claude|noreply@anthropic\.com|Generated with \[?Claude' <<<"$msg" \
      | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' >"$WORKDIR/msg.txt"
    git -C "$SDK" commit -q --amend -F "$WORKDIR/msg.txt"
  fi
}
NEW_PATCH_SHAS=()
for p in "${PATCHES[@]}"; do
  sha="${p%%|*}"; desc="${p#*|}"
  info "cherry-pick ${sha:0:7}  $desc"
  if ! git -C "$SDK" cherry-pick -x "$sha" >"$WORKDIR/cherry-pick.log" 2>&1; then
    printf '\n'
    warn "冲突，停下。冲突文件："
    git -C "$SDK" diff --name-only --diff-filter=U | sed 's/^/        /'
    cat <<EOF

   接下来手工处理：
     cd $SDK
     git status                      # 看冲突
     # 改好后：git add <文件> && git cherry-pick --continue
     # 然后对剩下的补丁继续：git cherry-pick -x <提交号>
     # 提交说明里的 AI 署名行要删掉（git commit --amend）
     # 别再跑本脚本（它会从 tag 重建分支，冲掉手工结果）。全部好了：
     git push origin $NEW_BRANCH
     $0 --pin-commit \$(git rev-parse HEAD)     # 改钉 App
   补丁要是已被上游等价修复：从顶部 PATCHES 删掉那条再重跑。
   详细输出：$WORKDIR/cherry-pick.log
EOF
    exit 2
  fi
  strip_ai_trailers
  NEW_PATCH_SHAS+=("$(git -C "$SDK" rev-parse HEAD)|$desc")
done
NEW_HEAD="$(git -C "$SDK" rev-parse HEAD)"
ok "补丁全部打上，$NEW_BRANCH HEAD = $NEW_HEAD"
git -C "$SDK" log --format='      %h %s' "$NEW_TAG_COMMIT..HEAD"
info "补丁总改动："
git -C "$SDK" diff --stat "$NEW_TAG_COMMIT" HEAD | sed 's/^/      /'

# ---------------------------------------------------------------- 4. docker 单测
step "4. 补丁单测（docker，可选 --test）"
run_tests() {
  # 整个 LiveKit 包依赖 Apple 才有的 LiveKitWebRTC 二进制，Linux 编不了。
  # 这里只把补丁自己的源码（OnDemandAttachment + MulticastDelegate）连同测试抽出来，
  # 配上 Linux 替身（Loggable / StateSync / NSHashTable）单独编、单独跑。
  # RemoteAudioTrack.swift 本身只能在 Mac 上随 App 一起编 —— 这一步替代不了 tommy 编译。
  local h="$WORKDIR/patch-tests" img
  rm -rf "$h"; mkdir -p "$h/Sources/LiveKit" "$h/Tests/LiveKitCoreTests"
  local src
  for src in Sources/LiveKit/Support/OnDemandAttachment.swift Sources/LiveKit/Support/MulticastDelegate.swift; do
    [[ -f "$SDK/$src" ]] || { warn "新分支里没有 $src，单测框架要跟着改"; return 1; }
    cp "$SDK/$src" "$h/Sources/LiveKit/"
  done
  cp "$SDK/Tests/LiveKitCoreTests/OnDemandAttachmentTests.swift" "$h/Tests/LiveKitCoreTests/" \
    || { warn "新分支里没有 OnDemandAttachmentTests.swift"; return 1; }
  cat >"$h/Sources/LiveKit/LinuxStubs.swift" <<'EOF'
// Linux 替身：只够 OnDemandAttachment / MulticastDelegate 和它们的测试编过。不是 SDK 的一部分。
import Foundation
public protocol Loggable {}
extension Loggable {
    func log(_ message: @autoclosure () -> String = "", _ level: Int = 0) {}
}
public final class StateSync<State>: @unchecked Sendable {
    private var _state: State
    private let _lock = NSLock()
    public init(_ state: State) { _state = state }
    @discardableResult
    public func mutate<R>(_ block: (inout State) throws -> R) rethrows -> R { try _lock.withLock { try block(&_state) } }
    public func read<R>(_ block: (State) throws -> R) rethrows -> R { try _lock.withLock { try block(_state) } }
    public func copy() -> State { _lock.withLock { _state } }
}
#if os(Linux)
/// swift-corelibs-foundation 没有 NSHashTable：补一个只够 MulticastDelegate 用的弱引用集合。
public final class NSHashTable<T: AnyObject>: @unchecked Sendable {
    private struct Box { weak var value: T? }
    private var boxes: [Box] = []
    public static func weakObjects() -> NSHashTable<T> { NSHashTable<T>() }
    public func add(_ object: T?) {
        guard let object else { return }
        boxes.removeAll { $0.value == nil }
        if !boxes.contains(where: { $0.value === object }) { boxes.append(Box(value: object)) }
    }
    public func remove(_ object: T?) { boxes.removeAll { $0.value == nil || $0.value === object } }
    public func removeAllObjects() { boxes.removeAll() }
    public var allObjects: [T] { boxes.compactMap(\.value) }
}
#endif
EOF
  cat >"$h/Package.swift" <<'EOF'
// swift-tools-version:6.0
import PackageDescription
let package = Package(
    name: "LiveKitPatchTests",
    targets: [
        .target(name: "LiveKit"),
        .testTarget(name: "LiveKitCoreTests", dependencies: ["LiveKit"]),
    ],
    swiftLanguageModes: [.v5]
)
EOF
  img="$(pick_image)" || { warn "没有 docker，跳过单测。到 Mac 上跑：swift test --filter OnDemandAttachmentTests"; return 1; }
  info "镜像 $img，目录 $h"
  if docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$h":/work -w /work "$img" swift test >"$WORKDIR/patch-tests.log" 2>&1; then
    grep -E '✔ Test run|passed after|Executed [0-9]+ tests' "$WORKDIR/patch-tests.log" | tail -1 | sed 's/^/      /'
    ok "补丁单测通过（日志 $WORKDIR/patch-tests.log）"
  else
    grep -E 'error:|✘|failed' "$WORKDIR/patch-tests.log" | head -20 | sed 's/^/      /'
    warn "单测失败或编不过（日志 $WORKDIR/patch-tests.log）。编不过多半是上游给这两个文件加了新依赖，补替身即可"
    return 1
  fi
}
TESTS_OK=""
if [[ $DO_TEST == 1 ]]; then
  if run_tests; then TESTS_OK=1; else TESTS_OK=0; fi
else
  info "没带 --test，跳过。（docker 里只能跑 OnDemandAttachmentTests 这 8 个用例，整包要在 Mac 上编）"
fi

# ---------------------------------------------------------------- 5. 推分支
step "5. 推分支到 fork（--push）"
if [[ $DO_PUSH == 1 ]]; then
  [[ "$TESTS_OK" == 0 ]] && die "单测没过，不推。修好再来（或不带 --test 自担风险）"
  [[ $REMOTE_BRANCH_EXISTS == 1 ]] && die "fork 上已有 $NEW_BRANCH，不覆盖。核对后手工处理或换分支名（BRANCH_PREFIX）"
  git -C "$SDK" push -q origin "$NEW_BRANCH"
  ok "已推：$FORK_URL/tree/$NEW_BRANCH  （HEAD $NEW_HEAD）"
else
  info "[dry-run] 会执行：git -C $SDK push origin $NEW_BRANCH   # HEAD $NEW_HEAD"
fi

# ---------------------------------------------------------------- 6. App 改钉
step "6. App 改钉新提交（--pin-app）"
show_constraints "$NEW_VERSION"
if [[ $DO_PIN == 1 ]]; then
  pin_app "$NEW_HEAD"
else
  info "[dry-run] 会改 $PBXPROJ："
  info "    XCRemoteSwiftPackageReference \"client-sdk-swift\" → repositoryURL = \"$FORK_URL\"; kind = revision; revision = <推到 fork 后的 HEAD>;"
  info "[dry-run] 会改 $RESOLVED："
  info "    client-sdk-swift → location $FORK_URL, revision <同上>；其余 pin 用 docker 里 swift package resolve 的结果刷新"
  info "    （注意：本次 dry-run 的 HEAD ${NEW_HEAD:0:7} 只在临时克隆里，真推时提交时间不同、提交号会变）"
fi

# ---------------------------------------------------------------- 收尾
step "接下来（docs/livekit-sdk-upgrade.md）"
cat <<EOF
   ⑤ App 提交并推送（只 git add 那两个文件 + 文档）
   ⑥ 派 tommy 在 Mac 上编译装机（Santa：只走公司批准的签名，被拦就停）
   ⑦ 真机验证清单  ⑧ 耗电快检（S1 干净闲置一组）  ⑨ 更新文档「版本记录」表
   ⚠️ 本脚本顶部要更新：
      CURRENT_BASE_TAG="$NEW_VERSION"
      CURRENT_BASE_COMMIT="$NEW_TAG_COMMIT"
      CURRENT_FORK_BRANCH="$NEW_BRANCH"
      CURRENT_FORK_COMMIT="<推到 fork 后的 HEAD>"
      PATCHES=（新分支上的提交号；dry-run 里这些号只在临时克隆有效）
EOF
for p in "${NEW_PATCH_SHAS[@]}"; do info "     \"$p\""; done
info "临时目录保留在 $WORKDIR（不用了就 rm -rf）"
