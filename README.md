# iOS 自动抓 Cookie（TrollStore 路线）

**作者：晚安vx：cwl-24-60**

打开央视频 → 6 秒后自动把本账号 `yangshipin.cn` 的 cookie 送到电脑，多开时每个副本各送各的。

## 一、拿到 CookieGrabber.dylib（三条路，按手边条件挑）

**A. macOS（有 Xcode）**

```bash
cd ios && bash build_dylib.sh
```

> 脚本用 `xcrun`，它属于 macOS 的 Xcode 工具链。iOS 设备上 `xcrun` 不存在，在设备上敲这个脚本只会停在第一行；fish 里跑还会报
> `Unsupported use of '='. In fish, please use 'set SDK $(...)'`，那是 fish 语法差异，换成设备上的 Theos 路线就对了。

**B. GitHub Actions（手机浏览器就能点，推荐）**

推到自己的仓库 → Actions → `build-ios-dylib` → Run workflow → 跑完在 Artifacts 下载 `CookieGrabber.dylib`。

**C. iOS 设备上用 Theos（越狱 / Procursus 环境）**

```bash
# 1) 装 theos（已装可跳过）
apt install theos            # 或：git clone --recursive https://github.com/theos/theos ~/theos
export THEOS=~/theos

# 2) SDK：把 iPhoneOS*.sdk 放进 $THEOS/sdks/（没有的话 make 会直接报找不到 SDK）
ls $THEOS/sdks

# 3) 编译
cd ios/theos
make
# 产物：.theos/obj/debug/CookieGrabber.dylib
```

`theos/Makefile` 里已经定好 `ARCHS = arm64 arm64e`、`TARGET = iphone:clang:latest:14.0`、
`LIBRARY_NAME = CookieGrabber`，直接 `make` 就出 dylib，不用写 tweak 的 Tweak.x。

fish 用户（macOS 侧）：

```fish
source ios/build_fish.fish
```

## 二、注进央视频

1. TrollStore 里装 **TrollFools**；
2. TrollFools 选「央视频」→ `注入 dylib` → 选刚拿到的 `CookieGrabber.dylib`；
3. 打开央视频，第一次会弹窗让你填**电脑地址**：`http://电脑局域网IP:8321`（PC 上先双击 `start.bat`）。

之后每 30 秒自动抓一次：写 `Documents/ysp_cookie.txt`、扔剪贴板、POST 到电脑。

## 三、多开（每个副本一个账号）

1. 先用解密工具把已装的央视频导出成解密 IPA（frida-ios-dump，或 TrollStore 生态里的解密工具）；
2. 克隆出 N 份，每份独立 Bundle ID：

```bash
python clone_ipa.py 央视频.ipa -n 3 -o clone_out
# → clone_out/央视频_1.ipa (com.cctv.ysp.clone1)
#    clone_out/央视频_2.ipa (com.cctv.ysp.clone2)
#    clone_out/央视频_3.ipa (com.cctv.ysp.clone3)
```

3. 每份丢进 TrollStore 装好，**每份都 TrollFools 注入一次 dylib**；
4. 每个副本登录不同账号 → 电脑端按 `设备名|BundleID` 分开收。

## 四、电脑端怎么看

`start.bat` 起来后，控制台顶部区块「iOS 推送」会列出来自手机的每一份：

```
iPhone13 | com.cctv.ysp.clone2   已登录   14 项   截止 2026/12/27 19:44
```

点「复制」直接拿单行 cookie；文件同时落在 `cookies/ios_*.txt`。

## 五、接口（自己接也行）

```http
POST http://电脑IP:8321/api/ios/push
Content-Type: application/json

{"cookie":"vusession=...; access_token=...; vuserid=...",
 "bundle":"com.cctv.ysp.clone2","device":"iPhone13"}
```

`GET/POST /api/ios/list` 拿全部，`POST /api/ios/clear` 清空。
