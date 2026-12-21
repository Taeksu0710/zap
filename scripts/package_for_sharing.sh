#!/bin/bash
# Builds a release Zap.app and packages it into a zip suitable for sharing
# with other people (not just installing on this machine) — e.g. AirDrop,
# Slack, Google Drive.
#
# Uses `ditto` (not `zip`) to archive the .app: `zip` can silently mangle a
# bundle's extended attributes and code signature; `ditto -c -k` is Apple's
# own recommended way to zip an .app while preserving both.
#
# Include the launch guide and license alongside the signed bundle.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Zap"
DIST_DIR="$ROOT_DIR/dist"

echo "==> building release bundle"
"$ROOT_DIR/scripts/build_app.sh" release

SRC="$ROOT_DIR/.build/$APP_NAME.app"
if [ ! -d "$SRC" ]; then
  echo "error: built bundle not found at $SRC" >&2
  exit 1
fi

mkdir -p "$DIST_DIR"
ZIP_PATH="$DIST_DIR/$APP_NAME.zip"
STAGE="$(mktemp -d "$DIST_DIR/.zap-package.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/files"
ditto "$SRC" "$STAGE/files/$APP_NAME.app"
cp "$ROOT_DIR/LICENSE" "$STAGE/files/LICENSE"

cat > "$STAGE/files/HOW_TO_OPEN.txt" << 'EOF'
Zap 실행 안내

1. Zap.zip의 압축을 풀고 기존 Zap이 실행 중이면 종료합니다.
2. Zap.app을 응용 프로그램 폴더에 옮겨 실행합니다.
3. 첫 실행 시 검색할 폴더를 선택합니다. 기본값은 홈 폴더입니다.
   구버전에서 업데이트한 경우 인덱스를 한 번 다시 만듭니다.
4. 검색창에 파일명이나 초성(ㄴㄴ), 확장자(*.pdf), 조합(보고서 ext:pdf)을 입력합니다.
   결과를 더블클릭하면 해당 파일이 열립니다.

이 앱은 로컬 서명만 적용했으며 Apple 공증을 받지 않았습니다.
macOS가 개발자를 확인할 수 없다고 표시하면 다운로드 출처를 확인하세요.
신뢰할 수 있는 앱에 한해 시스템 설정의 개인정보 보호 및 보안에서 열기를 승인할 수 있습니다.
손상 경고가 표시되면 실행하지 말고 GitHub 릴리스의 파일을 다시 내려받으세요.

전체 디스크 접근 권한은 선택 사항입니다. 읽을 수 없는 폴더는 검색에서 누락될 수 있습니다.
배포 주소  https://github.com/Taeksu0710/zap/releases
EOF

ditto -c -k --sequesterRsrc "$STAGE/files" "$STAGE/$APP_NAME.zip"
ditto -x -k "$STAGE/$APP_NAME.zip" "$STAGE/check"
codesign --verify --deep --strict "$STAGE/check/$APP_NAME.app"
cmp "$ROOT_DIR/LICENSE" "$STAGE/check/LICENSE"
cmp "$STAGE/files/HOW_TO_OPEN.txt" "$STAGE/check/HOW_TO_OPEN.txt"
cp "$STAGE/files/HOW_TO_OPEN.txt" "$DIST_DIR/HOW_TO_OPEN.txt"
mv "$STAGE/$APP_NAME.zip" "$ZIP_PATH"
(cd "$DIST_DIR" && shasum -a 256 "$APP_NAME.zip" > "$APP_NAME.zip.sha256")
echo "==> done: $ZIP_PATH"
