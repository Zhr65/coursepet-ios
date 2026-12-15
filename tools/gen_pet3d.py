#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
用腾讯云 TokenHub「混元生3D」把宠物立绘转成 3D 模型。

为什么走这个接口而不是 Tripo：
  Tripo 免费版能出模型但导出要钱；腾讯云这条路 result_format 直接支持 usdz，
  国内直连不用梯子，新号还有 100 免费积分。

两个档位（差得很远，别选错）：
  pro      hy-3d-3.1 / hy-3d-3.0   面数可配 3000~150 万，能开 PBR，对标付费档
  express  hy-3d-express           快出轻量，面数不可控，会有明显低模多边形感

积分：专业版 20 积分/次，极速版 15 积分/次。新号免费 100 积分（专业版够 5 次）。
      生成失败不扣积分。

接口文档：https://cloud.tencent.com/document/product/1823/137181（专业版）
          https://cloud.tencent.com/document/product/1823/137175（极速版）
    提交  POST https://tokenhub.tencentmaas.com/v1/api/3d/submit
    查询  POST https://tokenhub.tencentmaas.com/v1/api/3d/query
    —— 只要 Bearer API Key，不用做 TC3 签名。

用法：
  1) 去 https://console.cloud.tencent.com/tokenhub/apikey 建一个 API Key
  2) 把 key 存到环境变量 TOKENHUB_API_KEY，或写到 tools/.tokenhub_key
  3) python tools/gen_pet3d.py --char char14

产物默认落在 ios/AppPetAssets/char14/char14.usdz，
AppPetAssets 是 folder reference，会自动进 App Bundle，不用改 project.yml。
"""
from __future__ import annotations

import argparse
import base64
import json
import os
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

from PIL import Image

SUBMIT_URL = "https://tokenhub.tencentmaas.com/v1/api/3d/submit"
QUERY_URL = "https://tokenhub.tencentmaas.com/v1/api/3d/query"

# 接口对输入图的硬性要求（超了服务端直接报错，所以在本地先卡住）
MIN_SIDE = 128
MAX_SIDE = 5000
MAX_B64_BYTES = 6 * 1024 * 1024

# 面数默认值：图一那种"付费档质感"大约是 10 万顶点，闭合三角网格的面数约为顶点数 2 倍，
# 所以取 20 万面作为对标值。想要更细就往 150 万顶，代价是文件变大、加载变慢。
DEFAULT_FACE_COUNT = 200_000

REPO = Path(__file__).resolve().parent.parent
KEY_FILE = Path(__file__).resolve().parent / ".tokenhub_key"

# 两档模型的差异都集中在这里，改档位不用动别的代码
TIERS = {
    "pro": {
        "versions": ["hy-3d-3.1", "hy-3d-3.0"],
        "formats": ["usdz", "stl", "fbx", "obj", "glb"],
        "supports_face_count": True,
        "supports_generate_type": True,
        "credits": 20,
    },
    "express": {
        "versions": ["hy-3d-express"],
        "formats": ["usdz", "glb", "obj", "stl", "fbx", "mp4"],
        "supports_face_count": False,
        "supports_generate_type": False,
        "credits": 15,
    },
}


def load_api_key() -> str:
    """API Key 三个来源，按优先级：命令行 --key > 环境变量 > tools/.tokenhub_key"""
    key = os.environ.get("TOKENHUB_API_KEY", "").strip()
    if key:
        return key
    if KEY_FILE.exists():
        return KEY_FILE.read_text(encoding="utf-8").strip()
    return ""


def prepare_image(path: Path) -> str:
    """
    读图 → 压白底 → base64。

    为什么要压白底：素材是透明底 PNG，直接喂过去不同服务处理方式不一，
    有的把 alpha 当黑色，模型会带一片黑壳。铺成白底是最稳的做法。
    """
    im = Image.open(path)
    if im.mode in ("RGBA", "LA", "P"):
        im = im.convert("RGBA")
        canvas = Image.new("RGBA", im.size, (255, 255, 255, 255))
        canvas.alpha_composite(im)
        im = canvas
    im = im.convert("RGB")

    w, h = im.size
    if min(w, h) < MIN_SIDE or max(w, h) > MAX_SIDE:
        print(f"  图片尺寸 {w}x{h} 不满足单边 {MIN_SIDE}~{MAX_SIDE}，自动等比缩放到边界内")
        im.thumbnail((MAX_SIDE, MAX_SIDE), Image.LANCZOS)
        if min(im.size) < MIN_SIDE:
            scale = MIN_SIDE / min(im.size)
            im = im.resize((round(im.width * scale), round(im.height * scale)), Image.LANCZOS)

    buf = Path(__file__).parent / ".tmp_input.jpg"
    im.save(buf, "JPEG", quality=95)
    raw = buf.read_bytes()
    buf.unlink(missing_ok=True)

    b64 = base64.b64encode(raw).decode("ascii")
    if len(b64) > MAX_B64_BYTES:
        sys.exit(f"输入图 base64 后有 {len(b64)/1024/1024:.1f}MB，超过 6MB 上限，换张小点的图")
    print(f"  输入图 {im.size[0]}x{im.size[1]}，base64 {len(b64)/1024:.0f}KB")
    return b64


def post(url: str, payload: dict, api_key: str) -> dict:
    body = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=body,
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", "replace")
        sys.exit(f"HTTP {e.code} 调用失败：\n{detail}")
    except urllib.error.URLError as e:
        sys.exit(f"网络不通：{e.reason}\n（国内直连 tokenhub.tencentmaas.com 一般没问题，检查下代理）")


def build_payload(model: str, image_b64: str, result_format: str, tier: dict,
                  enable_pbr: bool, face_count: int, generate_type: str) -> dict:
    payload = {
        "model": model,
        # 注意：image_base64 和 prompt 不能同时给，给了会被拒
        "image_base64": image_b64,
        "result_format": result_format,
        "enable_pbr": enable_pbr,
    }
    if tier["supports_face_count"] and generate_type != "LowPoly":
        # LowPoly 模式下 face_count 不生效，给了也白给
        payload["face_count"] = face_count
    if tier["supports_generate_type"]:
        payload["generate_type"] = generate_type
    return payload


def submit(payload: dict, api_key: str) -> str:
    resp = post(SUBMIT_URL, payload, api_key)
    job_id = resp.get("id")
    if not job_id:
        sys.exit(f"没拿到任务 id，服务端返回：\n{json.dumps(resp, ensure_ascii=False, indent=2)}")
    print(f"  任务已提交，id={job_id}，状态={resp.get('status')}")
    return job_id


def poll(model: str, job_id: str, api_key: str, timeout: float) -> list[dict]:
    """轮询到 completed / failed。专业版 3 个并发、极速版 1 个，正常几分钟出结果。"""
    started = time.time()
    last = ""
    while True:
        if time.time() - started > timeout:
            sys.exit(f"等了 {timeout/60:.0f} 分钟还没出结果，任务 id={job_id} 可留着手动查")
        resp = post(QUERY_URL, {"model": model, "id": job_id}, api_key)
        status = resp.get("status", "")
        if status != last:
            print(f"  [{int(time.time()-started):>4}s] {status}")
            last = status
        if status == "completed":
            return resp.get("data") or []
        if status == "failed":
            sys.exit(
                "任务失败：\n"
                + json.dumps(resp, ensure_ascii=False, indent=2)
                + "\n（失败不扣积分，可以直接重跑）"
            )
        time.sleep(8)


def download(files: list[dict], want: str, out_path: Path) -> None:
    """结果里可能给多个格式，挑中想要的那个下载。"""
    print("  服务端返回文件：" + ", ".join(f.get("type", "?") for f in files))
    target = next((f for f in files if f.get("type", "").lower() == want), None)
    if target is None:
        target = files[0] if files else None
    if target is None:
        sys.exit("返回里没有可下载文件")

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with urllib.request.urlopen(target["url"], timeout=300) as resp:
        data = resp.read()
    out_path.write_bytes(data)
    print(f"  已保存 {out_path}（{len(data)/1024:.0f}KB，格式 {target.get('type')}）")


def main() -> None:
    ap = argparse.ArgumentParser(description="宠物立绘 → 3D 模型（腾讯混元生3D）")
    ap.add_argument("--char", default="char14", help="形象 id，决定输出文件名")
    ap.add_argument("--image", default=None, help="输入立绘路径，默认 ios/AppPetAssets/<char>/pet_idle_0.png")
    ap.add_argument("--out", default=None, help="输出路径，默认 ios/AppPetAssets/<char>/<char>.<ext>")
    ap.add_argument("--tier", default="pro", choices=["pro", "express"],
                    help="pro=专业版（默认，质量对标付费档）；express=极速版（快但粗糙）")
    ap.add_argument("--version", default=None, help="专业版模型版本，默认 3.1，可选 3.0")
    ap.add_argument("--format", default="usdz", help="要哪种格式；SceneKit 只认 usdz/usd/usdc，所以默认 usdz")
    ap.add_argument("--face-count", type=int, default=DEFAULT_FACE_COUNT,
                    help=f"面数（仅专业版），范围 3000~1500000，默认 {DEFAULT_FACE_COUNT}")
    ap.add_argument("--generate-type", default="Normal",
                    choices=["Normal", "LowPoly", "Geometry", "Sketch"],
                    help="Normal=带纹理几何体（默认）；Geometry=不带纹理白模；LowPoly=智能减面")
    ap.add_argument("--no-pbr", action="store_true", help="关掉 PBR 材质生成（默认开，出图更好看）")
    ap.add_argument("--key", default=None, help="API Key；不给就依次找环境变量和 tools/.tokenhub_key")
    ap.add_argument("--timeout", type=float, default=900, help="轮询超时秒数，默认 15 分钟")
    args = ap.parse_args()

    tier = TIERS[args.tier]
    model = args.version or tier["versions"][0]
    if model not in tier["versions"]:
        sys.exit(f"{args.tier} 档没有 {model} 这个模型，可选：{', '.join(tier['versions'])}")
    if args.format not in tier["formats"]:
        sys.exit(f"{args.tier} 档不支持 {args.format} 格式，可选：{', '.join(tier['formats'])}")
    if not tier["supports_face_count"] and args.face_count != DEFAULT_FACE_COUNT:
        print(f"  提示：{args.tier} 档不支持指定面数，--face-count 会被忽略")

    api_key = args.key or load_api_key()
    if not api_key:
        sys.exit(
            "没有 API Key。\n"
            "  1) 打开 https://console.cloud.tencent.com/tokenhub/apikey 点「创建 API Key」\n"
            "  2) 复制下来，存进环境变量 TOKENHUB_API_KEY，或写进文件 tools/.tokenhub_key\n"
            "  3) 重新跑这个脚本"
        )

    image_path = Path(args.image) if args.image else REPO / "ios" / "AppPetAssets" / args.char / "pet_idle_0.png"
    if not image_path.exists():
        sys.exit(f"找不到输入图：{image_path}")

    out_path = Path(args.out) if args.out else REPO / "ios" / "AppPetAssets" / args.char / f"{args.char}.{args.format}"

    print(f"[1/4] 准备输入图 {image_path.name}")
    image_b64 = prepare_image(image_path)

    payload = build_payload(model, image_b64, args.format, tier,
                            enable_pbr=not args.no_pbr,
                            face_count=args.face_count,
                            generate_type=args.generate_type)
    cost = tier["credits"]
    print(f"[2/4] 提交任务（model={model}, format={args.format}, "
          f"face_count={payload.get('face_count', '不可指定')}, pbr={not args.no_pbr}）")
    print(f"      本次预计消耗 {cost} 积分")
    job_id = submit(payload, api_key)

    print("[3/4] 等待生成")
    files = poll(model, job_id, api_key, args.timeout)

    print("[4/4] 下载模型")
    download(files, args.format, out_path)

    print(
        f"\n完成 → {out_path}\n"
        f"下一步二选一：\n"
        f"  · 重新构建 App：模型已在 AppPetAssets 里，会随包进 Bundle\n"
        f"  · 免构建试玩：把文件改名成 {args.char}.{args.format}，用「文件」App 丢进\n"
        f"    「我的 iPhone → CoursePet → Pet3D」，重开 App 即可生效"
    )


if __name__ == "__main__":
    main()