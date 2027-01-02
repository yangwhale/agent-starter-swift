"""python3 tools/generate-witty-tips.py [/path/to/CloseCrab/closecrab/channels/feishu.py]

把飞书进度卡片标题用的螃蟹动画帧和俏皮话搬进 App（VoiceAgent/Modules/CrabChat/Rules/CCWittyTips.swift）。
唯一源头是 CloseCrab 的 feishu.py：`_CRAB_FRAMES` / `_WITTY_TIPS` / `_TIP_CHANGE_EVERY`。
用 ast 读字面量，不 import 那个模块（它一 import 就要连 Firestore、拉一堆依赖）。
改了 feishu.py 里的内容就重跑这个脚本，把生成的 Swift 文件一起提交。
"""
from pathlib import Path
import ast
import sys

root = Path(__file__).resolve().parents[1]
src_path = Path(sys.argv[1] if len(sys.argv) > 1 else Path.home() / 'CloseCrab/closecrab/channels/feishu.py')
tree = ast.parse(src_path.read_text(encoding='utf-8'))

wanted = {'_CRAB_FRAMES', '_WITTY_TIPS', '_TIP_CHANGE_EVERY'}
found = {}
for node in tree.body:  # 只认模块顶层的赋值
    if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
        name = node.targets[0].id
        if name in wanted:
            assert name not in found, f'{name} 在 feishu.py 顶层赋值了不止一次'
            found[name] = ast.literal_eval(node.value)
assert set(found) == wanted, f'feishu.py 里没找到：{wanted - set(found)}'

frames, tips, every = found['_CRAB_FRAMES'], found['_WITTY_TIPS'], found['_TIP_CHANGE_EVERY']
assert frames and all(isinstance(s, str) and s for s in frames)
assert tips and all(isinstance(s, str) and s for s in tips)
assert isinstance(every, int) and every >= 1


def swift_literal(s: str) -> str:
    assert not any(ord(c) < 0x20 or c == '\x7f' for c in s), f'带控制字符：{s!r}'
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'


out = [
    '// 自动生成，别手改。改 CloseCrab 的 closecrab/channels/feishu.py 后重跑：',
    '//   python3 tools/generate-witty-tips.py [/path/to/feishu.py]',
    '// 来源：feishu.py 的 `_CRAB_FRAMES` / `_WITTY_TIPS` / `_TIP_CHANGE_EVERY`（飞书进度卡片标题）。',
    '// 怎么用这些数据见 `CCWittyTipsRules`。',
    '',
    'nonisolated enum CCWittyTips {',
    '    /// 冒汗的小螃蟹，一帧一个（feishu.py `_CRAB_FRAMES`）。',
    '    static let crabFrames: [String] = [',
    *[f'        {swift_literal(s)},' for s in frames],
    '    ]',
    '',
    f'    /// 每几帧换一句俏皮话（feishu.py `_TIP_CHANGE_EVERY`）。',
    f'    static let tipChangeEvery = {every}',
    '',
    f'    /// 俏皮话，{len(tips)} 句（feishu.py `_WITTY_TIPS`）。',
    '    static let tips: [String] = [',
    *[f'        {swift_literal(s)},' for s in tips],
    '    ]',
    '}',
    '',
]
dst = root / 'VoiceAgent/Modules/CrabChat/Rules/CCWittyTips.swift'
dst.write_text('\n'.join(out), encoding='utf-8')
print(f'{dst.relative_to(root)}: {len(frames)} 帧, {len(tips)} 句, 每 {every} 帧换一句')
