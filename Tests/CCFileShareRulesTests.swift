// 跑法：python3 tools/run-offline-tests.py CCFileShareRulesTests
// deps: CCFileShareRules.swift CCAttachRules.swift CCChatHistory.swift CCChatText.swift CCChatSyncRules.swift CCReactionRules.swift CCLinkSafetyRules.swift CCSidebarRules.swift
// needs-mac: 用 CryptoKit、UniformTypeIdentifiers（Linux 没有）
import Foundation

// 离线单测：CCFileShareRules（PDF / 图片 / docx 原文件名与扩展名保真、零拷贝直返、staging 物化与清理）

nonisolated(unsafe) var passed = 0
nonisolated(unsafe) var failed = 0

func check(_ cond: Bool, _ msg: String, file: String = #fileID, line: Int = #line) {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("FAIL [\(file):\(line)] \(msg)")
    }
}

func checkEq<T: Equatable>(_ a: T, _ b: T, _ msg: String, file: String = #fileID, line: Int = #line) {
    if a == b {
        passed += 1
    } else {
        failed += 1
        print("FAIL [\(file):\(line)] \(msg): got=\(a) expected=\(b)")
    }
}

let fm = FileManager.default
let tmpRoot = fm.temporaryDirectory.appendingPathComponent("cc-file-share-tests-\(UUID().uuidString)", isDirectory: true)
let staging = tmpRoot.appendingPathComponent("staging", isDirectory: true)
try! fm.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tmpRoot) }

// 1. PDF：缓存文件名是随机 UUID / att id，分享必须还原为原中文文件名 + .pdf
do {
    let cachedPDF = tmpRoot.appendingPathComponent("a8f92c1e-77b1-41e0")
    let payload = Data("%PDF-1.4\n%test pdf content\n".utf8)
    try! payload.write(to: cachedPDF)

    let shared = CCFileShareRules.materializeShareURL(
        sourceURL: cachedPDF,
        originalName: "2026年Q4财务分析报告.pdf",
        mime: "application/pdf",
        stagingRoot: staging
    )
    checkEq(shared.lastPathComponent, "2026年Q4财务分析报告.pdf", "PDF 应保留原中文文件名与 .pdf 扩展名")
    check(fm.fileExists(atPath: shared.path), "PDF 分享文件必须存在")
    checkEq((try? Data(contentsOf: shared)), payload, "PDF 分享文件内容应与原文件一致")
}

// 2. PDF：原文件名缺少扩展名，按 MIME 补全 .pdf
do {
    let cachedPDF = tmpRoot.appendingPathComponent("blob_12345")
    try! Data("%PDF-1.4\n".utf8).write(to: cachedPDF)

    let shared = CCFileShareRules.materializeShareURL(
        sourceURL: cachedPDF,
        originalName: "产品设计评审稿",
        mime: "application/pdf",
        stagingRoot: staging
    )
    checkEq(shared.lastPathComponent, "产品设计评审稿.pdf", "无扩展名 PDF 应按 MIME 补 .pdf")
}

// 3. 图片：JPG / PNG / HEIC 原文件名保真 + 同名零拷贝直返
do {
    let exactPNG = tmpRoot.appendingPathComponent("架构图_v2.png")
    try! Data([0x89, 0x50, 0x4E, 0x47]).write(to: exactPNG)

    let direct = CCFileShareRules.materializeShareURL(
        sourceURL: exactPNG,
        originalName: "架构图_v2.png",
        mime: "image/png",
        stagingRoot: staging
    )
    checkEq(direct.standardizedFileURL, exactPNG.standardizedFileURL, "本地已是原文件名时应零拷贝直接返回")

    let uuidJPG = tmpRoot.appendingPathComponent("tmp_9f8e7d6c")
    try! Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: uuidJPG)
    let sharedJPG = CCFileShareRules.materializeShareURL(
        sourceURL: uuidJPG,
        originalName: "白板草图",
        mime: "image/jpeg",
        stagingRoot: staging
    )
    checkEq(sharedJPG.lastPathComponent, "白板草图.jpg", "图片按 MIME 补 .jpg 扩展名")
    check(fm.fileExists(atPath: sharedJPG.path), "JPG 分享文件存在")
}

// 4. Word docx：缓存文件名为乱码 id，分享必须还原为原文件名 + .docx（含原名缺后缀按 MIME 补全）
do {
    let cachedDocx = tmpRoot.appendingPathComponent("att_019b4c2d")
    let payload = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00]) // PK zip header for docx
    try! payload.write(to: cachedDocx)

    let sharedDocx = CCFileShareRules.materializeShareURL(
        sourceURL: cachedDocx,
        originalName: "合作协议终版.docx",
        mime: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        stagingRoot: staging
    )
    checkEq(sharedDocx.lastPathComponent, "合作协议终版.docx", "docx 应保留原文件名与 .docx 扩展名")
    checkEq((try? Data(contentsOf: sharedDocx)), payload, "docx 内容一致")

    let sharedDocxNoExt = CCFileShareRules.materializeShareURL(
        sourceURL: cachedDocx,
        originalName: "需求规格说明书",
        mime: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        stagingRoot: staging
    )
    checkEq(sharedDocxNoExt.lastPathComponent, "需求规格说明书.docx", "无扩展名 docx 应按 MIME 补 .docx")
}

// 5. 路径注入 / 非法字符清理仍保留扩展名
do {
    let url = URL(fileURLWithPath: "/tmp/abc123.pdf")
    let name = CCFileShareRules.resolvedFileName(originalName: "../机密:汇报/2026.pdf", sourceURL: url, mime: "application/pdf")
    check(!name.contains("/") && !name.contains(":"), "不能含路径分隔符与冒号")
    check(name.hasSuffix(".pdf"), "清理后仍保留 .pdf 扩展名")
}

// 6. 原文件名为空时回退 sourceURL.lastPathComponent
do {
    let url = URL(fileURLWithPath: "/tmp/fallback_report.docx")
    let name = CCFileShareRules.resolvedFileName(originalName: "   ", sourceURL: url, mime: "")
    checkEq(name, "fallback_report.docx", "空 originalName 应回退到本地文件名")
}

// 7. 同一文件重复准备分享应复用同一个稳定目录（不产生多份垃圾目录）
do {
    let src = tmpRoot.appendingPathComponent("raw_repeat_test")
    try! Data("hello".utf8).write(to: src)
    let u1 = CCFileShareRules.materializeShareURL(sourceURL: src, originalName: "repeat.pdf", mime: "application/pdf", stagingRoot: staging)
    let u2 = CCFileShareRules.materializeShareURL(sourceURL: src, originalName: "repeat.pdf", mime: "application/pdf", stagingRoot: staging)
    checkEq(u1.standardizedFileURL, u2.standardizedFileURL, "同一文件二次分享复用同一 staging URL")
}

// 8. 路由检查：PDF / 图片 / docx 在 iPhone 和 Mac 各自命中的预览通道
do {
    checkEq(CCSidebarRules.fileClass(name: "report.pdf", mime: "application/pdf", isImage: false, viewerKind: false), .pdf, "PDF 识别为 .pdf")
    checkEq(CCSidebarRules.fileClass(name: "photo.jpg", mime: "image/jpeg", isImage: true, viewerKind: false), .image, "图片识别为 .image")
    checkEq(CCSidebarRules.fileClass(name: "spec.docx", mime: "application/vnd.openxmlformats-officedocument.wordprocessingml.document", isImage: false, viewerKind: false), .other, "docx 识别为 .other")
    checkEq(CCSidebarRules.routeFile(.pdf, device: .phone), .phonePage, "iPhone PDF 走 CCPhoneFilePage（导航栏右上角带分享）")
    checkEq(CCSidebarRules.routeFile(.image, device: .phone), .imageFullScreen, "iPhone 图片走 CCAttachViewer（右上角带直接分享）")
    checkEq(CCSidebarRules.routeFile(.other, device: .phone), .quickLookModal, "iPhone docx 走 CCQuickLookModalSheet（QLPreviewController + 右上角分享）")
    checkEq(CCSidebarRules.routeFile(.pdf, device: .mac), .sidebarTab, "Mac PDF 走 sidebar tab（顶部栏带分享）")
    checkEq(CCSidebarRules.routeFile(.image, device: .mac), .sidebarTab, "Mac 图片走 sidebar tab（顶部栏带分享）")
    checkEq(CCSidebarRules.routeFile(.other, device: .mac), .sidebarTab, "Mac docx 走 sidebar tab（顶部栏带分享）")
}

print("CCFileShareRulesTests: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
