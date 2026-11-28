#!/bin/bash
# 扫描一致性断言：Infini 扫描 == 磁盘（无幻影、无漏扫）。
# 用法：bash Scripts/verify_scan.sh [库路径]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
LIB=${1:-"${INFINI_DEMO_IMAGES:-$HOME/Pictures}"}
MODCACHE="${TMPDIR:-/tmp}/infini-probe-modulecache"
mkdir -p "$MODCACHE"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/scan-inventory.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
cp "$ROOT/Scripts/scan_inventory_probe.swift" "$TMP/main.swift"
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$ROOT/Sources/Infini" -name '*.swift' ! -name 'InfiniApp.swift' | sort)
if ! swiftc -O -module-cache-path "$MODCACHE" -o "$TMP/scan_inventory" "${SOURCES[@]}" "$TMP/main.swift" 2> "$TMP/compile.log"; then
  echo "❌ 编译失败：" >&2
  grep -E "error:" "$TMP/compile.log" | head -20 >&2
  exit 1
fi
"$TMP/scan_inventory" "$LIB"
