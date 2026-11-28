#!/bin/bash
# 构建 Infini.app（Release 版 macOS 应用包）：图标 → release 编译 → 组装 bundle → ad-hoc 签名 → zip
set -e
cd "$(dirname "$0")/.."
ROOT=$(pwd)
APP_NAME=Infini
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"

# 1. 应用图标
# 图标生成依赖 Google Chrome + 带 Pillow 的 python3；缺依赖时复用现有图标，不阻断打包
if ! bash "$ROOT/Scripts/make_icon.sh"; then
    echo "⚠️  图标生成失败，复用 Assets/AppIcon.icns"
fi

# 2. Release 编译
# 在受限沙箱里编译时可传 SWIFT_BUILD_FLAGS=--disable-sandbox（否则 SwiftPM 的嵌套沙箱会被拒绝）
echo "==> swift build -c release ${SWIFT_BUILD_FLAGS:-}"
swift build -c release ${SWIFT_BUILD_FLAGS:-}

# 3. 组装 .app bundle
echo "==> 组装 $APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/release/Infini" "$APP/Contents/MacOS/$APP_NAME"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Infini</string>
    <key>CFBundleDisplayName</key><string>Infini</string>
    <key>CFBundleIdentifier</key><string>com.infini.app</string>
    <key>CFBundleVersion</key><string>0.70.0</string>
    <key>CFBundleShortVersionString</key><string>0.70.0</string>
    <key>CFBundleExecutable</key><string>Infini</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.graphics-design</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Image</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.image</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Folder</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.folder</string>
            </array>
        </dict>
    </array>
    <key>CFBundleSignature</key><string>????</string>
</dict>
</plist>
PLIST
echo -n "APPL????" > "$APP/Contents/PkgInfo"
cp "$ROOT/Assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# 本地化资源（菜单/界面跟随系统语言）
for lproj in "$ROOT"/Resources/*.lproj; do
    [ -d "$lproj" ] && cp -R "$lproj" "$APP/Contents/Resources/"
done

# 4. ad-hoc 签名（本机运行无需开发者证书）
echo "==> ad-hoc 签名"
codesign --force --deep --sign - "$APP" 2>/dev/null

# 5. 打包 zip（默认不产出：用户只要 .app；需要分发时 INFINI_ZIP=1）
if [ "${INFINI_ZIP:-0}" = "1" ]; then
  echo "==> 打包 zip"
  rm -f "$DIST/$APP_NAME.app.zip"
  (cd "$DIST" && zip -rqy "$APP_NAME.app.zip" "$APP_NAME.app")
else
  echo "==> 跳过 zip（需要安装包请用 INFINI_ZIP=1）"
fi

echo ""
echo "✅ 完成：$APP"
if [ "${INFINI_ZIP:-0}" = "1" ]; then
  echo "   zip 包：$DIST/$APP_NAME.app.zip"
fi
echo "   打开方式：双击 app，或运行 open \"$APP\""
