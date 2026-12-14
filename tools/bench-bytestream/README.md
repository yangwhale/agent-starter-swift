# LiveKit 字节流吞吐实测

给「App 收发图片和文件」第一期定文件上限用（设计文档 `docs/attachments-design.md` §5 第 0 步）。
链路和线上一致：参与者 A → 自建 SFU（lk-hk，`config/livekit.url`）→ 参与者 B，
数据走 WebRTC 数据通道（UDP 经 NLB），不是本机回环。

## 怎么跑

前提：cc-tw 上有 `livekit==1.1.8`、`livekit-api`、`psutil`，能读 Firestore（凭据从
`config/livekit` 读，读法同 `closecrab/voice/livekit_out.py`）。

```bash
# 基线：A、B 都在 cc-tw（B 是本机子进程）
python3 tools/bench-bytestream/bench.py run --peer local > local.jsonl

# B 放到另一台机器（这里是 glinux）。远端先装好 venv、拷脚本：
ssh glinux 'python3 -m venv /tmp/lkbench-venv && /tmp/lkbench-venv/bin/pip install -q livekit==1.1.8 psutil && mkdir -p /tmp/lkbench'
ssh glinux 'cat > /tmp/lkbench/bench.py' < tools/bench-bytestream/bench.py
python3 tools/bench-bytestream/bench.py run --peer ssh:glinux > glinux.jsonl
```

默认：两个方向（A→B、B→A）× 1 / 10 / 50 MB × 每种 3 次，正式测之前两边各发一次 256 KB 预热。
每次进一个新房间 `cc-bytestream-bench-<时间>`（脚本里断言了前缀，进不了 bot 的房间），
跑完断开、B 进程退出。B 的 token 由驱动方签好经 stdin 传过去，远端不需要 Firestore 权限。

常用参数：

| 参数 | 用途 |
|---|---|
| `--sizes 100` `--reps 1` `--dirs 'A->B'` | 改大小（MB = 10^6 字节）、次数、方向 |
| `--parallel 4` | 诊断：A→B 把同样的总字节拆成 4 条并发流 |
| `--chunk 60000` | 诊断：改 Python SDK 的 `STREAM_CHUNK_SIZE`（默认 15000），只影响 A 发出的流 |
| `--trace-heap` | 诊断：B 端开 tracemalloc，回执里带 Python 堆大小和 `malloc_trim` 后的 RSS |
| `--remote-python` | 远端用哪个 Python（比如另一个装了新版 SDK 的 venv） |

## 输出（每行一个 JSON）

- `total_s`：发送方从 `stream_bytes()` 开始，到收到接收方「读完＋sha256 算完」的回执为止
- `write_s`：发送方 `aclose()` 返回的时刻。比 `total_s` 小几秒＝SDK 在本地缓冲了这部分
- `mbps`：MB/s（10^6 字节）；`ok`：字节数和 sha256 都对上
- `send` / `recv`：两端进程的 CPU 峰值（psutil 每 0.2 s 采一次，可以超过 100%）和 RSS 峰值。
  **RSS 含测试自己放在内存里的随机负载**（发送端每种大小留一份），而且是同一进程连续几次累加的

`results/` 是 2026-12-14 那轮的原始输出，结论见设计文档 §5 第 0 步。

## 用完清理

脚本自己会断开、等 B 退出。确认没有残留：

```bash
pgrep -af '^python3 .*[b]ench.py'          # 本机
ssh glinux "pgrep -af '[b]ench.py peer'"   # 远端
```

空房间由 SFU 自己超时关掉（`DeleteRoom` 经 GCLB `/native/lk` 走不通，回 404，脚本只打一行提示）。
