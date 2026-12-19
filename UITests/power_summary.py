#!/usr/bin/env python3
"""iPhone 耗电对照测试的汇总（`run-power-ab.sh` 最后一步调；也可以对着结果目录单独重跑）。

用法：python3 UITests/power_summary.py <结果目录>

结果目录里 run-power-ab.sh 已经放好：
  scenarios.jsonl            每个场景一行：name / bg_start / bg_end（UTC ISO8601）/ prep / check / trace / template
  meter/power-meter-<S>.jsonl App 每分钟打点（CCPowerMeter，增量）
  traces/<S>.trace           xctrace 录制
  snapshot-pre.txt / snapshot-post.txt   持久化设置原值（测前 / 测后）

产出：
  traces/<S>.export/*.xml    xctrace export 的每张表（toc.xml 是目录）
  xctrace-<S>.json           每张表每个数值列的（按时长加权）均值，全部进程 / 只看 VoiceAgent 各一份
  meter.csv                  打点汇总（每场景一行）
  xctrace.csv                xctrace 汇总（场景 × 表.列，只挑名字像功耗 / CPU / 网络 / 显示 / 唤醒的列）
  summary.md                 给人看的两张表 ＋ 核对项

只用标准库。xctrace 的 Power Profiler 表名 / 列名各 Xcode 版本不一样，这里不写死，
按列名关键词挑；挑漏了的去 xctrace-<S>.json 里找（全部列都在）。
"""
import csv
import datetime as dt
import json
import pathlib
import re
import statistics
import subprocess
import sys
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").expanduser()
APP_PROC = "VoiceAgent"
KEYWORDS = re.compile(r"power|energy|impact|cpu|gpu|display|network|wake|radio|cell|wifi|wi-fi|thermal|battery", re.I)
SKIP_SCHEMAS = re.compile(r"time-profile|time-sample|kdebug|thread-state|cpu-profile|tick|syscall|vm-", re.I)


def parse_ts(s):
    return dt.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)


def load_jsonl(p):
    out = []
    if not p.exists():
        return out
    for line in p.read_text(errors="replace").splitlines():
        line = line.strip()
        if line:
            try:
                out.append(json.loads(line))
            except json.JSONDecodeError:
                pass
    return out


# ---------------------------------------------------------------- xctrace

def sh(args, timeout=600):
    return subprocess.run(args, capture_output=True, text=True, timeout=timeout)


def export_trace(trace, outdir):
    """导出 toc 和每张表；已导出过的不重导。返回 [(schema, xml 路径)]。"""
    outdir.mkdir(parents=True, exist_ok=True)
    toc = outdir / "toc.xml"
    if not toc.exists():
        r = sh(["xcrun", "xctrace", "export", "--input", str(trace), "--toc"])
        if r.returncode != 0:
            (outdir / "toc.err").write_text(r.stderr)
            return []
        toc.write_text(r.stdout)
    try:
        root = ET.fromstring(toc.read_text())
    except ET.ParseError:
        return []
    schemas = []
    for t in root.iter("table"):
        s = t.get("schema")
        if s and s not in schemas:
            schemas.append(s)
    res = []
    for s in schemas:
        if SKIP_SCHEMAS.search(s):
            continue
        f = outdir / (re.sub(r"[^A-Za-z0-9_.-]", "_", s) + ".xml")
        if not f.exists():
            xp = f'/trace-toc/run[@number="1"]/data/table[@schema="{s}"]'
            try:
                r = sh(["xcrun", "xctrace", "export", "--input", str(trace), "--xpath", xp], timeout=300)
            except subprocess.TimeoutExpired:
                continue
            if r.returncode != 0:
                continue
            f.write_text(r.stdout)
        res.append((s, f))
    return res


def table_stats(xml_path):
    """一张表 → {列助记符: {all: 均值, app: 只看 VoiceAgent 的均值, n}}。数值列按 duration 列加权（有的话）。"""
    try:
        root = ET.parse(xml_path).getroot()
    except ET.ParseError:
        return {}
    out = {}
    for node in root.iter("node"):
        schema = node.find("schema")
        if schema is None:
            continue
        cols = [(c.findtext("mnemonic") or "?", c.findtext("engineering-type") or "") for c in schema.findall("col")]
        ids = {}

        def resolve(el):
            ref = el.get("ref")
            if ref is not None:
                return ids.get(ref, ("", ""))
            text = (el.text or "").strip()
            fmt = el.get("fmt") or ""
            if not text:  # 复合元素（比如 process 里套 pid）：用 fmt
                text = fmt
            val = (text, fmt)
            if el.get("id") is not None:
                ids[el.get("id")] = val
            # 子元素也可能带 id，后面会被 ref
            for ch in el.iter():
                if ch is not el and ch.get("id") is not None and ch.get("id") not in ids:
                    ids[ch.get("id")] = ((ch.text or "").strip() or (ch.get("fmt") or ""), ch.get("fmt") or "")
            return val

        acc = {}
        for row in node.findall("row"):
            vals = [resolve(el) for el in list(row)]
            if len(vals) != len(cols):
                continue
            rec = {}
            proc = ""
            weight = 1.0
            for (mn, et), (text, fmt) in zip(cols, vals):
                if et in ("process", "thread") or mn in ("process",):
                    proc = fmt or text
                if et == "duration" or mn == "duration":
                    try:
                        weight = max(float(text), 1.0)
                    except ValueError:
                        pass
                try:
                    rec[mn] = float(text)
                except ValueError:
                    pass
            for mn, v in rec.items():
                if mn in ("start", "duration", "time", "timestamp"):
                    continue
                a = acc.setdefault(mn, {"all": [0.0, 0.0, 0], "app": [0.0, 0.0, 0]})
                a["all"][0] += v * weight
                a["all"][1] += weight
                a["all"][2] += 1
                if APP_PROC in proc:
                    a["app"][0] += v * weight
                    a["app"][1] += weight
                    a["app"][2] += 1
        for mn, a in acc.items():
            out[mn] = {
                "all": round(a["all"][0] / a["all"][1], 4) if a["all"][1] else None,
                "app": round(a["app"][0] / a["app"][1], 4) if a["app"][1] else None,
                "n": a["all"][2],
                "n_app": a["app"][2],
            }
    return out


# ---------------------------------------------------------------- meter

def meter_stats(name, bg_start, bg_end):
    rows = load_jsonl(ROOT / "meter" / f"power-meter-{name}.jsonl")
    # 只看最后一次 start 之后（同一天重跑会追加到同一个文件）
    last = max((i for i, r in enumerate(rows) if r.get("event") == "start"), default=-1)
    rows = rows[last + 1:]
    t0, t1 = parse_ts(bg_start), parse_ts(bg_end)
    # 只要整段都落在后台录制窗口里的那几行（每行是「上一行以来」的增量，起点 ＝ ts − dt）
    ticks = [r for r in rows if r.get("event") == "tick"
             and t0 <= parse_ts(r["ts"]) - dt.timedelta(seconds=r.get("dt", 60)) and parse_ts(r["ts"]) <= t1]
    events = [f'{r["ts"][11:19]} {r["event"]}' for r in rows if r.get("event") not in ("tick",)]
    if not ticks:
        return {"ticks": 0, "events": events}
    mins = sum(r.get("dt", 60) for r in ticks) / 60.0 or 1.0

    def per_min(key):
        return round(sum(r.get(key, 0) for r in ticks) / mins, 1)

    rpc = data_n = 0
    rpc_by = {}
    for r in ticks:
        for room in r.get("rooms", []):
            data_n += room.get("data_n", 0)
            for m, n in room.get("rpc", {}).items():
                rpc += n
                rpc_by[m] = rpc_by.get(m, 0) + n
        for rr in r.get("rpc_other", {}).values():
            for m, n in rr.items():
                rpc += n
                rpc_by[m] = rpc_by.get(m, 0) + n

    def if_per_min(kind, field):
        return round(sum(r.get(f"if_{kind}", {}).get(field, 0) for r in ticks) / mins / 1024, 1)

    gaps = [r["dt"] for r in ticks if r.get("dt", 60) > 90]
    return {
        "ticks": len(ticks),
        "minutes": round(mins, 1),
        "cpu_ms_per_min": per_min("cpu_ms"),
        "cpu_pct": round(sum(r.get("cpu_ms", 0) for r in ticks) / (mins * 600), 2),  # ms/min → %（60000 ms ＝ 100%）
        "wk_idle_per_min": per_min("wk_idle"),
        "wk_int_per_min": per_min("wk_int"),
        "main_wake_per_min": per_min("main_wake"),
        "rpc_per_min": round(rpc / mins, 2),
        "rpc_by_method": rpc_by,
        "data_pkts_per_min": round(data_n / mins, 2),
        "wifi_kib_in_per_min": if_per_min("wifi", "ib"),
        "wifi_kib_out_per_min": if_per_min("wifi", "ob"),
        "cell_kib_in_per_min": if_per_min("cell", "ib"),
        "cell_kib_out_per_min": if_per_min("cell", "ob"),
        "connected_median": statistics.median([r.get("connected", 0) for r in ticks]),
        "slots_median": statistics.median([r.get("slots", 0) for r in ticks]),
        "asleep_ticks": sum(1 for r in ticks if r.get("asleep")),
        "not_background_ticks": sum(1 for r in ticks if r.get("app") != "background"),
        "suspended_gaps_s": gaps,
        "events": events,
    }


# ---------------------------------------------------------------- main

def main():
    scen = load_jsonl(ROOT / "scenarios.jsonl")
    if not scen:
        print("scenarios.jsonl 是空的", file=sys.stderr)
        return 1
    meter_rows = []
    xt_all = {}
    for s in scen:
        name = s["name"]
        m = meter_stats(name, s["bg_start"], s["bg_end"]) if name != "S0" else {"ticks": 0, "events": []}
        meter_rows.append((name, m))
        trace = ROOT / "traces" / f"{name}.trace"
        stats = {}
        if trace.exists():
            for schema, f in export_trace(trace, ROOT / "traces" / f"{name}.export"):
                st = table_stats(f)
                if st:
                    stats[schema] = st
        (ROOT / f"xctrace-{name}.json").write_text(json.dumps(stats, ensure_ascii=False, indent=1))
        xt_all[name] = stats

    # meter.csv
    keys = ["minutes", "cpu_pct", "cpu_ms_per_min", "wk_idle_per_min", "wk_int_per_min", "main_wake_per_min",
            "rpc_per_min", "data_pkts_per_min", "wifi_kib_in_per_min", "wifi_kib_out_per_min",
            "cell_kib_in_per_min", "cell_kib_out_per_min", "connected_median", "slots_median",
            "asleep_ticks", "not_background_ticks"]
    with open(ROOT / "meter.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["scenario"] + keys + ["rpc_by_method", "suspended_gaps_s"])
        for name, m in meter_rows:
            w.writerow([name] + [m.get(k, "") for k in keys]
                       + [json.dumps(m.get("rpc_by_method", {})), json.dumps(m.get("suspended_gaps_s", []))])

    # xctrace.csv：挑关键词列
    cols = []
    for name, stats in xt_all.items():
        for schema, st in stats.items():
            for mn in st:
                if KEYWORDS.search(schema + " " + mn) and (schema, mn) not in cols:
                    cols.append((schema, mn))
    with open(ROOT / "xctrace.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["scenario"] + [f"{s}.{m}[all]" for s, m in cols] + [f"{s}.{m}[{APP_PROC}]" for s, m in cols])
        for name, stats in xt_all.items():
            w.writerow([name] + [stats.get(s, {}).get(m, {}).get("all", "") for s, m in cols]
                       + [stats.get(s, {}).get(m, {}).get("app", "") for s, m in cols])

    # summary.md
    L = ["# iPhone 耗电对照测试结果", ""]
    meta = ROOT / "meta.txt"
    if meta.exists():
        L += ["```", meta.read_text().strip(), "```", ""]
    L += ["## 场景与状态核对", "", "| 场景 | 后台窗口（UTC） | 摆场景结果 | 结束时 App 状态 | xctrace |", "|---|---|---|---|---|"]
    for s in scen:
        L.append(f'| {s["name"]} | {s["bg_start"][11:19]}–{s["bg_end"][11:19]} | {s.get("prep", "")} | '
                 f'{s.get("check", "")} | {s.get("template", "")} {"OK" if s.get("trace_ok") else "失败"} |')
    pre = (ROOT / "snapshot-pre.txt").read_text().strip() if (ROOT / "snapshot-pre.txt").exists() else "?"
    post = (ROOT / "snapshot-post.txt").read_text().strip() if (ROOT / "snapshot-post.txt").exists() else "?"
    L += ["", f"持久化设置测前：`{pre}`", "", f"持久化设置测后：`{post}`", "",
          f"**{'一致 ✓（测试没动 Chris 的设置）' if pre == post and pre != '?' else '⚠️ 不一致或缺快照，请人工核对截图'}**", ""]

    L += ["## App 自己打点（后台窗口内，每分钟均值；S0 App 没在跑所以空）", "",
          "| 场景 | 分钟 | CPU % | 空闲唤醒/分 | 中断唤醒/分 | 主线程醒/分 | RPC/分 | 数据包/分 | Wi-Fi 收/发 KiB/分（整机） | 蜂窝 收/发 KiB/分（整机） | 连上/槽位 | 已休眠分钟 | 挂起空档 |",
          "|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
    for name, m in meter_rows:
        if not m.get("ticks"):
            L.append(f"| {name} | – | – | – | – | – | – | – | – | – | – | – | – |")
            continue
        L.append(f'| {name} | {m["minutes"]} | {m["cpu_pct"]} | {m["wk_idle_per_min"]} | {m["wk_int_per_min"]} | '
                 f'{m["main_wake_per_min"]} | {m["rpc_per_min"]} | {m["data_pkts_per_min"]} | '
                 f'{m["wifi_kib_in_per_min"]}/{m["wifi_kib_out_per_min"]} | {m["cell_kib_in_per_min"]}/{m["cell_kib_out_per_min"]} | '
                 f'{m["connected_median"]}/{m["slots_median"]} | {m["asleep_ticks"]} | {m["suspended_gaps_s"] or "无"} |')
    L += ["", "RPC 按方法：", ""]
    for name, m in meter_rows:
        if m.get("rpc_by_method"):
            L.append(f'- {name}：`{json.dumps(m["rpc_by_method"], ensure_ascii=False)}`')
    L += ["", "App 事件（scene / idle_sleep 等）：", ""]
    for name, m in meter_rows:
        if m.get("events"):
            L.append(f'- {name}：' + "；".join(m["events"][-12:]))

    L += ["", "## xctrace（按列名关键词挑的列；全部列见 xctrace-<场景>.json）", ""]
    if cols:
        show = cols[:24]
        L.append("| 场景 | " + " | ".join(f"{s}.{m}" for s, m in show) + " |")
        L.append("|---" * (len(show) + 1) + "|")
        for name, stats in xt_all.items():
            cells = []
            for s, m in show:
                v = stats.get(s, {}).get(m, {})
                a, p = v.get("all"), v.get("app")
                cells.append(f"{a if a is not None else '–'}" + (f" (App {p})" if p is not None else ""))
            L.append(f"| {name} | " + " | ".join(cells) + " |")
        if len(cols) > 24:
            L.append(f"\n（还有 {len(cols) - 24} 列在 xctrace.csv）")
    else:
        L.append("没有导出到带关键词的数值列 —— 看 traces/*.export/toc.xml 里有哪些表，必要时在 Instruments 里截图。")
    L += ["", "表名清单：", ""]
    for name, stats in xt_all.items():
        L.append(f"- {name}：{', '.join(stats.keys()) or '（无）'}")
    (ROOT / "summary.md").write_text("\n".join(L) + "\n")
    print((ROOT / "summary.md").read_text())
    return 0


if __name__ == "__main__":
    sys.exit(main())
