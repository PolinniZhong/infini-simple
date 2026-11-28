#!/usr/bin/env bash
# 从 Assets/icon-src/AppIcon.svg 重新生成 AppIcon.icns（macOS 圆角栅格：824 内容 + 100 边距）
# 依赖：Google Chrome（headless 渲染 SVG）+ sips + iconutil
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Assets/icon-src/AppIcon.svg"
OUT="$ROOT/Assets/AppIcon.icns"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
WORK="$(mktemp -d)"

[ -f "$SRC" ] || { echo "缺少 $SRC"; exit 1; }
[ -x "$CHROME" ] || { echo "需要 Google Chrome 渲染 SVG"; exit 1; }

"$CHROME" --headless --disable-gpu --force-device-scale-factor=1 \
  --window-size=1024,1024 --default-background-color=00000000 \
  --screenshot="$WORK/raw.png" "file://$SRC" >/dev/null 2>&1

# 用超椭圆遮罩成 macOS 图标形状
python3 - "$WORK/raw.png" "$WORK/masked.png" <<'PY'
import sys
from PIL import Image, ImageDraw
import math
raw, out = sys.argv[1], sys.argv[2]
canvas, content, n = 1024, 824, 5.0
img = Image.open(raw).convert("RGBA").resize((content, content), Image.LANCZOS)
mask = Image.new("L", (canvas, canvas), 0)
d = ImageDraw.Draw(mask)
pts = []
for i in range(721):
    t = i / 720 * 2 * math.pi
    x = canvas/2 + content/2 * math.copysign(abs(math.cos(t)) ** (2/n), math.cos(t))
    y = canvas/2 + content/2 * math.copysign(abs(math.sin(t)) ** (2/n), math.sin(t))
    pts.append((x, y))
d.polygon(pts, fill=255)
base = Image.new("RGBA", (canvas, canvas), (0, 0, 0, 0))
base.paste(img, ((canvas-content)//2, (canvas-content)//2), img)
base.putalpha(mask)
base.save(out)
PY

ICONSET="$WORK/AppIcon.iconset"; mkdir -p "$ICONSET"
for s in 16 32 64 128 256 512 1024; do sips -z $s $s "$WORK/masked.png" --out "$WORK/s$s.png" >/dev/null; done
cp "$WORK/s16.png" "$ICONSET/icon_16x16.png";     cp "$WORK/s32.png" "$ICONSET/icon_16x16@2x.png"
cp "$WORK/s32.png" "$ICONSET/icon_32x32.png";     cp "$WORK/s64.png" "$ICONSET/icon_32x32@2x.png"
cp "$WORK/s128.png" "$ICONSET/icon_128x128.png";  cp "$WORK/s256.png" "$ICONSET/icon_128x128@2x.png"
cp "$WORK/s256.png" "$ICONSET/icon_256x256.png";  cp "$WORK/s512.png" "$ICONSET/icon_256x256@2x.png"
cp "$WORK/s512.png" "$ICONSET/icon_512x512.png";  cp "$WORK/s1024.png" "$ICONSET/icon_512x512@2x.png"

iconutil -c icns "$ICONSET" -o "$OUT"
cp "$WORK/masked.png" "$ROOT/Assets/icon_1024.png"
rm -rf "$WORK"
echo "✅ $OUT"
