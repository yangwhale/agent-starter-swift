#!/usr/bin/env python3
"""LiveKit 字节流吞吐实测：发送端 → 自建 SFU（lk-hk）→ 接收端。

两个参与者 A / B 进同一个**独立测试房间**（默认 cc-bytestream-bench-<时间>），
两个方向各发 1 / 10 / 50 MB，每种 3 次，记录：

- 总耗时：发送方从 stream_bytes() 开始，到收到接收方「读完 + sha256 算完」的
  回执为止（含一次回执的单程延迟，几十 ms 量级）
- 写完耗时：发送方 aclose() 返回的时刻（看 SDK 有没有在本地缓冲）
- 吞吐 MB/s（MB = 10^6 字节）、sha256 是否一致
- 两端进程 CPU 峰值（psutil 每 0.2 s 采一次，可 >100%，Rust 内核是多线程）
  和 RSS 峰值

用法见同目录 README.md。角色：
  run   —— 驱动方，读 Firestore config/livekit 签票，自己当 A，并拉起 B
           （--peer local：本机子进程；--peer ssh:<host>：远端机器）
  peer  —— 被拉起的 B，从 stdin 读一行 JSON {url, token}，不碰 Firestore
"""

from __future__ import annotations

import argparse
import asyncio
import hashlib
import json
import os
import shlex
import statistics
import subprocess
import sys
import time
import tracemalloc

import psutil
from livekit import rtc

TOPIC = "bench.bytes"
CTRL = "bench.ctrl"
MB = 1_000_000


# ── 资源采样 ──────────────────────────────────────────────────────────

class Sampler:
    """在一次传输期间采本进程 CPU% 和 RSS 峰值。"""

    def __init__(self, interval: float = 0.2):
        self.p = psutil.Process()
        self.interval = interval
        self.cpu_peak = 0.0
        self.rss_peak = 0
        self._task: asyncio.Task | None = None

    async def _loop(self):
        self.p.cpu_percent(None)
        while True:
            await asyncio.sleep(self.interval)
            self.cpu_peak = max(self.cpu_peak, self.p.cpu_percent(None))
            self.rss_peak = max(self.rss_peak, self.p.memory_info().rss)

    def start(self):
        self.rss_peak = self.p.memory_info().rss
        self._task = asyncio.create_task(self._loop())

    async def stop(self) -> dict:
        if self._task:
            self._task.cancel()
            try:
                await self._task
            except asyncio.CancelledError:
                pass
        self.rss_peak = max(self.rss_peak, self.p.memory_info().rss)
        return {"cpu_peak": round(self.cpu_peak, 1), "rss_peak_mb": round(self.rss_peak / MB, 1)}


# ── 参与者：两端共用 ───────────────────────────────────────────────────

class Node:
    def __init__(self, room: rtc.Room, other: str):
        self.room = room
        self.other = other
        self.acks: dict[str, asyncio.Future] = {}
        self.results: dict[str, asyncio.Future] = {}
        self.payloads: dict[int, tuple[bytes, str]] = {}
        self.done = asyncio.Event()
        room.register_byte_stream_handler(TOPIC, self._on_stream)
        room.on("data_received", self._on_data)
        # 对方走了也退出：只靠 "bye" 包不保险（远端 SDK 1.3.0 那次 B 没收到 bye，
        # ssh 断了它还留在 glinux 上）
        room.on("participant_disconnected",
                lambda p: self.done.set() if p.identity == self.other else None)

    def payload(self, size: int) -> tuple[bytes, str]:
        if size not in self.payloads:
            data = os.urandom(size)  # 随机字节：DEFLATE 压不动，测的是真实字节量
            self.payloads[size] = (data, hashlib.sha256(data).hexdigest())
        return self.payloads[size]

    async def _ctrl(self, msg: dict):
        await self.room.local_participant.publish_data(
            json.dumps(msg), reliable=True, destination_identities=[self.other], topic=CTRL)

    # 接收方：读完算 sha，回执里带上接收端的 CPU / 内存峰值
    def _on_stream(self, reader: rtc.ByteStreamReader, sender: str):
        asyncio.create_task(self._recv(reader, sender))

    async def _recv(self, reader: rtc.ByteStreamReader, sender: str):
        s = Sampler()
        s.start()
        h = hashlib.sha256()
        n = 0
        t0 = time.monotonic()
        t_first = None
        err = None
        try:
            async for chunk in reader:
                if t_first is None:
                    t_first = time.monotonic()
                h.update(chunk)
                n += len(chunk)
        except Exception as e:  # 中途断流也要回执，免得发送方干等
            err = repr(e)
        res = await s.stop()
        if tracemalloc.is_tracing():  # 诊断：Python 堆里还活着多少（排除 RSS 高水位假象）
            import gc
            gc.collect()
            res["py_heap_mb"] = round(tracemalloc.get_traced_memory()[0] / MB, 1)
            # glibc 把空闲块还给系统后的 RSS：降回去＝分配器高水位，降不回去＝真泄漏
            import ctypes
            ctypes.CDLL("libc.so.6").malloc_trim(0)
            res["rss_after_trim_mb"] = round(psutil.Process().memory_info().rss / MB, 1)
        await self._ctrl({
            "t": "ack", "sid": reader.info.stream_id, "bytes": n, "sha": h.hexdigest(),
            "recv_s": round(time.monotonic() - t0, 3),
            "first_chunk_s": round((t_first or t0) - t0, 3), "err": err, **res,
        })

    def _on_data(self, pkt: rtc.DataPacket):
        if pkt.topic != CTRL:
            return
        msg = json.loads(pkt.data)
        t = msg.get("t")
        if t == "ack" and msg["sid"] in self.acks:
            self.acks[msg["sid"]].set_result(msg)
        elif t == "result" and msg["sid"] in self.results:
            self.results[msg["sid"]].set_result(msg)
        elif t == "send":  # 驱动方让我（B）发一次
            asyncio.create_task(self._send_and_report(msg["size"], msg["sid"], msg["timeout"]))
        elif t == "bye":
            self.done.set()

    async def send(self, size: int, sid: str, timeout: float) -> dict:
        data, sha = self.payload(size)
        fut = asyncio.get_running_loop().create_future()
        self.acks[sid] = fut
        s = Sampler()
        s.start()
        t0 = time.monotonic()
        err = None
        t_write = None
        try:
            w = await self.room.local_participant.stream_bytes(
                name=f"{sid}.bin", total_size=size, mime_type="application/octet-stream",
                stream_id=sid, destination_identities=[self.other], topic=TOPIC)
            # 照 send_file 的习惯一次喂一块；write() 内部再按 15000 字节切
            step = 1 << 20
            for i in range(0, size, step):
                await w.write(data[i:i + step])
            await w.aclose()
            t_write = time.monotonic() - t0
            ack = await asyncio.wait_for(fut, timeout)
        except Exception as e:
            ack = {}
            err = repr(e)
        total = time.monotonic() - t0
        res = await s.stop()
        self.acks.pop(sid, None)
        return {
            "sid": sid, "size": size, "total_s": round(total, 3),
            "write_s": round(t_write, 3) if t_write is not None else None,
            "mbps": round(size / MB / total, 2) if not err else None,
            "ok": (not err) and ack.get("sha") == sha and ack.get("bytes") == size,
            "err": err or ack.get("err"),
            "send": res,
            "recv": {k: ack.get(k) for k in ("cpu_peak", "rss_peak_mb", "recv_s", "first_chunk_s",
                                             "py_heap_mb", "rss_after_trim_mb") if k in ack},
        }

    async def _send_and_report(self, size: int, sid: str, timeout: float):
        r = await self.send(size, sid, timeout)
        await self._ctrl({"t": "result", **r})


async def ice_path(room: rtc.Room) -> dict:
    """数据通道实际走哪条 ICE 路径（选中的候选对）。只回协议和类型，地址另行打到 stderr。"""
    out = {}
    try:
        st = await room.get_rtc_stats()
    except Exception as e:
        return {"err": type(e).__name__}
    for side, lst in (("pub", st.publisher_stats), ("sub", st.subscriber_stats)):
        cands, pairs = {}, []
        for x in lst:
            k = x.WhichOneof("stats")
            if k in ("local_candidate", "remote_candidate"):
                c = getattr(x, k)
                cands[c.rtc.id] = c.candidate
            elif k == "candidate_pair":
                pairs.append(x.candidate_pair.candidate_pair)
        best = max((p for p in pairs if p.nominated), default=None,
                   key=lambda p: p.bytes_sent + p.bytes_received)
        if best is None:
            continue
        loc, rem = cands.get(best.local_candidate_id), cands.get(best.remote_candidate_id)
        from livekit.rtc._proto import stats_pb2
        tname = lambda c: stats_pb2.IceCandidateType.Name(c.candidate_type) if c else None  # noqa
        out[side] = {"proto": rem.protocol if rem else None,
                     "local_type": tname(loc), "remote_type": tname(rem)}
        if rem:
            print(f"# ice {side}: {rem.protocol} -> {rem.address}:{rem.port}", file=sys.stderr)
    return out


async def connect(url: str, token: str) -> rtc.Room:
    room = rtc.Room()
    await room.connect(url, token, rtc.RoomOptions(auto_subscribe=False))
    return room


# ── peer（B） ─────────────────────────────────────────────────────────

async def peer_main():
    cfg = json.loads(sys.stdin.readline())
    if cfg.get("trace_heap"):
        tracemalloc.start()
    room = await connect(cfg["url"], cfg["token"])
    node = Node(room, cfg["other"])
    print(json.dumps({"peer": "ready", "identity": room.local_participant.identity}), flush=True)

    async def _ice(_d):
        return json.dumps(await ice_path(room))
    room.local_participant.register_rpc_method("bench.ice", _ice)
    # RTT 探针
    room.local_participant.register_rpc_method("bench.ping", lambda d: d.payload)
    try:
        await asyncio.wait_for(node.done.wait(), cfg.get("max_s", 1800))
    finally:
        await room.disconnect()
        print(json.dumps({"peer": "bye"}), flush=True)


# ── run（A，驱动方） ──────────────────────────────────────────────────

def load_lk_config() -> dict:
    sys.path.insert(0, os.path.expanduser("~/CloseCrab"))
    from closecrab.constants import FIRESTORE_PROJECT, FIRESTORE_DATABASE  # noqa
    from google.cloud import firestore
    db = firestore.Client(project=FIRESTORE_PROJECT, database=FIRESTORE_DATABASE)
    return db.collection("config").document("livekit").get().to_dict() or {}


def mint(cfg: dict, room: str, identity: str) -> str:
    from livekit import api
    return (api.AccessToken(cfg["api_key"], cfg["api_secret"])
            .with_identity(identity).with_name(identity)
            .with_grants(api.VideoGrants(room_join=True, room=room, can_publish=True,
                                         can_subscribe=True, can_publish_data=True))
            .with_ttl(__import__("datetime").timedelta(hours=2))
            .to_jwt())


async def run_main(a):
    if a.chunk:
        from livekit.rtc import data_stream
        data_stream.STREAM_CHUNK_SIZE = a.chunk
    cfg = load_lk_config()
    url = a.url or cfg["url"]
    room_name = a.room or f"cc-bytestream-bench-{time.strftime('%Y%m%d-%H%M%S')}"
    assert room_name.startswith("cc-bytestream-bench-"), "只许进测试房间"
    id_a, id_b = "bench-a", "bench-b"
    sizes = [int(float(x) * MB) for x in a.sizes.split(",")]

    if a.peer == "local":
        cmd = [sys.executable, os.path.abspath(__file__), "peer"]
    else:
        host = a.peer.split(":", 1)[1]
        remote = f"{a.remote_python} {a.remote_script} peer"
        cmd = ["ssh", "-o", "ConnectTimeout=15", host, remote]
    proc = await asyncio.create_subprocess_exec(
        *cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    proc.stdin.write((json.dumps({"url": a.peer_url or url, "token": mint(cfg, room_name, id_b),
                                  "other": id_a, "trace_heap": a.trace_heap}) + "\n").encode())
    await proc.stdin.drain()
    line = await asyncio.wait_for(proc.stdout.readline(), 60)
    print(f"# peer: {line.decode().strip()}", file=sys.stderr)

    room = await connect(url, mint(cfg, room_name, id_a))
    node = Node(room, id_b)
    try:
        for _ in range(100):
            if id_b in room.remote_participants:
                break
            await asyncio.sleep(0.1)
        rtts = []
        for i in range(5):
            t0 = time.monotonic()
            await room.local_participant.perform_rpc(destination_identity=id_b,
                                                     method="bench.ping", payload="x")
            rtts.append((time.monotonic() - t0) * 1000)
        await asyncio.sleep(1)  # 等两条 PeerConnection 都选定候选对
        try:
            ice_b = json.loads(await room.local_participant.perform_rpc(
                destination_identity=id_b, method="bench.ice", payload=""))
        except Exception as e:
            ice_b = {"err": type(e).__name__}
        meta = {"room": room_name, "url": url, "peer": a.peer,
                "peer_url": "same" if not a.peer_url else "custom",
                "ice_a": await ice_path(room), "ice_b": ice_b,
                "sdk": rtc.__version__,
                "rpc_rtt_ms_median": round(statistics.median(rtts), 1),
                "parallel": a.parallel, "chunk": a.chunk or 15000}
        print(json.dumps({"meta": meta}), flush=True)

        # 预热：两边各发一次 256 KB（数据通道建好、拥塞窗口热起来以前的数不算）
        for d in ("A->B", "B->A"):
            await one(node, d, 256_000, f"warm-{d[0]}", a.timeout)

        for size in sizes:
            for d in a.dirs.split(","):
                for r in range(a.reps):
                    sid = f"{d[0]}{d[-1]}-{size // MB}m-{r}-{int(time.time()*1000)}"
                    res = await one(node, d, size, sid, a.timeout, a.parallel)
                    res["dir"] = d
                    print(json.dumps(res), flush=True)
    finally:
        try:
            await node._ctrl({"t": "bye"})
        except Exception:
            pass
        await room.disconnect()
        try:
            await asyncio.wait_for(proc.wait(), 30)
        except asyncio.TimeoutError:
            proc.terminate()
            await proc.wait()
        if not a.keep_room:
            try:
                from livekit import api
                http = url.replace("wss://", "https://").replace("ws://", "http://").rstrip("/")
                async with api.LiveKitAPI(http, cfg["api_key"], cfg["api_secret"]) as lk:
                    await lk.room.delete_room(api.DeleteRoomRequest(room=room_name))
            except Exception as e:
                # 只打类型和状态码：异常 repr 里带着请求头的 JWT
                print(f"# delete_room 失败（空房间会自己超时关掉）: {type(e).__name__} "
                      f"{getattr(e, 'status', '')}", file=sys.stderr)


async def one(node: Node, d: str, size: int, sid: str, timeout: float,
              parallel: int = 1) -> dict:
    if d == "A->B" and parallel > 1:
        # 诊断用：把同样的总字节拆成 N 条并发流，看是不是单流串行瓶颈
        part = size // parallel
        t0 = time.monotonic()
        rs = await asyncio.gather(*(node.send(part, f"{sid}-p{i}", timeout)
                                    for i in range(parallel)))
        total = time.monotonic() - t0
        return {"sid": sid, "size": part * parallel, "parallel": parallel,
                "total_s": round(total, 3), "write_s": max(r["write_s"] or 0 for r in rs),
                "mbps": round(part * parallel / MB / total, 2),
                "ok": all(r["ok"] for r in rs), "err": next((r["err"] for r in rs if r["err"]), None),
                "send": {k: max(r["send"][k] for r in rs) for k in ("cpu_peak", "rss_peak_mb")},
                "recv": {k: max((r["recv"][k] or 0) for r in rs) for k in ("cpu_peak", "rss_peak_mb")}}
    if d == "A->B":
        return await node.send(size, sid, timeout)
    fut = asyncio.get_running_loop().create_future()
    node.results[sid] = fut
    await node._ctrl({"t": "send", "size": size, "sid": sid, "timeout": timeout})
    try:
        r = await asyncio.wait_for(fut, timeout + 30)
    finally:
        node.results.pop(sid, None)
    r.pop("t", None)
    return r


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--peer", default="local", help="local | ssh:<host>")
    r.add_argument("--sizes", default="1,10,50", help="MB，逗号分隔（MB = 10^6 字节）")
    r.add_argument("--reps", type=int, default=3)
    r.add_argument("--timeout", type=float, default=600, help="单次传输超时秒数")
    r.add_argument("--room", default="")
    r.add_argument("--url", default="", help="默认用 config/livekit.url")
    r.add_argument("--peer-url", default="",
                   help="B 用的信令地址（默认同 A）。B 放在 SFU 本机时填 ws://127.0.0.1:7880")
    r.add_argument("--keep-room", action="store_true")
    r.add_argument("--trace-heap", action="store_true",
                   help="诊断：B 端开 tracemalloc，回执里带 Python 堆大小")
    r.add_argument("--dirs", default="A->B,B->A", help="要测的方向")
    r.add_argument("--parallel", type=int, default=1,
                   help="诊断：A->B 时把总字节拆成 N 条并发流")
    r.add_argument("--chunk", type=int, default=0,
                   help="诊断：改 SDK 的 STREAM_CHUNK_SIZE（默认 15000，只影响 A 发出的流）。"
                        "只对 SDK ≤1.1.x 有效：1.3.0 起切块挪到 Rust 里，这个 Python 常量没人用")
    r.add_argument("--remote-python", default="/tmp/lkbench-venv/bin/python")
    r.add_argument("--remote-script", default="/tmp/lkbench/bench.py")
    sub.add_parser("peer")
    a = ap.parse_args()
    asyncio.run(run_main(a) if a.cmd == "run" else peer_main())


if __name__ == "__main__":
    main()
