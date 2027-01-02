#!/usr/bin/env python3
"""App 代码结构分析（只用标准库，不编译、不执行被分析的代码）。

整个 App 是一个 Swift 模块，文件之间没有 import，依赖只能按「用到了别的文件里声明的名字」来算。
做法：先扫一遍每个文件在顶层（缩进 0）声明的类型 / 函数 / 全局变量，以及 extension 的挂靠类型；
再对每个文件去掉注释和字符串后切标识符，命中别的文件声明的名字就记一条边。
这是近似：同名的局部变量、参数标签会误报，extension 会被算成依赖被扩展类型的文件（这本来就是真依赖）。
所以数字看量级和方向，精确边界以编译器为准（拆成 Swift Package 之后编译器会替我们查）。

用法：
  python3 tools/arch-deps.py stats                         # 文件 / 行数 / 平台分叉 / 单例 / 测试覆盖
  python3 tools/arch-deps.py files [--top N]               # 文件级出度入度
  python3 tools/arch-deps.py cycles                        # 文件级强连通分量
  python3 tools/arch-deps.py modules --planned docs/architecture-moves.tsv   # 按搬迁表预演模块级依赖与违规
  python3 tools/arch-deps.py check                         # 和 docs/architecture-baseline.tsv 比，违规模块对变多就退出 1（每批的关卡）
  python3 tools/arch-deps.py check --update                # 违规变少后重写基线
  python3 tools/arch-deps.py why <文件A> <文件B>            # A 用到了 B 的哪些名字
"""
import argparse
import os
import re
import sys
from collections import defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC_DIRS = ["VoiceAgent", "CloseCrabWatch", "CloseCrabWatchWidget", "CloseCrabActivity", "BroadcastExtension"]

EXT_DIRS = ("CloseCrabActivity/", "CloseCrabWatchWidget/", "BroadcastExtension/")
DECL_RE = re.compile(
    r"^(?:@[\w()., ]+\s+)*(?:(?:public|private|fileprivate|internal|open|final|nonisolated|indirect)\s+)*"
    r"(class|struct|enum|actor|protocol|typealias|func|let|var)\s+([A-Za-z_]\w*)")
EXT_RE = re.compile(r"^(?:(?:public|private|fileprivate|internal|nonisolated)\s+)*extension\s+([A-Za-z_][\w.]*)")
MEMBER_RE = re.compile(r"^(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|private|fileprivate|internal|static|nonisolated|final|mutating)\s+)*(?:func|var|let)\s+([A-Za-z_]\w*)")
IDENT_RE = re.compile(r"[A-Za-z_]\w*")
# 模块顺序 = 层号，数字小的在下。下层不许依赖上层；同层之间也不许（例外登记在 SAME_LAYER_OK）。
LAYERS = {
    # 0 基础：日志、启动参数、配置读写、纯工具
    "CrabFoundation": 0,
    # 1 契约 / 设计系统 / 纯逻辑内核（扩展 target 也能链）
    "CrabContract": 1,
    "CrabDesign": 1,
    "CrabVoiceCore": 1,
    "CrabGestureCore": 1,
    # 2 传输 / 活脸
    "CrabTransport": 2,
    "CrabFace": 2,
    # 3 音频会话 / 与锁屏扩展共用的类型
    "CrabAudio": 3,
    "CrabActivityShared": 3,
    # 4 领域：聊天 / 播放 / 讲课模型
    "CrabChat": 4,
    "CrabPlayback": 4,
    "CrabLecture": 5,
    # 5 领域：房间 / 语音输入 / 文件 / 系统集成
    "CrabRooms": 5,
    "CrabVoiceInput": 5,
    "CrabFiles": 5,
    "CrabLiveActivity": 5,
    "CrabLocation": 5,
    "CrabWatchLink": 5,
    # 6 卡片
    "CrabCards": 6,
    # 7 聊天界面
    "CrabChatUI": 7,
    # 8 其余界面功能块（彼此不引用）
    "CrabLectureUI": 8,
    "CrabRoomList": 8,
    "CrabSidebar": 8,
    "CrabSettings": 8,
    "CrabDiagnostics": 8,
    # 9 App 壳：房间槽位装配、根视图、全局生命周期、系统集成
    "CrabAppShell": 9,
    # 10 target 入口（各自目录，不进 Modules/）
    "App": 10,
    "App-Watch": 10,
    "Ext-LiveActivity": 10,
    "Ext-WatchWidget": 10,
    "Ext-Broadcast": 10,
    "DevOnly": 10,
}
SAME_LAYER_OK = set()


def strip_code(text):
    """去掉注释和字符串字面量（近似，够切标识符用）。"""
    out, i, n = [], 0, len(text)
    depth = 0
    while i < n:
        c = text[i]
        if text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        if text.startswith("/*", i):
            depth, i = 1, i + 2
            while i < n and depth:
                if text.startswith("/*", i):
                    depth, i = depth + 1, i + 2
                elif text.startswith("*/", i):
                    depth, i = depth - 1, i + 2
                else:
                    i += 1
            continue
        if text.startswith('"""', i):
            j = text.find('"""', i + 3)
            i = n if j < 0 else j + 3
            out.append('""')
            continue
        if c == '"':
            j = i + 1
            while j < n and text[j] != '"' and text[j] != "\n":
                j += 2 if text[j] == "\\" else 1
            # 插值里的标识符丢掉，影响很小
            i = j + 1
            out.append('""')
            continue
        out.append(c)
        i += 1
    return "".join(out)


def swift_files():
    res = []
    for d in SRC_DIRS:
        for dp, _, fs in os.walk(os.path.join(ROOT, d)):
            for f in fs:
                if f.endswith(".swift"):
                    res.append(os.path.relpath(os.path.join(dp, f), ROOT))
    return sorted(res)


def scan():
    files = swift_files()
    info = {}
    decl_owner = defaultdict(set)
    for f in files:
        raw = open(os.path.join(ROOT, f), encoding="utf-8").read()
        code = strip_code(raw)
        decls, exts = set(), set()
        depth, in_ext = 0, False
        for line in code.split("\n"):
            at = depth
            depth += line.count("{") - line.count("}")
            if at == 1 and in_ext:
                # extension 的成员（环境值 `@Entry var ccWide`、挂在别人类型上的方法）也算本文件声明的名字；
                # 太短的名字（body / send）不收，免得到处误报
                m = MEMBER_RE.match(line.strip())
                if m and (m.group(1).startswith("cc") or (len(m.group(1)) >= 7 and re.search(r"[a-z][A-Z]", m.group(1)))):
                    decls.add(m.group(1))
            if depth == 0:
                in_ext = False
            # 只认花括号深度 0 的声明（#if 块里缩进的也算顶层）
            if at != 0:
                continue
            line = line.strip()
            if EXT_RE.match(line) and depth > 0:
                in_ext = True
            m = DECL_RE.match(line)
            if m:
                decls.add(m.group(2))
            m = EXT_RE.match(line)
            if m:
                exts.add(m.group(1).split(".")[0])
        info[f] = {
            "lines": raw.count("\n") + (0 if raw.endswith("\n") else 1),
            "code": code,
            "decls": decls,
            "exts": exts,
            "imports": sorted(set(re.findall(r"^\s*(?:@\w+\s+)?import\s+(\w+)", raw, re.M))),
            "ifos": len(re.findall(r"^\s*#(?:if|elseif)\b.*\bos\(", raw, re.M)),
            "shared": len(re.findall(r"static\s+(?:let|var)\s+shared\b", code)),
        }
        for d in decls:
            decl_owner[d].add(f)
    # 太常见的名字不当作依赖（会在很多文件里以局部变量出现）
    common = {n for n in decl_owner if len(n) <= 2 or n in {"body", "id", "state", "text", "value", "log", "logger"}}
    edges = defaultdict(lambda: defaultdict(set))
    for f, d in info.items():
        toks = set(IDENT_RE.findall(d["code"]))
        for t in toks:
            if t in common:
                continue
            owners = decl_owner.get(t, ())
            if len(owners) > 1:
                # 扩展 target 里给共享文件补的同名垫片（如 CCActivityShims 的 ccAnimation）不算主人
                owners = [o for o in owners if not o.startswith(EXT_DIRS)] or owners
            for owner in owners:
                if owner != f and t not in d["decls"]:
                    edges[f][owner].add(t)
    return info, edges


def tarjan(nodes, adj):
    index, low, onstack, stack, res, i = {}, {}, set(), [], [], [0]
    sys.setrecursionlimit(100000)

    def sc(v):
        index[v] = low[v] = i[0]
        i[0] += 1
        stack.append(v)
        onstack.add(v)
        for w in adj.get(v, ()):
            if w not in index:
                sc(w)
                low[v] = min(low[v], low[w])
            elif w in onstack:
                low[v] = min(low[v], index[w])
        if low[v] == index[v]:
            comp = []
            while True:
                w = stack.pop()
                onstack.discard(w)
                comp.append(w)
                if w == v:
                    break
            if len(comp) > 1:
                res.append(sorted(comp))

    for v in nodes:
        if v not in index:
            sc(v)
    return sorted(res, key=len, reverse=True)


def load_moves(path):
    """old_path / new_path / 文件名 → 目标模块。按文件名也认，所以搬完家（git mv 到 new_path 或别处）照样对得上；
    文件名在全仓库唯一（run-offline-tests.py、typecheck-rules.sh 也靠这一点）。拆出来的新文件要在表里加一行。"""
    m = {}
    for line in open(path, encoding="utf-8"):
        if line.startswith("#") or not line.strip():
            continue
        parts = line.rstrip("\n").split("\t")
        if parts[0] == "old_path":
            continue
        old, mod = parts[0], parts[1]
        new = parts[3] if len(parts) > 3 else ""
        for k in (old, new, os.path.basename(old), os.path.basename(new) if new else ""):
            if k:
                m.setdefault(k, mod)
    return m


def cmd_stats(info, _edges):
    tot = sum(d["lines"] for d in info.values())
    print(f"源文件 {len(info)} 个，{tot} 行（不含 Vendor / Tests / UITests）")
    big = sorted(info.items(), key=lambda kv: -kv[1]["lines"])
    print("≥1000 行：", ", ".join(f"{os.path.basename(f)} {d['lines']}" for f, d in big if d["lines"] >= 1000))
    print(f"带 #if os(...) 的文件 {sum(1 for d in info.values() if d['ifos'])} 个，分支点 {sum(d['ifos'] for d in info.values())} 处")
    print(f"static shared 单例 {sum(d['shared'] for d in info.values())} 个，分布在 {sum(1 for d in info.values() if d['shared'])} 个文件")
    fw = defaultdict(int)
    for d in info.values():
        for i in d["imports"]:
            fw[i] += 1
    print("import 次数：", ", ".join(f"{k} {v}" for k, v in sorted(fw.items(), key=lambda kv: -kv[1])))
    tests = {os.path.basename(t)[:-len("Tests.swift")] for t in os.listdir(os.path.join(ROOT, "Tests")) if t.endswith("Tests.swift")}
    covered = [f for f in info if os.path.basename(f)[:-6] in tests]
    print(f"有同名离线单测的源文件 {len(covered)} 个，{sum(info[f]['lines'] for f in covered)} 行")
    pure = [f for f, d in info.items() if set(d["imports"]) <= {"Foundation"}]
    print(f"只 import Foundation（可在 Linux 上离线编）的文件 {len(pure)} 个，{sum(info[f]['lines'] for f in pure)} 行")


def cmd_files(info, edges, top):
    indeg = defaultdict(int)
    for f, outs in edges.items():
        for g in outs:
            indeg[g] += 1
    rows = sorted(info, key=lambda f: -(len(edges.get(f, {})) + indeg[f]))[:top]
    print("出度\t入度\t行数\t文件")
    for f in rows:
        print(f"{len(edges.get(f, {}))}\t{indeg[f]}\t{info[f]['lines']}\t{f}")


def cmd_cycles(info, edges):
    adj = {f: set(o) for f, o in edges.items()}
    comps = tarjan(sorted(info), adj)
    print(f"文件级强连通分量（>1 个文件）：{len(comps)} 组")
    for c in comps:
        print(f"- {len(c)} 个文件，{sum(info[f]['lines'] for f in c)} 行：" + ", ".join(os.path.basename(f) for f in c[:40]) + (" …" if len(c) > 40 else ""))


def module_graph(info, edges, planned):
    """按搬迁表把文件映射到模块，返回 (mod_of, 模块间边, 违规列表)。违规 = 下层 → 上层，或同层互相引用（SAME_LAYER_OK 除外）。"""
    moves = load_moves(planned)
    mod_of = {f: moves.get(f) or moves.get(os.path.basename(f), "?") for f in info}
    medges = defaultdict(lambda: defaultdict(list))
    for f, outs in edges.items():
        for g, names in outs.items():
            a, b = mod_of[f], mod_of[g]
            if a != b:
                medges[a][b].append((f, g, names))
    violations = []
    for a, outs in sorted(medges.items()):
        for b, lst in sorted(outs.items()):
            la, lb = LAYERS.get(a, 99), LAYERS.get(b, 99)
            if lb > la or (lb == la and (a, b) not in SAME_LAYER_OK):
                violations.append((a, b, lst))
    return mod_of, medges, violations


def cmd_modules(info, edges, planned, show_edges):
    mod_of, medges, violations = module_graph(info, edges, planned)
    missing = [f for f, m in mod_of.items() if m == "?"]
    if missing:
        print(f"⚠️ 搬迁表里缺 {len(missing)} 个文件：", ", ".join(missing[:20]))
    size = defaultdict(int)
    for f, m in mod_of.items():
        size[m] += info[f]["lines"]
    print("模块\t层\t行数\t依赖")
    for m in sorted(size, key=lambda x: (LAYERS.get(x, 99), x)):
        deps = ", ".join(f"{b}({len(v)})" for b, v in sorted(medges[m].items(), key=lambda kv: LAYERS.get(kv[0], 99)))
        print(f"{m}\t{LAYERS.get(m, '?')}\t{size[m]}\t{deps}")
    comps = tarjan(sorted(size), {a: set(b) for a, b in medges.items()})
    print(f"\n模块级环：{len(comps)} 组", *["  " + " ⇄ ".join(c) for c in comps], sep="\n")
    print("\n违规（下层 → 上层 / 同层）：")
    for a, b, lst in violations:
        print(f"  {a}[{LAYERS.get(a, 99)}] → {b}[{LAYERS.get(b, 99)}]：{len(lst)} 对文件")
        if show_edges:
            for f, g, names in lst[:show_edges]:
                print(f"      {os.path.basename(f)} → {os.path.basename(g)}: {', '.join(sorted(names)[:6])}")
    print(f"共 {len(violations)} 条（{sum(len(v[2]) for v in violations)} 对文件）")


BASELINE_HEADER = """# 分层违规基线：tools/arch-deps.py check 对照的就是这份。
# 一行一对违规的模块（下层 → 上层 / 同层），第三列是当时涉及的文件对数，只作参考（拆文件会让它变，不拿来判失败）。
# 规矩：违规模块对只许减少不许增加。消掉一条（B 阶段每条 R 做完）就跑 `python3 tools/arch-deps.py check --update` 重写这份并一起提交。
# 生成时的依据：docs/architecture-moves.tsv ＋ tools/arch-deps.py 顶部的 LAYERS / SAME_LAYER_OK。
"""


def load_baseline(path):
    base = {}
    for line in open(path, encoding="utf-8"):
        if line.startswith("#") or not line.strip():
            continue
        a, b, n = line.rstrip("\n").split("\t")
        base[(a, b)] = int(n)
    return base


def cmd_check(info, edges, planned, baseline, update, show_edges):
    """按搬迁表和分层规则数违规，和基线比：出现基线里没有的违规模块对、或总数变多，就返回 1。"""
    mod_of, _medges, violations = module_graph(info, edges, planned)
    missing = sorted(f for f, m in mod_of.items() if m == "?")
    unknown = sorted({m for m in mod_of.values() if m not in LAYERS and m != "?"})
    now = {(a, b): len(lst) for a, b, lst in violations}
    pairs = sum(now.values())
    print(f"违规模块对 {len(now)} 条（{pairs} 对文件）；文件 {len(info)} 个，搬迁表缺 {len(missing)} 个")
    rc = 0
    if missing:
        rc = 1
        print("❌ 搬迁表里缺这些文件（新加的文件要在 docs/architecture-moves.tsv 里登记目标模块）：")
        for f in missing:
            print(f"     {f}")
    if unknown:
        rc = 1
        print(f"❌ 搬迁表里有 LAYERS 不认识的模块：{', '.join(unknown)}")
    if update:
        with open(baseline, "w", encoding="utf-8") as fh:
            fh.write(BASELINE_HEADER)
            for (a, b), n in sorted(now.items()):
                fh.write(f"{a}\t{b}\t{n}\n")
        print(f"已重写基线 {os.path.relpath(baseline, ROOT)}（{len(now)} 条）")
        return rc
    if not os.path.exists(baseline):
        print(f"❌ 没有基线文件 {os.path.relpath(baseline, ROOT)}，先跑 --update 生成")
        return 1
    base = load_baseline(baseline)
    added = sorted(set(now) - set(base))
    gone = sorted(set(base) - set(now))
    by = {(a, b): lst for a, b, lst in violations}
    print(f"基线 {len(base)} 条：新增 {len(added)}、消掉 {len(gone)}")
    for a, b in added:
        print(f"  ❌ 新增 {a}[{LAYERS.get(a, 99)}] → {b}[{LAYERS.get(b, 99)}]：{now[(a, b)]} 对文件")
        for f, g, names in by[(a, b)][:max(show_edges, 3)]:
            print(f"      {os.path.basename(f)} → {os.path.basename(g)}: {', '.join(sorted(names)[:6])}")
    for a, b in gone:
        print(f"  ✅ 消掉 {a} → {b}（记得 --update 把基线改小）")
    if added or len(now) > len(base):
        rc = 1
        print("❌ 分层违规比基线多了")
    elif rc == 0:
        print("✅ 没有比基线多的违规")
    return rc


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["stats", "files", "cycles", "modules", "check", "why"])
    ap.add_argument("args", nargs="*")
    ap.add_argument("--top", type=int, default=30)
    ap.add_argument("--planned", default=os.path.join(ROOT, "docs/architecture-moves.tsv"))
    ap.add_argument("--edges", type=int, default=0, help="modules / check：每条违规列出前 N 对文件和用到的名字")
    ap.add_argument("--baseline", default=os.path.join(ROOT, "docs/architecture-baseline.tsv"), help="check：基线文件")
    ap.add_argument("--update", action="store_true", help="check：用当前结果重写基线（只在违规变少时用）")
    a = ap.parse_args()
    info, edges = scan()
    if a.cmd == "stats":
        cmd_stats(info, edges)
    elif a.cmd == "files":
        cmd_files(info, edges, a.top)
    elif a.cmd == "cycles":
        cmd_cycles(info, edges)
    elif a.cmd == "modules":
        cmd_modules(info, edges, a.planned, a.edges)
    elif a.cmd == "check":
        sys.exit(cmd_check(info, edges, a.planned, a.baseline, a.update, a.edges))
    elif a.cmd == "why":
        src, dst = a.args
        fs = [f for f in info if f.endswith(src)], [f for f in info if f.endswith(dst)]
        print(sorted(edges[fs[0][0]][fs[1][0]]))


if __name__ == "__main__":
    main()
