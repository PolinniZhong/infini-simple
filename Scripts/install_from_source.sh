#!/bin/bash
# 从源码构建并安装到 ~/Applications —— 给「用户让 Agent 自己装」用的唯一入口。
#
# 为什么不需要 Apple 签名：**本机构建的 .app 没有 quarantine 隔离属性**，
# Gatekeeper 只拦「从网上下载来的」应用。所以源码构建 = 双击即用、零警告、零费用。
#
# 用法：bash Scripts/install_from_source.sh [--dest ~/Applications] [--no-launch]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
DEST="$HOME/Applications"
LAUNCH=1
while [ $# -gt 0 ]; do
  case "$1" in
    --dest) DEST="${2:?--dest 需要路径}"; shift 2 ;;
    --no-launch) LAUNCH=0; shift ;;
    *) echo "未知参数：$1"; exit 2 ;;
  esac
done

say() { printf "\n\033[1m==> %s\033[0m\n" "$*"; }

say "0/6 环境检查"
command -v swift >/dev/null || { echo "✗ 缺少 swift。先装 Xcode Command Line Tools：xcode-select --install"; exit 1; }
swift --version | head -1
SW_VER=$(swift -version 2>&1 | head -1)
echo "  macOS $(sw_vers -productVersion)"

say "1/6 构建（首次约 1–3 分钟）"
INFINI_SKIP_ICON=1 SWIFT_BUILD_FLAGS=--disable-sandbox bash Scripts/build_app.sh

APP="$ROOT/dist/Infini.app"
[ -d "$APP" ] || { echo "✗ 构建产物不存在：$APP"; exit 1; }

say "2/6 校验产物"
/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist" | sed 's/^/  版本: /'
codesign --verify --deep --strict "$APP" && echo "  签名: ad-hoc（本机运行足够）"

say "3/6 安装到 $DEST"
mkdir -p "$DEST"
TARGET="$DEST/Infini.app"
if [ -d "$TARGET" ]; then
  OLD="$DEST/Infini.app.bak-$(date +%Y%m%d%H%M%S)"
  mv "$TARGET" "$OLD"
  echo "  旧版本已备份：$OLD"
fi
cp -R "$APP" "$TARGET"
echo "  ✓ $TARGET"

say "4/6 清除隔离属性（对下载的包才需要；这里是双保险）"
xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
if xattr "$TARGET" 2>/dev/null | grep -q quarantine; then
  echo "  ⚠️  仍有 quarantine，请手动：xattr -dr com.apple.quarantine \"$TARGET\""
else
  echo "  ✓ 无 quarantine 属性"
fi

say "5/6 注册到启动台 / Finder"
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
"$LSREG" -f "$TARGET" 2>/dev/null && echo "  ✓ 已注册" || echo "  ⚠️  lsregister 失败（不影响手动打开）"

say "6/6 启动验证"
if [ "$LAUNCH" = "1" ]; then
  open -a "$TARGET"
  sleep 3
  if pgrep -f "Infini.app/Contents/MacOS/Infini" >/dev/null; then
    echo "  ✓ 已启动（进程存在）"
  else
    echo "  ⚠️  未检测到进程：可能被 Gatekeeper 拦。手动执行：open \"$TARGET\""
  fi
else
  echo "  已跳过启动（--no-launch）"
fi

cat <<EOF

安装完成：$TARGET
卸载：rm -rf "$TARGET"
数据：~/Library/Application Support/Infini/
EOF
