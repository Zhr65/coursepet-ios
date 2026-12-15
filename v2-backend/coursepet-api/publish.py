#!/usr/bin/env python3
"""发布脚本：把构建好的 IPA 推到服务器静态目录，并更新 apps.json 版本号。

在 Codemagic 里跑（构建后）：
    python3 publish.py build/CoursePet-unsigned.ipa 1.0.20260114093000
或在服务器上手动跑：
    python3 publish.py /root/coursepet-api/static/CoursePet.ipa 1.0.xxx
"""
import shutil
import subprocess
import sys
from pathlib import Path

STATIC_DIR = Path("/root/coursepet-api/static")
IPA_NAME = "CoursePet.ipa"


def main() -> int:
    if len(sys.argv) < 3:
        print("usage: publish.py <ipa_path> <version>")
        return 1
    src = Path(sys.argv[1])
    version = sys.argv[2].strip()

    if not src.is_file():
        print(f"ERROR: 找不到 IPA: {src}")
        return 1

    STATIC_DIR.mkdir(parents=True, exist_ok=True)
    dst = STATIC_DIR / IPA_NAME

    # 先写临时文件再原子替换，避免下载时读到半个文件
    tmp = STATIC_DIR / (IPA_NAME + ".tmp")
    print(f"复制 {src} -> {tmp} ({src.stat().st_size / 1048576:.1f} MB)")
    shutil.copyfile(src, tmp)
    tmp.replace(dst)

    (STATIC_DIR / "version.txt").write_text(version, encoding="utf-8")
    print(f"版本号已更新: {version}")

    # 图标（可选，没有就跳过）
    icon = Path("/root/coursepet-api/ios/AltIcons/PetIcon9.png")
    if icon.is_file():
        shutil.copyfile(icon, STATIC_DIR / "icon.png")
        print("图标已更新")

    # 重启 API 使 /dist 路由生效
    subprocess.run(["systemctl", "restart", "coursepet-api"], check=False)
    print("已重启 coursepet-api")

    import time
    time.sleep(4)
    r = subprocess.run(
        ["curl", "-s", "-o", "/dev/null", "-w", "%{http_code}",
         "http://127.0.0.1:8000/dist/apps.json"],
        capture_output=True, text=True,
    )
    print(f"自检 /dist/apps.json -> {r.stdout}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
