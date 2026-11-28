#!/bin/bash
# 深色模式验收：离屏渲染 + 像素采样（不依赖屏幕录制权限）。
# 断言：侧栏深色 #212121 / 浅色纯白；深色画布压暗 5%（白 → 242）；浅色不压。
# 用法：bash Scripts/verify_dark.sh
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)

MODCACHE="${TMPDIR:-/tmp}/infini-probe-modulecache"
mkdir -p "$MODCACHE"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/dark-verify.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

cp "$ROOT/Scripts/dark_appearance_probe.swift" "$TMP/main.swift"

echo "==> 编译断言探针（全部真实源码 + 探针入口）"
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$ROOT/Sources/Infini" -name '*.swift' ! -name 'InfiniApp.swift' | sort)

if ! swiftc -O -module-cache-path "$MODCACHE" -o "$TMP/dark_verify" \
      "${SOURCES[@]}" "$TMP/main.swift" 2> "$TMP/compile.log"; then
  echo "❌ 编译失败：" >&2
  grep -E "error:" "$TMP/compile.log" | head -20 >&2
  exit 1
fi

echo "==> 运行"
"$TMP/dark_verify"
