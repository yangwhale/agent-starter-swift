// 右侧 sidebar 的纯逻辑（`CCSidebarRules` ＋ `CCWebPoolRules`，2026-12-14 Chris 拍板第一期）。
//
// 要钉住的：
//   ① tab 状态机：去重键聚焦（步骤同一轮不重复开、顺带切子助手）、每点一个没开过的东西都新开一个 tab 加在最后
//      （12-14 22:55 起没有预览 tab，连点 6 个文件 ＝ 6 个 tab）、⌥ 点原位换当前 tab（被换的 ⌘⇧T 找回）、
//      关当前选右边 / 没右边选左边、关最后一个 ⇒ sidebar 关并退出全屏、⌘⇧T 重开、上限 20 关最久没看的（当前不关）、
//      开关时没 tab 先放启动页、启动页原位换成别的 / 要开的已存在就关启动页聚焦它、换子助手记下来；
//   ② 路由：附件 / 链接 / 步骤图标在 Mac / iPad / iPhone 各走哪条路（⌘ 点击走系统、非 http 交给系统、file/data/javascript 拦）；
//   ③ 地址栏：像网址补 https、不像就搜索、危险协议当搜索词；浏览器跳转白名单；
//   ④ 链接文字冒充域名；
//   ⑤ 快捷键：不撞已占用的键、按状态解释（⌘W sidebar 关着时关窗口、Esc 地址栏 → 全屏 → 收起）；
//   ⑥ 后台任务分组（在跑只认快照、子助手 / 后台命令分开、跑完的最新在前）；
//   ⑦ 网页视图池：最多 3 个活着、正显示的不睡、最久没看的先睡、内存警告全睡、进程被杀重载。
//
// 跑法：
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCSidebarRules.swift /tmp/swtest/
//   cp Tests/CCSidebarRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCSidebarRules.swift main.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0

func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("  ✗ \(label)\(detail.isEmpty ? "" : ": \(detail)")")
    }
}

typealias R = CCSidebarRules
typealias S = CCSidebarRules.State

func keys(_ s: S) -> [String] { s.tabs.map(\.key) }

// MARK: ① 状态机

do {
    var s = S()
    let a = s.open(.steps(log: "L1"), title: "第 1 轮", now: 1)
    check("开步骤 tab：sidebar 打开、选中它", s.open && s.selected == a && s.tabs.count == 1)
    let a2 = s.open(.steps(log: "L1"), title: "x", sub: "t1", now: 2)
    check("同一轮再点：聚焦已有、不新开", a2 == a && s.tabs.count == 1)
    check("同一轮带子助手：切到那个子助手", s.tabs[0].sub == "t1")
    let b = s.open(.steps(log: "L2"), title: "第 2 轮", now: 3)
    check("另一轮：新开一个（不替换上一轮）", keys(s) == ["steps:L1", "steps:L2"] && b != a && s.selected == b)
    let c = s.open(.file(id: "f1", name: "a.md", mime: "text/markdown"), title: "a.md", now: 4)
    check("附件：加在最后、选中", keys(s) == ["steps:L1", "steps:L2", "file:f1"] && s.selected == c)
    _ = s.open(.file(id: "f2", name: "b.pdf", mime: "application/pdf"), title: "b.pdf", now: 5)
    check("另一个附件：再新开，不替换上一个附件", keys(s) == ["steps:L1", "steps:L2", "file:f1", "file:f2"])
    _ = s.open(.tasks, title: "后台任务", now: 6)
    _ = s.open(.tasks, title: "后台任务", now: 7)
    check("后台任务每个会话一个", keys(s).filter { $0 == "tasks" }.count == 1)
    s.select(a, now: 8)
    let d = s.open(.file(id: "f3", name: "c.json", mime: ""), title: "c.json", now: 9)
    check("当前在前面的 tab 时新开：仍加在最后（不插在当前右边）", s.tabs.last?.id == d && s.selected == d)
}

do { // Chris 12-14 22:55 那个场景：聊天里 6 个文件卡片挨个点
    var s = S()
    let names = ["演示-代码.py", "演示-数据.json", "演示-日志.log", "演示-表格.csv", "演示-markdown.md", "演示-网页.html"]
    var ids: [Int] = []
    for (i, n) in names.enumerated() {
        ids.append(s.open(.file(id: "att\(i)", name: n, mime: ""), title: n, now: Double(i + 1)))
    }
    check("连点 6 个不同文件：6 个 tab", s.tabs.count == 6, "\(s.tabs.count)")
    check("6 个 tab 按点的顺序排", s.tabs.map(\.title) == names)
    check("6 个 id 各不相同", Set(ids).count == 6)
    check("选中最后点的那个", s.selected == ids[5])
    check("没有东西进 closed（谁也没被替换掉）", s.closed.isEmpty)
    let again = s.open(.file(id: "att2", name: names[2], mime: ""), title: names[2], now: 10)
    check("重复点同一个文件：只聚焦", again == ids[2] && s.selected == ids[2] && s.tabs.count == 6)
    check("重复点：位置不动", s.index(of: ids[2]) == 2)
    check("重复点：刷新最近看过的时刻", s.tabs[2].lastActive == 10)
    _ = s.open(.file(id: "att2", name: names[2], mime: ""), title: names[2], now: 11)
    _ = s.open(.file(id: "att2", name: names[2], mime: ""), title: names[2], now: 12)
    check("连点三次同一个：还是 6 个", s.tabs.count == 6)
    // 同名不同附件（两条消息各发了一份同名文件）：按附件 id 认，是两个
    _ = s.open(.file(id: "att-other", name: names[0], mime: ""), title: names[0], now: 13)
    check("同名不同附件 id：另开一个", s.tabs.count == 7)
}

do { // ⌥ 点：原位换当前 tab
    var s = S()
    let a = s.open(.file(id: "f1", name: "a", mime: ""), title: "a", now: 1)
    let b = s.open(.file(id: "f2", name: "b", mime: ""), title: "b", now: 2)
    let c = s.open(.file(id: "f3", name: "c", mime: ""), title: "c", now: 3)
    s.select(b, now: 4)
    let r = s.open(.file(id: "f4", name: "d", mime: ""), title: "d", replaceCurrent: true, now: 5)
    check("⌥ 点：原位换掉当前（位置不变、总数不变）", keys(s) == ["file:f1", "file:f4", "file:f3"] && s.selected == r)
    check("⌥ 点：新 id", r != b)
    check("⌥ 点：被换掉的进 closed", s.closed.last?.id == b)
    let r2 = s.open(.file(id: "f1", name: "a", mime: ""), title: "a", replaceCurrent: true, now: 6)
    check("⌥ 点一个已经开着的：只聚焦它，不把当前换成重复的", r2 == a && keys(s) == ["file:f1", "file:f4", "file:f3"])
    s.reopenClosed(now: 7)
    check("⌘⇧T 找回被 ⌥ 换掉的", s.selected == b && s.tabs.count == 4)
    var e = S()
    let x = e.open(.file(id: "f", name: "f", mime: ""), title: "f", replaceCurrent: true, now: 1)
    check("没有 tab 时 ⌥ 点：当普通新开", e.tabs.map(\.id) == [x] && e.open)
    _ = c
}

do { // 浏览器：不按键去重，从聊天点同一个网址聚焦
    var s = S()
    let w1 = s.open(.web, title: "", url: "https://a.com/", dedupURL: true, now: 1)
    let w2 = s.open(.web, title: "", url: "https://b.com/", dedupURL: true, now: 2)
    let w3 = s.open(.web, title: "", url: "https://a.com/", dedupURL: true, now: 3)
    check("同一个网址从聊天点：聚焦已有", w3 == w1 && s.tabs.count == 2 && s.selected == w1)
    let w4 = s.open(.web, title: "", url: "https://a.com/", now: 4)
    check("启动页新开浏览器：每次都新的", w4 != w1 && s.tabs.count == 3)
    s.setWeb(w2, url: "https://c.com/x", title: "C 站")
    check("网页跳转回写网址和标题", s.tabs[1].url == "https://c.com/x" && s.tabs[1].title == "C 站")
    s.setWeb(w2, title: "")
    check("空标题不覆盖", s.tabs[1].title == "C 站")
}

do { // 关闭
    var s = S()
    let a = s.open(.tasks, title: "t", now: 1)
    let b = s.open(.steps(log: "L"), title: "s", now: 2)
    let c = s.open(.file(id: "f", name: "f", mime: ""), title: "f", now: 3)
    s.select(b, now: 4)
    s.close(b, now: 5)
    check("关当前：选右边那个", s.selected == c && keys(s) == ["tasks", "file:f"])
    s.close(c, now: 6)
    check("没右边：选左边", s.selected == a)
    let d = s.open(.web, title: "", url: "https://x.y/", now: 7)
    s.select(a, now: 8)
    s.close(d, now: 9)
    check("关的不是当前：选中不变", s.selected == a)
    s.fullScreen = true
    s.close(a, now: 10)
    check("关最后一个：sidebar 关", !s.open && s.tabs.isEmpty && s.selected == nil)
    check("关最后一个：退出全屏", !s.fullScreen)
    check("关掉的进 closed（新的在后）", s.closed.map(\.key).suffix(2) == ["web:\(d)", "tasks"])
    s.reopenClosed(now: 11)
    check("⌘⇧T 重开：原 id、打开 sidebar", s.open && s.selected == a && s.tabs.map(\.id) == [a])
    s.closeSelected(now: 12)
    check("closeSelected", s.tabs.isEmpty && !s.open)
}

do { // closed 上限、启动页不进 closed
    var s = S()
    var dropped: [Int] = []
    for i in 0..<15 {
        let id = s.open(.file(id: "f\(i)", name: "", mime: ""), title: "", now: Double(i))
        dropped += s.close(id, now: Double(i)).ids
    }
    check("closed 最多 10", s.closed.count == R.maxClosed)
    check("掉出去的 id 报出来（池子释放状态）", dropped.count == 5)
    var t = S()
    let l = t.openLauncher(now: 1)
    t.close(l, now: 2)
    check("启动页不进 closed", t.closed.isEmpty)
}

do { // 上限 20：关最久没看的
    check("上限就是设计 §4.3 ① 定的 20（改这个数要同步改设计文档）", R.maxTabs == 20)
    check("上限至少装得下 Chris 那一屏 6 个文件还有富余", R.maxTabs >= 12)
    var s = S()
    var ids: [Int] = []
    for i in 0..<R.maxTabs { ids.append(s.open(.file(id: "f\(i)", name: "", mime: ""), title: "", now: Double(i + 10))) }
    s.select(ids[0], now: 100)     // 第一个刚看过
    let n = s.open(.file(id: "new", name: "", mime: ""), title: "", now: 101)
    check("超上限：总数不超 20", s.tabs.count == R.maxTabs)
    check("超上限：关的是最久没看的（第二个）", s.index(of: ids[1]) == nil && s.index(of: ids[0]) != nil && s.index(of: n) != nil)
    check("超上限关掉的能 ⌘⇧T 找回", s.closed.last?.id == ids[1])
    s.reopenClosed(now: 102)
    check("⌘⇧T 找回：原 id 回来并选中", s.selected == ids[1] && s.index(of: ids[1]) != nil)
    check("⌘⇧T 找回后仍不超上限（又挤掉一个最久没看的）", s.tabs.count == R.maxTabs && s.index(of: ids[2]) == nil)
}

do { // 上限：当前（刚开的）tab 哪怕按时刻算最旧也不关（时钟回拨）
    var s = S()
    var ids: [Int] = []
    for i in 0..<R.maxTabs { ids.append(s.open(.file(id: "f\(i)", name: "", mime: ""), title: "", now: Double(i + 10))) }
    let n = s.open(.web, title: "", url: "https://z.com/", dedupURL: true, now: 0)
    check("上限：刚开的当前 tab 在、仍选中", s.index(of: n) != nil && s.selected == n)
    check("上限：关的是除当前外最旧的", s.index(of: ids[0]) == nil && s.tabs.count == R.maxTabs)
    var u = S()
    var uids: [Int] = []
    for i in 0..<R.maxTabs { uids.append(u.open(.file(id: "f\(i)", name: "", mime: ""), title: "", now: Double(i + 10))) }
    u.select(uids[5], now: 100)
    _ = u.open(.file(id: "k", name: "", mime: ""), title: "", replaceCurrent: true, now: 101)
    check("⌥ 点不增加总数、不触发上限淘汰", u.tabs.count == R.maxTabs && u.closed.map(\.id) == [uids[5]])
}

do { // 开关 / 启动页 / 全屏
    var s = S()
    s.toggle(now: 1)
    check("空的时候打开：先放启动页", s.open && keys(s) == ["launcher"])
    s.toggle(now: 2)
    check("再按：关", !s.open && keys(s) == ["launcher"])
    s.toggle(now: 3)
    check("再开：tab 还在、不重复放启动页", s.open && keys(s) == ["launcher"])
    s.openLauncher(now: 4)
    check("启动页最多一个", keys(s) == ["launcher"])
    let w = s.replaceLauncher(with: .web, title: "", url: "https://q.com/", now: 5)
    check("启动页原位换成浏览器", keys(s) == ["web:\(w)"] && s.selected == w)
    _ = s.open(.tasks, title: "t", now: 6)
    s.openLauncher(now: 7)
    let t = s.replaceLauncher(with: .tasks, title: "t", now: 8)
    check("要开的已存在：关启动页、聚焦它", keys(s) == ["web:\(w)", "tasks"] && s.selected == t)
    var u = S()
    _ = u.replaceLauncher(with: .steps(log: "L"), title: "s", now: 1)
    check("没有启动页时当普通 open", keys(u) == ["steps:L"] && u.open)
    var f = S()
    f.toggleFullScreen(now: 1)
    check("关着按全屏：打开并全屏（空则启动页）", f.open && f.fullScreen && keys(f) == ["launcher"])
    f.toggleFullScreen(now: 2)
    check("再按退出全屏、sidebar 还开着", f.open && !f.fullScreen)
    f.fullScreen = true
    f.toggle(now: 3)
    check("全屏时关 sidebar：顺带退出全屏", !f.open && !f.fullScreen)
}

do { // 切换、子助手 ＝ 操作过
    var s = S()
    let a = s.open(.tasks, title: "", now: 1)
    let b = s.open(.steps(log: "L"), title: "", now: 2)
    let c = s.open(.web, title: "", url: "https://a.b/", now: 3)
    s.cycle(1, now: 4)
    check("⌃Tab 环形到头回第一个", s.selected == a)
    s.cycle(-1, now: 5)
    check("⌃⇧Tab 往回", s.selected == c)
    s.setSub(b, "t9")
    check("换子助手：记下来", s.tabs[1].sub == "t9")
    var e = S()
    e.cycle(1, now: 1)
    check("没有 tab 时切换不炸", e.tabs.isEmpty)
}

// MARK: ② 路由

do {
    let devs: [R.Device] = [.mac, .pad, .phone]
    let classes: [R.FileClass] = [.viewer, .pdf, .image, .other]
    let expect: [R.Device: [R.Dest]] = [
        .mac: [.sidebarTab, .sidebarTab, .sidebarTab, .sidebarTab],
        .pad: [.sidebarTab, .sidebarTab, .sidebarTab, .quickLookModal],
        .phone: [.phonePage, .phonePage, .imageFullScreen, .quickLookModal],
    ]
    for d in devs {
        for (i, c) in classes.enumerated() {
            check("附件 \(d) \(c)", R.routeFile(c, device: d) == expect[d]![i], "\(R.routeFile(c, device: d))")
        }
    }
    check("文件分类：图", R.fileClass(name: "a.png", mime: "image/png", isImage: true, viewerKind: false) == .image)
    check("文件分类：md 走查看器", R.fileClass(name: "a.md", mime: "", isImage: false, viewerKind: true) == .viewer)
    check("文件分类：pdf 按扩展名", R.fileClass(name: "A.PDF", mime: "", isImage: false, viewerKind: false) == .pdf)
    check("文件分类：pdf 按 mime（带参数）", R.fileClass(name: "x", mime: "application/pdf; v=1", isImage: false, viewerKind: false) == .pdf)
    check("文件分类：xlsx 其他", R.fileClass(name: "a.xlsx", mime: "", isImage: false, viewerKind: false) == .other)

    let u = URL(string: "https://cc.higcp.com/pages/x.html")
    check("链接 Mac：默认浏览器", R.routeLink(u, device: .mac, commandKey: false) == .system)
    check("链接 Mac ⌘ 点：App 内 sidebar", R.routeLink(u, device: .mac, commandKey: true) == .sidebarTab)
    check("链接 iPad：sidebar（⌘ 不看）", R.routeLink(u, device: .pad, commandKey: true) == .sidebarTab)
    check("链接 iPhone：推入单页", R.routeLink(u, device: .phone, commandKey: false) == .phonePage)
    check("http 也交给默认浏览器", R.routeLink(URL(string: "http://a.com"), device: .mac, commandKey: false) == .system)
    for d in devs {
        check("mailto 交给系统 \(d)", R.routeLink(URL(string: "mailto:a@b.c"), device: d, commandKey: false) == .system)
        check("tel 交给系统 \(d)", R.routeLink(URL(string: "tel:123"), device: d, commandKey: false) == .system)
        check("javascript 拦 \(d)", R.routeLink(URL(string: "javascript:alert(1)"), device: d, commandKey: false) == .ignore)
        check("file 拦 \(d)", R.routeLink(URL(string: "file:///etc/passwd"), device: d, commandKey: false) == .ignore)
        check("data 拦 \(d)", R.routeLink(URL(string: "data:text/html,hi"), device: d, commandKey: false) == .ignore)
    }
    check("JavaScript 大写也拦", R.routeLink(URL(string: "JavaScript:x"), device: .mac, commandKey: false) == .ignore)
    check("没有主机的 http 交给系统", R.routeLink(URL(string: "http:foo"), device: .mac, commandKey: false) == .system)
    check("nil 不处理", R.routeLink(nil, device: .mac, commandKey: false) == .ignore)
    check("步骤图标：Mac / iPad tab、iPhone 推页", R.routeSteps(device: .mac) == .sidebarTab
        && R.routeSteps(device: .pad) == .sidebarTab && R.routeSteps(device: .phone) == .phonePage)
}

// MARK: ③ 地址栏 / 跳转白名单

do {
    func a(_ s: String) -> String? { R.addressURL(s)?.absoluteString }
    check("域名补 https", a("example.com") == "https://example.com")
    check("带路径", a("cc.higcp.com/pages/a.html?x=1") == "https://cc.higcp.com/pages/a.html?x=1")
    check("完整网址原样", a("http://a.com/b") == "http://a.com/b")
    check("前后空白", a("  example.com  ") == "https://example.com")
    check("localhost:8080", a("localhost:8080") == "https://localhost:8080")
    check("IP", a("192.168.1.2") == "https://192.168.1.2")
    check("about:blank", a("about:blank") == "about:blank")
    check("空 nil", a("   ") == nil)
    check("一句话 ⇒ 搜索", a("tpu v7 规格")?.hasPrefix("https://www.google.com/search?q=") == true)
    check("单个词 ⇒ 搜索", a("hello")?.hasPrefix("https://www.google.com/search?q=hello") == true)
    check("javascript: 当搜索词", a("javascript:alert(1)")?.hasPrefix("https://www.google.com/search") == true)
    check("file: 当搜索词", a("file:///etc/passwd")?.hasPrefix("https://www.google.com/search") == true)
    check("版本号不当域名", a("1.2")?.hasPrefix("https://www.google.com/search") == true)
    check("文件名 a.md 不当域名？（md 是两字母 tld，照浏览器惯例当网址）", a("a.md") == "https://a.md")
    check("端口不是数字 ⇒ 搜索", a("a.com:xx")?.hasPrefix("https://www.google.com/search") == true)
    check("搜索词里的 & 被编码", R.addressURL("a&b c")?.query?.contains("a%26b") == true)

    check("跳转：https 放行", R.webNavigation(URL(string: "https://a.com"), userClicked: false) == .allow)
    check("跳转：about:blank 放行", R.webNavigation(URL(string: "about:blank"), userClicked: false) == .allow)
    check("跳转：about:srcdoc 拦", R.webNavigation(URL(string: "about:srcdoc"), userClicked: false) == .cancel)
    check("跳转：file 拦（点了也拦）", R.webNavigation(URL(string: "file:///x"), userClicked: true) == .cancel)
    check("跳转：data 拦", R.webNavigation(URL(string: "data:text/html,x"), userClicked: true) == .cancel)
    check("跳转：javascript 拦", R.webNavigation(URL(string: "javascript:x"), userClicked: true) == .cancel)
    check("跳转：点 mailto 交给系统", R.webNavigation(URL(string: "mailto:a@b.c"), userClicked: true) == .openExternally)
    check("跳转：网页自己拉起别的 App 拦", R.webNavigation(URL(string: "weixin://x"), userClicked: false) == .cancel)
    // 12-14 22:20：文件查看器「在浏览器中打开」的本地 HTML，只放行文件所在目录里的 file:
    let root = "/data/CCFiles/r/full/abc"
    func lnav(_ s: String, _ root: String?) -> R.WebNav { R.webNavigation(URL(fileURLWithPath: s), userClicked: false, localRoot: root) }
    check("本地页：同目录文件放行", lnav(root + "/a.html", root) == .allow)
    check("本地页：子目录放行（img/ css/）", lnav(root + "/img/x.png", root) == .allow)
    check("本地页：root 末尾带斜杠也一样", lnav(root + "/a.html", root + "/") == .allow)
    check("⭐ 本地页：.. 跳出目录拦", lnav(root + "/../xyz/b.html", root) == .cancel)
    check("⭐ 本地页：前缀相同的兄弟目录拦（abc vs abcd）", lnav("/data/CCFiles/r/full/abcd/a.html", root) == .cancel)
    check("本地页：目录本身拦", lnav(root, root) == .cancel)
    check("本地页：别处拦", lnav("/etc/passwd", root) == .cancel)
    check("⭐ 普通 tab：file 照旧拦（默认参数）", R.webNavigation(URL(fileURLWithPath: root + "/a.html"), userClicked: true) == .cancel)
    check("本地页：https 照旧放行", R.webNavigation(URL(string: "https://a.com"), userClicked: false, localRoot: root) == .allow)
    check("本地页：data / javascript 照旧拦", R.webNavigation(URL(string: "data:text/html,x"), userClicked: true, localRoot: root) == .cancel
          && R.webNavigation(URL(string: "javascript:x"), userClicked: true, localRoot: root) == .cancel)
    check("isInside：非 file URL 不算", !R.isInside(URL(string: "https://a.com/data/CCFiles/r/full/abc/a")!, root: root))
    check("地址栏：本地文件显示文件名", R.localFileLabel(URL(fileURLWithPath: root + "/演示-网页.html")) == "演示-网页.html")
    check("地址栏：网址不当本地文件", R.localFileLabel(URL(string: "https://a.com/x.html")) == nil && R.localFileLabel(nil) == nil)
    check("链接路由：file 照旧不进浏览器 tab", R.routeLink(URL(fileURLWithPath: root + "/a.html"), device: .mac, commandKey: false) == .ignore)

    let d = R.addressDisplay(URL(string: "https://WWW.Example.com/a/b?q=1"))
    check("地址栏：主机名小写、https", d.host == "www.example.com" && d.secure && d.rest == "/a/b?q=1")
    check("地址栏：http 不安全", !R.addressDisplay(URL(string: "http://a.com/")).secure && R.addressDisplay(URL(string: "http://a.com/")).rest == "")
    check("标题：有标题用标题", R.webTitle(" 标题 ", url: "https://a.com") == "标题")
    check("标题：没标题用域名去 www", R.webTitle("", url: "https://www.a.com/x") == "a.com")
    check("标题：都没有", R.webTitle("", url: "") == "新 tab")
}

// MARK: ④ 链接文字冒充域名

do {
    func d(_ t: String, _ u: String) -> String? { R.deceptiveLink(text: t, url: URL(string: u)!) }
    check("显示 google.com 实际 evil.example ⇒ 报 evil", d("google.com", "https://evil.example/login") == "evil.example")
    check("显示带 https:// 也认", d("https://google.com", "https://evil.example") == "evil.example")
    check("同一个域名不报", d("google.com", "https://google.com/a") == nil)
    check("www 不算不同", d("www.google.com", "https://google.com") == nil && d("google.com", "https://www.google.com") == nil)
    check("子域名不报", d("google.com", "https://docs.google.com/x") == nil)
    check("反过来（显示子域名、去主域）报", d("docs.google.com", "https://google.com") == "google.com")
    check("后缀相同但不是子域名要报", d("google.com", "https://evilgoogle.com") == "evilgoogle.com")
    check("显示文字不像域名不报", d("点这里", "https://evil.example") == nil && d("设计稿 v2", "https://x.y") == nil)
    check("显示文字带路径", d("google.com/search", "https://evil.example") == "evil.example")
    check("大小写不敏感", d("Google.COM", "https://google.com") == nil)
    let orig = URL(string: "https://evil.example/a?x=1&y=2#f")!
    let w = R.warnURL(orig, realHost: "evil.example")!
    check("改写成 ccwarn", w.scheme == "ccwarn")
    let back = R.parseWarnURL(w)
    check("改写往返无损（含 & # ?）", back?.url == orig && back?.host == "evil.example", "\(String(describing: back))")
    check("普通链接不认", R.parseWarnURL(orig) == nil)
    check("缺主机不认", R.parseWarnURL(URL(string: "ccwarn://open?u=https%3A%2F%2Fa.com")!) == nil)
    check("改写后的链接不会被当成 http 在 App 里直接开", R.routeLink(w, device: .mac, commandKey: false) == .system)
}

// MARK: ⑤ 快捷键

do {
    let mine = R.bindings.map(\.0)
    check("sidebar 的键互不重复", Set(mine).count == mine.count)
    let clash = mine.filter { R.takenElsewhere.contains($0) }
    check("不撞 App 已占用的键（⌘T 字幕、⌘⇧M 静音、⌘1–9……）", clash.isEmpty, "\(clash)")
    func k(_ key: String, cmd: Bool = false, sh: Bool = false, opt: Bool = false, ctl: Bool = false) -> R.Shortcut {
        R.Shortcut(key: key, command: cmd, shift: sh, option: opt, control: ctl)
    }
    check("⌘⇧B 开关", R.action(for: k("b", cmd: true, sh: true)) == .toggle)
    check("⌘\\ 是别名", R.action(for: k("\\", cmd: true)) == .toggle)
    check("⌘⌥T 新 tab", R.action(for: k("t", cmd: true, opt: true)) == .newTab)
    check("⌘T 不归 sidebar（字幕）", R.action(for: k("t", cmd: true)) == nil)
    check("⌘⌥M 全屏", R.action(for: k("m", cmd: true, opt: true)) == .fullScreen)
    check("⌘⇧M 不归 sidebar（静音）", R.action(for: k("m", cmd: true, sh: true)) == nil)
    check("⌘B 不归 sidebar", R.action(for: k("b", cmd: true)) == nil)
    var c = R.KeyContext()
    check("⌘W 关着：关窗口", R.effect(for: k("w", cmd: true), c) == .closeWindow)
    check("Esc 关着：不管", R.effect(for: k("esc"), c) == nil)
    check("⌃Tab 关着：不管", R.effect(for: k("tab", ctl: true), c) == nil)
    c.open = true
    check("⌘W 开着：关 tab", R.effect(for: k("w", cmd: true), c) == .closeTab)
    check("Esc 并排：收起", R.effect(for: k("esc"), c) == .closeSidebar)
    c.overlay = true
    check("Esc 浮层：回聊天", R.effect(for: k("esc"), c) == .closeSidebar)
    c.fullScreen = true
    check("Esc 全屏：退出全屏（不关 sidebar）", R.effect(for: k("esc"), c) == .exitFullScreen)
    c.addressEditing = true
    check("Esc 地址栏编辑中：先退出编辑", R.effect(for: k("esc"), c) == .endAddressEditing)
    check("⌘⌥M 任何时候都是切全屏", R.effect(for: k("m", cmd: true, opt: true), R.KeyContext()) == .toggleFullScreen)
    check("⌃⇧Tab 往回", R.effect(for: k("tab", sh: true, ctl: true), c) == .previousTab)
    check("描述字串", k("b", cmd: true, sh: true).description == "⇧⌘b")
}

// MARK: ⑥ 后台任务

do {
    typealias T = R.TaskItem
    let snap = [T(tu: "a", sub: true, st: "running"), T(tu: "b", sub: false, st: "running"),
                T(tu: "c", sub: true, st: "completed"), T(tu: "a", sub: true, st: "running")]
    let hist = [T(tu: "x", sub: true, st: "completed"), T(tu: "a", sub: true, st: "running"),
                T(tu: "c", sub: true, st: "completed"), T(tu: "y", sub: false, st: "failed")]
    let g = R.taskGroups(snapshot: snap, history: hist)
    check("在跑的子助手", g.subsRunning == ["a"])
    check("在跑的后台命令分开", g.bgRunning == ["b"])
    check("跑完的：最新在前、不含在跑的", g.done == ["y", "c", "x"], "\(g.done)")
    check("在跑个数", g.runningCount == 2)
    let off = R.taskGroups(snapshot: nil, history: hist)
    check("没快照（断线）：一个都不算在跑", off.runningCount == 0 && off.done.count == 4)
    let stale = R.taskGroups(snapshot: [], history: [T(tu: "a", sub: true, st: "running")])
    check("本机记着 running 但快照里没有：不算在跑", stale.runningCount == 0 && stale.done == ["a"])
    check("空 tu 跳过", R.taskGroups(snapshot: [T(tu: "", sub: true, st: "running")], history: []).runningCount == 0)
    let w = R.taskGroups(snapshot: [T(tu: "a", sub: true, st: "running"), T(tu: "w", sub: true, st: "waiting")],
                         history: [T(tu: "w", sub: true, st: "waiting"), T(tu: "c", sub: true, st: "completed")])
    check("⭐ 在等的单独一组、不折进已完成", w.waiting == ["w"] && w.done == ["c"], "\(w)")
    check("⭐ 在等的不算在跑", w.runningCount == 1 && w.subsRunning == ["a"])
    let gone = R.taskGroups(snapshot: [], history: [T(tu: "w", sub: true, st: "waiting")])
    check("本机记着在等但快照里没有：不算在等", gone.waiting.isEmpty && gone.done == ["w"])
    check("老服务端没有 waiting：没有这一组", g.waiting.isEmpty)
    check("标题", R.tasksTitle(running: 2) == "后台任务 2" && R.tasksTitle(running: 0) == "后台任务")
    // 步骤 tab 的标题挪到 `CCTurnTitle`（12-14 晚），测试在 CCTurnTitleTests.swift。
    let recs: [(log: String, subs: [String])] = [("L1", ["a"]), ("L2", ["b"]), ("L3", ["a", "c"])]
    check("派它的那一轮：最后一个派过它的", R.spawnLog(tu: "a", records: recs) == "L3")
    check("不在本机：nil", R.spawnLog(tu: "zz", records: recs) == nil)
    check("本机认得：用本机的", R.openLog(local: "L3", server: "S1") == "L3")
    check("⭐ 本机不认得（重装过）：用服务端给的", R.openLog(local: nil, server: "S1") == "S1")
    check("⭐ 服务端给空串：照旧不在本机", R.openLog(local: nil, server: "") == nil)
    check("老服务端没有这个键：照旧不在本机", R.openLog(local: nil, server: nil) == nil)
}

// MARK: ⑦ 网页视图池

do {
    typealias E = CCWebPoolRules.Entry
    let es = [E(id: 1, lastActive: 10, alive: true, visible: false),
              E(id: 2, lastActive: 20, alive: true, visible: false),
              E(id: 3, lastActive: 30, alive: true, visible: false),
              E(id: 4, lastActive: 40, alive: true, visible: true)]
    check("4 个活着超 3：睡最久没看的", CCWebPoolRules.toSleep(es) == [1])
    check("3 个以内不睡", CCWebPoolRules.toSleep(Array(es.dropFirst())).isEmpty)
    let vis = [E(id: 1, lastActive: 1, alive: true, visible: true), E(id: 2, lastActive: 99, alive: true, visible: false),
               E(id: 3, lastActive: 50, alive: true, visible: false), E(id: 4, lastActive: 60, alive: true, visible: false)]
    check("正显示的哪怕最旧也不睡", CCWebPoolRules.toSleep(vis) == [3])
    let many = (1...7).map { E(id: $0, lastActive: Double($0), alive: true, visible: false) }
    check("睡的顺序：旧的先", CCWebPoolRules.toSleep(many) == [1, 2, 3, 4])
    let asleep = [E(id: 1, lastActive: 1, alive: false, visible: false)] + Array(es.dropFirst())
    check("睡着的不算数", CCWebPoolRules.toSleep(asleep).isEmpty)
    let allVis = (1...4).map { E(id: $0, lastActive: Double($0), alive: true, visible: true) }
    check("全在显示（多窗口）：一个都不睡", CCWebPoolRules.toSleep(allVis).isEmpty)
    check("上限可调", CCWebPoolRules.toSleep(es, maxAlive: 1) == [1, 2, 3])
    check("内存警告：除显示的全睡、旧的先", CCWebPoolRules.toSleepOnPressure(es) == [1, 2, 3])
    check("唤醒：被杀 ⇒ 重载（哪怕还活着）", CCWebPoolRules.wake(alive: true, crashed: true, hasSavedState: true) == .reload)
    check("唤醒：活着 ⇒ 直接用", CCWebPoolRules.wake(alive: true, crashed: false, hasSavedState: false) == .none)
    check("唤醒：睡着有状态 ⇒ 恢复", CCWebPoolRules.wake(alive: false, crashed: false, hasSavedState: true) == .restore)
    check("唤醒：新的 ⇒ 加载", CCWebPoolRules.wake(alive: false, crashed: false, hasSavedState: false) == .load)
    check("初始上限 3", CCWebPoolRules.maxAlive == 3)
}

// nonisolated：编译期断言（池子在 MainActor 上调，但规则本身不该绑主线程）
nonisolated func fromNonisolated() -> Bool {
    var s = CCSidebarRules.State()
    s.toggle(now: 0)
    return s.open && CCSidebarRules.routeSteps(device: .phone) == .phonePage
}
check("从 nonisolated 上下文能调", fromNonisolated())

print("CCSidebarRules: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
