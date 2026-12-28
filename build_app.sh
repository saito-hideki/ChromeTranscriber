#!/bin/bash
# ChromeTranscriber.app をビルドして build/ に作る
set -euo pipefail
cd "$(dirname "$0")"

echo "==> swift build (release)"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
APP="build/ChromeTranscriber.app"

echo "==> .app を組み立て中"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/ChromeTranscriber" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

# ビルドID: git の短いコミットハッシュ（未コミットの変更があれば "-dirty" 付き）。
# git が使えない／コミットが無いときはビルド日時を使う。
if BUILD_ID="$(git rev-parse --short HEAD 2>/dev/null)"; then
    if [ -n "$(git status --porcelain 2>/dev/null)" ]; then
        BUILD_ID="${BUILD_ID}-dirty"
    fi
else
    BUILD_ID="$(date +%Y%m%d.%H%M%S)"
fi
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_ID" "$APP/Contents/Info.plist"
echo "==> バージョン: $VERSION (build $BUILD_ID)"

# ライセンスとサードパーティのライセンス表示を同梱
cp LICENSE THIRD_PARTY_NOTICES Resources/PLaMo-LICENSE.txt "$APP/Contents/Resources/"
# 依存パッケージのリソースバンドルを同梱
find "$BIN_DIR" -maxdepth 1 -name "*.bundle" -exec cp -R {} "$APP/Contents/Resources/" \;
# Embed llama.framework, the only dynamically linked dependency (cp -R keeps its symlinks)
mkdir -p "$APP/Contents/Frameworks"
cp -R "$BIN_DIR/llama.framework" "$APP/Contents/Frameworks/"

echo "==> 署名（ローカル用のアドホック署名）"
codesign --force --deep --sign - "$APP"

echo
echo "完成: $(pwd)/$APP  (v$VERSION, build $BUILD_ID)"
echo "起動: open \"$APP\""
