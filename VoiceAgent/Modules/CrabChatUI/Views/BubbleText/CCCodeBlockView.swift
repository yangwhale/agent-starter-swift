import SwiftUI
#if os(macOS)
    import AppKit
#elseif os(iOS)
    import UIKit
#endif

/// 气泡里的一个代码块：浅灰底圆角框，头一行左边语言标记（没写就空着）、右边「复制」；下面等宽原文，长行自动折行（不横向拖动）。
/// 框撑满气泡宽（有代码块的气泡按最大宽画，跟飞书一样）。代码文字本身也是 `CCBubbleTextCore`（等宽样式 `codeStyle`），
/// 所以 Mac 上能拖选、右键，iOS 长按落到它时整段选中拷的是代码原文。
struct CCCodeBlockView: View {
    let code: CCMarkdownBlocks.Code
    /// 所在气泡的正文样式（字色跟它；字号 / 行距用它的 `codeStyle`）。
    let style: CCBubbleTextStyle
    let quote: (() -> Void)?
    var react: ((String) -> Void)? = nil
    var reacted: [String] = []
    var claimsBox: Bool = false

    @State private var copied = false

    /// 底色：浅色在白 / 浅灰气泡上压一层 5% 黑，深色在深灰气泡上提一层 7% 白 —— 叠加色，两种气泡底上都看得出框又不抢字。
    static let fill = Color.ccAdaptive(light: Color.black.opacity(0.05), dark: Color.white.opacity(0.07))
    /// 描边：发丝线，深浅色各一档。
    static let stroke = Color.ccAdaptive(light: Color.black.opacity(0.08), dark: Color.white.opacity(0.10))
    static let corner: CGFloat = 8

    var body: some View {
        let cs = style.codeStyle
        let small = max(10, cs.size - 2)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(verbatim: code.lang ?? "")
                    .font(.system(size: small, design: .monospaced))
                    .foregroundStyle(style.color.opacity(0.5))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button(action: copy) {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        Text(verbatim: copied ? "已复制" : "复制")
                    }
                    .font(.system(size: small))
                    .foregroundStyle(style.color.opacity(copied ? 0.75 : 0.55))
                    .padding(.horizontal, 4)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -4)   // 按钮自带 4pt 内边距（热区），图标本身跟代码右边对齐
                .disabled(code.code.isEmpty)
                .accessibilityLabel(Text(verbatim: copied ? "已复制代码" : "复制代码"))
            }
            if !code.code.isEmpty {
                CCBubbleTextCore(text: code.code, style: cs, copyAll: code.code, quote: quote, react: react,
                                 reacted: reacted, claimsBox: claimsBox)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, code.code.isEmpty ? 2 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Self.corner, style: .continuous).fill(Self.fill))
        .overlay(RoundedRectangle(cornerRadius: Self.corner, style: .continuous).strokeBorder(Self.stroke, lineWidth: 0.5))
    }

    private func copy() {
        CCStepsLook.copy(code.code)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
