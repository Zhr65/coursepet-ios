"""Swift 括号/引号静态检查（支持字符串插值嵌套）。

背景：项目无 Xcode，Codemagic 一轮构建要等很久，本地先挡掉语法级错误。
早期的 check_swift_static.py 把 "..." 整体吞掉，遇到
    "...\\(a.isEmpty ? "无" : "\\(a)")"
这种插值里再套字面量就算错（外层字符串在第一个内部引号处提前结束），
后来的 find_unbal_paren.py 同样把插值内容整段丢弃，也会误报。

本脚本按 Swift 真实词法走：
  - 普通字符串 "..." 里的 \\( ... ) 是插值，内部回到代码态解析，且支持嵌套
  - 原始字符串 #"..."# / ##"..."##：里面 \\#(...) 才是插值，普通 \\ 不转义
  - 三引号多行字符串
  - 注释 // 与 /* */（块注释可嵌套）

用法：
    python tools/swift_balance.py                 # 全项目扫描
    python tools/swift_balance.py FILE...         # 指定文件
    python tools/swift_balance.py --ctx 3 FILE    # 调大上下文
"""
import os
import sys

# 相对本文件定位 ios 目录（Windows 本机与 Codemagic macOS 通用）
ROOT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'ios')


class Lexer:
    """把源码转成只含结构字符的串：注释、字符串内容替换为空格（换行保留以便定位）。"""

    def __init__(self, src):
        self.s = src
        self.n = len(src)
        self.i = 0
        self.out = []

    def emit(self, ch):
        self.out.append(ch)

    def blank(self, ch):
        self.out.append('\n' if ch == '\n' else ' ')

    def run(self):
        self.code(is_interp=False)
        return ''.join(self.out)

    # ---------- 注释 ----------
    def line_comment(self):
        while self.i < self.n and self.s[self.i] != '\n':
            self.blank(self.s[self.i])
            self.i += 1

    def block_comment(self):
        level = 1
        self.blank(' ')
        self.blank(' ')
        self.i += 2
        while self.i < self.n and level > 0:
            if self.s[self.i:self.i+2] == '/*':
                level += 1
                self.blank(' '); self.blank(' ')
                self.i += 2
            elif self.s[self.i:self.i+2] == '*/':
                level -= 1
                self.blank(' '); self.blank(' ')
                self.i += 2
            else:
                self.blank(self.s[self.i])
                self.i += 1

    # ---------- 代码 ----------
    def code(self, is_interp):
        r"""is_interp=True 表示当前是 \( ... ) 插值体：
        它的收尾 ) 是插值包装符，不是代码括号，不能计入配对。"""
        while self.i < self.n:
            c = self.s[self.i]
            two = self.s[self.i:self.i+2]

            if two == '//':
                self.line_comment()
                continue
            if two == '/*':
                self.block_comment()
                continue

            if c == '#':
                hashes = 0
                j = self.i
                while j < self.n and self.s[j] == '#':
                    hashes += 1
                    j += 1
                if j < self.n and self.s[j] == '"':
                    self.emit(' ')
                    self.i += 1          # 吃掉 '#'
                    self.string(hashes=hashes)
                    continue
                self.emit(c)
                self.i += 1
                continue

            if c == '"':
                self.string(hashes=0)
                continue

            if c == '(':
                self.emit('(')
                self.i += 1
                self.code(is_interp=False)
                continue

            if c == ')':
                self.i += 1
                if is_interp:
                    return               # 插值收尾，不计入
                self.emit(')')           # 闭合调用方发出的 '('
                return

            if c == '\n' and is_interp:
                return                   # 容错：插值没闭合

            self.emit(c)
            self.i += 1

    # ---------- 字符串 ----------
    def string(self, hashes):
        """当前 self.i 指向开引号。hashes>0 表示原始字符串。"""
        triple = self.s[self.i:self.i+3] == '"""'
        quote = '"""' if triple else '"'

        for _ in range(len(quote)):
            self.blank(quote[0])
        self.i += len(quote)

        while self.i < self.n:
            c = self.s[self.i]

            # 插值判定
            if hashes == 0 and c == '\\' and self.s[self.i+1:self.i+2] == '(':
                self.blank(' '); self.blank(' ')
                self.i += 2
                self.code(is_interp=True)
                continue

            if hashes > 0:
                seq = '\\' + '#' * hashes + '('
                if self.s[self.i:self.i+len(seq)] == seq:
                    for _ in range(len(seq)):
                        self.blank(' ')
                    self.i += len(seq)
                    self.code(is_interp=True)
                    continue
                closing = quote + '#' * hashes
                if self.s[self.i:self.i+len(closing)] == closing:
                    for _ in range(len(closing)):
                        self.blank(' ')
                    self.i += len(closing)
                    return
                # 原始字符串里 \\ 不转义，原样吞
                self.blank(c)
                self.i += 1
                continue

            # 普通字符串：结束引号
            if self.s[self.i:self.i+len(quote)] == quote:
                for _ in range(len(quote)):
                    self.blank(' ')
                self.i += len(quote)
                return

            if c == '\\':
                self.blank(' ')
                self.i += 1
                if self.i < self.n:
                    self.blank(self.s[self.i])
                    self.i += 1
                continue

            self.blank(c)
            self.i += 1


PAIRS = {')': '(', '}': '{', ']': '['}
OPENS = set('({[')


def line_of(src, idx):
    return src.count('\n', 0, idx) + 1


def check_file(path):
    src = open(path, encoding='utf-8', errors='replace').read()
    clean = Lexer(src).run()

    stack = []
    problems = []
    for idx, ch in enumerate(clean):
        if ch in OPENS:
            stack.append((ch, idx))
        elif ch in PAIRS:
            if not stack:
                problems.append(('多余闭合', f"多出一个 '{ch}'", idx))
                continue
            top, topi = stack.pop()
            if top != PAIRS[ch]:
                problems.append((
                    '错配',
                    f"'{ch}' 想闭合第 {line_of(src, topi)} 行的 '{top}'",
                    idx))
    for ch, idx in stack:
        problems.append(('未闭合', f"'{ch}' 一直没闭合", idx))
    return src, problems


def report(path, src, problems, ctx):
    lines = src.splitlines()
    print(f'\n!! {os.path.relpath(path, ROOT)}  发现 {len(problems)} 处：')
    seen = set()
    for kind, what, idx in problems:
        ln = line_of(src, idx)
        if ln in seen:
            continue
        seen.add(ln)
        print(f'   [{kind}] 第 {ln} 行 — {what}')
        for t in range(max(0, ln - 1 - ctx), min(len(lines), ln + ctx)):
            mark = '>>' if t == ln - 1 else '  '
            print(f'   {mark} {t+1:5} | {lines[t]}')


def main():
    argv = sys.argv[1:]
    ctx = 2
    if '--ctx' in argv:
        k = argv.index('--ctx')
        ctx = int(argv[k + 1])
        del argv[k:k + 2]

    if argv:
        files = argv
    else:
        files = []
        for dirpath, _, names in os.walk(ROOT):
            for nm in names:
                if nm.endswith('.swift'):
                    files.append(os.path.join(dirpath, nm))

    bad = []
    for p in files:
        src, problems = check_file(p)
        if problems:
            bad.append((p, src, problems))

    for p, src, problems in bad:
        report(p, src, problems, ctx)

    print(f'\n扫描 {len(files)} 个 Swift 文件，{len(bad)} 个有问题')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
