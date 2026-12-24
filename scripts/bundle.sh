#!/bin/bash
# Barback.app 번들 빌드 + 코드서명
# 사용: bash scripts/bundle.sh [debug|release]   (기본 release)
#
# 서명 정체성: 기본은 ad-hoc("-"). 안정적 서명을 원하면 BARBACK_SIGN_ID 환경변수로
# 코드서명 인증서 해시/이름을 지정한다. (예: Apple Development 인증서)
#   BARBACK_SIGN_ID="59993869..." bash scripts/bundle.sh release
# 안정적 정체성으로 서명하면 재빌드해도 TCC 권한(손쉬운 사용·화면 기록)이 유지된다
# (ad-hoc 은 cdhash 가 빌드마다 바뀌어 권한이 매번 초기화됨).
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="Barback"
BUNDLE_ID="com.joonlab.barback"
VERSION="0.2"
BUILD="2"

echo "▶ swift build ($CONFIG)…"
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/$APP_NAME"

APP="$ROOT/$APP_NAME.app"
echo "▶ 번들 조립: $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHumanReadableCopyright</key><string>JoonLab</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
</dict>
</plist>
PLIST

# 앱 아이콘 (있으면 복사)
if [ -f "$ROOT/assets/AppIcon.icns" ]; then
  cp "$ROOT/assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
  echo "▶ 아이콘 적용: AppIcon.icns"
fi

SIGN_ID="${BARBACK_SIGN_ID:--}"
if [ "$SIGN_ID" = "-" ]; then
  echo "▶ ad-hoc 코드서명… (안정 서명은 BARBACK_SIGN_ID 지정)"
else
  echo "▶ 코드서명 (정체성: $SIGN_ID)…"
fi
codesign --force --deep --sign "$SIGN_ID" "$APP"

echo "✅ 완료: $APP"
codesign -dvvv "$APP" 2>&1 | grep -E "Identifier|Authority|TeamIdentifier|Signature|CDHash" | sed 's/^/   /' || true
