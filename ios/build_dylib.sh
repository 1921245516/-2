#!/usr/bin/env bash
# 在 macOS（有 Xcode）上跑：bash build_dylib.sh
# 在 iOS 设备上跑要走 Theos，见 theos/ 目录；这里只针对 macOS。
set -e
cd "$(dirname "$0")"

if ! command -v xcrun >/dev/null 2>&1; then
  cat <<'MSG'
[x] 这台机器上没有 xcrun。
    xcrun 属于 macOS 的 Xcode 工具链，iOS 设备与 Linux 上都没有它。
    要出 CookieGrabber.dylib，走这三条之一：
      1) GitHub Actions（手机浏览器就能点，产物在 Artifacts）→ .github/workflows/ios-dylib.yml
      2) iOS 设备上用 Theos 编译 → 见本目录 theos/ 与 README 第三节
      3) 找一台装了 Xcode 的 Mac 再跑本脚本
MSG
  exit 1
fi

if [ -z "${BASH_VERSION:-}" ]; then
  echo "[x] 请用 bash 运行：bash build_dylib.sh   （fish 请改用 theos/ 里的流程）"
  exit 1
fi

SDK=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun -sdk iphoneos clang \
  -arch arm64 -arch arm64e \
  -dynamiclib -fobjc-arc -O2 \
  -isysroot "$SDK" \
  -miphoneos-version-min=14.0 \
  -framework Foundation -framework UIKit -framework WebKit -framework QuartzCore \
  -o CookieGrabber.dylib CookieGrabber.m
codesign -s - --force CookieGrabber.dylib 2>/dev/null || true
ls -lh CookieGrabber.dylib
