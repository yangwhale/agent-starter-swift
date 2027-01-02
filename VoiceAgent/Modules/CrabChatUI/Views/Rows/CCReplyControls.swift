import SwiftUI

/// 把「鼠标停在上面没有」交给内容。`ChatView.agentBubble` 是方法不是 View，自己存不了每一行的悬停状态，
/// 包一层这个就各行各管各的。iOS 上也包着（iPad 指针也会报），但只有 Mac 拿它来用（`CCReplyControls.dimsWhenIdle`）。
struct CCHoverReader<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovering = false

    var body: some View {
        content(hovering)
            .onHover { hovering = $0 }
    }
}

/// 气泡里那行播放控制：**每条回复都有**（Chris 12-08 22:29：「前面发过的那些按钮别消失，
/// 点哪句重播哪句」），四颗齐全：后退 10 秒、暂停 / 继续、重播、前进 10 秒。
///
/// - 正在放的就是这条：四颗都作用在它上面，外加一条进度。
/// - 放的不是这条：点「播放」或「重播」都是从头放这条；前进 / 后退变灰（没在放的东西没法拖）。
/// - 认不出是哪一段（老记录）：只在最后一条上给，作用于当前段，跟原来一样。
///
/// ## 2026-12-09 起：本地有这段的完整音频就本地放（Chris 12-09 08:10）
///
/// 服务端每段回复整段生成完会把音频推过来（`cc.reply-audio` → `CCReplyAudioStore`）。
/// 本地有 → 四颗都控本地播放器（`CCLocalReplyPlayer`）；没有 → 照旧 RPC 遥控服务端。
/// 正在直播的那段文件到了以后，点它的任何一颗都会**从远程当前位置切到本地**、远程在本端静音。
/// 判断全在 `CCPlaybackRules`（离线可测），执行在 `CCLocalReplyPlayer.perform`，手表 / 锁屏 / 耳机共用同一条。
///
/// ⚠️ 按钮带的是**画出来的那个意思**（画的是「暂停」就传 `.pause`，不传「翻一下」）：按下去那一刻本地刚好
/// 播完、自动接到下一段时，按的仍然是暂停，不会变成「从头再放一遍」（Chris 12-14 21:51 之后）。
/// 暂停 / 继续同步给服务端（远程还推着这段、或者服务端在等 App 本地播完这段时），两边状态一致。
///
/// 原来的第五颗「切到本地」（灰色电脑 / 手机图标，12-09 08:13 加）2026-12-14 去掉（Chris 23:57）：
/// 播放键外面的圆角框已经表示「这段在本地」，直播段文件到了以后点后退 / 暂停 / 继续 / 前进都会从远程当前位置切到本地
/// （`CCPlaybackRules` 里的 `.handoff`），用不着单独一颗。
///
/// ## 为什么单独成一个 View（Chris 12-09 09:37：本地播放时 ±10 秒失效、进度条没了、图标不换）
///
/// 原来是 `ChatView` 里的一个 `@ViewBuilder` 方法，挂在聊天 `LazyVStack` 的 `ForEach` 行闭包里（当时列表还是倒置的）。
/// 根因是 `CCLocalReplyPlayer.isLoaded` 先看 `@ObservationIgnored` 的 `player` 短路，界面没登记
/// `room` / `fid`（已在那边修掉）；顺手把这行拆成独立的 View —— **自己的 `body` 就是自己的观察范围**，
/// 本地 / 远程播放器哪个属性变了只重算这一行，不靠懒加载行闭包的观察登记，也不牵动整页。
///
/// 「在放」一律按**听得见**算：远程那条在本端被静音（`speakerDucked`，本地刚播完、远程还在推同一段）时
/// 远程那套状态不算「在放」—— 显示「播放」、不给进度、不能拖。
struct CCReplyControls: View {
    let slot: CCRoomSlot
    let fid: String?
    let latest: Bool
    /// 鼠标是不是停在这条回复上（`CCHoverReader` 给的）。只有 Mac 拿它来决定亮不亮。
    var hovering = false
    /// 「已缓存到本地」那个方框：减弱动态效果时不淡入、直接出现（`CCReplyCacheRules.fade`）。
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let s = slot
        let p = s.playback
        let local = CCLocalReplyPlayer.shared
        // 跟服务端状态走（2026-12-15 13:27 起）：这一行**只从服务端状态算**（`p` 的字段这时全由状态推出来，
        // `CCPlaySync.bubble`）—— 不看本地播放器、不看远程那路压没压。谁按的都一样：本机、另一台设备、飞书。
        // 2026-12-18：本机有文件时按下去本地先动，`p` 这时画的是本机推出来的那一版（`CCPlaySyncDriver.effective`），图标不等网络。
        // 老服务端才用下面那套本地 / 远程分开看的老判断。
        let synced = CCPlaySyncDriver.shared.synced(s.name)
        let b = CCPlaySync.bubble(CCPlaySync.RemoteView(active: p.isActive, paused: p.isPaused, fid: p.fid,
                                                        played: p.played, total: p.total, queued: p.queued,
                                                        shelved: p.shelved),
                                  fid: fid, latest: latest)
        let isLocal = !synced && local.isLoaded(room: s.name, fid: fid)
        let isCurrent = fid != nil ? (fid == p.fid) : latest
        // 远程那边：这条正在放（暂停也算）、而且听得见。本地装着这条时远程那套状态不看。
        let remoteLive = synced ? b.current : (!isLocal && isCurrent && p.isActive && !s.speakerDucked)
        let canSeek = synced ? b.canSeek : (isLocal || remoteLive)
        // 播放 / 暂停图标跟实际出声走：本地看 `local.isPlaying`，远程看 `isPaused`。
        let audible = synced ? b.audible : (isLocal ? local.isPlaying : (remoteLive && !p.isPaused))
        // Mac：平时压淡到 0.3，鼠标移到这条回复上、或者正在放的就是这条（本地装着 / 远程在放）才全亮。
        // 微信气泡里没有这种常驻按钮，每条回复底下一排四颗深色图标是并排看最抢眼的一处（2026-12-12）。
        // 不整个藏掉：藏了每个气泡底下留一截空白，而且第一次用的人不知道那里有东西。
        // 搁置着（2026-12-22：手动暂停着又发了新消息，这段让路）：写「停在 0:23」，播放键从那儿接着放。
        let shelvedAt = synced ? b.shelvedAt : nil
        let dim = Self.dimsWhenIdle && !(hovering || isLocal || remoteLive)
        // 文字先到、声音还在服务端排队（2026-12-14 起服务端收下就发文字，见 `CCReplyMeta`）：
        // 先画「待播」占位，轮到它（服务端在放的换成它）或整段音频到了再换成四颗按钮。
        let pending = !isLocal && s.botStatus.isReplyPending(
            fid: fid, currentFid: p.fid, hasLocal: { CCReplyAudioStore.shared.has(room: s.name, fid: $0) })
        let barMinHeight = CCHitRules.Reply.key(CCHitRules.current).height
        if pending {
            HStack(spacing: Self.spacing) {
                Image(systemName: "hourglass")
                Text(verbatim: "待播")
                    .font(.system(size: 12))
                    .lineLimit(1)
            }
            .font(.system(size: Self.iconSize - 2, weight: Self.iconWeight))
            .foregroundStyle(Self.tint)
            // 锁定与四颗播放按钮等高（iOS 36pt / Mac 16pt）：从「待播」切到播放控制条时行高零跳变，避免固定高度格子溢出压到下一条气泡。
            .frame(minHeight: barMinHeight)
            .opacity(Self.dimsWhenIdle && !hovering ? 0.5 : 0.8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "语音排队中，轮到了会自动播放"))
        } else if fid != nil || (latest && (p.isActive || p.canReplay || s.isSpeaking)) {
            HStack(spacing: Self.spacing) {
                // 播放键之间间距 0、每颗宽度就是点击区宽度（`CCHitRules.Reply`）：挨着但不重叠、不留缝。
                HStack(spacing: CCHitRules.Reply.keySpacing) {
                    controlButton("gobackward.10", "后退") { Task { await local.perform(.seek(-10), slot: s, fid: fid) } }
                        .disabled(!canSeek)
                    // 播放 / 暂停这一颗：本地有这段的完整音频就外加一个圆角方框（Chris 12-14 22:23）。
                    // 外观只看「在不在本地」（`CCReplyCacheRules.look`），读的是 `CCReplyAudioStore` 那一份索引 ——
                    // 预合成写盘、直播段整段到达、历史取回、淘汰，那一刻这里就重画。
                    let cache = CCReplyCacheRules.look(cached: CCReplyAudioStore.shared.has(room: s.name, fid: fid))
                    Group {
                        if audible {
                            controlButton("pause.fill", "暂停") { Task { await local.perform(.pause, slot: s, fid: fid) } }
                        } else if isLocal || remoteLive || shelvedAt != nil {
                            controlButton("play.fill", "继续") { Task { await local.perform(.resume, slot: s, fid: fid) } }
                        } else {
                            controlButton("play.fill", "播放") { Task { await local.perform(.resume, slot: s, fid: fid) } }
                        }
                    }
                    .modifier(CCCachedFrame(look: cache, tint: Self.tint, size: Self.cacheFrameSize,
                                            radius: Self.cacheFrameRadius, reduceMotion: reduceMotion))
                    controlButton("goforward.10", "前进") { Task { await local.perform(.seek(10), slot: s, fid: fid) } }
                        .disabled(!canSeek)
                    // 跳过本段（Chris 12-14 22:49）：只画在当前段上；最后一段也能按 ＝ 直接播完、结束播放（12-21 13:49，`CCPlaybackRules.skipButton`）。
                    let skip = CCPlaybackRules.skipButton(local.snapshot(s), fid)
                    if skip.show {
                        controlButton("forward.end.fill", "跳过本段") { Task { await local.perform(.skip, slot: s, fid: fid) } }
                            .disabled(!skip.enabled)
                    }
                    // 重播放在前进后面：后退 · 播放 · 前进 三颗一组，播放夹在中间（Chris 2026-12-10）
                    controlButton("arrow.counterclockwise", "重播", last: true) { Task { await local.perform(.replay, slot: s, fid: fid) } }
                }
                if let shelvedAt {
                    Text(verbatim: CCPlaySync.shelfLabel(shelvedAt))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                // 服务端重播不了、`cc.audio` 也取不到（历史回复，服务端重播缓存 7 天）：如实写出来（12-10）。
                // 服务端说这段**根本没合成出来**（12-16）：写「语音没生成」，旁边给「重新生成」 —— 点了让服务端
                // 现合成一遍、发过来，到了就本地放。
                if let fid, !isLocal {
                    let hs = CCHistoryAudio.shared.status(room: s.name, kind: .reply, ref: fid)
                    if let note = CCHistoryAudioRules.label(hs) {
                        Text(verbatim: note)
                            .font(.system(size: 12))
                            .lineLimit(1)
                    }
                    if CCHistoryAudioRules.offersRegen(hs) {
                        Button {
                            Task {
                                if await CCHistoryAudio.shared.regenerate(s, ref: fid) != nil {
                                    local.play(slot: s, fid: fid)
                                }
                            }
                        } label: {
                            Text(verbatim: CCHistoryAudioRules.regenTitle)
                                .font(.system(size: 12, weight: .semibold))
                                .underline()
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(CCHistoryAudioRules.regenTitle)
                    }
                }
                // 同一条进度：本地播时吃本地播放器的 played / duration（出声时 0.2 秒刷一次），远程吃 progress 轮询。
                if isLocal, local.duration > 0 {
                    ProgressView(value: min(local.played, local.duration), total: local.duration)
                        .tint(.fg2)
                        .frame(maxWidth: 60)
                } else if remoteLive, let total = p.total, total > 0 {
                    ProgressView(value: min(p.played, total), total: total)
                        .tint(.fg2)
                        .frame(maxWidth: 60)
                }
            }
            .frame(minHeight: barMinHeight)
            .labelStyle(.iconOnly)
            .font(.system(size: Self.iconSize, weight: Self.iconWeight))
            .foregroundStyle(Self.tint)
            .opacity(dim ? 0.3 : 1)
            .ccAnimation(.easeOut(duration: 0.15), value: dim)
        }
    }

    /// Mac 上整行小一号，别抢眼（Chris 2026-12-09）。
    #if os(macOS)
        private static let iconSize: CGFloat = 12
        /// 播放键那组和后面的「音频已过期」/ 进度条之间（播放键之间是 0，见 `CCHitRules.Reply`）。
        private static let spacing: CGFloat = 3 * .grid
        /// Mac：笔画 medium → regular、颜色从带紫调的 `.fg2`（#5A5E7A）换成图标栏那个中性灰，
        /// 跟微信图标一个粗细一个灰（2026-12-12）。
        private static let iconWeight: Font.Weight = .regular
        private static let tint: Color = CCMacLook.icon
        private static let dimsWhenIdle = true
        /// 「已缓存」方框：Mac 上图标 12 号，框比图标四周各宽出 4～5 pt，
        /// 不撑开这一行（overlay 不参与布局），也不碰到两边的 ±10 秒（按钮布局框 28 宽，框 22 宽画在里面）。
        private static let cacheFrameSize = CGSize(width: 22, height: 19)
        private static let cacheFrameRadius: CGFloat = 5
    #else
        /// 手机上按钮放大：15 号图标总按不到（Chris 2026-12-10）。点击区 2026-12-15 起 44×44（`CCHitRules.Reply`）。
        private static let iconSize: CGFloat = 21
        private static let spacing: CGFloat = 1 * .grid
        private static let iconWeight: Font.Weight = .medium
        private static let tint: Color = .fg2
        /// 触屏没有悬停（iPad 两栏也一样），压淡了就再也亮不起来 —— iOS 一律不压。
        private static let dimsWhenIdle = false
        /// 「已缓存」方框：手机上图标 21 号、布局框 44×36，框画在里面一圈（不撑开这一行）。
        private static let cacheFrameSize = CGSize(width: 34, height: 30)
        private static let cacheFrameRadius: CGFloat = 8
    #endif

    /// 点击区（2026-12-15）：原来 Mac 上只有字形本身（约 13×14 pt，键间 12 pt 全是死区），手机 40×36、键间 4 pt 死区。
    /// 现在布局框取 `CCHitRules.Reply.key`（Mac 28×16、手机 44×36）、键间 0，上下再用 contentShape 外扩到 28 / 44 ——
    /// 气泡不变高。`last`（重播）往右再吃掉和步骤图标之间空隙的一半。
    private func controlButton(_ symbol: String, _ title: String, last: Bool = false,
                               _ action: @escaping () -> Void) -> some View {
        let p = CCHitRules.current
        let size = CCHitRules.Reply.key(p)
        return Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)   // 四颗齐了放不下字，只留图标（读屏仍念标题）
                .frame(width: size.width, height: size.height)
                .ccHitOutset(CCHitRules.Reply.keyOutset(p, last: last))
        }
        .buttonStyle(.plain)
    }
}
