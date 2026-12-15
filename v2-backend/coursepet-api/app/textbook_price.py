# MARK: - 教材比价（AI 联网搜价 + 购物平台跳转）
#
# 需求：点某门教材（如"软件项目管理"）→ 看到各大购物平台的价格 →
# 点某一项直接跳到对应平台并搜索这本书。
#
# 实现：复用已有的 Tavily web_search（服务端能出网），按平台域名过滤结果，
# 提取价格（¥12.34 / 12.34元 等），返回结构化列表给端侧渲染。
# 端侧点击某一项时用 show_card 的 jump 逻辑跳到平台 App（淘宝/京东/拼多多）。
import re
from urllib.parse import quote_plus

import httpx

from .config import settings

# 已知平台的搜索域名 → (展示名, App scheme, 网页搜索 URL 模板)
PLATFORMS = [
    {"key": "taobao", "name": "淘宝", "domains": ["taobao.com", "tmall.com", "tb.cn"],
     "scheme": "taobao://", "web": "https://s.taobao.com/search?q={q}"},
    {"key": "jd", "name": "京东", "domains": ["jd.com", "3.cn"],
     "scheme": "openapp.jdmobile://", "web": "https://search.jd.com/Search?keyword={q}"},
    {"key": "pdd", "name": "拼多多", "domains": ["pinduoduo.com", "yangkeduo.com"],
     "scheme": "pinduoduo://", "web": "https://mobile.yangkeduo.com/search_result.html?search_key={q}"},
    {"key": "dangdang", "name": "当当", "domains": ["dangdang.com"],
     "scheme": "dangdang://", "web": "https://search.dangdang.com/?key={q}"},
    {"key": "amazon", "name": "亚马逊", "domains": ["amazon.cn", "amazon.com"],
     "scheme": "amazon://", "web": "https://www.amazon.cn/s?k={q}"},
]

_PRICE_RE = re.compile(r"(?:¥|￥|RMB|人民币)\s*(\d+(?:\.\d{1,2})?)|(\d+(?:\.\d{1,2})?)\s*元")


def _extract_price(text: str):
    m = _PRICE_RE.search(text or "")
    if not m:
        return None
    val = m.group(1) or m.group(2)
    try:
        return float(val)
    except (TypeError, ValueError):
        return None


async def compare_book_prices(query: str) -> dict:
    """搜某本书在各平台的价格。返回 {platforms: [...], cheapest: {...}}。"""
    query = (query or "").strip()
    if not query:
        return {"platforms": [], "cheapest": None, "note": "没有给出书名"}

    if not settings.tavily_api_key:
        return {"platforms": [], "cheapest": None,
                "note": "搜索服务未配置（服务器 .env 需要 TAVILY_API_KEY）"}

    try:
        async with httpx.AsyncClient(timeout=20) as client:
            resp = await client.post(
                "https://api.tavily.com/search",
                headers={"Authorization": f"Bearer {settings.tavily_api_key}"},
                json={"query": f"{query} 价格 京东 淘宝 拼多多 当当 价格",
                      "max_results": 12, "include_answer": "basic"},
            )
            resp.raise_for_status()
            data = resp.json()
    except Exception as e:  # noqa: BLE001 —— 失败给可读原因，端侧展示
        return {"platforms": [], "cheapest": None, "note": f"搜索服务暂时不可用：{e}"}

    buckets: dict[str, list] = {p["key"]: [] for p in PLATFORMS}
    for r in data.get("results", []):
        url = r.get("url") or ""
        title = r.get("title") or ""
        content = str(r.get("content") or "")[:300]
        price = _extract_price(f"{title} {content}")
        for p in PLATFORMS:
            if any(d in url for d in p["domains"]):
                buckets[p["key"]].append({
                    "title": title,
                    "url": url,
                    "price": price,
                    "snippet": content[:120],
                })
                break

    platforms = []
    for p in PLATFORMS:
        items = buckets[p["key"]]
        if not items:
            continue
        prices = [i["price"] for i in items if i["price"] is not None]
        platforms.append({
            "key": p["key"],
            "name": p["name"],
            "scheme": p["scheme"],
            "web": p["web"].replace("{q}", quote_plus(query)),
            "items": items[:5],
            "minPrice": min(prices) if prices else None,
        })

    cheapest = None
    priced = [pf for pf in platforms if pf["minPrice"] is not None]
    if priced:
        best = min(priced, key=lambda x: x["minPrice"])
        cheapest = {"platform": best["name"], "price": best["minPrice"], "key": best["key"]}

    return {
        "platforms": platforms,
        "cheapest": cheapest,
        "answer": data.get("answer") or "",
        "note": "" if platforms else "没搜到该书的商品链接，换个书名关键词再试",
    }
