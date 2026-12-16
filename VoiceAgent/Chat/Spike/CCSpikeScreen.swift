#if os(iOS)
    import Observation
    import SwiftUI
    import UIKit

    // 第 0 步原型的页面：列表铺满、输入栏叠在上面（ZStack，§4.3「页面结构」），右上角一排测试按钮，
    // 「自检」把第 0 步要判的场景挨个跑一遍，由 App 内探针判定，结果显示在屏幕上并写进 Documents/spike-*.json。
    // XCUITest 跑得起来时读 `cc.probe` 这个无障碍元素的值；跑不起来就看屏幕结果 ＋ 录屏（§6 第 0 步）。

    // MARK: - 探针（§7.2）：每帧读表现层，判锚定行漂没漂、视口有没有落到内容外、输入栏和最后一行贴没贴住

    final class CCSpikeProbe: NSObject {
        weak var list: CCSpikeListController?
        weak var composer: UIView?
        private var link: CADisplayLink?
        private(set) var samples: [CCChatListRules.Sample] = []
        /// 每个采样的明细（偏移的模型值 / 表现层值、底部 inset、内容高、锚定行内容 y、输入栏 y），找最坏那一跳用。
        private(set) var diag: [String] = []
        private var frameNo = 0
        private var browseAnchor: String?
        private var gap0: Double?
        private(set) var glueDeviation: Double = 0
        private(set) var glueWorst = ""
        /// 间距采了多少帧、输入栏在这期间实际移动了多远（证明「间距不变」不是因为根本没动 / 没采到）。
        private(set) var glueSamples = 0
        private var cmpMin = Double.infinity
        private var cmpMax = -Double.infinity
        var composerTravel: Double { cmpMax > cmpMin ? cmpMax - cmpMin : 0 }
        private(set) var skipped = 0
        private var lastGlueDiag = ""

        func start() {
            samples = []
            diag = []
            frameNo = 0
            browseAnchor = nil
            gap0 = nil
            glueDeviation = 0
            glueWorst = ""
            glueSamples = 0
            cmpMin = .infinity
            cmpMax = -.infinity
            skipped = 0
            lastGlueDiag = ""
            link?.invalidate()
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            link = l
        }

        func stop() -> CCChatListRules.Verdict {
            link?.invalidate()
            link = nil
            return CCChatListRules.evaluate(samples)
        }

        @objc private func tick() {
            guard let l = list, let cv = l.collectionView, !l.layout.ids.isEmpty else { return }
            frameNo += 1
            let off = cv.layer.presentation()?.bounds.origin.y ?? cv.contentOffset.y
            // 第二轮真机诊断：一批提交刚做完、还没被渲染提交时，表现层偏移还是旧值，而我们的布局帧已经是新值——
            // 两者混用会造出一帧假跳动（漂移恰好等于新增内容高）。屏幕上这一帧显示的仍是旧的一致状态，
            // 所以「模型值 ≠ 表现层值、又没有动画在跑」的帧跳过不采。
            let animating = !(cv.layer.animationKeys()?.isEmpty ?? true)
            if abs(cv.contentOffset.y - off) > 0.01, !animating {
                skipped += 1
                return
            }
            let vh = cv.bounds.height
            let quiet = !(cv.isTracking || cv.isDragging || cv.isDecelerating) && !l.programmaticScroll
            let hits = l.layout.visibleRange(top: off, bottom: off + vh) != nil
            let key: String
            let y: CGFloat
            if l.following, let last = l.layout.ids.last, let f = l.layout.frame(of: last) {
                // 贴底时锚定的是「最后一行的底边」，不管最后一行是谁（新行插进来后它的底边仍应在原处）
                key = "bottom"
                y = f.maxY - off
                browseAnchor = nil
                if let c = composer, let sv = cv.superview {
                    // 集合视图本身不动；最后一行底边在窗口里 ＝ 集合视图顶边 ＋（行底 − 表现层偏移）
                    let cvTop = sv.convert(cv.frame.origin, to: nil).y
                    let rowBottomInWindow = cvTop + (f.maxY - off)
                    let cmpY = Self.presentationMinYInWindow(c)
                    glueSamples += 1
                    cmpMin = min(cmpMin, Double(cmpY))
                    cmpMax = max(cmpMax, Double(cmpY))
                    let gap = Double(cmpY - rowBottomInWindow)
                    let here = String(format: "f%d gap=%.1f row=%.1f cmp=%.1f offM=%.1f offP=%.1f insB=%.1f",
                                      frameNo, gap, Double(rowBottomInWindow), Double(cmpY),
                                      Double(cv.contentOffset.y), Double(off), Double(cv.contentInset.bottom))
                    if let g0 = gap0 {
                        let d = abs(gap - g0)
                        if d > glueDeviation { glueDeviation = d; glueWorst = lastGlueDiag + " → " + here }
                    } else { gap0 = gap }
                    lastGlueDiag = here
                }
            } else {
                if browseAnchor == nil || !quiet,
                   let r = l.layout.visibleRange(top: off, bottom: off + vh) {
                    browseAnchor = l.layout.ids[r.lowerBound]
                }
                guard let a = browseAnchor, let f = l.layout.frame(of: a) else { return }
                key = a
                y = f.minY - off
            }
            samples.append(.init(frame: frameNo, anchorID: key, anchorScreenY: Double(y), quiet: quiet,
                                 viewportHitsContent: hits))
            let cy = composer.map { String(format: "%.1f", Self.presentationMinYInWindow($0)) } ?? "-"
            diag.append("f\(frameNo) \(key.prefix(10)) " + String(format: "y=%.1f offM=%.1f offP=%.1f insB=%.1f cH=%.1f",
                                                                     Double(y), Double(cv.contentOffset.y), Double(off),
                                                                     Double(cv.contentInset.bottom), Double(l.layout.height))
                        + " q=\(quiet ? 1 : 0) cmp=\(cy)")
        }

        /// 最坏那一跳前后两帧的明细。
        func worstJump() -> String {
            var best = -1.0
            var at = -1
            for i in 1 ..< max(1, samples.count) {
                let p = samples[i - 1], s = samples[i]
                guard p.quiet, s.quiet, p.anchorID == s.anchorID else { continue }
                let d = abs(s.anchorScreenY - p.anchorScreenY)
                if d > best { best = d; at = i }
            }
            guard at > 0 else { return "" }
            return diag[at - 1] + " → " + diag[at]
        }

        /// 动画期间按表现层算一个视图顶边在窗口里的 y（模型值在动画块里会立刻跳到终值）。
        static func presentationMinYInWindow(_ v: UIView) -> CGFloat {
            var y: CGFloat = 0
            var cur: UIView? = v
            while let c = cur {
                let layer = c.layer.presentation() ?? c.layer
                y += layer.frame.minY
                if let s = c.superview { y -= (s.layer.presentation() ?? s.layer).bounds.minY }
                cur = c.superview
            }
            return y
        }
    }

    // MARK: - 页面模型

    @MainActor
    @Observable
    final class CCSpikeScreenModel {
        @ObservationIgnored let store = CCSpikeStore()
        @ObservationIgnored private(set) var controller: CCSpikeListController
        @ObservationIgnored let probe = CCSpikeProbe()
        @ObservationIgnored weak var textView: UITextView?
        var generation = 0
        var unread = 0
        var jumpVisible = false
        var results: [String] = []
        var running = false
        var summary = "idle"
        @ObservationIgnored private var enterStart: CFTimeInterval = 0
        @ObservationIgnored private var enterDone: CFTimeInterval = 0

        init() {
            store.loadFixture(count: 200)
            controller = CCSpikeListController(store: store)
            wire()
        }

        private func wire() {
            controller.onJumpButton = { [weak self] v, n in self?.jumpVisible = v; self?.unread = n }
            controller.onPositioned = { [weak self] in self?.enterDone = CACurrentMediaTime() }
            controller.probe = probe
            controller.composerView = AnyView(CCSpikeComposer(model: self))
            probe.list = controller
        }

        /// 退出房间再进来：换一个新的列表控制器（仓库不变，量字缓存是热的）。
        func reenter() {
            enterStart = CACurrentMediaTime()
            enterDone = 0
            controller = CCSpikeListController(store: store)
            wire()
            generation += 1
        }

        /// 发送：同步写仓库、同步提交（S10），不碰键盘。
        func send(_ text: String) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            controller.willSendMine()
            let id = store.sendMine(t)
            controller.flush()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.store.ack(id)
            }
        }

        // MARK: 自检

        private func sleep(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }

        private func line(_ s: String) {
            results.append(s)
            print("[spike] \(s)")
        }

        private func topVisibleIndex() -> Int {
            let cv = controller.collectionView!
            return controller.layout.visibleRange(top: cv.contentOffset.y,
                                                  bottom: cv.contentOffset.y + cv.bounds.height)?.lowerBound ?? 0
        }

        private func verdictLine(_ name: String, _ v: CCChatListRules.Verdict, tol: Double, extra: String = "",
                                 ok: Bool = true) -> Bool {
            let pass = v.pass(tolerance: tol) && ok
            if !pass { line("   最坏一跳：\(probe.worstJump())  · 最近一次提交：\(CCSpikeLog.lastCommit)") }
            line("\(pass ? "✅" : "❌") \(name)：（跳过待提交帧 \(probe.skipped)）最大漂移 \(String(format: "%.2f", v.maxQuietDelta))pt（限 \(tol)）· 空白帧 \(v.blankFrames) · 采样 \(v.samples)\(extra.isEmpty ? "" : " · " + extra)")
            return pass
        }

        func runAll() async {
            guard !running else { return }
            running = true
            summary = "running"   // label 立刻离开 idle
            results = []
            var allPass = true
            let coldMs = CCSpikeLog.marks.first(where: { $0.0 == "enter" })?.1 ?? -1
            line("U6 冷启动首屏（同步量完 200 条）：\(String(format: "%.0f", coldMs)) ms（限 300）")
            allPass = allPass && coldMs >= 0 && coldMs <= 300

            // 探针校准（证明它量得到、判得出；§6 第 0 步 ②）
            controller.scrollToBottom(animated: false)
            await sleep(0.3)
            probe.start()
            await sleep(0.3)
            controller.debugInjectJump(10)
            await sleep(0.4)
            let ca = probe.stop()
            let okA = ca.maxQuietDelta >= 9 && ca.maxQuietDelta <= 11
            line("\(okA ? "✅" : "❌") 探针校准 A：注入一帧 10pt 跳动，量到 \(String(format: "%.2f", ca.maxQuietDelta))pt（应 ≈ 10）")
            probe.start()
            controller.debugLegacyInsert(CCSpikeStore.synthText(400, seed: 4242))
            await sleep(0.9)
            let cb = probe.stop()
            let okB = !cb.pass(tolerance: 0.5)
            line("\(okB ? "✅" : "❌") 探针校准 B：照旧写法插一条（带动画、不补偿），判出漂移 \(String(format: "%.2f", cb.maxQuietDelta))pt（应 > 0.5）")
            allPass = allPass && okA && okB
            controller.scrollToBottom(animated: false)
            await sleep(0.3)

            // U5：进出 5 次
            var worst = 0.0
            for _ in 0 ..< 5 {
                reenter()
                for _ in 0 ..< 40 where enterDone == 0 { await sleep(0.025) }
                worst = max(worst, (enterDone - enterStart) * 1000)
                probe.list = controller
                probe.start()
                await sleep(0.4)
                let v = probe.stop()
                if v.blankFrames > 0 { allPass = false; line("❌ U5 进房间出现空白帧 \(v.blankFrames)") }
            }
            line("\(worst <= 150 ? "✅" : "❌") U5 进房间 ×5：最慢 \(String(format: "%.0f", worst)) ms（限 150，含 SwiftUI 换视图）")
            allPass = allPass && worst <= 150

            // U1：贴底连发三条，回执晚 2 秒
            controller.scrollToBottom(animated: false)
            await sleep(0.3)
            probe.start()
            for k in 1 ... 3 { send("hi \(k)"); await sleep(0.3) }
            await sleep(2.4)
            allPass = verdictLine("U1 贴底连发三条", probe.stop(), tol: 0.5) && allPass

            // U15：来一条新消息动几行
            CCSpikeCounters.reset()
            let m0 = CCTextMeasurer.shared.misses
            store.botReply(CCSpikeStore.synthText(300, seed: 777))
            await sleep(0.4)
            let rowsNew = CCSpikeCounters.rowBodies.count
            let cfgNew = CCSpikeCounters.cellConfigs
            let missNew = CCTextMeasurer.shared.misses - m0
            let okNew = rowsNew <= 2 && cfgNew <= 2 && missNew <= 1
            line("\(okNew ? "✅" : "❌") U15 来一条：行视图求值 \(rowsNew)（限 2）· 格子配置 \(cfgNew)（限 2）· 量字未命中 \(missNew)（限 1）")
            allPass = allPass && okNew
            if let last = store.ids.last {
                CCSpikeCounters.reset()
                store.toggleReaction(last)
                await sleep(0.3)
                let okR = CCSpikeCounters.rowBodies.count == 1
                line("\(okR ? "✅" : "❌") U15 加一个表情：行视图求值 \(CCSpikeCounters.rowBodies.count)（应为 1）")
                CCSpikeCounters.reset()
                store.grow(last, by: CCSpikeStore.synthText(120, seed: 778))
                await sleep(0.3)
                let okG = CCSpikeCounters.rowBodies.count == 1
                line("\(okG ? "✅" : "❌") U15 回复变长：行视图求值 \(CCSpikeCounters.rowBodies.count)（应为 1）")
                allPass = allPass && okR && okG
            }

            // U7：往上翻 3 屏，新消息 / 变长 / 回执
            controller.scrollUp(screens: 3)
            await sleep(0.4)
            probe.start()
            let r1 = store.botReply(CCSpikeStore.synthText(200, seed: 1))
            await sleep(0.3)
            store.grow(r1, by: CCSpikeStore.synthText(200, seed: 2))
            await sleep(0.3)
            let mine = store.sendMine("（另一台设备）") ; controller.flush()
            await sleep(0.2)
            store.ack(mine)
            await sleep(0.6)
            allPass = verdictLine("U7 往上翻着时底下来消息", probe.stop(), tol: 1, extra: "未读 \(unread)",
                                  ok: unread > 0) && allPass

            // 一键到底 ①：往上翻 2 屏后来 N 条 ⇒ 角标 ＝ N、列表位置不动、按钮显示
            controller.scrollToBottom(animated: false)
            await sleep(0.3)
            controller.scrollUp(screens: 2.5)
            await sleep(0.3)
            let before = unread
            probe.start()
            for k in 1 ... 3 { store.botReply(CCSpikeStore.synthText(150 + 40 * k, seed: 600 + k)); await sleep(0.25) }
            await sleep(0.4)
            let vj = probe.stop()
            let okBadge = unread - before == 3 && jumpVisible
            allPass = verdictLine("一键到底①：往上翻时来 3 条", vj, tol: 1,
                                  extra: "角标 \(before)→\(unread)（应 ＋3）· 按钮显示 \(jumpVisible)", ok: okBadge) && allPass

            // 一键到底 ②：点击 ⇒ 到底、角标清零、按钮隐藏（离得远先瞬移再动画，限 400 ms）
            controller.scrollUp(screens: 3)
            await sleep(0.3)
            let tj0 = CACurrentMediaTime()
            var tj1 = 0.0
            controller.jumpToBottom { tj1 = CACurrentMediaTime() }
            for _ in 0 ..< 40 where tj1 == 0 { await sleep(0.025) }
            await sleep(0.2)
            let jms = (tj1 - tj0) * 1000
            let okJump = tj1 > 0 && jms <= 400 && controller.following && unread == 0 && !jumpVisible
            line("\(okJump ? "✅" : "❌") 一键到底②：点击后 \(String(format: "%.0f", jms)) ms 到底（限 400）· 贴底 \(controller.following) · 角标 \(unread)（应 0）· 按钮隐藏 \(!jumpVisible)")
            if !okJump { line("   贴底状态最近的变化：\(CCSpikeLog.followFlips.joined(separator: " → "))") }
            allPass = allPass && okJump

            // 视口上方的行加表情（锚定行上方变高）
            probe.start()
            let above = max(0, topVisibleIndex() - 2)
            store.toggleReaction(store.ids[above])
            await sleep(0.6)
            allPass = verdictLine("视口上方一行加表情", probe.stop(), tol: 1) && allPass

            // U9a：往上翻着时往中间插 5 条（插在视口上方）
            probe.start()
            store.insertMiddle(count: 5, beforeIndex: max(0, topVisibleIndex() - 3))
            await sleep(0.6)
            allPass = verdictLine("U9a 往上翻着时中间插 5 条", probe.stop(), tol: 1) && allPass

            // U10：跳回原消息（远处的第 20 条）
            let target = store.ids[20]
            let t0 = CACurrentMediaTime()
            var t1 = 0.0
            controller.jump(to: target) { t1 = CACurrentMediaTime() }
            for _ in 0 ..< 40 where t1 == 0 { await sleep(0.025) }
            let cv = controller.collectionView!
            let f = controller.layout.frame(of: target) ?? .zero
            let centered = abs(f.midY - (cv.contentOffset.y + cv.bounds.height / 2)) <= 2
                || cv.contentOffset.y <= -cv.contentInset.top + 1
            let ms = (t1 - t0) * 1000
            let okJ = t1 > 0 && ms <= 400 && centered && !controller.following
            line("\(okJ ? "✅" : "❌") U10 跳回原消息：\(String(format: "%.0f", ms)) ms（限 400）· 居中 \(centered) · 之后是往上翻着 \(!controller.following)")
            allPass = allPass && okJ

            // U8：往上翻着时自己发一条 ⇒ 回到底部
            controller.scrollUp(screens: 2)
            await sleep(0.3)
            send("翻着的时候发一条")
            await sleep(0.3)
            let okS = controller.following
            line("\(okS ? "✅" : "❌") U8 往上翻着时自己发：之后贴底 \(okS)")
            allPass = allPass && okS

            // U9b：贴底时往中间插 5 条
            controller.scrollToBottom(animated: false)
            await sleep(0.3)
            probe.start()
            store.insertMiddle(count: 5, beforeIndex: store.ids.count / 2)
            await sleep(0.6)
            allPass = verdictLine("U9b 贴底时中间插 5 条", probe.stop(), tol: 0.5) && allPass

            // U14 ＋ U11：键盘弹收、键盘起着连发三条
            if let tv = textView {
                probe.composer = tv
                controller.scrollToBottom(animated: false)
                await sleep(0.3)
                probe.start()
                tv.becomeFirstResponder()
                await sleep(0.9)
                var kept = true
                for k in 1 ... 3 {
                    send("键盘起着发 \(k)")
                    await sleep(0.35)
                    kept = kept && tv.isFirstResponder
                }
                tv.resignFirstResponder()
                await sleep(0.9)
                let v = probe.stop()
                let glue = probe.glueDeviation
                // 键盘弹收是容器变化：S1 不看锚定行位移，看「最后一行底边贴着输入栏顶边」（间距不变）和空白帧
                // 还要求输入栏真的跟着键盘走了一段（> 100pt）、间距采到足够多帧，不然「间距不变」不算数
                let okK = glue <= 1 && v.blankFrames == 0 && probe.composerTravel > 100 && probe.glueSamples > 20
                line("\(okK ? "✅" : "❌") U14 键盘弹收（贴底）：最后一行与输入栏间距最大变化 \(String(format: "%.2f", glue))pt（限 1）· 空白帧 \(v.blankFrames) · 键盘通知 \(CCSpikeLog.keyboardEvents) 次 · 输入栏移动 \(String(format: "%.0f", probe.composerTravel))pt · 间距采样 \(probe.glueSamples) 帧")
                if !okK { line("   间距最坏处：\(probe.glueWorst)  · 键盘：\(CCSpikeLog.lastKeyboard)") }
                allPass = allPass && okK
                line("\(kept ? "✅" : "❌") U11 键盘起着连发三条：键盘全程不收 \(kept)")
                allPass = allPass && kept
            } else {
                line("⚠️ 没拿到输入框，U11 / U14 没跑")
                allPass = false
            }

            line("诊断：提交后偏移被改走 \(CCSpikeLog.corrections) 次\(CCSpikeLog.corrections > 0 ? "（最近：\(CCSpikeLog.lastCorrection)）" : "")")
            summary = allPass ? "PASS" : "FAIL"
            line("—— 结论：\(summary)")
            writeJSON()
            running = false
        }

        private func writeJSON() {
            let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmmss"
            let url = dir.appendingPathComponent("spike-\(f.string(from: Date())).json")
            let obj: [String: Any] = ["summary": summary, "results": results,
                                      "device": UIDevice.current.model, "system": UIDevice.current.systemVersion]
            if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) {
                try? data.write(to: url)
                line("结果已写：\(url.lastPathComponent)")
            }
        }
    }

    // MARK: - 页面

    struct CCSpikeScreen: View {
        @State private var model = CCSpikeScreenModel()

        var body: some View {
            // 列表铺满；输入栏由列表控制器托管、钉在键盘顶上（第四轮起，见 `CCSpikeListController.composerView`）
            CCSpikeListView(controller: model.controller)
                .id(model.generation)
                .ignoresSafeArea()
            .overlay(alignment: .topTrailing) { panel }
            .overlay(alignment: .topLeading) {
                // 探针结论给 XCUITest 读：独立的小元素，不放进列表
                Text(verbatim: model.summary)
                    .font(.system(size: 1))
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .accessibilityIdentifier("cc.probe")
                    .accessibilityValue(Text(verbatim: model.results.joined(separator: "\n")))
            }
        }

        private var panel: some View {
            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 6) {
                    button("自检", "spike.runAll") { Task { await model.runAll() } }
                    button("+bot", "spike.bot") { model.store.botReply(CCSpikeStore.synthText(240, seed: Int.random(in: 0 ..< 9999))) }
                    button("变长", "spike.grow") { if let id = model.store.ids.last { model.store.grow(id, by: "再多说一句。") } }
                    button("中插5", "spike.insert") { model.store.insertMiddle(count: 5, beforeIndex: model.store.ids.count / 2) }
                    button("重进", "spike.reenter") { model.reenter() }
                }
                if !model.results.isEmpty {
                    ScrollView {
                        Text(verbatim: model.results.joined(separator: "\n"))
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(width: 320, height: 260)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.regularMaterial))
                }
            }
            .padding(.top, 8).padding(.trailing, 8)
        }

        private func button(_ t: String, _ id: String, _ action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Text(verbatim: t).font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Capsule().fill(.regularMaterial))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(id)
        }
    }

    // MARK: - 输入栏：回车 / 发送键同步写仓库并清字，不收键盘（§4.5）

    struct CCSpikeComposer: View {
        let model: CCSpikeScreenModel

        var body: some View {
            HStack(spacing: 8) {
                CCSpikeTextView(model: model)
                    .frame(minHeight: 36, maxHeight: 80)
                    .padding(.horizontal, 8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                Button {
                    if let tv = model.textView {
                        model.send(tv.text)
                        tv.text = ""
                    }
                } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 28)) }
                .accessibilityIdentifier("spike.send")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    struct CCSpikeTextView: UIViewRepresentable {
        let model: CCSpikeScreenModel

        func makeCoordinator() -> Coordinator { Coordinator(model: model) }

        func makeUIView(context: Context) -> UITextView {
            let tv = UITextView()
            tv.font = .preferredFont(forTextStyle: .body)
            tv.backgroundColor = .clear
            tv.returnKeyType = .send
            tv.delegate = context.coordinator
            tv.accessibilityIdentifier = "spike.input"
            model.textView = tv
            return tv
        }

        func updateUIView(_ tv: UITextView, context: Context) {}

        final class Coordinator: NSObject, UITextViewDelegate {
            let model: CCSpikeScreenModel
            init(model: CCSpikeScreenModel) { self.model = model }

            func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
                guard text == "\n", textView.markedTextRange == nil else { return true }
                model.send(textView.text)
                textView.text = ""   // 同步清，不等下一次 updateUIView（§4.5）
                return false
            }
        }
    }
#endif
