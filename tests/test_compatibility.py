# -*- coding: utf-8 -*-
"""iOS 兼容性静态检查：扫描 deployment target 16.1 不支持的 API。

已知的 iOS 17+ API（用了会编译失败或崩溃）：
  - .contentTransition(.numericText())  → iOS 17
  - .phaseAnimator / .symbolEffect      → iOS 17
  - @Observable 宏                      → iOS 17
  - .scrollBounceBehavior               → iOS 16.4
  - ContentUnavailableView              → iOS 17
  - .containerBackground(for: .activity) → iOS 17（Live Activity 用 .widget）
"""
import os
import re

ROOT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'ios')
IOS17_PATTERNS = {
    '.numericText()': 'iOS 17 contentTransition(.numericText())',
    '.phaseAnimator': 'iOS 17 phaseAnimator',
    '.symbolEffect': 'iOS 17 symbolEffect',
    '@Observable': 'iOS 17 @Observable 宏',
    'ContentUnavailableView': 'iOS 17 ContentUnavailableView',
    '.scrollBounceBehavior': 'iOS 16.4 scrollBounceBehavior',
}

# 已知白名单：这些注释里提到关键词但不是实际调用
WHITELIST_COMMENTS = True

issues = []
file_count = 0
for dirpath, _dirs, files in os.walk(ROOT):
    for fn in files:
        if not fn.endswith('.swift'):
            continue
        path = os.path.join(dirpath, fn)
        with open(path, encoding='utf-8') as f:
            lines = f.readlines()
        file_count += 1
        for lineno, line in enumerate(lines, 1):
            stripped = line.strip()
            # 跳过注释行（文档里常提到这些 API 名说明为什么没用）
            if stripped.startswith('//') or stripped.startswith('*'):
                continue
            for pat, desc in IOS17_PATTERNS.items():
                if pat in line:
                    issues.append((os.path.relpath(path, ROOT), lineno, desc))

print(f'── iOS 16.1 兼容性静态检查（扫描 {file_count} 个 Swift 文件）──')
if issues:
    for rel, lineno, desc in issues:
        print(f'  ✘ {rel}:{lineno} — {desc}')
    raise SystemExit(f'发现 {len(issues)} 处 iOS 16.1 不兼容 API')
print('  ✔ 未发现 iOS 17+ API（deployment target 16.1 安全）')
