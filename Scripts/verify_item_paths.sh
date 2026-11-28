#!/bin/bash
# 条目路径提示断言：nestedSubpath + LibraryViewModel.relativePath。
# 用法：bash Scripts/verify_item_paths.sh
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
MODCACHE="${TMPDIR:-/tmp}/infini-probe-modulecache"
mkdir -p "$MODCACHE"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/item-paths.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
cp "$ROOT/Scripts/item_paths_probe.swift" "$TMP/main.swift"
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$ROOT/Sources/Infini" -name '*.swift' ! -name 'InfiniApp.swift' | sort)
if ! swiftc -O -module-cache-path "$MODCACHE" -o "$TMP/item_paths" "${SOURCES[@]}" "$TMP/main.swift" 2> "$TMP/compile.log"; then
  echo "❌ 编译失败：" >&2
  grep -E "error:" "$TMP/compile.log" | head -20 >&2
  exit 1
fi
"$TMP/item_paths"
