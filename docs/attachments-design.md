# CloseCrab App · 收发图片和文件设计（对标飞书）

> 设计稿，只写文档、没改代码 · 2026-12-14 · 给 Chris 审，审完才动手
> HTML 版（带链路图）：https://cc.higcp.com/pages/app-attachments-design-20261214-164147.html
> 任务原话（Chris 12-14 16:31 HKT）：「你得能发图片、发文件，对标飞书的这个功能。」

## 一句话

**第一期**：手机和 Mac 都能把照片（相册 / 拍照 / 粘贴 / 拖拽）和任意文件（≤ 50 MB）发给 bot。bot 用一个新标签 `<send-file>` 把图和文件发回来。聊天里显示缩略图和文件卡片，点开能全屏看、用 Quick Look 预览、保存、分享。换一台设备、断线补拉之后照样能看。两个方向都走**现有的 LiveKit 字节流**，不引入 GCS。

服务端照抄已经在线上跑的两套做法：按住说话的 `cc.voice` 上行，历史音频的 `cc.audio` 按需取回。App 侧照抄 `CCVoiceNote` / `CCHistoryAudio` 的结构。新东西只有三样：

- 一个附件仓库（服务端落盘、按 id 取）
- 一个带回执的「发出这条消息」RPC `cc.post`
- 影子行上多一个 `atts` 字段

---

## 0. 现状调研（都是读代码 / 实测得来的）

### 0.1 飞书 channel 怎么收图和文件（`closecrab/channels/feishu.py`）

| 飞书消息类型 | 服务端做什么 | 拼给 bot 的正文 | 代码 |
|---|---|---|---|
| `image`（单发一张图） | `_download_attachment` 下载 → **Pillow 转 JPEG q95** → 存 `/tmp/feishu_*.jpg` | `[Attached file: <image_key>.jpg (saved at /tmp/feishu_xxx.jpg)]`。注意写的是 **file** 不是 image | 3750–3769, 5352–5424 |
| `file` / `media` | 同上，原样落盘（不转码） | `[Attached file: 名 (saved at 路径)]`；音视频且后端不吃原生音频时再追加 `[NOTE: …]` | 同上 |
| `post`（富文本，图文混排） | 逐个 `image_key` 下载转 JPEG | 文字段落 + 每张图一行 `[Attached image: 名 (saved at 路径)]` | 3771–3829 |
| `audio` | 后端吃原生音频就当附件，否则走 STT | 附件行或转写文字 | 3722–3748 |

- bot 拿到路径后用 **Read 工具**读图。Claude Code 的 Read 工具原生支持 PNG / JPG 等图片和 PDF（见 Claude Code 工具说明）。
- **`/tmp/feishu_*` 没有清理逻辑**（代码里只在 `prefix=` 处出现）。实测本机 `/tmp/feishu_*` 有 113 个文件、共 48 MB，最老的一个 jpg 是 12-07 的，推测是系统 tmp 清理或重启时清掉的。
- **飞书方向 bot 发不了图和文件**。feishu.py 里没有调过 `im/v1/images`，也没有发过 `msg_type=image/file`。唯一的上传是语音（`file_type=opus`，`_tts_and_send_one`）。bot 目前只能通过 CC Pages 链接或 Discord 脚本（`send-to-discord.sh` 带图）往外给东西。

### 0.2 bot 往外发东西的标签

`main.py:263-278` 只给 feishu / lark / discord 注入了 `<voice-file>/abs/path.ogg</voice-file>`，解析在 `core/speech.py:70 extract_voice_file`（**只取第一个**，正则要求绝对路径）。LiveKit 那边 `voice/livekit_io.py:146` 只把它剥掉、不处理。**没有发图或发文件的标签**。

### 0.3 隐私漏洞（现在就存在）

飞书私聊里主人发的图会同步到 App：`feishu.py:4268` 把 `display_text = raw_content` 交给 `LiveKitChannel.show_user_message`，这一行**原样进 app_chat 影子**。也就是说 `/tmp/feishu_xxx.jpg` 这个服务器路径会：

- 写进 Firestore `bots/{bot}/app_chat/{room}/lines`
- 经 `lk.transcription` 发给 App

App 提交 7941f27（`CCChatText.attachments`）只是**显示**时把它换成「[图片]」，拷贝出来的仍是原文。本设计顺手把这个口子从服务端堵上（§3.4）。

### 0.4 语音链路用的是什么 LiveKit 机制（可以直接复用）

| 方向 | 机制 | topic | 上限 | 代码 |
|---|---|---|---|---|
| App → bot 录音 | **字节流** `localParticipant.sendFile(url, options: StreamByteOptions(topic:destinationIdentities:id:mimeType:name:))`；字节流 id ＝ clip id | `cc.voice` | 服务端 512 B – 5 MB，超了**读完再丢** | App `CCVoiceNote.swift:486-515`；服务端 `channels/livekit.py:620-684` |
| 转写回执 | reliable 数据包，只发给发送方 | `cc.voice.transcript` | — | `livekit.py:237` |
| bot → App 整段回复音频 | **字节流** `stream_bytes(name, total_size, mime_type, attributes, destination_identities, topic)` → `write` → `aclose` | `cc.reply-audio` | 编码后 > 64 MB 不发 | `voice/livekit_out.py:1001-1016` |
| 历史音频按需取 | **RPC 只回执**（15 KiB 装不下音频），内容随后用字节流发给调用方一个人 | RPC `cc.audio` ＋ 字节流 `cc.audio` | — | `voice/app_audio.py:267-300` |
| 气泡附加信息 | reliable 数据包，紧挨在 `lk.transcription` **之前**发。原因是 App 的 SDK **读不到** `lk.transcription` 的 attributes | `cc.reply.meta` | — | 跨端契约 §3 |

**结论**：图片和文件用同一套机制完全可行，上下行都有现成样板，连失败处理的习惯都一样：

- 先读完再判
- stream id 去重
- 发送方 identity 校验
- 发送套超时

### 0.5 版本

| 端 | 现在 | 字节流最低版本 | 来源 |
|---|---|---|---|
| Swift SDK | **2.17.0**（`Package.resolved`，revision f07831a） | 2.3.0（2025-03-10，"Data streams: initial support"） | [client-sdk-swift CHANGELOG](https://github.com/livekit/client-sdk-swift/blob/main/CHANGELOG.md) |
| Swift 发送进度 `onProgress` / 接收 `progress` | 2.17 **没有** | **2.20.0**（2026-11-23） | 同上 |
| Swift 数据流改用 Rust core 实现（加 DEFLATE 压缩、可配的接收上限） | — | 2.19.0（2026-10-26） | 同上 |
| Python `livekit` | **1.1.8**（`pip show livekit`） | rtc-v0.20.0（2025-02-05，#347 / #352） | [python-sdks releases](https://github.com/livekit/python-sdks/releases) |
| App 部署目标 | iOS / macOS / watchOS / visionOS **26.0**（`project.pbxproj`） | `PhotosPicker` iOS 16+ | [Apple PhotosPicker](https://developer.apple.com/documentation/photosui/photospicker) |

### 0.6 LiveKit 的限制（官方原文）

| 项 | 值 | 来源 |
|---|---|---|
| 字节流分块 | "Chunks are generally smaller than 15kB"，SDK 自动切 | [byte-streams](https://docs.livekit.io/transport/data/byte-streams/) |
| 字节流总大小 | 文档**没写**发送上限；接收端 `maxPayloadByteLength` 默认 5 GB | 同上 |
| 顺序和完整性 | 读完成功就保证完整、有序 | 同上 |
| 后加入的人 | "will not receive any of it"，**不持久化** | 同上 |
| 断线 | 完全重连会中断正在传的流，不重放；ICE restart 能保住 | 同上 |
| reliable 数据包 | ≤ 15 KiB；只是尽力而为，服务端不缓存 | [packets](https://docs.livekit.io/transport/data/packets/) |
| RPC 请求和回包 | ≤ 15 KiB，默认超时 10 秒 | [rpc](https://docs.livekit.io/transport/data/rpc/) |

**没查到的**：自建 SFU 上字节流的实际吞吐。我们的 SFU 自建在 lk-hk（`docs/stack-overview.md:69`），bot 跑在 cc-tw（asia-east1-a，metadata 实测），数据走 App → GCLB → lk-hk → 公网 wss → cc-tw。~~吞吐没有实测数~~ → **2026-12-14 已实测**：50 MB 单程 11–17 s（约 3–5 MB/s），瓶颈是客户端 SDK 的网络线程单核，50 MB 上限维持。详见 §5 第 0 步。

### 0.7 存储现状

- `config/global.gcs_bucket = chris-pgp-host-asia`（实测：ASIA multi-region，uniform bucket-level access 开着），也就是 CC Pages 的桶。
- `cc_pages_url = https://cc.higcp.com`：实测 `curl -I` 返回 **302 跳 IAP 登录**。App 没有 IAP 凭据，**不能直接从那里拉文件**。
- 签名 URL 要私钥或 IAM `signBlob`。cc-tw 上默认是 compute 默认服务账号，`GOOGLE_APPLICATION_CREDENTIALS` 为空。**有没有给自己签名的权限没验证**。
- 磁盘：cc-tw 根盘 7.6 T，已用 65%。放附件不缺地方。

### 0.8 App 现状

- `ChatView` 输入行右边已经有「＋」（`ChatInputView.plusButton`），弹出 `CCPlusPanel`，**里面「照片」「拍摄」两格灰着占位**（注释：「照片 / 拍摄要服务端收图，先占位灰着」）。这个面板只在 iOS 上有（`#if os(iOS)`）。
- Mac 开了 `ENABLE_APP_SANDBOX`，entitlements 只有 network.client 和 audio-input。**选文件、存文件要加 `com.apple.security.files.user-selected.read-write`**。
- iOS 已有 `NSCameraUsageDescription`（但文案是模板默认的英文 "VoiceAgent uses your camera"，要改）。`PhotosPicker` 在系统进程里跑，**不需要相册权限**。

---

## 1. 对标清单

| # | 飞书能力 | 飞书怎么做（来源） | 第一期 | 理由 |
|---|---|---|---|---|
| 1 | 相册选图 | 支持 | ✅ | 最常用。`PhotosPicker` 一个控件搞定，不要权限 |
| 2 | 拍照 | 支持 | ✅ | `CCPlusPanel` 里本来就留了格子。iOS 用 `UIImagePickerController(.camera)` |
| 3 | 粘贴图片 | 桌面端支持（帮助中心有「无法粘贴图片」FAQ，侧面说明有这功能；正式条目没找到） | ✅ Mac / iPad；iPhone 也接 | 截图贴给 bot 是 Mac 上的高频动作 |
| 4 | 拖拽发送（Mac） | 「可将本地文件或文件夹拖入消息界面直接发送」（[帮助中心 360045202373](https://www.feishu.cn/hc/zh-CN/articles/360045202373)） | ✅ 文件 / 图片；❌ 文件夹 | 文件夹要打包，bot 端也得解，放第三期 |
| 5 | 多图一起发 | 支持。一次上限**没查到官方数** | ✅ 一次最多 9 张 | 9 是我们定的，跟输入托盘一行放得下有关（推导：iPhone 宽 393pt，减边距后每格 64pt 约放 5 格，两行 9 格加一个「＋」）。Claude API 每条消息 100 张以上（[vision 文档](https://docs.claude.com/en/docs/build-with-claude/vision)），不是瓶颈 |
| 6 | 发任意类型文件 | 会话里最大 **100 GB**（[360045202373](https://www.feishu.cn/hc/zh-CN/articles/360045202373)）；开放平台上传 30 MB（[file/create](https://open.feishu.cn/document/server-docs/im-v1/file/create)） | ✅ ≤ 50 MB | 100 GB 我们不追。实际给 bot 的多是日志、PDF、CSV、截图。吞吐实测后再放宽 |
| 7 | 发图压不压缩 | 帮助中心：「不会」压缩画质（[823065501904](https://www.feishu.cn/hc/zh-CN/articles/823065501904)） | 默认压到长边 2576；「原图」开关放第二期 | Claude 4.7 以后的模型原生分辨率上限就是长边 2576 px，更老的模型是 1568，超了会被模型端缩小（[vision 文档](https://docs.claude.com/en/docs/build-with-claude/vision)）。原图对 bot 没用，只费流量 |
| 8 | 气泡缩略图 | 支持 | ✅ | 核心体验 |
| 9 | 点开全屏、双指缩放、保存 | 收到的图可以「复制」「下载原图」（823065501904） | ✅ 全屏 + 缩放 + 存相册 / 分享 | 不做就等于看不了 |
| 10 | 文件卡片（图标、名字、大小） | 支持 | ✅ | 核心体验 |
| 11 | 文件在线预览 | 「在消息中预览文件内容」**还在内测**；按格式有大小上限，例如 pdf 不限、doc 500 MB、jpg 50 MB（360045202373 / [360049067549](https://www.feishu.cn/hc/zh-CN/articles/360049067549)） | ✅ Quick Look（iOS `QLPreviewController`，Mac `.quickLookPreview`） | 系统自带，PDF / 表格 / 文本 / 图片 / 视频都能看，零服务端工作 |
| 12 | 上传进度 | 支持 | 🟡 只有「转圈 + 已发出 / 失败」 | Swift SDK 2.17 没有 `onProgress`，**2.20 才有**。升级会碰到 2.19 的数据流重写，放第二期一起回归 |
| 13 | 失败重试 | 支持 | ✅ | 气泡上一个红色感叹号，点了重发。服务端按 id 去重 |
| 14 | 取消上传 | 支持 | 🟡 只能在**托盘里**删（还没发出时）；已在传的放第二期 | 2.17 的一次性 `sendFile` 拿不到中途取消的句柄。要改成 `streamBytes` 自己写分块才行 |
| 15 | bot 发图和文件给我 | （飞书里 bot 能发图，但**我们的 bot 在飞书里发不了**，见 §0.1） | ✅ App 方向 | 加 `<send-file>` 标签。飞书方向放第二期 |
| 16 | 图文混排（一条消息里文字中间夹图） | 富文本 `post` | 🟡 「一组图 + 一段文字」算一条；**真正的行内混排放第三期** | 「图 + 说明」覆盖 90% 场景。行内混排要做 markdown 里嵌图的渲染器 |
| 17 | 历史补拉后图片还在 | 支持 | ✅ | 影子行加 `atts`，内容按需用 `cc.file.get` 取回（照抄 `cc.audio`） |
| 18 | 多设备同步 | 支持 | ✅ | 跟现在文字的 `cca-` 同步同一条路，多带缩略图 |
| 19 | 飞书里发给 bot 的图在 App 显示 | 不适用 | ✅ | 服务端已经有落盘的文件，登记进附件仓库就行，顺手堵 §0.3 的路径泄露 |
| 20 | 消息保留 | 基础版 18 个月、商业版永久（[543065627076](https://www.feishu.cn/hc/zh-CN/articles/543065627076)） | 服务端 30 天 + 5 GiB 封顶（待拍板） | 跟影子 30 天对齐 |
| 21 | 图片 / 文件搜索、按 tab 浏览 | 有「图片 / 视频」tab，能搜图中文字（823065501904） | ❌ 第三期 | 非核心 |
| 22 | 转发、引用回复图片 | 支持 | ❌ 第三期 | 我们只有一个对话对象 |
| 23 | 视频 | 支持 | 🟡 当普通文件发（≤ 50 MB），不转码、不做播放器内嵌 | Quick Look 能播。后端吃不吃视频取决于 worker（飞书那段 `[NOTE]` 逻辑照搬） |
| 24 | 发送前预览确认 | 选图后底部出预览 | ✅ 输入框上方一排缩略图托盘，可删、可加文字 | 微信 / 飞书都是这个形态 |

---

## 2. 两个方向的完整链路

### 2.1 App → bot

```flow-up
 App                                   LiveKit SFU (lk-hk)              bot 进程 (cc-tw)
 ───                                   ───────────────────              ────────────────
 ① 选取（相册/拍照/粘贴/拖拽/文件）
 ② 处理：图 → JPEG 长边 2576 q0.85；
    文件原样；生成 att id (UUID)
 ③ 托盘预览，可加一句话
 ④ 每个附件 sendFile ──── 字节流 topic cc.file.up ────▶ ⑤ 边收边写盘 ~/.closecrab/app-files/<房间>/<id>/<名>
                                                          校验发送方 / 大小 / 去重；图片另做 512px 缩略图
    ◀──────────────── 数据包 cc.file.ack {id, ok|too_big|failed} ──
 ⑥ 全部 ack 后 RPC cc.post {cid, text, atts:[id…]} ──────▶ ⑦ 等齐附件（最多 30 秒）
                                                          拼正文：[Attached image: 名 (saved at 绝对路径)]
                                                          影子记一行 cca-<cid>（text 无路径 + atts 元数据）
                                                          转发给其他设备（cc.line.atts ＋ lk.transcription ＋ 缩略图）
    ◀──────────────── RPC 回包 {ok, id:"cca-<cid>"} ─────
 ⑧ 气泡变「已发出」                                         ⑨ BotCore 跑这一轮，worker 用 Read 读路径
```

**分两步走（先传字节、再发消息），不把附件直接塞进 `lk.chat`**，理由有三：

1. `lk.chat` 是单向文本流，**没有回执**（契约 §3b 原文：「客户端拿不到失败回执」）。发图比发字更需要知道成没成。
2. 一条消息要带多个附件 ＋ 一段文字，必须有个「这几样是一组」的提交点。
3. Swift 2.19 有「一次性 `sendText` 带文件附件」（CHANGELOG），但 Python 1.1.8 收不收得到这种附件我**没查到**，而且得先升级 Swift SDK。放进第二期再评估。

**协议**：

| 名字 | 类型 | 方向 | 字段 | 限制 |
|---|---|---|---|---|
| `cc.file.up` | 字节流 | App → `<房间>-speaker` | 流 id ＝ att id（`^[0-9a-zA-Z_-]{1,64}$`，同 `app_audio.REF_RE`）；`name`；`mimeType`；attributes `kind`＝`image`/`file`、`w` / `h`（图片）、`orig`＝`0`/`1` | 图片 ≤ 20 MB、文件 ≤ 50 MB；**读完再丢**（同 cc.voice） |
| `cc.file.ack` | reliable 数据包 | bot → 发送方 | `{"v":1,"id","status":"ok"\|"too_big"\|"bad_sender"\|"failed","size"?}` | ≤ 15 KiB |
| `cc.post` | **RPC** | App → `<房间>-speaker` | 入参 `{"cid","text"?,"atts":[id…]}`（atts ≤ 9，text ≤ 2000 字，同 `_CHAT_MAX_CHARS`）；回包 `{"ok":true,"id":"cca-<cid>"}` / `{"ok":false,"error":"missing","ids":[…]}` / `"too_many"` / `"not_ready"` | 15 KiB；**App 侧超时设 40 秒**（服务端最多等附件 30 秒，比 SDK 默认的 10 秒长） |

- **鉴权**：同现有约定。发送方 identity 必须匹配 `_APP_IDENTITY_RE`（`voice_assistant_user_<uuid>`），能进房间就已经拿到了 bot 签的 token。不另加鉴权。
- **去重**：att id 10 分钟去重（同 `_SeenIds`），`cid` 也去重。这样**重试是幂等的**：同一个 att id 已经落盘就直接回 ok。
- **只有附件、没有文字**：照样作为一轮发给 bot，正文只有附件行。不做「等几秒看用户还打不打字」的合并（理由见拍板第 4 条）。

**交给 worker 的格式**：沿用飞书的 `[Attached image: 名 (saved at 绝对路径)]` / `[Attached file: …]`，**一字不改**。理由：

- 所有 worker（claude / gemini / kilo / openclaw / dsh）今天在飞书上就是这么吃图的，零 prompt 改动。
- 飞书音视频那段 `[NOTE: …]` 的逻辑可以直接搬过来。
- 图片在服务端统一保证是 Claude 支持的四种格式之一：JPEG / PNG / GIF / WebP（[vision 文档](https://docs.claude.com/en/docs/build-with-claude/vision)）。App 发的照片已经是 JPEG；用户当「文件」发的 HEIC，服务端 Pillow 12.2.0 **没装 `pillow_heif`**（实测 import 失败），要么加这个依赖，要么另存一份 JPEG 给模型、原件留着。推荐加依赖。

头部照 App 打字那条：`[from: CloseCrab App]`，带图时加 `· 图片 N 张` / `· 文件 N 个`。

### 2.2 bot → App

```flow-down
 bot 进程 (cc-tw)                                                     App（所有在线设备）
 ────────────────                                                     ──────────────────
 ① 回复里写 <send-file>/abs/path/chart.png</send-file>（可多个、可带 caption 属性）
 ② BotCore 剥标签（同 <ask-user/>，所有通道都剥），得到文件列表
 ③ LiveKit 通道：校验路径（存在、普通文件、≤ 50 MB、不在黑名单）
    拷进附件仓库，新 att id；图片生成缩略图
 ④ 影子记一行 ccf-<批 id>（side bot，text「[图片] chart.png」，atts 元数据）
 ⑤ 数据包 cc.line.atts {id:"ccf-…", atts:[…]}  ─────────────────────▶ 记住这行有附件
 ⑥ lk.transcription 一行（段 id ccf-…，文字是旧版 App 的兜底） ─────▶ 画附件气泡（先占位）
 ⑦ 字节流 cc.file topic，variant=thumb（每张图 ≤ 50 KB） ────────────▶ 缩略图落缓存，气泡出图
                                   用户点开 ──── RPC cc.file.get {id, variant:"full"} ◀──
 ⑧ 回执 ok（或 expired），随后字节流 cc.file 发原件给调用方一个人 ───▶ 全屏 / Quick Look / 存
```

**标签**：只加**一个** `<send-file>`，不分 `<image-file>` / `<file>`。

- 是图还是文件由服务端按扩展名和 MIME 判。模型少记一个规则，也不会出现「写了 image-file 但给的是 PDF」这种自相矛盾。
- 格式：`<send-file>/abs/path</send-file>`，可选 `<send-file caption="本周 MFU 曲线">/abs/path.png</send-file>`；一条回复最多 9 个。
- 解析放 `core/speech.py`，跟 `extract_voice_file` 同一处，但**要全取**（现在的 voice-file 只取第一个）。
- system prompt 加一段，约 80 token（每个 bot 冷启动都要付）。**所有通道都注入**：LiveKit 第一期处理，飞书第二期处理；飞书在第二期之前把标签剥掉，换成一行「📎 文件已发到 App：名」。

**为什么附件单独成一行 `ccf-`、不挂在回复 `ccr-<fid>` 上**：

- `ccr-` 在 App 里绑着播放控制和 fid 认段（契约 §3b）。往里塞附件会把两套逻辑缠在一起。
- 飞书里 bot 发图本来就是单独一条消息，形态一致。

**协议**：

| 名字 | 类型 | 方向 | 字段 |
|---|---|---|---|
| `cc.line.atts` | reliable 数据包 | bot → 所有 App（或除发送方外） | `{"v":1,"id":"<段 id>","atts":[{"id","kind","name","mime","size","w"?,"h"?,"cap"?}]}`。紧挨在对应 `lk.transcription` **之前**发（同 `cc.reply.meta`）。单包 ≤ 15 KiB：9 个附件元数据约 2 KB（推导：每个约 200 B） |
| `cc.file` | 字节流 | bot → App | `name`、`mimeType`；attributes `id`、`variant`＝`thumb`/`full`。**缩略图主动推**给在线 App；**原件只在被要的时候**发给调用方一个人 |
| `cc.file.get` | **RPC** | App → `<房间>-speaker` | 入参 `{"id","variant":"thumb"\|"full"}`；回包 `{"ok":true,"id","variant","mime","bytes"}` / `{"ok":false,"error":"expired"\|"bad_request"}`。**字节流可能比回执先到**（同 `cc.audio`），App 收到就落盘 |

用户自己发的附件也用这套，`cca-<cid>` 行同样带 `atts`。另一台设备收到的是 `cc.line.atts` ＋ `lk.transcription` ＋ 缩略图，点开再 `cc.file.get`。

### 2.3 飞书发给 bot 的图 → App

`LiveKitChannel.show_user_message` 拿到 `display_text` 后：

1. 用同一个正则（跟 App `CCChatText.attachments` 认的格式一致）找出 `[Attached image|file: 名 (saved at 路径)]`。
2. 把那个 `/tmp/feishu_*` 文件**登记**进附件仓库（硬链接或拷贝），得到 att id。
3. 影子和 `lk.transcription` 里换成「[图片]」并带 `atts`，**路径不出服务器**。

bot 自己看到的正文不变，它照样读 `/tmp` 路径。

---

## 3. 存储和保留

### 3.1 放哪

`~/.closecrab/app-files/<房间>/<att id>/<原文件名>`，旁边放一个 `thumb.jpg` 和一个 `meta.json`（kind / mime / size / w / h / 来源 / 时间）。

- **不放 `/tmp`**：`/tmp` 重启就清，历史补拉会全部 expired；而且跟飞书那堆没人清的 `/tmp/feishu_*` 混在一起。
- 目录名就是索引，跟 `app_audio` 存语音（`~/.closecrab/app-voice/<房间>/<clip id>.<后缀>`）一个思路。
- worker 拿到的是这里的绝对路径。bot 跑在本机，Read 读得到。

### 3.2 放多久、怎么清

**30 天且总量 ≤ 5 GiB**，谁先到按谁删最旧的；每存一个就裁一次（照 `app_audio.prune`）。

推导：Chris 一天发 20 张图 × 1 MB ＋ 2 个文件 × 5 MB ≈ 30 MB/天，30 天约 0.9 GB，5 GiB 留了 5 倍余量。磁盘还剩 2.8 T，不构成约束。

过期以后，`cc.file.get` 回 `expired`，气泡显示「文件已过期」，同 `cc.audio` 的做法。

### 3.3 影子里怎么记

`bots/{bot}/app_chat/{room}/lines/{id}` 加一个可缺字段 `atts`，每项 `{id, kind, name, mime, size, w?, h?, cap?}`，**只有元数据和引用，不存二进制**。

- `text` 写人看的兜底（「[图片] ×3 帮我看看这个报错」）。老 App 看到的是这段字。
- `cc.history` 回包按 14 KB 截的规则不变。9 个附件约 2 KB，挤得下。
- Firestore 文档上限 1 MiB，不是问题。

### 3.4 隐私

- **服务器路径永远不出服务器**：App 只认 att id。§2.3 堵掉现有的泄露。
- **已经写进 Firestore 的老行**：一次性脚本把 `text` 里的 `(saved at /tmp/…)` 抹掉。可选，待拍板。
- `<send-file>` 是**把服务器上的文件交给 App**，有被 prompt 注入骗去外发敏感文件的风险。黑名单（命中就拒发，并在 bot 回复里说明）：`~/.ssh/`、`~/.config/gcloud/`、`.env`、`*credentials*.json`、`*.pem`、`*.key`、`~/.claude.json`、`~/.claude/settings*.json`。接收方只有主人自己的 App，风险可控，但不能零防护。
- App 本地缓存放 `Application Support/CCFiles/<房间>/`，不进 iCloud 备份（`isExcludedFromBackup`）。

---

## 4. iOS 和 Mac 的交互细节

### 4.1 入口

| 平台 | 入口 | 做法 |
|---|---|---|
| iPhone | 「＋」面板里点亮现有的「照片」「拍摄」两格，加一格「文件」 | 照片 → `PhotosPicker(maxSelectionCount: 9, matching: .any(of: [.images, .screenshots]), preferredItemEncoding: .compatible)`；拍摄 → `UIImagePickerController`；文件 → `.fileImporter(allowedContentTypes: [.item], allowsMultipleSelection: true)` |
| iPhone / iPad | 长按输入框「粘贴」 | 剪贴板有图就进托盘；iPad 外接键盘 ⌘V 同理 |
| iPad | 拖入聊天区 | `.dropDestination(for: Data/URL)` |
| Mac | 输入框左边一个回形针按钮（Mac 没有「＋」面板） | `.fileImporter`。要加 sandbox entitlement `files.user-selected.read-write` |
| Mac | ⌘V 粘贴截图 | 拦截 NSPasteboard 的图片类型（`.png` / `.tiff`）→ 转 JPEG 进托盘；纯文字照旧粘贴 |
| Mac | 把文件拖进聊天区 | 整个聊天区是 drop 目标，拖进来时盖一层半透明「松开发送给 Jarvis」（飞书 / 微信 Mac 都是这个提示） |

### 4.2 发送前预览（托盘）

- 选完以后**不立刻发**，在输入框上方出一排 64pt 缩略图，每张右上角一个 ×。文件显示图标 ＋ 截短的文件名 ＋ 大小。
- 输入框照常能打字，作为说明一起发；按发送键整组走。
- **托盘一出现就后台开始上传**（④），点发送时多半已经传完，体感更快。用户删掉托盘里某张时，服务端那份让它自然过期，不需要删除协议。
- 发出后托盘清空，聊天里立刻画出自己的气泡（本地图），状态「发送中」；`cc.post` 回 ok 后变「已发出」，失败时出红色感叹号，点了重试。

### 4.3 图片处理

- **HEIC 转码**：`PhotosPicker` 设 `preferredItemEncoding: .compatible`，系统可能转码成兼容格式（Apple 原文 "chooses the most compatible encoding even if transcoding is necessary"）。但**有没有保证转成 JPEG，文档没逐字写**，所以 App 自己再用 ImageIO 统一转一次 JPEG，不依赖这个行为。
- **压缩**：长边缩到 2576 px（Claude 4.7+ 的原生上限，见 §1 第 7 行），JPEG 质量 0.85，去掉 GPS 等 EXIF 定位信息（隐私），保留方向信息（按方向转正后写出）。一张 12 MP 照片压完约 0.5–1.5 MB（经验估计，**没实测**，开工时量）。
- 截图（PNG）同样转 JPEG。文字截图在 q0.85 下可读性够用，开工时拿真实截图核对一下。
- GIF 原样发（Claude 只取第一帧，这条官方写了）。
- 「原图」开关放第二期：勾上就当文件发原件，服务端另存一份 JPEG 给模型。

### 4.4 显示

| 元素 | 规则 |
|---|---|
| 单图气泡 | 按宽高比缩放，最大 220×300 pt（iPhone）/ 280×360（Mac），圆角 6，同气泡圆角 |
| 多图 | 第一期：每张图一个气泡，连续排；第二期：9 宫格 |
| 文件卡片 | 白底卡片，左边 SF Symbol 按 UTType 选图标（doc.richtext / tablecells / doc.text / film / archivebox / doc），文件名两行截断，下面一行「1.2 MB」。尺寸照飞书文件卡片的比例 |
| 点开图片 | 全屏黑底，双指缩放 / 双击放大，下滑关闭；右上角分享（`ShareLink`，含「存储图像」） |
| 点开文件 | iOS `QLPreviewController`；Mac `.quickLookPreview($url)`，空格键也能开（Finder 习惯）。本地没有就先 `cc.file.get`，卡片上转圈 |
| Mac 右键 | 「存储为…」（`NSSavePanel`）、「拷贝」、「在 Finder 中显示」（缓存文件） |
| 过期 | 缩略图在本地就照样显示，点开时提示「原文件已过期」 |
| 会话列表预览 | 「[图片]」/「[文件] 名」，复用 `CCChatText` 现有规则 |

App 缓存（待拍板）：缩略图 LRU 200 MB，原件 LRU 1 GB。原件存进相册或另存后，缓存可以照常清。

---

## 5. 分期

工作量按「agent 工作日」估（我在这台机器上连续干一天的量），**服务端和 App 分开估**。App 这边真机调试要 Chris 配合装包，那段时间另算。

### 第 0 步（开工前半天）：量吞吐

拿一个测试 identity 进一个**测试房间**（不碰 jarvis 那间），从 cc-tw 往 App / 本机脚本各发 1 / 10 / 50 MB 字节流，记录耗时。

- 50 MB 能在 1 分钟内传完，就维持 50 MB。
- 太慢就降到 20 MB，GCS 方案提前到第二期。

#### 实测结果（2026-12-14，Python 基线）

脚本和原始数据在 `tools/bench-bytestream/`（README 里写了怎么复跑）。链路和线上一致：参与者 → `wss://live.higcp.com/native/lk`（lk-hk）→ 参与者，数据走 WebRTC 数据通道。每次一个独立房间 `cc-bytestream-bench-<时间>`，随机字节（压不动），每种 3 次，**18 / 18 次 sha256 全对**。总耗时是发送方从 `stream_bytes()` 开始到收到接收方「读完＋sha 算完」回执为止。MB＝10^6 字节。

**① 基线：cc-tw ↔ SFU ↔ cc-tw**（两个参与者都在 cc-tw，Python SDK 1.1.8，RPC 往返中位 32 ms）

| 方向 | 大小 | 总耗时 均值（最快–最慢） | 吞吐 MB/s 均值（范围） | 发送端 CPU / RSS 峰值 | 接收端 CPU / RSS 峰值 |
|---|---|---|---|---|---|
| A→B | 1 MB | 0.37 s（0.31–0.44） | 2.75（2.26–3.24） | 159% / 127 MB | 130% / 69 MB |
| B→A | 1 MB | 0.25 s（0.23–0.27） | 4.08（3.77–4.43） | 154% / 71 MB | 155% / 128 MB |
| A→B | 10 MB | 2.59 s（2.38–2.85） | 3.88（3.51–4.21） | 194% / 141 MB | 195% / 101 MB |
| B→A | 10 MB | 2.33 s（2.04–2.51） | 4.33（3.98–4.90） | 197% / 114 MB | 199% / 169 MB |
| A→B | **50 MB** | **11.3 s**（10.1–12.7） | 4.48（3.95–4.96） | 198% / 222 MB | 204% / 263 MB |
| B→A | **50 MB** | **11.5 s**（10.8–12.4） | 4.37（4.03–4.62） | 199% / 316 MB | 204% / 371 MB |
| A→B / B→A | 100 MB（各 1 次） | 23.2 s / 23.0 s | 4.31 / 4.34 | 198% / 227 MB | 200% / 330 MB |

**② 跨机器：cc-tw ↔ SFU ↔ glinux**（香港 gLinux cloudtop，B 端同样装 1.1.8，RPC 往返中位 36 ms）

| 方向 | 大小 | 总耗时 均值（范围） | 吞吐 MB/s 均值（范围） | 发送端 CPU / RSS | 接收端 CPU / RSS |
|---|---|---|---|---|---|
| cc-tw→glinux | 1 MB | 0.35 s（0.31–0.42） | 2.92 | 145% / 127 MB | 219% / 79 MB |
| glinux→cc-tw | 1 MB | 0.36 s（0.35–0.36） | 2.79 | 178% / 81 MB | 90% / 128 MB |
| cc-tw→glinux | 10 MB | 2.45 s（2.38–2.58） | 4.08 | 195% / 141 MB | 283% / 110 MB |
| glinux→cc-tw | 10 MB | 3.18 s（3.14–3.21） | 3.14 | 183% / 123 MB | 105% / 170 MB |
| cc-tw→glinux | **50 MB** | **14.0 s**（12.4–17.1） | 3.65（2.92–4.04） | 200% / 223 MB | 292% / 273 MB |
| glinux→cc-tw | **50 MB** | **16.1 s**（15.5–17.0） | 3.12（2.94–3.23） | 188% / 325 MB | 119% / 373 MB |

RSS 含测试自己放在内存里的随机负载（发送端每种大小一份），且是同一进程连续几次累加的，只能看量级。CPU 可以超过 100%（SDK 的 Rust 内核是多线程）。glinux 出口也是 Google 网络（AS396982），**不算真正的手机网络**，只是多了一跳不同的机器和 CPU。

**瓶颈在哪（诊断，都是 50 MB A→B）**：

| 试了什么 | 结果 | 说明 |
|---|---|---|
| 同一对参与者拆成 4 条并发流 | 4.0 / 4.3 MB/s，没变快 | 不是单流串行等回执 |
| 分块 5000 / 15000（默认）/ 30000 / 60000 字节 | 3.1–3.5 / ~4.5 / 3.5–3.8 / 4.6–5.2 MB/s | 分块大小基本不影响，不是逐块开销 |
| 两对参与者同时跑（两个房间） | 各 4.2–5.1 MB/s，合计约 9 MB/s | SFU 和 cc-tw 网卡都没到顶 |
| 传输中按线程看 CPU（`top -H`） | 两端各有一个 libwebrtc **`network` 线程 91% 左右**，其余线程个位数 | 单个连接被这一个线程的单核吃满 |
| B 端换 glinux（CPU 主频更低） | glinux 发出方向 3.1 MB/s，明显慢于 cc-tw 发出的 4.0 | 吞吐跟着发送端单核走，不跟网络走 |

结论：**限速的是客户端 SDK 那个 libwebrtc 网络线程的单核处理能力**（DTLS/SCTP 逐包处理），不是分块、不是 SFU、也不是网络带宽。官方文档没写字节流有限速，只说「Chunks are generally smaller than 15kB」、多条流可以并发（[byte-streams](https://docs.livekit.io/transport/data/byte-streams/)）。SDK 源码里的背压：Python 1.1.8 每块 15000 字节、每块都等 FFI 回调才发下一块（`livekit/rtc/data_stream.py:34,191-213`）；Rust 内核可靠通道按 `buffered_amount` 低水位排队发送（[rust-sdks rtc_session.rs](https://github.com/livekit/rust-sdks/blob/main/livekit/src/rtc_engine/rtc_session.rs) `_send_until_threshold`）；Swift 2.17 每块 `15 * 1024` 字节（[OutgoingStreamManager.swift@2.17.0](https://github.com/livekit/client-sdk-swift/blob/2.17.0/Sources/LiveKit/DataStream/Outgoing/OutgoingStreamManager.swift)），可靠通道低水位 2 MB、超了就排队等（[DataChannelPair.swift@2.17.0](https://github.com/livekit/client-sdk-swift/blob/2.17.0/Sources/LiveKit/Core/DataChannelPair.swift) `reliableLowThreshold`）。

**顺带发现一个服务端要先处理的问题：Python SDK 1.1.8 收字节流有原生内存泄漏。**

- 同一个进程连收 6 次 50 MB，RSS 117 → 170 → 220 → 271 → 322 → 371 MB，**每收 50 MB 涨 50 MB，不回落**（`results/leak.jsonl`）。
- Python 堆一直是 0.6 MB（tracemalloc），`malloc_trim(0)` 之后 RSS 也降不下来 —— 不是 Python 对象没释放，也不是 glibc 高水位，是原生层留住了收到的字节。
- **同样的测法换 1.3.0（2026-11-16）就没有**：glinux 上连收 4 次 50 MB，RSS 稳在 80 MB（`results/glinux-sdk130.jsonl`）；而且 1.3.0 从 glinux 发出也快了（4.7 MB/s，1.1.8 是 3.1）。哪一版修的没定位到，releases 里没写明。
- 影响：bot 是长驻进程，收一个 50 MB 附件就永久多占 50 MB。现在的 `cc.voice`（≤ 5 MB）理论上也在漏，只是量小没被注意到 —— **这条是推断，没在线上 bot 上测**。

#### 结论

- **50 MB 维持。** 实测最慢一次 17.1 s，均值 11–16 s，远在 1 分钟门槛内；100 MB 也只要 23 s。第一期不用降到 20 MB，GCS 也不用提前。
- **App 侧的真实时间还没测**。按「吞吐跟着发送端单核走」这个规律推，再加上 iPhone 的单核性能通常不比云服务器差（这一句是推断，没测），SDK 大概率不是瓶颈，真正决定时间的会是手机上行带宽 —— 例如上行 20 Mbit/s（约 2.5 MB/s）时 50 MB 约 20 s（**推算，不是实测**）。第二步写个 Swift 命令行程序在 Mac 上跑一遍再确认。
- **对第一期设计的影响只有一条**：服务端开工前先把 `livekit` Python SDK 从 1.1.8 升到 ≥ 1.3.0（用本脚本 `--trace-heap` 复测泄漏），并回归现有三条字节流（`cc.voice` / `cc.reply-audio` / `cc.audio`）。工作量约 0.5 天，记进第一期服务端小计。
- 进度提示仍按拍板第 11 条走「转圈＋已发出」：50 MB 要十几秒，没有百分比会有点难熬，但第二期升 Swift SDK 拿 `onProgress` 再补。
- **2026-12-15 复测（SDK 1.3.0）**：cc-tw ↔ SFU ↔ cc-tw 50 MB 9.6 / 11.1 s（5.2 / 4.7 MB/s，12-14 是 4.5 / 4.4），发送端 CPU 峰值 200% → 144%，接收端不再漏内存；单量 cc-tw → 公网入口 → SFU 这一段，发送方 8.2 s 写完 50 MB（约 6 MB/s，卡在发送方 SDK），两对同时跑合计约 10.5 MB/s 也不降速，网络不是瓶颈；下一个天花板是 SFU 那台 2 vCPU 小机器的 CPU（一对 97%、两对 133%）。数据和读法见 `tools/bench-bytestream/README.md`「2026-12-15 复测」。

### 第一期（MVP）

范围就是 §1 里标 ✅ 的那些：

- 相册 / 拍照 / 粘贴 / 拖拽 / 选文件，多图 ≤ 9、文件 ≤ 50 MB，托盘预览
- 上行 `cc.file.up` ＋ `cc.post`，下行 `<send-file>` ＋ `cc.line.atts` ＋ `cc.file` ＋ `cc.file.get`
- 缩略图气泡、全屏、Quick Look、保存 / 分享
- 失败重试、多设备同步、历史补拉
- 飞书发来的图在 App 显示，并堵路径泄露

| 端 | 内容 | 估算 |
|---|---|---|
| 服务端 | 附件仓库（落盘 / 元数据 / 裁剪）＋ `cc.file.up` 接收 | 1 天 |
| | `cc.post` RPC（等齐、拼正文、去重、回包） | 0.5 天 |
| | `<send-file>` 解析（BotCore 统一剥）、路径校验、黑名单、system prompt 文案 | 1 天 |
| | 缩略图、`cc.file` 推送、`cc.file.get` RPC | 1 天 |
| | 影子 `atts`、`cc.line.atts`、其他设备转发、飞书图登记 | 1 天 |
| | pytest（照 `test_app_audio.py` / `test_livekit_channel.py` 的写法）、契约文档 | 1 天 |
| | `livekit` Python SDK 1.1.8 → ≥ 1.3.0（修收字节流的内存泄漏，见第 0 步）＋回归三条现有字节流 | 0.5 天 |
| | **小计** | **约 6 天** |
| App | 规则文件 `CCAttachRules`（纯 Foundation：限额、id、协议键名、托盘状态机、缓存 LRU、影子 `atts` 解析）＋ docker 测试 | 1.5 天 |
| | 选取：PhotosPicker / 相机 / fileImporter / 粘贴 / 拖拽（iOS + Mac）、JPEG 压缩、EXIF | 2 天 |
| | 托盘 UI、上传队列、重试 | 1.5 天 |
| | 气泡：图片、文件卡片、全屏查看器、Quick Look、分享 / 存储 | 2 天 |
| | 收：`cc.file` 处理器、`CCFileStore` 缓存、补拉合并 | 1 天 |
| | 真机联调（iPhone + Mac，含 sandbox entitlement） | 1–2 天 |
| | **小计** | **约 9–10 天** |

**风险**：

1. ~~自建 SFU 的字节流吞吐未知~~ 已实测，50 MB 约 11–17 s（§5 第 0 步）；App 真机上行时间还没测。服务端 Python SDK 1.1.8 收字节流有原生内存泄漏，要先升到 ≥ 1.3.0。
2. Mac 加 sandbox entitlement 会改签名。按 memory「ad-hoc 不是绕过 Santa」那条，签名或 entitlement 变了，二进制哈希可能变、需要重新批，这**没验证过**，要 Chris 在 Mac 上先装一版试。
3. 托盘「先传后发」会多传一些被删掉的图，有流量浪费但不影响正确性。
4. 另一个助手正在改聊天气泡（`ChatView`），附件气泡要在它合入以后接，避免冲突。

### 第二期

| 内容 | 服务端 | App |
|---|---|---|
| Swift SDK 2.17 → ≥ 2.20：**上传进度百分比**、接收进度、可取消（改用 `streamBytes` 自己分块）。要回归 cc.voice / cc.reply-audio / cc.audio 三条字节流，因为 2.19 重写了数据流 | — | 2–3 天 |
| 「原图」开关；9 宫格多图 | 0.5 天 | 1.5 天 |
| **飞书方向发图和文件**：`<send-file>` 在飞书走 `im/v1/images`（≤ 10 MB，[image/create](https://open.feishu.cn/document/server-docs/im-v1/image/create)）/ `im/v1/files`（≤ 30 MB）；App 发的图同步进飞书私聊（现在只同步文字） | 2 天 | — |
| 视频缩略图（首帧）、时长；PDF 首页当缩略图 | 1 天 | 0.5 天 |
| Mac 从气泡拖出到 Finder | — | 0.5 天 |
| **小计** | **约 3.5 天** | **约 5–6 天** |

风险：SDK 升级是这期最大的风险。三条在线的字节流路径都要回归，而且 2.19 的 SwiftPM 依赖换了包名（CHANGELOG），工程文件要改。

### 第三期

| 内容 | 估算（服务端 / App） |
|---|---|
| 真正的图文混排：bot 回复 markdown 里 `![](att:<id>)` 行内出图 | 1 / 2 天 |
| 超过 50 MB 走 GCS（新开一个**私有**桶 ＋ V4 签名 URL，先确认服务账号能 signBlob） | 2 / 1 天 |
| 文件夹拖拽（打 zip）、图片 / 文件 tab 浏览、搜索 | 1 / 3 天 |
| 转发、引用回复某张图 | 1 / 2 天 |

---

## 6. 测试方案

| 层 | 怎么测 | 能覆盖什么 |
|---|---|---|
| 服务端纯逻辑 | pytest，仓库根目录 `test_app_files.py` 等（照现有 `test_app_audio.py` 的写法） | id 校验与路径穿越、大小上限（读完再丢）、去重与幂等重试、`cc.post` 等齐超时和 missing 回包、正文拼法**跟飞书逐字一致**、`<send-file>` 多个 / 带 caption / 相对路径拒绝 / 黑名单、裁剪（30 天 / 5 GiB 边界）、影子 `atts` 往返、`cc.history` 截断仍放得下 9 个附件、飞书标记登记后路径不出现在影子里 |
| 服务端集成 | pytest 里用假 reader / 假 room（`test_livekit_channel.py` 现有的 fake），**不进真房间** | 字节流 → 落盘 → `cc.post` → BotCore 收到的 `UnifiedMessage.content` |
| App 纯逻辑 | docker `swift:6.2-noble` 跑 `CCAttachRules`（照 `Tests/README.md` 的跑法） | 协议键名跟服务端逐字对齐（样本照服务端紧凑 JSON 抄）、托盘状态机（加 / 删 / 上传中 / 失败 / 重试）、9 张和 50 MB 边界、缩放尺寸计算（长边 2576、宽高比、方向）、气泡尺寸、LRU 淘汰、影子行带 / 不带 `atts`、老服务端兼容；照惯例做变异测试 |
| 只能真机 | Chris 装包 | PhotosPicker / 相机 / 粘贴 / 拖拽实际行为、HEIC 实际转码结果、Mac sandbox 下选文件和存文件、Quick Look、大文件真实耗时、锁屏切后台时上传中断与重试、两台设备同步 |
| 端到端冒烟 | 测试房间里用 Python 脚本扮 App：上传一张图 ＋ `cc.post` → 看 bot 回复里提到图片内容；让 bot 回一个 `<send-file>` → 脚本收到缩略图和原件 | 整条链路，不用装 App |

---

## 7. 待 Chris 拍板

| # | 问题 | 推荐 | 理由 |
|---|---|---|---|
| 1 | 传输走 LiveKit 字节流，还是上传 GCS ＋ 签名 URL？ | **第一期只走字节流**，超大文件第三期再上 GCS | 上下行都有在线样板；CC Pages 桶在 IAP 后面，App 拉不到；签名权限没验证；多一个依赖就多一处故障面。字节流文档没写发送上限，接收默认 5 GB |
| 2 | 文件大小上限？ | **50 MB**，第 0 步实测后可调 | 第 0 步已实测（12-14）：50 MB 单程 11–17 s，远在 1 分钟门槛内，维持 50 MB。飞书开放平台自己的文件接口也只有 30 MB |
| 3 | 图片默认压缩到多大？ | **长边 2576、JPEG 0.85、去 GPS**；原图开关第二期 | 2576 是 Claude 4.7+ 的原生上限，更大没收益只费流量 |
| 4 | 只发图不打字时，要不要等几秒、看用户是不是还要补一句？ | **不等**，托盘里可以写说明，发出去就是一轮 | 托盘已经给了加说明的地方；等待会让「发了没反应」更常见。飞书 bot 也是收到图就回 |
| 5 | bot 发文件的标签：一个 `<send-file>`，还是 `<image-file>` 加 `<file>` 两个？ | **一个 `<send-file>`** | 服务端能判类型；模型少记一条规则；冷启动 token 更少 |
| 6 | 服务端保留多久？ | **30 天且 ≤ 5 GiB** | 跟影子 30 天对齐；估算每月约 0.9 GB |
| 7 | App 本地缓存多大？ | **缩略图 200 MB ＋ 原件 1 GB**，LRU | 手机空间敏感，存进相册的不靠缓存 |
| 8 | `<send-file>` 的路径限制：白名单目录，还是黑名单？ | **黑名单**（凭据和密钥类） | bot 生成的东西散在各处（/tmp、仓库、~/tpu-logs），白名单会让「发不出来」很常见；接收方只有主人自己 |
| 9 | bot 发的图和文件要不要第二期也发到飞书？ | **要** | 现在飞书里 bot 一张图都发不了，补上就是双端对等；接口上限 10 MB / 30 MB，超了退回发链接 |
| 10 | 已经写进 Firestore 影子里的 `/tmp` 路径要不要清？ | **清**（一次性脚本，只改 `text` 字段） | 只是路径，泄露面小，但留着就一直在。改动可逆（有 PITR） |
| 11 | 现在就升级 Swift SDK 拿进度条吗？ | **不，第二期升** | 2.19 重写了数据流，会波及三条在线字节流；第一期先用「转圈 ＋ 已发出」 |
| 12 | Mac sandbox 加 `files.user-selected.read-write` | **加**，你先在 Mac 上装一版看 Santa 放不放 | 不加 Mac 上选不了文件也存不了文件；签名变化对 Santa 的影响没验证过 |

---

## 8. App 端实现备注（2026-12-14，**协议没有变更**）

App 第一期按本文 §2 的协议原样实现（提交 4bc6e60 / 712e170）。下面几条是协议里没写死、App 这边做了选择的地方，
写出来给服务端对齐用 —— **都不需要服务端改协议**，服务端照 §2 做即可：

1. **大小上限按 10^6 判**：文件 ≤ 50 000 000 字节、图片 ≤ 20 000 000 字节。服务端按 MB 还是 MiB 判都行，App 不会放过服务端要拒的。
2. **`cc.file.up`**：流 id ＝ att id（小写 UUID，36 字符，满足 `REF_RE`）；attributes 恒带 `kind`、`orig="0"`，只有图片且宽高已知才带 `w` / `h`（压缩后的像素）；
   `name` 是文件名（图片压过以后扩展名改成 `.jpg`，相册 / 拍照 / 粘贴的图名字形如 `IMG_20261214_163100_1.jpg`）；`mimeType` 图片是 `image/jpeg`（GIF 原样 `image/gif`）。
3. **ack 等不到不算失败**：字节流发完后最多等 `cc.file.ack` 15 秒，等不到照样发 `cc.post`（服务端缺就回 `missing`）。ack 是 `too_big` / `bad_sender` / `failed` 就直接判失败、不发 `cc.post`。
4. **`cc.post`**：`text` 去首尾空白，空了不带这个键；`missing` 只重传一次再发，第二次还 `missing` 就判失败。RPC 报 1400（方法没注册）时 App 显示「服务端还不支持收附件」。
   重试用**同一个 cid**（依赖 §2.1「cid 去重、重试幂等」）。
5. **本机发的那条**：App 发送时就在本地记一行段 id `cca-<cid>`（带 atts）。服务端把 `cc.line.atts` / `lk.transcription` 发不发回给发送方都行，同 id 合并；
   补拉回来的 `cca-<cid>` 本机认得出、不重画。
6. **兜底字怎么去**：行带 `atts` 时，App 把 `text` 里的「[图片] 名」「[文件] 名」「[视频] 名」「[语音] 名」「📎 名」（名＝某个附件的 name）
   和裸的「[图片]」「[文件]」「[图片] ×N」去掉，剩下的才当说明画成文字气泡（飞书原始的 `[Attached image: …]` 也会先换成占位再去）。
   **请服务端的兜底字只用这几种写法**（§2.2 / §3.3 的例子「[图片] ×3 帮我看看」「[图片] chart.png」都在其中），不然标签会漏进说明里。
7. **缩略图**：在线时等服务端主动推；本地没有（历史补拉、当时不在线）就用 `cc.file.get {variant:"thumb"}` 取，同时最多 2 个在取。
   原件的文件名取字节流的 `name`（App 会去掉路径分隔符），请填原始文件名。
8. **`cc.line.atts` 没赶上**：实时那条 `lk.transcription` 到了但没有对应的 `cc.line.atts` 时，App 先按文字画（占位），之后补拉带 `atts` 再换成图。

## 9. 协议变更记录（服务端实现时，2026-12-14）

服务端第一期（CloseCrab d4927b2 / 3b751df / 13ee8fd）按 §2 实现。下面是**在 §2 之外多出来的**几处，都是加法，
没有改动已有键名、topic、取值；App 按 §8 的处理（未知错误一律当失败）不用改：

1. **`cc.post` 多一个错误值 `"bad_request"`**：参数不对（cid / att id 不满足 `REF_RE`、`atts` 不是数组、text 超 2000 字、
   text 和 atts 都空）或调用方不是 App identity。§2.1 只列了 `missing` / `too_many` / `not_ready`。
2. **`cc.post` 遇到已知失败的附件不等满 30 秒**：某个 att id 的 `cc.file.ack` 已经回过 `too_big` / `failed` / `bad_sender`，
   立刻回 `missing`（`ids` 里就是它）。语义不变，只是快。
3. **`cc.file.get` 的失败回包带上 `id` / `variant`**：`{"ok":false,"id","variant","error"}`；对**文件**要 `variant:"thumb"`
   回 `"bad_request"`（第一期只有图片有缩略图）。
4. **`kind` 可能被服务端从 `image` 改成 `file`**：App 说是图、但 Pillow 打不开（坏图、没装 HEIC 解码的 HEIC）时，
   附件元数据（`cc.line.atts` / 影子 `atts`）里写 `file`，交给模型的是 `[Attached file: …]`，也没有缩略图。
5. **bot 发的 `ccf-` 行**的兜底文字：每个附件一行「[图片] 名」/「[文件] 名」，有 caption 另起一行写在它下面
   （去掉「[图片] 名」之后剩下的就是说明，符合 §8 第 6 条）。
6. **`cca-<cid>` 的 `cc.line.atts` / `lk.transcription` / 缩略图不回给发送方**（§8 第 5 条说两种都行）。

## 来源

- LiveKit 字节流：<https://docs.livekit.io/transport/data/byte-streams/>
- LiveKit 数据包：<https://docs.livekit.io/transport/data/packets/>
- LiveKit RPC：<https://docs.livekit.io/transport/data/rpc/>
- LiveKit 配额：<https://docs.livekit.io/deploy/admin/quotas-and-limits/>
- Swift SDK CHANGELOG：<https://github.com/livekit/client-sdk-swift/blob/main/CHANGELOG.md>（2.3.0 / 2.15.0 / 2.19.0 / 2.20.0 条目）
- Python SDK releases：<https://github.com/livekit/python-sdks/releases>（rtc-v0.20.0）
- Claude vision 限制：<https://docs.claude.com/en/docs/build-with-claude/vision>
- 飞书帮助中心：[360045202373](https://www.feishu.cn/hc/zh-CN/articles/360045202373)（会话传文件 100 GB、拖拽、预览内测）、[823065501904](https://www.feishu.cn/hc/zh-CN/articles/823065501904)（不压缩、下载原图、存储空间）、[543065627076](https://www.feishu.cn/hc/zh-CN/articles/543065627076)（消息保存期）、[360049067549](https://www.feishu.cn/hc/zh-CN/articles/360049067549)（云文档上传与预览上限）
- 飞书开放平台：[上传图片 10 MB](https://open.feishu.cn/document/server-docs/im-v1/image/create)、[上传文件 30 MB](https://open.feishu.cn/document/server-docs/im-v1/file/create)；消息资源下载 100 MB 上限来自镜像和摘要，原页面是 JS 渲染、没读出正文
- Apple：[PhotosPicker](https://developer.apple.com/documentation/photosui/photospicker)、[preferredAssetRepresentationMode](https://developer.apple.com/documentation/photosui/phpickerconfiguration-swift.struct/preferredassetrepresentationmode)
- 本仓库和 CloseCrab 代码的行号都按 2026-12-14 16:40 HKT 的 HEAD（App 6de1aae）

**没查到 / 没验证的**：

- 飞书一次最多发几张图、发送时的「原图」开关细节
- `.compatible` 是否保证把 HEIC 转成 JPEG
- ~~自建 SFU 字节流的实际吞吐~~ → 12-14 已实测（§5 第 0 步）；App 真机上行时间仍未测
- compute 服务账号能否 signBlob
- entitlement 变化对 Santa 的影响
- 12 MP 照片压缩后的实际大小
