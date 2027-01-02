import Foundation

/// 服务端 `cc.commands` 返回的单条斜杠命令（契约 1.1 `types.command`）。
/// 未知字段由 `JSONDecoder` 自动忽略。
nonisolated struct CCSlashCommand: Decodable, Equatable, Hashable, Identifiable, Sendable {
    let name: String
    let desc: String
    let args: String
    let aliases: [String]
    let available: Bool
    let reason: String?

    var id: String { name }
}

/// 前缀过滤后的一条命中项；保留服务端原顺序，不重排。
nonisolated struct CCSlashMatch: Equatable, Identifiable, Sendable {
    let command: CCSlashCommand
    /// 仅当主名未命中、靠别名命中时非 nil，用于界面小字提示「别名 /xxx」。
    let matchedAlias: String?

    var id: String { command.name }
}

/// App 输入框斜杠命令补全的纯逻辑规则（只依赖 Foundation，离线可测）。
/// 完整说明见 CloseCrab `docs/app-slash-commands.md`。
nonisolated enum CCSlashCommandRules {
    static let fallbackUnavailableReason = "该命令当前不可用"

    private struct Response: Decodable {
        let ok: Bool
        let commands: [CCSlashCommand]?
    }

    struct CompletionResult: Equatable, Sendable {
        let text: String
        let cursorUTF16: Int
    }

    /// `cc.caps` 属性原文里是否包含 `"commands"`（缺省 / 非法 JSON / 非数组 / 大小写不符均为 false）。
    static func supportsCommands(capsRaw: String?) -> Bool {
        guard let raw = capsRaw, let data = raw.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [Any]
        else { return false }
        return arr.contains { ($0 as? String) == CCContract.Cap.commands }
    }

    /// 解析 `cc.commands` RPC 回包；`ok != true`、缺 `commands` 或 JSON 无效返回 nil。
    static func parse(_ data: Data) -> [CCSlashCommand]? {
        guard let resp = try? JSONDecoder().decode(Response.self, from: data),
              resp.ok,
              let cmds = resp.commands
        else { return nil }
        return cmds
    }

    /// 若输入以 `/` 开头且光标前不含空白或换行，返回 `/` 到光标的小写前缀；否则返回 nil。
    static func activePrefix(text: String, cursorUTF16: Int? = nil) -> String? {
        guard text.hasPrefix("/") else { return nil }
        let utf16 = text.utf16
        let slice: Substring
        if let rawCursor = cursorUTF16 {
            let clamped = max(0, min(rawCursor, utf16.count))
            guard clamped >= 1 else { return nil }
            let endUTF16 = utf16.index(utf16.startIndex, offsetBy: clamped)
            let end = endUTF16.samePosition(in: text) ?? text.endIndex
            slice = text[..<end]
        } else {
            slice = text[...]
        }
        guard !slice.isEmpty,
              !slice.contains(where: { $0.isWhitespace || $0.isNewline })
        else { return nil }
        return slice.lowercased()
    }

    /// 按小写前缀过滤命令，严格保持服务端数组顺序。
    static func filter(_ commands: [CCSlashCommand], prefix: String) -> [CCSlashMatch] {
        let p = prefix.lowercased()
        guard p.hasPrefix("/") else { return [] }
        return commands.compactMap { cmd in
            if cmd.name.lowercased().hasPrefix(p) {
                return CCSlashMatch(command: cmd, matchedAlias: nil)
            }
            if let alias = cmd.aliases.first(where: { $0.lowercased().hasPrefix(p) }) {
                return CCSlashMatch(command: cmd, matchedAlias: alias)
            }
            return nil
        }
    }

    /// 将 `/` 到光标的前缀替换为主名 `name` 并补一个空格（若光标后已有前导空格则不重复），返回新文本与光标位置。
    static func applyCompletion(text: String, cursorUTF16: Int? = nil, command: CCSlashCommand) -> CompletionResult {
        let utf16 = text.utf16
        let clamped = max(0, min(cursorUTF16 ?? utf16.count, utf16.count))
        let splitUTF16 = utf16.index(utf16.startIndex, offsetBy: clamped)
        let split = splitUTF16.samePosition(in: text) ?? text.endIndex
        let tail = text[split...]
        let inserted = command.name + " "
        let newText: String
        if tail.first == " " {
            newText = command.name + String(tail)
        } else {
            newText = inserted + String(tail)
        }
        return CompletionResult(text: newText, cursorUTF16: inserted.utf16.count)
    }

    /// 方向键移动选中行（循环滚动）。
    static func moveSelection(current: Int, delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((current + delta) % count + count) % count
    }

    /// 列表第二行文案：不可用时优先显示 `reason`，可用时显示 `desc`。
    static func subtitle(for command: CCSlashCommand) -> String {
        if !command.available, let reason = command.reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return reason
        }
        return command.desc
    }

    /// 点击不可用命令时的轻提示文案。
    static func unavailableMessage(for command: CCSlashCommand) -> String {
        if let reason = command.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            return reason
        }
        return fallbackUnavailableReason
    }
}
