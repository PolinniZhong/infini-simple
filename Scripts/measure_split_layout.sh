#!/bin/bash
# 左右分屏研究探针的编译/运行外壳（模仿 verify_rounding.sh：与真实源码一起 swiftc 编译）。
#
# 用法：bash Scripts/measure_split_layout.sh [图片文件夹] [合成条目数]
# 默认库：可用 INFINI_DEMO_IMAGES 指定一个包含图片的目录（建议放 60+ 张以覆盖多行布局）
set -e
cd "$(dirname "$0")/.."
ROOT=$(pwd)
IMAGES=${1:-"${INFINI_DEMO_IMAGES:-$HOME/Pictures}"}
SYNTH=${2:-3000}

if [ ! -d "$IMAGES" ]; then
  echo "找不到图片文件夹：$IMAGES" >&2
  exit 1
fi

MODCACHE="${TMPDIR:-/tmp}/infini-probe-modulecache"
mkdir -p "$MODCACHE"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/split-probe.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

cp "$ROOT/Scripts/split_layout_probe.swift" "$TMP/main.swift"

echo "==> 编译探针（全部真实源码 + 探针入口）"
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$ROOT/Sources/Infini" -name '*.swift' ! -name 'InfiniApp.swift' | sort)
swiftc -O -module-cache-path "$MODCACHE" -o "$TMP/split_layout_probe" \
  "${SOURCES[@]}" \
  "$TMP/main.swift"

echo "==> 运行"
"$TMP/split_layout_probe" "$IMAGES" "$SYNTH"
