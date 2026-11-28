#!/bin/bash
# Developer ID 签名 + 公证 + 打 zip。需要付费 Apple Developer 账号（见 docs/分发与签名.md）。
# 用法：DEV_ID="Developer ID Application: 名 (TEAMID)" \
#       APPLE_ID=you@example.com APPLE_TEAM=TEAMID APP_SPECIFIC_PASSWORD=xxxx \
#       bash Scripts/release_signed.sh 1.0.0
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?用法: bash Scripts/release_signed.sh <版本号>}"
: "${DEV_ID:?缺少 DEV_ID（Developer ID Application 证书名）}"
: "${APPLE_ID:?缺少 APPLE_ID}"
: "${APPLE_TEAM:?缺少 APPLE_TEAM}"
: "${APP_SPECIFIC_PASSWORD:?缺少 APP_SPECIFIC_PASSWORD}"

DIST=dist
APP="$DIST/Infini.app"
ZIP="$DIST/Infini-$VERSION.zip"

echo "==> 1/6 构建"
INFINI_SKIP_ICON=1 SWIFT_BUILD_FLAGS=--disable-sandbox bash Scripts/build_app.sh

echo "==> 2/6 硬签名（hardened runtime + 时间戳）"
codesign --force --deep --options runtime --timestamp --sign "$DEV_ID" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "==> 3/6 打 zip（公证要求 ditto，保留元数据）"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

echo "==> 4/6 提交公证（等待结果）"
xcrun notarytool submit "$ZIP" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM" \
  --password "$APP_SPECIFIC_PASSWORD" --wait

echo "==> 5/6 装订票据（离线也认）"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

echo "==> 6/6 Gatekeeper 自检（应输出 accepted）"
spctl --assess --type execute --verbose=2 "$APP" || echo "⚠️  spctl 未通过：检查证书类型是否为 Developer ID Application"
echo "✅ 可分发：$ZIP（重新打包一次，确保票据在里面）"
rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"; ls -lh "$ZIP"
