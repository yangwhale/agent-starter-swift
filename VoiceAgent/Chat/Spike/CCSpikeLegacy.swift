#if os(iOS)
    import LiveKit
    import SwiftUI
    import UIKit

    // 第 0 步 ②：探针在旧代码上的校准（设计稿 §6 第 0 步）——用**原封不动的旧 `ChatView`**（只多挂了看不见的行标记），
    // 照旧代码的发送顺序喂数据（新的一行进 `Session.messages` 的同时收键盘，同旧 `ChatInputView.sendMessage`
    // 里的 `setTyping(false)`），看探针能不能抓到 18:38 那个「往下蹲一下、消失」。
    // 启动参数 `-ccSpikeLegacy YES`。不连 LiveKit：房间槽位只建不连，聊天记录用 `spike-legacy` 这个假房间名。

    enum CCSpikeLegacy {
        static var enabled: Bool { UserDefaults.standard.bool(forKey: "ccSpikeLegacy") }
        static let room = "spike-legacy"
    }

    @MainActor
    final class CCSpikeLegacyProbe: NSObject {
        private var link: CADisplayLink?
        var rowID = ""
        var inputID = "spike-legacy-input"
        private(set) var frames = 0
        private(set) var seen = false
        private(set) var missingAfterSeen = 0
        private(set) var hiddenFrames = 0
        private(set) var maxSink = 0.0
        private(set) var glueDev = 0.0
        private var gap0: Double?
        private var lastY: Double?
        private(set) var trace: [String] = []

        func start(rowID: String) {
            self.rowID = rowID
            frames = 0; seen = false; missingAfterSeen = 0; hiddenFrames = 0; maxSink = 0; glueDev = 0
            gap0 = nil; lastY = nil; trace = []
            link?.invalidate()
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            link = l
        }

        func stop() { link?.invalidate(); link = nil }

        @objc private func tick() {
            frames += 1
            guard let input = CCSpikeMarkerRegistry.view(inputID) else { return }
            let inputTop = Double(CCSpikeProbe.presentationMinYInWindow(input))
            guard let v = CCSpikeMarkerRegistry.view(rowID), v.window != nil else {
                if seen { missingAfterSeen += 1; trace.append("f\(frames) 行不在了") }
                return
            }
            seen = true
            let bottom = Double(CCSpikeProbe.presentationMinYInWindow(v) + v.bounds.height)
            if let ly = lastY { maxSink = max(maxSink, bottom - ly) }
            lastY = bottom
            let gap = inputTop - bottom
            if gap < -1 { hiddenFrames += 1 }   // 行底边跑到输入栏顶边下面：被盖住了
            if let g0 = gap0 { glueDev = max(glueDev, abs(gap - g0)) } else { gap0 = gap }
            if trace.count < 120 { trace.append(String(format: "f%d bottom=%.1f inputTop=%.1f gap=%.1f", frames, bottom, inputTop, gap)) }
        }
    }

    struct CCSpikeLegacyScreen: View {
        @State private var slot = CCRoomSlot(name: CCSpikeLegacy.room)
        @State private var text = ""
        @FocusState private var focused: Bool
        @State private var results: [String] = []
        @State private var summary = "idle"
        @State private var probe = CCSpikeLegacyProbe()
        @State private var seeded = false

        var body: some View {
            VStack(spacing: 0) {
                ChatView()
                    .environmentObject(slot.session)
                    .environment(slot)
                    .environment(\.ccSpikeMarkers, true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                TextField("message", text: $text)
                    .focused($focused)
                    .padding(10)
                    .background(Color.primary.opacity(0.06))
                    .background { CCSpikeMarker(id: probe.inputID) }
                    .accessibilityIdentifier("spike.legacy.input")
            }
            .overlay(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: 6) {
                    Button("旧代码校准") { Task { await run() } }
                        .accessibilityIdentifier("spike.runAll")
                        .padding(6).background(Capsule().fill(.regularMaterial))
                    if !results.isEmpty {
                        ScrollView { Text(verbatim: results.joined(separator: "\n")).font(.system(size: 11, design: .monospaced)) }
                            .frame(width: 320, height: 260).padding(8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(.regularMaterial))
                    }
                }
                .padding(8)
            }
            .overlay(alignment: .topLeading) {
                Text(verbatim: summary).font(.system(size: 1)).frame(width: 1, height: 1).opacity(0.01)
                    .accessibilityIdentifier("cc.probe")
                    .accessibilityValue(Text(verbatim: results.joined(separator: "\n")))
            }
            .onAppear { seed() }
        }

        private func seed() {
            guard !seeded else { return }
            seeded = true
            var lines: [CCChatHistory.Line] = []
            var t = Date().addingTimeInterval(-86_400)
            for i in 0 ..< 200 {
                t = t.addingTimeInterval(Double(20 + (i * 37) % 400))
                let n = CCSpikeStore.lengths[i % CCSpikeStore.lengths.count]
                let agent = i % 3 != 0
                lines.append(CCChatHistory.Line(id: "spike-legacy-\(i)", date: t, agent: agent,
                                                text: CCSpikeStore.synthText(agent ? n : min(n, 120), seed: i)))
            }
            CCChatHistory.shared.record(room: CCSpikeLegacy.room, lines)
        }

        /// 照旧代码的顺序发一条：新行进 `Session.messages`，同时（可选）收键盘。
        private func legacySend(_ body: String, dismissKeyboard: Bool) -> String {
            let id = UUID().uuidString
            var all = slot.session.messages
            all.append(ReceivedMessage(id: id, timestamp: Date(), content: .userInput(body), isFinal: true))
            slot.session.restoreMessageHistory(all)
            if dismissKeyboard { focused = false; text = "" }
            return "m-\(id)"   // 旧 ChatView 的行 id ＝ "m-" ＋ 消息 id
        }

        private func sleep(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }

        private func report(_ name: String) -> Bool {
            let caught = probe.hiddenFrames > 0 || probe.missingAfterSeen > 0 || probe.glueDev > 1
            results.append("\(caught ? "🎯 抓到" : "· 没抓到") \(name)：被输入栏盖住 \(probe.hiddenFrames) 帧 · 出现后消失 \(probe.missingAfterSeen) 帧 · 最大下沉 \(String(format: "%.1f", probe.maxSink))pt · 与输入栏间距最大变化 \(String(format: "%.1f", probe.glueDev))pt")
            if caught { results.append("   轨迹（前若干帧）：" + probe.trace.prefix(40).joined(separator: " | ")) }
            return caught
        }

        @State private var running = false

        private func run() async {
            // 防重入：r7 的 UI 测试在 10 秒没看到结论时又点了一次，两轮自检叠在一起跑
            guard !running else { return }
            running = true
            defer { running = false }
            summary = "running"   // label 立刻离开 idle，测试据此知道已经开始
            results = []
            await sleep(1.0)   // 等列表建好、贴底
            // A：没有键盘，贴底时来一条（旧代码：隐式行数动画 ＋ 当场 scrollTo）
            var caughtA1 = false
            var caughtAny = false
            for k in 1 ... 3 {
                let id = legacySend("hi \(k)", dismissKeyboard: false)
                probe.start(rowID: id)
                await sleep(1.5)
                probe.stop()
                let c = report("A\(k) 无键盘、贴底来一条")
                if k == 1 { caughtA1 = c }
                caughtAny = caughtAny || c
            }
            // B：键盘起着发送，发送的同时收键盘（就是 18:38 的操作）
            var caughtB = false
            for k in 1 ... 3 {
                focused = true
                await sleep(1.0)
                let id = legacySend("键盘起着发 \(k)", dismissKeyboard: true)
                probe.start(rowID: id)
                await sleep(1.8)
                probe.stop()
                caughtB = report("B\(k) 键盘起着发送、同时收键盘（18:38）") || caughtB
            }
            caughtAny = caughtAny || caughtB
            // 判定：进房间后的第一条（A1）就是 18:38 的场景（发出去先出现在输入栏下面 / 估高乱掉后消失，再浮上来）。
            // r5 起结论按「任一场景抓到」算，并单列 A1——第 5 轮旧口径只看 B，把每轮都抓到的 A1 漏算了。
            summary = caughtAny ? "CAUGHT" : "MISSED"
            results.append("—— 结论：\(caughtAny ? "探针在旧代码上抓到了「发出去往下沉 / 被盖住 / 消失」" : "旧代码在这套喂法下没复现，探针没抓到")（A1 \(caughtA1 ? "抓到" : "没抓到")、键盘场景 \(caughtB ? "抓到" : "没抓到")）")
            let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            let url = dir.appendingPathComponent("spike-legacy-\(f.string(from: Date())).json")
            if let data = try? JSONSerialization.data(withJSONObject: ["summary": summary, "results": results], options: [.prettyPrinted]) {
                try? data.write(to: url)
            }
        }
    }
#endif
