#!/bin/bash
# 左右分屏验收：编译断言探针（真实源码 + 探针入口），跑状态隔离 / 焦点语义 / 布局成本三组断言。
# 用法：bash Scripts/verify_split.sh
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)

MODCACHE="${TMPDIR:-/tmp}/infini-probe-modulecache"
mkdir -p "$MODCACHE"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/split-verify.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

cp "$ROOT/Scripts/split_verify_probe.swift" "$TMP/main.swift"

echo "==> 编译断言探针（全部真实源码 + 探针入口）"
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$ROOT/Sources/Infini" -name '*.swift' ! -name 'InfiniApp.swift' | sort)

if ! swiftc -O -module-cache-path "$MODCACHE" -o "$TMP/split_verify" \
      "${SOURCES[@]}" "$TMP/main.swift" 2> "$TMP/compile.log"; then
  echo "❌ 编译失败：" >&2
  grep -E "error:" "$TMP/compile.log" | head -20 >&2
  exit 1
fi
# 只保留非「已知无害」的警告
grep -E "warning:" "$TMP/compile.log" | grep -v "always succeeds" | head -10 || true

echo "==> 运行"
"$TMP/split_verify"
