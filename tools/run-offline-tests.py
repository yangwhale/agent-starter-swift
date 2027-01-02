#!/usr/bin/env python3
"""离线测试总入口：发现 Tests/*.swift，按每个测试头声明的依赖（文件名，不写路径）在仓库里找源文件，
逐个编译、运行，汇总通过 / 失败 / 需要 Mac。

每个测试文件头部的机器可读行（放在文件前 80 行的注释里）：

    // deps: CCChatHistory.swift CCChatStore.swift   被测源文件，只写文件名；脚本在仓库里按文件名找（不在 Tests/、UITests/、Vendor/、tools/ 里找）
    // deps: -                                    没有依赖时写 -
    // swiftc: -O -D DEBUG                          可选，额外编译参数
    // args: VoiceAgent                             可选，运行参数；写仓库内相对路径，脚本换成容器 / 本机里的真实路径
    // needs-mac: 用 CryptoKit                       可选，Linux 上跳过并记为「需要 Mac」；macOS 上照跑
    // kind: bench                                  可选，基准程序：只要编得过、跑完退出 0 就算过，汇总里单列

测试文件本身拷成 main.swift（才能写顶层语句），和依赖一起用
`swiftc -swift-version 6 -default-isolation MainActor` 编（工程开了默认 MainActor 隔离）。

用法：
    python3 tools/run-offline-tests.py                    # 全跑
    python3 tools/run-offline-tests.py CCLookTests CCChatStore   # 只跑名字里含这些子串的
    python3 tools/run-offline-tests.py --list             # 只列出每个测试解析到的依赖，不编译
    python3 tools/run-offline-tests.py -v                 # 失败时打出完整输出（默认只打最后 30 行）
    python3 tools/run-offline-tests.py --json out.json    # 结果另存 JSON

Linux 上另加 `-I tools/linux-shims`：补上 Apple 平台自带、Linux 没有的 zlib / CoreGraphics 模块（见那里的 module.modulemap）。

跑在哪：Linux 上用 docker 镜像 swift:6.2-noble（起一个容器，仓库只读挂进去，逐个 docker exec）；
macOS 上或 `--local` 时直接用本机 swiftc（macOS 上是 `xcrun swiftc`）。
只用 Python 标准库。
"""
from __future__ import annotations

import argparse
import concurrent.futures as cf
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, field
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TESTS = REPO / "Tests"
IMAGE = os.environ.get("SWIFT_IMAGE", "swift:6.2-noble")
BASE_FLAGS = ["-swift-version", "6", "-default-isolation", "MainActor"]
SKIP_DIRS = {"Tests", "UITests", "Vendor", "tools", "docs", ".git", "build", "DerivedData", ".build", "dd"}
HEADER_LINES = 80
KEYS = ("deps", "swiftc", "args", "needs-mac", "kind")


@dataclass
class Test:
    name: str                  # 不带 .swift
    path: Path
    deps: list[str] = field(default_factory=list)
    dep_paths: list[Path] = field(default_factory=list)
    flags: list[str] = field(default_factory=list)
    args: list[str] = field(default_factory=list)
    needs_mac: str = ""
    kind: str = "test"
    error: str = ""            # 头部解析 / 找依赖出的错


def index_sources() -> dict[str, list[Path]]:
    idx: dict[str, list[Path]] = {}
    for root, dirs, files in os.walk(REPO):
        rel = Path(root).relative_to(REPO)
        if rel.parts and rel.parts[0] in SKIP_DIRS:
            dirs[:] = []
            continue
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS and not d.endswith((".xcodeproj", ".xcassets"))]
        for f in files:
            if f.endswith(".swift"):
                idx.setdefault(f, []).append(Path(root) / f)
    return idx


def parse_header(path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    with path.open(encoding="utf-8") as fh:
        for i, line in enumerate(fh):
            if i >= HEADER_LINES:
                break
            m = re.match(r"\s*//\s*(deps|swiftc|args|needs-mac|kind):\s*(.*?)\s*$", line)
            if m and m.group(1) not in out:
                out[m.group(1)] = m.group(2)
    return out


def discover(idx: dict[str, list[Path]]) -> list[Test]:
    tests = []
    for p in sorted(TESTS.glob("*.swift")):
        h = parse_header(p)
        t = Test(name=p.stem, path=p)
        if "deps" not in h:
            t.error = "测试头里没有 `// deps:` 行"
        else:
            t.deps = [d for d in h["deps"].split() if d != "-"]
            for d in t.deps:
                hits = idx.get(d, [])
                if not hits:
                    t.error = f"仓库里找不到 {d}"
                    break
                if len(hits) > 1:
                    t.error = f"{d} 有 {len(hits)} 个同名文件：" + ", ".join(str(x.relative_to(REPO)) for x in hits)
                    break
                t.dep_paths.append(hits[0])
        t.flags = h.get("swiftc", "").split()
        t.args = h.get("args", "").split()
        t.needs_mac = h.get("needs-mac", "")
        t.kind = h.get("kind", "test") or "test"
        tests.append(t)
    return tests


class Runner:
    """在 docker 容器或本机里编译运行。"""

    def __init__(self, local: bool, jobs: int):
        self.local = local
        self.jobs = jobs
        self.container = None
        self.tmp = Path(tempfile.mkdtemp(prefix="offline-tests-"))
        if local:
            self.swiftc = ["xcrun", "swiftc"] if platform.system() == "Darwin" else ["swiftc"]
            self.repo_in, self.work_in = str(REPO), str(self.tmp)
        else:
            self.repo_in, self.work_in = "/repo", "/work"
            self.swiftc = ["swiftc"]
            r = subprocess.run(["docker", "run", "-d", "--rm", "-v", f"{REPO}:/repo:ro", "-v", f"{self.tmp}:/work",
                                IMAGE, "sleep", "infinity"], capture_output=True, text=True)
            if r.returncode != 0:
                sys.exit(f"起 docker 容器失败（镜像 {IMAGE}）：{r.stderr.strip()}")
            self.container = r.stdout.strip()

    def close(self):
        if self.container:
            subprocess.run(["docker", "rm", "-f", self.container], capture_output=True)
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _in(self, p: Path) -> str:
        return f"{self.repo_in}/{p.relative_to(REPO)}"

    def _exec(self, cmd: list[str], cwd: str, timeout: int, stdin_text: str | None = None) -> tuple[int, str]:
        if self.local:
            full, kw = cmd, {"cwd": cwd}
        else:
            full, kw = ["docker", "exec", "-i", "-w", cwd, self.container] + cmd, {}
        try:
            r = subprocess.run(full, input=stdin_text, capture_output=True, text=True, timeout=timeout, **kw)
            return r.returncode, r.stdout + r.stderr
        except subprocess.TimeoutExpired as e:
            out = (e.stdout or b"").decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
            return 124, out + f"\n[超时 {timeout}s]"

    def run(self, t: Test) -> dict:
        d = self.tmp / t.name
        d.mkdir()
        shutil.copy(t.path, d / "main.swift")
        cwd = f"{self.work_in}/{t.name}"
        t0 = time.time()
        is_darwin_local = platform.system() == "Darwin" and self.local
        shims = [] if is_darwin_local else ["-I", self._in(REPO / "tools" / "linux-shims")]
        args = [self._in(REPO / a) for a in t.args]
        if is_darwin_local:
            # 受管控 Mac（Santa Lockdown）会拦截本地现编的可执行文件；先多文件 typecheck 守住可见性，再走解释执行。
            tc_cmd = self.swiftc + ["-typecheck"] + BASE_FLAGS + t.flags + [self._in(p) for p in t.dep_paths] + ["main.swift"]
            rc, out = self._exec(tc_cmd, cwd, 600)
            if rc != 0:
                return {"status": "compile-fail", "output": out, "secs": time.time() - t0}
            chunks = [p.read_text(encoding="utf-8") for p in t.dep_paths] + [t.path.read_text(encoding="utf-8")]
            combined = "\n".join(chunks) + "\n"
            run_cmd = ["xcrun", "swift"] + BASE_FLAGS + t.flags + ["-"] + args
            rc, out2 = self._exec(run_cmd, cwd, 600, stdin_text=combined)
        else:
            cmd = self.swiftc + BASE_FLAGS + shims + t.flags + [self._in(p) for p in t.dep_paths] + ["main.swift", "-o", "t"]
            rc, out = self._exec(cmd, cwd, 600)
            if rc != 0:
                return {"status": "compile-fail", "output": out, "secs": time.time() - t0}
            rc, out2 = self._exec(["./t"] + args, cwd, 600)
        tail = [l.strip() for l in out2.splitlines() if l.strip()]
        return {"status": "pass" if rc == 0 else "fail", "exit": rc, "output": out + out2, "secs": time.time() - t0,
                "summary": tail[-1] if tail else ""}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("filters", nargs="*", help="只跑名字里含这些子串的测试")
    ap.add_argument("--list", action="store_true", help="只列出解析结果，不编译")
    ap.add_argument("--local", action="store_true", help="用本机 swiftc，不用 docker（macOS 上默认如此）")
    ap.add_argument("-j", "--jobs", type=int, default=min(8, os.cpu_count() or 2))
    ap.add_argument("-v", "--verbose", action="store_true", help="失败时打出完整输出")
    ap.add_argument("--json", help="结果另存为 JSON")
    a = ap.parse_args()

    is_mac = platform.system() == "Darwin"
    idx = index_sources()
    tests = discover(idx)
    if a.filters:
        tests = [t for t in tests if any(f in t.name for f in a.filters)]
    if not tests:
        print("没有匹配的测试")
        return 1

    if a.list:
        for t in tests:
            tag = f"  [需要 Mac：{t.needs_mac}]" if t.needs_mac else ""
            extra = (f"  swiftc: {' '.join(t.flags)}" if t.flags else "") + (f"  args: {' '.join(t.args)}" if t.args else "")
            deps = " ".join(str(p.relative_to(REPO)) for p in t.dep_paths)
            print(f"{t.name}: {t.error or deps}{extra}{tag}")
        return 1 if any(t.error for t in tests) else 0

    results: dict[str, dict] = {}
    todo = []
    for t in tests:
        if t.error:
            results[t.name] = {"status": "bad-header", "output": t.error}
        elif t.needs_mac and not is_mac:
            results[t.name] = {"status": "needs-mac", "output": t.needs_mac}
        else:
            todo.append(t)

    runner = Runner(local=a.local or is_mac, jobs=a.jobs) if todo else None
    try:
        if runner:
            with cf.ThreadPoolExecutor(max_workers=a.jobs) as ex:
                futs = {ex.submit(runner.run, t): t for t in todo}
                for f in cf.as_completed(futs):
                    t = futs[f]
                    try:
                        results[t.name] = f.result()
                    except Exception as e:  # noqa: BLE001 —— 一个测试崩了不拖垮汇总
                        results[t.name] = {"status": "error", "output": repr(e)}
                    r = results[t.name]
                    mark = {"pass": "通过", "fail": "失败", "compile-fail": "编不过"}.get(r["status"], r["status"])
                    print(f"  {mark:<4} {t.name}" + (" [bench]" if t.kind == "bench" else "") + f"  ({r.get('secs', 0):.1f}s)", flush=True)
    finally:
        if runner:
            runner.close()

    by = {t.name: t for t in tests}
    bad = [n for n, r in results.items() if r["status"] not in ("pass", "needs-mac")]
    for n in sorted(bad):
        r = results[n]
        lines = r["output"].rstrip().splitlines()
        shown = lines if a.verbose else lines[-30:]
        print(f"\n── {n}：{r['status']} " + "─" * 40)
        print("\n".join(shown))

    cnt = lambda s: sum(1 for r in results.values() if r["status"] == s)  # noqa: E731
    passed = cnt("pass")
    benches = sum(1 for n, r in results.items() if r["status"] == "pass" and by[n].kind == "bench")
    print("\n═══ 汇总 ═══")
    print(f"共 {len(results)} 个：通过 {passed}（其中基准程序 {benches}）、失败 {cnt('fail')}、编不过 {cnt('compile-fail')}、"
          f"需要 Mac {cnt('needs-mac')}、测试头有误 {cnt('bad-header')}、脚本出错 {cnt('error')}")
    for n in sorted(n for n, r in results.items() if r["status"] == "needs-mac"):
        print(f"  需要 Mac：{n} —— {results[n]['output']}")
    if a.json:
        Path(a.json).write_text(json.dumps({n: {**{k: v for k, v in r.items() if k != "output" or r["status"] != "pass"},
                                                "kind": by[n].kind, "deps": by[n].deps}
                                            for n, r in sorted(results.items())}, ensure_ascii=False, indent=1))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
