import Foundation

/// 「这段回复的完整音频在不在本地」的纯规则 —— 只依赖 Foundation，离线可测（`Tests/CCReplyCacheRulesTests.swift`）。
///
/// Chris 2026-12-14 22:23：「现在没有一个地方显示我的音频文件是不是已经缓存在本地了……播放和暂停的按钮，
/// 如果音频已经下载到了本地，就把这个按钮加上方框。」
///
/// ## 数据从哪来（单一来源）
///
/// 只有一份：`CCReplyAudioStore.index`（房间 → 本地有完整音频的 fid）。三条路往
/// Application Support/CCReplyAudio/<房间>/ 写 `<fid>.m4a`，写完都回主线程更新这一份：
///
/// - 直播段整段生成完推来的（`cc.reply-audio`）
/// - 预合成提前推来的（`cc.reply-audio` 带 `pre=1`）
/// - 历史回复按需取回的（`cc.audio`，`CCHistoryAudio` → `CCReplyAudioStore.adopt`）
///
/// 淘汰（只留 20 段）和「用的时候发现文件没了」也只改这一份。气泡、本地播放器、`CCReplyQueue`
/// 读的都是 `CCReplyAudioStore.has`，不另起一套。
///
/// ## 写盘之后为什么整目录重扫，不用后台带回来的「留下了哪些」
///
/// 字节流 handler 在 SDK 的后台任务里各跑各的：两段几乎同时到（预合成一口气推好几段就是这样），
/// A 先写盘、淘汰、算出 {…, A}；B 再写盘、淘汰、算出 {…, A, B}；但两次回主线程的先后不保证 ——
/// B 先到、A 后到的话，A 那份旧结果把 B 盖掉，B 明明在盘上按钮却不带框。
/// 所以回到主线程以后**照盘上现在的样子重扫**（≤ 21 个文件），盘是唯一的真相（`reconciled`）。
nonisolated enum CCReplyCacheRules {
    typealias Index = [String: Set<String>]

    /// 目录里的文件名 → 本地有完整音频的 fid。只认 `<合法 fid>.m4a`（`atomic` 写盘的临时文件、别的后缀都不算）。
    static func fids(fileNames: [String]) -> Set<String> {
        Set(fileNames.compactMap { name -> String? in
            let ns = name as NSString
            guard ns.pathExtension == "m4a" else { return nil }
            let fid = ns.deletingPathExtension
            return CCHistoryAudioRules.validRef(fid) ? fid : nil
        })
    }

    // MARK: - 音频不完整（2026-12-15）

    /// 服务端合成被截断、轮到播时从断点补也没补全，推来的那份缺后半截：`cc.reply-audio` 带 `incomplete=1`。
    /// App 在同目录留一个 `<fid>.partial` 标记（跟 m4a 同生共死，重启后照样认得），气泡上标「音频不完整」。
    /// 之后同一段再推来完整版（不带 `incomplete`）就删掉标记。起因：Chris 12-15 08:42「后边那段哪去了？」
    static let partialSuffix = "partial"

    /// 目录里的文件名 → 本地音频**不完整**的 fid：要 `<fid>.partial` 和 `<fid>.m4a` 都在（光有标记、文件被淘汰了不算）。
    static func partialFids(fileNames: [String]) -> Set<String> {
        let audio = fids(fileNames: fileNames)
        return Set(fileNames.compactMap { name -> String? in
            let ns = name as NSString
            guard ns.pathExtension == partialSuffix else { return nil }
            let fid = ns.deletingPathExtension
            return audio.contains(fid) ? fid : nil
        })
    }

    /// 收到一份 `cc.reply-audio`：标记文件该留还是该删（attributes 里的 `incomplete`）。
    static func keepsPartialMarker(attributes: [String: String]) -> Bool {
        attributes["incomplete"] == "1"
    }

    /// 气泡上那行小字：不完整才有。
    static func partialNote(_ partial: Bool) -> String? {
        partial ? "音频不完整" : nil
    }

    /// 这段本地有没有完整音频。认不出是哪一段（nil，老记录）一律算没有。
    static func isCached(_ index: Index, room: String, fid: String?) -> Bool {
        guard let fid else { return false }
        return index[room]?.contains(fid) ?? false
    }

    /// 写盘 / 淘汰之后：这个房间照盘上重扫的结果**整个替换**，别的房间不动。
    static func reconciled(_ index: Index, room: String, onDisk: Set<String>) -> Index {
        var next = index
        next[room] = onDisk
        return next
    }

    /// 要用的时候发现文件不在了（被删了）：这一段回到「未缓存」。
    static func missing(_ index: Index, room: String, fid: String) -> Index {
        var next = index
        next[room]?.remove(fid)
        return next
    }

    // MARK: - 按钮外观

    /// 播放 / 暂停那颗按钮跟缓存有关的外观。
    ///
    /// **只由「这段在不在本地」决定** —— 正在放 / 暂停 / 远程直播 / 已切到本地 / Mac 上压淡与否都不进来：
    /// 框表示的是「文件在手机上」，不是「现在从哪放」。所以入参里就没有播放状态。
    struct Look: Equatable, Sendable {
        /// 外面画不画圆角方框。
        let framed: Bool
        /// 读屏在按钮名字后面念的：「播放，已缓存到本地」/「播放，在线」。
        let accessibilityValue: String
        /// Mac 鼠标悬停的提示。
        let tooltip: String
    }

    static func look(cached: Bool) -> Look {
        cached
            ? Look(framed: true, accessibilityValue: "已缓存到本地", tooltip: "音频已在本地")
            : Look(framed: false, accessibilityValue: "在线", tooltip: "在线播放")
    }

    /// 本地那份缺后半截（`partial`）：框照画（文件确实在本地），读屏 / 悬停说清楚不完整。
    static func look(cached: Bool, partial: Bool) -> Look {
        guard cached && partial else { return look(cached: cached) }
        return Look(framed: true, accessibilityValue: "已缓存到本地，音频不完整",
                    tooltip: "音频在本地，但不完整：合成中断，后半截没有")
    }

    /// 气泡上一颗按钮：查索引再给外观。
    static func look(_ index: Index, room: String, fid: String?) -> Look {
        look(cached: isCached(index, room: room, fid: fid))
    }

    /// 方框的描边粗细（pt）。
    static let strokeWidth: Double = 1.5
    /// 方框颜色 ＝ 按钮同色再压到这个不透明度：看得出、不抢眼。
    static let strokeOpacity: Double = 0.55

    /// 方框出现 / 消失的淡入时长；「减弱动态效果」打开时不做动画（nil ＝ 直接变）。
    ///
    /// 这里不走 `ccAnimation`：那个在减弱时退化成淡出，而这颗按钮的要求是**减弱时完全不动**。
    static func fade(reduceMotion: Bool) -> Double? {
        reduceMotion ? nil : 0.15
    }
}
