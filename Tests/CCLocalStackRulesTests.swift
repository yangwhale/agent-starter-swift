// 本机发现与密钥解析规则回归（CCLocalStackRules.swift）。
// 跑法：python3 tools/run-offline-tests.py CCLocalStackRulesTests
// deps: CCLocalStackRules.swift
import Foundation

var pass = 0, fail = 0
func check<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    if got == want { pass += 1; print("✅ \(name)") }
    else { fail += 1; print("❌ \(name)\n     得到 \(got)\n     期望 \(want)") }
}

typealias R = CCLocalStackRules

// 1. parseInfo 正常与边界
let sampleJSON = Data("""
{
  "local": true,
  "version": 1,
  "name": "小助",
  "room": "小助",
  "display_name": "小助（本机）",
  "avatar": "🦀",
  "registered": true,
  "online": true,
  "ready": false,
  "wsUrl": "ws://127.0.0.1:7880",
  "tokenBaseUrl": "http://127.0.0.1:17880",
  "secretFile": "~/.closecrab-local/小助/native_secret",
  "at": 1798790357665
}
""".utf8)
let info = R.parseInfo(sampleJSON)
check("parseInfo 中文名成功", info != nil, true)
check("parseInfo displayName", info?.displayName, "小助（本机）")
check("parseInfo room", info?.room, "小助")
check("parseInfo avatar", info?.avatar, "🦀")
check("parseInfo online", info?.online, true)
check("parseInfo ready", info?.ready, false)

let noDisplay = Data("""
{"local":true,"name":"maclocal","room":"maclocal","wsUrl":"ws://localhost:7880","tokenBaseUrl":"http://localhost:17880","secretFile":"~/.closecrab-local/maclocal/native_secret"}
""".utf8)
check("parseInfo 缺 display_name 回落 name", R.parseInfo(noDisplay)?.displayName, "maclocal")
check("parseInfo IPv6 loopback", R.isLoopbackURL("http://[::1]:17880"), true)

let notLocal = Data("""
{"local":false,"name":"x","room":"x","wsUrl":"ws://127.0.0.1:7880","tokenBaseUrl":"http://127.0.0.1:17880"}
""".utf8)
check("parseInfo local=false 拒绝", R.parseInfo(notLocal), nil)

let remoteHost = Data("""
{"local":true,"name":"x","room":"x","wsUrl":"ws://127.0.0.1:7880","tokenBaseUrl":"http://evil.example:17880"}
""".utf8)
check("parseInfo 非回环 tokenBaseUrl 拒绝", R.parseInfo(remoteHost), nil)

let remoteWS = Data("""
{"local":true,"name":"x","room":"x","wsUrl":"wss://evil.example/lk","tokenBaseUrl":"http://127.0.0.1:17880"}
""".utf8)
check("parseInfo 非回环 wsUrl 拒绝", R.parseInfo(remoteWS), nil)

// 2. expandTilde（使用真实主目录，不依赖 NSHomeDirectory）
check("expandTilde 标准路径", R.expandTilde("~/.closecrab-local/maclocal/native_secret", home: "/Users/alice"),
      "/Users/alice/.closecrab-local/maclocal/native_secret")
check("expandTilde 主目录带尾部斜杠", R.expandTilde("~/.closecrab-local/x", home: "/Users/alice/"),
      "/Users/alice/.closecrab-local/x")
check("expandTilde 仅 ~", R.expandTilde("~", home: "/Users/alice"), "/Users/alice")
check("expandTilde 绝对路径原样", R.expandTilde("/tmp/secret", home: "/Users/alice"), "/tmp/secret")
check("expandTilde 拒绝相对路径", R.expandTilde("relative/secret", home: "/Users/alice"), nil)
check("expandTilde 拒绝 ~other", R.expandTilde("~bob/.closecrab-local/x", home: "/Users/alice"), nil)
check("expandTilde 空主目录拒绝", R.expandTilde("~/.closecrab-local/x", home: ""), nil)

// 3. resolveSecret
let rFile = R.resolveSecret(fileContent: "  abcdef0123 \n", filePath: "/Users/a/s", fileError: nil, manual: "manual")
check("resolveSecret 文件优先", rFile.secret, "abcdef0123")
check("resolveSecret 文件来源", rFile.source, .file("/Users/a/s"))

let rManual = R.resolveSecret(fileContent: nil, filePath: "/Users/a/s", fileError: "perm", manual: " 9999 \n")
check("resolveSecret 读文件失败回落手动", rManual.secret, "9999")
check("resolveSecret 手动来源", rManual.source, .manual)

let rEmptyFile = R.resolveSecret(fileContent: " \n ", filePath: "/Users/a/s", fileError: nil, manual: "m")
check("resolveSecret 空文件回落手动", rEmptyFile.secret, "m")

let rMiss = R.resolveSecret(fileContent: nil, filePath: "/Users/a/s", fileError: "No such file", manual: " ")
check("resolveSecret 都缺返回空", rMiss.secret, "")
check("resolveSecret 缺失带错误", rMiss.source, .missing("No such file"))

// 4. 撞名与合并
let noCol = R.activeRoomName(info: info, onlineRooms: ["jarvis", "tommy"])
check("不撞名返回房间", noCol.room, "小助")
check("不撞名标记 false", noCol.collision, false)

let col = R.activeRoomName(info: info, onlineRooms: ["jarvis", "小助"])
check("撞名返回 nil", col.room, nil)
check("撞名标记 true", col.collision, true)

check("mergeWant 追加", R.mergeWant(online: ["jarvis"], localRoom: "maclocal"), ["jarvis", "maclocal"])
check("mergeWant 去重", R.mergeWant(online: ["jarvis"], localRoom: "jarvis"), ["jarvis"])
check("mergeWant nil 原样", R.mergeWant(online: ["jarvis"], localRoom: nil), ["jarvis"])

print("CCLocalStackRulesTests: \(pass) passed, \(fail) failed")
exit(fail == 0 ? 0 : 1)
