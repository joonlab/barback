#!/bin/bash
# assets/AppIcon.svg → AppIcon.icns (macOS 앱 아이콘)
# cairosvg 로 1024 마스터 렌더 → Apple 네이티브 sips 로 표준 PNG 재인코딩 → iconutil
# (sips 재인코딩으로 IconServices 호환 보장: 표준 sRGB 8-bit, 컬러 프로파일 정리)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SVG="$ROOT/assets/AppIcon.svg"
MASTER="$(mktemp -t barback-master).png"
ICONSET="$ROOT/assets/AppIcon.iconset"
mkdir -p "$ICONSET"

# 1) 벡터 → 1024 마스터 PNG
cairosvg "$SVG" -o "$MASTER" --output-width 1024 --output-height 1024

# 2) sips 로 각 크기 생성 (표준 PNG 재인코딩 + 컬러 프로파일 정리)
gen() {
  sips -s format png "$MASTER" -z "$1" "$1" \
       --deleteColorManagementProperties \
       --out "$ICONSET/$2" >/dev/null
}
gen 16   icon_16x16.png
gen 32   icon_16x16@2x.png
gen 32   icon_32x32.png
gen 64   icon_32x32@2x.png
gen 128  icon_128x128.png
gen 256  icon_128x128@2x.png
gen 256  icon_256x256.png
gen 512  icon_256x256@2x.png
gen 512  icon_512x512.png
gen 1024 icon_512x512@2x.png

# 3) icns 빌드
iconutil -c icns "$ICONSET" -o "$ROOT/assets/AppIcon.icns"
rm -f "$MASTER"
echo "✅ $ROOT/assets/AppIcon.icns"
