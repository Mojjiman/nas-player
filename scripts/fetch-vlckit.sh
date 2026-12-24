#!/usr/bin/env bash
# MobileVLCKit(미리 빌드된 바이너리)을 받아 ios/Frameworks에 둔다. CI에서 돌린다.
# CocoaPods trunk가 읽기 전용이 되어 VideoLAN 배포 파일을 직접 받는다.
set -euo pipefail

VERSION="3.7.5-a213fd11-6de05adc"
# VideoLAN이 체크섬을 따로 공개하지 않아 2026-12-24에 받은 파일의 값으로 고정했다.
SHA256="a76f7a6cfcde4209b56f943e6e18400659d8a7a93ff482f8b1d059468d11e6be"
URL="https://download.videolan.org/pub/cocoapods/prod/MobileVLCKit-${VERSION}.tar.xz"

dest="$(cd "$(dirname "$0")/.." && pwd)/ios/Frameworks"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -fL --retry 3 -sS -o "$tmp/vlckit.tar.xz" "$URL"
echo "$SHA256  $tmp/vlckit.tar.xz" | shasum -a 256 -c -
mkdir -p "$dest"
tar -xJf "$tmp/vlckit.tar.xz" -C "$dest" --strip-components 1 \
  MobileVLCKit-binary/MobileVLCKit.xcframework MobileVLCKit-binary/COPYING.txt
ls "$dest/MobileVLCKit.xcframework"
