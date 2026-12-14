# 离线测试

**这台开发机是 Linux、没有 Xcode** —— SwiftUI 和 LiveKit 一行都编不了。
能离线验证的只有纯逻辑，所以规则尽量往只依赖 Foundation 的文件里塞：
写在 View 里的东西，在真机跑之前没有任何人能说它对不对。

目前三个被测文件，都在 `VoiceAgent/CloseCrab/` 下：

| 被测 | 测试 | 条数 | 覆盖什么 |
|---|---|---|---|
| `CCRoomSelection.swift` | `CCRoomSelectionTests.swift` | 26 | 名单规范化的两条不变量、顺序稳定性、去重、幂等、勾选 toggle 四种情形、方块那圈颜色的优先级、多房间槽位增删计划 |
| `CCLook.swift` | `CCLookTests.swift` | 45 | 四段天色的八个边界、越界输入折回、「还有多久换」含跨夜、背景选项解析、rawValue 往返无损 |
| `CCMotionPolicy.swift` | `CCMotionPolicyTests.swift` | 56 | 「减弱动态效果」的 2×2 真值表、开关关闭时 decorative 不参与决策、开关打开时两档必须有区分度、幂等 |
| `CCVisibilityPolicy.swift` | `CCVisibilityPolicyTests.swift` | 93 | 「关要慢、开要快」的不对称、宽限期边界、回前台清零不累计、inactive→background 不重置、deadline 排定时器（含已隐藏返回 nil、晚醒不为负）|
| `CCAvatarState.swift` | `CCAvatarStateTests.swift` | 75 | 四个状态的解析（大小写/空白/未知值）、`unknown` 与 `off` 不能合并、「报错」和「显示画面」都必须同时看用户自己的开关、rawValue 与服务端逐字对齐 |
| `CCAvatarRoles.swift` | `CCAvatarRolesTests.swift` | 48 | 双击的互斥语义（含「抢过来再双击是全关不是弹回」）、**关掉的角色必须显式写 `false`**、老键只镜像 principal、存盘规范形与解析容错、角色 rawValue 与服务端 `policy.py` 逐字对齐 |
| `CCReconnectPolicy.swift` | `CCReconnectPolicyTests.swift` | 18 | 断线重连：退避单调、封顶、**不设次数上限**、2×2×2 真值表（用户挂断不连、SDK 自己重连时 app 不插手、已在连时不重复发起）|
| `CCPresence.swift` | `CCPresenceTests.swift` | 52 | 在线小圆点五态：挂断灰不是红、断线想连是红、刚连上质量未知是绿、SDK 重连是黄；非 connected 时不看 bot/质量；读屏文字齐全且互异 |
| `CCFaceMood.swift`（＋`CCPresence.swift`） | `CCFaceMoodTests.swift` | 311 | 活脸八张脸：没连上不看残值、**连着但 bot 不在＝睡着**、**「在听」压过「等你」**（原固件 listening 压过 needs_you）、「等你」压过「在说话」、静音不画说话、「刚干完」3 秒窗口左闭右开且时间倒退不算；128 行真值表对照参考实现；叮声只认边沿（刚连上第一份不叮、wait 挂着不重复叮、干完必须带总结）、3 秒去重按房间×事件分键 |
| `CCFaceMotion.swift`（＋`CCFaceMood` `CCPresence` `CCFaceGrokEyes` `CCMetalGlow`） | `CCFaceMotionTests.swift` | 276 | AgentTouch 移植的数逐字对原固件：眨眼 320 ms／闭 134 ms、GCFG 间隔与进场先眨、胶囊干活眨 grok 不眨；扫视 3.8 s；问号 / 省略号点阵逐位对 glcdfont；**空闲满 10 分钟每 2–5 分钟「没人理」4.5 秒**（只插进空闲、叹气算一次换状态）；表情池 V0 进场、绝不连着同一张、needs ≥3 s、180 ms 过渡；grok 弹簧按原固件 30 fps 半隐式欧拉推（第一帧 0.262、过冲 1.6%、第 11 帧贴死）、池子首张进场、眨眼绕质心压扁；**眼白下沿恒为 271＋浮动**；减弱动态时画面不随时间变；小尺寸无心情道具但有头饰；遮罩不透明度层次与「切口＝挖掉」；跟声音柱子共用的阴影参数 |
| `CCLiveActivityPolicy.swift` ＋ `CCLiveActivityState.swift`（＋`CCPresence` `CCFaceMood` `CCFaceMotion` `CCFaceGrokEyes`） | `CCLiveActivityPolicyTests.swift` | 324 | 锁屏实时活动：开 / 关 / 换卡 64 组合全表（**断线重连不关、挂断才关**、用户划掉这一轮不再开、7.5 小时换卡边界）；划掉 vs 系统收走 vs 关开关三者分开；节流「至少隔 1 秒、最后一份一定推出去」（300 串随机变化模拟）、10 分钟续期必须短于 15 分钟过期、**后台推的只给 25 秒过期**（2026-10-06：系统约 20 秒后不收后台更新；过期版写「后台中 · 打开 app 看最新」、保留暂停 / 重播、不画睡脸灰点，8 条变异全杀）、浮点舍入不原地打转；计时起点吃掉服务端 `sec` 抖动；断线时状态行 / 子任务数不用残值；截断按字符；**认不出的心情字符串整份照样解码**（新 app ＋ 旧扩展）；最坏情况编码 < 2 KB；小圆点颜色 app / 扩展同一份；从 `nonisolated` 上下文可用；**语音播放进度**（2026-10-05）：在播时卡片自己走、只在开始 / 暂停 / 继续 / 换段 / 总长未知→已知 / 总长变 >1 秒 / 偏差 >2 秒时推（端到端模拟：48 秒一段中间暂停一次只推 4 次）、总长未知不画条、偏差与总长容忍的开闭边界、旧 app 的卡（从旧结构体编出的 JSON）新扩展照样解码；**等你回话提醒**（2026-10-05）：只在「非等你 → 等你」跃迁提醒、断线 / 睡着 / 首次看到不算、同一句 60 秒左闭右开去重（分房间、去空白、时钟倒退不算）、前台看着不提醒，端到端心情序列数提醒次数；**快捷回复**（卡片侧，规则本身见下一行）：只在等你时出、「已回复」期间按钮收起、两个新可选字段不在等你时不进 JSON、新旧 app / 扩展互相解码 |
| `CCQuickReply.swift`（＋`CCFaceMood` `CCPresence`） | `CCQuickReplyTests.swift` | 33 | 快捷回复的**共用规则**（app 主界面那两颗按钮和锁屏卡片同一份）：两句完整原句与简写、只认脸是「等你」（断线残值 / 按住说话都不出，拿真 derive 走）、「已回复：<完整原句>」恰好 3 秒左闭右开且窗口内不管还等不等都显示、过窗还在等就重新出按钮、提示句去空白截 40；6 条变异全杀 |
| `CCAskNotifyPolicy.swift`（＋`CCQuickReply` `CCFaceMood` `CCPresence`） | `CCAskNotifyPolicyTests.swift` | 74 | 「bot 在等你」本地通知（2026-10-06）：**按边沿发**（一句挂 5 分钟只响 1 次、过 60 秒也不自己再响）、前台时出现的问题切后台不补发、找网络不发不撤（重连回来同一句不算新问题）、挂断 / bot 不在才撤、回答过就撤但旧回复撤不掉新问题、同房间同句 60 秒左闭右开去重（去空白、时钟倒退不算、撤通知不清去重记录）、按住说话不算在等（拿真 derive 走）；按钮跟主界面同一份、按下标从 userInfo 取回完整原句、越界 nil；category id 跨进程稳定（期望值用 Python 独立算）、字段边界不撞；14 条变异全杀（1 条编译期、1 条靠越界崩溃） |
| `CCVoiceNoteRules.swift` | `CCVoiceNoteRulesTests.swift` | 98 | 「按住说话」录一段发 bot（2026-12-07）：跟服务端逐字对齐的 topic `cc.voice` / `<房间>-speaker` / 512 字节–5 MB 上下限；没连上 / 麦常开 / 准备·录·发中不接新按下、结果提示期间接；多短都发（不判太短，会话没起来就松手才作废）；每档文案图标色调、「发送」只在真在录时出现、热键 / 手表开麦时显示「松开结束」；准备中＋在录算「在听」；**客户端不判静音**（录到什么都发，交给服务端 chirp_3）；**上滑取消**（60 pt 左闭、0.8 回差、往下拖不算、阈值附近抖动轨迹不闪、红色只给松开取消）；首轮 6 条＋第二轮 6 条变异全杀 |
| `CCWatchProtocol.swift`（＋`CCVoiceNoteRules`） | `CCWatchVoiceTests.swift` | 44 | 手表按住录音、松手发送（2026-12-07）：transferFile metadata 往返（只认 kind=voice 且非空 id）、手机回的结果往返（失败带原因、空原因兜底、缺字段 / 类型错不认、跟 state 消息互不误认、plist 安全）；手表按钮：手机没连上 / 没房间压过待机和录音中、**压不过发送中和结果**，失败按钮只写「没发出去」原因放下一行截 14 字；5 条变异 4 杀 1 等价（`okv == 1` ↔ `okv != 0`，值域只有 0/1） |
| `CCChatSyncRules.swift`（＋`CCChatHistory`） | `CCChatSyncRulesTests.swift` | 42 | 断线补拉聊天记录（2026-12-10，服务端 `cc.history`）：RPC 名 / 入参键 / 回包字段跟 CloseCrab `app_chat_shadow` 逐字对齐（样本照服务端紧凑 JSON 抄）；缺字段的行跳过不作废整页、ok=false 照实报；**本地空就从 0 起不信存下的 seq**、seq 只往前走；**本地有这个 clip 的语音不画**、App 自己打的字 10 分钟闭区间内有同句不画（id 对不上）、飞书同步的 user 行不做文字去重；notice / tally 居中灰字、截短加省略号、notice 存盘往返不丢；5 条变异 5 杀 |
| `CCHistoryAudioRules.swift`（＋`CCChatSyncRules` `CCChatHistory`） | `CCHistoryAudioRulesTests.swift` | 51 | 历史行音频按需取回（2026-12-10，服务端 `cc.audio`）：RPC 名 / 字节流 topic / 入参键 / 回执字段 / `expired` 跟 CloseCrab `app_audio` 逐字对齐；ref 规则同服务端（防路径穿越）；回执→状态（过期≠失败）与气泡小字「音频已过期」；`ccv-<clip id>` 认、老版服务端编的 `x-` / 纯数字号不认、本机有的 clip 不画远端气泡；**本地只留最近 20 段、按最后取回 / 播放时间**（刚播放过的老段不删、入参顺序无关、同时刻按名字稳定）；补拉行带上 voiceRef、存盘往返、老数据照读；nonisolated 编译期断言；8 条变异 8 杀 |
| `CCStatusLine.swift` | `CCStatusLineTests.swift` | 26 | 聊天页底部状态行（2026-12-13，服务端 `cc.status`）：键名逐字对齐 CloseCrab `core/app_status.py`（样本照服务端紧凑 JSON 抄）；缺字段 / 小数 / 类型不对不作废整份、不是 JSON 对象才 nil；整行字同飞书卡片底部（忙带「⏱ 45s」、不足 1 秒「刚开始」、不忙不带耗时、worker / 模型空不写）；手机时钟慢不出负数；安全区 28pt 左闭（34 放、20 / 0 不放）；nonisolated 编译期断言；5 条变异 5 杀 |
| `CCTurnSteps.swift` | `CCTurnStepsTests.swift` | 70 | 步骤详情页（2026-12-14，服务端 `cc.bot.step` 的 `log` / `n` / `spawn`、`cc.bot.state.log`、RPC `cc.turn.steps`）：键名逐字对齐 CloseCrab `core/turn_steps.py`（样本照服务端实际输出抄）、老服务端的包照样解；一行分类（工具 / ↳ / 💬 / 省略行，「N 步」只数工具）；实时序号连续接、跳号记丢行、重叠只取没见过的、每个 agent 500 行只删自己的；完整版替换（带 subs 整换、不带而实时有子 agent 行时保留实时那份）；分层（派活那行换卡片、位置丢了补最后、这一轮没派过的不画（12-14 16:13）、孙 agent 进子 agent 页）；回复 ↔ 哪一轮（窗口里最后一条、没调工具不挂、下一轮开始截止、3 分钟宽限、只留 20 轮）；面包屑折叠；nonisolated 编译期断言；7 条变异 7 杀；**任务不串轮**（12-14：新一轮不抄上一轮快照的任务、只认说的是这一轮的快照、完整版的任务压过本地、老服务端带通道标记的去掉）、说的话去语气标签、命令行内块拆分；3 条变异 3 杀 |
| `CCTermLines.swift`（＋`CCTurnSteps`） | `CCTermLinesTests.swift` | 73 | 步骤详情页「终端」那块（2026-12-14 晚，照 Claude Code CLI 2.1.280 包里的原文）：工具名和参数（Edit→Update、Grep/Glob→`Search(pattern: "x", path: "y")`、WebFetch→Fetch、MCP→「服务器 - 工具 (MCP)」、Agent 按类型名、家目录换 ~）；结果配工具（一个结果配最早还没结果的工具、并排按先后、卡片吃掉它那份、省略行后不往前配、配不上的单独画）；出错认法（`Exit code N`、`<tool_use_error>` 去壳、普通输出不算）；折叠照 CLI `b()`（留 3 行、只多 1 行不折、按宽度软折、中文两格、`… +N lines` 单复数）；转圈 12 帧 120 ms、圆点 600 ms；6 条变异 6 杀；**真实样本**（12-14 13:53「不显示每一个 Agent 的步骤」排查）：jarvis 12:10 那一轮原样喂进来主页两张卡片、两个子助手页各 5 个 Bash 全配上结果、id 不重；完整版换过后后台子 agent 再来的包（log 指那一轮）接在它自己的页里；**行内标记**（12-15）：`` `代码` `` / `**粗体**` 去掉标记分段、代码里不认粗体、不跨行、配不上 / 空的原样留，4 条变异 4 杀；**相邻说的话拼成一块**（12-14 晚，Chris 20:38「日志都是半截的」）：tommy（agy worker）那一轮 Firestore steps 原样 89 行喂进来，61 行碎片拼成 1 块、一字不差（「PID `4」接「4345」）、块 id 用第一行、工具项一个不少；工具 / 卡片 / 省略行隔开，晚到的 ↳ 不隔开；按原文拼（切口的空格 / 换行留着）、拼完再去语气标签；8 条变异 7 杀，漏的「换项时清缓存」查证是冗余代码，已删 |
| `CCStepsTabs.swift`（＋`CCTurnSteps` `CCTermLines`） | `CCStepsTabsTests.swift` | 90 | 步骤详情页子助手 tab（2026-12-15，Chris：「点了以后不应该进入下一级……每次点击只切换 tab」）：没有子 agent 不出 tab、第一个永远「主助手」；编号表示属于谁（1、2、1.1、1.1.1）、排列按出现先后（新派的加在最后不插队）；位置丢了按第一行排；父亲对不上 / 成环不丢、编号不撞；描述空从快照 what 补；选中的没了回主助手；状态点同卡片规则（后台继续中＝在跑、跑完＝完成）、主助手按结局；步数取快照 n 和本地数的大者；tab 字按显示宽度截断；**计数「N 个子助手 · x 在跑 · y 完成」每个子 agent 恰好一个桶、加起来等于总数**（36 种 st×后台×结束组合全过），出错 / 中断 / 不明非 0 才写；真实样本 12-14 06:35 甲乙丙三个后台子助手：unknown → completed 计数跟着变（原来 0 在跑 0 完成）；9 条变异 9 杀 |；**回复气泡「步骤」图标角标**（12-15，Chris：「子助手在工作就等于主助手在工作」）：一轮结束后子助手还在跑 ⇒ 蓝底数字（超 9 写 9+）、全部完成不画、出错 / 中断全部结束后静态红点（看过后灭、看过又新出一个再亮、还有在跑的不出红点）、主助手还在跑不画、老一轮拿不到记录不画；**绝不误显示在跑**：只认此刻快照里 `st == running`（断线 / bot 重启后快照里没了 / 老服务端 unknown 都不算）、别的轮的子助手不算、换轮后按 `tu` 认（新一轮不把接过来的算自己的）、孙 / 曾孙助手按快照 `par` 补、后台命令不算；读屏「步骤，N 个子助手还在运行」；呼吸 1.5 秒、缩放 1.0–1.35、透明度 0.1–0.35；9 条变异 9 杀；**角标和步骤页同一套归属**（12-14 16:13 / 16:24 真实数据：16:11 那一轮步骤页只剩它自己派的那一个、计数＝角标；16:23 只调 SendMessage 的那一轮没有 tab、不造「Agent(子助手)」；快照里的孙助手两边都算、后台命令都不算），4 条变异 4 杀
| `CCTurnTitle.swift`（＋`CCTurnSteps` `CCTermLines` `CCChatText`） | `CCTurnTitleTests.swift` | 51 | 步骤页标题（2026-12-14 晚，Chris 21:55：「这一轮一步、这一轮两步，这有什么用呢？看不出任何信息」）：标题＝这一轮在干什么，**不再带步数**（步数只在信息卡片）；样本照 jarvis 12-14 Firestore 日志 `user` 原文抄：去通道标记（含双层）、inbox 合并包装（`[本轮有 N 件任务…]`「【1/2 · 来自 x】」）、`[系统事件]`，附件标记→「[图片]」路径不露，inbox 发件人不重复时前面加「x：」；第一行第一句（英文句点后跟空格才断、`v1.2` 不断）、去 markdown 和一两个字的口头语（「啊,」「好,」，「研究,」不动）；按显示宽度截断（页面 32 格≈16 字、tab 18 格≈9 字，「…」占 1 格、不留尾巴逗号、英文退到空格、超长单词硬切）；`<task-notification>` / 已结束没任务⇒「后台汇报」、没结束没任务⇒「这一轮」占位、自重启续接⇒「重启后续接」；开始时刻今天 / 昨天 / 今年 / 往年、跨零点跨年、手机时钟慢不写「明天」、时区跟日历走；nonisolated 编译期断言；14 条变异 14 杀（第一轮「未来不按今天」「不去尾巴逗号」漏，补了跨日未来和恰好落在逗号上的样本才杀） |
| `CCReplyMeta.swift`（＋`CCTurnSteps` `CCChatSyncRules` `CCChatHistory`） | `CCReplyMetaTests.swift` | 34 | 回复附加信息（2026-12-14，服务端数据包 `cc.reply.meta`，Chris：「后面的任务把前面那条的图标弄没」「声音归声音，文字归文字」）：解析样本照服务端紧凑 JSON 抄、`log` 缺 ≠ 空串；fid → log 账本同 fid 覆盖不挪位、只留 400、存盘往返；**回复 ↔ 哪一轮按服务端明说的挂**（明说的压过猜、空串＝不挂也不参与猜、被认领的轮次不再被猜走、本地没那一轮不挂、没调工具不挂、没明说的照老规矩），**12-14 15:30 真实时间线**：只靠猜时第一轮回复落进第二轮、后台短回报抢走第三轮，按明说的三条各挂各的；「待播」（没说排着 / 有本地音频 / 正在放 / 后排已轮到 / 超 10 分钟左闭 / 时钟倒退都不是）；补拉行 `log` 只取 `ccr-`；nonisolated 编译期断言；13 条变异 12 杀 1 等价（去掉「空串不认领」：空串不会是任何一轮的 log） |
| `CCCopyRules.swift`（＋`CCVoiceNoteRules` `CCHistoryAudioRules` `CCChatSyncRules` `CCChatHistory`） | `CCCopyRulesTests.swift` | 24 | 右边绿气泡「拷贝」取哪段字（2026-12-15，Chris：「为啥不让我 select and copy 我这边发出的消息」）：打字 / 飞书同步 / 另一台设备打的字拷整条原文（只去首尾空白、markdown 符号原样、空的不给菜单）；本机语音**只拷转写成功的字，占位符「没听到声音」「没识别出来」不拷**、失败带残字也不拷、没回来不拷；另一台设备的语音去「🎤 」前缀、只有前缀不拷；菜单名「拷贝」；nonisolated 编译期断言；5 条变异 5 杀 |
| `CCMacColumns.swift` | `CCMacColumnsTests.swift` | 50 | Mac / iPad 宽屏三栏随窗口宽度（2026-12-14，照微信 Mac 版缩小）：列表拖的宽度夹 180–380、先保聊天区 ≥ 360 再压列表、放不下就单栏（Mac 600 / iPad 612 左闭）、没量到不闪单栏、从宽拖到窄列表单调变窄且聊天区始终 ≥ 360；步骤详情页并排 ↔ 浮层带回差、边界附近来回拖不跳；窗口最小宽＝图标栏＋360；**右侧 sidebar 分栏**（2026-12-14，`split`）：不限宽、聊天始终 ≥ 360、宽度加起来等于窗口；窗口变窄**先压 sidebar 到 320、再压列表、再收列表、最后浮层**（顺序逐像素扫过）；并排 ↔ 浮层回差（692 / 668）边界来回拖不跳；文档推算（约 1000 并排、收列表约 752）；全屏盖整窗含图标栏、底下照关着排；拖分隔条夹 [320, 页宽 − 360]、NaN 不炸；7 条变异 7 杀 |
| `CCSidebarRules.swift` | `CCSidebarRulesTests.swift` | 172 | 右侧 sidebar 第一期（2026-12-14，设计 `docs/sidebar-design.md`）：**tab 状态机**（去重键聚焦、步骤同一轮不重复开并切子助手、只有一个预览位且原位替换换新 id、关当前选右 / 没右选左、关最后一个 sidebar 关并退出全屏、closed 最多 10 并报出掉出的 id、上限 20 关最久没看的、空的时候打开先放启动页、启动页原位换成别的 / 已存在就关启动页聚焦、换子助手＝操作过固定预览、⌃Tab 环形）；**路由** 4 类附件 × Mac / iPad / iPhone 全表、链接（⌘ 点击只在 Mac 走系统、mailto / tel 交给系统、file / data / javascript 三端都拦）、步骤图标；**地址栏**（补 https、IP / localhost:端口、一句话 / 单词 / 版本号走搜索、危险协议当搜索词、& 编码）、浏览器跳转白名单、地址显示真实主机；**链接文字冒充域名**（www / 子域名不报、后缀相同非子域名要报、不像域名不报）＋ ccwarn 改写往返；**快捷键**互不重复、不撞 App 已占用的键、⌘W / Esc 按状态解释（地址栏 → 全屏 → 收起）；**后台任务**分组（在跑只认快照、子助手 / 后台命令分开、已完成新的在前）；**WKWebView 池**（最多 3、正显示的不睡、旧的先睡、内存警告全睡、被杀重载优先）；nonisolated 编译期断言；18 条变异 16 杀 2 等价（`enforceLimit` 去掉「不关选中的」：新开的就是选中的；地址栏去掉「不含空格」：`looksLikeHost` 本来就拒空格） |
| `CCChatText.swift` | `CCChatTextTests.swift` | 41 | 气泡显示前的纯文本处理（2026-12-15）：**飞书附件标记**（服务端 CloseCrab `channels/feishu.py` 拼给 bot 的 `[Attached image: 名 (saved at 路径)]` / `[Attached file: …]` / `[Failed to download image: …]`，样本照 f-string 抄、含截图原句）显示成「[图片]」，单发附件按扩展名分图 / 语音 / 视频 / 「[文件] 名」，**路径一字不露**、音视频后的 `[NOTE: …]` 一起吞、前后正文换行原样、半截 / 跨行不认；**列表圆点**行首「- 」「* 」「+ 」→「• 」、缩进保留、`---` / `-1` / 行内 `*斜体*` / 有序列表 / ``` 代码块里不动；nonisolated 编译期断言；6 条变异 6 杀 |
| `CCSendFeedbackRules.swift` | `CCSendFeedbackRulesTests.swift` | 183 | 发送反馈（2026-12-14，Chris：「点击选择的时候没有音效」「手表发的语音经手机发出去时没有咻」）：7 种来源 × 按下 / 发出 / 失败 × 前台 × 耳机全表；打字和点选项按下轻震、**发出才响「咻」**、失败震错误；本机按住说话 / 重发发出「成功震＋咻」；**手表转发手机从不震，前台或戴耳机才响、后台外放不响**；锁屏 / 通知按钮全静；「咻」只在发出时出现；sent 不响的组合恰好 6 种；nonisolated 编译期断言；9 条变异 9 杀（1 条编译期） |
| `CCAttachRules.swift`（＋`CCChatHistory` `CCChatText` `CCChatSyncRules`） | `CCAttachRulesTests.swift` | 256 | 收发图片和文件第一期（2026-12-14，协议见 `docs/attachments-design.md`）：六个协议名 / 入参 / 回包 / 数据包字段逐字对齐设计文档（样本照文档紧凑 JSON 抄），单项缺字段 / id 不合法 / 布尔当数字不作废整行；**压缩长边 2576 不放大**（576 种宽高扫过：长边 ≤ 2576、不放大、宽高比误差 < 2%）、EXIF 方向 5–8 对调；**EXIF 白名单**（GPS / IPTC / 厂商块 / 机型一律不带、方向写 1、只留拍摄时间、任意新块出不去）；**数量 ≤ 9（图片文件合计）、文件 50 000 000 字节闭 / 图片 20 000 000 闭**（按 10^6，50 MiB 也拒）、说明 2000 字；托盘能不能发；`cc.post` 结果（missing 只重传一次、1400＝服务端没更新）；**LRU**（按最后使用、最新一个永远留、严格 LRU、同时刻按名字稳定、300 组随机）；一行怎么画（图片 / 文件 / 占位三种、kind=image 但 mime 不是图当文件、兜底字去标签后才是说明、兜底字往返）；气泡尺寸（729 种宽高不越界）；⌘V 粘贴三分支；影子行 atts 往返、本机 `cca-<cid>` 补拉不重画、存盘往返 / 老数据照读、**后来没带 atts 的那版不把图冲掉**；nonisolated 编译期断言；25 条变异 25 杀（1 条编译期）；**剪贴板 / 拖放内容怎么认**（12-14 18:35 Chris：「还不能贴剪切板里 copy 的图片，或者直接拖一个文件过来」）：按实际类型判（Mac 截图只有 png / tiff → 图、Finder 拷文件附带的文件名文字和图标 TIFF 不算、浏览器拷图附带的图片地址不算正经文字、网页连图带字按文字粘、iPhone 按 `hasImages`）、图片类型偏好 png > jpeg > … > tiff、「粘贴」菜单只有图 / 文件时也要亮；拖放一项怎么读（Mac 文件地址、无文件地址的图取字节、iPad「文件」拷副本、拖一段字 / 网址不当附件、占位和 dyn. 类型跳过）；8 条变异 7 杀 1 等价（「没图时网址也不算文字」：没图没字照样落到粘文字） |
| `CCReplyQueueRules.swift` | `CCReplyQueueRulesTests.swift` | 37 | 回复语音本地按序播放（2026-12-14，服务端 `cc.reply.turn` / `cc.reply.stop`、RPC `cc.reply.got` / `cc.reply.done`，Chris：「语音生成好了就可以把离线音频推过来，往后播放就全是本地流量」）：解析样本照服务端紧凑 JSON 抄、三种 mode、不认识的 mode 不认；**按 seq 排队**（乱序到达、同 fid 不重复、只有 local 进队、none 撤掉排着的）；一次一段（播放器出声就等、自己这段暂停着也等、别的段停在暂停不挡新回复、不在播放器里了＝结束回 done）；**缺段时停住等**（不跳过、后面的不先放，10 秒左闭放弃回 done）；失败跳过；**打断清空**（正在放的停播放器、没在放时不碰用户自己的重播）；120 秒过期；nonisolated 编译期断言；10 条变异 10 杀 |
| `CCFileViewerRules.swift` | `CCFileViewerRulesTests.swift` | 104 | 文件卡片点开用哪个查看器（2026-12-14，Chris：「你的 MD 文件就当纯文本打开了」）：扩展名（大小写不敏感）→ mime（带参数）→ UTType（含父类型，`net.daringfireball.markdown`），**md 不再落到 Quick Look**、CSV / TSV 走自己的表格（12-14 晚改，原来保留 Quick Look）、PDF/图片/认不出的仍走 Quick Look；**JSON 格式化只动空白**（键顺序、`1.0`、大整数、字符串里的括号逗号与转义原样，尾逗号按不合法，300 组随机结构往返＋幂等）；解码（BOM / UTF-16 / 坏字节容错）、2 MB 截断不切半个字；拼页（CSP 不放行脚本和任何网络来源、字号行高字色跟聊天正文、深色块、原文转义防注入、HTML 文件 CSP 插最前）；跳转（about: 放行、点了的 http(s)/mailto/tel 交给系统、自动跳转和 file/data/javascript 拦）；nonisolated 编译期断言；14 条变异 14 杀（第一轮「CSV 不保留 Quick Look」漏 —— 默认兜底本来就是 Quick Look，补了「.csv 但 mime 是 text/plain」才杀）|
| `CCFileViewerSyntax.swift`（＋`CCFileViewerRules` `CCHighlightJS`） | `CCFileViewerSyntaxTests.swift` | 175 | 文件查看页配色 / 表格 / 折叠（2026-12-14 晚，Chris：「没有任何 language 识别和配色」）：扩展名 / 文件名（Makefile、CMakeLists.txt）/ mime → highlight.js 语言名，**映射表用到的每个语言逐个在打包的 JS 里找到注册点**（47 个）、txt 不配色、认不出的代码扩展名自动检测、`.log` / 轮转日志走日志规则；**512 KiB 左闭**配色、超出不配色并提示、自动检测 64 KiB 左闭；highlight.js 输出按行切（跨行 span 行尾补关下行重开、每行配平、去标签逐字等于原文、末尾换行不多一行，300 组随机）；日志级别（glog 前缀、全大写取最左、小写只认标签样式、Python / Java 异常行、堆栈续行沿用错 / 警告色）；CSV（引号、引号里的逗号和换行、`""`、CRLF / CR、BOM、空行、截断、分号嗅探、千分位与百分号数字列判定）；JSON 折叠树（键顺序与 `1.0` / 大整数原样、空容器、「N 项」、逗号位置、尾逗号拦、太深退回、防注入，300 组随机 token 一致）；拼页（CSP、无 script、行号是 CSS 计数器不进正文、表头吸顶、深色底色同终端）；nonisolated 编译期断言；18 条变异 18 杀 |

> `CCVisibilityPolicy` 那条不对称最值得留意：**两个方向的代价完全不一样。**
> 误判成「看不见」会让正在看的人画面断掉并重起（首帧 1.26 秒 + 重抢槽位），
> 误判成「看得见」只是多渲染几秒。写成对称的（两边都等、或两边都立刻）
> 编译一样过、日常用一样顺 —— 只有「扫一眼通知再回来」时才现形。
>
> `CCMotionPolicy` 被抽出来的理由值得单独说一句：它**只在用户打开了辅助功能
> 开关时才生效**。开发、演示、给人看 demo 永远走不到那条分支 —— 写反了
> 不会有任何人发现，直到一个真正需要它的人装上 app。
> 这正是「往 Foundation-only 文件里塞」这条规则要捞的那类逻辑。

## 怎么跑

本机没装 Swift 工具链，走 docker：

```bash
mkdir -p /tmp/swtest
cp VoiceAgent/CloseCrab/CCLook.swift /tmp/swtest/
cp Tests/CCLookTests.swift /tmp/swtest/main.swift
docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
  bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
             CCLook.swift main.swift -o t && ./t'
```

两件事不能省：

- **`-default-isolation MainActor`** —— 工程开了
  `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`。不加这个标志，编过了不等于
  Xcode 里编得过：漏标的 `nonisolated` 只有加上它才会报出来。
- **文件名必须是 `main.swift`** 才能写顶层语句。

## 全绿不算数，要做变异测试

测试全绿只说明「现在没红」，不说明「错了会红」。加完规则要手动改坏源码、
确认测试真的会炸。`CCLook` 现有 10 条变异（区间开闭、边界值挪位、比较符方向、
跨夜漏加、负数不折回、auto 不看时钟、off 也给图、秒数不参与、两档标签撞名），
**10 杀 0 漏**。`CCVisibilityPolicy` 11 杀 0 漏，`CCAvatarState` 9 杀 0 漏，
`CCAvatarRoles` 9 杀 0 漏（互斥失效、漏写 `false`、老键镜像错、存盘顺序反、
解析不去空白、属性键少个点、缓存键不带角色、双击关不掉、空集合存占位串）。
`CCFaceMood` 15 杀 0 漏（优先级挪位、静音不管、窗口开闭、时间倒退、红点当睡着、
首份状态算事件、没总结也叮、干完压过等你、电平触发、去重刷新起点、去重不分键、
打字点不封顶、拿掉 `nonisolated`）。`CCFaceMotion` 32 条变异 31 杀：眨眼比例 / 时长 /
进场先眨 / 间隔不随机、扫视周期与停点、换脸连着同一张 / needs 下限 / 硬切 / 不从 V0 进场、
弹簧过阻尼、grok 进场与同表情变形、眨眼不压扁、**下沿跟着开合动**、眼皮切口高度、
减弱动态仍眨 / zz 仍飘、小尺寸画问号、robo 圆角、猫耳坐标、内耳不改写、切口不挖、
出汗不等 3 分钟、打字点不居中、说话映射错、拿掉 `CCFaceMask` / `CCFaceMotion` 的 `nonisolated`。
`CCLiveActivityPolicy` ＋ `CCLiveActivityState` 30 条变异 **30 杀 0 漏**（划掉也照开、换卡边界开闭、不想要卡时不关、断线就关、重试不管时钟倒退、关开关也算划掉、时钟倒退算等待、窗口内变化直接丢、不续期、到点容差为 0、续期晚于过期、节流 0.5 秒、重算取晚的、计时容忍开闭 / 不吃抖动、断线用残值状态行、截断不留省略号位、不去空白、没皮肤给 grok、当前房间进小圆点、小圆点不封顶、暂停不看活跃、断线显示子任务、认不出的心情当在查东西、过期版还在播 / 不改小圆点、心情字段存枚举、拿掉两处 `nonisolated`、红黄互换）。其中三条是编译期杀：两处 `nonisolated` 报的正是预期的隔离错误；「心情字段存枚举」报的是 `CCFaceMood` 不是 Codable —— 杀掉了，但**不是**被「旧扩展解码新值」那条断言杀的，那条只在 JSON 层面钉着。模拟器带了 10 万步上限：「到点容差为 0」第一次跑时真把测试台转死过，现在会作为失败报出来。
2026-10-05 播放进度那轮另做 22 条变异 **21 杀**（偏差 / 总长容忍开闭与数值、未知已知算一样、不看 fid、暂停算在播、起点符号反、停着不看秒数、播完不算有东西、makeState 两道闸、播完不画、总长 0 两层、过期版留残值两条、clock 截断、fraction 不夹、负数不夹、沿用时换总长、多一个非可选字段 `hasClip: Bool`）；唯一「漏」的是拿掉嵌套 `PlayMark` 上的 `nonisolated` —— 跟下面 `Scene` 同理是等价变异。注意「多一个非可选字段」最初没被「旧 app 解码」那条杀掉：那条的旧格式样本是**拿新结构体编出来的**，新字段自己就带着键 —— 现在改成从抄下来的旧结构体编。
2026-10-05 对照原固件那轮新增的规则另做 10 条变异，**10 杀 0 漏**（「等你」「在听」换回去、去掉 bot 不在→睡着、弹簧子步改 1、10 分钟改 5 分钟、4.5 秒改 3 秒、问号点阵改回手画版、叹完不重新算、「没人理」漏进干活、叹气间隔下限 2 分钟改 1 分钟、弹簧少推一帧）。逐帧对照原固件的工具在 `tools/facebench/`。唯一「漏」的是拿掉嵌套类型 `Scene` 上的 `nonisolated` —— 查证后是**等价变异**：
嵌在 `nonisolated` 类型里的嵌套类型本来就继承非隔离（单独写了个最小例子在 docker 里验过），
那个标注是冗余的，不是测试漏洞。另有一条（「胶囊干活不眨」）是靠测试里的强制解包崩掉杀的，
不是靠断言 —— 结论对，但报告形式是崩溃不是一行红字。


### 变异测试自己也会骗人：三个真踩过的坑

**① 测试从源码里读阈值，会跟着变异一起缩放。**
`CCVisibilityPolicy` 的断言全拿 `backgroundGrace` 当基准，所以把这个常量
改成 0（等于没有去抖）时**整套测试照样全绿**。补法是单独钉住区间，
而且钉**需求**不钉数字：「长过一次扫视（≥3 秒）」「短过白烧 GPU 的忍耐
上限（≤30 秒）」—— 改成 5 或 15 都不该红。

**② Python 那侧：等长的变异 + 同一秒内还原 = 跑的是旧字节码。**
Python 判 `.pyc` 新旧只看源文件的 **(秒级 mtime, 字节数)**。
`visible` → `visable` 字节数一样，还原又在同一秒内，两个判据都没变 ⇒
执行的是**带变异的缓存**。现象可以是「源码 grep 干净但测试红」，
更糟的是反过来 —— 变异被上一轮缓存掩盖成「杀掉了」。
⇒ **每次改写和还原都要清 `__pycache__`**，否则整套结论不可信。

**③ 「全杀」也可能是测试台自己没了。**
2026-09-18 跑 `CCAvatarRoles` 的变异时，清理用的 `rm -rf m*` 把变异体目录
`m0…m8` **和 `main.swift` 一起删了**。于是每个变异体都在
`error: error opening input file 'main.swift'` 上失败，脚本把编译失败
一律记成「编译期拦住」，最后打印 **9 杀 0 漏** —— 一个满分，而实际上
一条断言都没跑过。

两条防法，都很便宜：

- **每轮先跑一遍未变异的基线并要求它全绿。** 基线绿 ⇒ 测试台完好；
  这一步能把上面那种整体性故障一次性挡掉。
- **「编译失败 ＝ 杀掉」这条要留个心眼。** 它对「改坏了类型」是对的，
  对「文件找不到」「模块缺失」这类**跟变异无关**的失败是错的。
  真要严谨就把 swiftc 的 stderr 打出来看一眼是不是类型错。

更一般的那条：**满分本身就是个该起疑的信号。**

特别值得留的是这两条断言：

- 「全天 4320 个时刻，等待秒数恒为正」
- 「等到点之后相位一定变了」

它们防的是**死循环**和**到点不换** —— 这两种 bug 在单点测试里永远测不出来，
而前者会把电烧光。

## ⚠️ 默认隔离开着时，「能编过」要看是从哪个上下文编的

工程设了 `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`，**所有类型默认
MainActor-isolated —— 包括 Foundation-only 文件里的裸 `enum`**。
而 `main.swift` 的顶层代码本身也在 MainActor 上，所以测试里的每一条断言
都是在隔离内读的：**少标 `nonisolated` 这类错，在这个测试台上永远不会现形。**

2026-09-17 实际踩到：三个属性常量要给一个 `nonisolated` 的 delegate 回调读
（`RoomDelegate` 是 `@objc` + `Sendable`，回调不能是 MainActor 的）。
本地 docker 两次全绿，CI 两次报同一条
`can not be referenced from a nonisolated context`。

⇒ **只要被测符号会被 `nonisolated` 的代码读到，测试里就必须显式造一个
`nonisolated` 函数去读一次。** 这是**编译期断言** —— 编过就算过，
运行时那句 `check` 只是占位：

```swift
nonisolated func readKeysFromNonisolatedContext() -> [String] {
    [CCAvatarAttr.want, CCAvatarAttr.visible, CCAvatarAttr.state]
}
check("三个键能从 nonisolated 上下文读（编译过就算过）",
      readKeysFromNonisolatedContext().count == 3)
```

这类断言同样要做变异：拿掉一个 `nonisolated`，确认 docker 里复现出
跟 CI 逐字相同的报错。不验的话你只知道它现在能编，不知道错了会不会拦。

## 写不进这里的部分

View 层（`CCBackdrop` 的图层顺序、`CCRoomTileRow` 的手势、`CCHaptics` 的实际震动）
只能靠真机。退而求其次做了两道：

1. `swiftc -parse` 逐文件语法检查 —— 能抓括号、逗号这类低级错，抓不到类型错：
   ```bash
   docker run --rm -v /tmp/parsecheck:/w -w /w swift:6.2-noble \
     bash -c 'for f in *.swift; do swiftc -parse "$f" || echo "FAIL $f"; done'
   ```

   ⚠️ **别只检查改过的文件。** 括号错的表现位置常常不在你改的那一行 ——
   一个多出来的 `}` 会把后面整段代码推到错误的作用域里，而报错点在很远的地方。
   全量扫 49 个文件也就几十秒。

2. **给新增的 API 建最小类型桩**。`-parse` 过了不代表类型对，而
   Linux 上没有 SwiftUI 没法真编译。折中做法是照着要用的那几个
   SwiftUI 符号写一个只有类型形状、没有行为的桩，把新代码和模拟调用点
   一起编一遍。

   值不值得建看**复用面**：`ccAnimation` 有 20 个调用点，签名错了全线崩，
   那就值；只用一次的东西不用折腾。

   桩本身也要做变异测试 —— 否则你只是证明了「它能编过」，
   没有证明「错了它会拦」。
2. **会静默失败的东西必须有个地方能看出来。** 比如 `Font.custom` 找不到字体时
   不报错、直接退回系统字 —— 所以手写体没装上时，设置页会把
   `CCHandFont.lastNote` 原样显示出来，而不是留一个拨了没反应的开关。
