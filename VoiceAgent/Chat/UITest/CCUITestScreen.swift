#if os(iOS)
    import LiveKit
    import SwiftUI
    import UIKit

    // 第 1 步界面回归的测试页（设计稿 CloseCrab `docs/app-chat-pipeline-design.md` §6 第 1 步、§7.2）。
    // 启动参数 `-ccUITest YES`。页面里装的是**真的聊天页**：`ChatView` ＋ `ChatInputView`，排法同 `AppView.chatStack`；
    // 房间槽位只建不连（不连 LiveKit、不依赖 bot），聊天记录用 `uitest-chat` 这个假房间名，每次启动先清空再灌 200 条。
    // 判定在 App 里做（§7.2「判定在 App 里做，测试只读结论」）：结论写进 `cc.probe` 的 label，明细写进它的 value，
    // 同时落一份 Documents/uitest-*.json。UI 测试工程在仓库根目录 `UITests/`，跑法见 `Tests/README.md`「界面回归」。
    //
    // 今天的四个问题对应的用例：
    //   · U5 / U6 切走回来黑屏（18:29）：「uitest.U5」按钮，页面自己切走 / 切回 6 次（第 1 次是冷启动后第一次）；
    //   · U1 发送后往下沉、消失（18:38）和 U11 发送后键盘收起（18:41）：「uitest.send」按钮布防，
    //     由 UI 测试**真的点输入框、真的打字回车**发三条「hi」，再点「uitest.finish」出结论；
    //   · 连发同样的「hi」被吞：离线测试 `Tests/CCSameTextTests.swift`（不在这一页）；U2 要假服务端，随第 3 步来。
    //
    // 旧发送路径的适配（`legacyEcho`）：旧 `ChatInputView` 走 `Session.send`，消息是 SDK 发出去以后本地回环才上屏的；
    // 这一页不连房间，SDK 发不出去也就不回环。所以探针看到输入框被清空（＝旧代码执行了发送）时，照 SDK 回环的样子
    // 往 `Session.messages` 里补一行（晚 120 ms，约等于一次往返）。第 4 步打字改走 `cc.post`、本机同步上屏以后删掉这段。
    //
    // 同一个文件也编进旧代码对照分支 `test/legacy-73eb623`（73eb623 ＋ 这一页），只用两边都有的接口。

    enum CCUITest {
        static var enabled: Bool { UserDefaults.standard.bool(forKey: "ccUITest") }
        static let room = "uitest-chat"
        static let seedCount = 200
        static func lineID(_ i: Int) -> String { "uitest-\(i)" }
        /// 老界面才要（见文件头「旧发送路径的适配」）；新聊天页打字同步写仓库，不用补。
        static var legacyEcho: Bool { !CCChatPipeline.enabled }

        static func feedFile() -> URL {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            return base.appendingPathComponent("chat-v2", isDirectory: true).appendingPathComponent("\(room).json")
        }

        static let chatMarker = "uitest.chat"
        static let inputMarker = "uitest.input"

        // 判定线（设计稿 §0.2）
        /// S4：量字缓存热 ≤ 150 ms、冷启动后第一次 ≤ 300 ms。
        static let warmLimitMs = 150.0
        static let coldLimitMs = 300.0
        /// S1（容器变化那条）：新行底边和输入栏顶边的间距从出现起保持不变，允许 1pt（同第 0 步 U14 的口径）。
        static let glueLimit = 1.0
        /// S8：发送后多久内输入框不再是第一响应者就算「键盘收了」。
        static let focusWindow = 1.0
        /// 每条发送跟踪多久。
        static let trackWindow = 2.0

        /// jarvis 房间最近 200 条的字数分布（同 `CCSpikeStore.lengths`，正文合成，不放聊天原文）。
        static let lengths: [Int] = [465, 152, 364, 413, 30, 41, 75, 1001, 487, 1001, 569, 44, 334, 1247, 1661, 209, 17, 128,
                                     19, 649, 627, 52, 15, 2, 161, 409, 110, 1001, 364, 133, 210, 139, 158, 1001, 810, 505,
                                     90, 1394, 112, 244, 752, 78, 258, 483, 68, 53, 832, 429, 504, 87, 735, 238, 43, 227, 382,
                                     57, 981, 664, 668, 50, 1080, 428, 140, 401, 108, 368, 1143, 742, 272, 49, 78, 536, 128,
                                     367, 42, 381, 123, 740, 209, 44, 57, 384, 137, 128, 41, 569, 81, 204, 216, 16, 335, 366,
                                     228, 279, 1001, 644, 110, 509, 629, 7, 217, 347, 47, 165, 204, 395, 212, 25, 451, 107,
                                     1, 21, 214, 278, 318, 587, 274, 188, 761, 213, 113, 791, 35, 509, 1001, 798, 96, 296,
                                     47, 232, 510, 691, 225, 25, 345, 82, 340, 32, 265, 14, 1001, 747, 364, 529, 302, 655,
                                     351, 665, 28, 5, 64, 373, 37, 364, 80, 204, 487, 1308, 40, 63, 110, 472, 138, 172, 11,
                                     1001, 223, 112, 930, 1001, 674, 294, 323, 170, 191, 1246, 1001, 482, 64, 744, 150, 313,
                                     515, 25, 141, 107, 131, 310, 15, 228, 90, 450, 65, 190, 333, 983, 1332, 25, 30, 674]

        static func synthText(_ n: Int, seed: Int) -> String {
            let cjk = Array("的一是在不了有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经")
            let words = ["TPU", "MaxText", "gmm_v2", "PR", "#7044", "FP8", "all-gather", "HBM", "kernel", "ok"]
            var s = ""
            var i = 0
            var rng = UInt64(truncatingIfNeeded: seed &* 2_654_435_761 &+ 1)
            func next() -> Int {
                rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Int(rng >> 33)
            }
            while s.count < n {
                i += 1
                if i % 60 == 0 { s.append("\n"); continue }
                if next() % 100 < 64 { s.append(cjk[next() % cjk.count]) } else { s += words[next() % words.count] + " " }
            }
            return String(s.prefix(max(1, n)))
        }

        /// 聊天记录文件（同 `CCChatHistory.url`）。每次启动先删掉，保证上一轮补进去的「hi」不留到下一轮。
        static func historyFile() -> URL {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            return base.appendingPathComponent("chat-history", isDirectory: true).appendingPathComponent("\(room).json")
        }
    }

    // MARK: - 探针工具

    @MainActor
    final class CCUITestLink: NSObject {
        private var link: CADisplayLink?
        private var onFrame: ((CFTimeInterval) -> Void)?

        func start(_ f: @escaping (CFTimeInterval) -> Void) {
            stop()
            onFrame = f
            let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }

        func stop() {
            link?.invalidate()
            link = nil
            onFrame = nil
        }

        @objc private func tick(_ l: CADisplayLink) { onFrame?(l.timestamp) }

        /// 视图此刻真实画在屏幕上的顶边（窗口坐标，逐级读表现层；动画中途读到的是中间值，不是终值）。
        static func minY(_ v: UIView) -> Double {
            var y: CGFloat = 0
            var cur: UIView? = v
            while let c = cur {
                let layer = c.layer.presentation() ?? c.layer
                y += layer.frame.minY
                if let s = c.superview { y -= (s.layer.presentation() ?? s.layer).bounds.minY }
                cur = c.superview
            }
            return Double(y)
        }

        /// 窗口里第一个可编辑的文本视图（就是输入框；气泡正文的文本视图只能选、不能编辑）。
        static func editableTextView(in v: UIView) -> UITextView? {
            if let tv = v as? UITextView, tv.isEditable { return tv }
            for s in v.subviews {
                if let hit = editableTextView(in: s) { return hit }
            }
            return nil
        }
    }

    // MARK: - 测试页的状态与判定

    @MainActor @Observable
    final class CCUITestModel {
        let slot: CCRoomSlot
        var showChat = false
        var summary = "idle"
        var results: [String] = []

        @ObservationIgnored private let link = CCUITestLink()
        @ObservationIgnored private var running = false

        init() {
            // 打字模式（`ChatInputView` 默认是「按住说话」，记在这个键上）
            UserDefaults.standard.set(false, forKey: "cc.chatInputVoice")
            CCUITestResponderProbe.install()
            try? FileManager.default.removeItem(at: CCUITest.historyFile())
            try? FileManager.default.removeItem(at: CCUITest.feedFile())
            slot = CCRoomSlot(name: CCUITest.room)
            var lines: [CCChatHistory.Line] = []
            var t = Date().addingTimeInterval(-86_400)
            for i in 0 ..< CCUITest.seedCount {
                t = t.addingTimeInterval(Double(20 + (i * 37) % 400))
                let n = CCUITest.lengths[i % CCUITest.lengths.count]
                let agent = i % 3 != 0
                lines.append(CCChatHistory.Line(id: CCUITest.lineID(i), date: t, agent: agent,
                                                text: CCUITest.synthText(agent ? n : min(n, 120), seed: i)))
            }
            CCChatHistory.shared.record(room: CCUITest.room, lines)
            if CCChatPipeline.enabled {
                // 新聊天页：同一批 200 条按服务端行灌进仓库（oseq 递增），当作已经拉全
                slot.feed.store.apply(lines.enumerated().map { i, l in
                    CCServerLine(id: l.id, side: l.agent ? .bot : .mine, text: l.text, oseq: 1000 + i, trev: 1000 + i,
                                 ts: l.date.timeIntervalSince1970)
                })
                slot.feed.store.ready = true
            }
        }

        /// 一行此刻画在屏幕上的上下边（窗口坐标）。新聊天页从列表控制器的布局算（读集合视图的表现层偏移），
        /// 老界面读行背后的标记。不在屏幕上 ⇒ nil。
        private func rowRect(_ id: String) -> (top: Double, bottom: Double)? {
            if CCChatPipeline.enabled {
                guard let c = CCChatListRegistry.controller(CCUITest.room), let cv = c.collectionView,
                      cv.window != nil, cv.alpha > 0.01, let f = c.layout.frame(of: id) else { return nil }
                let off = Double((cv.layer.presentation() ?? cv.layer).bounds.minY)
                let top = CCUITestLink.minY(cv) + Double(f.minY) - off
                return (top, top + Double(f.height))
            }
            guard let v = marker(id) else { return nil }
            let top = CCUITestLink.minY(v)
            return (top, top + Double(v.bounds.height))
        }

        /// 这一帧集合视图「已提交、还没渲染」：模型层偏移已经是新的、表现层还是旧的，而且没有动画在跑。
        /// 这时按模型的行位置减表现层的偏移，读出来的位置差了整整一次补偿（第 0 步 r1 / r2 的同一个读数问题：
        /// 漂移恰好等于新增内容高度；r6 / r7 的「盖住 1 帧、gap −44→8」差 52pt ＝ 一行 40 ＋ 行距 12）。第 0 步 r3 起跳过这种帧。
        @ObservationIgnored private var skippedUnrendered = 0

        private func listUnrendered() -> Bool {
            guard CCChatPipeline.enabled, let c = CCChatListRegistry.controller(CCUITest.room), let cv = c.collectionView,
                  let pres = cv.layer.presentation() else { return false }
            let animating = !(cv.layer.animationKeys()?.isEmpty ?? true)
            return !animating && abs(pres.bounds.minY - cv.layer.bounds.minY) > 0.5
        }

        private var lastRowID: String {
            CCChatPipeline.enabled ? (slot.feed.store.ids.last ?? "") : "m-" + CCUITest.lineID(CCUITest.seedCount - 1)
        }

        private func sleep(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }

        private func marker(_ id: String) -> UIView? {
            guard let v = CCSpikeMarkerRegistry.view(id), v.window != nil else { return nil }
            return v
        }

        private func save(_ name: String) {
            guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmmss"
            let url = dir.appendingPathComponent("uitest-\(name)-\(f.string(from: Date())).json")
            if let data = try? JSONSerialization.data(withJSONObject: ["summary": summary, "results": results],
                                                     options: [.prettyPrinted]) {
                try? data.write(to: url)
            }
        }

        private static func f1(_ v: Double) -> String { String(format: "%.1f", v) }

        // MARK: U5 / U6：切走再回来（18:29 黑屏）

        @ObservationIgnored private var showT0: CFTimeInterval = 0
        @ObservationIgnored private var showReadyMs: Double?
        @ObservationIgnored private var showBlank = 0
        @ObservationIgnored private var showFrames = 0
        @ObservationIgnored private var showTarget = ""

        /// S4：从触发到「视口与已渲染行相交、且锚定行（贴底 ＝ 最后一行）在应在位置」的那一帧。
        /// 应在位置：最后一行底边在视口底边（输入栏顶边）以上 0–40pt（列表底部留白）、不在它下面超过 1pt。
        private func showFrame(_ t: CFTimeInterval) {
            guard showReadyMs == nil else { return }
            showFrames += 1
            guard let chat = marker(CCUITest.chatMarker), let input = marker(CCUITest.inputMarker) else { return }
            let top = CCUITestLink.minY(chat)
            let bottom = CCUITestLink.minY(input)
            var visible = false
            if CCChatPipeline.enabled {
                if let r = rowRect(showTarget), r.top < bottom, r.bottom > top { visible = true }
            } else {
                for (id, box) in CCSpikeMarkerRegistry.views where id.hasPrefix("m-") {
                    guard let v = box.view, v.window != nil else { continue }
                    let y = CCUITestLink.minY(v)
                    if y < bottom, y + Double(v.bounds.height) > top { visible = true; break }
                }
            }
            var anchored = false
            if let r = rowRect(showTarget) {
                anchored = r.bottom <= bottom + 1 && r.bottom >= bottom - 40
            }
            if !visible { showBlank += 1 }
            if visible, anchored { showReadyMs = (t - showT0) * 1000 }
        }

        func runShow() async {
            guard !running else { return }
            running = true
            defer { running = false }
            summary = "running"
            results = []
            showTarget = lastRowID
            var pass = true
            var worstWarm = 0.0
            for k in 0 ..< 6 {
                if showChat {
                    showChat = false
                    await sleep(0.6)
                }
                showReadyMs = nil
                showBlank = 0
                showFrames = 0
                showT0 = CACurrentMediaTime()
                link.start { [weak self] t in self?.showFrame(t) }
                showChat = true
                var waited = 0.0
                while showReadyMs == nil, waited < 3.0 {
                    await sleep(0.05)
                    waited += 0.05
                }
                link.stop()
                let cold = k == 0
                let limit = cold ? CCUITest.coldLimitMs : CCUITest.warmLimitMs
                let name = cold ? "U6 冷启动后第一次进" : "U5 第 \(k) 次切回来"
                if let ms = showReadyMs {
                    let ok = ms <= limit
                    pass = pass && ok
                    if !cold { worstWarm = max(worstWarm, ms) }
                    results.append("\(ok ? "PASS" : "FAIL") \(name)：\(Int(ms.rounded())) ms / \(Int(limit))，之前空白 \(showBlank) 帧")
                } else {
                    pass = false
                    results.append("FAIL \(name)：3 秒内没就位（空白 \(showBlank) / \(showFrames) 帧）")
                }
                await sleep(0.4)
            }
            results.append("U5 最慢 \(Int(worstWarm.rounded())) ms")
            summary = pass ? "PASS" : "FAIL"
            save("U5")
        }

        // MARK: U1 / U11：真打字发送（18:38 往下沉、18:41 键盘收起）

        struct SendTrack {
            let rowID: String
            let at: CFTimeInterval
            var seen = false
            var missingAfterSeen = 0
            var hidden = 0
            var gap0: Double?
            var glueDev = 0.0
            var maxSink = 0.0
            var lastBottom: Double?
            var focusLost = false
            var trace: [String] = []
            /// 输入栏顶边在跟踪窗口里的最高 / 最低（窗口坐标）。行跟着输入栏一起动 ＝ 键盘 / 输入法高度变了，不是列表在漂。
            var inputMin = Double.infinity
            var inputMax = -Double.infinity
        }

        @ObservationIgnored private var input: UITextView?
        /// 真实键盘状态看系统通知（第三方输入法也会发），不看 XCUITest 的 `app.keyboards`——
        /// r2（12-16 23:0x）实测第三方输入法下 `app.keyboards` 一直查不到，点了输入框也查不到，读数不可信。
        @ObservationIgnored private var kbObservers: [NSObjectProtocol] = []
        @ObservationIgnored private var kbHides: [CFTimeInterval] = []
        @ObservationIgnored private var kbShown = false
        /// 键盘露出来的高度随时间（`keyboardWillChangeFrame` 的终点帧）。判 U11 用「发送后 1 秒那一刻键盘还在不在」，
        /// 不用「1 秒内有没有收起通知」：第三方输入法回车后会先发一次收起再立刻弹回（r3：收起通知 3 次，截图键盘一直在）。
        @ObservationIgnored private var kbHeights: [(t: CFTimeInterval, h: Double, fr: Bool)] = []
        @ObservationIgnored private var lastText = ""
        @ObservationIgnored private var sends: [SendTrack] = []

        /// 布防：显示聊天页、找到输入框并挂上 `cc.input`，之后每帧看输入框和新行。UI 测试看到 label 变成 armed 再动手。
        /// 对照组（r6）：A ＝ 回车发送 ＋ 整段赋值清空（现在的写法）；B ＝ 按钮发送 ＋ 整段赋值；C ＝ 回车 ＋ 按编辑操作清空。
        @ObservationIgnored private var variant = "A"
        @ObservationIgnored private var armedTraits = ""

        private static func traits(_ tv: UITextView) -> String {
            "return=\(tv.returnKeyType.rawValue) kb=\(tv.keyboardType.rawValue) auto=\(tv.enablesReturnKeyAutomatically) "
                + "accessory=\(tv.inputAccessoryView.map { String(describing: type(of: $0)) } ?? "nil") inputView=\(tv.inputView == nil ? "nil" : "有")"
        }

        /// H 组：不经 XCUITest 打字——App 自己往输入框里插「hi」（走文本系统的 insertText，不是模拟硬件键盘），
        /// 再调同一个发送函数（测试页「发」按钮那条通知）。
        func hookSend() {
            guard summary == "armed", let tv = input else { return }
            tv.insertText("hi")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                NotificationCenter.default.post(name: Notification.Name("cc.uitest.sendNow"), object: nil)
            }
        }

        /// F 组：只往仓库插一行（列表照常提交），不碰输入框。
        func insertOnly() {
            guard summary == "armed" else { return }
            CCChatListRegistry.controller(CCUITest.room)?.willSendMine()
            let id = "cca-" + UUID().uuidString.lowercased()
            sends.append(SendTrack(rowID: id, at: CACurrentMediaTime()))
            slot.feed.store.sendLocal(id: id, text: "hi")
        }

        func armSend(variant v: String = "A") async {
            guard !running else { return }
            variant = v
            CCPasteTextView.clearMode = v == "C" ? "replace" : "assign"
            CCPasteTextView.sendClearOnly = v == "E"
            CCUITestResponderProbe.log = []
            CCUITestResponderProbe.recording = true
            running = true
            summary = "arming"
            results = []
            sends = []
            skippedUnrendered = 0
            if !showChat {
                showChat = true
                await sleep(1.5)
            }
            guard let window = marker(CCUITest.inputMarker)?.window,
                  let tv = CCUITestLink.editableTextView(in: window)
            else {
                results.append("ERROR 找不到输入框")
                summary = "ERROR"
                running = false
                return
            }
            tv.accessibilityIdentifier = "cc.input"
            input = tv
            armedTraits = Self.traits(tv)
            kbHides = []
            kbHeights = []
            kbObservers.forEach { NotificationCenter.default.removeObserver($0) }
            kbObservers = [
                NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil,
                                                       queue: .main) { [weak self] n in
                    let end = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
                    let screenH = UIScreen.main.bounds.height
                    let h = max(0, Double(screenH - end.minY))
                    MainActor.assumeIsolated {
                        let fr = self?.input?.isFirstResponder ?? false
                        self?.kbHeights.append((CACurrentMediaTime(), h, fr))
                        CCUITestResponderProbe.note("键盘帧→\(Int(h))pt，第一响应者 \(CCUITestResponderProbe.firstResponderName())", UIApplication.shared)
                    }
                },
                NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil,
                                                       queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.kbHides.append(CACurrentMediaTime())
                        self?.kbShown = false
                    }
                },
                NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil,
                                                       queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.kbShown = true }
                },
            ]
            lastText = tv.text ?? ""
            link.start { [weak self] t in self?.sendFrame(t) }
            summary = "armed"
        }

        private func sendFrame(_ t: CFTimeInterval) {
            guard let tv = input else { return }
            let text = tv.text ?? ""
            let before = lastText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !before.isEmpty, text.isEmpty { sent(before, at: t) }
            lastText = text
            let inputTop = marker(CCUITest.inputMarker).map(CCUITestLink.minY)
            let unrendered = listUnrendered()
            if unrendered { skippedUnrendered += 1 }
            for i in sends.indices where t - sends[i].at <= CCUITest.trackWindow {
                if t - sends[i].at <= CCUITest.focusWindow, !tv.isFirstResponder { sends[i].focusLost = true }
                guard let top = inputTop, !unrendered else { continue }
                guard let rect = rowRect(sends[i].rowID) else {
                    if sends[i].seen { sends[i].missingAfterSeen += 1 }
                    continue
                }
                sends[i].seen = true
                let bottom = rect.bottom
                if let lb = sends[i].lastBottom { sends[i].maxSink = max(sends[i].maxSink, bottom - lb) }
                sends[i].inputMin = min(sends[i].inputMin, top)
                sends[i].inputMax = max(sends[i].inputMax, top)
                sends[i].lastBottom = bottom
                let gap = top - bottom
                if gap < -1 { sends[i].hidden += 1 }   // 新行底边跑到输入栏顶边下面：被盖住了
                if let g0 = sends[i].gap0 { sends[i].glueDev = max(sends[i].glueDev, abs(gap - g0)) } else { sends[i].gap0 = gap }
                if sends[i].trace.count < 40 {
                    sends[i].trace.append("+\(Int(((t - sends[i].at) * 1000).rounded()))ms gap=\(Self.f1(gap))")
                }
            }
        }

        /// 旧代码执行了一次发送（输入框被清空）。
        private func sent(_ body: String, at t: CFTimeInterval) {
            if CCChatPipeline.enabled {
                // 新聊天页：回车那一刻已经同步写进仓库了，最后一行就是它
                sends.append(SendTrack(rowID: slot.feed.store.ids.last ?? "", at: t))
                return
            }
            let id = UUID().uuidString
            sends.append(SendTrack(rowID: "m-\(id)", at: t))
            guard CCUITest.legacyEcho else { return }
            let session = slot.session
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                var all = session.messages
                all.append(ReceivedMessage(id: id, timestamp: Date(), content: .userInput(body), isFinal: true))
                session.restoreMessageHistory(all)
            }
        }

        func finishSend() async {
            guard summary == "armed" else { return }
            await sleep(0.3)
            link.stop()
            let armedSerial = (input as? CCPasteTextView)?.serial ?? -1
            let armedInputMode = (input as? CCPasteTextView)?.inputModeNote ?? "?"
            let finishTraits = input.map { Self.traits($0) } ?? "?"
            CCUITestResponderProbe.recording = false
            CCPasteTextView.sendClearOnly = false
            input = nil
            // 发送后 1 秒那一刻键盘露出来的高度：最后一次帧变化在那之前的那个终点高度。≈0 ⇒ 键盘收了
            func kbHeight(at t: CFTimeInterval) -> Double? { kbHeights.last(where: { $0.t <= t })?.h }
            for i in sends.indices {
                if let h = kbHeight(at: sends[i].at + CCUITest.focusWindow), h < 50 { sends[i].focusLost = true }
            }
            let kbTrace = kbHeights.map { e in
                let rel = sends.first.map { e.t - $0.at } ?? 0
                return String(format: "%+.2fs→%.0fpt%@", rel, e.h, e.fr ? "" : "(无焦点)")
            }.joined(separator: " ")
            results.append("输入框实例：一共建过 \(CCPasteTextView.made) 个，布防时是 #\(armedSerial)；焦点记录：\(CCPasteTextView.focusLog.joined(separator: " / "))")
            results.append("键盘收起通知 \(kbHides.count) 次；App 在前台：\(UIApplication.shared.applicationState == .active ? "是" : "否")；"
                + "键盘高度变化（相对第 1 条发送）：\(kbTrace)")
            let enough = sends.count >= 3
            var u1 = enough
            var u11 = enough
            if !enough { results.append("只认到 \(sends.count) 次发送（要 3 次）") }
            for (k, s) in sends.enumerated() {
                let sinkOK = s.seen && s.hidden == 0 && s.missingAfterSeen == 0 && s.glueDev <= CCUITest.glueLimit
                u1 = u1 && sinkOK
                u11 = u11 && !s.focusLost
                let shown = s.seen ? "出现" : "没出现"
                results.append("第 \(k + 1) 条：U1 \(sinkOK ? "PASS" : "FAIL")（\(shown)，被输入栏盖住 \(s.hidden) 帧，出现后消失 \(s.missingAfterSeen) 帧，"
                    + "与输入栏间距最大变化 \(Self.f1(s.glueDev))pt / \(Self.f1(CCUITest.glueLimit))，新行随输入栏整体下移最多 \(Self.f1(s.maxSink))pt，"
                    + "输入栏顶边在窗口里移动 \(s.inputMax.isFinite ? Self.f1(s.inputMax - s.inputMin) : "-")pt）；"
                    + "U11 \(s.focusLost ? "FAIL（发送后 1 秒键盘已收起或输入框失去焦点）" : "PASS")")
                if !sinkOK { results.append("   轨迹：" + s.trace.joined(separator: " | ")) }
            }
            results.append("跳过「已提交未渲染」帧 \(skippedUnrendered) 帧")
            results.append("输入框属性 布防时：\(armedTraits) ／ 结束时：\(finishTraits)")
            results.append("响应者记录：\(CCUITestResponderProbe.log.joined(separator: " / "))")
            results.append("对照组 \(variant)（\(variant == "B" ? "按钮发送" : "回车发送")、\(CCPasteTextView.clearMode == "replace" ? "按编辑操作清空" : "整段赋值清空")）；"
                + "系统键盘限定：\(UserDefaults.standard.bool(forKey: "ccUITestSystemKeyboard") ? "是" : "否")；输入法：\(armedInputMode)")
            summary = "DONE U1=\(u1 ? "PASS" : "FAIL") U11=\(u11 ? "PASS" : "FAIL")"
            save("send")
            running = false
        }
    }

    // MARK: - 页面

    struct CCUITestScreen: View {
        @State private var model = CCUITestModel()
        @FocusState private var keyboardFocus: Bool

        var body: some View {
            Group {
                if CCChatPipeline.enabled {
                    pipelinePage
                } else {
                    legacyPage
                }
            }
            .environmentObject(model.slot.session)
            .environment(model.slot)
            .overlay(alignment: .topTrailing) { controls }
            .overlay(alignment: .topLeading) {
                Text(verbatim: model.summary)
                    .font(.system(size: 1))
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .accessibilityIdentifier("cc.probe")
                    .accessibilityLabel(Text(verbatim: model.summary))
                    .accessibilityValue(Text(verbatim: model.results.joined(separator: "\n")))
            }
        }

        /// 新聊天页：真的 `CCChatPage`（UIKit 列表 ＋ 托管的输入栏）。「切走了」＝ 整页拆掉。
        private var pipelinePage: some View {
            ZStack {
                if model.showChat {
                    CCChatPage(slot: model.slot) {
                        ChatInputView(keyboardFocus: $keyboardFocus)
                            .background { CCSpikeMarker(id: CCUITest.inputMarker) }
                    }
                } else {
                    Color(uiColor: .systemBackground)
                        .overlay(Text(verbatim: "切走了").foregroundStyle(.secondary))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { CCSpikeMarker(id: CCUITest.chatMarker) }
        }

        private var legacyPage: some View {
            VStack(spacing: 0) {
                ZStack {
                    if model.showChat {
                        ChatView()
                            .environment(\.ccSpikeMarkers, true)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        // 「切走了」：聊天视图整个拆掉，跟切到别的标签页 / 别的房间一样，回来是新建的
                        Color(uiColor: .systemBackground)
                            .overlay(Text(verbatim: "切走了").foregroundStyle(.secondary))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { CCSpikeMarker(id: CCUITest.chatMarker) }
                ChatInputView(keyboardFocus: $keyboardFocus)
                    .background { CCSpikeMarker(id: CCUITest.inputMarker) }
            }
        }

        private var controls: some View {
                VStack(alignment: .trailing, spacing: 6) {
                    HStack(spacing: 6) {
                        Button("U5") { Task { await model.runShow() } }
                            .accessibilityIdentifier("uitest.U5")
                        Button("发送布防") { Task { await model.armSend() } }
                            .accessibilityIdentifier("uitest.send")
                        Button("B") { Task { await model.armSend(variant: "B") } }
                            .accessibilityIdentifier("uitest.arm.B")
                        Button("C") { Task { await model.armSend(variant: "C") } }
                            .accessibilityIdentifier("uitest.arm.C")
                        Button("发") { NotificationCenter.default.post(name: Notification.Name("cc.uitest.sendNow"), object: nil) }
                            .accessibilityIdentifier("uitest.sendNow")
                        Button("E") { Task { await model.armSend(variant: "E") } }
                            .accessibilityIdentifier("uitest.arm.E")
                        Button("F") { Task { await model.armSend(variant: "F") } }
                            .accessibilityIdentifier("uitest.arm.F")
                        Button("插") { model.insertOnly() }
                            .accessibilityIdentifier("uitest.insertOnly")
                        Button("H") { model.hookSend() }
                            .accessibilityIdentifier("uitest.hookSend")
                        Button("出结论") { Task { await model.finishSend() } }
                            .accessibilityIdentifier("uitest.finish")
                    }
                    .font(.system(size: 13))
                    .padding(6)
                    .background(Capsule().fill(.regularMaterial))
                    if !model.results.isEmpty {
                        ScrollView {
                            Text(verbatim: model.results.joined(separator: "\n"))
                                .font(.system(size: 11, design: .monospaced))
                        }
                        .frame(width: 320, height: 220)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.regularMaterial))
                        .allowsHitTesting(false)
                    }
                }
                .padding(8)
        }
    }
#endif
