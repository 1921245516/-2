# fish 版（macOS 上可用；iOS 设备上缺 xcrun，改用 theos/ 目录）
set SDK (xcrun --sdk iphoneos --show-sdk-path)
xcrun -sdk iphoneos clang -arch arm64 -arch arm64e -dynamiclib -fobjc-arc -O2 -isysroot $SDK -miphoneos-version-min=14.0 -framework Foundation -framework UIKit -framework WebKit -o CookieGrabber.dylib CookieGrabber.m
codesign -s - --force CookieGrabber.dylib
ls -lh CookieGrabber.dylib
