// A2UI 外链图片点击放大与缓存文件名规则离线单测（CCA2UIRemoteImageRules.swift）。
// 跑法：python3 tools/run-offline-tests.py CCA2UIRemoteImageRulesTests
// deps: CCA2UIRemoteImageRules.swift
import Foundation

var passed = 0
var failed = 0

func check(_ name: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("❌ \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }
}

func checkEq<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    check(name, got == want, "得到 \(got)，期望 \(want)")
}

typealias R = CCA2UIRemoteImageRules

// MARK: - variant 可点击判定

check("nil variant 允许", R.isZoomableVariant(nil))
check("空串 variant 允许", R.isZoomableVariant(""))
check("空白 variant 允许", R.isZoomableVariant("   "))
check("mediumFeature 允许", R.isZoomableVariant("mediumFeature"))
check("smallFeature 允许", R.isZoomableVariant("smallFeature"))
check("header 允许", R.isZoomableVariant("header"))
check("自定义 feature 允许", R.isZoomableVariant("feature"))
check("icon 排除", !R.isZoomableVariant("icon"))
check("avatar 排除", !R.isZoomableVariant("avatar"))
check("largeFeature 排除", !R.isZoomableVariant("largeFeature"))
check("带空格的 icon 排除", !R.isZoomableVariant(" icon "))
check("带换行的 largeFeature 排除", !R.isZoomableVariant("largeFeature\n"))

// MARK: - URL + variant 判定

check("合法 https 允许", R.zoomableRemoteURL("https://upload.wikimedia.org/wikipedia/commons/a/a9/Example.jpg", variant: "mediumFeature") != nil)
check("合法 http 允许", R.zoomableRemoteURL("http://example.com/pic.png?w=800#top", variant: nil) != nil)
check("大写 HTTPS 允许", R.zoomableRemoteURL("HTTPS://example.com/a.webp", variant: "header") != nil)
check("前后空白 trim 后允许", R.zoomableRemoteURL("  https://example.com/a.png\n", variant: "mediumFeature")?.absoluteString == "https://example.com/a.png")
check("带端口与百分比编码允许", R.zoomableRemoteURL("https://example.com:8443/path/%E5%9B%BE.png", variant: nil) != nil)

check("nil URL 拒绝", R.zoomableRemoteURL(nil, variant: "mediumFeature") == nil)
check("空 URL 拒绝", R.zoomableRemoteURL("", variant: "mediumFeature") == nil)
check("空白 URL 拒绝", R.zoomableRemoteURL("   ", variant: "mediumFeature") == nil)
check("cc-file 拒绝", R.zoomableRemoteURL("cc-file://att-123", variant: "mediumFeature") == nil)
check("data URL 拒绝", R.zoomableRemoteURL("data:image/png;base64,iVBOR", variant: "mediumFeature") == nil)
check("file URL 拒绝", R.zoomableRemoteURL("file:///tmp/a.png", variant: "mediumFeature") == nil)
check("javascript URL 拒绝", R.zoomableRemoteURL("javascript:alert(1)", variant: "mediumFeature") == nil)
check("相对路径拒绝", R.zoomableRemoteURL("/images/a.png", variant: "mediumFeature") == nil)
check("协议相对路径拒绝", R.zoomableRemoteURL("//example.com/a.png", variant: "mediumFeature") == nil)
check("缺少双斜杠拒绝", R.zoomableRemoteURL("https:example.com/a.png", variant: "mediumFeature") == nil)
check("缺 host 拒绝", R.zoomableRemoteURL("https:///a.png", variant: "mediumFeature") == nil)
check("内嵌 tab 拒绝", R.zoomableRemoteURL("ht\ttps://example.com/a.png", variant: "mediumFeature") == nil)
check("内嵌换行拒绝", R.zoomableRemoteURL("https://example.com/a\n.png", variant: "mediumFeature") == nil)
check("内嵌控制字符拒绝", R.zoomableRemoteURL("https://example.com/\u{0000}a.png", variant: "mediumFeature") == nil)
check("合法 URL 但 variant=icon 拒绝", R.zoomableRemoteURL("https://example.com/a.png", variant: "icon") == nil)
check("合法 URL 但 variant=avatar 拒绝", R.zoomableRemoteURL("https://example.com/a.png", variant: "avatar") == nil)
check("合法 URL 但 variant=largeFeature 拒绝", R.zoomableRemoteURL("https://example.com/a.png", variant: "largeFeature") == nil)

// MARK: - 扩展名推导

func u(_ s: String) -> URL { URL(string: s)! }

checkEq("png 扩展名", R.fileExtension(url: u("https://example.com/a.png")), "png")
checkEq("大写 JPG 小写化", R.fileExtension(url: u("https://example.com/PHOTO.JPG")), "jpg")
checkEq("jpeg 保留", R.fileExtension(url: u("https://example.com/a.jpeg")), "jpeg")
checkEq("webp 带 query", R.fileExtension(url: u("https://example.com/a.webp?w=1200")), "webp")
checkEq("gif 扩展名", R.fileExtension(url: u("https://example.com/a.gif")), "gif")
checkEq("heic 扩展名", R.fileExtension(url: u("https://example.com/a.heic")), "heic")
checkEq("avif 扩展名", R.fileExtension(url: u("https://example.com/a.avif")), "avif")
checkEq("svg 扩展名", R.fileExtension(url: u("https://example.com/a.svg")), "svg")
checkEq("URL 已知后缀优先于 Content-Type", R.fileExtension(url: u("https://example.com/a.png"), contentType: "image/jpeg"), "png")
checkEq("无后缀按 image/jpeg 推 jpg", R.fileExtension(url: u("https://example.com/image?id=1"), contentType: "image/jpeg"), "jpg")
checkEq("Content-Type 带 charset 参数", R.fileExtension(url: u("https://example.com/image?id=1"), contentType: "IMAGE/WEBP; charset=utf-8"), "webp")
checkEq("Content-Type svg+xml", R.fileExtension(url: u("https://example.com/icon?id=1"), contentType: "image/svg+xml"), "svg")
checkEq("非图片后缀回退 Content-Type", R.fileExtension(url: u("https://example.com/img.php?id=1"), contentType: "image/png"), "png")
checkEq("非图片 Content-Type 回退 img", R.fileExtension(url: u("https://example.com/img?id=1"), contentType: "text/html"), "img")
checkEq("无后缀无 Content-Type 回退 img", R.fileExtension(url: u("https://example.com/img?id=1")), "img")

// MARK: - 缓存文件名与展示名

checkEq("标准 sha256 + png", R.cacheFileName(digestHex: "deadbeef0123", url: u("https://example.com/a.png")), "deadbeef0123.png")
checkEq("大写 hex 小写化", R.cacheFileName(digestHex: "DEADBEEF", url: u("https://example.com/a.JPG")), "deadbeef.jpg")
checkEq("过滤非 hex 字符防穿越", R.cacheFileName(digestHex: "../../ab12!z", url: u("https://example.com/a.webp")), "ab12.webp")
checkEq("全非法 digest 回退 unknown", R.cacheFileName(digestHex: "../../..", url: u("https://example.com/a.png")), "unknown.png")
checkEq("无后缀带 Content-Type", R.cacheFileName(digestHex: "cafe", url: u("https://example.com/get"), contentType: "image/gif"), "cafe.gif")

checkEq("普通展示名", R.displayName(url: u("https://example.com/diagram.png"), fallbackExtension: "png"), "diagram.png")
checkEq("无后缀补扩展名", R.displayName(url: u("https://example.com/image"), fallbackExtension: "webp"), "image.webp")
checkEq("根路径回退 image.<ext>", R.displayName(url: u("https://example.com/"), fallbackExtension: "jpg"), "image.jpg")
checkEq("空 fallback 扩展名回退 img", R.displayName(url: u("https://example.com/"), fallbackExtension: ""), "image.img")
checkEq("中文百分比编码解码", R.displayName(url: u("https://example.com/%E6%9E%B6%E6%9E%84.png"), fallbackExtension: "png"), "架构.png")

print("CCA2UIRemoteImageRulesTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
