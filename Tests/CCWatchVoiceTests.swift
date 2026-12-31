// 手表「按住录音、松手发送」的协议与按钮外观（`CCWatchProtocol` 新增那一段）—— 2026-12-07。
//
// 要钉住的：
//   ① transferFile 的 metadata 往返：只认 kind=voice 且带非空 id；别的文件 / 缺 id 一律不认；
//   ② 结果消息往返：成功 error=nil、失败带原因、失败但原因空时给兜底文字；字段缺 / 类型错不认；
//      跟 state 消息互不误认；只用 plist 安全的值（String / Int）；
//   ③ 按钮外观：手机没连上 / 没房间压过待机和录音中，但**压不过发送中和结果** ——
//      松手后手机一断也得看见结果；文案跟手机说话条同一套（「松开发送」「已发给 jarvis」）、
//      失败时按钮上只写「没发出去」、原因放下一行并截断；准备中就显示「松开发送」（手指一接触就变绿）。
//
// 跑法（Tests/README.md 同一套）：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCVoiceNoteRules.swift VoiceAgent/CloseCrab/CCWatchProtocol.swift /tmp/swtest/
//   cp Tests/CCWatchVoiceTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCVoiceNoteRules.swift CCWatchProtocol.swift main.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0

func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("  ✗ \(label)\(detail.isEmpty ? "" : ": \(detail)")")
    }
}

typealias W = CCWatchProtocol

func plistSafe(_ d: [String: Any]) -> Bool {
    d.values.allSatisfy { $0 is String || $0 is Int }
}

// MARK: - ① metadata

let md = W.voiceMetadata(id: "C1")
check("⭐ metadata 往返", W.voiceClipID(fromMetadata: md) == "C1")
check("metadata plist 安全", plistSafe(md))
check("nil metadata 不认", W.voiceClipID(fromMetadata: nil) == nil)
check("别的 kind 不认", W.voiceClipID(fromMetadata: [W.kind: "photo", W.clipID: "C1"]) == nil)
check("缺 id 不认", W.voiceClipID(fromMetadata: [W.kind: W.voice]) == nil)
check("空 id 不认", W.voiceClipID(fromMetadata: W.voiceMetadata(id: "")) == nil)
check("id 类型错不认", W.voiceClipID(fromMetadata: [W.kind: W.voice, W.clipID: 7]) == nil)

// MARK: - ② 结果

let okMsg = W.voiceResultMessage(id: "C2", error: nil, room: "jarvis")
check("⭐ 成功往返", W.parseVoiceResult(okMsg) == .init(id: "C2", error: nil, room: "jarvis"))
check("结果 plist 安全", plistSafe(okMsg))
let bad = W.voiceResultMessage(id: "C3", error: "jarvis 不在房间里", room: "jarvis")
check("⭐ 失败带原因", W.parseVoiceResult(bad)?.error == "jarvis 不在房间里")
check("失败但原因空 ⇒ 兜底文字", W.parseVoiceResult(W.voiceResultMessage(id: "C4", error: "", room: ""))?.error == "手机没发出去")
check("缺 ok 不认", W.parseVoiceResult([W.kind: W.voiceResult, W.clipID: "C5"]) == nil)
check("ok 类型错不认", W.parseVoiceResult([W.kind: W.voiceResult, W.clipID: "C5", W.ok: "1"]) == nil)
check("缺 id 不认", W.parseVoiceResult([W.kind: W.voiceResult, W.ok: 1]) == nil)
check("缺 room 当空", W.parseVoiceResult([W.kind: W.voiceResult, W.clipID: "C6", W.ok: 1])?.room == "")
let stateMsg: [String: Any] = [W.kind: W.state, W.phase: "idle", W.room: "jarvis", W.seq: 3]
check("⭐ state 消息不会被当成结果", W.parseVoiceResult(stateMsg) == nil)
check("结果消息不会被当成录音 metadata", W.voiceClipID(fromMetadata: okMsg) == nil)
check("键名不撞", Set([W.kind, W.phase, W.room, W.seq, W.clipID, W.ok, W.why]).count == 7)
check("命令名不撞", Set([W.begin, W.end, W.ping, W.hello, W.state, W.voice, W.voiceResult]).count == 7)
check("等结果的超时比手机最长录音传输合理（10–60 秒）", W.voiceResultTimeout >= 10 && W.voiceResultTimeout <= 60)

// MARK: - ③ 按钮外观

func look(_ reach: Bool, _ ph: W.Phase?, _ n: CCVoiceNotePhase, _ room: String = "jarvis") -> (title: String, hint: String, icon: String, tone: CCVoiceNoteRules.Tone) {
    W.watchLook(reachable: reach, phonePhase: ph, note: n, room: room)
}

check("待机", look(true, .idle, .idle).title == "按住说话" && look(true, .idle, .idle).hint == "jarvis")
check("⭐ 手机没连上压过待机", look(false, .idle, .idle).title == "手机没连上")
check("手机没连上提示去开 App", look(false, nil, .idle).hint.contains("打开手机"))
check("没房间", look(true, .noRoom, .idle).title == "没有房间")
check("没连上优先于没房间", look(false, .noRoom, .idle).title == "手机没连上")
check("录音中手机断了 ⇒ 显示断了（按钮不能假装在工作）", look(false, .idle, .recording).title == "手机没连上")
check("⭐ 发送中手机断了 ⇒ 仍显示发送中", look(false, .idle, .sending).tone == .busy)
check("⭐ 结果压过没连上：已发", look(false, .idle, .sent).title == "已发给 jarvis")
check("结果压过没房间：失败", look(true, .noRoom, .failed("x")).title == "没发出去")
check("松得太快压过没连上", look(false, nil, .tooShort).title.contains("松得太快"))
check("⭐ 手指一接触（准备中）就变绿：松开发送", look(true, .idle, .starting).title == "松开发送" && look(true, .idle, .starting).tone == .live)
check("⭐ 在录：松开发送、绿档", look(true, .idle, .recording).title == "松开发送" && look(true, .idle, .recording).tone == .live)
check("失败：按钮只写没发出去，原因在下一行", look(true, .idle, .failed("手机没回应")) == ("没发出去", "手机没回应", "exclamationmark.triangle", .warn))
check("失败原因截到 14 字", look(true, .idle, .failed(String(repeating: "长", count: 30))).hint.count == 14)
check("已发显示的是传进来的房间名", look(true, .idle, .sent, "bunny").title == "已发给 bunny")
check("没房间名时已发写 bot", look(true, .idle, .sent, "").title == "已发给 bot")

check("⭐ 手表上滑取消：松开取消、红", W.watchLook(reachable: true, phonePhase: .idle, note: .recording, cancelArmed: true, room: "jarvis").title == "松开取消"
      && W.watchLook(reachable: true, phonePhase: .idle, note: .recording, cancelArmed: true, room: "jarvis").tone == .cancel)
check("手表已取消压过没连上", look(false, .idle, .cancelled).title == "已取消")
check("没按着时取消标记不起作用", W.watchLook(reachable: true, phonePhase: .idle, note: .idle, cancelArmed: true, room: "j").tone == .idle)

// MARK: - 手表当遥控：录音阶段编解码

let phases: [CCVoiceNotePhase] = [.idle, .starting, .recording, .sending, .sent, .tooShort, .cancelled, .failed("jarvis 不在房间里"), .failed("")]
check("⭐ 阶段往返无损", phases.allSatisfy { W.decodeNote(W.encodeNote($0)) == $0 })
check("认不出 / nil ⇒ nil", W.decodeNote("weird") == nil && W.decodeNote(nil) == nil)
check("原因里带冒号也无损", W.decodeNote(W.encodeNote(.failed("a:b"))) == .failed("a:b"))
check("遥控命令名不撞", Set([W.pttDown, W.pttUp, W.pttCancel, W.begin, W.end, W.ping, W.hello, W.state, W.voice, W.voiceResult]).count == 10)
check("阶段键不跟别的键撞", ![W.kind, W.phase, W.room, W.seq, W.clipID, W.ok, W.why].contains(W.noteKey))

// MARK: - ④ 左右滑选 bot（12-09 21:15）

check("⭐ 往左滑 ⇒ 下一个", W.swipeStep(dx: -40, dy: 5) == 1)
check("⭐ 往右滑 ⇒ 上一个", W.swipeStep(dx: 40, dy: -5) == -1)
check("拖得不够远不算", W.swipeStep(dx: -20, dy: 0) == 0)
check("斜着往上拖（取消手势）不算换人", W.swipeStep(dx: -40, dy: -40) == 0)
let rs = ["jarvis", "tiemu", "hulk"]
check("⭐ 下一个", W.neighbor(of: "jarvis", in: rs, step: 1) == "tiemu")
check("⭐ 首尾相接（往后）", W.neighbor(of: "hulk", in: rs, step: 1) == "jarvis")
check("⭐ 首尾相接（往前）", W.neighbor(of: "jarvis", in: rs, step: -1) == "hulk")
check("只有一个房间没得换", W.neighbor(of: "jarvis", in: ["jarvis"], step: 1) == nil)
check("当前不在列表 ⇒ 第一个", W.neighbor(of: "gone", in: rs, step: 1) == "jarvis")
check("录音 metadata 带房间名", W.voiceRoom(W.voiceMetadata(id: "C9", room: "tiemu")) == "tiemu")
check("旧版 metadata 不带房间 ⇒ 空", W.voiceRoom([W.kind: W.voice, W.clipID: "C9"]) == "")
check("带房间的 metadata 仍 plist 安全且认 id",
      plistSafe(W.voiceMetadata(id: "C9", room: "tiemu")) && W.voiceClipID(fromMetadata: W.voiceMetadata(id: "C9", room: "tiemu")) == "C9")

// 静音双向同步、结果跟着回执回来（2026-12-30）
check("⭐ 手机说了算：没点过就照手机的", W.shownMuted(phone: true, want: nil, since: 0) == (true, false))
check("⭐ 刚点了静音、手机旧值晚到：不翻回去", W.shownMuted(phone: false, want: true, since: 1) == (true, true))
check("⭐ 手机确认了：不再等", W.shownMuted(phone: true, want: true, since: 1) == (true, false))
check("⭐ 一直没确认：过了时间照手机的", W.shownMuted(phone: false, want: true, since: W.muteSettle) == (false, false))
check("时钟倒退：照手机的，不卡住", W.shownMuted(phone: false, want: true, since: -5) == (false, false))
check("⭐ 刚换过人，上一个人的状态不认", !W.stateIsForPicked("jarvis", picked: "hulk", rooms: ["jarvis", "hulk"]))
check("选的就是它：认", W.stateIsForPicked("hulk", picked: "hulk", rooms: ["jarvis", "hulk"]))
check("没选过：认", W.stateIsForPicked("jarvis", picked: "", rooms: ["jarvis"]))
check("选的那个已经被删了：认手机给的", W.stateIsForPicked("jarvis", picked: "gone", rooms: ["jarvis"]))
check("没有房间：认（按钮要变灰）", W.stateIsForPicked("", picked: "hulk", rooms: ["hulk"]))
check("还没有结果的回执不当成结果", W.parseVoiceResult([W.kind: W.voicePending, W.clipID: "C9"]) == nil)
check("⭐ 问结果的间隔比超时短", W.voiceCheckInterval * 3 < W.voiceResultTimeout)

// MARK: - ⑤ 大圆点头像 emoji（2026-12-30）

let allKeys = [W.kind, W.phase, W.room, W.seq, W.dataKey, W.clipID, W.ok, W.why,
               W.rooms, W.names, W.avatars, W.askTexts, W.askShorts, W.textKey, W.mutedKey, W.noteKey]
check("头像键不跟任何已有键撞", Set(allKeys).count == allKeys.count)
let avEmoji = W.watchAvatar(reachable: true, phonePhase: .idle, note: .idle, avatar: "🤖", displayName: "Jarvis", room: "jarvis")
check("⭐ 待机有 emoji ⇒ 显示 emoji", avEmoji?.glyph == "🤖" && avEmoji?.isCustom == true)
let avTrim = W.watchAvatar(reachable: true, phonePhase: .idle, note: .idle, avatar: " 🐰 \n", displayName: "Bunny", room: "bunny")
check("emoji 去掉首尾空白", avTrim?.glyph == "🐰" && avTrim?.isCustom == true)
let avZWJ = W.watchAvatar(reachable: true, phonePhase: .idle, note: .idle, avatar: "🐻‍❄️", displayName: "Bear", room: "bear")
check("复合 emoji 完整保留", avZWJ?.glyph == "🐻‍❄️" && avZWJ?.isCustom == true)
let avZh = W.watchAvatar(reachable: true, phonePhase: .idle, note: .idle, avatar: nil, displayName: "小爱同学", room: "xiaoaitongxue")
check("⭐ 无头像 ⇒ 显示名首字（中文）", avZh?.glyph == "小" && avZh?.isCustom == false)
let avEn = W.watchAvatar(reachable: true, phonePhase: .idle, note: .idle, avatar: "   ", displayName: "", room: "jarvis")
check("⭐ 空白头像且无显示名 ⇒ 房间名首字大写", avEn?.glyph == "J" && avEn?.isCustom == false)
check("无头像无名字无房间 ⇒ nil", W.watchAvatar(reachable: true, phonePhase: .idle, note: .idle, avatar: nil, displayName: "", room: "") == nil)
check("未收到首包且无房间 ⇒ nil", W.watchAvatar(reachable: true, phonePhase: nil, note: .idle, avatar: nil, displayName: "", room: "") == nil)
check("⭐ 手机没连上 ⇒ 让位给断线图标", W.watchAvatar(reachable: false, phonePhase: .idle, note: .idle, avatar: "🤖", displayName: "Jarvis", room: "jarvis") == nil)
check("⭐ 没房间 ⇒ 让位给无房间图标", W.watchAvatar(reachable: true, phonePhase: .noRoom, note: .idle, avatar: "🤖", displayName: "Jarvis", room: "jarvis") == nil)
let busyNotes: [CCVoiceNotePhase] = [.starting, .recording, .sending, .sent, .tooShort, .cancelled, .failed("err")]
check("⭐ 录音 / 发送 / 结果 / 失败 ⇒ 全都让位不盖住状态图标",
      busyNotes.allSatisfy { W.watchAvatar(reachable: true, phonePhase: .idle, note: $0, avatar: "🤖", displayName: "Jarvis", room: "jarvis") == nil })

// MARK: - ⑥ 头像底色（与 CCAvatarTint 同源）与固定圆圈直径（2026-12-30）

check("色板保持 7 组", W.avatarTintPalette.count == 7)
check("⭐ jarvis 底色锚点（薰衣草）", W.avatarTint(for: "jarvis") == (0xEDE3F7, 0x3A2D4D))
check("⭐ tiemu 底色锚点（樱粉）", W.avatarTint(for: "tiemu") == (0xFBE3EC, 0x4D2A37))
check("bunny 底色锚点（薄荷）", W.avatarTint(for: "bunny") == (0xDFF0E3, 0x24402D))
check("hulk 底色锚点（青）", W.avatarTint(for: "hulk") == (0xDDF2F1, 0x1F4442))
check("空房间名取色不崩且稳定", W.avatarTint(for: "") == W.avatarTint(for: ""))
check("中文房间名取色落在色板内", W.avatarTintPalette.contains { $0 == W.avatarTint(for: "小爱") })
check("⭐ Ultra 49mm 固定直径（预留左右竖条 76pt）", W.watchCircleDiameter(width: 205, height: 140) == 129)
check("41mm 固定直径", W.watchCircleDiameter(width: 176, height: 118) == 100)
check("高度更窄时按高度减 8 取整", W.watchCircleDiameter(width: 205, height: 100.7) == 92)
check("极小尺寸保底 64pt", W.watchCircleDiameter(width: 100, height: 50) == 64)
check("左右竖条预留宽能放下两条竖条加间距", W.askBarReserve >= W.askBarWidth * 2 + 12)

// MARK: - ⑦ 表冠切房间（2026-12-30）

check("表冠前转一格 ⇒ +1", W.crownStep(from: 0, to: 1, span: 100) == 1)
check("表冠后转一格 ⇒ -1", W.crownStep(from: 1, to: 0, span: 100) == -1)
check("⭐ 表冠跨界 99 → 0 ⇒ +1", W.crownStep(from: 99, to: 0, span: 100) == 1)
check("⭐ 表冠跨界 0 → 99 ⇒ -1", W.crownStep(from: 0, to: 99, span: 100) == -1)
check("表冠没动 ⇒ 0", W.crownStep(from: 5, to: 5, span: 100) == 0)
check("表冠 span <= 0 ⇒ 0", W.crownStep(from: 0, to: 1, span: 0) == 0)
check("⭐ 准备 / 录音 / 发送中禁止表冠切房间",
      !W.crownCanSwitch(note: .starting) && !W.crownCanSwitch(note: .recording) && !W.crownCanSwitch(note: .sending))
check("⭐ 待机与结果提示允许表冠切房间",
      W.crownCanSwitch(note: .idle) && W.crownCanSwitch(note: .sent) && W.crownCanSwitch(note: .failed("x")))

do {
    check("表冠默认每切一格阈值为 2", W.crownDetentsPerStep == 2)

    var p = 0
    check("⭐ 前转第 1 格不切，累计 +1", W.accumulateCrown(pending: &p, delta: 1) == 0 && p == 1)
    check("⭐ 前转第 2 格产出 +1 并清零", W.accumulateCrown(pending: &p, delta: 1) == 1 && p == 0)
    check("⭐ 后转第 1 格不切，累计 -1", W.accumulateCrown(pending: &p, delta: -1) == 0 && p == -1)
    check("⭐ 后转第 2 格产出 -1 并清零", W.accumulateCrown(pending: &p, delta: -1) == -1 && p == 0)

    p = 1
    check("⭐ 正向累计后反向清零并记新方向", W.accumulateCrown(pending: &p, delta: -1) == 0 && p == -1)
    check("反向再转 1 格产出 -1 并清零", W.accumulateCrown(pending: &p, delta: -1) == -1 && p == 0)

    p = -1
    check("⭐ 负向累计后反向不误切", W.accumulateCrown(pending: &p, delta: 1) == 0 && p == 1)

    p = 0
    check("单次快转 +3 只产出 +1 并清零", W.accumulateCrown(pending: &p, delta: 3) == 1 && p == 0)

    p = 1
    check("反向快转 -2 直接产出 -1 并清零", W.accumulateCrown(pending: &p, delta: -2) == -1 && p == 0)

    p = 1
    check("delta = 0 保持原累计不变", W.accumulateCrown(pending: &p, delta: 0) == 0 && p == 1)
    check("threshold <= 0 保持原累计不变", W.accumulateCrown(pending: &p, delta: 1, threshold: 0) == 0 && p == 1)

    p = 0
    let s1 = W.accumulateCrown(pending: &p, delta: W.crownStep(from: 99, to: 0))
    let s2 = W.accumulateCrown(pending: &p, delta: W.crownStep(from: 0, to: 1))
    check("⭐ 跨界 99 → 0 → 1 攒满 2 格产出 +1", s1 == 0 && s2 == 1 && p == 0)
}

// MARK: - ⑧ 边缘跟手翻页与大圆点防误触（2026-12-31）

do {
    check("边缘热区覆盖圆点两侧留白（176 / 100 ⇒ 38）", W.edgeSwipeWidth(pageWidth: 176, circleDiameter: 100) == 38)
    check("边缘热区保底 36pt（200 / 160 ⇒ 36）", W.edgeSwipeWidth(pageWidth: 200, circleDiameter: 160) == 36)
    check("边缘热区不超过半屏（60 / 50 ⇒ 30）", W.edgeSwipeWidth(pageWidth: 60, circleDiameter: 50) == 30)
    check("⭐ 落点左侧边缘 ⇒ leading", W.edgeSwipeStart(x: 20, pageWidth: 200, edgeWidth: 38) == .leading)
    check("⭐ 落点右侧边缘 ⇒ trailing", W.edgeSwipeStart(x: 180, pageWidth: 200, edgeWidth: 38) == .trailing)
    check("⭐ 落点中间大圆点 ⇒ nil", W.edgeSwipeStart(x: 100, pageWidth: 200, edgeWidth: 38) == nil)
    check("位移不足 10pt 方向锁待定", W.edgeSwipeShouldLock(edge: .trailing, dx: -5, dy: 1) == nil)
    check("⭐ 右边缘向左水平拖锁定", W.edgeSwipeShouldLock(edge: .trailing, dx: -14, dy: 3) == true)
    check("⭐ 右边缘向右拖（朝外）拒绝", W.edgeSwipeShouldLock(edge: .trailing, dx: 14, dy: 0) == false)
    check("⭐ 左边缘向右水平拖锁定", W.edgeSwipeShouldLock(edge: .leading, dx: 14, dy: 3) == true)
    check("边缘竖直拖拒绝", W.edgeSwipeShouldLock(edge: .leading, dx: 4, dy: -16) == false)
    check("边缘方向斜率阈值为 0.7", W.edgeSwipeSlope == 0.7)
    check("⭐ 边缘 45 度斜上/斜下往里滑锁定",
          W.edgeSwipeShouldLock(edge: .leading, dx: 10, dy: -10) == true
          && W.edgeSwipeShouldLock(edge: .trailing, dx: -10, dy: 10) == true)
    let rad55 = 55.0 * Double.pi / 180.0
    check("⭐ 边缘 55 度斜滑往里锁定",
          W.edgeSwipeShouldLock(edge: .leading, dx: 20 * cos(rad55), dy: -20 * sin(rad55)) == true
          && W.edgeSwipeShouldLock(edge: .trailing, dx: -20 * cos(rad55), dy: 20 * sin(rad55)) == true)
    let rad60 = 60.0 * Double.pi / 180.0
    check("⭐ 边缘 60 度斜滑拒绝",
          W.edgeSwipeShouldLock(edge: .leading, dx: 20 * cos(rad60), dy: -20 * sin(rad60)) == false
          && W.edgeSwipeShouldLock(edge: .trailing, dx: -20 * cos(rad60), dy: 20 * sin(rad60)) == false)
    check("⭐ 右边缘拖过 35% 翻下一个", W.pageSwipeTarget(edge: .trailing, offset: -80, predictedOffset: -80, pageWidth: 200) == 1)
    check("⭐ 右边缘拖不够 35% 且未快甩回弹", W.pageSwipeTarget(edge: .trailing, offset: -40, predictedOffset: -50, pageWidth: 200) == 0)
    check("⭐ 右边缘快甩预测超 50% 翻下一个", W.pageSwipeTarget(edge: .trailing, offset: -20, predictedOffset: -120, pageWidth: 200) == 1)
    check("⭐ 左边缘拖过 35% 翻上一个", W.pageSwipeTarget(edge: .leading, offset: 80, predictedOffset: 80, pageWidth: 200) == -1)
    check("⭐ 左边缘拖一半回弹", W.pageSwipeTarget(edge: .leading, offset: 30, predictedOffset: 40, pageWidth: 200) == 0)
    check("快甩位移太小（< 16pt）不提交", W.pageSwipeTarget(edge: .leading, offset: 10, predictedOffset: 150, pageWidth: 200) == 0)
    check("长按确认时长为 0.15 秒", W.holdToRecordDelay == 0.15)
    check("⭐ 确认期内轻微抖动不放弃", !W.holdShouldAbort(dx: 8, dy: -10))
    check("⭐ 确认期内横向移 12pt 放弃录音", W.holdShouldAbort(dx: 12, dy: 0) && W.holdShouldAbort(dx: -20, dy: 2))
    check("⭐ 确认期内竖向移 24pt 放弃录音", W.holdShouldAbort(dx: 0, dy: -24))

    check("⭐ 落点交界处（x == edgeWidth）优先归边缘不进圆点",
          W.classifyTouch(x: 38, y: 70, pageWidth: 205, pageHeight: 140, edgeWidth: 38, circleDiameter: 129) == .edge(.leading))
    check("⭐ 右缘落点（含交界）只归边缘",
          W.classifyTouch(x: 167, y: 70, pageWidth: 205, pageHeight: 140, edgeWidth: 38, circleDiameter: 129) == .edge(.trailing)
          && W.classifyTouch(x: 195, y: 70, pageWidth: 205, pageHeight: 140, edgeWidth: 38, circleDiameter: 129) == .edge(.trailing))
    check("⭐ 居中圆点内部归 circle",
          W.classifyTouch(x: 102.5, y: 70, pageWidth: 205, pageHeight: 140, edgeWidth: 38, circleDiameter: 129) == .circle)
    check("⭐ 非边缘且在圆点外四角归 none（不触圆点）",
          W.classifyTouch(x: 50, y: 2, pageWidth: 205, pageHeight: 140, edgeWidth: 38, circleDiameter: 129) == .none)

    var g = W.HoldGate()
    check("⭐ 空闲时 cancel 不触发计时器", !g.armed && g.cancel() == .none)
    check("⭐ 确认期内按下 ⇒ schedule(0.15)", g.begin(canStart: true, isHeld: false) == .schedule(0.15) && g.armed)
    check("⭐ 确认期内未移动抬手 ⇒ cancelTooShort（照常提示松得太快）", g.end() == .cancelTooShort && !g.armed)
    check("⭐ 确认期内抬手后晚到的计时器不触发录音", g.timerFired(canStart: true) == .none)

    _ = g.begin(canStart: true, isHeld: false)
    check("⭐ 确认期内系统取消（silent: true）⇒ cancelTimer（静默，不提示）", g.end(silent: true) == .cancelTimer && !g.armed)

    _ = g.begin(canStart: true, isHeld: false)
    check("⭐ 确认期内横滑 ⇒ cancelTimer 并锁定本次触摸", g.move(dx: -14, dy: 0) == .cancelTimer && g.aborted)
    check("横滑放弃后同一次触摸再按不重触发", g.begin(canStart: true, isHeld: false) == .none)
    check("横滑放弃后晚到的计时器不触发录音", g.timerFired(canStart: true) == .none)
    check("⭐ 横滑放弃后抬手 ⇒ none（静默，不走 release）", g.end() == .none && !g.aborted)

    check("⭐ 确认期内竖滑 ⇒ cancelTimer 并抬手静默", {
        _ = g.begin(canStart: true, isHeld: false)
        return g.move(dx: 0, dy: -26) == .cancelTimer && g.end() == .none && !g.aborted
    }())

    _ = g.begin(canStart: true, isHeld: false)
    check("⭐ 翻页锁定调用 cancel() 取消计时器且不锁死下一次按住",
          g.cancel() == .cancelTimer && !g.armed && !g.aborted)
    check("翻页锁定后晚到计时器静默，下一次按住仍可正常启动",
          g.timerFired(canStart: true) == .none && g.begin(canStart: true, isHeld: false) == .schedule(0.15))
    _ = g.end()

    _ = g.begin(canStart: true, isHeld: false)
    check("⭐ 满 0.15 秒后计时器触发 startRecording", g.timerFired(canStart: true) == .startRecording && !g.armed)
    check("⭐ 开录后抬手 ⇒ releaseRecording", g.end() == .releaseRecording)

    _ = g.begin(canStart: true, isHeld: false)
    check("计时器到期时已不可说 ⇒ none", g.timerFired(canStart: false) == .none && !g.armed)

    var s = W.PagerSettle()
    check("空闲时 flush 无效", s.flush() == (false, nil))
    let t1 = s.begin(targetRoom: "hulk")
    check("⭐ 翻页收尾中 isSettling 为 true", s.isSettling)
    let f1 = s.flush()
    check("⭐ 连续快滑打断：flush 立刻产出 hulk 并结束收尾", f1.flushed && f1.targetRoom == "hulk" && !s.isSettling)
    check("⭐ 被打断后的旧动画 completion 被忽略，不重复切房", s.complete(token: t1) == (false, nil))

    let t2 = s.begin(targetRoom: "tommy")
    let t3 = s.begin(targetRoom: "bunny")
    check("旧 token t2 失效，t3 正常提交 bunny",
          s.complete(token: t2) == (false, nil) && s.complete(token: t3) == (true, "bunny") && !s.isSettling)
    check("重复 complete 同一 token 幂等忽略", s.complete(token: t3) == (false, nil))

    let tb = s.begin(targetRoom: nil)
    let fb = s.flush()
    check("⭐ 回弹中被打断：flush 返回 nil（不切房）且旧 token 失效",
          fb.flushed && fb.targetRoom == nil && s.complete(token: tb) == (false, nil))

    let tc = s.begin(targetRoom: "hulk")
    s.cancel()
    check("cancel 取消收尾且不提交目标房间",
          !s.isSettling && s.complete(token: tc) == (false, nil) && s.flush() == (false, nil))

    let rooms = ["jarvis", "hulk", "tommy", "bunny"]
    var cur = "jarvis"
    for _ in 0..<3 {
        if let nxt = W.neighbor(of: cur, in: rooms, step: 1) {
            _ = s.begin(targetRoom: nxt)
            let fl = s.flush()
            if let r = fl.targetRoom { cur = r }
        }
    }
    check("⭐ 连续快滑 3 下全部打断收尾：jarvis → bunny 不丢页", cur == "bunny" && !s.isSettling)
}

print("通过 \(passed) 条，失败 \(failed) 条")
exit(failed == 0 ? 0 : 1)
