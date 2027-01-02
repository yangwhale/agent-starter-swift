// 按设备签发取票规则回归（CCDeviceAuthRules.swift）。
// 跑法：python3 tools/run-offline-tests.py CCDeviceAuthRulesTests
// deps: CCDeviceAuthRules.swift
// needs-mac: 用 CryptoKit（Linux 没有）
import CryptoKit
import Foundation

var pass = 0, fail = 0
func check<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    if got == want { pass += 1; print("✅ \(name)") }
    else { fail += 1; print("❌ \(name)\n     得到 \(got)\n     期望 \(want)") }
}

typealias R = CCDeviceAuthRules

let sampleSecret = String(repeating: "0123456789abcdef", count: 4)
let sampleDevice = "d_3fa9c2e1"
let sampleTS = 1_767_225_600

// 1. 设备 ID 校验
check("deviceID 最短 1 位", R.isValidDeviceID("a"), true)
check("deviceID 最长 64 位", R.isValidDeviceID(String(repeating: "A", count: 64)), true)
check("deviceID 合法字符", R.isValidDeviceID("Dev_01-abcXYZ"), true)
check("deviceID 空串拒绝", R.isValidDeviceID(""), false)
check("deviceID 65 位拒绝", R.isValidDeviceID(String(repeating: "a", count: 65)), false)
check("deviceID 含空格拒绝", R.isValidDeviceID("dev 1"), false)
check("deviceID 含点拒绝", R.isValidDeviceID("dev.1"), false)
check("deviceID 含斜杠拒绝", R.isValidDeviceID("dev/1"), false)
check("deviceID 含冒号拒绝", R.isValidDeviceID("dev:1"), false)
check("deviceID 含中文拒绝", R.isValidDeviceID("设备1"), false)

// 2. 密钥校验
check("secret 64 位小写 hex 合法", R.isValidDeviceSecret(sampleSecret), true)
check("secret 全 0 合法", R.isValidDeviceSecret(String(repeating: "0", count: 64)), true)
check("secret 63 位拒绝", R.isValidDeviceSecret(String(sampleSecret.dropLast())), false)
check("secret 65 位拒绝", R.isValidDeviceSecret(sampleSecret + "0"), false)
check("secret 含大写 hex 拒绝", R.isValidDeviceSecret(sampleSecret.uppercased()), false)
check("secret 含非 hex 拒绝", R.isValidDeviceSecret(String(sampleSecret.dropLast()) + "g"), false)
check("secret 含空白拒绝", R.isValidDeviceSecret(String(sampleSecret.dropLast()) + " "), false)

// 3. 配对链接解析与脱敏
let pairURL = "closecrab://pair?device=\(sampleDevice)&secret=\(sampleSecret)"
if case let .success(p) = R.parsePairURL(pairURL) {
    check("parsePairURL deviceID", p.deviceID, sampleDevice)
    check("parsePairURL secret", p.secret, sampleSecret)
    check("Pairing.description 不含 secret", p.description.contains(sampleSecret), false)
    check("Pairing.debugDescription 不含 secret", p.debugDescription.contains(sampleSecret), false)
} else {
    check("parsePairURL 标准链接", false, true)
}

if case let .success(p) = R.parsePairURL("  CLOSECRAB://PAIR/?secret=\(sampleSecret)&device=my-dev_2 \n") {
    check("parsePairURL 大小写与尾部斜杠", p.deviceID, "my-dev_2")
} else {
    check("parsePairURL 大小写与尾部斜杠", false, true)
}

check("isPairURL 匹配 closecrab://pair", R.isPairURL(URL(string: pairURL)!), true)
check("isPairURL 大小写不敏感", R.isPairURL(URL(string: "CLOSECRAB://PAIR?device=a")!), true)
check("isPairURL 非 pair host 返回 false", R.isPairURL(URL(string: "closecrab://open?x=1")!), false)
check("isPairURL 非 closecrab scheme 返回 false", R.isPairURL(URL(string: "https://pair?device=a")!), false)
check("parsePairURL 空串失败", R.parsePairURL("   "), .failure(.invalidURL))
check("parsePairURL 错 scheme", R.parsePairURL("https://pair?device=a&secret=\(sampleSecret)"), .failure(.unsupportedSchemeOrHost))
check("parsePairURL 错 host", R.parsePairURL("closecrab://open?device=a&secret=\(sampleSecret)"), .failure(.unsupportedSchemeOrHost))
check("parsePairURL 错 path", R.parsePairURL("closecrab://pair/extra?device=a&secret=\(sampleSecret)"), .failure(.unsupportedSchemeOrHost))
check("parsePairURL 缺 device", R.parsePairURL("closecrab://pair?secret=\(sampleSecret)"), .failure(.missingDevice))
check("parsePairURL 缺 secret", R.parsePairURL("closecrab://pair?device=a"), .failure(.missingSecret))
check("parsePairURL 非法 device", R.parsePairURL("closecrab://pair?device=bad.id&secret=\(sampleSecret)"), .failure(.invalidDeviceID))

let badSecret = String(repeating: "F", count: 64)
let badRes = R.parsePairURL("closecrab://pair?device=ok&secret=\(badSecret)")
check("parsePairURL 非法 secret", badRes, .failure(.invalidSecret))
if case let .failure(err) = badRes {
    check("错误文案不含 secret", err.localizedDescription.contains(badSecret), false)
}

// 4. 手动校验
check("validateManual trim 成功", R.validateManual(deviceID: " \(sampleDevice) ", secret: "\n\(sampleSecret)\t"),
      .success(.init(deviceID: sampleDevice, secret: sampleSecret)))
check("validateManual 非法 device", R.validateManual(deviceID: "", secret: sampleSecret), .failure(.invalidDeviceID))
check("validateManual 非法 secret", R.validateManual(deviceID: "ok", secret: "1234"), .failure(.invalidSecret))

// 5. HMAC-SHA256 签名（与 Python token_server.py 交叉验证）
let tokenDevHeaders = R.signHeaders(scope: "jarvis", timestamp: sampleTS, deviceID: sampleDevice, secret: sampleSecret)
check("signHeaders token+device X-CC-Device", tokenDevHeaders["X-CC-Device"], sampleDevice)
check("signHeaders token+device X-CC-Ts", tokenDevHeaders["X-CC-Ts"], "1767225600")
check("signHeaders token+device X-CC-Sig", tokenDevHeaders["X-CC-Sig"],
      "dbfe715176668f9920048d9b8788ad6d78ce84e0b6589b30b0cf2af2bf25cbe9")
check("signHeaders 不先 hex 解码",
      tokenDevHeaders["X-CC-Sig"] != "0f2fcd73154b8a234c95308be2f36b17ec7d61a609d97b7e6a36a9319acb318c", true)

let roomsDevHeaders = R.signHeaders(scope: "rooms", timestamp: sampleTS, deviceID: sampleDevice, secret: sampleSecret)
check("signHeaders rooms+device X-CC-Sig", roomsDevHeaders["X-CC-Sig"],
      "8865e0dd28bc4468594fac44b2d3da993b799684903588bea466e268849ab250")

let tokenLegacyHeaders = R.signHeaders(scope: "jarvis", timestamp: sampleTS, deviceID: nil, secret: sampleSecret)
check("signHeaders legacy 不发 X-CC-Device", tokenLegacyHeaders["X-CC-Device"], nil)
check("signHeaders token legacy X-CC-Sig", tokenLegacyHeaders["X-CC-Sig"],
      "e4ea93644463662291e69097555c9783921590d4f189d0ecda3e98d796159e1c")

let roomsLegacyHeaders = R.signHeaders(scope: "rooms", timestamp: sampleTS, deviceID: "", secret: sampleSecret)
check("signHeaders 空 deviceID 走 legacy", roomsLegacyHeaders["X-CC-Device"], nil)
check("signHeaders rooms legacy X-CC-Sig", roomsLegacyHeaders["X-CC-Sig"],
      "8ae05c019f692eb68919774b070e9a3a849376f30b12ada9b601a4c51a90c2e4")

check("signHeaders 空密钥返回空字典", R.signHeaders(scope: "jarvis", timestamp: sampleTS, deviceID: sampleDevice, secret: ""), [:])

// 6. 错误分类与 503 回退判据
let e401 = R.classifyHTTPError(statusCode: 401, body: "时间戳超出 ±300 秒，检查设备时钟", what: "token 服务", usedDeviceAuth: true)
check("401 kind", e401.kind, .clockSkew)
check("401 提示时钟", e401.message.contains("时钟"), true)
check("401 shouldRetry", e401.shouldRetry, true)

let e401Missing = R.classifyHTTPError(statusCode: 401, body: "缺少 X-CC-Ts / X-CC-Sig", what: "token 服务", usedDeviceAuth: true)
check("401 缺头也提示时钟", e401Missing.message.contains("时钟"), true)

let e403Sig = R.classifyHTTPError(statusCode: 403, body: "签名不匹配", what: "token 服务", usedDeviceAuth: true)
check("403 签名不匹配 kind", e403Sig.kind, .signatureMismatch)
check("403 签名不匹配提示重新配对", e403Sig.message.contains("请重新配对"), true)
check("403 签名不匹配不重试", e403Sig.shouldRetry, false)
check("403 签名不匹配 requiresRepairing", e403Sig.requiresRepairing, true)

let e403Disabled = R.classifyHTTPError(statusCode: 403, body: "设备已停用：d_1，请重新配对", what: "token 服务", usedDeviceAuth: true)
check("403 停用 kind", e403Disabled.kind, .deviceDisabledOrUnknown)
check("403 停用不重试", e403Disabled.shouldRetry, false)
check("403 停用 requiresRepairing", e403Disabled.requiresRepairing, true)

let e403Unknown = R.classifyHTTPError(statusCode: 403, body: "设备未登记：d_1，请重新配对", what: "房间列表", usedDeviceAuth: true)
check("403 未登记 kind", e403Unknown.kind, .deviceDisabledOrUnknown)
check("403 未登记不重试", e403Unknown.shouldRetry, false)

let e403Room = R.classifyHTTPError(statusCode: 403, body: "该设备无权进入房间：secret", what: "token 服务", usedDeviceAuth: true)
check("403 无权进房 kind", e403Room.kind, .roomForbidden)
check("403 无权进房不重试", e403Room.shouldRetry, false)
check("403 无权进房无需重新配对", e403Room.requiresRepairing, false)

let e403Legacy = R.classifyHTTPError(statusCode: 403, body: "旧的共享密钥取票已停用：请在 App 里配对设备", what: "token 服务", usedDeviceAuth: false)
check("403 旧路径停用 kind", e403Legacy.kind, .legacyDisabled)
check("403 旧路径停用不重试", e403Legacy.shouldRetry, false)
check("403 旧路径停用 requiresRepairing", e403Legacy.requiresRepairing, true)

let e400 = R.classifyHTTPError(statusCode: 400, body: "X-CC-Device 格式不对", what: "token 服务", usedDeviceAuth: true)
check("400 非法设备头 kind", e400.kind, .invalidDeviceHeader)
check("400 非法设备头不重试", e400.shouldRetry, false)

check("503 设备表未配置回退旧签法", R.shouldFallbackToLegacy(statusCode: 503, body: "设备表未配置，按设备取票暂不可用"), true)
check("503 缺共享密钥不回退", R.shouldFallbackToLegacy(statusCode: 503, body: "CC_NATIVE_SECRET 未配置"), false)
check("403 不回退", R.shouldFallbackToLegacy(statusCode: 403, body: "设备表未配置"), false)

let e503 = R.classifyHTTPError(statusCode: 503, body: "设备表未配置，按设备取票暂不可用", what: "token 服务", usedDeviceAuth: true)
check("503 kind", e503.kind, .deviceTableUnavailable)

let e500 = R.classifyHTTPError(statusCode: 500, body: "internal", what: "token 服务", usedDeviceAuth: true)
check("500 kind", e500.kind, .other)
check("500 shouldRetry", e500.shouldRetry, true)

print("CCDeviceAuthRulesTests: \(pass) passed, \(fail) failed")
exit(fail == 0 ? 0 : 1)
