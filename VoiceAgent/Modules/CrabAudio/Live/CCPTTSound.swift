import AVFoundation
import Foundation
#if os(iOS)
    import AudioToolbox
#elseif os(macOS)
    import AppKit
#endif

/// 按住说话的两声提示音（Chris 2026-12-08 15:27 / 15:30）：**真正能开口了**一声最短的「叮」，
/// **发出去了**一声 iMessage 的「咻」。闭着眼用手表 / 耳机时全靠它知道录上没有、发出去没有。
///
/// ⚠️ **不用 `AudioServicesPlaySystemSound`**：那条路跟着静音键走，Chris 手机常年静音
/// （15:32 装好后一声都没听到）。改成用我们自己的音频会话（PlayAndRecord，不受静音键管）
/// 去放系统自带的那两段音效文件；找不到文件才退回系统音。
@MainActor
enum CCPTTSound {
    static func live() { play(["Tink.caf", "key_press_click.caf"], fallbackID: 1057) }
    static func sent() { play(["SentMessage.caf", "sms_sent.caf"], fallbackID: 1004, mac: "Pop") }

    #if os(iOS)
        private static var players: [String: AVAudioPlayer] = [:]
    #elseif os(macOS)
        private static var macSounds: [String: NSSound] = [:]
    #endif

    /// - Parameter mac: Mac 上放的系统提示音名（`/System/Library/Sounds/` 下那套，`NSSound(named:)` 找得到）。
    ///   Mac 没有 iOS 那两段 UISounds；nil ＝ Mac 上不响。2026-12-14 起「咻」在 Mac 上用 Pop
    ///   （原来 Mac 上按住说话、打字发送一声都没有）。
    private static func play(_ names: [String], fallbackID: UInt32, mac: String? = nil) {
        #if os(macOS)
            guard let mac else { return }
            if let s = macSounds[mac] ?? NSSound(named: NSSound.Name(mac)) {
                macSounds[mac] = s
                s.stop()            // 连点两下：从头再放，不叠音也不吞掉第二下
                s.play()
            }
        #elseif os(iOS)
            let dir = "/System/Library/Audio/UISounds/"
            for n in names {
                if let p = players[n] {
                    p.currentTime = 0
                    p.play()
                    return
                }
                let url = URL(fileURLWithPath: dir + n)
                guard FileManager.default.fileExists(atPath: url.path),
                      let p = try? AVAudioPlayer(contentsOf: url) else { continue }
                p.prepareToPlay()
                players[n] = p
                p.play()
                return
            }
            AudioServicesPlaySystemSound(fallbackID)
        #endif
    }
}
