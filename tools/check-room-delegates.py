#!/usr/bin/env python3
"""实现 LiveKit `RoomDelegate` 的文件里，不许有自己声明的、名叫 `Room` 的类型（2026-12-15）。

为什么要这一道检查：`RoomDelegate` 的方法**全是可选的**。委托方法写成 `func room(_ room: Room, ...)` 时，
如果同一个作用域里有个自己的 `struct Room`（`CCPlaySyncDriver` 当时的房间账本），`Room` 指的就是它、不是 `LiveKit.Room` ——
参数类型对不上，这个方法就不是协议要求的那一条，SDK 一次都不会调；编译照过，最多一条容易被忽略的 warning。
结果是服务端播放状态的推送在每台设备上都被静默丢掉（Chris 12-15 13:27「手机点了以后，MacBook 那边体现不出来」）。

Linux 上编不了 LiveKit，逻辑测试摸不到这一层，只能按源码文字查：
  ① 文件里出现 `RoomDelegate`，又声明了 `struct|class|enum|actor|typealias Room` → 失败；
  ② 委托方法 `func room(_ room: X,` 里的 X 只能是 `Room` 或 `LiveKit.Room`（防止有人把参数类型写成别的）。

用法：python3 tools/check-room-delegates.py [VoiceAgent 目录]   退出码 0 ＝ 干净，1 ＝ 有问题。
"""
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parent.parent / "VoiceAgent")
shadow = re.compile(r"^\s*(?:(?:private|fileprivate|internal|public|final|nonisolated)\s+)*"
                    r"(?:struct|class|enum|actor|typealias)\s+Room\b", re.M)
method = re.compile(r"func\s+room\s*\(\s*_\s+\w+\s*:\s*([\w.]+)\s*,")
bad = []
files = 0
for f in sorted(root.rglob("*.swift")):
    text = f.read_text(encoding="utf-8")
    if "RoomDelegate" not in text:
        continue
    files += 1
    for m in shadow.finditer(text):
        line = text.count("\n", 0, m.start()) + 1
        bad.append(f"{f}:{line}: 声明了名叫 Room 的类型，会遮住 LiveKit.Room，本文件里的 RoomDelegate 方法收不到回调")
    for m in method.finditer(text):
        if m.group(1) not in ("Room", "LiveKit.Room"):
            line = text.count("\n", 0, m.start()) + 1
            bad.append(f"{f}:{line}: RoomDelegate 方法的第一个参数类型是 {m.group(1)}，应为 LiveKit.Room")
for b in bad:
    print(b)
print(f"检查了 {files} 个实现 RoomDelegate 的文件：{'有问题' if bad else '干净'}")
sys.exit(1 if bad else 0)
