# MARK: - 教材比价（AI 联网搜价 + 购物平台跳转）
#
# 需求：点某门教材（如"软件项目管理"）→ 看到各大购物平台的价格 →
# 点某一项直接跳到对应平台并搜索这本书。
#
# 数据源是两条通道，自动降级：
#   ① Tavily 搜索 API（settings.tavily_api_key 配了才有）—— 准确，直接给商品链接
#   ② 服务器的 LLM（settings.llm_base_url + llm_api_key + llm_model）——
#      让模型联网搜并按 JSON 格式返回。LLM 不通时返回可读原因，端侧显示"未配置搜索服务"。
#
# 为什么不做「直接抓平台搜索页」：实测京东/淘宝/拼多多/当当的搜索页价格是 JS 渲染的，
# HTML 里没有价格；它们的搜索 API 也都有风控（京东 api.m.jd.com 直接返回 30）。
# 靠爬是拿不到的，只能靠搜索服务或模型。
import json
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


def _platform_by_domain(url: str):
    for p in PLATFORMS:
        if any(d in url for d in p["domains"]):
            return p
    return None


def _build_platforms(items: list[dict]) -> list[dict]:
    """把扁平的商品条目按平台归类。"""
    buckets: dict[str, list] = {p["key"]: [] for p in PLATFORMS}
    for it in items:
        url = str(it.get("url") or "")
        title = str(it.get("title") or "")
        platform_name = str(it.get("platform") or "")
        price = it.get("price")
        try:
            price = float(price) if price is not None else None
        except (TypeError, ValueError):
            price = _extract_price(f"{title} {url}")

        p = None
        # 先按 URL 域名判定（最可靠），再按模型给的平台名兜底
        p = _platform_by_domain(url)
        if p is None and platform_name:
            for cand in PLATFORMS:
                if cand["name"] in platform_name or platform_name in cand["name"]:
                    p = cand
                    break
        if p is None:
            continue
        buckets[p["key"]].append({"title": title, "url": url, "price": price})

    platforms = []
    for p in PLATFORMS:
        its = buckets[p["key"]]
        if not its:
            continue
        prices = [i["price"] for i in its if i["price"] is not None]
        platforms.append({
            "key": p["key"],
            "name": p["name"],
            "scheme": p["scheme"],
            "web": p["web"],          # {q} 由调用方用原始书名替换
            "items": its[:6],
            "minPrice": min(prices) if prices else None,
        })
    return platforms


async def _search_tavily(query: str) -> dict:
    """通道①：Tavily 搜索。"""
    async with httpx.AsyncClient(timeout=20) as client:
        resp = await client.post(
            "https://api.tavily.com/search",
            headers={"Authorization": f"Bearer {settings.tavily_api_key}"},
            json={"query": f"{query} 价格 京东 淘宝 拼多多 当当 价格",
                  "max_results": 12, "include_answer": "basic"},
        )
        resp.raise_for_status()
        return resp.json()


async def _search_llm(query: str) -> dict:
    """通道②：让服务器配的 LLM 联网搜价格。"""
    if not settings.llm_api_key or not settings.llm_base_url:
        raise RuntimeError("LLM 未配置")
    system = (
        "你是教材比价助手。联网搜索这本教材在京东、淘宝、拼多多、当当等平台的实际售价。\n"
        "只输出 JSON，不要任何解释文字：\n"
        '{"items":[{"platform":"京东","title":"书名","price":29.9,"url":"https://商品链接"}]}\n'
        "找不到就输出 {\"items\":[]}。price 是数字（去掉 ¥ 符号），url 要真实商品页地址。"
    )
    payload = {
        "model": settings.llm_model,
        "messages": [{"role": "system", "content": system},
                     {"role": "user", "content": f"「{query}」这本教材，各平台售价分别是多少？"}],
        "max_tokens": 1500,
        "temperature": 0,
    }
    async with httpx.AsyncClient(timeout=60) as client:
        resp = await client.post(
            settings.llm_base_url.rstrip("/") + "/chat/completions",
            headers={"Authorization": f"Bearer {settings.llm_api_key}",
                     "Content-Type": "application/json"},
            json=payload,
        )
        resp.raise_for_status()
        data = resp.json()
    content = data["choices"][0]["message"]["content"]
    # 模型可能包 ```json 代码块
    m = re.search(r"\{.*\}", content, re.S)
    if not m:
        raise RuntimeError("模型没返回 JSON")
    return json.loads(m.group(0))


async def compare_book_prices(query: str) -> dict:
    """搜某本书在各平台的价格。返回 {platforms: [...], cheapest: {...}}。"""
    query = (query or "").strip()
    if not query:
        return {"platforms": [], "cheapest": None, "note": "没有给出书名"}

    items: list[dict] = []
    answer = ""
    note = ""
    source = ""

    # ① Tavily
    if settings.tavily_api_key:
        try:
            data = await _search_tavily(query)
            answer = data.get("answer") or ""
            for r in data.get("results", []):
                title = r.get("title") or ""
                content = str(r.get("content") or "")[:300]
                items.append({
                    "platform": "",
                    "title": title,
                    "price": _extract_price(f"{title} {content}"),
                    "url": r.get("url") or "",
                })
            source = "tavily"
        except Exception as e:  # noqa: BLE001 —— 降级到 LLM
            note = f"搜索服务暂时不可用（{e}）"

    # ② LLM 兜底
    if not items:
        try:
            data = await _search_llm(query)
            raw_items = data.get("items") or []
            for it in raw_items:
                if not isinstance(it, dict):
                    continue
                items.append({
                    "platform": str(it.get("platform") or ""),
                    "title": str(it.get("title") or query),
                    "price": it.get("price"),
                    "url": str(it.get("url") or ""),
                })
            source = "llm"
            note = ""
        except Exception as e:  # noqa: BLE001 —— 两条通道都失败
            return {"platforms": [], "cheapest": None,
                    "note": (note + "；" if note else "") +
                            f"联网比价通道不可用（{e}）。管理员需配置 TAVILY_API_KEY 或可用的 LLM。"}

    platforms = _build_platforms(items)
    # web 搜索链接要用原始书名，不是商品标题
    for pf in platforms:
        pf["web"] = pf["web"].replace("{q}", quote_plus(query))

    cheapest = None
    priced = [pf for pf in platforms if pf["minPrice"] is not None]
    if priced:
        best = min(priced, key=lambda x: x["minPrice"])
        cheapest = {"platform": best["name"], "price": best["minPrice"], "key": best["key"]}

    return {
        "platforms": platforms,
        "cheapest": cheapest,
        "answer": answer,
        "source": source,
        "note": note if platforms else (note or "没搜到该书的商品链接，换个书名关键词再试"),
    }
