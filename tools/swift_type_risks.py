# 本地无 Swift 编译器时的类型风险静态检查。
# 重点扫两类高频编译错误：
#   1) ForEach(x, id: \.self)  但 x 的类型是 Dictionary 数组（非 Hashable -> 编译不过）
#   2) @State 声明为 [String: Any] / [[String: Any]] 却直接进 ForEach
# 用法：python tools/swift_type_risks.py
import os
import re
import sys

ROOT = os.path.join(os.path.dirname(__file__), '..', 'ios')

# Dictionary 字面量类型别名
DICT_TYPES = re.compile(
    r'@State\s+private\s+var\s+(\w+)\s*:\s*(\[\[String\s*:\s*Any\]\]|\[String\s*:\s*Any\])')
# ForEach(x, id: \.self)
FOREACH_SELF = re.compile(r'ForEach\(\s*([\w.]+)\s*,\s*id:\s*\\\.self')

risks = []
scanned = 0

for dirpath, _dirs, files in os.walk(ROOT):
    for fn in files:
        if not fn.endswith('.swift'):
            continue
        path = os.path.join(dirpath, fn)
        try:
            src = open(path, encoding='utf-8').read()
        except (OSError, UnicodeDecodeError):
            continue
        scanned += 1

        # 收集本文件里 @State 声明的 Dictionary 类型变量
        dict_vars = {m.group(1) for m in DICT_TYPES.finditer(src)}

        # 也收集显式类型注解的 Dictionary 变量（含 non-SwiftUI 作用域）
        for m in re.finditer(r'\b(?:var|let)\s+(\w+)\s*:\s*\[\[String\s*:\s*Any\]\]', src):
            dict_vars.add(m.group(1))
        for m in re.finditer(r'\b(?:var|let)\s+(\w+)\s*:\s*\[String\s*:\s*Any\]', src):
            dict_vars.add(m.group(1))

        for m in FOREACH_SELF.finditer(src):
            var = m.group(1).split('.')[-1]
            if var in dict_vars:
                line = src[:m.start()].count('\n') + 1
                risks.append((path, line, f'ForEach({var}, id: \\.self) 但 {var} 是 Dictionary 数组（非 Hashable，编译不过）'))

        # @State var x: [[String: Any]] 后面被赋值成别处数组时也要小心——只报明显的
        for m in DICT_TYPES.finditer(src):
            name = m.group(1)
            line = src[:m.start()].count('\n') + 1
            # 若同一变量名后面跟 ForEach(名字) 无 id → 也可能报错（要求 Identifiable）
            for fm in re.finditer(r'ForEach\(\s*' + re.escape(name) + r'\s*\)', src):
                fline = src[:fm.start()].count('\n') + 1
                risks.append((path, fline,
                              f'ForEach({name}) 但 {name} 是 Dictionary 数组（无 Identifiable，编译不过）'))

if risks:
    print(f'!! 发现 {len(risks)} 处类型风险：')
    for path, line, msg in risks:
        rel = os.path.relpath(path, ROOT)
        print(f'  {rel}:{line}: {msg}')
    sys.exit(1)
print(f'扫描 {scanned} 个 Swift 文件，0 处 Dictionary/ForEach 类型风险')
