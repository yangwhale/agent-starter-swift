# LiveKit 字节流吞吐实测

给「App 收发图片和文件」第一期定文件上限用（设计文档 `docs/attachments-design.md` §5 第 0 步）。
链路和线上一致：参与者 A → 自建 SFU（lk-hk，`config/livekit.url`）→ 参与者 B，
数据走 WebRTC 数据通道（UDP 经 NLB），不是本机回环。

## 怎么跑

前提：cc-tw 上有 `livekit`（12-14 那轮 1.1.8，12-15 那轮 1.3.0）、`livekit-api`、`psutil`，能读 Firestore（凭据从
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
| `--remote-python` | 远端用哪个 Python（比如另一个装了新版 SDK 的 venv）；可以带前缀，如 `"nice -n 19 /tmp/lkbench-venv/bin/python"` |
| `--peer-url` | B 用的信令地址（默认同 A）。B 放在 SFU 本机时填本机回环的 7880 端口 |

`meta` 行里的 `ice_a` / `ice_b` 是两端数据通道实际选中的候选对（协议＋类型，地址只打到 stderr），
用来确认走的是 UDP 而不是 TCP 回落。

## 输出（每行一个 JSON）

- `total_s`：发送方从 `stream_bytes()` 开始，到收到接收方「读完＋sha256 算完」的回执为止
- `write_s`：发送方 `aclose()` 返回的时刻。比 `total_s` 小几秒＝SDK 在本地缓冲了这部分
- `mbps`：MB/s（10^6 字节）；`ok`：字节数和 sha256 都对上
- `send` / `recv`：两端进程的 CPU 峰值（psutil 每 0.2 s 采一次，可以超过 100%）和 RSS 峰值。
  **RSS 含测试自己放在内存里的随机负载**（发送端每种大小留一份），而且是同一进程连续几次累加的

`results/` 里不带日期前缀的是 2026-12-14 那轮，`1215-*` 是 2026-12-15 那轮，结论见设计文档 §5 第 0 步和下面一节。

## 2026-12-15 复测：SDK 1.3.0，分段量 cc-tw ↔ SFU

| 组 | 链路 | 文件 |
|---|---|---|
| A | cc-tw ↔ 公网入口 ↔ SFU ↔ 公网入口 ↔ cc-tw（两个参与者都在 cc-tw，两段） | `1215-A-cctw.jsonl` |
| B | cc-tw ↔ 公网入口 ↔ SFU ↔ 本机回环 ↔ SFU 所在机器上的 B（只有一段走网络） | `1215-B-lkhk.jsonl` |
| 补测 | A 组的两对参与者同时跑（两个房间），只测 A→B 50 MB | `1215-dual1.jsonl` / `1215-dual2.jsonl` |

两端 SDK 都是 1.3.0，数据通道都是 UDP（cc-tw 侧选中 srflx→host，SFU 本机那侧 host→prflx）。36 / 36 次 sha256 全对。

| 方向 | 大小 | A 组 总耗时 / MB/s（均值，范围） | B 组 总耗时 / MB/s | B 组发送方写完 |
|---|---|---|---|---|
| cc-tw 发 | 1 MB | 0.25 s / 3.99（3.38–4.33） | 0.89 s / 1.28（0.78–1.89） | 0.16 s |
| SFU 侧发 | 1 MB | 0.21 s / 4.68（4.59–4.75） | 0.46 s / 2.19（2.14–2.26） | 0.43 s |
| cc-tw 发 | 10 MB | 1.74 s / 5.75（5.64–5.80） | 5.01 s / 2.00（1.99–2.00） | 1.38 s |
| SFU 侧发 | 10 MB | 1.91 s / 5.31（4.48–5.78） | 4.42 s / 2.26 | 4.40 s |
| cc-tw 发 | **50 MB** | **9.59 s / 5.23**（4.97–5.54） | 24.9 s / 2.01（2.00–2.02） | **8.16 s** |
| SFU 侧发 | **50 MB** | **11.1 s / 4.66**（3.54–5.47） | 41.1 s / 1.28（1.05–1.69） | 39.9 s |

A 组「SFU 侧发」指 B→A，两端仍都在 cc-tw。CPU 峰值：A 组发送端 ≤ 144%、接收端 ≤ 190%（12-14 用 1.1.8 时发送端约 200%）。
同一进程连收 3 次 50 MB，接收端 RSS 稳在 84 MB（1.1.8 是每次涨 50 MB），**1.3.0 没有收字节流的泄漏**。

怎么读：

- **B 组反而慢，限速的是 SFU 那台机器自己**：它是 2 个共享 vCPU 的小机型，B 的进程吃到 160–170% CPU，整机空闲多次到 0；
  从那台机器发出去更慢（1.1–2.3 MB/s）。cc-tw 发、那台收时稳定在 2.00 MB/s，平得像限速器，具体原因没钉死。所以 **B 组的总吞吐量不出公网入口这一段**。
- **能量出这一段的是「发送方写完」那一列**：cc-tw 发 50 MB，B 组和 A 组都是 8.2 s 写完（约 6.1 MB/s），跟接收端快慢无关 ——
  接收端慢的那部分由 SFU 先收下、在内存里缓着（B 组期间 SFU 的 RSS 从 189 MB 涨到 236 MB）。
  也就是说 **cc-tw → 公网入口 → SFU 这一段单条连接约 6 MB/s，卡在发送方 SDK，不在网络**。
  （`aclose()` 返回时 SDK 发送缓冲里可能还剩一点没发完，所以 6.1 是下限附近的估计，不是精确值。）
- **两对同时跑各自 5.0–5.7 MB/s，合计约 10.5 MB/s 进、10.5 MB/s 出**，单条也没变慢，公网入口这一段至少扛得住这么多。
- **下一个天花板是 SFU 的 CPU**：一对传输时 livekit-server 约 97%，两对约 133%（机器一共 200%）。

### 复跑

```bash
# A 组
python3 tools/bench-bytestream/bench.py run --peer local > 1215-A-cctw.jsonl

# B 组：SFU 那台机器没有 ensurepip，也不要动系统 Python，只在 /tmp 建 venv
ssh lk-hk 'python3 -m venv --without-pip /tmp/lkbench-venv && mkdir -p /tmp/lkbench \
  && curl -sS -o /tmp/lkbench/get-pip.py https://bootstrap.pypa.io/get-pip.py \
  && /tmp/lkbench-venv/bin/python /tmp/lkbench/get-pip.py -q \
  && /tmp/lkbench-venv/bin/pip install -q livekit==1.3.0 psutil'
ssh lk-hk 'cat > /tmp/lkbench/bench.py' < tools/bench-bytestream/bench.py
python3 tools/bench-bytestream/bench.py run --peer ssh:lk-hk --peer-url ws://127.0.0.1:7880 \
  --remote-python "nice -n 19 /tmp/lkbench-venv/bin/python" > 1215-B-lkhk.jsonl
ssh lk-hk 'rm -rf /tmp/lkbench /tmp/lkbench-venv'
```

B 组跑之前先看一眼那台机器的负载和在线房间；`nice -n 19` 是让 SFU 优先拿 CPU。跑的时候用 `top -b -d 1 -p <livekit-server 的 PID>` 盯着。

## 用完清理

脚本自己会断开、等 B 退出。确认没有残留：

```bash
pgrep -af '^python3 .*[b]ench.py'          # 本机
ssh glinux "pgrep -af '[b]ench.py peer'"   # 远端（B 组换成 lk-hk）
```

`DeleteRoom` 经 GCLB `/native/lk` 走不通（回 404，脚本只打一行提示），**而且空房间不会自己关**：
12-14 那轮的十几个测试房间 12-15 还在房间列表里。要清就在 SFU 那台机器上调本机的
`http://127.0.0.1:7880/twirp/livekit.RoomService/DeleteRoom`（token 要 `roomList` + `roomCreate` 权限，
在 cc-tw 签好经 stdin 传过去，别放命令行），只删 `cc-bytestream-bench-` 前缀、在线人数为 0 的。
