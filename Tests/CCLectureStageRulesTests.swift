// 多媒体讲课模式「动态画板」P0 纯逻辑回归测试。
// 跑法：CCLectureStageRules.swift + 本文件经 `xcrun swift -swift-version 6 -default-isolation MainActor` 运行。
import Foundation

var pass = 0, fail = 0
@MainActor func check<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    if got == want { pass += 1; print("✅ \(name)") }
    else { fail += 1; print("❌ \(name)\n     得到 \(got)\n     期望 \(want)") }
}

func makeSlide(_ idx: Int, total: Int = 3, fid: String, kind: String = "image", oseq: Int? = nil) -> CCLectureSlide {
    CCLectureSlide(
        id: "cck-s\(idx)", surfaceID: "s\(idx)", idx: idx, total: total, fid: fid, kind: kind,
        title: "第\(idx)节", section: nil, caption: nil, src: "cc-file://f\(idx)",
        table: nil, tableCut: false, oseq: oseq ?? (idx * 100), fallbackText: ""
    )
}

// ── CCStageMeta 解析与合并 ────────────────────────────────────────────────

let tblJSON = #"{"deck":"log1","fid":"f1","idx":1,"total":3,"kind":"table","title":"对比","table":{"columns":["A","B"],"rows":[["1","2"]],"n_rows":1,"n_cols":2,"note":"注"}}"#
let fullMeta = CCStageMeta.parse(tblJSON)
check("表格 stage 解析", fullMeta?.table?.columns == ["A", "B"] && fullMeta?.table?.rows == [["1", "2"]] && fullMeta?.table?.note == "注" && fullMeta?.tableCut == false, true)

let cutJSON = #"{"deck":"log1","fid":"f1","idx":1,"total":3,"kind":"table","title":"对比","table_cut":true}"#
let cutMeta = CCStageMeta.parse(cutJSON)!
check("table_cut 解析", cutMeta.tableCut && cutMeta.table == nil, true)

let mergedKeep = CCStageMeta.merged(existing: fullMeta, incoming: cutMeta)
check("merged: table_cut 不覆盖已有完整 table", mergedKeep.table?.rows == [["1", "2"]] && mergedKeep.tableCut == false, true)

let partialMeta = CCStageMeta(deck: "log1", fid: "f1", idx: 1, total: 3, kind: "table", title: "", section: nil, caption: nil, src: nil, table: nil, tableCut: false)
let mergedPartial = CCStageMeta.merged(existing: fullMeta, incoming: partialMeta)
check("merged: 缺 table 的实时包保留已有 table 和标题", mergedPartial.table != nil && mergedPartial.title == "对比", true)

let mergedUpgrade = CCStageMeta.merged(existing: partialMeta, incoming: fullMeta!)
check("merged: 完整 table 升级实时部分包", mergedUpgrade.table?.columns == ["A", "B"] && mergedUpgrade.title == "对比", true)

let otherCard = CCStageMeta(deck: "log1", fid: "f2", idx: 2, total: 3, kind: "table", title: "另一张", section: nil, caption: nil, src: nil, table: nil, tableCut: true)
check("merged: 不同 fid 不复用旧 table", CCStageMeta.merged(existing: fullMeta, incoming: otherCard).table == nil, true)

check("无效/空 stage JSON → nil", CCStageMeta.parse(nil) == nil && CCStageMeta.parse("{}") == nil && CCStageMeta.parse("bad") == nil, true)
check("fileID 提取", makeSlide(1, fid: "f1").fileID, "f1")

// ── stageJSONFromLive ─────────────────────────────────────────────────────

check("老服务端无任何 stage attribute → nil",
      CCLectureStageRules.stageJSONFromLive(msgsJSON: "[]", deck: "", fid: "", idx: nil, total: nil) == nil, true)

let liveMsgs = #"[{"deleteSurface":{"surfaceId":"s1"}},{"createSurface":{"surfaceId":"s1","components":[{"id":"head","component":"Text","text":"🖼 **标题A**"},{"id":"sec","component":"Text","text":"第一章"},{"id":"v_vid","component":"Video","url":"cc-file://vid1"},{"id":"cap","component":"Text","text":"图注A"}]}}]"#
let liveStage = CCStageMeta.parse(CCLectureStageRules.stageJSONFromLive(msgsJSON: liveMsgs, deck: "d1", fid: "f1", idx: 2, total: 5))
check("live cc.ui 解析 video/title/section/caption/idx/total",
      liveStage?.deck == "d1" && liveStage?.fid == "f1" && liveStage?.idx == 2 && liveStage?.total == 5
      && liveStage?.kind == "video" && liveStage?.title == "标题A" && liveStage?.section == "第一章"
      && liveStage?.caption == "图注A" && liveStage?.src == "cc-file://vid1", true)

// ── initialOpen ───────────────────────────────────────────────────────────

let s1 = makeSlide(1, total: 3, fid: "f1")
let s2 = makeSlide(2, total: 3, fid: "f2")
let s3 = makeSlide(3, total: 3, fid: "f3")
let deck3 = [s1, s2, s3]
let playing2 = CCLectureStageRules.PlaybackSnapshot(fid: "f2", st: .playing, pos: 5, dur: 20)
let idleSnap = CCLectureStageRules.PlaybackSnapshot(fid: "f2", st: .idle, pos: 0, dur: 20)

let oCur = CCLectureStageRules.initialOpen(tappedLineID: s2.id, slides: deck3, playback: playing2, fidBelongsToDeck: true, fidBeforeFirstSlide: false, totalHint: 3)
check("打开当前播放卡 → following", oCur.mode == .following && oCur.display == .slide(1) && oCur.playingIndex == 1, true)

let oOld = CCLectureStageRules.initialOpen(tappedLineID: s1.id, slides: deck3, playback: playing2, fidBelongsToDeck: true, fidBeforeFirstSlide: false, totalHint: 3)
check("播到第 2 张时点第 1 张 → browsing", oOld.mode == .browsing && oOld.display == .slide(0) && oOld.playingIndex == 1, true)

let oIdle = CCLectureStageRules.initialOpen(tappedLineID: s3.id, slides: deck3, playback: idleSnap, fidBelongsToDeck: true, fidBeforeFirstSlide: false, totalHint: 3)
check("空闲回合点第 3 张 → historyIdle", oIdle.mode == .historyIdle && oIdle.display == .slide(2) && oIdle.playingIndex == nil, true)

let oPre = CCLectureStageRules.initialOpen(tappedLineID: nil, slides: [], playback: .init(fid: "f0", st: .playing, pos: 1, dur: nil), fidBelongsToDeck: true, fidBeforeFirstSlide: true, totalHint: 4)
check("无卡且前言在播 → following + text(f0, preamble, 4)", oPre.mode == .following && oPre.display == .text(fid: "f0", isPreamble: true, total: 4), true)

let oOther = CCLectureStageRules.initialOpen(tappedLineID: s1.id, slides: deck3, playback: .init(fid: "other9", st: .playing, pos: 2, dur: 10), fidBelongsToDeck: false, fidBeforeFirstSlide: false, totalHint: 3)
check("他轮在播时主动点开旧卡 → browsing 不抢屏", oOther.mode == .browsing && oOther.display == .slide(0) && oOther.playingIndex == nil, true)

// ── project：跟播 / 前言 / 1.5s 竞态 / stop=True 护栏 / 自由浏览 ────────────

let pFollow = CCLectureStageRules.project(
    slides: deck3, playback: playing2, currentMode: .following, currentDisplay: .slide(0),
    pendingTargetFid: nil, pendingSince: nil, alreadyPulledFid: nil,
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, totalHint: 3, now: 100
)
check("跟播自动翻到 f2", pFollow.mode == .following && pFollow.display == .slide(1) && pFollow.playingIndex == 1, true)

let pPreamble = CCLectureStageRules.project(
    slides: [s1], playback: .init(fid: "f0", st: .playing, pos: 2, dur: nil), currentMode: .following, currentDisplay: .slide(0),
    pendingTargetFid: nil, pendingSince: nil, alreadyPulledFid: nil,
    fidBelongsToDeck: true, fidBeforeFirstSlide: true, totalHint: 3, now: 100
)
check("前言 fid_0 → text(preamble) 过渡页", pPreamble.mode == .following && pPreamble.display == .text(fid: "f0", isPreamble: true, total: 3) && pPreamble.pendingTargetFid == nil, true)

let pRace0 = CCLectureStageRules.project(
    slides: [s1], playback: .init(fid: "f2", st: .playing, pos: 0.1, dur: nil), currentMode: .following, currentDisplay: .slide(0),
    pendingTargetFid: nil, pendingSince: nil, alreadyPulledFid: nil,
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, totalHint: 3, now: 100.0
)
check("竞态缓冲：card_2 未到时停在 slide(0) 不闪白", pRace0.display == .slide(0) && pRace0.pendingTargetFid == "f2" && pRace0.pendingSince == 100.0 && !pRace0.shouldPullHistory, true)

let pRace1 = CCLectureStageRules.project(
    slides: [s1], playback: .init(fid: "f2", st: .playing, pos: 1.1, dur: nil), currentMode: .following, currentDisplay: .slide(0),
    pendingTargetFid: "f2", pendingSince: 100.0, alreadyPulledFid: nil,
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, totalHint: 3, now: 101.0
)
check("竞态缓冲：1.0s 时暂不补拉", !pRace1.shouldPullHistory, true)

let pRace2 = CCLectureStageRules.project(
    slides: [s1], playback: .init(fid: "f2", st: .playing, pos: 1.6, dur: nil), currentMode: .following, currentDisplay: .slide(0),
    pendingTargetFid: "f2", pendingSince: 100.0, alreadyPulledFid: nil,
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, hasTextForFid: true, totalHint: 3, now: 101.5
)
check("竞态缓冲：1.5s 触发补拉且有正文时切文字页", pRace2.shouldPullHistory && pRace2.display == .text(fid: "f2", isPreamble: false, total: 3), true)

let pRaceNoText = CCLectureStageRules.project(
    slides: [s1], playback: .init(fid: "f2", st: .playing, pos: 2.0, dur: nil), currentMode: .following, currentDisplay: .slide(0),
    pendingTargetFid: "f2", pendingSince: 100.0, alreadyPulledFid: "f2",
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, hasTextForFid: false, totalHint: 3, now: 102.0
)
check("竞态缓冲：同一 fid 不重复补拉，2.0s 后切文字页", !pRaceNoText.shouldPullHistory && pRaceNoText.display == .text(fid: "f2", isPreamble: false, total: 3), true)

let pAllArrivedNoCard = CCLectureStageRules.project(
    slides: deck3, playback: .init(fid: "f4", st: .playing, pos: 0.1, dur: 12), currentMode: .following, currentDisplay: .slide(2),
    pendingTargetFid: nil, pendingSince: nil, alreadyPulledFid: nil,
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, hasTextForFid: true, totalHint: 3, now: 100.0
)
check("同轮所有卡已到、新段无卡 → 立即切文字页", pAllArrivedNoCard.display == .text(fid: "f4", isPreamble: false, total: 3) && pAllArrivedNoCard.pendingTargetFid == nil, true)

let pRaceArrived = CCLectureStageRules.project(
    slides: [s1, s2], playback: .init(fid: "f2", st: .playing, pos: 0.4, dur: nil), currentMode: .following, currentDisplay: .slide(0),
    pendingTargetFid: "f2", pendingSince: 100.0, alreadyPulledFid: nil,
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, totalHint: 3, now: 100.4
)
check("竞态缓冲：card_2 到达立即跳过去并清 pending", pRaceArrived.display == .slide(1) && pRaceArrived.pendingTargetFid == nil, true)

let pStop = CCLectureStageRules.project(
    slides: deck3, playback: idleSnap, currentMode: .following, currentDisplay: .slide(0),
    pendingTargetFid: "f2", pendingSince: 100.0, alreadyPulledFid: nil,
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, totalHint: 3, now: 105.0
)
check("stop=True 护栏：idle 时涌入新卡不翻页且清 pending", pStop.mode == .historyIdle && pStop.display == .slide(0) && pStop.pendingTargetFid == nil && !pStop.shouldPullHistory, true)

let pStopText = CCLectureStageRules.project(
    slides: deck3, playback: idleSnap, currentMode: .following, currentDisplay: .text(fid: "f4", isPreamble: false, total: 3),
    pendingTargetFid: nil, pendingSince: nil, alreadyPulledFid: nil,
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, hasTextForFid: true, totalHint: 3, now: 105.0
)
check("stop=True 护栏：文字页结束保持文字页", pStopText.mode == .historyIdle && pStopText.display == .text(fid: "f4", isPreamble: false, total: 3), true)

let pOtherGrace = CCLectureStageRules.project(
    slides: deck3, playback: .init(fid: "other9", st: .playing, pos: 0.1, dur: nil), currentMode: .historyIdle, currentDisplay: .slide(2),
    pendingTargetFid: nil, pendingSince: nil, alreadyPulledFid: nil,
    fidBelongsToDeck: false, fidBeforeFirstSlide: false, hasTextForFid: true, totalHint: 3, now: 110.0
)
check("跨轮新段无卡：0.4s 宽限期内暂留旧页", pOtherGrace.display == .slide(2) && pOtherGrace.pendingTargetFid == "other9", true)

let pOtherText = CCLectureStageRules.project(
    slides: deck3, playback: .init(fid: "other9", st: .playing, pos: 0.5, dur: nil), currentMode: .following, currentDisplay: .slide(2),
    pendingTargetFid: "other9", pendingSince: 110.0, alreadyPulledFid: nil,
    fidBelongsToDeck: false, fidBeforeFirstSlide: false, hasTextForFid: true, totalHint: 3, now: 110.4
)
check("跨轮新段无卡：过 0.4s 且已有正文 → 切文字页不补拉", pOtherText.display == .text(fid: "other9", isPreamble: false, total: 1) && !pOtherText.shouldPullHistory, true)

let pOtherBrowsing = CCLectureStageRules.project(
    slides: deck3, playback: .init(fid: "other9", st: .playing, pos: 3, dur: 15), currentMode: .browsing, currentDisplay: .slide(1),
    pendingTargetFid: nil, pendingSince: nil, alreadyPulledFid: nil,
    fidBelongsToDeck: false, fidBeforeFirstSlide: false, hasTextForFid: true, totalHint: 3, now: 110.0
)
check("手动 browsing 时别轮在播不抢屏", pOtherBrowsing.mode == .browsing && pOtherBrowsing.display == .slide(1), true)

let pBrowse = CCLectureStageRules.project(
    slides: deck3, playback: .init(fid: "f3", st: .playing, pos: 1, dur: 12), currentMode: .browsing, currentDisplay: .slide(0),
    pendingTargetFid: nil, pendingSince: nil, alreadyPulledFid: nil,
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, totalHint: 3, now: 110.0
)
check("browsing 期间保持本机页，仅更新 playingIndex", pBrowse.mode == .browsing && pBrowse.display == .slide(0) && pBrowse.playingIndex == 2, true)

let pCatchUp = CCLectureStageRules.project(
    slides: deck3, playback: playing2, currentMode: .browsing, currentDisplay: .slide(1),
    pendingTargetFid: nil, pendingSince: nil, alreadyPulledFid: nil,
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, totalHint: 3, now: 110.0
)
check("browsing 回到当前播放页 → following", pCatchUp.mode == .following && pCatchUp.display == .slide(1), true)

// ── manualPage & replayQueue ──────────────────────────────────────────────

check("manualPage 划离当前页 → browsing", CCLectureStageRules.manualPage(to: 0, slides: deck3, playback: playing2, deckActive: true, playingIndex: 1).0, .browsing)
check("manualPage 划回当前页 → following", CCLectureStageRules.manualPage(to: 1, slides: deck3, playback: playing2, deckActive: true, playingIndex: 1).0, .following)
check("manualPage 空闲态 → historyIdle", CCLectureStageRules.manualPage(to: 2, slides: deck3, playback: idleSnap, deckActive: false, playingIndex: nil).0, .historyIdle)

let rq = CCLectureStageRules.replayQueue(from: 0, slides: deck3)
check("replayQueue 从第 1 节拼后续 2 节", rq?.fid == "f1" && rq?.queue == ["f2", "f3"], true)

let many = (1...25).map { makeSlide($0, total: 25, fid: "fx\($0)") }
check("replayQueue 上限 16", CCLectureStageRules.replayQueue(from: 0, slides: many)?.queue.count, 16)
check("replayQueue 空 fid 返回 nil", CCLectureStageRules.replayQueue(from: 0, slides: [makeSlide(1, fid: "")]) == nil, true)

// ── CCStageHUDRules ───────────────────────────────────────────────────────

check("HUD 5 锁：playing 且全假 → 不常驻", CCStageHUDRules.shouldPinHUD(st: .playing, isPTTActive: false, isScrubbing: false, isVoiceOver: false), false)
check("HUD 5 锁：paused → 常驻", CCStageHUDRules.shouldPinHUD(st: .paused, isPTTActive: false, isScrubbing: false, isVoiceOver: false), true)
check("HUD 5 锁：idle → 常驻", CCStageHUDRules.shouldPinHUD(st: .idle, isPTTActive: false, isScrubbing: false, isVoiceOver: false), true)
check("HUD 5 锁：PTT → 常驻", CCStageHUDRules.shouldPinHUD(st: .playing, isPTTActive: true, isScrubbing: false, isVoiceOver: false), true)
check("HUD 5 锁：scrubbing → 常驻", CCStageHUDRules.shouldPinHUD(st: .playing, isPTTActive: false, isScrubbing: true, isVoiceOver: false), true)
check("HUD 5 锁：VoiceOver → 常驻", CCStageHUDRules.shouldPinHUD(st: .playing, isPTTActive: false, isScrubbing: false, isVoiceOver: true), true)

let liveLbl = CCStageHUDRules.timeLabel(pos: 18.7, dur: nil)
check("直播态 dur==nil 无分母", liveLbl.text == "LIVE 0:18 · 合成中" && liveLbl.isLive && liveLbl.progress == nil && !liveLbl.text.contains("/"), true)
let vodLbl = CCStageHUDRules.timeLabel(pos: 18, dur: 90)
check("点播态带分母与进度", vodLbl.text == "0:18 / 1:30" && !vodLbl.isLive && vodLbl.progress == 0.2, true)
check("超 1 小时格式化", CCStageHUDRules.formatClock(3665), "1:01:05")

check("primary: playing → pause", CCStageHUDRules.primaryAction(mode: .following, st: .playing, visibleIndex: 0, slides: deck3, playingFid: "f1"), .pause("f1"))
check("primary: paused → resume", CCStageHUDRules.primaryAction(mode: .following, st: .paused, visibleIndex: 0, slides: deck3, playingFid: "f1"), .resume("f1"))
check("primary: browsing → replay 含队列", CCStageHUDRules.primaryAction(mode: .browsing, st: .playing, visibleIndex: 0, slides: deck3, playingFid: "f2"), .replay(fid: "f1", queue: ["f2", "f3"]))
check("primary: idle → replay 含队列", CCStageHUDRules.primaryAction(mode: .historyIdle, st: .idle, visibleIndex: 1, slides: deck3, playingFid: nil), .replay(fid: "f2", queue: ["f3"]))
check("prev: 第 1 节禁用", CCStageHUDRules.prevAction(visibleIndex: 0, slides: deck3), .none)
check("prev: 第 2 节重播第 1 节含队列", CCStageHUDRules.prevAction(visibleIndex: 1, slides: deck3), .replay(fid: "f1", queue: ["f2", "f3"]))
check("next: 活跃轮发 skipSection", CCStageHUDRules.nextAction(deckActive: true, visibleIndex: 1, slides: deck3, playingFid: "f2"), .skipSection("f2"))
check("next: 历史轮发 replay 下一节", CCStageHUDRules.nextAction(deckActive: false, visibleIndex: 1, slides: deck3, playingFid: nil), .replay(fid: "f3", queue: []))
check("next: 历史轮末节禁用", CCStageHUDRules.nextAction(deckActive: false, visibleIndex: 2, slides: deck3, playingFid: nil), .none)

// ── Mac 悬停显示 HUD（shouldRevealOnHover）────────────────────────────────

let hp0 = CCStageHUDRules.HoverPoint(x: 100, y: 100)
let hEnter = CCStageHUDRules.shouldRevealOnHover(previous: nil, current: hp0, hudVisible: false, lastManualHideAt: nil, now: 10)
check("hover: 首次进入立即显示", hEnter.reveal && hEnter.nextPrevious == hp0, true)

let hJitter = CCStageHUDRules.shouldRevealOnHover(previous: hp0, current: .init(x: 101.5, y: 101), hudVisible: true, lastManualHideAt: nil, now: 11)
check("hover: 小于 3pt 微抖不续命", !hJitter.reveal && hJitter.nextPrevious == hp0, true)

let hMove = CCStageHUDRules.shouldRevealOnHover(previous: hp0, current: .init(x: 104, y: 100), hudVisible: false, lastManualHideAt: nil, now: 12)
check("hover: 移动 >= 3pt 立即显示", hMove.reveal && hMove.nextPrevious == .init(x: 104, y: 100), true)

let hCool = CCStageHUDRules.shouldRevealOnHover(previous: hp0, current: .init(x: 108, y: 100), hudVisible: false, lastManualHideAt: 10.0, now: 10.1)
check("hover: 单击隐藏后冷却期内微抖不弹回", !hCool.reveal && hCool.nextPrevious == .init(x: 108, y: 100), true)

let hAfterCool = CCStageHUDRules.shouldRevealOnHover(previous: .init(x: 108, y: 100), current: .init(x: 115, y: 100), hudVisible: false, lastManualHideAt: 10.0, now: 10.5)
check("hover: 冷却期后移动恢复显示", hAfterCool.reveal, true)

let hReenter = CCStageHUDRules.shouldRevealOnHover(previous: nil, current: hp0, hudVisible: false, lastManualHideAt: nil, now: 20)
check("hover: 离开窗口清空后同像素再进入仍显示", hReenter.reveal, true)

// ── 布局切换 & 正文切分高亮（CCStageLayout / CCStageTranscriptRules）─────────

check("layout: media <-> split 切换", CCStageLayout.media.toggled == .split && CCStageLayout.split.toggled == .media, true)
check("primary: idle 文字页重播 activeTextFid",
      CCStageHUDRules.primaryAction(mode: .historyIdle, st: .idle, visibleIndex: nil, activeTextFid: "ft9", slides: [], playingFid: nil),
      .replay(fid: "ft9", queue: []))

let chunks = CCStageTranscriptRules.split("第一句。「第二句！」\n\n第三句？\n第四句")
check("transcript split 保留引号与段落换行",
      chunks.map(\.text) == ["第一句。", "「第二句！」", "第三句？", "第四句"]
      && chunks[0].isParagraphBreak == false && chunks[2].isParagraphBreak == true && chunks[3].isParagraphBreak == true, true)
check("transcript split 空白返回空", CCStageTranscriptRules.split("  \n ").isEmpty, true)
check("transcript 直播态 dur==nil 不编造高亮", CCStageTranscriptRules.estimatedIndex(chunks: chunks, pos: 5, dur: nil) == nil, true)
let weighted = CCStageTranscriptRules.split("短句。这是一段特别特别特别长的句子用来检验字符权重映射。")
check("transcript 按字符权重映射 pos/dur",
      CCStageTranscriptRules.estimatedIndex(chunks: weighted, pos: 0.5, dur: 100) == 0
      && CCStageTranscriptRules.estimatedIndex(chunks: weighted, pos: 50, dur: 100) == 1
      && CCStageTranscriptRules.estimatedIndex(chunks: weighted, pos: 120, dur: 100) == 1, true)

// ── 整间房画板时间线（buildRoomTimeline / preferLatest）──────────────────────

let metaA = CCStageMeta(deck: "d1", fid: "fa", idx: 1, total: 1, kind: "image", title: "图A", section: nil, caption: nil, src: "cc-file://a", table: nil, tableCut: false)
let tlEntries: [CCLectureStageRules.TimelineEntry] = [
    .init(id: "ccr-f0", surfaceID: "", oseq: 10, isShowCard: false, stage: nil, turnLog: "d1", text: "前言文字"),
    .init(id: "ccr-fa", surfaceID: "", oseq: 19, isShowCard: false, stage: nil, turnLog: "d1", text: "图A讲解（早于卡到达也应去重）"),
    .init(id: "cck-a", surfaceID: "a", oseq: 20, isShowCard: true, stage: metaA, turnLog: "d1", text: "[图]"),
    .init(id: "ccr-empty", surfaceID: "", oseq: 25, isShowCard: false, stage: nil, turnLog: "d1", text: "  \n "),
    .init(id: "ccr-fb", surfaceID: "", oseq: 30, isShowCard: false, stage: nil, turnLog: "d2", text: "纯文字新回合"),
]
let tl = CCLectureStageRules.buildRoomTimeline(entries: tlEntries, maxSlides: 80)
check("roomTimeline 合并文字与 show 卡并按 fid 去重",
      tl.map(\.id) == ["ccr-f0", "cck-a", "ccr-fb"]
      && tl.map(\.kind) == ["text", "image", "text"]
      && tl.map(\.idx) == [1, 2, 3]
      && tl.allSatisfy { $0.total == 3 }, true)

let tlCap = CCLectureStageRules.buildRoomTimeline(
    entries: (1...10).map { .init(id: "ccr-x\($0)", surfaceID: "", oseq: $0, isShowCard: false, stage: nil, turnLog: "d", text: "第\($0)段") },
    maxSlides: 3
)
check("roomTimeline 超上限保留最新并重新编号",
      tlCap.map(\.id) == ["ccr-x8", "ccr-x9", "ccr-x10"] && tlCap.map(\.idx) == [1, 2, 3], true)

let oLatest = CCLectureStageRules.initialOpen(
    tappedLineID: nil, slides: tl, playback: .init(fid: "", st: .idle, pos: 0, dur: nil),
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, totalHint: 1, preferLatest: true
)
check("preferLatest 空闲打开停在最后一页", oLatest.mode == .historyIdle && oLatest.display == .slide(2), true)

let oLatestActive = CCLectureStageRules.initialOpen(
    tappedLineID: nil, slides: tl, playback: .init(fid: "fa", st: .playing, pos: 1, dur: 10),
    fidBelongsToDeck: true, fidBeforeFirstSlide: false, totalHint: 1, preferLatest: true
)
check("preferLatest 在播打开跳到当前播放页", oLatestActive.mode == .following && oLatestActive.display == .slide(1), true)

print("\n\(pass) 通过，\(fail) 失败")
exit(fail == 0 ? 0 : 1)
