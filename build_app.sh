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
# ライセンスとサードパーティのライセンス表示を同梱
cp LICENSE THIRD_PARTY_NOTICES "$APP/Contents/Resources/"
# 依存パッケージのリソースバンドルを同梱
find "$BIN_DIR" -maxdepth 1 -name "*.bundle" -exec cp -R {} "$APP/Contents/Resources/" \;

echo "==> 署名（ローカル用のアドホック署名）"
codesign --force --deep --sign - "$APP"

echo
echo "完成: $(pwd)/$APP"
echo "起動: open \"$APP\""
