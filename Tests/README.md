# 离线测试

**这台开发机是 Linux、没有 Xcode** —— SwiftUI 和 LiveKit 一行都编不了。
能离线验证的只有纯逻辑，所以规则尽量往只依赖 Foundation 的文件里塞：
写在 View 里的东西，在真机跑之前没有任何人能说它对不对。

被测文件分布在 `VoiceAgent/Modules/` 与 `VoiceAgent/CloseCrab/` 下（按文件名查找，详见 [`docs/test-baseline.md`](../docs/test-baseline.md)）：

| 被测 | 测试 | 条数 | 覆盖什么 |
|---|---|---|---|
| `CCRoomSelection.swift` | `CCRoomSelectionTests.swift` | 26 | 名单规范化的两条不变量、顺序稳定性、去重、幂等、勾选 toggle 四种情形、方块那圈颜色的优先级、多房间槽位增删计划 |
| `CCLook.swift` | `CCLookTests.swift` | 45 | 四段天色的八个边界、越界输入折回、「还有多久换」含跨夜、背景选项解析、rawValue 往返无损 |
| `CCMotionPolicy.swift` | `CCMotionPolicyTests.swift` | 56 | 「减弱动态效果」的 2×2 真值表、开关关闭时 decorative 不参与决策、开关打开时两档必须有区分度、幂等 |
| `CCReconnectPolicy.swift`（＋`CCPresence.swift`） | `CCReconnectPolicyTests.swift` | 95 | 断线重连：退避单调、封顶、**不设次数上限**、2×2×2 真值表（用户挂断不连、SDK 自己重连时 app 不插手、已在连时不重复发起）；卡住看门狗也盯 `.connecting`；**连着但不通**（2026-12-19 bunny 71 分钟那次）：RPC 错误码→活着/不通/说不清（1400「方法不认识」＝活着）、探活 2×2×2、不定时探活（只靠回前台/换网/切房间事件触发）、ack＜硬超时、最坏 1 分钟内强制）、记账状态机（两次不通才拆、强制间隔保护、时钟倒退不卡死、一直不通一小时里反复强制且间隔达标）、网络切换（Wi-Fi↔蜂窝）也踢；15 条变异 15 杀 |
| `CCIdleSleepPolicy.swift`（＋`CCAttentionRules.swift`） | `CCIdleSleepPolicyTests.swift` | 67 | 后台闲置休眠（2026-12-19）：只在后台计时、锁屏两步不挪起点、到点只睡一次、容差与醒晚了；**只有用户动作复位**（逐个 Interaction），bot 回复 / 自动播放 / bot 忙都不复位、**bot 忙一宿照样第 30 分钟睡**；别的设备的时刻（全局联动）取较大者、未来时刻夹到现在、睡了叫不醒；回前台恢复并重新给满；永不 / 改档 / 1 分钟测试档；时钟往回拨；睡眠动作顺序（交还会话最后、先停麦和本地播放）；`cc.attention` 节流 60 秒与属性解析；12 条变异 12 杀 |
| `CCPowerTest.swift` | `CCPowerTestTests.swift` | 23 | 耗电对照测试启动参数（2026-12-19，只在 Debug 构建生效）：子开关只认总开关 `-ccPowerTest YES`（漏了总开关＝什么都不覆盖、也不冻结）；冻结写只跟总开关、`-ccPowerReport` 不冻；`-ccPowerRooms` 的 all / active / 名单（下架的丢掉、全丢光退回 active、当前房间不在名单挪到第一个、按服务端顺序）；tag 进文件名所以只收 `[A-Za-z0-9_-]`≤40；`current` 能从 nonisolated 读（编译期断言）；编译要加 `-D DEBUG`；4 条变异 4 杀 |
| `CCDiagLogRules.swift` ＋ `CCDiagLog.swift` | `CCDiagLogTests.swift` | 95 | 诊断日志落盘（Chris 12-21：App 自以为连着、其实发不出消息，重启后什么都查不到）：时间戳带毫秒带时区（HKT / 纽约负偏移 / 加德满都 +05:45、毫秒向下取整不进位、1000 毫秒严格递增）、一条事件永远一行、超长截断按字符、标签清洗；抹凭据（URL 里的 access_token、裸 JWT、Bearer、api_key、带引号的 secret，**先抹后截**——JWT 跨截断线也不漏半截）、消息只记 id / 长度 / 类型；滚动开闭边界、空文件不换、UTC 文件名与同毫秒序号排序、清理从最旧删且最新的永远不删；**写盘器真写临时目录**：批量（没到点不落盘）、定时与攒够字节两种自动落盘、换文件不丢行不乱序、只留最近 N 个、总量封顶、重启续写未满的文件、导出先落盘再从旧到新拼接并清掉上次导出、tail 跨文件、8 线程并发 2000 行不丢且线程内有序、没目录不崩；能从 nonisolated 调（编译期断言）；27 条变异 27 杀（1 条靠数据竞争崩溃杀）＋ 拿掉两处 `nonisolated` 都编译期拦住 |
| `CCPresence.swift` | `CCPresenceTests.swift` | 52 | 在线小圆点五态：挂断灰不是红、断线想连是红、刚连上质量未知是绿、SDK 重连是黄；非 connected 时不看 bot/质量；读屏文字齐全且互异 |
| `CCFaceMood.swift`（＋`CCPresence.swift`） | `CCFaceMoodTests.swift` | 311 | 活脸八张脸：没连上不看残值、**连着但 bot 不在＝睡着**、**「在听」压过「等你」**（原固件 listening 压过 needs_you）、「等你」压过「在说话」、静音不画说话、「刚干完」3 秒窗口左闭右开且时间倒退不算；128 行真值表对照参考实现；叮声只认边沿（刚连上第一份不叮、wait 挂着不重复叮、干完必须带总结）、3 秒去重按房间×事件分键 |
| `CCFaceMotion.swift`（＋`CCFaceMood` `CCPresence` `CCFaceGrokEyes` `CCMetalGlow`） | `CCFaceMotionTests.swift` | 276 | AgentTouch 移植的数逐字对原固件：眨眼 320 ms／闭 134 ms、GCFG 间隔与进场先眨、胶囊干活眨 grok 不眨；扫视 3.8 s；问号 / 省略号点阵逐位对 glcdfont；**空闲满 10 分钟每 2–5 分钟「没人理」4.5 秒**（只插进空闲、叹气算一次换状态）；表情池 V0 进场、绝不连着同一张、needs ≥3 s、180 ms 过渡；grok 弹簧按原固件 30 fps 半隐式欧拉推（第一帧 0.262、过冲 1.6%、第 11 帧贴死）、池子首张进场、眨眼绕质心压扁；**眼白下沿恒为 271＋浮动**；减弱动态时画面不随时间变；小尺寸无心情道具但有头饰；遮罩不透明度层次与「切口＝挖掉」；跟声音柱子共用的阴影参数 |
| `CCLiveActivityPolicy.swift` ＋ `CCLiveActivityState.swift`（＋`CCPresence` `CCFaceMood` `CCFaceMotion` `CCFaceGrokEyes`） | `CCLiveActivityPolicyTests.swift` | 324 | 锁屏实时活动：开 / 关 / 换卡 64 组合全表（**断线重连不关、挂断才关**、用户划掉这一轮不再开、7.5 小时换卡边界）；划掉 vs 系统收走 vs 关开关三者分开；节流「至少隔 1 秒、最后一份一定推出去」（300 串随机变化模拟）、10 分钟续期必须短于 15 分钟过期、**后台推的只给 25 秒过期**（2026-10-06：系统约 20 秒后不收后台更新；过期版写「后台中 · 打开 app 看最新」、保留暂停 / 重播、不画睡脸灰点，8 条变异全杀）、浮点舍入不原地打转；计时起点吃掉服务端 `sec` 抖动；断线时状态行 / 子任务数不用残值；截断按字符；**认不出的心情字符串整份照样解码**（新 app ＋ 旧扩展）；最坏情况编码 < 2 KB；小圆点颜色 app / 扩展同一份；从 `nonisolated` 上下文可用；**语音播放进度**（2026-10-05）：在播时卡片自己走、只在开始 / 暂停 / 继续 / 换段 / 总长未知→已知 / 总长变 >1 秒 / 偏差 >2 秒时推（端到端模拟：48 秒一段中间暂停一次只推 4 次）、总长未知不画条、偏差与总长容忍的开闭边界、旧 app 的卡（从旧结构体编出的 JSON）新扩展照样解码；**等你回话提醒**（2026-10-05）：只在「非等你 → 等你」跃迁提醒、断线 / 睡着 / 首次看到不算、同一句 60 秒左闭右开去重（分房间、去空白、时钟倒退不算）、前台看着不提醒，端到端心情序列数提醒次数；**快捷回复**（卡片侧，规则本身见下一行）：只在等你时出、「已回复」期间按钮收起、两个新可选字段不在等你时不进 JSON、新旧 app / 扩展互相解码 |
| `CCBotProfileRules.swift` | `CCBotProfileRulesTests.swift` | 74 | bot 名片（2026-12-20，Chris 20:26 / 20:30）：显示名有就用、没有首字母大写；**老签发服务（项里没有 `avatar` 键）不清缓存、不变拼音**，新签发服务整份替换；头像对齐真值表（没待推跟服务端、迁移待推遇服务端已有＝先到先得作罢、用户改的待推不被服务端旧值盖、清掉的意图）；迁移只挑房间键（跳过成员牌子 `房间|角色` 和「我的头像」）；RPC 载荷与回包（applied=false 用服务端的、bad_request 丢、not_ready 留）；6 条变异 6 杀。另：`CCLiveActivityPolicyTests` 加 6 条显示名（卡片 / 小圆点写显示名、intent 仍用房间名、首字母按显示名取、旧卡照样解码） |
| `CCQuickReply.swift`（＋`CCFaceMood` `CCPresence`） | `CCQuickReplyTests.swift` | 33 | 快捷回复的**共用规则**（app 主界面那两颗按钮和锁屏卡片同一份）：两句完整原句与简写、只认脸是「等你」（断线残值 / 按住说话都不出，拿真 derive 走）、「已回复：<完整原句>」恰好 3 秒左闭右开且窗口内不管还等不等都显示、过窗还在等就重新出按钮、提示句去空白截 40；6 条变异全杀 |
| `CCAskNotifyPolicy.swift`（＋`CCQuickReply` `CCFaceMood` `CCPresence`） | `CCAskNotifyPolicyTests.swift` | 74 | 「bot 在等你」本地通知（2026-10-06）：**按边沿发**（一句挂 5 分钟只响 1 次、过 60 秒也不自己再响）、前台时出现的问题切后台不补发、找网络不发不撤（重连回来同一句不算新问题）、挂断 / bot 不在才撤、回答过就撤但旧回复撤不掉新问题、同房间同句 60 秒左闭右开去重（去空白、时钟倒退不算、撤通知不清去重记录）、按住说话不算在等（拿真 derive 走）；按钮跟主界面同一份、按下标从 userInfo 取回完整原句、越界 nil；category id 跨进程稳定（期望值用 Python 独立算）、字段边界不撞；14 条变异全杀（1 条编译期、1 条靠越界崩溃） |
| `CCInputPickRules.swift` | `CCInputPickRulesTests.swift` | 131 | 按住说话选哪个麦克风（2026-12-21，Chris：「插上外置麦克风就优先用它，拔掉再走手机麦」）：插着外接麦（USB / Lightning / 线路输入）时任何输出、独占 / 共享都选它，已经是就不动；拔掉回原规则（共享一律机身麦、独占跟输出走：蓝牙→耳机麦、外放 / 听筒→机身麦、有线耳机→耳机麦）；想要的不在列表里 / 输出不认识不动。**12-21 17:32 插外接麦后耳机不出声、切回耳机又跳走**：外接麦模式会话不带 HFP（`session` 四种组合）；`Guard` 不在 HFP 输出上推外接麦、推完 3 秒内耳机被拽走就撤回并记住那副耳机（用户来回点十次一次不推）、换一副耳机可再试、拔掉清空、窗口外 / 时钟倒退不撤回、扬声器起步不撤回、没外接麦时 ≡ `want`；19 条变异 19 杀 |
| `CCExternalMicRules.swift`（＋`CCInputPickRules` `CCIdleSleepPolicy` `CCVoiceNoteRules`） | `CCExternalMicRulesTests.swift` | 167（＋真录音 2） | 外接麦物理静音键 ＝ 按住说话（2026-12-21，Chris 15:01 / 15:06，只做 iPhone）：插上开独占 ＋ 常开采集、记住原独占设置拔掉恢复（原来关才去开、恢复成原值；模式里用户自己切过就不再改回；插着时被杀重启沿用存下来的原值、开机已拔也恢复；先停采集再恢复独占）；判据是零 / 非零（每 10 ms 一块、\|x\|≤2 个 int16 刻度算零，底噪峰值 5 也算有声、负数也认），开麦连续 100 ms 才按下、关麦连续 300 ms 才松开，常量钉需求区间；**进模式时麦开着不算按下**（要先见一次关麦）；弹跳、单个杂点、一块里开关开都按顺序；**拔掉时正在讲 ⇒ 松开发出去**；8 k–48 kHz × 块 1–1 秒结论一致、中途换采样率；闲置休眠：模式开着十小时不睡、拔掉从那一刻重新数满、睡着后插上叫不醒；按钮文案（待机「外接麦：开麦即说」/「先关麦」、开麦触发在录「关麦发送」、常开压过它）；即时应答（12-22）：`cc.voice` 的 `cc.extmic` 键名跟服务端对拍、模式开着才带 `1`、关着什么都不多带。`CC_EXTMIC_WAV=041.wav` 时另跑 Chris 那段真录音（块 2048 / 4800：按下 8.8 s、松开 12.9–13.0 s）。变异 28 条 **27 杀 1 等价**（拔掉时「停采集」插到数组头 —— 那时数组本来是空的） |
| `CCHeadsetMuteRules.swift` | `CCHeadsetMuteRulesTests.swift` | 51 | 只戴 AirPods、独占开着：耳机静音手势 ＝ 按住说话（2026-12-22，Chris 17:42 / 17:46）：进模式的 16 种组合只有一种；捏一下说、再捏发送连着三轮；自己设静音的回声不触发；按下没被接 / 到最长时长后下一捏仍是「开始说」；屏幕按下先解除静音；出模式一定解除静音；同一下又来播放键只算一次 |
| `CCInputLogRules.swift`（＋`CCDiagLogRules`） | `CCInputLogRulesTests.swift` | 125 | 外设输入事件日志（2026-12-22，Chris 插 WorkBuddy 桌面小键盘想摸清它发什么，只做 iOS；观察在 `CCInputProbe`，标签 `[CCInput]`）：HID 键盘页键码可读名（字母 / 数字 / F1–F24 / 小键盘 / 键盘页音量三键 0x7F–0x81 等锚点、区间两端外一格不吞、0–255 有名字的互不重名）、修饰键位、**按键字符不写原文**（可打印只记长度，控制字符和功能键私用区 U+F700–U+F8FF 才写码点，混了可打印的不写码点）、UIPress 相位 / 类型、GC / UIKit / 遥控 / 音量 / 路由各行格式、Now Playing 推断 2×2×2、诊断页最近 30 条（新的在前、封顶、负上限）、滚轮 0.3 秒攒批；每种行过一遍 `CCDiagLogRules.line` 不被凭据正则误抹（写成 `key=` 会被抹，`keyCode` 不会）；nonisolated 编译期断言；25 条变异 25 杀（含拿掉 `nonisolated` 编译期杀） |
| `CCVoiceNoteRules.swift` | `CCVoiceNoteRulesTests.swift` | 98 | 「按住说话」录一段发 bot（2026-12-07）：跟服务端逐字对齐的 topic `cc.voice` / `<房间>-speaker` / 512 字节–5 MB 上下限；没连上 / 麦常开 / 准备·录·发中不接新按下、结果提示期间接；多短都发（不判太短，会话没起来就松手才作废）；每档文案图标色调、「发送」只在真在录时出现、热键 / 手表开麦时显示「松开结束」；准备中＋在录算「在听」；**客户端不判静音**（录到什么都发，交给服务端 chirp_3）；**上滑取消**（60 pt 左闭、0.8 回差、往下拖不算、阈值附近抖动轨迹不闪、红色只给松开取消）；首轮 6 条＋第二轮 6 条变异全杀 |
| `CCWatchProtocol.swift`（＋`CCVoiceNoteRules`） | `CCWatchVoiceTests.swift` | 165 | 手表按住录音、松手发送（2026-12-07）：transferFile metadata 往返（只认 kind=voice 且非空 id）、手机回的结果往返（失败带原因、空原因兜底、缺字段 / 类型错不认、跟 state 消息互不误认、plist 安全）；手表按钮：手机没连上 / 没房间压过待机和录音中、**压不过发送中和结果**，失败按钮只写「没发出去」原因放下一行截 14 字；5 条变异 4 杀 1 等价（`okv == 1` ↔ `okv != 0`，值域只有 0/1） |
| `CCChatSyncRules.swift`（＋`CCChatHistory`） | `CCChatSyncRulesTests.swift` | 42 | 断线补拉聊天记录（2026-12-10，服务端 `cc.history`）：RPC 名 / 入参键 / 回包字段跟 CloseCrab `app_chat_shadow` 逐字对齐（样本照服务端紧凑 JSON 抄）；缺字段的行跳过不作废整页、ok=false 照实报；**本地空就从 0 起不信存下的 seq**、seq 只往前走；**本地有这个 clip 的语音不画**、App 自己打的字 10 分钟闭区间内有同句不画（id 对不上）、飞书同步的 user 行不做文字去重；notice / tally 居中灰字、截短加省略号、notice 存盘往返不丢；4 条变异 4 杀 |
| `CCHistoryAudioRules.swift`（＋`CCChatSyncRules` `CCChatHistory`） | `CCHistoryAudioRulesTests.swift` | 64 | 历史行音频按需取回（2026-12-10，服务端 `cc.audio`）：RPC 名 / 字节流 topic / 入参键 / 回执字段 / `expired` 跟 CloseCrab `app_audio` 逐字对齐；ref 规则同服务端（防路径穿越）；回执→状态（过期≠失败）与气泡小字「音频已过期」；**没合成≠过期**（2026-12-16）：`not_synthesized` → 「语音没生成」＋只在这时给「重新生成」、`cc.audio.regen` 回执（pending → 重新生成中、ok 不带 pending → 等字节流、expired / 没回执）、以后新加的错误码降级成失败、老回执缺新键当 false；`ccv-<clip id>` 认、老版服务端编的 `x-` / 纯数字号不认、本机有的 clip 不画远端气泡；**本地只留最近 20 段、按最后取回 / 播放时间**（刚播放过的老段不删、入参顺序无关、同时刻按名字稳定）；补拉行带上 voiceRef、存盘往返、老数据照读；nonisolated 编译期断言；8 条变异 8 杀 |
| `CCStatusLine.swift` | `CCStatusLineTests.swift` | 26 | 聊天页底部状态行（2026-12-13，服务端 `cc.status`）：键名逐字对齐 CloseCrab `core/app_status.py`（样本照服务端紧凑 JSON 抄）；缺字段 / 小数 / 类型不对不作废整份、不是 JSON 对象才 nil；整行字同飞书卡片底部（忙带「⏱ 45s」、不足 1 秒「刚开始」、不忙不带耗时、worker / 模型空不写）；手机时钟慢不出负数；安全区 28pt 左闭（34 放、20 / 0 不放）；nonisolated 编译期断言；4 条变异 4 杀 |
| `CCTurnSteps.swift` | `CCTurnStepsTests.swift` | 77 | 步骤详情页（2026-12-14，服务端 `cc.bot.step` 的 `log` / `n` / `spawn`、`cc.bot.state.log`、RPC `cc.turn.steps`）：键名逐字对齐 CloseCrab `core/turn_steps.py`（样本照服务端实际输出抄）、老服务端的包照样解；一行分类（工具 / ↳ / 💬 / 省略行，「N 步」只数工具）；实时序号连续接、跳号记丢行、重叠只取没见过的、每个 agent 500 行只删自己的；完整版替换（带 subs 整换、不带而实时有子 agent 行时保留实时那份）；分层（派活那行换卡片、位置丢了补最后、这一轮没派过的不画（12-14 16:13）、孙 agent 进子 agent 页）；回复 ↔ 哪一轮（窗口里最后一条、没调工具不挂、下一轮开始截止、3 分钟宽限、只留 20 轮）；面包屑折叠；nonisolated 编译期断言；7 条变异 7 杀；**任务不串轮**（12-14：新一轮不抄上一轮快照的任务、只认说的是这一轮的快照、完整版的任务压过本地、老服务端带通道标记的去掉）、说的话去语气标签、命令行内块拆分；3 条变异 3 杀 |
| `CCTermLines.swift`（＋`CCTurnSteps`） | `CCTermLinesTests.swift` | 73 | 步骤详情页「终端」那块（2026-12-14 晚，照 Claude Code CLI 2.1.280 包里的原文）：工具名和参数（Edit→Update、Grep/Glob→`Search(pattern: "x", path: "y")`、WebFetch→Fetch、MCP→「服务器 - 工具 (MCP)」、Agent 按类型名、家目录换 ~）；结果配工具（一个结果配最早还没结果的工具、并排按先后、卡片吃掉它那份、省略行后不往前配、配不上的单独画）；出错认法（`Exit code N`、`<tool_use_error>` 去壳、普通输出不算）；折叠照 CLI `b()`（留 3 行、只多 1 行不折、按宽度软折、中文两格、`… +N lines` 单复数）；转圈 12 帧 120 ms、圆点 600 ms；6 条变异 6 杀；**真实样本**（12-14 13:53「不显示每一个 Agent 的步骤」排查）：jarvis 12:10 那一轮原样喂进来主页两张卡片、两个子助手页各 5 个 Bash 全配上结果、id 不重；完整版换过后后台子 agent 再来的包（log 指那一轮）接在它自己的页里；**行内标记**（12-15）：`` `代码` `` / `**粗体**` 去掉标记分段、代码里不认粗体、不跨行、配不上 / 空的原样留，4 条变异 4 杀；**相邻说的话拼成一块**（12-14 晚，Chris 20:38「日志都是半截的」）：tommy（agy worker）那一轮 Firestore steps 原样 89 行喂进来，61 行碎片拼成 1 块、一字不差（「PID `4」接「4345」）、块 id 用第一行、工具项一个不少；工具 / 卡片 / 省略行隔开，晚到的 ↳ 不隔开；按原文拼（切口的空格 / 换行留着）、拼完再去语气标签；8 条变异 7 杀，漏的「换项时清缓存」查证是冗余代码，已删 |
| `CCStepDetail.swift` | `CCStepDetailTests.swift` | 56 | 步骤页点一行工具调用原地展开完整命令和结果（2026-12-15，Chris 07:26「你看这个显示的是不是有截断？」，服务端 RPC `cc.turn.step.detail`）：请求键名（r 缺省不带、off 为 0 不带）；回包样本是**拿服务端 `detail_page` 真跑出来**的三页紧凑 JSON；三页拼回原文一字不差、两截总长中途变了从 0 重拉一次再变放弃、off 对不上（乱序）重拉、没进展 / 翻太多页 / 服务端说没有 / 看不懂都失败不死循环、截断版带 note、pending 没有 out；展开状态每行单独记（收起再展开不重拉、两行互不影响、正在拉不重复、失败后点一下是重试、pending 那份再展开重拉、有结果了自动重拉、缓存上限先丢收起着的）；ANSI 剥离（CSI / OSC 两种结尾 / 单字符 ESC / \r\n / 退格 NUL DEL，中文 emoji tab 原样，半截 ESC 不崩）；nonisolated 编译期断言；11 条变异 10 杀，漏的「OSC 遇 BEL 不跳过 BEL」查证是等价变异（BEL 随后被控制符过滤吃掉，输出一样） |
| `CCStepsTabs.swift`（＋`CCTurnSteps` `CCTermLines`） | `CCStepsTabsTests.swift` | 96 | 步骤详情页子助手 tab（2026-12-15，Chris：「点了以后不应该进入下一级……每次点击只切换 tab」）：没有子 agent 不出 tab、第一个永远「主助手」；编号表示属于谁（1、2、1.1、1.1.1）、排列按出现先后（新派的加在最后不插队）；位置丢了按第一行排；父亲对不上 / 成环不丢、编号不撞；描述空从快照 what 补；选中的没了回主助手；状态点同卡片规则（后台继续中＝在跑、跑完＝完成）、主助手按结局；步数取快照 n 和本地数的大者；tab 字按显示宽度截断；**计数「N 个子助手 · x 在跑 · y 完成」每个子 agent 恰好一个桶、加起来等于总数**（36 种 st×后台×结束组合全过），出错 / 中断 / 不明非 0 才写；真实样本 12-14 06:35 甲乙丙三个后台子助手：unknown → completed 计数跟着变（原来 0 在跑 0 完成）；9 条变异 9 杀 |；**回复气泡「步骤」图标角标**（12-15，Chris：「子助手在工作就等于主助手在工作」）：一轮结束后子助手还在跑 ⇒ 蓝底数字（超 9 写 9+）、全部完成不画、出错 / 中断全部结束后静态红点（看过后灭、看过又新出一个再亮、还有在跑的不出红点）、主助手还在跑不画、老一轮拿不到记录不画；**绝不误显示在跑**：只认此刻快照里 `st == running`（断线 / bot 重启后快照里没了 / 老服务端 unknown 都不算）、别的轮的子助手不算、换轮后按 `tu` 认（新一轮不把接过来的算自己的）、孙 / 曾孙助手按快照 `par` 补、后台命令不算；读屏「步骤，N 个子助手还在运行」；呼吸 1.5 秒、缩放 1.0–1.35、透明度 0.1–0.35；9 条变异 9 杀；**角标和步骤页同一套归属**（12-14 16:13 / 16:24 真实数据：16:11 那一轮步骤页只剩它自己派的那一个、计数＝角标；16:23 只调 SendMessage 的那一轮没有 tab、不造「Agent(子助手)」；快照里的孙助手两边都算、后台命令都不算），4 条变异 4 杀
| `CCActiveTurns.swift`（＋`CCStepsTabs` `CCTurnSteps` `CCTurnTitle` `CCTermLines` `CCChatText`） | `CCActiveTurnsTests.swift` | 51 | 输入栏右下角「在跑的任务」（2026-12-14 22:28，Chris：「时间长了我就不知道还有几个 turn 有 subagent 在跑」）：分组（主助手在跑 / 有子助手在跑 ⇒ 在跑；真结束且没在跑 ⇒ 最近完成；断线时那一轮状态不明两组都不进；没调工具没派子助手的不列）；在跑按开始倒序、最近完成按结束倒序（结束时刻以 TurnRef 为准，不用拉回来那一刻）；在跑不设上限、最近完成最多 5 条、在跑超过 5 条默认收起；重开 App 只剩 TurnRef 也留 5 条、标题占位不写成「后台汇报」；时间字今天 / 昨天 / 12-10 / 已跑多久 / 完成于；**每行子助手数 ＝ 那一轮的角标**（含快照里的孙助手）、**并集＋不知归属 ＝ 后台任务 tab 的子助手在跑**（后台命令不算、被两轮认领的不多算）；**拿不到状态不算在跑**（没快照、unknown、快照里没了、内存没记录只剩 TurnRef ⇒ 子助手进「不知归属」）；读屏「在跑的任务，3 个」、角标 9+；16 条变异 16 杀（另：`CCStepsTabs.runningNow` 改坏时 `CCStepsTabsTests` 也红 4 条） |
| `CCTurnTitle.swift`（＋`CCTurnSteps` `CCTermLines` `CCChatText`） | `CCTurnTitleTests.swift` | 70 | 步骤页标题（2026-12-14 晚，Chris 21:55：「这一轮一步、这一轮两步，这有什么用呢？看不出任何信息」）：标题＝这一轮在干什么，**不再带步数**（步数只在信息卡片）；样本照 jarvis 12-14 Firestore 日志 `user` 原文抄：去通道标记（含双层）、inbox 合并包装（`[本轮有 N 件任务…]`「【1/2 · 来自 x】」）、`[系统事件]`，附件标记→「[图片]」路径不露，inbox 发件人不重复时前面加「x：」；第一行第一句（英文句点后跟空格才断、`v1.2` 不断）、去 markdown 和一两个字的口头语（「啊,」「好,」，「研究,」不动）；按显示宽度截断（页面 32 格≈16 字、tab 18 格≈9 字，「…」占 1 格、不留尾巴逗号、英文退到空格、超长单词硬切）；`<task-notification>` / 已结束没任务⇒「后台汇报」、没结束没任务⇒「这一轮」占位、自重启续接⇒「重启后续接」；开始时刻今天 / 昨天 / 今年 / 往年、跨零点跨年、手机时钟慢不写「明天」、时区跟日历走；nonisolated 编译期断言；14 条变异 14 杀（第一轮「未来不按今天」「不去尾巴逗号」漏，补了跨日未来和恰好落在逗号上的样本才杀）；**服务端概括式标题优先**（12-14 晚，Chris 22:07「这标题也不够短呢」）：有 `title`（Haiku 生成）就用、tab 上也不再截到 9 个汉字，空 / 缺键 / 只有空白用截断兜底，异常长的卡 26 格；`Record` 的 title 跟 task 同一套「说的是这一轮才收」、晚到的记下、后面不带 title 的快照和老回包不清掉；`cc.turn.steps` 回包解出 title |
| `CCReplyMeta.swift`（＋`CCTurnSteps` `CCChatSyncRules` `CCChatHistory`） | `CCReplyMetaTests.swift` | 34 | 回复附加信息（2026-12-14，服务端数据包 `cc.reply.meta`，Chris：「后面的任务把前面那条的图标弄没」「声音归声音，文字归文字」）：解析样本照服务端紧凑 JSON 抄、`log` 缺 ≠ 空串；fid → log 账本同 fid 覆盖不挪位、只留 400、存盘往返；**回复 ↔ 哪一轮按服务端明说的挂**（明说的压过猜、空串＝不挂也不参与猜、被认领的轮次不再被猜走、本地没那一轮不挂、没调工具不挂、没明说的照老规矩），**12-14 15:30 真实时间线**：只靠猜时第一轮回复落进第二轮、后台短回报抢走第三轮，按明说的三条各挂各的；「待播」（没说排着 / 有本地音频 / 正在放 / 后排已轮到 / 超 10 分钟左闭 / 时钟倒退都不是）；补拉行 `log` 只取 `ccr-`；nonisolated 编译期断言；13 条变异 12 杀 1 等价（去掉「空串不认领」：空串不会是任何一轮的 log） |
| `CCCopyRules.swift`（＋`CCVoiceNoteRules` `CCHistoryAudioRules` `CCChatSyncRules` `CCChatHistory`） | `CCCopyRulesTests.swift` | 24 | 右边绿气泡「拷贝」取哪段字（2026-12-15，Chris：「为啥不让我 select and copy 我这边发出的消息」）：打字 / 飞书同步 / 另一台设备打的字拷整条原文（只去首尾空白、markdown 符号原样、空的不给菜单）；本机语音**只拷转写成功的字，占位符「没听到声音」「没识别出来」不拷**、失败带残字也不拷、没回来不拷；另一台设备的语音去「🎤 」前缀、只有前缀不拷；菜单名「拷贝」；nonisolated 编译期断言；4 条变异 4 杀 |
| `CCQuoteRules.swift`（＋`CCChatHistory` `CCChatSyncRules` `CCAttachRules` `CCChatText`） | `CCQuoteRulesTests.swift` | 65 | App「引用」第一期（2026-12-15，设计稿 `docs/quote-design.md`，Chris 23:25 拍板全按推荐）：从 bot 回复 / 自己的话 / 提示行 / 另一台设备语音 / 本机语音 / 附件 / 选区生成引用，「用时 · 步数」和空说明不能引、飞书前缀只引正文不套娃；发送截 1500（头 ＋「…」＋ 尾 400）、`cc.post` 带 `quote`（不带时老格式逐字不变）、语音 attribute 整条 200 / 选段 1500、`cc.caps` 判定；标题行逐字对齐服务端 `app_quote.title`；老服务端折进正文 ≤ 2000、引用先截、正文快满时只发正文；认 `[引用消息…]` 前缀（飞书原生、带来源标签、降级写法含文件、正文中间提到不拆）；预览「谁：内容」去 markdown；`cc.line.quote` / 影子行解析、补拉带 quote、本机 cc.post 纯文字也跳过、聊天记录合并不丢 quote、老数据能读；跳回按 id / 按开头 40 字（只限自己打的字）；nonisolated 编译期断言 |
| `CCReactionRules.swift`（＋`CCSelectMenuRules` `CCMessageMenuRules` `CCChatSyncRules` `CCChatHistory`） | `CCReactionRulesTests.swift` | 77 | 表情回应第一期（2026-12-16，`docs/quote-design.md` §13）：白名单两张表逐字对齐 CloseCrab `app_react`、❤ 带不带 U+FE0F 都认、卡片那排 ＝ 编辑菜单第一页；只有 `ccr-` / `ccm-` / `ccf-` 能点；点 / 再点撤回；`cc.react` 入参、回包（失败 / 看不懂 ⇒ nil 退回）、`cc.line.react` 按 ts 排；菜单整条 ＋ 能点 ⇒ 引用 · 表情回应 · 拷贝、一段只有拷贝；补拉 bot 行缺键 ＝ [] 、user 行 nil；聊天记录合并实时那条不冲掉、[] 能撤、存盘往返、老数据能读；nonisolated 编译期断言；8 条变异 8 杀；第二期（§13.6）加 13 条：浮条宽（一排 6 ＋「+」、窄容器收窄、不为负）、网格两整行、选中态（❤ 两种写法都认、白名单外不选）、读屏回应 / 撤回、「菜单还开着不取消选择」（闪退根因那条判断），4 条变异 4 杀；第三轮（§13.7）改白名单（常用 7 个含 ✅、网格补 💪）和浮条宽 346，加 17 条：`cc.line.react` 的 `by:"bot"` / `hint`、`resolveMine`（同 id、`cca-` 按 hint 找最新、对不上回原 id、`ccv-` 不猜）、补拉里 bot 点的（只出 user 行）、胶囊数字 / 宽度、选中圈直径，5 条变异 5 杀。**注意：`CCChatSyncRules` 现在用到 `CCReactionRules`，编 `CCChatSyncRules` 的测试都要带上 `CCReactionRules.swift`** |
| `CCMessageMenuRules.swift` | `CCMessageMenuRulesTests.swift` | 43 | 长按 / 右键消息浮层（2026-12-16 二次返工，照飞书锚定卡片，`docs/quote-design.md` §11）：先放气泡下面、放不下翻上面（两条边界都是闭区间）、两边都放不下压在气泡上居中夹进边距；长回复只看可见那一截（上半截 / 下半截滚出屏、整个在屏外不崩）；横向左边气泡贴前沿、右边贴后沿、两边都行时按所在半边选、出界换另一边、还出界夹进边距、卡片比容器宽贴左 / 比容器高贴顶；鼠标点从点往右下展开、靠右下往左上；卡片宽封顶 300、保底 220；`cc.caps` 有无 `react`（缺失 / 坏 JSON / 非字符串都算没有）；10 条变异 10 杀；表情浮条 `preferAbove`（§13.6）6 条：先上、上面刚好放下闭区间、差 1pt 翻下、都放不下压上、默认参数仍先下、右边气泡夹进边距，2 条变异 2 杀 |
| `CCSelectMenuRules.swift` | `CCSelectMenuRulesTests.swift` | 34 | 气泡里「长按 = 全选 ＋ 系统选择菜单」（2026-12-16 三次返工，照飞书，`docs/quote-design.md` §12）：整条（首尾空白、全角空格不算）⇒ 引用 · 拷贝且引用打头，一段 ⇒ 只有拷贝，没选 / 空串 / NSNotFound ⇒ 没菜单；没发出去的整条也只有拷贝；拷贝整条给原文、一段给显示的字、越界裁掉；UTF-16 下标（emoji 两个单元）；Mac 右键点在选区里保持（左闭右开）、选区外 / 字外面全选；12 条变异 11 杀，唯一活的「右键不看 NSNotFound」是等价变异（NSNotFound 是 Int 最大值，本来就落不进任何选区） |
| `CCTextFitRules.swift`（＋`CCBubbleWidth`） | `CCTextFitRulesTests.swift` | 63 | 气泡正文（`CCBubbleText` 的 `UITextView` / `NSTextView`）怎么回答 SwiftUI 尺寸提议（2026-12-16 17:03，Chris：iPhone 上长消息气泡只有屏宽四成）：**宽 0 是 HStack 在探最窄、不能当不限宽**（原来当不限宽 ⇒ 最窄 ＝ 最宽、伸缩性 0，跟头像平分只拿到一半）；nil / ∞ / NaN 才是理想尺寸；正常宽报 min(最宽一行, 提议宽)；探最窄报真实宽不截成 1；`.minimum` 与 `.width(1)` 分开缓存；假排版器喂截图那条多段长消息：修之前伸缩性 0、现在 >500，iPhone 一行可给的宽和宽屏 0.64 × 聊天区（≤730）都顶满、短消息照样收窄；2 条变异 2 杀；12-16 晚：探最窄不再按 1pt 真排（由理想尺寸推）、跨气泡重建的尺寸缓存 `SizeCache`（命中 / 颜色不进键 / 封顶先进先出）。开销基准另见 `CCTextMeasureBench.swift`（不是断言测试，数行片段） |
| `CCChatListRules.swift` | `CCChatListRulesTests.swift` | 153 | 聊天列表重写（`feat/chat-pipeline`，设计稿 CloseCrab `docs/app-chat-pipeline-design.md` §4.3）的纯逻辑：贴底 ＝ 离底 ≤ 1pt、松手 40pt 内吸底、锚点补偿后锚定行回到原屏幕位置、底部 inset 变化（贴底到底 / 翻着平移）、布局排布与可见范围（二分对暴力 500 行）、邻居描述（时间分隔 / 连发合并、插入只影响自己和下一行）、探针判定（锚定行换人不算位移、拖动期间不计、丢帧照样比较、空白帧）、一键到底按钮（出现阈值一屏、未读按 oseq 数行、先瞬移到离底两屏再动画）；Mac 滚动状态机 `CCMacChatScrollState`（输入栏那块变高 / AppKit 回弹 / 读历史不抢滚）；**「处理中」卡片是列表最后一行**（12-19 22:02，原来钉在输入栏上方）：贴底时卡片行出现 / 消失跟底、同帧落地不再滚、晚一帧几何兜底、换步骤几何不变不滚、回复插在卡片上面仍跟底、消失只收一次不回弹、读历史时出现 / 换步骤 / 回复 / 消失都不拉回、读历史本机发送照样回底；卡片行位置 `rowIDs`（永远最后、回复插它上面、消失后回复是最后一条、不重复）、拖动中先不提交 `workingToCommit`（2×2×2 真值表、一闪而过的一轮不进列表）；4 条变异 4 杀 |
| `CCWorkingCardRules.swift` | `CCWorkingCardRulesTests.swift` | 90 | 「处理中」卡片（12-19 21:35，Chris：「你最多能显示几行，上来就给它放那么宽得了，别来回变」）：流水区固定占 4 行、跟此刻几条无关；0…12 条流水画出来都 ≤ 4 行、满了恰好铺满；id 按全局序号倒推、重复文字不撞；兜底（没快照「…」/ 任务＋动作 / 都空「…」）；1 条变异 1 杀 |；**标题条配色**（12-19 21:47，飞书 turquoise 浅青绿、等人浅橘）：四态互异、色相对、浅底够浅深底够暗、渐变两端接近、标题字对比 ≥ 4.5、灰字 ≥ 4.0、上下内边距常数；1 条变异 1 杀
| `CCWittyTipsRules.swift`（＋生成的 `CCWittyTips.swift`） | `CCWittyTipsTests.swift` | 82 | 「处理中」卡片标题换成飞书同款冒汗螃蟹＋俏皮话（12-19 21:40，Chris：「换成跟飞书一样的……飞书那个地方其实已经精心调过了」）：数据对得上 feishu.py（4 帧、102 句不重复、每 2 帧换一句，由 `tools/generate-witty-tips.py` 生成）；5 秒一帧、帧号循环的十个边界；每段 10 秒内同一句、段中间换帧不换句、过段边界会换（偶尔重复可以，跟飞书 `random.randint` 一致）；同一时刻重算同一句、不同种子起句散开、长跑每句都轮到；标题＝「帧 空格 句」；时钟往回拨 / NaN / 空列表不崩；nonisolated 编译期断言；6 条变异 6 杀（其中「不夹负数」靠越界崩溃杀、「去 nonisolated」编译期杀） |
| `VoiceAgent/` 全部源码（`Spike/` 原型除外） | `CCChatGuardTests.swift` | 7 | 守护测试 R15（设计稿 §0.1 / §0.3）：扫源码，「按文字 / 时间窗 / 前 N 个字去猜」的符号（`appEchoWindow` `resolveMine` `botReactionsOnMine` `matchPrefix` `replyGrace` `isRemoteVoice`）和挂在 `rows.count` 上的整区动画出现即失败。**测试先行：第 1 步写下时 7 条全失败（G1–G9 还在），第 4 步删完必须全过**。跑法不同：要把源码目录挂进容器当参数，见文件头 |
| `CCChatStore.swift`（＋`CCChatHistory` `CCReactionRules`） | `CCSameTextTests.swift` | 5 | 「连发同样的 hi」（设计稿 §6 测试先行表）：多设备连发、本机一条影子三条、同 id 不多、同文不按时间窗判。第 1 步接旧补拉合并时 4 条失败（G1 吞同文），第 3 步改接 `CCChatStore` 后 5/5 过；**按住说话送达判定**（12-17，Chris 13:54「语音显示发出、服务端没收到」，`CCVoiceDelivery`）：服务端一直 gone ⇒ 15 秒内等、到 15 秒标「没有送达」，问不到 / 影子没加载完同样；pending（在收 / 在转写）等到 180 秒；转写回传过的永不判没有送达；老「没听到声音」行 10 分钟以上清掉；老服务端（没有 `voiceack`）不报没有送达；判过没有送达的语音行拿到服务端那一行（带不带 state）都变回已发出、错误清掉，rejected 仍失败；语音行排队中 / 开跑后去掉；7 条变异 7 杀；**12-17 15 点改**（Chris 14:55 / 14:56）：阈值 5 秒、每秒问一次；只有服务端明确 gone 才判没有送达，pending / 问不到 / 没加载完只转圈、太久先不问；没序号的本机行收到「已交给 bot」状态推送不打断转圈（14:55 转写期间冒出「没有送达 · 删除」的根因）；删除入口只认明确失败，文字分「没有送达 / 没听到声音 / 没识别出来 · 删除」，已取消另走「已取消 · 重发 · 删除」；服务端给了状态就清掉本机失败原因；7 条变异 7 杀；**Mac 列表行数据**（12-17 15:46，`displayRows`）：顺序同仓库、时间行规则、只改状态（取消 / 改回 received / 排队中）时行数据必变、没变化时两次相等；**气泡底下多出 / 少一行要重量行高**（12-17 15:57）：取消、改回 received、状态推送 cancelled、没有送达、点重发回转圈都报 height:true，已发出→排队中只换小时钟报 false；3 条变异 3 杀 |
| `CCChatStore.swift`（＋`CCChatHistory` `CCReactionRules`） | `CCChatStoreTests.swift` | 133 | 新聊天页的仓库（§4.6 / §4.7 / §4.9）：120 种到达顺序结果相同（交换律）、旧 trev / rrev 不覆盖新的、截短版不覆盖完整版、正文更新不吃掉表情；待发尾段永远在下面、回执不挪位置、排序键 ≥ 已确认最大键＋1；来一条只发一个 insert、补拉按 oseq 插中间；待挂（附属物先到行后到）；只写一次（log / source / spoken，含 `nil -> false` 置 `height: true`）；同 oseq 按 id、墓碑移除；影子行 / 实时属性解析（含 `cc.source` / `cc.spoken` 与画板 `stageOnly` 过滤）；持久化往返 |
| `CCChatStore.swift`（`CCVoiceSendMark`） | `CCVoiceSendMarkTests.swift` | 58 | 按住说话气泡左边挂什么（Chris 12-21 00:07「发出去以后一直转圈，像没发出去」）：发完等转写 / 核对（pending、unconfirmed 等所有非排队状态）什么都不挂；排队中挂可取消小时钟；没发出去一律重发键；补发头 1 秒不挂也不露重发键、满 1 秒（闭区间）才挂不动的小时钟、时钟倒退不挂；`slowDelay` 不出负数、倒退最多等 1 秒、与 `.slow` 同步；任何组合都没有转圈。跑法同 `CCChatStoreTests`（CCChatHistory ＋ CCReactionRules ＋ CCChatStore）；5 条变异 5 杀（边界开闭、补发优先级、pending 挂时钟、倒退不夹、阈值改 0） |
| `CCVoiceBundleRules.swift`（＋`CCAttachRules` `CCChatHistory` `CCChatText`） | `CCVoiceBundleRulesTests.swift` | 30 | 按住说话带上输入框里的附件和字、合成一条（Chris 12-21 13:08「我先把图拖进去，然后输入语音，一松手语音就出去了，我希望这个时候把图和语音一块发出去」）：托盘空 ⇒ 跟原来一样（只有字也不带）；老服务端（`cc.caps` 没有 `voiceatts`）⇒ 不带、托盘留着；有在压缩的 ⇒ 不带；上传中 / 传完 / 失败过（会重传）都带；字有且 ≤ 2000 才带，超长附件照带、字留输入框；caps 解析（没属性 / 解不出 / 不是数组都 false）；attributes `cc.atts` 是保序的 id JSON 数组、字空不写 `cc.text`、引号换行原样；存盘往返无损、空附件 / 坏文件读回 nil；5 条变异 5 杀（拿掉老服务端判断、拿掉压缩中判断、不查字长、没附件也写 attributes、空字也写 cc.text） |
| `CCMacColumns.swift` | `CCMacColumnsTests.swift` | 50 | Mac / iPad 宽屏三栏随窗口宽度（2026-12-14，照微信 Mac 版缩小）：列表拖的宽度夹 180–380、先保聊天区 ≥ 360 再压列表、放不下就单栏（Mac 600 / iPad 612 左闭）、没量到不闪单栏、从宽拖到窄列表单调变窄且聊天区始终 ≥ 360；步骤详情页并排 ↔ 浮层带回差、边界附近来回拖不跳；窗口最小宽＝图标栏＋360；**右侧 sidebar 分栏**（2026-12-14，`split`）：不限宽、聊天始终 ≥ 360、宽度加起来等于窗口；窗口变窄**先压 sidebar 到 320、再压列表、再收列表、最后浮层**（顺序逐像素扫过）；并排 ↔ 浮层回差（692 / 668）边界来回拖不跳；文档推算（约 1000 并排、收列表约 752）；全屏盖整窗含图标栏、底下照关着排；拖分隔条夹 [320, 页宽 − 360]、NaN 不炸；7 条变异 7 杀 |
| `CCSidebarRules.swift` | `CCSidebarRulesTests.swift` | 214 | 右侧 sidebar 第一期（2026-12-14，设计 `docs/sidebar-design.md`）：**tab 状态机**（去重键聚焦、步骤同一轮不重复开并切子助手、没开过的新开在最后（12-14 22:55 起无预览 tab：连点 6 个文件＝6 个 tab、重复点只聚焦、⌥ 点原位换当前且被换的 ⌘⇧T 找回）、关当前选右 / 没右选左、关最后一个 sidebar 关并退出全屏、closed 最多 10 并报出掉出的 id、上限 20 关最久没看的（时钟回拨时刚开的当前 tab 也不关）、⌘⇧T 找回后仍不超上限、空的时候打开先放启动页、启动页原位换成别的 / 已存在就关启动页聚焦、换子助手记下来、⌃Tab 环形）；**路由** 4 类附件 × Mac / iPad / iPhone 全表、链接（⌘ 点击只在 Mac 走系统、mailto / tel 交给系统、file / data / javascript 三端都拦）、步骤图标；**地址栏**（补 https、IP / localhost:端口、一句话 / 单词 / 版本号走搜索、危险协议当搜索词、& 编码）、浏览器跳转白名单、地址显示真实主机；**链接文字冒充域名**（www / 子域名不报、后缀相同非子域名要报、不像域名不报）＋ ccwarn 改写往返；**快捷键**互不重复、不撞 App 已占用的键、⌘W / Esc 按状态解释（地址栏 → 全屏 → 收起）；**后台任务**分组（在跑只认快照、子助手 / 后台命令分开、已完成新的在前）；**WKWebView 池**（最多 3、正显示的不睡、旧的先睡、内存警告全睡、被杀重载优先）；nonisolated 编译期断言；18 条变异 16 杀 2 等价（`enforceLimit` 去掉「不关选中的」：新开的就是选中的；地址栏去掉「不含空格」：`looksLikeHost` 本来就拒空格）。12-14 23 点取消预览 tab 那轮另做 11 条变异 **11 杀 0 漏**（新开改回原位替换、插在当前右边、文件不去重、去重按文件名、⌥ 换掉的不进 closed、淘汰最新的、淘汰不保护当前〔用时钟回拨钉住，原先等价的那条现在杀得掉〕、淘汰的不进 closed、上限 19、聚焦不刷新时刻、⌘⇧T 不做上限）；「上限 19」第一次是漏的（断言全读 `maxTabs`，坑 ①），补了钉住 20 的断言；「新开改回原位替换」是靠下标越界崩掉杀的 |
| `CCChatText.swift` | `CCChatTextTests.swift` | 41 | 气泡显示前的纯文本处理（2026-12-15）：**飞书附件标记**（服务端 CloseCrab `channels/feishu.py` 拼给 bot 的 `[Attached image: 名 (saved at 路径)]` / `[Attached file: …]` / `[Failed to download image: …]`，样本照 f-string 抄、含截图原句）显示成「[图片]」，单发附件按扩展名分图 / 语音 / 视频 / 「[文件] 名」，**路径一字不露**、音视频后的 `[NOTE: …]` 一起吞、前后正文换行原样、半截 / 跨行不认；**列表圆点**行首「- 」「* 」「+ 」→「• 」、缩进保留、`---` / `-1` / 行内 `*斜体*` / 有序列表 / ``` 代码块里不动；nonisolated 编译期断言；6 条变异 6 杀 |
| `CCMarkdownBlocks.swift` | `CCMarkdownBlocksTests.swift` | 63 | 气泡 markdown 代码块切分（2026-12-19 20:28，Chris：``` 包起来的段落 App 里显示不出来、飞书是灰框）：**没有代码块原样一段、一个字不动**（含首尾空行、句中 ```、一行里的 ```a```、两个反引号、四格缩进）；围栏 ``` / ~~~ ≥3 个、缩进 ≤3、语言取信息串第一个词（含中文）；反引号围栏信息串带反引号不算；关围栏同字符、个数 ≥ 开、只跟空白（含 tab）——四个包三个（嵌套）、``` 不关 ~~~、```python 不关；**未闭合到末尾都是代码**（流式写到一半先出框）；空代码块、代码里空行 / 缩进 / markdown 原样、缩进围栏去同样多空格；文字段去首尾空行、全空段丢、相邻代码块、\r\n；nonisolated 后台调用；17 条变异 17 杀（第一轮「两个反引号也算」「没代码块也去空行」被快速路径挡着漏了，补了「别处有围栏字符」的样本才杀） |
| `CCSendFeedbackRules.swift` | `CCSendFeedbackRulesTests.swift` | 183 | 发送反馈（2026-12-14，Chris：「点击选择的时候没有音效」「手表发的语音经手机发出去时没有咻」）：7 种来源 × 按下 / 发出 / 失败 × 前台 × 耳机全表；打字和点选项按下轻震、**发出才响「咻」**、失败震错误；本机按住说话 / 重发发出「成功震＋咻」；**手表转发手机从不震，前台或戴耳机才响、后台外放不响**；锁屏 / 通知按钮全静；「咻」只在发出时出现；sent 不响的组合恰好 6 种；nonisolated 编译期断言；9 条变异 9 杀（1 条编译期） |
| `CCAttachRules.swift`（＋`CCChatHistory` `CCChatText` `CCChatSyncRules`） | `CCAttachRulesTests.swift` | 256 | 收发图片和文件第一期（2026-12-14，协议见 `docs/attachments-design.md`）：六个协议名 / 入参 / 回包 / 数据包字段逐字对齐设计文档（样本照文档紧凑 JSON 抄），单项缺字段 / id 不合法 / 布尔当数字不作废整行；**压缩长边 2576 不放大**（576 种宽高扫过：长边 ≤ 2576、不放大、宽高比误差 < 2%）、EXIF 方向 5–8 对调；**EXIF 白名单**（GPS / IPTC / 厂商块 / 机型一律不带、方向写 1、只留拍摄时间、任意新块出不去）；**数量 ≤ 9（图片文件合计）、文件 50 000 000 字节闭 / 图片 20 000 000 闭**（按 10^6，50 MiB 也拒）、说明 2000 字；托盘能不能发；`cc.post` 结果（missing 只重传一次、1400＝服务端没更新）；**LRU**（按最后使用、最新一个永远留、严格 LRU、同时刻按名字稳定、300 组随机）；一行怎么画（图片 / 文件 / 占位三种、kind=image 但 mime 不是图当文件、兜底字去标签后才是说明、兜底字往返）；气泡尺寸（729 种宽高不越界）；⌘V 粘贴三分支；影子行 atts 往返、本机 `cca-<cid>` 补拉不重画、存盘往返 / 老数据照读、**后来没带 atts 的那版不把图冲掉**；nonisolated 编译期断言；25 条变异 25 杀（1 条编译期）；**剪贴板 / 拖放内容怎么认**（12-14 18:35 Chris：「还不能贴剪切板里 copy 的图片，或者直接拖一个文件过来」）：按实际类型判（Mac 截图只有 png / tiff → 图、Finder 拷文件附带的文件名文字和图标 TIFF 不算、浏览器拷图附带的图片地址不算正经文字、网页连图带字按文字粘、iPhone 按 `hasImages`）、图片类型偏好 png > jpeg > … > tiff、「粘贴」菜单只有图 / 文件时也要亮；拖放一项怎么读（Mac 文件地址、无文件地址的图取字节、iPad「文件」拷副本、拖一段字 / 网址不当附件、占位和 dyn. 类型跳过）；8 条变异 7 杀 1 等价（「没图时网址也不算文字」：没图没字照样落到粘文字） |
| `CCReplyQueueRules.swift` | `CCReplyQueueRulesTests.swift` | 37 | 回复语音本地按序播放（2026-12-14，服务端 `cc.reply.turn` / `cc.reply.stop`、RPC `cc.reply.got` / `cc.reply.done`，Chris：「语音生成好了就可以把离线音频推过来，往后播放就全是本地流量」）：解析样本照服务端紧凑 JSON 抄、三种 mode、不认识的 mode 不认；**按 seq 排队**（乱序到达、同 fid 不重复、只有 local 进队、none 撤掉排着的）；一次一段（播放器出声就等、自己这段暂停着也等、别的段停在暂停不挡新回复、不在播放器里了＝结束回 done）；**缺段时停住等**（不跳过、后面的不先放，10 秒左闭放弃回 done）；失败跳过；**打断清空**（正在放的停播放器、没在放时不碰用户自己的重播）；120 秒过期；nonisolated 编译期断言；10 条变异 10 杀 |
| `CCPlaybackRules.swift` | `CCPlaybackRulesTests.swift` | 118 | 回复语音播放控制作用在谁身上（2026-12-14 晚，Chris 21:51：「服务器把完整音频推过来、我的播放器切成播放本地文件，这时我点暂停……没法暂停，非得一直播到结束」）：用一个小世界（本地播放器＋服务端播放器＋远程在本端压没压）按动作推进看谁在出声；**Chris 那条两种进法**（文件到了直接按暂停 / 已切到本地再按暂停）：本地停、服务端收到 `pause(fid)`、最后安静、**中间每一步都不漏远程的声音**（远程那路等服务端停了才还）；继续时本地放＋服务端放开、只听本地；一颗键（耳机 / 锁屏 / 手表）认当前段；老版本留下的「本地停着、远程还推同一段」也停得住；±10 秒本地在放时远程跟着挪同样秒数、暂停着拖还停着、没文件按比例（总长未知 ±15%）；轮到 App 本地播的段同步服务端、本地放旧段不去停服务端（老服务端也不误停）；**按下去那一刻刚好播完 / 接到下一段**：停此刻在出声的、两段之间 → 下一段先停住（3 秒左闭右开）；切换途中按的折进切换；**全组合不变量**（1350 组）：暂停绝不让任何东西开始出声、单声源（或两边同一段）暂停后必安静、继续绝不停掉在出声的；重播 / 停止 / 当前段 / 比例（气泡上单独那颗「切到本地」12-14 去掉，`.takeOver` 一并删了）；nonisolated 编译期断言；15 条变异 15 杀。**12-21 改**（Chris 13:49「最后一条就等于直接播完」）：⏭ 不再按「后面还有没有段」置灰，最后一段在放 / 暂停着 / App 本地播、一颗键都能跳，按完安静、服务端空了、不发重播；变异「改回 queued>0」7 条挂 |
| `CCPlaySync.swift`（＋`CCPlaybackRules` 的 `Intent`） | `CCPlaySyncTests.swift` | 154 | 服务端播放状态、所有设备跟着走（2026-12-15，Chris 11:07「MacBook 上点个重播，手机上就能听见声音」/ 11:10「服务器端维护一个播放状态」，服务端见 CloseCrab `docs/voice-playback-state.md`）：解析服务端 `cc.playback.state` 样本（dur 为 null、缺 ver / 不认识的 st 不认）；只收更大的版本号；锚点＋时间戳推位置、停着不走、夹在总长；校时取往返最短的样本、推送样本只在没拉过时用，**两台钟差 51 秒、往返差 8 倍算出的位置差 < 0.1 秒**；对齐：**Chris 的场景端到端**（Mac 点重播旧段只发 RPC 不先放 → 状态换成它 → Mac 和手机各从服务端位置装段、补上各自晚收到的那截、起播后位置一致 → Mac 点暂停 → 手机停在同一位置）、手机没文件 live 听流不动本地、local 却没文件去取、静音只同步不出声、0.3 秒内不拨、服务端放完本地剩一点让它放完、本地刚放完不从结尾再装、直播途中文件到了不自动切、蓝牙输出延迟补偿；操作映射（旧气泡点播放 ＝ 重播、一颗键四种状态、两段之间暂停不点名、seek 发秒数）；16 条变异 16 杀 |。**12-18 加 37 条**（Chris「小方块出来以后，播放 / 暂停 / 重播都应该优先播本地文件」）：live 段本机有文件且接管了才放本地（没接管＝文件到了不自动切、没文件听流不去取、静音不出声）、放宽的容忍；`Takeover` 只认「开始放时就有文件」和「有人按键」（补总长、队列变化、连上时放到一半都不算，换段作废）；`suppressLive` 真值表（按服务端的钟放完 ＋0.3 秒就还回来）；`predict` 每条命令、`target`；`settle`：晚 0.4 秒停住算这一下并记早动、版本号不新不算、RPC 在路上先来别的变化接着按本机走、RPC 回来却对不上以服务端为准、位置差太远不算、早动封顶 3 秒；**两种暂停分开**（2026-12-22）：搁置的段从原位置继续 / 重播从头、按住说话的 RPC 带 `reason:"ptt"`、松手不会变成从头重播、来源由服务端裁决 |
| `CCPlaySync.swift`（`Link` / `route` / `Probe` / `bubble`，`Takeover` / `predict` / `Pending`，＋`CCPlaybackRules` 的 `Intent`） | `CCPlaySyncSymmetryTests.swift` | 2498 | **两台设备的对称性**（2026-12-15 13:27，Chris「手机点了以后，MacBook 那边体现不出来……应该是对称的」）：照 CloseCrab `PlayState` 写的小服务端 ＋ 两台用 App 真逻辑的设备（`Link` 收推送 / 拉状态 / 重试 / 报到、`route`、`command`、`reconcile`、`bubble`），**A 操作 → B 对齐、B 操作 → A 对齐**同一串（重播、暂停、停着 ±10 秒、继续、一颗键、重播旧段、跳过、自然放完），平台 Mac×iOS、iOS×Mac、Mac×Mac、iOS×iOS（iOS 配置**不轮询**、只能靠推送；出声延迟 0 / 0.12 秒；本机钟偏 +51 / −3 秒）× 出声方式 local / live，每一下都核：操作的那台发了 RPC、没走老路、两台同一版状态、气泡图标 / 进度一样、local 时本地播放器同段同位置；同一串操作 Mac 按和 iOS 按服务端状态逐步一样；推送只认 `<房间>-speaker` 的 `cc.playback.state`、旧版本不回退；**四端**（Mac ＋ iPhone ＋ iPad，Chris 14:21「手机一点就把播放抢到手机本地去了」）：iPhone 按暂停 / ±10 秒 / 继续 / 重播旧段 / 一颗键，推送在路上、拉也拉不到的那段时间本机播放器原样不动、不 handoff，广播一到三台一起变；**13:23 那次**：拉状态超时不算老服务端、照样发 RPC；明确「没这个方法」后 bot 重新进房间立刻重拉 ＋ 重新报到（重启后能回到 local），漏了那一下 15 秒后自己再试；真老服务端才走老路；10 条变异 10 杀（推送 sender 判错、推送不进状态、任何失败都当老服务端、结论永不过期、重进房间不作废 / 不重新报到、没状态就走老路、气泡不看暂停、版本号不比大小、凭空凑成在放）。**另配一道源码检查** `python3 tools/check-room-delegates.py`：实现 `RoomDelegate` 的文件里不许有遮住 `LiveKit.Room` 的类型（13:27 推送收不到的真因，Linux 编不到 LiveKit、逻辑测试摸不到；把 `CCPlaySyncDriver` 的账本改回 `struct Room` 它就报） |。**12-18 改**：设备模型照新驱动（接管 / 本机先动 / 落定 / 拧流）；live 断言改成「有文件的设备放本地且直播流拧到 0、没文件的听流」；⑥ 四端 iPhone 有文件时按下去**本机先动**（推送在路上、拉也拉不到时也动）、另外两台等广播，仍每下都发 RPC、不走老路；新增 ⑦ Chris 12-18 场景：开始放时在合成 ⇒ live、文件到了不自动切、iPhone 暂停本机立刻停在本地文件上 ＋ 拧流、Mac 收到广播也接管、RPC 丢了本机照样接着放且不被拉回、晚到的回执落定后不往回拨、重播当前段（服务端 mode 仍 live）两台都从本地 0 秒放、飞书 ±10 作用在本地、放完还回直播流、下一段没文件听流、只有一台有文件的旧段那台放本地另一台听流。服务端模型补了「重播当前段只倒回 0」「合成中开始 ＋ 补总长」「RPC 丢失」。15 条变异 15 杀（接管被忽略、有文件就自动切、不认开始放 / 按键跳变 / 暂停继续、早动不计容忍、暂停 / 继续不先动、拧流不看空闲 / 接管、落定不看版本 / 状态、RPC 没回就让位、换段不作废、重播不从 0）；手动停着来新消息 → 搁置、两台都从原位置继续；一台按住说话停着、另一台按暂停 → 松手不顶掉（2026-12-22） |
| `CCPlaybackPollPolicy.swift` | `CCPlaybackPollPolicyTests.swift` | 40 | 播放状态轮询节奏（2026-12-19，Chris 21:59「后台放慢」，执行在 `CCPlaybackRemote.startPollerIfNeeded`）：**前台一律 1 秒、在不在放都一样**（10-06 起，这次不变）、后台在放（锁屏在听）1 秒、后台没在放 10 秒；「在放」＝ 服务端 active 且没暂停、或本机播放器在放这个房间（2×2×2 真值表，暂停着 active 仍为 true 不算）；只有后台→前台立刻刷，进后台 / inactive→background 不额外拉；端到端照轮询循环模拟：前台一分钟 60 次、后台闲 6 次、后台在放 60 次、后台 33 秒回前台当场拉一次再每秒、后台开始放 / 放完换档；nonisolated 编译期断言；10 条变异 10 杀（含拿掉 `nonisolated` 编译期杀） |
| `CCPTTAudioRules.swift` | `CCPTTAudioRulesTests.swift` | 46 | 按住说话时暂停播放、松手继续（Chris 12-20 09:20 取代按下压低；耗电案例第 8 项；执行在 `CCPTTPause`）。**12-21 08:57 起直接复用播放控制按钮**：这个房间在放（服务端在放或本机在放这个房间的段）⇒ 按下等于点「暂停」、松手等于点「播放」，没在放两头都不点、已经停着不替用户放起来；唯一例外是按住期间手动点了暂停 / 停止 / 跳过松手不点播放；远程音量 静音 × 时移压着 × speaker × 按住说话 16 格全举、静音房间松手仍是 0；**本机放本地文件时 bot 那张嘴在按住说话按下 / 松手、重播前后都是 0**（12-21 13:28）；nonisolated 编译期断言；4 条变异 4 杀 |
| `CCReplyCacheRules.swift`（＋`CCHistoryAudioRules`） | `CCReplyCacheRulesTests.swift` | 60 | 回复音频「已缓存到本地」＋播放 / 暂停键外的方框（2026-12-14，Chris 22:23）：文件名→fid 只认合法 `<fid>.m4a`；fid→缓存状态、房间不串、nil fid 未缓存；小世界（假磁盘＋跟 `CCReplyAudioStore` 同样的「后台写盘淘汰、回主线程照盘重扫」）：预合成写盘那一刻有框、**两段回主线程顺序颠倒不丢**（附用后台旧结果会丢的反例对照）、淘汰掉的框消失、刚播过的老段不淘汰、文件被删用时发现回到未缓存、直播段整段到达→切本地→被淘汰全程；外观只由「在不在本地」决定，读屏「已缓存到本地 / 在线」、悬停「音频已在本地 / 在线播放」逐字，描边 1～2 pt 半透明，减弱动态效果不动画、平常淡入 ≤0.25 秒；nonisolated 编译期断言；16 条变异 16 杀（含 1 条编译期杀，报的正是预期的隔离错误）；**不完整的音频不收**（2026-12-15 09:08，Chris「音频不完整，你推它干啥」—— 撤掉 7545ce2 的「音频不完整」标注）：老服务端带 `incomplete=1` 的丢掉、正常的照收，装过 7545ce2 的设备上遗留的 `<fid>.partial` 连同旁边那份半截 m4a 一起删、非法 fid 不认；4 条变异 4 杀 |
| `CCBubbleWidth.swift` | `CCBubbleWidthTests.swift` | 42 | 聊天气泡最大宽度（2026-12-15，Chris 11:19「两边宽度不一致，右边宽了，左边窄了」）：宽屏左右同一个数 `min(聊天区 × 0.64, 730)`，飞书截图那个窗口（1149pt）≈ 730、我们截图那个窗口（1278pt）＝ 730；手机不封顶（iPhone 不变窄）；宽度没量到 / NaN / 无穷落到上限；内容＝气泡 − 24 不为负；随宽度单调、永不超上限；Mac 最窄聊天区 360 不比原来行里剩的 222 窄；nonisolated 编译期断言；9 条变异 6 杀＋1 条编译期杀（报的正是预期的隔离错误），漏的 2 条是等价变异（多余的 isFinite 守卫），已把那两处守卫删掉 |；**`rowBubble`**（12-19 21:47「处理中」卡片固定取它）：封顶值和「聊天区 − 行里别的（Mac 138 / iOS 116）」取小，iPhone 393 ⇒ 277、Mac 1278 ⇒ 730、Mac 360 ⇒ 222，没量到退回封顶值，跟 bot 气泡在行里的最大宽逐点相等；1 条变异 7 处报红
| `CCFileViewerRules.swift` | `CCFileViewerRulesTests.swift` | 104 | 文件卡片点开用哪个查看器（2026-12-14，Chris：「你的 MD 文件就当纯文本打开了」）：扩展名（大小写不敏感）→ mime（带参数）→ UTType（含父类型，`net.daringfireball.markdown`），**md 不再落到 Quick Look**、CSV / TSV 走自己的表格（12-14 晚改，原来保留 Quick Look）、PDF/图片/认不出的仍走 Quick Look；**JSON 格式化只动空白**（键顺序、`1.0`、大整数、字符串里的括号逗号与转义原样，尾逗号按不合法，300 组随机结构往返＋幂等）；解码（BOM / UTF-16 / 坏字节容错）、2 MB 截断不切半个字；拼页（CSP 不放行脚本和任何网络来源、字号行高字色跟聊天正文、深色块、原文转义防注入、HTML 文件 CSP 插最前）；跳转（about: 放行、点了的 http(s)/mailto/tel 交给系统、自动跳转和 file/data/javascript 拦）；nonisolated 编译期断言；14 条变异 14 杀（第一轮「CSV 不保留 Quick Look」漏 —— 默认兜底本来就是 Quick Look，补了「.csv 但 mime 是 text/plain」才杀）|
| `CCFileViewerSyntax.swift`（＋`CCFileViewerRules` `CCHighlightJS`） | `CCFileViewerSyntaxTests.swift` | 175 | 文件查看页配色 / 表格 / 折叠（2026-12-14 晚，Chris：「没有任何 language 识别和配色」）：扩展名 / 文件名（Makefile、CMakeLists.txt）/ mime → highlight.js 语言名，**映射表用到的每个语言逐个在打包的 JS 里找到注册点**（47 个）、txt 不配色、认不出的代码扩展名自动检测、`.log` / 轮转日志走日志规则；**512 KiB 左闭**配色、超出不配色并提示、自动检测 64 KiB 左闭；highlight.js 输出按行切（跨行 span 行尾补关下行重开、每行配平、去标签逐字等于原文、末尾换行不多一行，300 组随机）；日志级别（glog 前缀、全大写取最左、小写只认标签样式、Python / Java 异常行、堆栈续行沿用错 / 警告色）；CSV（引号、引号里的逗号和换行、`""`、CRLF / CR、BOM、空行、截断、分号嗅探、千分位与百分号数字列判定）；JSON 折叠树（键顺序与 `1.0` / 大整数原样、空容器、「N 项」、逗号位置、尾逗号拦、太深退回、防注入，300 组随机 token 一致）；拼页（CSP、无 script、行号是 CSS 计数器不进正文、表头吸顶、深色底色同终端）；nonisolated 编译期断言；18 条变异 18 杀 |
| `CCHitRules.swift` | `CCHitRulesTests.swift` | 67 | 小图标按钮的点击区（2026-12-15，Chris 12:48「这三个小点点的点击范围太狭窄了，必须点到点点本体才行」）：下限鼠标 28、触屏 44；外扩只补不够的一边、对半分、永不为负（扫 0–60 全格）；空隙对半分加起来正好等于空隙；尺子自检（原来手机「在跑的任务 ↔ ＋」重叠 4pt、Mac 播放键键间 12pt 死区都得报出来）；标题栏 Mac 28 / iPad 44 且相邻不重叠；Mac 输入栏图标中心不挪（26＋16 ＝ 28＋14）；**回复气泡播放键 ＋ 步骤图标两个平台每颗 ≥ 下限、相邻不重叠也不留缝**（有没有「跳过本段」两种排法）、外扩不盖正文不出气泡、iPhone 整排总宽不变 268；手机输入行三颗 ≥ 44×44、「在跑的任务 ↔ ＋」不重叠不留缝、不越过输入框和内边距；nonisolated 编译期断言；16 条变异 16 杀 |
| `CCLectureStageRules.swift` | `CCLectureStageRulesTests.swift` | 70 | 多媒体讲课模式「动态画板」纯逻辑（2027-01-01）：`CCStageMeta` / `CCStageTable` 解析与合并；`stageJSONFromLive`；`buildRoomTimeline`（整间房时间线合并 `show` 卡与未覆盖 `ccr-<fid>` 文字段、按 `fid` 去重、上限截尾保留最新并重编号）；`initialOpen`（含 `preferLatest` 与他轮在播点旧卡进 `browsing`）；`project`（锁步跟播、前言/无卡文字页、同轮全卡已到立即切文字页、1.5s 竞态缓冲与 2.0s 文字页降级、跨轮 0.4s 宽限切文字页、`stop=True` 护栏、手动 `browsing` 不抢屏）；`manualPage`、`replayQueue`；`CCStageHUDRules`（5 把常驻锁、Mac 悬停 `shouldRevealOnHover`、直播态 `dur==nil` 无分母、文字页重播）；`CCStageLayout`（`media`/`split` 切换）；`CCStageTranscriptRules`（中英文分句、段落换行、`dur==nil` 不编高亮、按字符权重 `pos/dur` 估算） |

> 数字人那三个（`CCVisibilityPolicy` / `CCAvatarState` / `CCAvatarRoles`）连同测试
> 2026-12-16 随数字人归档一起删了（见 `docs/settings-cleanup-design.md`）。下文几处
> 拿它们举的例子留着当教训，代码去 git 历史里找。
>
> `CCMotionPolicy` 被抽出来的理由值得单独说一句：它**只在用户打开了辅助功能
> 开关时才生效**。开发、演示、给人看 demo 永远走不到那条分支 —— 写反了
> 不会有任何人发现，直到一个真正需要它的人装上 app。
> 这正是「往 Foundation-only 文件里塞」这条规则要捞的那类逻辑。

## 怎么跑

一条命令全跑（Linux 走 docker `swift:6.2-noble`，macOS 走本机 `xcrun swiftc`）：

```bash
python3 tools/run-offline-tests.py                 # 全部，汇总通过 / 失败 / 需要 Mac
python3 tools/run-offline-tests.py CCLook CCChat   # 只跑名字里含这些子串的
python3 tools/run-offline-tests.py --list          # 只看每个测试解析到哪些源文件
```

基线结果在 [`docs/test-baseline.md`](../docs/test-baseline.md)。

**每个测试文件头上写机器可读的几行**，脚本靠它们编译，不写路径（文件搬了目录照样找得到，文件名全仓库唯一）：

```swift
// 跑法：python3 tools/run-offline-tests.py CCChatStoreTests
// deps: CCChatHistory.swift CCReactionRules.swift CCChatStore.swift   // 被测源文件，只写文件名；没有就写 -
// swiftc: -O -D DEBUG          // 可选：额外编译参数
// args: VoiceAgent             // 可选：运行参数，仓库内相对路径
// needs-mac: 用 CryptoKit       // 可选：Linux 上跳过，记为「需要 Mac」
// kind: bench                  // 可选：基准程序，跑完退出 0 就算过
```

脚本做的事等价于手动：

```bash
mkdir -p /tmp/swtest && cp <deps 里的文件> /tmp/swtest/ && cp Tests/CCLookTests.swift /tmp/swtest/main.swift
docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
  bash -c 'swiftc -swift-version 6 -default-isolation MainActor *.swift -o t && ./t'
```

几件事不能省：

- **`-default-isolation MainActor`** —— 工程开了
  `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`。不加这个标志，编过了不等于
  Xcode 里编得过：漏标的 `nonisolated` 只有加上它才会报出来。
- **文件名必须是 `main.swift`** 才能写顶层语句。
- **用 `swiftc` 编，不要 `cat … | swift -` 解释运行**：解释运行默认 Swift 5 模式，Swift 6 的并发检查不报（`CCDiagUploadTests` 就这样藏过一个 `stderr` 错误）。
- Linux 上没有 zlib / CoreGraphics 模块，脚本会加 `-I tools/linux-shims` 补上（见那里的 `module.modulemap`）。
- 依赖写全：被测文件后来用上了别的文件，`deps` 要跟着加（第 0 批就查出 6 个测试因此编不过）。

另有一道**纯逻辑类型检查关卡**：`tools/typecheck-rules.sh` 把全部只 import Foundation 的源文件一起 `swiftc -typecheck`，
谁让纯逻辑文件用上了界面 / LiveKit / 非纯文件里的名字就报错。新写的纯逻辑文件要加进它的清单。

## 全绿不算数，要做变异测试

测试全绿只说明「现在没红」，不说明「错了会红」。加完规则要手动改坏源码、
确认测试真的会炸。`CCLook` 现有 10 条变异（区间开闭、边界值挪位、比较符方向、
跨夜漏加、负数不折回、auto 不看时钟、off 也给图、秒数不参与、两档标签撞名），
**10 杀 0 漏**。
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

## 界面回归（真机 XCUITest，tommy 在公司 Mac 上跑）

设计稿 §7.2。工程在仓库根目录 `UITests/`，**独立于 `VoiceAgent.xcodeproj`**：零 SPM 依赖、零签名配置，
只有一个空壳 host（`CCChatUITestHost`）和 UI 测试 target（`CCChatUITests`）。被测的是装在真机上的 VoiceAgent
本身（`XCUIApplication(bundleIdentifier:)`），带启动参数打开 App 里的测试页；**判定在 App 里做**，测试只读
`cc.probe` 这个无障碍元素的 label（结论）和 value（明细），App 同时把明细写进 Documents 里的 JSON。

只测两台：**iPhone 跑 XCUITest；Mac 不跑 XCUITest**（Santa 拦，直接命令行起 Debug 版跑原型自检）。iPad 暂缺。
公司 Mac 上模拟器被 Santa 拦，一律真机。

| 测试（`-only-testing:CCChatUITests/…`） | App 里打开什么 | 测什么 |
|---|---|---|
| `CCChatUITests/testU5BlankIphone5Rounds` | `-ccUITest YES` → `Chat/UITest/CCUITestScreen` | U5 / U6（18:29 切走回来黑屏）：真 `ChatView`、200 条，切走 / 切回 6 次；冷启动第一次 ≤ 300 ms、其余 ≤ 150 ms |
| `CCChatUITests/testU1U11SendIphone5Rounds` | 同上 | U1（18:38 发出去往下沉、消失）＋ U11（18:41 发送后键盘收起）：**真点输入框、真打字回车**连发三条 hi |
| `CCSpikeUITests/testSpikeR5Iphone10Rounds` 等 | `-ccSpike YES` / `-ccSpikeLegacy YES` | 第 0 步原型自检 / 旧代码校准（原型删掉时一起删） |

「连发同样的 hi」是离线测试 `CCSameTextTests.swift`；U2（同文连发 ＋ 断线补拉 ＋ 引用 ＋ 回点）要假服务端，随第 3 步加。

**旧代码对照**：分支 `test/legacy-73eb623` ＝ 73eb623（11c3f8d 之前）＋ 同一个测试页。第 1 步「四个问题在旧代码上稳定失败」
就是拿它编、装、跑上面两条；之后不再每版重跑（Chris 12-16 21:52）。

### 跑法

```bash
# 1. 编 UI 测试包（不签名）
cd UITests
xcodebuild -project CCChatUITests.xcodeproj -scheme CCChatUITests -destination 'generic/platform=iOS' \
  -derivedDataPath ./dd CODE_SIGNING_ALLOWED=NO build-for-testing

# 2. 手动签名 dd/Build/Products/Debug-iphoneos/ 下的 CCChatUITestHost.app 和 CCChatUITests-Runner.app
#    （先签 Runner 里的 Frameworks、PlugIns/*.xctest，再签外层；Runner 的 entitlements 要
#     application-identifier = <团队号>.<Runner 的 bundle id>、get-task-allow = true）。
#    证书、描述文件、团队号只在本机，不入库（.gitignore 已挡 *.mobileprovision / *.p12 / dd/）。

# 3. 编、签、装被测 App（VoiceAgent，Debug，同平时装真机的流程）

# 4. 跑并上传（等解锁、只收开跑后新产生的 JSON；结果目录由派单给）
UITests/run-iphone.sh UITests/dd/Build/Products/CCChatUITests_iphoneos*.xctestrun <UDID> gs://<结果目录> \
  CCChatUITests/testU5BlankIphone5Rounds CCChatUITests/testU1U11SendIphone5Rounds
```

开跑前设备必须解锁（`devicectl device info lockState` 看 `passcodeRequired: false`），否则 xcodebuild 卡在 preflight；
测试页打开时 App 会关自动锁屏。**跑完把 App main 最新正式版装回去**（测试版和正式版同一个 bundle id）。

### ⚠️ 测键盘不要用 `typeText`（12-17 凌晨 r3–r8 真踩过）

真机上 `XCUIElement.typeText` 的输入走的是**模拟硬件键盘**那条事件路径：每打一次字，系统把软键盘收到高度 0，
停打约 1.1 秒再弹回来，而输入框的第一响应者从头到尾没变、App 里也没有任何 resign / become / reloadInputViews。
看起来跟「发完消息键盘自己收回去」一模一样，r3–r7 为它查了五轮（换发送方式、清空方式、输入法、拆列表侧都一样）。
r8 对照坐实：App 自己往输入框插字再发（H）、只许苹果键盘时逐个点软键盘按键（G），三条发送键盘一次都没收。

规矩：
- **U11（发送后键盘不收）只用 `testKeyboardVerify` 的 G / H 两种方式测**；凡是用了 `typeText` 的用例，键盘相关的读数一律不算。
- 键盘在不在看 App 内的 `keyboardWillChangeFrame` 终点高度（测试页已经记），**不看 `app.keyboards`**：第三方输入法（微信输入法）下它永远查不到。
- **跑完一定要把 App 关掉**（`app.terminate()`）。XCUITest 给的启动参数（`-cc.rooms` 只留一个房间、`-ccUITestSystemKeyboard` 禁用第三方键盘等）在那个进程活着期间一直有效；12-17 00:15 Chris 接着用的正是冒烟测试拉起来的进程，结果「只有 Jarvis 能点、别的房间都不让点」。在 Chris 的日常手机上跑完冒烟，回报里要写「App 已关掉」。
- 列表行的位置探针要跳过「已提交未渲染」帧（集合视图模型层偏移已变、表现层还是旧的、没有动画在跑），否则插入那一帧会读出「被输入栏盖住、差一整行」的假象；测试页的结论里会写跳过了几帧。

### 耗电对照测试（全自动，`UITests/run-power-ab.sh`，2026-12-19）

手机插在 Mac 上、解锁一次之后不用人碰：脚本按场景逐个「冷启动 App（带 `-ccPowerTest` 参数）→ 等房间全连上 →
把黑屏 host（`CCChatUITestHost -ccPowerHold YES`：全黑、关自动锁屏）拉到前台让 App 进后台 → xctrace 录 10 分钟 →
看 App 是否被挂起 → 冷却」，最后汇总 `summary.md`。测试在 `UITests/CCChatUITests/CCPowerUITests.swift`，
App 侧参数在 `VoiceAgent/Modules/CrabFoundation/Rules/CCPowerTest.swift`，每分钟打点在 `CCPowerMeter.swift`，汇总脚本 `UITests/power_summary.py`。

- **为什么不锁屏**：锁了要密码，后面的场景就没人能解锁。屏幕一直亮着（黑屏），读数里带一份「屏幕亮着」的系统底噪，各场景相同、对比时抵掉；跟「真锁屏」的差别靠可选的最后一组 `WITH_LOCK=1`（S7-lock）补。
- **不改用户设置**：`-ccPowerTest YES` 时 `CCStore` 的房间勾选 / 当前房间 / 闲置时长 / 静音名单 setter 一律不写，读按参数覆盖。不用 `-cc.onlineRooms` 这种参数域覆盖 —— 参数域只管读，App 一写就把临时值落进持久域。测前测后各拍一次持久化原值（`testPowerSnapshot`）比对。
- 收尾 `testPowerFinish` 关掉测试进程、不带参数重新拉起 App、回主屏。

Mac：`xcodebuild … -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build`，然后
`VoiceAgent.app/Contents/MacOS/VoiceAgent -ccSpike YES -ccSpikeAuto YES -ccSpikeQuit YES` 跑 10 次，结果在 `~/Documents/spike-mac-*.json`。

## 诊断日志：从真机拉下来（`CCDiagLog`，2026-12-21）

App 把连接 / 探活 / 重连 / RPC 失败 / 发送 / 音频会话 / 按住说话 / 锁屏卡片 / 耳机命令这些事件写进本机，
一行一条：`2026-12-21 19:21:03.123+08:00 [CCReconnect] hulk 探活 → dead（硬超时 10 秒 RPC 没返回）…`。
不写消息正文（只记 id / 长度 / 类型）、不写 token（`CCDiagLogRules.redact` 兜底抹）。

- 目录：App 容器里的 `Library/Application Support/diag/`，文件 `diag-<UTC 时间>.log`；
  单文件 1.5 MB 换新、最多留 6 个、总量封顶 10 MB；后台串行队列攒批，2 秒或 32 KB 落一次盘，进后台 / 锁屏 / 被杀前同步落盘
- 诊断页（「连接诊断」）有「导出日志」（iPhone 弹分享面板，Mac 弹「存储为…」）和「拷贝最近 300 行」
- bundle id：`com.higcp.closecrab.voice`

**iPhone / iPad**（Mac 上，设备连着、已解锁）：

```bash
# 先看有哪些文件
xcrun devicectl device info files --device <UDID> \
  --domain-type appDataContainer --domain-identifier com.higcp.closecrab.voice \
  --subdirectory "Library/Application Support/diag"
# 拉整个目录
xcrun devicectl device copy from --device <UDID> \
  --domain-type appDataContainer --domain-identifier com.higcp.closecrab.voice \
  --source "Library/Application Support/diag" --destination ./diag-iphone
# 目录拉不下来就按上面列出的文件名一个一个拉：--source "Library/Application Support/diag/diag-….log"
```

**Mac**（App 开了沙箱，所以在容器里）：

```
~/Library/Containers/com.higcp.closecrab.voice/Data/Library/Application Support/diag/
```

Mac 上 App 自己的日志开头那行 `━━━━ 启动 …` 里也写了实际目录（`日志目录=…`），以那一行为准。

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
   不报错、直接退回系统字 —— 所以当年手写体没装上时，设置页会把
   `CCHandFont.lastNote` 原样显示出来，而不是留一个拨了没反应的开关
   （手写体 2026-12-16 已删，道理照旧）。
