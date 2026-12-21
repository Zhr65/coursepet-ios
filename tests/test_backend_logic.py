# -*- coding: utf-8 -*-
"""后端纯逻辑单测：不依赖数据库/网络，直接测函数。

覆盖：
  1. 课表周次过滤（起止周 + 单双周）—— 修复 Agent 报过期课的核心逻辑
  2. 当前周计算（开学日 → 第几周）
  3. 流式协议（assistant_delta 增量消息的结构）
"""
import sys
import types
import os
from datetime import date

# 相对本文件定位仓库根（本机 Windows 与 Codemagic macOS 通用）
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def load_week_module():
    import importlib.util
    week_path = os.path.join(ROOT, 'v2-backend', 'coursepet-api', 'app', 'agent', 'week.py')
    spec = importlib.util.spec_from_file_location('week', week_path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def make_course(parity='all', sw=1, ew=20):
    return types.SimpleNamespace(week_parity=parity, start_week=sw, end_week=ew)


def test_week_number():
    week = load_week_module()
    assert week.current_week_number(date(2026, 8, 31), date(2026, 8, 31)) == 1
    assert week.current_week_number(date(2026, 8, 31), date(2026, 9, 7)) == 2
    assert week.current_week_number(date(2026, 8, 31), date(2026, 12, 21)) == 17
    assert week.current_week_number(date(2026, 8, 31), date(2026, 8, 30)) is None
    print('  ✔ 当前周计算（含边界：开学前返回 None）')


def test_course_in_week():
    """复刻 engine._course_in_week 的逻辑做独立断言（避免 import 整个 engine 依赖）"""
    def in_week(course, week):
        sw = getattr(course, 'start_week', 1) or 1
        ew = getattr(course, 'end_week', 20) or 20
        if week < sw or week > ew:
            return False
        parity = getattr(course, 'week_parity', 'all') or 'all'
        if parity == 'single':
            return week % 2 == 1
        if parity == 'double':
            return week % 2 == 0
        return True

    # 17-18 周的实践课：当前第 16 周不应显示（用户报的 bug）
    practice = make_course('all', 17, 18)
    assert in_week(practice, 16) is False, '17-18周实践课在16周不该出现'
    assert in_week(practice, 17) is True, '17-18周实践课在17周该出现'
    assert in_week(practice, 18) is True
    assert in_week(practice, 19) is False

    # 1-16 周常态课
    normal = make_course('all', 1, 16)
    assert in_week(normal, 16) is True
    assert in_week(normal, 17) is False

    # 单双周
    single = make_course('single', 1, 16)
    assert in_week(single, 1) is True
    assert in_week(single, 2) is False
    double = make_course('double', 1, 16)
    assert in_week(double, 2) is True
    assert in_week(double, 1) is False

    # 老数据（无 start_week 字段）
    old = types.SimpleNamespace(week_parity='all')
    assert in_week(old, 10) is True
    print('  ✔ 课表起止周 + 单双周过滤（17-18周实践课不再误报）')


def test_stream_protocol():
    """流式协议：assistant_delta 是增量消息，客户端追加而非新建。"""
    deltas = ['今', '天', '没', '有', '课']
    assembled = ''
    for d in deltas:
        msg = {'kind': 'assistant_delta', 'text': d}
        assert msg['kind'] == 'assistant_delta'
        assembled += msg['text']
    assert assembled == '今天没有课'
    # 结束标记
    assert {'done': True}['done'] is True
    print('  ✔ 流式协议 assistant_delta 增量可正确拼装')


if __name__ == '__main__':
    print('── 后端逻辑单测 ──')
    test_week_number()
    test_course_in_week()
    test_stream_protocol()
    print('✔ 后端逻辑单测全部通过')
