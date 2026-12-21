# -*- coding: utf-8 -*-
"""前后端契约检查：确保关键字段在 iOS 上报与后端 schema 之间一致。

这些是"改一端忘另一端"导致数据丢失的高频点：
  · 课表起止周 start_week/end_week（Agent 过滤过期课）
  · 校园账号多账号字段
  · 流式消息 assistant_delta
"""
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def read(rel):
    # 反斜杠在 macOS 上不是路径分隔符，统一成正斜杠（本机 Windows / Codemagic macOS 通用）
    rel = rel.replace('\\', '/')
    with open(os.path.join(ROOT, rel.replace('/', os.sep)), encoding='utf-8') as f:
        return f.read()


def check(label, cond):
    if not cond:
        raise AssertionError(label)
    print('  ✔ ' + label)


def main():
    print('── 前后端契约检查 ──')

    ios_client = read(r'ios\CoursePet\Agent\AgentRemoteClient.swift')
    be_schema = read(r'v2-backend\coursepet-api\app\schemas.py')
    be_engine = read(r'v2-backend\coursepet-api\app\agent\engine.py')
    be_tools = read(r'v2-backend\coursepet-api\app\agent\tools.py')
    be_main = read(r'v2-backend\coursepet-api\app\main.py')

    # 课表起止周：iOS 上报 ↔ 后端 schema + 过滤 + 迁移
    check('iOS 上报起止周字段', '"start_week": c.startWeek' in ios_client
          and '"end_week": c.endWeek' in ios_client)
    check('后端 CourseIn 接收起止周', 'start_week: int = 1' in be_schema
          and 'end_week: int = 20' in be_schema)
    check('后端建表迁移加起止周列', 'ALTER TABLE courses ADD COLUMN IF NOT EXISTS start_week' in be_main
          and 'ALTER TABLE courses ADD COLUMN IF NOT EXISTS end_week' in be_main)
    check('Agent 快照按起止周过滤', 'week < sw or week > ew' in be_engine)
    check('Agent 工具按起止周过滤', 'week < sw or week > ew' in be_tools)

    # 流式协议
    check('引擎产出 assistant_delta', 'assistant_delta' in be_engine)
    check('客户端识别 assistant_delta', 'case "assistant_delta"' in ios_client)
    check('客户端增量追加字段', 'isDelta' in read(r'ios\CoursePet\Agent\AgentModels.swift'))

    # 多校园账号
    store = read(r'ios\CoursePet\Agent\CampusStore.swift')
    check('多账号模型', 'struct CampusAccount' in store)
    check('账号切换方法', 'func switchAccount' in store)
    check('账号列表持久化', 'campusAccounts' in store)
    check('账号管理 UI', os.path.exists(os.path.join(ROOT, 'ios', 'CoursePet', 'Views', 'CampusAccountsView.swift')))

    # 空教室手动 cookie 链
    capi = read(r'ios\CoursePet\Agent\CampusAPI.swift')
    check('手动逐跳重定向', 'jwFollowRedirects' in capi)
    check('禁用系统自动 cookie', 'httpCookieStorage = nil' in capi)
    check('分 host cookie jar', 'cookiesByHost' in capi)

    # 校园卡充值走网页版
    recharge = read(r'ios\CoursePet\Views\CampusRechargeView.swift')
    check('校园卡充值走网页版', 'target == .card' in recharge and 'showWebPay = true' in recharge)
    check('网页支付支持校园卡类型', 'case .card' in read(r'ios\CoursePet\Views\ElectricityWebPayView.swift'))

    # 专注统计番茄ToDo风格
    focus = read(r'ios\CoursePet\Views\FocusStatsView.swift')
    check('区间切换', 'FocusStatsRange.allCases' in focus)
    check('趋势图', 'trendBars' in focus)
    check('时段分布', 'timeOfDaySlots' in focus)

    # 软件源路由（曾因覆盖 main.py 丢失，导致 /dist/apps.json 404）
    check('dist 静态分发路由已挂载', 'from .static_dist import mount_static' in be_main
          and 'mount_static(app)' in be_main)

    print('✔ 前后端契约检查全部通过')


if __name__ == '__main__':
    main()
