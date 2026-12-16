// 守护测试 R15（设计稿 CloseCrab docs/app-chat-pipeline-design.md §0.1 表尾、§0.3）：扫 App 源码，
// 「按文字 / 时间窗 / 前 N 个字 / 最后一条去猜」的那几处符号、挂在行数上的整区动画，出现即失败。
//
// **测试先行**：第 1 步写下时它在现有代码上必然失败（G1–G9 还没删），第 4 步删完之后必须全过，
// 之后任何人把这些写法加回来都会被它拦下。
//
// 跑法（参数是 App 源码目录）：
//   mkdir -p /tmp/swtest-guard && cp Tests/CCChatGuardTests.swift /tmp/swtest-guard/main.swift
//   docker run --rm -v /tmp/swtest-guard:/w -v $PWD/VoiceAgent:/src:ro -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 main.swift -o t && ./t /src'

import Foundation

struct Rule {
    let name: String
    let why: String
    let matches: (String) -> Bool
}

let rules: [Rule] = [
    Rule(name: "appEchoWindow", why: "G1：补拉行按「同文 600 秒」视为本机那条") { $0.contains("appEchoWindow") },
    Rule(name: "resolveMine", why: "G2：bot 回点表情按正文开头找本机那行") { $0.contains("resolveMine") },
    Rule(name: "botReactionsOnMine", why: "G2：补拉时取正文前 40 字当 hint") { $0.contains("botReactionsOnMine") },
    Rule(name: "matchPrefix", why: "G3：跳回原消息按引用正文前 40 字找") { $0.contains("matchPrefix") },
    Rule(name: "replyGrace", why: "G4：回复属于哪一轮按时间窗猜") { $0.contains("replyGrace") },
    Rule(name: "isRemoteVoice", why: "G6：同一段语音两个 id，靠过滤对上") { $0.contains("isRemoteVoice") },
    Rule(name: "rows.count 动画", why: "S3：挂在行数上的整区隐式动画") { line in
        line.contains("ccAnimation(") && line.contains("rows.count")
    },
]

let root = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "VoiceAgent"
let fm = FileManager.default
guard let walker = fm.enumerator(atPath: root) else {
    print("读不到目录 \(root)")
    exit(2)
}

var hits: [String: [String]] = [:]
var scanned = 0
while let rel = walker.nextObject() as? String {
    guard rel.hasSuffix(".swift") else { continue }
    // 原型目录不算（第 0 步的探针 / 旧代码校准页会提到这些名字）
    if rel.contains("/Spike/") || rel.hasPrefix("Spike/") { continue }
    guard let text = try? String(contentsOfFile: root + "/" + rel, encoding: .utf8) else { continue }
    scanned += 1
    for (i, raw) in text.components(separatedBy: "\n").enumerated() {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("//") || line.hasPrefix("///") { continue }   // 注释里提到不算
        for r in rules where r.matches(line) {
            hits[r.name, default: []].append("\(rel):\(i + 1)")
        }
    }
}

var failed = 0
for r in rules {
    let h = hits[r.name] ?? []
    if h.isEmpty {
        print("  ✓ \(r.name)")
    } else {
        failed += 1
        print("  ✗ \(r.name)（\(r.why)）\(h.count) 处：\(h.prefix(6).joined(separator: ", "))\(h.count > 6 ? " …" : "")")
    }
}
print("CCChatGuard: 扫了 \(scanned) 个文件，\(rules.count - failed) 条通过，\(failed) 条失败")
exit(failed == 0 ? 0 : 1)
