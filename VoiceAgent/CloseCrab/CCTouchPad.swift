#if os(iOS)
import SwiftUI
import UIKit

/// 说话条的触摸层：**手指一接触就回调**（UIKit `touchesBegan`），不经过 SwiftUI 手势识别。
///
/// ## 为什么（2026-12-07 Chris：耳机控制开着时按下到变绿还有约半秒）
///
/// tommy 的分步日志里「按下 → 变绿」只有 26–50 ms，所以那半秒在「手指真正接触」到
/// SwiftUI `DragGesture.onChanged` 第一次被调之间 —— 手势识别器要跟页面上别的手势
/// （左右滑切 bot 的分页、系统边缘手势）商量完才把触摸交出来。UIKit 的 `touchesBegan`
/// 在触摸落下的那一帧就来，没有这段商量。
///
/// 顺带量一下系统到我们这儿的延迟：`UITouch.timestamp`（触摸发生的系统时刻，跟
/// `systemUptime` 同一个时钟）到 `touchesBegan` 被调的差，打进 `CCPTTTrace` 的「按下」那行。
struct CCTouchPad: UIViewRepresentable {
    /// 手指落下。参数是「触摸发生 → 回调」的毫秒数。
    var began: (Int) -> Void
    /// 手指相对落点的竖直位移（往上为负，跟 SwiftUI `translation.height` 同号）。
    var moved: (Double) -> Void
    /// 手指抬起或被系统收走。
    var ended: () -> Void

    func makeUIView(context: Context) -> PadView {
        let v = PadView()
        v.backgroundColor = .clear
        v.isMultipleTouchEnabled = false
        v.isExclusiveTouch = true
        return v
    }

    func updateUIView(_ v: PadView, context: Context) {
        v.began = began
        v.moved = moved
        v.ended = ended
    }

    final class PadView: UIView {
        var began: ((Int) -> Void)?
        var moved: ((Double) -> Void)?
        var ended: (() -> Void)?
        private var start: CGPoint?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard start == nil, let t = touches.first else { return }
            start = t.location(in: self)
            let lag = Int((ProcessInfo.processInfo.systemUptime - t.timestamp) * 1000)
            began?(lag)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let s = start, let t = touches.first else { return }
            moved?(Double(t.location(in: self).y - s.y))
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish() }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish() }

        private func finish() {
            guard start != nil else { return }
            start = nil
            ended?()
        }
    }
}
#endif
