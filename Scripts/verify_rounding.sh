#!/bin/bash
# 圆角渲染验证：用真实 GroupedCanvasView / NSScrollView 离屏出图（50%/100%/200%），
# 再由 Python 量出每档的圆角像素半径，换算成 pt 与期望值（8 × 档位）比对。
#
# 用法：bash Scripts/verify_rounding.sh [图片文件夹] [输出文件夹]
# 默认用 /tmp/canvas_round（单张 1200x800 红底图），产物在 dist/verify/ 下。
set -e
cd "$(dirname "$0")/.."
ROOT=$(pwd)
IMAGES=${1:-/tmp/canvas_round}
OUT=${2:-$ROOT/dist/verify}
ZOOMS=${3:-0.5,1.0,2.0}

if [ ! -d "$IMAGES" ]; then
  echo "找不到图片文件夹：$IMAGES" >&2
  exit 1
fi

mkdir -p "$OUT"
# 沙箱环境里 clang 默认的模块缓存（/var/folders/...）不可写，改到工程内
MODCACHE="${TMPDIR:-/tmp}/infini-probe-modulecache"
mkdir -p "$MODCACHE"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/canvas-probe.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

# 顶层可执行代码必须放在 main.swift；探针源码保持在 Scripts/ 里可读可改
cp "$ROOT/Scripts/render_probe.swift" "$TMP/main.swift"

echo "==> 编译探针（全部真实源码 + 探针入口）"
# 直接编译 Sources/Infini 下所有 .swift（排除 @main 入口），避免手写文件清单在重构后滞后
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$ROOT/Sources/Infini" -name '*.swift' ! -name 'InfiniApp.swift' | sort)
swiftc -O -module-cache-path "$MODCACHE" -o "$TMP/render_probe" \
  "${SOURCES[@]}" \
  "$TMP/main.swift"

echo "==> 离屏渲染 $ZOOMS"
"$TMP/render_probe" "$IMAGES" "$OUT" "$ZOOMS"

echo "==> 像素测量"
# 圆角量测按「单张纯色图」标定：多图时左上角量到的可能是拼贴边界，只用于看排布
COUNT=$(find "$IMAGES" -maxdepth 1 -type f \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.heic' -o -iname '*.webp' -o -iname '*.tif' -o -iname '*.tiff' \) | wc -l | tr -d ' ')
if [ "$COUNT" = "1" ]; then
  FILES=()
  for z in ${ZOOMS//,/ }; do
    FILES+=("$OUT/$(printf 'zoom-%.2f.png' "$z")")
  done
  python3 "$ROOT/Scripts/analyze_rounding.py" "${FILES[@]}" \
    | tee "$OUT/measurement.json"
else
  echo "（该目录有 $COUNT 张图：跳过圆角数值断言，截图仅用于看排布；量测请用单张纯色图目录）"
fi

echo
echo "期望（屏幕像素）：25%→6、50%→12、100%→24、150%→32、200%→32；图高 300×档位 pt"
echo "截图与 measurement.json 在：$OUT"
