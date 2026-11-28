#!/bin/bash
# Infini 性能压测：生成图库 → 编译压测程序 → 运行并输出指标
# 用法: ./run_benchmark.sh [图片数量，默认 2000]
set -e
cd "$(dirname "$0")/.."

COUNT=${1:-2000}
SRC=/tmp/canvas_bench_src.png
DIR=/tmp/canvas_bench

# 1. 生成母图（640x480 纯色 PNG）
mkdir -p "$DIR"
if [ ! -f "$SRC" ]; then
  cat > /tmp/gen_src.swift <<'EOF'
import AppKit
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 480,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                           isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = ctx
NSColor.systemBlue.setFill()
NSRect(x: 0, y: 0, width: 640, height: 480).fill()
NSGraphicsContext.restoreGraphicsState()
let data = rep.representation(using: .png, properties: [:])!
try! data.write(to: URL(fileURLWithPath: "/tmp/canvas_bench_src.png"))
EOF
  swiftc -o /tmp/gen_src /tmp/gen_src.swift -framework AppKit
  /tmp/gen_src
fi

# 2. 生成测试图库（复制 $COUNT 张，创建时间自然递增）
EXISTING=$(ls "$DIR"/*.png 2>/dev/null | wc -l | tr -d ' ')
if [ "$EXISTING" -lt "$COUNT" ]; then
  echo "生成 $COUNT 张测试图片到 $DIR ..."
  for i in $(seq 1 "$COUNT"); do
    cp "$SRC" "$DIR/img_$i.png"
  done
fi
echo "图库就绪: $(ls "$DIR"/*.png | wc -l | tr -d ' ') 张"

# 3. 清空缩略图缓存（保证「冷生成」数据真实）
rm -rf "$HOME/Library/Caches/Infini"

# 4. 编译压测程序
swiftc -o /tmp/benchmark Scripts/benchmark.swift \
  Sources/Infini/Models/MediaItem.swift \
  Sources/Infini/Services/FolderScanner.swift \
  Sources/Infini/Services/ThumbnailCache.swift \
  Sources/Infini/Services/ThumbnailEngine.swift \
  Sources/Infini/Services/MarkdownThumbnailRenderer.swift \
  Sources/Infini/Services/DiskThumbnailCache.swift \
  -framework AppKit -framework ImageIO -framework CryptoKit

# 5. 运行
echo "========= 压测开始 ========="
/tmp/benchmark
echo "========= 压测结束 ========="
