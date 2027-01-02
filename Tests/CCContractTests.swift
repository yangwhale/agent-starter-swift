// 跨端契约 1.1 对拍测试（读 Contracts/app-livekit.v1.json 与 Contracts/CONTRACT_SOURCE）。
// 跑法：python3 tools/run-offline-tests.py CCContractTests
// deps: CCContract.swift CCSlashCommandRules.swift
// args: Contracts

import Foundation

var passed = 0
var failed = 0

func check(_ name: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("FAIL: \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }
}

guard CommandLine.arguments.count >= 2 else {
    print("FAIL: missing Contracts dir argument")
    exit(1)
}

let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let jsonURL = dir.appendingPathComponent("app-livekit.v1.json")
let srcURL = dir.appendingPathComponent("CONTRACT_SOURCE")

let rawData = (try? Data(contentsOf: jsonURL)) ?? Data()
let root = (try? JSONSerialization.jsonObject(with: rawData) as? [String: Any]) ?? [:]
check("契约 JSON 可读取", !root.isEmpty)
check("契约版本号等于 CCContract.version (1.1)", (root["version"] as? String) == CCContract.version, "\(String(describing: root["version"]))")

let srcText = (try? String(contentsOf: srcURL, encoding: .utf8)) ?? ""
check("CONTRACT_SOURCE 含 repo", srcText.contains("repo=yangwhale/CloseCrab"))
check("CONTRACT_SOURCE 含 40 位 commit", srcText.range(of: #"commit=[0-9a-f]{40}"#, options: .regularExpression) != nil)
check("CONTRACT_SOURCE 含 path", srcText.contains("path=contracts/app-livekit.v1.json"))

// caps
let caps = (root["caps"] as? [[String: Any]]) ?? []
let capNames = Set(caps.compactMap { $0["name"] as? String })
check("caps 包含 commands", capNames.contains(CCContract.Cap.commands))

// participant_attributes
let attrs = (root["participant_attributes"] as? [[String: Any]]) ?? []
let attrNames = Set(attrs.compactMap { $0["name"] as? String })
check("participant_attributes 包含 cc.caps", attrNames.contains(CCContract.capsAttr))
check("participant_attributes 包含 cc.contract_version", attrNames.contains(CCContract.versionAttr))

// rpcs: cc.commands
let rpcs = (root["rpcs"] as? [[String: Any]]) ?? []
let cmdRPC = rpcs.first { ($0["name"] as? String) == CCContract.RPC.commands }
check("rpcs 包含 cc.commands", cmdRPC != nil)
check("cc.commands direction=app_to_server", (cmdRPC?["direction"] as? String) == "app_to_server")
check("cc.commands since=1.1", (cmdRPC?["since"] as? String) == "1.1")
check("cc.commands caps=commands", (cmdRPC?["caps"] as? String) == CCContract.Cap.commands)

// types.command 字段对拍 + 最小包 / 满包 / 未知键解码
let types = (root["types"] as? [String: Any]) ?? [:]
let cmdType = (types["command"] as? [String: [String: Any]]) ?? [:]
let expectedFields: Set<String> = ["name", "desc", "args", "aliases", "available", "reason"]
check("types.command 存在且包含全部预期字段", expectedFields.isSubset(of: Set(cmdType.keys)), "\(cmdType.keys.sorted())")

let requiredFields = Set(cmdType.filter { ($0.value["required"] as? Bool) == true }.keys)
check("types.command 必填字段匹配", requiredFields == ["name", "desc", "args", "aliases", "available"], "\(requiredFields.sorted())")
check("types.command reason 非必填", (cmdType["reason"]?["required"] as? Bool) == false)

func sampleValue(for spec: [String: Any]) -> Any {
    switch spec["type"] as? String {
    case "string": return "/sample"
    case "boolean": return true
    case "integer": return 0
    case "number": return 0.0
    case "array": return []
    case "object": return [:]
    default: return ""
    }
}

var minItem: [String: Any] = [:]
var fullItem: [String: Any] = [:]
for (k, spec) in cmdType {
    let v = sampleValue(for: spec)
    fullItem[k] = v
    if (spec["required"] as? Bool) == true { minItem[k] = v }
}
var unknownItem = fullItem
unknownItem["__future_unknown_key__"] = ["nested": 42]

let minPayload = try! JSONSerialization.data(withJSONObject: ["ok": true, "commands": [minItem]])
let fullPayload = try! JSONSerialization.data(withJSONObject: ["ok": true, "commands": [fullItem]])
let unknownPayload = try! JSONSerialization.data(withJSONObject: ["ok": true, "__future_top__": true, "commands": [unknownItem]])

check("最小包可解码", CCSlashCommandRules.parse(minPayload)?.count == 1)
check("满包可解码", CCSlashCommandRules.parse(fullPayload)?.count == 1)
check("未知键包可解码", CCSlashCommandRules.parse(unknownPayload)?.count == 1)

print("CCContractTests: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
