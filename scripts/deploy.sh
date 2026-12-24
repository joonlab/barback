#!/bin/bash
# 빌드 → 실행 중인 Barback 종료 → /Applications 에 덮어쓰기 → 실행
# 사용: BARBACK_SIGN_ID=<인증서 해시> bash scripts/deploy.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
bash "$ROOT/scripts/bundle.sh" release >/dev/null
osascript -e 'tell application id "com.joonlab.barback" to quit' >/dev/null 2>&1 || true
sleep 1.2
ditto "$ROOT/Barback.app" /Applications/Barback.app
open /Applications/Barback.app
echo "배포 완료: /Applications/Barback.app"
