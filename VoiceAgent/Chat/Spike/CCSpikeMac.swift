#if os(macOS)
    import AppKit
    import Observation
    import SwiftUI

    // 第 0 步原型 · Mac：本期 Mac 保留 SwiftUI 列表、接同一个仓库和同一套行（设计稿 §4.3「Mac」，拍板点 13：
    // 豁免 S5–S7）。这里验 U1（贴底连发不漂）、U5（进出房间定位）、U15（来一条只动 ≤ 2 行）。
    // 启动参数 `-ccSpike YES`；再加 `-ccSpikeAuto YES` 会在打开后自动跑「自检」，结果写 ~/Documents/spike-mac-*.json
    // 并打印到标准输出（tommy 用命令行起 App 就能拿到，不需要 UI 测试）。

    /// 每行一个可观察对象：改一行只让那一行的视图重新求值（铁律三）。
    @MainActor
    @Observable
    final class CCSpikeMacRow: Identifiable {
        let id: String
        var look: CCSpikeLook
        init(id: String, look: CCSpikeLook) { self.id = id; self.look = look }
    }

    @MainActor
    @Observable
    final class CCSpikeMacModel {
        @ObservationIgnored let store = CCSpikeStore()
        var ids: [String] = []
        @ObservationIgnored var rows: [String: CCSpikeMacRow] = [:]
        var generation = 0
        var results: [String] = []
        var summary = "idle"
        @ObservationIgnored var width: CGFloat = 0
        @ObservationIgnored private var pending: [CCSpikeStore.Change] = []
        @ObservationIgnored private var scheduled = false
        // 探针读 SwiftUI 报上来的滚动几何（`onScrollGeometryChange`），按帧号记
        @ObservationIgnored var distanceFromBottom: Double = .nan
        @ObservationIgnored var geometryStamp = 0
        @ObservationIgnored private var enterStart: CFTimeInterval = 0
        @ObservationIgnored var enterDone: CFTimeInterval = 0

        init() {
            store.loadFixture(count: 200)
            store.onChange = { [weak self] c in self?.enqueue(c) }
        }

        func ensureLoaded(width w: CGFloat) {
            guard w > 0 else { return }
            let changed = abs(w - width) > 0.5
            width = w
            if ids.isEmpty || changed {
                let all = store.ids
                for (i, id) in all.enumerated() { setLook(id, at: i, ids: all) }
                ids = all
            }
        }

        private func setLook(_ id: String, at index: Int, ids all: [String]) {
            guard let r = store.row(id) else { return }
            let prev = index > 0 ? store.row(all[index - 1]) : nil
            let nb = CCChatListRules.neighbors(previous: prev.map { .init(mine: $0.mine, ts: $0.ts) },
                                               current: .init(mine: r.mine, ts: r.ts))
            let style = CCSpikeMetrics.style(mine: r.mine)
            let size = CCTextMeasurer.shared.size(text: r.text, style: style,
                                                  width: CCSpikeMetrics.contentMax(rowWidth: width)) {
                CCBubbleRichText.make(r.text, style: style)
            }
            let look = CCSpikeLook(id: id, mine: r.mine, body: r.text, sending: r.sending, reactions: r.reactions,
                                   neighbors: nb, ts: r.ts, text: size)
            if let row = rows[id] {
                if row.look != look { row.look = look }
            } else {
                rows[id] = CCSpikeMacRow(id: id, look: look)
            }
        }

        private func enqueue(_ c: [CCSpikeStore.Change]) {
            pending += c
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.scheduled = false
                self?.flush()
            }
        }

        func flush() {
            guard !pending.isEmpty, width > 0 else { return }
            let all = store.ids
            for c in pending {
                switch c {
                case let .insert(id, _):
                    guard let i = all.firstIndex(of: id) else { continue }
                    for k in CCChatListRules.neighborsAffectedByInsert(at: i, countAfterInsert: all.count) {
                        setLook(all[k], at: k, ids: all)
                    }
                case let .update(id, _):
                    guard let i = all.firstIndex(of: id) else { continue }
                    setLook(id, at: i, ids: all)
                }
            }
            pending = []
            if ids != all { ids = all }
        }

        func send(_ text: String) {
            let id = store.sendMine(text)
            flush()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.store.ack(id)
            }
        }

        func reenter() {
            enterStart = CACurrentMediaTime()
            enterDone = 0
            distanceFromBottom = .nan
            generation += 1
        }

        func noteGeometry(distance: Double) {
            distanceFromBottom = distance
            geometryStamp += 1
            if enterDone == 0, enterStart > 0, distance <= 1 { enterDone = CACurrentMediaTime() }
        }

        // MARK: 自检

        private func sleep(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }
        private func line(_ s: String) { results.append(s); print("[spike-mac] \(s)") }

        /// 60Hz 采「离底距离」：贴底时应一直是 0（锚定的是底边），帧间变化即漂移。
        private func sampleBottom(for seconds: Double) async -> CCChatListRules.Verdict {
            var samples: [CCChatListRules.Sample] = []
            let n = Int(seconds * 60)
            for f in 0 ..< n {
                if !distanceFromBottom.isNaN {
                    samples.append(.init(frame: f, anchorID: "bottom", anchorScreenY: -distanceFromBottom,
                                         quiet: true, viewportHitsContent: true))
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
            return CCChatListRules.evaluate(samples)
        }

        func runAll() async {
            results = []
            var allPass = true
            await sleep(0.8)
            // U5：进出 5 次
            var worst = 0.0
            for _ in 0 ..< 5 {
                reenter()
                for _ in 0 ..< 60 where enterDone == 0 { await sleep(0.02) }
                worst = max(worst, enterDone > 0 ? (enterDone - enterStart) * 1000 : 9999)
                await sleep(0.3)
            }
            line("\(worst <= 150 ? "✅" : "❌") U5 进房间 ×5：最慢 \(String(format: "%.0f", worst)) ms（限 150；到「离底 ≤ 1pt」为止）")
            allPass = allPass && worst <= 150

            // U1：贴底连发三条
            await sleep(0.3)
            async let v = sampleBottom(for: 3.2)
            for k in 1 ... 3 { send("hi \(k)"); await sleep(0.3) }
            let u1 = await v
            let ok1 = u1.pass(tolerance: 0.5)
            line("\(ok1 ? "✅" : "❌") U1 贴底连发三条：离底距离最大变化 \(String(format: "%.2f", u1.maxQuietDelta))pt（限 0.5）· 采样 \(u1.samples)")
            allPass = allPass && ok1

            // U15：来一条 / 加表情 / 变长
            CCSpikeCounters.reset()
            let m0 = CCTextMeasurer.shared.misses
            store.botReply(CCSpikeStore.synthText(300, seed: 777))
            await sleep(0.4)
            let n1 = CCSpikeCounters.rowBodies.count
            let miss = CCTextMeasurer.shared.misses - m0
            let okN = n1 <= 2 && miss <= 1
            line("\(okN ? "✅" : "❌") U15 来一条：行视图求值 \(n1)（限 2）· 量字未命中 \(miss)（限 1）")
            allPass = allPass && okN
            if let last = store.ids.last {
                CCSpikeCounters.reset()
                store.toggleReaction(last)
                await sleep(0.3)
                let r = CCSpikeCounters.rowBodies.count
                CCSpikeCounters.reset()
                store.grow(last, by: CCSpikeStore.synthText(120, seed: 778))
                await sleep(0.3)
                let g = CCSpikeCounters.rowBodies.count
                line("\(r == 1 ? "✅" : "❌") U15 加一个表情：行视图求值 \(r)（应为 1）")
                line("\(g == 1 ? "✅" : "❌") U15 回复变长：行视图求值 \(g)（应为 1）")
                allPass = allPass && r == 1 && g == 1
            }
            summary = allPass ? "PASS" : "FAIL"
            line("—— 结论（Mac）：\(summary)")
            let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            let url = dir.appendingPathComponent("spike-mac-\(f.string(from: Date())).json")
            if let data = try? JSONSerialization.data(withJSONObject: ["summary": summary, "results": results],
                                                         options: [.prettyPrinted]) {
                try? data.write(to: url)
                print("[spike-mac] 结果文件：\(url.path)")
            }
        }
    }

    struct CCSpikeMacRowView: View {
        let row: CCSpikeMacRow
        var body: some View { CCSpikeRow(look: row.look) }
    }

    struct CCSpikeMacScreen: View {
        @State private var model = CCSpikeMacModel()

        var body: some View {
            VStack(spacing: 0) {
                list.id(model.generation)
                HStack {
                    Button("自检") { Task { await model.runAll() } }
                    Button("+bot") { model.store.botReply(CCSpikeStore.synthText(240, seed: Int.random(in: 0 ..< 9999))) }
                    Button("发一条") { model.send("hi") }
                    Spacer()
                    Text(verbatim: model.summary).font(.caption)
                }
                .padding(8)
            }
            .overlay(alignment: .topTrailing) {
                if !model.results.isEmpty {
                    ScrollView { Text(verbatim: model.results.joined(separator: "\n")).font(.system(size: 11, design: .monospaced)) }
                        .frame(width: 360, height: 220).padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.regularMaterial))
                        .padding(8)
                }
            }
            .task {
                if UserDefaults.standard.bool(forKey: "ccSpikeAuto") {
                    await model.runAll()
                    if UserDefaults.standard.bool(forKey: "ccSpikeQuit") { NSApplication.shared.terminate(nil) }
                }
            }
        }

        private var list: some View {
            ScrollView {
                LazyVStack(spacing: CCSpikeMetrics.rowSpacing) {
                    ForEach(model.ids, id: \.self) { id in
                        if let row = model.rows[id] { CCSpikeMacRowView(row: row) }
                    }
                }
                .padding(.vertical, CCSpikeMetrics.pad)
            }
            .defaultScrollAnchor(.bottom)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { model.ensureLoaded(width: $0) }
            .onScrollGeometryChange(for: Double.self) { g in
                Double(max(0, g.contentSize.height + g.contentInsets.bottom - (g.contentOffset.y + g.containerSize.height)))
            } action: { _, d in
                model.noteGeometry(distance: d)
            }
        }
    }
#endif
