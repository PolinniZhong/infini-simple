#!/bin/bash
# 深色模式端到端验收（不依赖屏幕录制权限）：
#   1) 深色跑一次：App 自己把真实视图环境的 colorScheme / 压暗值写出来，并抓窗口内容快照。
#   2) 浅色跑一次（INFINI_APPEARANCE=light），同样抓快照。
#   3) 像素对比：同一张图在深色下应比浅色暗约 5%（中位 0.93–0.97），浅色下压暗值必须为 0。
#
# 用法：bash Scripts/verify_dark_window.sh [图片文件夹]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
BIN="$ROOT/.build/debug/Infini"
IMAGES=${1:-"${INFINI_DEMO_IMAGES:-$HOME/Pictures}"}
OUT=${TMPDIR:-/tmp}/infini-dark-verify
mkdir -p "$OUT"

if [ ! -x "$BIN" ]; then
  echo "先编译 debug：swift build --disable-sandbox" >&2
  exit 1
fi
if [ ! -d "$IMAGES" ]; then
  echo "找不到图片文件夹：$IMAGES" >&2
  exit 1
fi

run() { # $1 = 输出前缀, 其余为环境变量
  local prefix=$1; shift
  rm -f "$OUT/$prefix.png" "$OUT/$prefix.txt"
  env "$@" \
    INFINI_OPEN_FOLDER="$IMAGES" \
    INFINI_WINDOW_ON_MAIN=1 \
    INFINI_DUMP_SCHEME="$OUT/$prefix.txt" \
    INFINI_SNAPSHOT="$OUT/$prefix.png" \
    INFINI_SNAPSHOT_DELAY=3.2 \
    INFINI_SNAPSHOT_QUIT=1 \
    "$BIN" > "$OUT/$prefix.log" 2>&1 || true
}

pkill -x Infini 2>/dev/null || true
echo "==> 深色（INFINI_APPEARANCE=dark）"
run dark INFINI_APPEARANCE=dark
echo "==> 浅色（INFINI_APPEARANCE=light）"
run light INFINI_APPEARANCE=light

python3 - "$OUT" <<'PY'
import sys, os, statistics
from PIL import Image

out = sys.argv[1]
fail = []

def read_dump(name):
    path = os.path.join(out, f"{name}.txt")
    if not os.path.exists(path):
        fail.append(f"{name}: 没有写出环境 dump（视图未出现？）")
        return {}
    return dict(line.split("=", 1) for line in open(path).read().splitlines() if "=" in line)

dark = read_dump("dark")
light = read_dump("light")
print("dark :", dark)
print("light:", light)

if dark.get("colorScheme") != "dark": fail.append(f"深色运行 colorScheme={dark.get('colorScheme')}（期望 dark）")
if str(dark.get("veil")) not in ("0.05", "0.050000000000000003"): fail.append(f"深色压暗值={dark.get('veil')}（期望 0.05）")
if light.get("colorScheme") != "light": fail.append(f"浅色运行 colorScheme={light.get('colorScheme')}（期望 light）")
# 红线：自动化运行不得激活 App（会抢用户前台焦点）
for name, dump in (("深色", dark), ("浅色", light)):
    if dump.get("appActive") not in ("false", "0"):
        fail.append(f"{name}运行把 App 激活了（appActive={dump.get('appActive')}）——自动化不允许抢焦点")
if str(light.get("veil")) not in ("0.0", "0"): fail.append(f"浅色压暗值={light.get('veil')}（期望 0）")

try:
    d = Image.open(os.path.join(out, "dark.png")).convert("RGB")
    l = Image.open(os.path.join(out, "light.png")).convert("RGB")
except Exception as exc:
    fail.append(f"读不到快照：{exc}")
    d = l = None

if d and l:
    def lum(p): return 0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2]
    ratios = []
    for y in range(300, d.size[1] - 40, 7):
        for x in range(320, d.size[0] - 20, 7):
            dp, lp = d.getpixel((x, y)), l.getpixel((x, y))
            if lum(lp) > 245 or lum(lp) < 25:            # 排除浅色背景
                continue
            if abs(dp[0] - 28) < 6 and abs(dp[1] - 28) < 6 and abs(dp[2] - 30) < 6:
                continue                                  # 排除深色画布底
            if lum(dp) < 25:
                continue
            ratios.append(lum(dp) / lum(lp))
    if len(ratios) < 200:
        fail.append(f"图像区采样点太少（{len(ratios)}）")
    else:
        ratios.sort()
        med = statistics.median(ratios)
        print(f"图像区采样 {len(ratios)} 点 · 深/浅亮度比 中位 {med:.4f}（p25 {ratios[len(ratios)//4]:.4f}）")
        if not (0.93 <= med <= 0.97):
            fail.append(f"亮度比 {med:.4f} 不在 0.93–0.97（应≈0.95）")

print("")
if fail:
    print("❌ 失败：")
    for f in fail: print("   -", f)
    sys.exit(1)
print("✅ 深色验收通过")
PY
