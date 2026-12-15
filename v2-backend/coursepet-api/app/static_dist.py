"""在 CoursePet API 上挂载 IPA 静态目录（供全能签/SideStore 软件源下载）。

作用：GitHub 在国内下载极慢，改由自己的 VPS 直供，113MB 的 IPA 几秒下完。
用法：在 main.py 里 `from .static_dist import mount_static; mount_static(app)`。
"""
import datetime
import json
import os
from pathlib import Path

from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles

# 服务器上的静态目录（与 app 包同级）
STATIC_DIR = Path(__file__).resolve().parent.parent / "static"

# 当前发布版本号；每次发新包由 publish.py 更新
VERSION_FILE = STATIC_DIR / "version.txt"


def _current_version() -> str:
    try:
        v = VERSION_FILE.read_text(encoding="utf-8").strip()
        return v or "1.0.0"
    except OSError:
        return "1.0.0"


def _ipa_size() -> int:
    p = STATIC_DIR / "CoursePet.ipa"
    try:
        return p.stat().st_size
    except OSError:
        return 0


def _ipa_date() -> str:
    """用 IPA 文件的真实修改时间作为版本日期。

    之前这里写死 '2026-12-13T15:30:00Z'，结果新版本发布后日期反而倒退，
    某些客户端（全能签）用 date 判断新版本，发现日期倒退就直接报下载失败。
    """
    p = STATIC_DIR / "CoursePet.ipa"
    try:
        mtime = p.stat().st_mtime
        return datetime.datetime.fromtimestamp(
            mtime, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    except OSError:
        return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def mount_static(app) -> None:
    """挂载 /dist 静态目录，并提供 /dist/apps.json 软件源。"""
    if not STATIC_DIR.is_dir():
        return

    # 软件源：AltStore/SideStore/全能签 通用格式
    @app.get("/dist/apps.json")
    def dist_apps_json():
        version = _current_version()
        # 用 HTTPS 域名：iOS 侧载工具（全能签/SideKite）会拒绝
        # http://IP:非标端口 的下载（ATS 限制），必须用标准 443 + 有效证书。
        # 旧的 http://47.109.90.1:8000 在 Safari 能下，但侧载工具一律报
        # "服务器返回错误响应"，换成域名 + HTTPS 后消失。
        base = "https://dl.zhrlife.online/dist"
        return JSONResponse({
            "name": "CoursePet",
            "identifier": "com.coursepet.app.source",
            "sourceURL": f"{base}/apps.json",
            "iconURL": f"{base}/icon.png",
            "website": "https://github.com/Zhr65/coursepet-ios",
            "tintColor": "6366F1",
            "apps": [{
                "name": "CoursePet",
                "bundleIdentifier": "com.coursepet.app",
                "appID": "com.coursepet.app",
                "developerName": "Zhr65",
                "subtitle": "课表宠物管家",
                "localizedDescription": "课表、作业、快递、记账与 AI 宠物管家。",
                "iconURL": f"{base}/icon.png",
                "tintColor": "6366F1",
                "category": "utilities",
                "versions": [{
                    "version": version,
                    "date": _ipa_date(),
                    "localizedDescription": f"自建服务器分发 {version}",
                    "downloadURL": f"{base}/CoursePet.ipa",
                    "size": _ipa_size(),
                    "minOSVersion": "16.1",
                }],
            }],
        })

    @app.get("/dist/CoursePet.ipa")
    def dist_ipa():
        p = STATIC_DIR / "CoursePet.ipa"
        if not p.is_file():
            return JSONResponse({"error": "ipa not found"}, status_code=404)
        # 支持断点续传：大文件下载中断后能续
        return FileResponse(
            p, media_type="application/octet-stream", filename="CoursePet.ipa",
            headers={"Accept-Ranges": "bytes",
                     "Cache-Control": "no-cache"},
        )

    app.mount("/dist", StaticFiles(directory=str(STATIC_DIR)), name="dist")
