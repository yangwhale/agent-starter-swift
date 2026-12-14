# Termius 调研：CloseCrab App 能借鉴什么（2026-12-14）

> 起因：Chris 12-14 21:44 发来手机上 Termius 图标的截图，说「研究一下这个」。上下文是他嫌 App 的文件查看器
> 没有语法高亮，问 iOS 上有没有现成的编辑器、终端控件。代码高亮方案（highlight.js / Prism / Shiki /
> Runestone / STTextView / CodeEditSourceEditor / Highlightr）另有调研，本文不重复，只看「终端＋文件」这一类。
>
> 本文只做调研，不含代码改动。每条事实后面标了来源；**「推断」**两个字表示是我从证据推出来的，不是官方说法。

## 结论先说

1. **Termius 闭源。** 桌面端（Linux 版已拆包核实，macOS 应同源）是 **Electron ＋ xterm.js ＋ React**，SSH 走自家原生模块
   `libtermius`（底下是 libssh2）。iOS 端 **8.0.3 起终端渲染换成了 libghostty**。
2. **对我们最有用的组件是 SwiftTerm（MIT）**，可以直接拿来用：纯 Swift、SPM 引入、iOS 和 macOS 都有现成的视图。
   备选 libghostty-vt（MIT，Termius iOS 和 JetBrains 都在用），但它是 C 库，渲染要自己写，接入成本高得多。
3. **步骤页里的 ANSI 彩色输出（4a）现在做不出价值：** 本机近 3 天 300 个会话记录里，工具结果中**一个 ANSI 转义都没有**，
   而且服务端只给 App 发结果的第一行、截 100 字。不用引入终端控件。
4. **真正值得做的是「只读终端」tab（4b 只读那半）：** 看后台任务 / 训练作业的实时输出。这类输出有 `\r` 进度条和颜色，
   必须用真终端模拟器才能显示对，正好用 SwiftTerm。交互式 shell 仍然**不推荐**做在 App 里。
   真需要 shell 的时候，用手机上已经装着的 Termius 直接 SSH 过去，比我们自己重做一个更安全、更好用。
5. **文件浏览（4c）走 bot 的 LiveKit RPC 做只读，不走 SFTP。** Termius 在 iOS 上看远程文件的体验本身就不好：要先下载，
   再用别的 App 打开，改完还得手动传回去。这一点不值得照抄。

---

## 1. Termius 有哪些功能

| 功能 | 现状 | 来源 |
|---|---|---|
| 平台 | macOS、Windows、Linux、iOS/iPadOS、Android | [termius.com](https://termius.com/) |
| 连接方式 | SSH、Mosh、Telnet、Serial、SFTP、本机终端（Local Terminal） | [Connecting to a server](https://docs.termius.com/organize-and-connect-to-hosts/connecting-to-a-server) |
| SFTP | 五个平台都有。桌面是左右双栏、可拖放；手机能开多个 SFTP tab；终端和同一台机器的 SFTP 一键切换 | [Managing files with SFTP](https://docs.termius.com/organize-and-connect-to-hosts/managing-files-with-sftp) |
| 远程文件编辑 | **桌面**：双击或「Open with」打开，先下到本地临时目录，检测到改动后提示传回（7.27 版、2021-11 上线）。**iOS**：长按→Download，到 Transfers 里点开，交给**别的 App** 编辑，存好后回 SFTP 手动 Upload。**Android**：另外可以在终端里用 vi / nano 等直接改 | 同上；[ideas.termius.com SFTP file editor](https://ideas.termius.com/c/26-sftp-file-editor) |
| 内置代码编辑器 / 语法高亮 | **官方文档里没有提到内置编辑器**，iOS 明确是交给别的 App 改。桌面安装包里也没找到 CodeMirror / Monaco / Ace 这类编辑器库（推断：桌面也没有带语法高亮的内置编辑器，「Open with」用的是系统里的编辑器）。changelog 里说的 "IP address syntax highlighting" 指的是**终端输出**里给 IP 地址上色 | 拆包见 §2；[desktop changelog](https://docs.termius.com/changelog) |
| iOS 文件预览 | 5.8.0 起能在 SFTP 里直接预览远程文件，包括播放音视频 | [iOS changelog](https://docs.termius.com/changelog/ios) |
| Snippets / 历史 | 存命令片段、一键执行；命令历史可以直接执行、粘贴不执行或存成 Snippet | [Mobile terminal](https://docs.termius.com/terminal/mobile-terminal) |
| 端口转发 | 本地 / 远程 / 动态转发；iOS 上进行中的转发规则显示在 Live Activity 里（5.8.0） | [Port forwarding](https://docs.termius.com/organize-and-connect-to-hosts/port-forwarding-and-tunneling)；iOS changelog |
| 多端同步 | Hosts、Groups、密钥、Snippets、端口转发规则、Known Hosts 端到端加密存进 Vault 同步；密钥 / 密码同步可以关掉 | [docs 首页](https://docs.termius.com/)；[Launch HN 创始人回复](https://news.ycombinator.com/item?id=20118727) |
| 自动补全 | 「IDE-style Autocomplete」：常用命令、参数、路径 | [termius.com](https://termius.com/) |
| AI | iOS 5.3.0 起支持用自然语言生成命令（会参考主机系统和 shell 类型）；6.3.0 把 AI 面板挪到键盘上方，加了生成历史，**还能选中终端输出的几行当作 AI 的上下文**；另有实验性 DevOps agent「Gloria」（2025-08，跑在 Termius Cloud，有限预览） | [New Touch Terminal on iOS](https://termius.com/blog/new-touch-terminal-on-ios)；iOS changelog；[Gloria](https://termius.com/blog/devops-ai-agent-gloria)；[AI Agent](https://termius.com/blog/ai-agent) |
| 免费功能 | 7.9.0 起，代理、Agent Forwarding、Host chain、Serial 改为免费 | iOS changelog |

**三个平台的差异：**

- **iPhone**：触屏终端（下面 §4d 详细说）。侧边面板从键盘上方弹出，里面是 Snippets、历史、主题。
- **iPad**：同一套功能，侧边面板放在屏幕**右边**；支持硬件键盘和鼠标选字。
- **Mac / 桌面**：Electron 版。水平 tab、Vault、命令面板（[Termius X 博客](https://termius.com/blog/termius-x)），可以分屏、Focus mode，SFTP 双栏。

## 2. 技术栈

### 是否开源：否

- GitHub 组织 [github.com/termius](https://github.com/termius) 下 15 个仓库，没有客户端源码。原来唯一的公开仓库 `termius-cli`
  已经归档，其余是 fork 和运维脚本。
- 第三方 issue 也写得很明确：「the Termius app is closed-source」（[vim-oscyank#60](https://github.com/ojroques/vim-oscyank/issues/60)）。
- 安装包里自家原生模块的 `package.json` 写的是 `"license": "Proprietary"`（见下）。

### 桌面端：Electron ＋ xterm.js（拆包核实）

拆的是 Flathub 清单指向的 Snap 包（`termius-app` **9.38.2**，x86_64，[flathub/com.termius.Termius](https://github.com/flathub/com.termius.Termius)）：

- Flathub 清单写着 `base: org.electronjs.Electron2.BaseApp`，启动命令是 `zypak-wrapper.sh /app/extra/termius/termius-app`（zypak 是给 Electron / Chromium 沙箱用的）。
- 包里有 `chrome_100_percent.pak`、`icudtl.dat`、`resources/app.asar`，是典型的 Electron 结构。
- `app.asar` 里有 `ui-process/assets/xterm-<hash>.js`，打包后的 JS 里能搜到 xterm.js 的内部类名（`BufferLine`、`.xterm-viewport`、`.xterm-accessibility-tree` 等），另有 `react-dom`。**终端是 xterm.js。**
- `app.asar.unpacked/node_modules/@termius/` 下面的原生模块：
  - `libtermius`：`termius.node` ＋ `libssh2.so.1`，版本写 `1.9.0-electron-21.0.0`，`license: Proprietary`。**SSH 用的是 libssh2。**
  - `node-pty`（本机终端）、`mosh`（`moshclient.node`）、`libfido2`（硬件密钥）、`keytar`（系统钥匙串）、`mac-single-sign-in`。
- 字体：自带一批 Nerd Font（JetBrains Mono、Fira Code、Meslo LGS、Sauce Code Pro、Caskaydia Cove、Ubuntu Mono 等）和 Operator Mono。

**macOS 是不是 Electron：** 我没拆 Mac 包。推断是：changelog 是 Windows / Linux / macOS 共用一份；Linux 包里就带着
`mac-single-sign-in` 模块，说明这是三平台共用的代码。2019 年 Launch HN 的评论里也有用户直接说它是 Electron app。

### iOS 端：8.0.3 起用 libghostty

- iOS changelog 8.0.3：「Introducing a new terminal rendering engine, powered by libghostty, that's faster, smoother, and more accurate.」（[iOS changelog](https://docs.termius.com/changelog/ios)。changelog 页面上没写日期；现在最新是 8.2.0）
- 8.0.3 以前用的是什么引擎，官方没有说。博客提到 iOS 终端「since 2012」已经重做了三次，比 SwiftTerm（2020 年前后才出现）早，所以**不太可能用过 SwiftTerm**（推断，没有证据）。
- **用 SwiftTerm 的不是 Termius。** SwiftTerm README 点名的用户是 Secure ShellFish、La Terminal、CodeEdit。
- iOS 的开源许可列表我没能看到（要在真机上打开 App 看），网上也没有人整理过。

## 3. 同类开源组件

| 组件 | 是什么 | 许可证 | 平台 / 状态 | 谁在用 | 来源 |
|---|---|---|---|---|---|
| **SwiftTerm** | VT100 / xterm 终端模拟器。引擎和界面无关，自带 UIKit（iOS）和 AppKit（macOS）的视图，另有 headless 和 WASM 版 | **MIT** | SPM；2.0 API；1.8K star，2026-12-13 还有提交 | Secure ShellFish、La Terminal、CodeEdit（README 原文） | [GitHub](https://github.com/migueldeicaza/SwiftTerm) |
| **libghostty-vt** | 从 Ghostty 抽出来的终端模拟 C 库，**只管解析和状态，不带渲染**。1.0 版 C ABI 稳定；可以编译掉输入、选择、搜索等模块做「只读查看器」，体积约减半 | **MIT**，运行时只依赖 libc | 要用 Zig 编译成 xcframework；有社区 Swift 绑定 | Termius iOS、JetBrains IDE 终端、OrbStack 等 | [Libghostty 1.0](https://mitchellh.com/writing/libghostty-1-0)；ghostty 仓库 MIT |
| **hterm** | Chromium 的 JS 终端，Blink Shell 放在 WebView 里用 | BSD 系（Chromium libapps） | — | Blink Shell | [docs.blink.sh](https://docs.blink.sh/what-is)；[blinksh/blink](https://github.com/blinksh/blink) |
| **Blink Shell** | iOS 上开源的完整终端 App（Mosh ＋ SSH），渲染用 hterm | **GPL-3.0**，**不能拿来嵌进我们的闭源 App** | iPhone / iPad | — | [GitHub](https://github.com/blinksh/blink) |
| **xterm.js** | Web 终端，VS Code、Termius 桌面版都在用 | **MIT** | Web；要放进 WKWebView | VS Code、Termius 桌面 | [xtermjs.org](https://xtermjs.org/)；GitHub MIT |
| **swift-nio-ssh** | Apple 官方的纯 Swift SSH 协议实现（偏底层） | Apache-2.0 | 活跃 | SwiftTerm 的 iOS 示例用它接 SSH | [GitHub](https://github.com/apple/swift-nio-ssh) |
| **Citadel** | 在 swift-nio-ssh 上封了一层客户端 / 服务端 API，含 SFTP | MIT | 2026-06 有提交 | — | [GitHub](https://github.com/orlandos-nl/Citadel) |
| **NMSSH** | ObjC 包的 libssh2 | MIT | **最后一次提交在 2024-03，基本不维护了** | — | [GitHub](https://github.com/NMSSH/NMSSH) |

许可证和 star 数用 GitHub API 在 2026-12-14 查的。

**我们怎么选：** 要在 App 里嵌终端视图，**首选 SwiftTerm**。理由是 SPM 一行引入；iOS 和 Mac 两个视图都有，
我们 App 本来就是 iOS ＋ Mac 双端；MIT 许可，闭源商用没问题；纯 Swift，不用另配 Zig 工具链。
libghostty 更准、更快，但渲染层要自己写（或者等社区的 Swift Metal 渲染器成熟），对「只读看日志」这种需求来说太重了。
**我们不需要 SSH 库**：App 和 bot 之间已经有 LiveKit 通道，见 §4b、§4c。

## 4. CloseCrab App 能借鉴什么

### (a) 步骤页 / 日志里的 ANSI 彩色输出：**现在不做**

先核对数据，结论是 **App 根本收不到 ANSI**：

- 服务端 `closecrab/core/step_format.py` 的 `format_step` 只发工具结果的**第一行、截 100 字**
  （`first = raw.strip().split("\n")[0][:100]`）。完整的彩色输出根本到不了 App。
- 本机 `~/.claude/projects` 下近 3 天大于 10 KB 的会话记录抽了 300 个，搜 `\u001b[`，**命中 0 个**。
  原因是 Claude Code 跑命令时没有 TTY，大多数工具会自动关掉颜色。是 CLI 主动剥掉的还是命令本来就没输出颜色，我没有区分。
- App 里也没有任何 ANSI 处理代码（`grep` 过 `VoiceAgent/`）。步骤页的「终端风格」是 `CCTermLines.swift`
  照 Claude Code CLI 的写法自己画的，不是终端模拟。

**建议：** 不引入 SwiftTerm。只加一道保险：步骤文本进来时剥掉 `ESC[…m`，免得以后哪天出现乱码，大约 10 行正则。
如果以后服务端改成发完整结果、而且里面真有颜色，写一个只解析 SGR（颜色、粗体）、转成 `AttributedString`
的小解析器（约 150 行，半天）就够了。SwiftTerm 是整块的终端视图，塞不进 SwiftUI 列表里的一行。

| 工作量 | 风险 | 依赖 / 许可 |
|---|---|---|
| 剥 ANSI：< 1 小时；SGR 解析器：约半天 | 很低 | 无 |

### (b) sidebar 加「终端」tab

拆成两件事来看。

**b1. 只读终端：推荐做，放第三期**

- **看什么**：后台任务和长跑作业的实时输出，比如 `run_in_background` 的命令、训练 / 编译日志，或者 bot 自己的 `bot.log`。
  这类输出里常有 tqdm 进度条（用 `\r` 回到行首覆盖）、颜色、清屏。纯文本显示会叠出几百行重复的进度，
  只有真正的终端模拟器能显示对。**这正是 SwiftTerm 的用武之地。**
- **怎么接**：
  - 服务端新开一个 RPC（暂名 `cc.term.open {source}`）。`source` 只能取**白名单里的 id**（某个后台任务 / bot.log），
    **不接受任意路径或命令**。
  - 原始字节用 LiveKit 字节流推给发起请求的那台 App，跟现在 `cc.file` 一样只发给调用方。
  - App 端 `TerminalView` 用 `UIViewRepresentable` / `NSViewRepresentable` 包一层，**不把键盘输入回传**（只读）。
- **安全面**：只读，不开 PTY 输入，只能选白名单里的来源，等于「把后台任务输出文件 tail 给你看」。
  和 sidebar 设计里原来写的「只读日志 tab」风险一样，但显示效果好得多。
- 这个需求 sidebar-design.md 里已经有了（§376「只读日志 tab，替代终端，1–2 天」）。本文的补充是：**渲染直接用 SwiftTerm**，
  不要自己用纯文本凑。

| 工作量 | 风险 | 依赖 / 许可 |
|---|---|---|
| 服务端 1 天（白名单 ＋ tail ＋ 字节流）＋ App 1.5–2 天（SwiftTerm 包装、tab、断线重连）≈ **3 天** | 低（只读、白名单） | SwiftTerm，MIT ✅ |

**b2. 交互式 shell：仍然不推荐做在 App 里**

原来不做的理由（等于给手机一个服务器 shell）没有变，而且有一条更简单的路：**Chris 手机上已经装了 Termius。**
真要敲命令，用 Termius 直接 SSH 到 bot 那台机器，SSH 密钥、Mosh、快捷键栏全都现成，安全模型也成熟。
我们自己做一套，要承担的是整条「LiveKit → 服务端 PTY」链路的安全责任，体验还不如 Termius。

如果以后一定要做，最低要求：

1. 只开**专门的低权限用户 / 容器**，不给 bot 自己的账号。
2. 每次打开都要 **Face ID 确认**，并且同时往飞书推一条「有人开了 shell」的通知。
3. 空闲 5 分钟自动断开；完整录屏（SwiftTerm 自带的 `termcast` 用 asciinema `.cast` 格式录）存档备查。
4. 只认 App identity，参照 `cc.reply.got` 现有的做法。

| 工作量 | 风险 | 依赖 / 许可 |
|---|---|---|
| 1–1.5 周（PTY、输入回传、resize、鉴权、审计） | **高** | SwiftTerm，MIT |

**一个便宜的折中（要先验证）：** App 里放一个「用 Termius 打开」按钮，用 `ssh://user@host` 唤起 Termius。
**Termius 是否支持 `ssh://` 唤起，我没查到官方文档**，只有第三方 issue 里一句「Termius 支持」
（[webssh#557](https://github.com/isontheline/pro.webssh.net/issues/557)），要在真机上试过才算数。

### (c) 文件浏览和编辑：做只读浏览，走 RPC，不走 SFTP

- **Termius 的做法不值得照搬。** 它在 iOS 上是「下载 → 交给别的 App → 手动传回」，桌面上也是下载到临时目录再用外部编辑器改
  （见 §1）。它能做这么重，是因为它本来就持有 SSH 凭据。我们的 App 没有、也不应该有 bot 机器的 SSH 凭据。
- **建议做法**：新增两个 RPC，`cc.fs.list {path}` 列目录，`cc.fs.get {path}` 复用现有的 `cc.file` 字节流和缓存。服务端负责把关：
  - 根目录白名单：bot 的工作目录、`~/agent-starter-swift`、`~/CloseCrab` 等，按 bot 配置；
  - 黑名单：`.env`、`*.key`、`~/.ssh`、`credentials*.json`、`~/.claude.json`、`config/secrets` 相关；
  - 单文件大小上限：参照附件那一期，比如 5 MB；
  - 只读，不提供写接口。
- 打开文件后用另一份调研选定的高亮方案显示。Termius 唯一值得学的是 iOS 5.8.0 那个**在 SFTP 里直接预览**的体验：
  点一下就看，不用先下载。
- **写**（在 App 里改文件）不建议做：这件事交给 bot 做更合理，「帮我把这行改成…」。

| 工作量 | 风险 | 依赖 / 许可 |
|---|---|---|
| 服务端 1 天 ＋ App 1.5–2 天（目录列表、面包屑、接现有文件查看器）≈ **3 天** | 中（路径穿越、泄露秘密文件，靠白名单 / 黑名单 ＋ `realpath` 校验来挡） | 无新依赖；高亮看另一份调研 |

### (d) Termius 界面和交互里值得学的

来源都是 [Mobile terminal 文档](https://docs.termius.com/terminal/mobile-terminal)、[New Touch Terminal 博客](https://termius.com/blog/new-touch-terminal-on-ios) 和 [iOS changelog](https://docs.termius.com/changelog/ios)。

| Termius 的做法 | 我们怎么用 | 值不值 |
|---|---|---|
| **选中终端里的几行，当作 AI 上下文**（6.3.0） | 步骤页 / 只读终端里长按选几行 →「问 bot」：把选中内容带进下一条消息。这条最贴合我们「人跟 bot 对话」的定位 | **高**，App 端约 1 天 |
| 键盘上方的 **AI 面板 ＋ 语音输入** | 我们本来就有按住说话和快捷回复栏，思路一样，不用另做 | 已有 |
| **整个界面跟着终端配色走**（5.7.0：每个元素都跟随所选主题） | 只读终端 tab 的背景、tab 栏跟终端主题保持一致，别让终端像一块贴上去的黑板 | 中，做 b1 时顺手 |
| **按主机记住主题 / 字体 / 字号** | 按 bot 记终端主题和字号 | 低，做 b1 时顺手 |
| 自带 **Nerd Font**（JetBrains Mono、Fira Code、Meslo 等） | 只读终端里显示 Powerline / 图标字符需要 Nerd Font。JetBrains Mono 是 OFL 许可，可以打包；注意 App 体积 | 中 |
| **键盘附加栏**：4 个键一组、可以排序和自定义；**按住空格拖动 = 方向键**，还分三档速度；双击 = Tab；音量键可以绑定动作 | 只在做交互式 shell 时才用得上。只读终端用不上 | 现在不需要 |
| 进行中的端口转发放进 **Live Activity** | 我们已经有 Live Activity。后台任务进度可以考虑放进去（另议） | 另议 |

## 5. 汇总

| # | 建议 | 推荐度 | 工作量 | 风险 | 依赖 / 许可 |
|---|---|---|---|---|---|
| a | 剥 ANSI 当保险；不引入终端控件 | 做（很小） | < 1 小时 | 很低 | 无 |
| b1 | 只读终端 tab（后台任务 / 日志），SwiftTerm 渲染 | **推荐，放第三期** | ≈ 3 天 | 低 | SwiftTerm，MIT ✅ |
| b2 | 交互式 shell | 不推荐；需要 shell 时用 Termius | 1–1.5 周 | 高 | SwiftTerm，MIT |
| b2' | 「用 Termius 打开」按钮 | 先在真机验证 `ssh://` 能不能唤起 | 半天 | 低 | 无 |
| c | 只读文件浏览（`cc.fs.list` / `cc.fs.get`，白名单） | 推荐 | ≈ 3 天 | 中 | 无新依赖 |
| d | 选中几行「问 bot」 | 推荐 | ≈ 1 天 | 低 | 无 |

**不能用的：** Blink Shell 是 GPL-3.0，不能嵌进闭源 App。NMSSH 已经不维护。Termius 闭源，没有可复用的代码。

## 没查清的

- Termius **macOS** 版是否 Electron：没拆 Mac 包，是推断（理由见 §2）。
- Termius iOS 8.0.3 **以前**用的是什么终端引擎；iOS App 里的开源许可列表（要真机打开看）。
- Termius 是否支持被 `ssh://` 链接唤起。
- 8.0.3 的发布日期（changelog 页面上没有日期）。
