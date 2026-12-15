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
| `--chunk 60000` | 诊断：改 Python SDK 的 `STREAM_CHUNK_SIZE`（默认 15000），只影响 A 发出的流。**只对 1.1.x 有效**，1.3.0 起切块在 Rust 里、这个参数不起作用 |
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

## 2026-12-15 扩容后复测与并行机制

SFU 那台机器 15:37 HKT 从 2 个共享 vCPU 扩到 4 个专用 vCPU / 16 GB，HKT 15:49–16:13 复测。
SDK 仍是 1.3.0，数据通道仍是 UDP，全部 sha256 对上。livekit-server 没重启、没改配置。

| 文件 | 内容 |
|---|---|
| `1215-post-A-cctw.jsonl` / `1215-post-B-lkhk.jsonl` | A 组、B 组，参数同上一节 |
| `1215-post-par2-*.jsonl` / `1215-post-par4-*.jsonl` | 两对、四对 A 组同时跑，A→B 50 MB × 3 |
| `1215-post-A-single-extra.jsonl` | 之后零散补的单对 50 MB（看下行波动） |
| `1215-post-threads-*.txt` | 按线程采的 CPU（`diag/tsamp.py`，每 2–3 s 一行，`用户态+内核态`，单位是单核 %） |
| `1215-post-diag-fasthex.jsonl` | 诊断：挂 `diag/fasthex.so` 跑的单对 |
| `1215-post-diag-2rooms-1proc.jsonl` | 诊断：同一个发送进程开两个参与者（`diag/multiroom.py 2 50`） |

### 扩容前后对比（MB/s，均值）

| 项 | 扩容前 | 扩容后 | 变了没 |
|---|---|---|---|
| A 组 cc-tw 发 50 MB | 5.23 | 5.21（4.90–5.52） | 没变 |
| A 组 B→A 50 MB | 4.66 | 5.08（4.62–5.37） | 噪声内 |
| A 组 10 MB 两个方向 | 5.75 / 5.31 | 4.75 / 5.34 | 噪声内 |
| 发送方写完 50 MB（A、B 组都一样） | 8.2 s | 8.0 s | 没变，约 6.2 MB/s |
| **B 组 cc-tw 发、SFU 本机收 50 MB** | 2.01 | **2.51** | +25% |
| **B 组 SFU 本机发 50 MB** | 1.28 | **2.54** | 翻倍 |
| B 组 10 MB 两个方向 | 2.00 / 2.26 | 2.44 / 2.57 | +10–20% |
| 两对同时跑，合计 | 10.5 | 7.8（每对 3.6–4.3） | 没变快，见下「下行波动」 |
| 四对同时跑，合计 | 没测（扩容前两对已经吃到 133%/200%） | **约 17**（每对 3.7–4.7） | 新能力 |
| livekit-server CPU：一对 / 两对 / 四对 | 97% / 133%（共 200%） | 115–130% / 约 175% / 250–270%（共 400%） | 有余量了 |

**单对不快，是因为单对的瓶颈本来就不在 SFU 的 CPU 上**，扩容只帮了两件事：

1. **B 组**：SFU 本机那个测试进程原来跟 livekit-server 抢 2 个共享核，现在各有专用核，所以变快。但它仍卡在**单个线程**上（下一节），这台机器单核比 cc-tw 慢，所以 B 组还是只有 A 组的一半。
2. **并发总量**：四对合计约 17 MB/s 时 SFU 用到 250–270%，还没满。按这个比例粗算，每转发 1 MB/s 约耗 15% 个核，4 核的上限在 25 MB/s 左右（这是推算，没压到顶）。

### 瓶颈在哪：每个进程只有一个 libwebrtc 网络线程，而且大半时间在格式化调试日志

**按线程看 CPU**（`1215-post-threads-*.txt`）：

- 发送端（cc-tw）：发送期间 `network_thread` 一个线程稳定在 **88–100%**，其余 tokio 线程各不到 10%。
- SFU 本机的 B 进程：不管是收还是发，`network_thread` 都是 **91–99%**。
- livekit-server：负载摊在 7 个线程上，每个 10–20%，**没有哪个线程被打满**。
- 单对下行慢的那几次（发送方写完以后 SFU 还在往外送），SFU 总共只用 20–34%，接收端 `network_thread` 也只有 15–40%，**两头都不忙**。

**网络线程是全进程共用的**：rust-sdks 里 `LkRuntime::instance()` 是进程级单例，只建一个 `PeerConnectionFactory`（`livekit/src/rtc_engine/lk_runtime.rs` L76–96）。factory 只建一个 `network_thread`（`webrtc-sys/src/webrtc.cpp` L61–63）。同一个进程里不管开几个房间、几个参与者、几条流，SCTP 收发都挤在这一个线程上。

实测印证（`1215-post-diag-2rooms-1proc.jsonl`）：同一个发送进程开两个参与者，各发 25 MB，`network_thread` 仍是 93–96%。写完要 7.6–7.8 s，合计 5.8–6.0 MB/s，跟一个参与者发 50 MB 一样。**换成两个进程**（「两对」那一项），每对都能写到约 6 MB/s。

**这个线程在忙什么**：在 cc-tw 上用 `perf record -t <network_thread>` 采 4 s（16003 个样本，配合 libc6-dbg 符号）：

- **87% 在 libc**：`printf_positional` 31%、`__parse_one_specmb` 11%、`__printf_buffer` 10%……几乎全是 `vsnprintf`。
- liblivekit_ffi.so 本身只占 9%，内核 4%。

用 bpftrace 数格式串：4 s 内 `network_thread` 调了 **50 万次 `__vsnprintf_chk(" %02x")`**，外加 614 次 `"%02d:%02d:%02d.%03d"`。源头是这条链：

1. rust-sdks 把 libwebrtc 的日志接到 Rust 时，挂的是 **LS_VERBOSE** 级别：`webrtc::LogMessage::AddLogToStream(this, LS_VERBOSE)`（`webrtc-sys/src/webrtc.cpp` L152–164）。
2. dcsctp 建 socket 时，只要 `RTC_LOG_CHECK_LEVEL(LS_VERBOSE)` 为真，就装 `TextPcapPacketObserver`（libwebrtc `media/sctp/dcsctp_transport.cc` L219–222）。
3. 它对每个收发的 SCTP 包调 `Text2Pcap::DumpPacket`，**每个字节一次 `AppendFormat(" %02x")`**（`rtc_base/text2pcap.cc` L34–37；`net/dcsctp/public/text_pcap_packet_observer.cc`）。
4. 拼好的字符串再拷成 Rust `String`（`webrtc.cpp` L170–172），然后进 `log::log!(target: "libwebrtc", ...)`（`libwebrtc/src/native/peer_connection_factory.rs` L56–70）。Python 默认的日志级别把它滤掉，所以 stderr 里看不到，但格式化的开销已经花掉了。

**因果验证**（`1215-post-diag-fasthex.jsonl`）：写了一个只在本机测试进程里用的 LD_PRELOAD（`diag/fasthex.c`），只把 `" %02x"` 这一种格式换成手写的查表，其他调用原样交给 glibc。结果发送方写完 50 MB 从 7.3–8.1 s 降到 **5.2–5.6 s**，即 **6.2 → 9.6 MB/s（+55%）**。这时 `network_thread` 仍在 94%，因为字符串还在拼、还在拷给 Rust。所以如果上游直接不装这个 observer，收益应该更大（推论，没测）。

结论：**单对上行约 6 MB/s 的天花板是发送进程的 libwebrtc 网络线程**，它被逐包十六进制转储占掉了大部分 CPU。不是 SFU，不是公网入口，也不是 Python ↔ Rust 的 FFI 拷贝（tokio 线程和 Python 主线程都不忙）。

### 下行波动：没钉死

单对 50 MB 的总耗时波动很大。15:49 那轮 A 组稳定在 5.2 MB/s，15:56–16:06 补的几次是 1.2–4.6 MB/s（`1215-post-A-single-extra.jsonl`），但发送方写完一直是 7.2–8.1 s。也就是说，**慢的是 SFU → cc-tw 这一跳**。

慢的时候，SFU 和接收端的 CPU 都不忙（见上），所以不是 CPU。剩下的嫌疑是这一跳上 SFU 侧 pion/sctp 的拥塞控制：丢一次包窗口减半，之后每个 RTT 只加回一个 MTU（1191 B），在约 30 ms 的 RTT 下恢复很慢。

但这一点**没有直接证据**：

- 两台机器 UDP 收包缓冲区满导致的丢包（`UdpRcvbufErrors`）在单对时只有 0–159 个，两对时是 0。
- 用两端 UDP 计数相减估丢包，被别的流量淹没了。
- pion 的重传和超时计数要开 debug 日志才看得到，而这次不能改 SFU 的配置。

「两对合计」比扩容前少（7.8 对 10.5），也是这个下行波动造成的：两对时每对写完仍是 8.3–9.0 s，慢在下行。

### 字节流在链路上怎么走（附出处）

版本：python-sdks `rtc-v1.3.0`（它带的 rust-sdks 提交是 `c0de3bc4`）、libwebrtc `webrtc-sdk/webrtc@m150_release`（分支，行号会漂）、livekit `v1.13.6`（pion/sctp v1.11.1，pion/webrtc 换成了 `livekit/webrtc-pion v4.2.18-warp.1`）。

**客户端**

- **连接**：默认只有 **1 个 PeerConnection**（`RoomOptions.single_peer_connection` 默认为 true，`livekit/src/room/mod.rs`）。我们 `meta.ice_*` 里只有 `pub` 一侧，也印证了这一点。
- **数据通道**：上面建 3 条（`rtc_session.rs` L776–813）：`_reliable`（有序、无限重传）、`_lossy`（无序、0 重传）、`_data_track`。**字节流的 header / chunk / trailer 全走 `_reliable`**（`livekit-data-stream/src/outgoing/raw_stream.rs`）。
- **分块**：
  - 1.3.0 里 Python 的 `write()` 把整段 bytes 原样交给 FFI（`data_stream.py` L614–623）。`STREAM_CHUNK_SIZE` 已经没有任何地方引用，`bench.py --chunk` 因此失效。1.1.8 是 Python 自己切块，所以 12-14 那几组 chunk 诊断在 1.1.8 下是有效的。
  - 真正切块在 Rust：每块 15000 字节（`livekit-data-stream/src/outgoing/constants.rs` L17）。每块封成一个 `DataPacket`，调一次 `dc.send()`，即一条 SCTP 消息，上限是 `min(对端 max-message-size, 64000)`。
  - SCTP 再把每条消息切成若干个包，每包最多 1191 B（dcsctp `kMaxSafeMTUSize`），一块大约 13 个包。
- **多条流同时发**：每个 writer 一把 asyncio 锁，互不阻塞。但每次 write 都 `await` FFI 回调。整个房间只有**一个**发送任务 `outgoing_data_stream_task`，先进先出、逐包 `publish_data().await`（`livekit/src/room/mod.rs` L2562–2593）。所以多条流是**按块交织**进同一条串行队列、同一条 `_reliable`、同一个 SCTP 连接、同一个拥塞窗口，**不会多出任何并行度**。
- **背压**：`publish_data` 把包交给 libwebrtc（`dc.send()` 返回）就算完成，不等对端确认。本地最多允许约 2 MiB 尚未发出（`INITIAL_BUFFERED_AMOUNT_LOW_THRESHOLD`，`rtc_session.rs` L94、L1239–1347）。这一层不是瓶颈。

**SFU**

- **收包**：每条 data channel 起一个读 goroutine 循环 `ReadDataChannel`，缓冲 65535（`pkg/rtc/transport.go` L94、L952–970）。
- **转发**：在同一个 goroutine 里同步完成反序列化，再进 `BroadcastDataPacketForRoom`（`pkg/rtc/room.go`）。这里只序列化一次，然后**对每个接收方各写一次**。接收方少于 4 个时就在当前 goroutine 里串行写（`dataForwardLoadBalanceThreshold = 4`，`room.go` L58、L2175）。
- **写**：可靠写设 50 ms 写超时（`pkg/sfu/datachannel/datachannel_writer.go` L15、L78–93）。默认没配 `datachannel_slow_threshold`，所以不限速、不丢包，也不按缓冲量控制。
- **每个连接的 goroutine**：pion/sctp 每个连接一个 `readLoop` 加一个 `writeLoop`，接收窗口默认 1 MiB（pion/sctp `association.go`）。
- **小结**：转发是按「参与者 × 数据通道」各一个 goroutine，不是全房间单线程，也不是全进程单线程。实测上，livekit-server 的负载摊在多个线程上，与此一致。

**官方文档**：

- Byte streams 页说多条流可以并发写、并发读，「chunks are generally smaller than 15kB」（https://docs.livekit.io/transport/data/byte-streams）。
- Data packets 页建议可靠包不超过约 15 KiB（https://docs.livekit.io/transport/data/packets）。
- **两页都没给吞吐数字**。

### 想让单个大文件更快，有哪些办法

| 办法 | 预期收益 | 代价 / 风险 |
|---|---|---|
| 同一进程里拆多条流 / 多个参与者 | **0**（实测） | — |
| 加大分块 | 约 0。开销按 SCTP 包（1191 B）算，与块大小无关（推论）；而且 1.3.0 的块大小是 Rust 常量，改不了 | 要自己编 SDK |
| 换 ICE-TCP（7881） | 预计 ≤0。同一套 DTLS/SCTP、同一个网络线程，还多一层 TCP 队头阻塞（推论，没测） | 无 |
| 上游去掉逐包转储（rust-sdks 按日志级别挂 sink，或不装 `TextPcapPacketObserver`） | 上行 +55% 是**下限**（只修掉 printf 那部分的实测），完全不装应该更多 | 要等上游修，或者自己编 FFI；Swift 端是另一套 WebRTC 构建，不受影响也不受益 |
| 拆成 N 个**进程**、各开一个参与者并行发，接收端再拼起来 | 上行约 N 倍，直到碰上 SFU CPU（4 核约 25 MB/s，推算）或下行那一跳 | 两端都要多身份进房、分片、重组、校验、重传，App 侧尤其重；房间里多出很多参与者 |
| GCS 签名 URL（App 直接 PUT 到桶、bot 去拉，或者反过来） | 不受 SFU、SDK 网络线程限制，取决于手机上行和桶的区域 | 要签名服务、桶生命周期和权限，App 要写 HTTP 上传；文件离开 LiveKit 通道 |

**建议**：第一期维持「50 MB 上限、只走字节流」，不做并行。

- 单对实测上行约 6 MB/s，50 MB 写完约 8 s。下行好的时候总共约 10 s，最差的一次 42 s（1.2 MB/s）。第一期配上进度条可以接受。
- 多流、多参与者拆分在同一进程里实测无效，多进程拆分的复杂度跟收益不成比例。
- 值得做的两件事：
  1. 给 rust-sdks 提 issue，说明逐包 `Text2Pcap` 转储吃掉网络线程。零成本，修好后 bot 侧直接 +55% 以上。
  2. 以后要放宽到 50 MB 以上（比如视频），直接上 GCS 签名 URL，不要在 WebRTC 上硬挤。
- 另外注意，真实链路的另一端是 App（Swift SDK），它的上行没测过，这次的数只代表 bot 侧（Python）。

### 诊断工具（`diag/`）

- `tsamp.py label=pid ... [--int 2] [--dur 30]`：读 `/proc/<pid>/task/*/stat` 按线程打 CPU。看 livekit-server 要 sudo。
- `fasthex.c`：`gcc -O2 -shared -fPIC -o fasthex.so fasthex.c -ldl`，再 `LD_PRELOAD=.../fasthex.so python3 bench.py run ...`。**只用于本机测试进程的诊断，不要用在 bot 上**。
- `multiroom.py N SIZE_MB`：一个发送进程开 N 个参与者（各进各的测试房间），每个参与者发给一个独立的接收进程。
- 线程级 perf：`sudo perf record -t <network_thread 的 TID> -- sleep 4`。libc 没带符号，要 `apt-get download libc6-dbg` 解开后按 build-id 对上。
- 数格式串：`sudo bpftrace -e 'uprobe:/lib/x86_64-linux-gnu/libc.so.6:__vsnprintf_chk /pid == PID/ { @[comm, str(arg4, 80)] = count(); }'`。

另外：SFU 配置里 `room.empty_timeout` 设成了 10 年（常驻 bot 房间），所以**测试房间不会自己关**，测完必须按「用完清理」删掉。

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
