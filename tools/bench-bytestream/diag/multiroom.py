"""同一个发送进程里开 N 个 Room 连接（N 个参与者），各自给一个独立接收进程发 size/N，看能否叠加。"""
import asyncio, json, os, sys, time, subprocess
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import bench
from livekit import rtc
N = int(sys.argv[1]); SIZE = int(float(sys.argv[2]) * 1e6)
async def main():
    cfg = bench.load_lk_config(); url = cfg["url"]; ts = time.strftime("%H%M%S")
    procs, nodes = [], []
    for i in range(N):
        room = f"cc-bytestream-bench-mr-{ts}-{i}"
        p = await asyncio.create_subprocess_exec(sys.executable, bench.__file__, "peer",
                stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        p.stdin.write((json.dumps({"url": url, "token": bench.mint(cfg, room, "bench-b"), "other": "bench-a"}) + "\n").encode())
        await p.stdin.drain(); await p.stdout.readline(); procs.append(p)
        r = await bench.connect(url, bench.mint(cfg, room, "bench-a")); nodes.append(bench.Node(r, "bench-b"))
    await asyncio.sleep(2)
    for n in nodes: await n.send(256_000, f"warm-{id(n)}", 60)
    for rep in range(2):
        t0 = time.monotonic()
        rs = await asyncio.gather(*(n.send(SIZE // N, f"mr-{rep}-{i}-{int(time.time()*1000)}", 600) for i, n in enumerate(nodes)))
        tot = time.monotonic() - t0
        print(json.dumps({"n_rooms_in_one_sender": N, "size": SIZE, "total_s": round(tot, 3),
              "write_s": max(r["write_s"] for r in rs), "mbps": round(SIZE / 1e6 / tot, 2),
              "ok": all(r["ok"] for r in rs), "per": [r["mbps"] for r in rs]}), flush=True)
    for n in nodes:
        await n._ctrl({"t": "bye"}); await n.room.disconnect()
    for p in procs: await asyncio.wait_for(p.wait(), 30)
asyncio.run(main())
