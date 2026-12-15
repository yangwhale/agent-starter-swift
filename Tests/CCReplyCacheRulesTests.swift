// 「这段回复的完整音频在不在本地」＋ 播放 / 暂停按钮外的方框（`CCReplyCacheRules`）—— 2026-12-14。
//
// Chris 22:23：「如果音频已经下载到了本地，就把这个按钮加上方框，外边有一个框框，这样就能看出差别来了。」
//
// 要钉住的：
//   ① 文件名 → fid：只认 `<合法 fid>.m4a`（临时文件、别的后缀、路径穿越的名字都不算）；
//   ② 索引：fid → 缓存状态，房间互不串，nil fid（老记录）一律未缓存；
//   ③ 一个小世界（假磁盘 ＋ 跟 `CCReplyAudioStore` 同样的「后台写盘淘汰、回主线程重扫」）：
//      写盘那一刻变「已缓存」、预合成一口气推多段、**两段回主线程顺序颠倒也不丢**、淘汰掉的回到「未缓存」、
//      文件被删了用时发现回到「未缓存」、直播段整段到达 → 切到本地全程状态正确；
//   ④ 外观：只由「在不在本地」决定，读屏 / 悬停文字齐全且互异、描边细且半透明、减弱动态效果时不做动画；
//   ⑤ nonisolated 编译期断言（字节流 handler 在后台调 `fids`）。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCReplyCacheRules.swift VoiceAgent/CloseCrab/CCHistoryAudioRules.swift /tmp/swtest/
//   cp Tests/CCReplyCacheRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCReplyCacheRules.swift CCHistoryAudioRules.swift main.swift -o t && ./t'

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

typealias R = CCReplyCacheRules

// MARK: - ① 文件名 → fid

check("⭐ <fid>.m4a 认成 fid", R.fids(fileNames: ["a1b2.m4a"]) == ["a1b2"])
check("多个文件", R.fids(fileNames: ["x.m4a", "y_2.m4a", "z-3.m4a"]) == ["x", "y_2", "z-3"])
check("别的后缀不算", R.fids(fileNames: ["x.wav", "y.m4a.tmp", "z", ".DS_Store"]).isEmpty)
check("atomic 写盘的临时文件不算", R.fids(fileNames: [".dat.nosync1234.x.m4a.tmp"]).isEmpty)
check("非法 fid（带点、空格、中文）不算", R.fids(fileNames: ["a.b.m4a", "a b.m4a", "回复.m4a", ".m4a"]).isEmpty)
check("超长 fid 不算", R.fids(fileNames: [String(repeating: "a", count: 65) + ".m4a"]).isEmpty)
check("64 位刚好算", R.fids(fileNames: [String(repeating: "a", count: 64) + ".m4a"]).count == 1)
check("后缀大小写按原样（服务端只发小写 .m4a）", R.fids(fileNames: ["x.M4A"]).isEmpty)
check("空目录", R.fids(fileNames: []).isEmpty)

// MARK: - ② 索引

let idx: R.Index = ["jarvis": ["f1", "f2"], "tommy": ["f3"]]
check("⭐ 在索引里 ＝ 已缓存", R.isCached(idx, room: "jarvis", fid: "f1"))
check("⭐ 不在 ＝ 未缓存", !R.isCached(idx, room: "jarvis", fid: "f9"))
check("房间不串：别的房间有同名 fid 也不算", !R.isCached(idx, room: "jarvis", fid: "f3"))
check("没登记过的房间 ＝ 未缓存", !R.isCached(idx, room: "nobody", fid: "f1"))
check("⭐ fid 为 nil（老记录认不出是哪段）＝ 未缓存", !R.isCached(idx, room: "jarvis", fid: nil))
let rec = R.reconciled(idx, room: "jarvis", onDisk: ["f2", "f4"])
check("重扫：整个替换这个房间", rec["jarvis"] == ["f2", "f4"])
check("重扫：别的房间不动", rec["tommy"] == ["f3"])
check("重扫：新房间加进来", R.reconciled(idx, room: "new", onDisk: ["a"])["new"] == ["a"])
let miss = R.missing(idx, room: "jarvis", fid: "f1")
check("⭐ 文件没了 → 这一段未缓存", !R.isCached(miss, room: "jarvis", fid: "f1"))
check("文件没了：同房间别的段不动", R.isCached(miss, room: "jarvis", fid: "f2"))
check("文件没了：别的房间不动", miss["tommy"] == ["f3"])
check("文件没了：没登记的房间不凭空建", R.missing(idx, room: "nobody", fid: "x")["nobody"] == nil)

// MARK: - ③ 小世界：假磁盘 ＋ 跟 CCReplyAudioStore 一样的写法

/// 一个房间的目录：文件名 → 修改时间（＝ 最后收到 / 取回 / 播放）。
final class Disk {
    var files: [String: Date] = [:]
    var clock = Date(timeIntervalSince1970: 1_765_000_000)
    func tick() -> Date { clock = clock.addingTimeInterval(1); return clock }
    /// 后台那一半：写盘 ＋ 只留 20 段（`CCReplyAudioStore.makeHandler` / `prune`），返回当时留下的。
    func write(_ fid: String) -> Set<String> {
        files["\(fid).m4a"] = tick()
        let drop = Set(CCHistoryAudioRules.evict(files.map { (name: $0.key, lastUsed: $0.value) }, keep: 20))
        for n in drop { files[n] = nil }
        return R.fids(fileNames: Array(files.keys))
    }
    func touch(_ fid: String) { if files["\(fid).m4a"] != nil { files["\(fid).m4a"] = tick() } }
    var names: [String] { Array(files.keys) }
}

/// 主线程那一半（`CCReplyAudioStore` 的 index）。
struct Store {
    var index: R.Index = [:]
    let room = "jarvis"
    mutating func didStore(_ disk: Disk) { index = R.reconciled(index, room: room, onDisk: R.fids(fileNames: disk.names)) }
    func has(_ fid: String?) -> Bool { R.isCached(index, room: room, fid: fid) }
    func framed(_ fid: String?) -> Bool { R.look(index, room: room, fid: fid).framed }
}

// 预合成：服务端一口气推三段，每段写盘后回主线程
do {
    let disk = Disk()
    var st = Store()
    st.didStore(disk)
    check("开机空目录：没有框", !st.framed("p1"))
    _ = disk.write("p1"); st.didStore(disk)
    check("⭐ 预合成第一段写盘那一刻就有框", st.framed("p1"))
    check("还没到的第二段没有框", !st.framed("p2"))
    _ = disk.write("p2"); st.didStore(disk)
    _ = disk.write("p3"); st.didStore(disk)
    check("⭐ 三段都到了都带框", st.framed("p1") && st.framed("p2") && st.framed("p3"))
}

// 两段几乎同时到、回主线程顺序颠倒（后台各写各的）
do {
    let disk = Disk()
    var st = Store()
    let keptA = disk.write("A")      // A 先写盘
    let keptB = disk.write("B")      // B 后写盘
    // 回主线程：B 的先到、A 的后到
    st.didStore(disk)                // B 那次
    st.didStore(disk)                // A 那次 —— 照盘重扫，不用 keptA
    check("⭐ 顺序颠倒：A、B 都带框", st.framed("A") && st.framed("B"))
    // 反例：要是用后台带回来的「留下了哪些」，A 那份旧结果会把 B 盖掉 —— 这就是为什么要重扫
    var naive: R.Index = [:]
    naive = R.reconciled(naive, room: "jarvis", onDisk: keptB)
    naive = R.reconciled(naive, room: "jarvis", onDisk: keptA)
    check("（反例对照）用后台旧结果会丢 B", !R.isCached(naive, room: "jarvis", fid: "B"))
}

// 淘汰：只留 20 段，最旧的回到「未缓存」；刚播过的不被淘汰
do {
    let disk = Disk()
    var st = Store()
    for i in 1...20 { _ = disk.write("f\(i)"); st.didStore(disk) }
    check("20 段全带框", (1...20).allSatisfy { st.framed("f\($0)") })
    disk.touch("f1")                 // 刚本地播过最老的那段（`CCReplyAudioStore.touch`）
    _ = disk.write("f21"); st.didStore(disk)
    check("⭐ 第 21 段到了：被淘汰的（f2）框消失", !st.framed("f2"))
    check("刚播过的老段（f1）没被淘汰，框还在", st.framed("f1"))
    check("新来的 f21 带框", st.framed("f21"))
    check("索引里正好 20 段", st.index["jarvis"]?.count == 20)
}

// 文件被删了（不是我们淘汰的）：下次要用时发现 → 回到「未缓存」
do {
    let disk = Disk()
    var st = Store()
    _ = disk.write("g1"); st.didStore(disk)
    disk.files["g1.m4a"] = nil
    check("删了但还没人发现：索引里还在（不在 body 里扫盘）", st.has("g1"))
    st.index = R.missing(st.index, room: st.room, fid: "g1")      // `CCReplyAudioStore.url` 发现文件不在
    check("⭐ 发现文件没了：框消失", !st.framed("g1"))
}

// 直播段：先走直播流（未缓存）→ 整段音频到达（已缓存）→ 人点了切到本地（还是已缓存）→ 被淘汰（未缓存）
do {
    let disk = Disk()
    var st = Store()
    var playerLoaded = false
    check("直播中、文件没到：没有框", !st.framed("live"))
    _ = disk.write("live"); st.didStore(disk)
    check("⭐ 直播段完整音频到达那一刻：有框（还在听直播流）", st.framed("live") && !playerLoaded)
    playerLoaded = true                                    // 切到本地：本地播放器装上，索引不变
    disk.touch("live")
    check("切到本地后：框还在", st.framed("live") && playerLoaded)
    for i in 1...20 { _ = disk.write("n\(i)"); st.didStore(disk) }
    check("⭐ 后来被淘汰：框消失（播放器整段读进内存，还能放，但文件已不在本地）", !st.framed("live"))
}

// 历史回复按需取回（cc.audio → adopt，同一个目录、同一份索引）
do {
    let disk = Disk()
    var st = Store()
    check("历史回复没取回：在线", R.look(st.index, room: st.room, fid: "h1").accessibilityValue == "在线")
    _ = disk.write("h1"); st.didStore(disk)
    check("⭐ 取回落盘：已缓存到本地", R.look(st.index, room: st.room, fid: "h1").accessibilityValue == "已缓存到本地")
}

// MARK: - ④ 外观

let on = R.look(cached: true)
let off = R.look(cached: false)
check("⭐ 已缓存画框", on.framed)
check("⭐ 未缓存不画框", !off.framed)
check("⭐ 读屏：已缓存到本地（逐字）", on.accessibilityValue == "已缓存到本地")
check("⭐ 读屏：在线（逐字）", off.accessibilityValue == "在线")
check("⭐ 悬停：音频已在本地（逐字）", on.tooltip == "音频已在本地")
check("⭐ 悬停：在线播放（逐字）", off.tooltip == "在线播放")
check("两态文字互异", on.accessibilityValue != off.accessibilityValue && on.tooltip != off.tooltip)
check("look(index:) 跟 look(cached:) 一致", R.look(idx, room: "jarvis", fid: "f1") == on
    && R.look(idx, room: "jarvis", fid: "f9") == off && R.look(idx, room: "jarvis", fid: nil) == off)
check("描边细：1～2 pt（要求约 1.5）", R.strokeWidth >= 1 && R.strokeWidth <= 2)
check("描边半透明、但看得出：0.3～0.8", R.strokeOpacity >= 0.3 && R.strokeOpacity <= 0.8)
check("⭐ 减弱动态效果：不做动画", R.fade(reduceMotion: true) == nil)
if let d = R.fade(reduceMotion: false) {
    check("平常：很短的淡入（0 < 时长 ≤ 0.25 秒）", d > 0 && d <= 0.25)
} else {
    check("平常：要有淡入", false)
}

// MARK: - ⑥ 音频不完整（2026-12-15：服务端合成截断、补也没补全，`cc.reply-audio` 带 incomplete=1）

check("⭐ <fid>.partial ＋ <fid>.m4a → 不完整", R.partialFids(fileNames: ["f1.m4a", "f1.partial", "f2.m4a"]) == ["f1"])
check("⭐ 光有标记、音频被淘汰了 → 不算", R.partialFids(fileNames: ["f1.partial"]).isEmpty)
check("标记不算成音频文件", R.fids(fileNames: ["f1.partial"]).isEmpty)
check("非法 fid 的标记不认", R.partialFids(fileNames: ["../x.m4a", "../x.partial"]).isEmpty)
check("⭐ incomplete=1 留标记", R.keepsPartialMarker(attributes: ["fid": "f1", "incomplete": "1"]))
check("⭐ 完整版（没有 incomplete）删标记", !R.keepsPartialMarker(attributes: ["fid": "f1", "pre": "1"]))
check("incomplete 不是 1 不算", !R.keepsPartialMarker(attributes: ["incomplete": "0"]))
check("⭐ 不完整才有小字", R.partialNote(true) == "音频不完整" && R.partialNote(false) == nil)
let part = R.look(cached: true, partial: true)
check("⭐ 不完整也画框（文件确实在本地）", part.framed)
check("⭐ 不完整：读屏 / 悬停跟完整的不一样", part.accessibilityValue != on.accessibilityValue && part.tooltip != on.tooltip
    && part.accessibilityValue.contains("不完整") && part.tooltip.contains("不完整"))
check("完整 / 没缓存时跟老的一样", R.look(cached: true, partial: false) == on && R.look(cached: false, partial: true) == off)

// MARK: - ⑤ nonisolated

nonisolated func useFromNonisolated() -> Bool {
    R.fids(fileNames: ["a.m4a"]) == ["a"] && R.isCached(["r": ["a"]], room: "r", fid: "a")
        && R.look(cached: true).framed && R.fade(reduceMotion: true) == nil
        && R.partialFids(fileNames: ["a.m4a", "a.partial"]) == ["a"]
}
check("nonisolated 上下文可用（编译期断言）", useFromNonisolated())

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
