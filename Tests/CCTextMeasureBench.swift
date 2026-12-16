// 量字开销基准（12-16 晚，Chris 18:29「聊天页切出去再回来整块黑了，半天刷不出来」）。
//
// Linux 上没有 TextKit，量不了真机耗时。这里数的是 **TextKit 要排出来的行片段数** —— 排版的工作量基本跟它成正比
// （每个行片段一次断行 ＋ 字形定位）—— 用一个按词贪心折行的假排版器（同 `CCTextFitRulesTests` ⑥）模拟
// `CCTextMeasurer` 被 SwiftUI 问尺寸的过程，对比修前修后：
//   - 修前（da117af）：每个气泡一套量字器、缓存挂在气泡自己的 Coordinator 上；探最窄真按 1pt 排（每个字形一行）；
//   - 修后：全 app 一个量字器、按「原文 ＋ 样式 ＋ 提议」缓存；探最窄由理想尺寸推，不排版。
// 每建一行气泡，HStack 问三次：宽 0（探最窄）、宽 ∞（探最宽）、实际分到的宽（iPhone 约 245pt）。
//
// 消息长度取 jarvis 房间最近 200 条（App 本地只留 200 条，`CCChatHistory.keep`）的真实字数，
// 正文按真实比例合成（约 64% 汉字、每 60 字左右一个换行）—— 不把聊天原文放进仓库。
// 传一个 JSON 字符串数组的文件做参数，就改用那份真实原文。
//
// 跑法：
//   mkdir -p /tmp/swbench && cp VoiceAgent/CloseCrab/CCTextFitRules.swift /tmp/swbench/
//   cp Tests/CCTextMeasureBench.swift /tmp/swbench/main.swift
//   docker run --rm -v /tmp/swbench:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -O -swift-version 6 -default-isolation MainActor CCTextFitRules.swift main.swift -o b && ./b [texts.json]'

import Foundation

let lengths = [465, 152, 364, 413, 30, 41, 75, 1001, 487, 1001, 569, 44, 334, 1247, 1661, 209, 17, 128, 19, 649, 627, 52, 15, 2,
               161, 409, 110, 1001, 364, 133, 210, 139, 158, 1001, 810, 505, 90, 1394, 112, 244, 752, 78, 258, 483, 68, 53, 832,
               429, 504, 87, 735, 238, 43, 227, 382, 57, 981, 664, 668, 50, 1080, 428, 140, 401, 108, 368, 1143, 742, 272, 49, 78,
               536, 128, 367, 42, 381, 123, 740, 209, 44, 57, 384, 137, 128, 41, 569, 81, 204, 216, 16, 335, 366, 228, 279, 1001,
               644, 110, 509, 629, 7, 217, 347, 47, 165, 204, 395, 212, 25, 451, 107, 1, 21, 214, 278, 318, 587, 274, 188, 761,
               213, 113, 791, 35, 509, 1001, 798, 96, 296, 47, 232, 510, 691, 225, 25, 345, 82, 340, 32, 265, 14, 1001, 747, 364,
               529, 302, 655, 351, 665, 28, 5, 64, 373, 37, 364, 80, 204, 487, 1308, 40, 63, 110, 472, 138, 172, 11, 1001, 223,
               112, 930, 1001, 674, 294, 323, 170, 191, 1246, 1001, 482, 64, 744, 150, 313, 515, 25, 141, 107, 131, 310, 15, 228,
               90, 450, 65, 190, 333, 983, 1332, 25, 30, 674]

func synth(_ n: Int, seed: Int) -> String {
    let cjk = Array("的一是在不了有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经")
    let words = ["TPU", "MaxText", "gmm_v2", "PR", "#7044", "FP8", "all-gather", "HBM", "kernel", "ok"]
    var s = ""
    var i = 0
    var rng = UInt64(seed &* 2_654_435_761 &+ 1)
    func next() -> Int { rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(rng >> 33) }
    while s.count < n {
        i += 1
        if i % 60 == 0 { s.append("\n"); continue }
        if next() % 100 < 64 { s.append(cjk[next() % cjk.count]) } else { s += words[next() % words.count] + " " }
    }
    return String(s.prefix(n))
}

var texts: [String]
if CommandLine.arguments.count > 1, let d = FileManager.default.contents(atPath: CommandLine.arguments[1]),
   let arr = try? JSONSerialization.jsonObject(with: d) as? [String] {
    texts = Array(arr.prefix(200))
    print("原文：\(CommandLine.arguments[1])，\(texts.count) 条")
} else {
    texts = lengths.enumerated().map { synth($0.element, seed: $0.offset) }
    print("合成正文（真实字数），\(texts.count) 条")
}
print("总字数 \(texts.reduce(0) { $0 + $1.count })，最长 \(texts.map(\.count).max() ?? 0)")

// 假排版器：返回（行片段数，用到的最宽一行）。汉字 16pt、ASCII 8.5pt；放不下的单元按字硬折，每行至少一个字。
func charWidth(_ c: Character) -> Double { c.isASCII ? 8.5 : 16 }
func units(_ line: Substring) -> [Substring] {
    var out: [Substring] = []
    var start = line.startIndex
    var i = line.startIndex
    while i < line.endIndex {
        let c = line[i]
        if c.isASCII && c != " " { i = line.index(after: i); continue }
        if start < i { out.append(line[start ..< i]) }
        let n = line.index(after: i)
        out.append(line[i ..< n])
        i = n
        start = n
    }
    if start < line.endIndex { out.append(line[start...]) }
    return out
}
func layout(_ text: String, width w: Double) -> (lines: Int, used: Double) {
    var lines = 0
    var widest = 0.0
    for para in text.split(separator: "\n", omittingEmptySubsequences: false) {
        var x = 0.0
        lines += 1
        for u in units(para) {
            let uw = u.reduce(0) { $0 + charWidth($1) }
            if x > 0, x + uw > w {
                widest = max(widest, x); x = 0; lines += 1
                if u == " " { continue }
            }
            if uw > w {
                for c in u {
                    let cw = charWidth(c)
                    if x > 0, x + cw > w { widest = max(widest, x); x = 0; lines += 1 }
                    x += cw
                }
            } else { x += uw }
        }
        widest = max(widest, x)
    }
    return (lines, widest)
}

typealias R = CCTextFitRules
let phone = 245.0
let lineHeight = 16.0 + 8   // 字号 16、行距 8
let probes: [Double?] = [0, nil, phone]   // HStack 每建一行气泡问的三次

/// 修前：每个气泡自己一个缓存，进来一次全部重排。
struct Old {
    var layouts = 0, lines = 0
    var minHeights: [Double] = []
    mutating func buildRow(_ t: String) {
        var local: [R.Probe: Double] = [:]   // Coordinator 里那份，气泡一销毁就没了
        for p in probes {
            let probe = R.probe(p)
            if local[probe] != nil { continue }
            let w = probe == .minimum ? R.narrowest : R.layoutWidth(probe)   // da117af：最窄按 1pt 真排
            let r = layout(t, width: w)
            layouts += 1; lines += r.lines
            if probe == .minimum { minHeights.append(Double(r.lines) * lineHeight) }
            local[probe] = r.used
        }
    }
}

/// 修后：全局缓存；探最窄从理想尺寸推。
struct New {
    var layouts = 0, lines = 0
    var cache = R.SizeCache<Double>()
    mutating func buildRow(_ t: String) {
        let key = R.TextKey(text: t, fontSize: 16, lineSpacing: 8, markdown: true)
        for p in probes { _ = size(key, R.probe(p)) }
    }
    mutating func size(_ key: R.TextKey, _ probe: R.Probe) -> Double {
        if let hit = cache.get(key, probe) { return hit }
        let out: Double
        if probe == .minimum {
            let nat = size(key, .natural)
            out = R.minimumSize(naturalWidth: nat, naturalHeight: 0, fontSize: 16).width
        } else {
            let r = layout(key.text, width: R.layoutWidth(probe))
            layouts += 1; lines += r.lines
            out = R.reportedWidth(probe, used: r.used)
        }
        cache.set(key, probe, out)
        return out
    }
}

func timed(_ f: () -> Void) -> Double {
    let t0 = Date()
    f()
    return Date().timeIntervalSince(t0) * 1000
}

// 场景：进房间（整个列表建一遍）→ 退出 → 再进 → 再进。LazyVStack 真建多少行取决于它怎么估总高，
// 这里按两头算：只建最后一屏（约 12 行）和整段 200 行都建。
for (label, rows) in [("只建最后一屏 12 行", Array(texts.suffix(12))), ("200 行全建", texts)] {
    var old = Old(), new = New()
    var tOld = 0.0, tNew = 0.0
    var perEntry: [(Int, Int, Int, Int)] = []
    for _ in 0 ..< 3 {
        let (l0, n0, L0, N0) = (old.lines, new.lines, old.layouts, new.layouts)
        tOld += timed { for t in rows { old.buildRow(t) } }
        tNew += timed { for t in rows { new.buildRow(t) } }
        perEntry.append((old.lines - l0, new.lines - n0, old.layouts - L0, new.layouts - N0))
    }
    print("\n== \(label)，进房间 3 次 ==")
    for (i, e) in perEntry.enumerated() {
        print("第 \(i + 1) 次进：修前 排版 \(e.2) 次 / 行片段 \(e.0)；修后 排版 \(e.3) 次 / 行片段 \(e.1)")
    }
    print("合计：修前 排版 \(old.layouts) 次 / 行片段 \(old.lines)；修后 排版 \(new.layouts) 次 / 行片段 \(new.lines)；"
        + "行片段比 \(String(format: "%.0f", Double(old.lines) / Double(max(1, new.lines)))) 倍")
    print("假排版器耗时（docker CPU，只看相对）：修前 \(String(format: "%.1f", tOld)) ms，修后 \(String(format: "%.1f", tNew)) ms")
    if let maxH = old.minHeights.max() {
        print("修前探最窄报的高：最高 \(Int(maxH)) pt（1pt 宽每字一行 × 行高 \(Int(lineHeight))）")
    }
}

// 单条最长那条：探最窄一次的代价
if let longest = texts.max(by: { $0.count < $1.count }) {
    let a = layout(longest, width: R.narrowest), b = layout(longest, width: R.unbounded), c = layout(longest, width: phone)
    print("\n最长一条（\(longest.count) 字）：1pt 排出 \(a.lines) 行；不限宽 \(b.lines) 行；245pt \(c.lines) 行")
}
