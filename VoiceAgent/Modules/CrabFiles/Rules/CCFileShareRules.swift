import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// 文件分享时的纯规则（离线可测，零 UIKit/AppKit/SwiftUI 依赖）：
/// - 保证分享出去的文件**带原文件名和正确扩展名**，绝不变成临时 UUID 或缓存乱码名；
/// - 同一源文件命中同名时直接零拷贝复用；需要改名时落到确定的 staging 子目录（优先 hardlink，失败再 copy）。
nonisolated enum CCFileShareRules {
    /// 常见 MIME → 扩展名映射（兜底用，避免某些扩展或非标准 MIME 在 `UTType(mimeType:)` 查不到）。
    private static let mimeToExt: [String: String] = [
        "application/pdf": "pdf",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
        "application/msword": "doc",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx",
        "application/vnd.ms-excel": "xls",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx",
        "application/vnd.ms-powerpoint": "ppt",
        "image/jpeg": "jpg",
        "image/jpg": "jpg",
        "image/png": "png",
        "image/heic": "heic",
        "image/heif": "heif",
        "image/gif": "gif",
        "image/webp": "webp",
        "text/markdown": "md",
        "text/plain": "txt",
        "text/html": "html",
        "application/json": "json",
        "text/csv": "csv",
        "text/tab-separated-values": "tsv",
        "application/zip": "zip",
        "audio/mpeg": "mp3",
        "audio/mp4": "m4a",
        "video/mp4": "mp4",
        "video/quicktime": "mov",
    ]

    /// 计算分享时应该使用的规范文件名（保留中文/空格/原扩展名，去掉危险路径字符）。
    ///
    /// 规则：
    /// 1. 优先用卡片/附件元数据里的 `originalName`（经 `CCAttachRules.safeFileName` 净化）；
    ///    若为空或净化后只剩占位 `"file"`，退回 `sourceURL.lastPathComponent`；
    /// 2. 若结果没有扩展名，依次从 `sourceURL.pathExtension`、`mime` 推回正确扩展名。
    static func resolvedFileName(originalName: String, sourceURL: URL, mime: String = "") -> String {
        let trimmed = originalName.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate = trimmed.isEmpty ? "" : CCAttachRules.safeFileName(trimmed)
        let sourceName = sourceURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.isEmpty || (trimmed.isEmpty && candidate == "file") {
            candidate = sourceName.isEmpty ? "file" : CCAttachRules.safeFileName(sourceName)
        }

        let currentExt = (candidate as NSString).pathExtension
        if currentExt.isEmpty {
            let inferred = inferredExtension(sourceURL: sourceURL, mime: mime)
            if !inferred.isEmpty {
                candidate = CCAttachRules.safeFileName("\(candidate).\(inferred)")
            }
        }
        return candidate
    }

    /// 推回缺失的扩展名（先看本地缓存文件本身扩展名，再看 MIME）。
    static func inferredExtension(sourceURL: URL, mime: String) -> String {
        let fromURL = sourceURL.pathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if !fromURL.isEmpty { return fromURL }

        let cleanMime = mime
            .lowercased()
            .split(separator: ";")
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard !cleanMime.isEmpty else { return "" }
        if let mapped = mimeToExt[cleanMime] { return mapped }
        if let ut = UTType(mimeType: cleanMime), let ext = ut.preferredFilenameExtension, !ext.isEmpty {
            return ext.lowercased()
        }
        return ""
    }

    /// 准备一个 `lastPathComponent == 原文件名+扩展名` 的本地文件 URL。
    /// - 若 `sourceURL` 本身已经是这个文件名，直接原样返回（零拷贝）。
    /// - 否则在 `stagingRoot/<稳定哈希>/<目标文件名>` 建硬链接（跨卷时退回复制），确保系统分享面板（微信/飞书/存到文件/AirDrop）拿到完整原文件名。
    static func materializeShareURL(
        sourceURL: URL,
        originalName: String,
        mime: String = "",
        stagingRoot: URL
    ) -> URL {
        let targetName = resolvedFileName(originalName: originalName, sourceURL: sourceURL, mime: mime)
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else { return sourceURL }

        if sourceURL.lastPathComponent == targetName {
            return sourceURL
        }

        let attrs = try? fm.attributesOfItem(atPath: sourceURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = Int64(((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000)
        let digest = SHA256.hash(data: Data("\(sourceURL.standardizedFileURL.path)|\(size)|\(mtime)|\(targetName)".utf8))
        let dirKey = digest.prefix(8).map { String(format: "%02x", $0) }.joined()

        let dir = stagingRoot.appendingPathComponent(dirKey, isDirectory: true)
        let dest = dir.appendingPathComponent(targetName)
        if fm.fileExists(atPath: dest.path) {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.path)
            return dest
        }

        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            do {
                try fm.linkItem(at: sourceURL, to: dest)
            } catch {
                try fm.copyItem(at: sourceURL, to: dest)
            }
            pruneStaging(root: stagingRoot, keepLatest: 40)
            return dest
        } catch {
            return sourceURL
        }
    }

    /// 清理最旧的 staging 目录，防止缓存无限增长。
    static func pruneStaging(root: URL, keepLatest: Int) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), entries.count > keepLatest else { return }

        let sorted = entries.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for old in sorted.dropFirst(keepLatest) {
            try? fm.removeItem(at: old)
        }
    }
}
