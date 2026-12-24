#!/usr/bin/env bash
# XcodeGen 완성본을 받는다. Intel 러너에서 brew는 소스부터 컴파일해 몇 분씩 걸린다.
set -euo pipefail

VERSION=2.49.1
SHA256=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
DEST=${1:?사용법: fetch-xcodegen.sh <폴더>}

mkdir -p "$DEST"
curl -fsSL --retry 3 -o "$DEST/xcodegen.zip" \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip"
echo "$SHA256  $DEST/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$DEST/xcodegen.zip" -d "$DEST"
