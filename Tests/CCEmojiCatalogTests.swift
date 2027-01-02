// 跑法：python3 tools/run-offline-tests.py CCEmojiCatalogTests
// deps: CCEmojiData.swift CCEmojiCatalog.swift
import Foundation

var passed = 0
func check(_ label: String, _ valid: Bool) {
    precondition(valid, label)
    passed += 1
}

func flatten(_ groups: [CCEmojiCatalog.Category]) -> [String] {
    groups.flatMap { $0.sections.flatMap { $0.items } }
}

let groups = CCEmojiCatalog.categories { _ in true }
let items = flatten(groups)
check("10 个官方分组", groups.count == 10)
check("各分类、子分类无空项", groups.allSatisfy { !$0.sections.isEmpty && $0.sections.allSatisfy { !$0.items.isEmpty } })
check("3,963 个 fully-qualified + 9 个独立组件", items.count == 3972 && Set(items).count == 3972)
check("独立肤色和发型", groups[2].sections[0].items.count == 9 && items.contains("🏽") && items.contains("🦰"))
check("肤色、职业组合、家庭、旗帜、键帽", ["👍🏾", "👩🏽‍💻", "👨‍👩‍👧", "🇨🇳", "1️⃣"].allSatisfy(items.contains))
check("普通消息不限于回应列表", items.contains("🦀") && items.contains("🪼"))
check("分类没有混入分隔符", items.allSatisfy { !$0.isEmpty && !$0.contains("\t") && !$0.contains("+") })
let baseline = flatten(CCEmojiCatalog.categories { _ in false })
check("不支持 E17/18 时只隐藏新序列", baseline.count == 3790 && baseline.contains("🐶") && !baseline.contains("\u{1FAEB}"))
let oneMore = flatten(CCEmojiCatalog.categories { $0 == "\u{1FAEB}" })
check("按字体逐个放行", oneMore.count == 3791 && oneMore.contains("\u{1FAEB}"))
let encoded = try JSONEncoder().encode(items)
let decoded = try JSONDecoder().decode([String].self, from: encoded)
check("JSON 往返不改变 Unicode 序列", decoded.map { Array($0.utf8) } == items.map { Array($0.utf8) })
print("CCEmojiCatalogTests: \(passed) passed, 0 failed")
