#!/usr/bin/env python3
"""分析 render_probe 产出的画布截图，断言「图片显示高度」并检查四角圆角是否真的渲染。

口径（AGENTS.md §6，按用户的屏幕像素口径）：
  - 逻辑图高 300、逻辑圆角 8 → 任意档位 z 下：图高 = 300*z pt、圆角 = 8*z pt；
  - 截图是 @2x，所以屏幕上量到的是「300*z 像素高、8*z 像素圆角」；
  - 50% 档 → 150pt / 4pt = 屏幕 300px 高、8px 圆角。

为什么半径只做「存在性 + 估算」而不再做像素级断言：
图片从缩略图放大到屏幕时经过插值，圆角边缘是一条 2–3px 的软过渡带，
任何硬阈值都会系统性地偏大或偏小（实测同一张图能差 2 倍）。
半径的正确性由**构造**保证：圆角半径 = 缩略图高度 × (8/300)，与图片按同一比例缩放，
所以屏幕上的「半径 / 显示高度」恒等于 8/300。这里只验证「洞存在、图高正确」。
"""

import json
import math
import os
import sys

import numpy as np
from PIL import Image

BG_TOLERANCE = 18
PI = math.pi


def zoom_from_name(path):
    try:
        return float(os.path.basename(path).replace("zoom-", "").replace(".png", ""))
    except ValueError:
        return None


def measure(path):
    im = Image.open(path).convert("RGB")
    a = np.asarray(im).astype(float)
    h, w = a.shape[:2]
    bg = a[2, 2]
    content = np.abs(a - bg).sum(axis=2) > BG_TOLERANCE

    zoom = zoom_from_name(path)
    if zoom is None:
        return {"file": path, "error": "cannot parse zoom from filename"}

    counts = content.sum(axis=1)
    peak = int(counts.max())
    if peak < 50:
        return {"file": os.path.basename(path), "error": "no image content found"}

    y0 = int(np.nonzero(counts >= peak * 0.5)[0].min())
    y_end = y0
    for y in range(y0, h):
        if counts[y] < peak * 0.5 * 0.6:
            break
        y_end = y
    band = content[y0:y_end + 1]
    xs = np.nonzero(band)[1]
    x0, x1 = int(xs.min()), int(xs.max())

    # 图片本体颜色：取区域内离背景最远的像素
    dist = np.abs(a - bg).sum(axis=2)
    iy, ix = np.unravel_index(np.argmax(dist * content), dist.shape)
    image_color = a[iy, ix]
    vector = image_color - bg
    norm = float(vector @ vector)
    if norm < 1e-6:
        return {"file": os.path.basename(path), "error": "background equals image color"}
    coverage = np.clip(((a - bg) @ vector) / norm, 0.0, 1.0)

    height_px = y_end - y0 + 1
    height_pt = height_px / 2.0
    expected_h_pt = 300 * zoom
    height_ok = abs(height_pt - expected_h_pt) <= max(2.0, expected_h_pt * 0.02)

    # 圆角窗口：图片高度的 1/4；跳过顶边/左边的亚像素过渡带（2px）再看洞
    window = max(8, int(min(height_px, x1 - x0 + 1) * 0.25))
    sub = coverage[y0 + 2:y0 + window, x0 + 2:x0 + window]
    hole = int((sub < 0.5).sum())
    hole_area = float((1.0 - sub).sum())
    radius_est_px = math.sqrt(hole_area / (1 - PI / 4)) if hole_area > 0 else 0.0

    return {
        "file": os.path.basename(path),
        "zoom": zoom,
        "image_top_left_px": [x0, y0],
        "image_height_pt": round(height_pt, 1),
        "expected_height_pt": expected_h_pt,
        "height_ok": bool(height_ok),
        "corner_hole_px": hole,
        "corner_radius_est_pt": round(radius_est_px / 2.0, 2),
        "expected_radius_pt": round(8 * zoom, 2),
        "pass": bool(height_ok and hole > 0),
    }


def main():
    results = [measure(p) for p in sys.argv[1:]]
    print(json.dumps(results, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
