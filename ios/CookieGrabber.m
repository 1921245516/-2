// CookieGrabber.dylib v3.4.0 —— 打开央视频就自动把本账号 cookie 送到电脑
// 作者：晚安vx：cwl-24-60
// 编译：GitHub Actions（.github/workflows/ios-dylib.yml）或 macOS build_dylib.sh
// 注入：TrollStore + TrollFools
//
// v3.4.0 改了什么（针对「手机 Safari 能打开电脑页面，但 App / 克隆体推不上来」）：
//   1. 失败原因写清楚：EPERM=本地网络权限被拒（最常见）、ECONNREFUSED=端口/防火墙、
//      ETIMEDOUT=不同网段……，直接显示在弹窗和日志里；
//   2. 失败弹窗给四个出口：去设置开权限 / 用 Safari 送一次 / 改地址 / 知道了；
//   3. Safari 兜底：socket 走不通时，用 openURL 让 Safari 去发同一个 push（GET + b64），
//      Safari 有本地网络权限，网页能打开就能送；
//   4. 🍪 按钮点开是「状态面板」：当前地址、抓到几项 cookie、最近一次结果、成功/失败计数；
//   5. 地址：弹窗 / Documents/ysp_server.txt 都能配，没配过时自动从剪贴板里找
//      http://192.168.x.x:8321 这种地址（多开克隆体不用一个个手填）；
//   6. 剪贴板只在 cookie 变了才写一次（旧版每 30 秒覆盖一次剪贴板，很烦）；
//   7. 日志里记每次抓取的数量（jar / webkit / 合并），cookie 为 0 时一眼能看出来。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <QuartzCore/QuartzCore.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>

#define YSP_VER @"3.4.0"

// 地址不写死：优先 NSUserDefaults（弹窗存的），其次 Documents/ysp_server.txt，都没有才用这个占位
static NSString *const kDefaultServer = @"http://192.168.1.100:8321";
static NSString *const kServerKey     = @"ysp_server";

static NSMutableDictionary<NSString *, NSString *> *gPairs = nil;
static BOOL gAsking = NO;
static BOOL gFailAlertShown = NO;
static NSInteger gJarN = 0;
static NSInteger gWkDn = 0;
static NSInteger gOkCount = 0;
static NSInteger gFailCount = 0;
static NSString *gLastMsg = @"还没试过";
static NSString *gLastClip = @"";

static void ysp_ask_server(void);
static void ysp_show_status(void);
static void ysp_push_via_safari(void);
static void ysp_collect(void);
static void ysp_flush(NSString *tag);

// ---------- 路径 / 小工具
static NSString *ysp_doc_path(NSString *name) {
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return doc.length ? [doc stringByAppendingPathComponent:name] : nil;
}

static NSString *ysp_trim(NSString *s) {
    return [(s ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

// 补 http://、去尾斜杠
static NSString *ysp_normalize(NSString *s) {
    s = ysp_trim(s);
    if (!s.length) return @"";
    if ([s rangeOfString:@"://"].location == NSNotFound) s = [@"http://" stringByAppendingString:s];
    while (s.length > 10 && [s hasSuffix:@"/"]) s = [s substringToIndex:s.length - 1];
    return s;
}

// ---------- 沙盒日志（排查用：文件 App / Filza / iMazing 能直接看）
static void ysp_log_doc(NSString *name, NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *path = ysp_doc_path(name);
    if (!path) return;
    NSString *old = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
    if (old.length > 4000) old = [old substringFromIndex:old.length - 2000];
    NSString *now = [NSDateFormatter localizedStringFromDate:[NSDate date]
                       dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterMediumStyle];
    [[NSString stringWithFormat:@"%@[%@] %@\n", old, now, line]
        writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static BOOL ysp_relevant(NSString *dom) {
    NSString *d = [(dom ?: @"") lowercaseString];
    return [d containsString:@"yangshipin.cn"] || [d containsString:@"cctv"] || [d containsString:@"ysp"];
}

static void ysp_add(NSHTTPCookie *c) {
    if (!c || !c.name.length) return;
    if (!ysp_relevant(c.domain ?: @"")) return;
    @synchronized (gPairs) { gPairs[c.name] = c.value ?: @""; }
}

static NSString *ysp_header(void) {
    NSMutableArray *parts = [NSMutableArray array];
    @synchronized (gPairs) {
        NSArray *keys = [gPairs.allKeys sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *k in keys) [parts addObject:[NSString stringWithFormat:@"%@=%@", k, gPairs[k]]];
    }
    return [parts componentsJoinedByString:@"; "];
}

// ---------- 地址
static void ysp_save_server(NSString *v) {
    v = ysp_normalize(v);
    if (!v.length) return;
    [[NSUserDefaults standardUserDefaults] setObject:v forKey:kServerKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    NSString *path = ysp_doc_path(@"ysp_server.txt");
    if (path) {
        [[NSString stringWithFormat:@"%@\n", v] writeToFile:path atomically:YES
                                                   encoding:NSUTF8StringEncoding error:nil];
    }
}

static NSString *ysp_read_server_file(void) {
    NSString *path = ysp_doc_path(@"ysp_server.txt");
    if (!path) return @"";
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [[NSString stringWithFormat:@"%@\n", kDefaultServer] writeToFile:path atomically:YES
                                                                 encoding:NSUTF8StringEncoding error:nil];
        return @"";
    }
    return ysp_normalize([NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]);
}

static BOOL ysp_configured(void) {
    NSString *d = ysp_trim([[NSUserDefaults standardUserDefaults] stringForKey:kServerKey]);
    if (d.length) return YES;
    NSString *f = ysp_read_server_file();
    return f.length && ![f isEqualToString:ysp_normalize(kDefaultServer)];
}

static NSString *ysp_server(void) {
    NSString *s = ysp_normalize([[NSUserDefaults standardUserDefaults] stringForKey:kServerKey]);
    if (s.length) return s;
    NSString *f = ysp_read_server_file();
    if (f.length && ![f isEqualToString:ysp_normalize(kDefaultServer)]) return f;
    return kDefaultServer;
}

// 从一段文字（剪贴板）里抠出 http://x.x.x.x:8321 或 x.x.x.x:8321
static NSString *ysp_scan_addr(NSString *text) {
    if (!text.length) return @"";
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:@"(?:https?://)?(?:(?:\\d{1,3}\\.){3}\\d{1,3})(?::\\d{1,5})?"
                             options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    if (!m) return @"";
    return ysp_normalize([text substringWithRange:m.range]);
}

static BOOL ysp_adopt_clipboard_addr(void) {
    NSString *found = ysp_scan_addr([UIPasteboard generalPasteboard].string ?: @"");
    if (!found.length) return NO;
    ysp_save_server(found);
    ysp_log_doc(@"ysp_last.txt", @"地址取自剪贴板：%@", found);
    return YES;
}

static BOOL ysp_parse_base(NSString *base, char *host, size_t hn, int *port) {
    NSString *s = base ?: @"";
    NSRange r = [s rangeOfString:@"://"];
    if (r.location != NSNotFound) s = [s substringFromIndex:r.location + r.length];
    NSRange slash = [s rangeOfString:@"/"];
    if (slash.location != NSNotFound) s = [s substringToIndex:slash.location];
    NSRange colon = [s rangeOfString:@":"];
    NSString *h = (colon.location == NSNotFound) ? s : [s substringToIndex:colon.location];
    int p = (colon.location == NSNotFound) ? 80 : [[s substringFromIndex:colon.location + 1] intValue];
    if (!h.length) return NO;
    if (p <= 0 || p > 65535) p = 8321;
    strncpy(host, h.UTF8String ?: "", hn - 1);
    host[hn - 1] = 0;
    *port = p;
    return YES;
}

// ---------- HTTP POST（BSD socket，绕开 ATS 对明文 http 的拦截）
// 返回 200=成功，400=电脑回了 4xx/5xx，500=别的问题；stage/errOut 给排错用
static int ysp_http_post(const char *host, int port, const char *path, const char *json, int len,
                         int *stageOut, int *errOut) {
    *stageOut = 0;
    *errOut = 0;

    struct hostent *he = gethostbyname(host);
    if (!he) { *stageOut = 1; return 500; }

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) { *stageOut = 2; *errOut = errno; return 500; }

    struct timeval tv; tv.tv_sec = 4; tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    struct sockaddr_in sa; memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons((uint16_t)port);
    memcpy(&sa.sin_addr, he->h_addr, (size_t)he->h_length);

    if (connect(fd, (struct sockaddr *)&sa, sizeof(sa)) != 0) {
        *stageOut = 3; *errOut = errno; close(fd); return 500;
    }

    char head[512];
    int n = snprintf(head, sizeof(head),
        "POST %s HTTP/1.1\r\nHost: %s\r\nContent-Type: application/json\r\n"
        "Accept: */*\r\nContent-Length: %d\r\nConnection: close\r\n\r\n",
        path, host, len);
    if (send(fd, head, (size_t)n, 0) <= 0) { *stageOut = 4; *errOut = errno; close(fd); return 500; }
    if (send(fd, json, (size_t)len, 0) <= 0) { *stageOut = 5; *errOut = errno; close(fd); return 500; }

    char buf[256];
    int r = (int)recv(fd, buf, sizeof(buf) - 1, 0);
    if (r <= 0) { *stageOut = 6; *errOut = errno; close(fd); return 500; }
    close(fd);
    buf[r] = 0;
    *stageOut = 7;
    if (strstr(buf, "HTTP/1.1 200") || strstr(buf, "HTTP/1.0 200")) return 200;
    return 400;
}

static NSString *ysp_err_desc(int stage, int e) {
    if (stage == 1) return @"地址解析失败（地址格式不对？例：http://192.168.0.8:8321）";
    if (stage == 2) return [NSString stringWithFormat:@"建 socket 失败 errno=%d", e];
    if (stage == 3) {
        if (e == EPERM || e == EACCES)
            return @"本地网络权限被拒 (EPERM) → 去 设置→隐私与安全性→本地网络 把本 App 的开关打开";
        if (e == ECONNREFUSED)
            return @"连接被拒 (ECONNREFUSED) → 电脑上控制台没开 / 端口不对 / 防火墙没放行";
        if (e == ETIMEDOUT)
            return @"连接超时 (ETIMEDOUT) → 手机和电脑可能不在同一个网段";
        if (e == EHOSTUNREACH || e == ENETUNREACH)
            return @"网络不可达 → 手机连的是不是这个 WiFi？";
        return [NSString stringWithFormat:@"connect 失败 errno=%d (%s)", e, strerror(e)];
    }
    if (stage == 4) return @"发请求头失败";
    if (stage == 5) return @"发请求体失败";
    if (stage == 6) return [NSString stringWithFormat:@"没收到回包 errno=%d (%s)", e, strerror(e)];
    if (stage == 7) return @"电脑回了非 200（电脑上的控制台是旧版？换新版再试）";
    return @"未知错误";
}

// ---------- 当前顶层 ViewController
static UIViewController *ysp_top_vc(void) {
    UIWindow *w = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
            if (sc.activationState != UISceneActivationStateForegroundActive) continue;
            if (![sc isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *x in ((UIWindowScene *)sc).windows) { if (x.isKeyWindow) { w = x; break; } }
            if (w) break;
        }
    }
    if (!w) w = UIApplication.sharedApplication.keyWindow;
    if (!w) { for (UIWindow *x in UIApplication.sharedApplication.windows) { if (x.isKeyWindow) { w = x; break; } } }
    UIViewController *vc = w.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

// ---------- 地址弹窗
static void ysp_ask_server(void) {
    if (gAsking) return;
    gAsking = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *vc = ysp_top_vc();
        if (!vc) {
            gAsking = NO;
            ysp_log_doc(@"ysp_last.txt", @"弹窗拿不到 window/rootVC，已用当前地址继续推");
            return;
        }
        UIAlertController *a = [UIAlertController
            alertControllerWithTitle:@"Cookie 抓取 · 电脑地址"
                             message:@"填电脑黑窗里给的那条，例如 http://192.168.0.8:8321"
                      preferredStyle:UIAlertControllerStyleAlert];
        [a addTextFieldWithConfigurationHandler:^(UITextField *t) {
            t.text = ysp_server();
            t.keyboardType = UIKeyboardTypeURL;
            t.clearButtonMode = UITextFieldViewModeWhileEditing;
            t.autocapitalizationType = UITextAutocapitalizationTypeNone;
            t.autocorrectionType = UITextAutocorrectionTypeNo;
        }];
        [a addAction:[UIAlertAction actionWithTitle:@"保存并试送" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) {
            gAsking = NO;
            NSString *v = a.textFields.firstObject.text;
            if (v.length) {
                ysp_save_server(v);
                ysp_log_doc(@"ysp_last.txt", @"地址改为 %@", ysp_server());
                gFailAlertShown = NO;
                gFailCount = 0;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    ysp_collect();
                    ysp_flush(@"addr");
                });
            }
        }]];
        [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel
                                            handler:^(UIAlertAction *x) { gAsking = NO; }]];
        [vc presentViewController:a animated:YES completion:nil];
    });
}

// ---------- 失败解释弹窗（每次启动最多一次）
static void ysp_fail_alert(NSString *desc) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *vc = ysp_top_vc();
        if (!vc) return;
        NSString *msg = [NSString stringWithFormat:
            @"%@\n\n地址：%@\n\nSafari 能打开网页只代表电脑那边通；App 要单独拿「本地网络」权限。",
            desc, ysp_server()];
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"送到电脑失败"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"去设置开权限" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) {
            NSURL *u = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
            if (u) [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
        }]];
        [a addAction:[UIAlertAction actionWithTitle:@"用 Safari 送一次" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) { ysp_push_via_safari(); }]];
        [a addAction:[UIAlertAction actionWithTitle:@"改地址" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) { ysp_ask_server(); }]];
        [a addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleCancel
                                            handler:nil]];
        [vc presentViewController:a animated:YES completion:nil];
    });
}

// ---------- Safari 兜底：让 Safari 去发同一个 push（GET + b64）
static void ysp_push_via_safari(void) {
    NSString *ck = ysp_header();
    if (ck.length < 8) {
        gLastMsg = @"没抓到 cookie，Safari 也没东西可送";
        return;
    }
    NSString *base = ysp_server();
    char host[128]; int port = 8321;
    if (!ysp_parse_base(base, host, sizeof(host), &port)) return;
    NSDictionary *body = @{
        @"cookie": ck,
        @"bundle": [NSBundle mainBundle].bundleIdentifier ?: @"ios",
        @"device": [UIDevice currentDevice].name ?: @"iphone",
        @"tag": @"safari",
        @"ver": YSP_VER,
    };
    NSData *jd = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    if (!jd.length) return;
    NSString *b64 = [jd base64EncodedStringWithOptions:0];
    // 只留字母数字，其余全 percent-encode，免得 + / = 在 query 里被吃掉
    NSString *esc = [b64 stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet alphanumericCharacterSet]];
    NSString *us = [NSString stringWithFormat:@"http://%s:%d/api/ios/push?b64=%@", host, port, esc];
    NSURL *u = [NSURL URLWithString:us];
    if (!u) return;
    ysp_log_doc(@"ysp_last.txt", @"交给 Safari 送：%s:%d (%lu 字节)", host, port, (unsigned long)us.length);
    dispatch_async(dispatch_get_main_queue(), ^{
        [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
    });
}

// ---------- 推一次
static void ysp_flush(NSString *tag) {
    NSString *ck = ysp_header();
    if (ck.length < 8) {
        gLastMsg = [NSString stringWithFormat:@"没抓到 cookie（已扫到 %lu 项）", (unsigned long)gPairs.count];
        ysp_log_doc(@"ysp_last.txt", @"[%@] 跳过推送：cookie 是空的", tag);
        return;
    }

    // 1) 落沙盒，「文件」App / Filza / iMazing 可取
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (doc.length) {
        [ck writeToFile:[doc stringByAppendingPathComponent:@"ysp_cookie.txt"]
             atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    // 2) 剪贴板：变了才写，别每 30 秒盖掉用户自己的东西
    if (![ck isEqualToString:gLastClip]) {
        gLastClip = ck;
        dispatch_async(dispatch_get_main_queue(), ^{
            [UIPasteboard generalPasteboard].string = ck;
        });
    }
    // 3) POST 到电脑（socket，绕 ATS）
    NSString *base = ysp_server();
    char host[128]; int port = 8321;
    if (!ysp_parse_base(base, host, sizeof(host), &port)) {
        gLastMsg = [NSString stringWithFormat:@"地址解析失败：%@", base];
        ysp_log_doc(@"ysp_last.txt", @"[%@] %@", tag, gLastMsg);
        return;
    }
    NSDictionary *body = @{
        @"cookie": ck,
        @"bundle": [NSBundle mainBundle].bundleIdentifier ?: @"ios",
        @"device": [UIDevice currentDevice].name ?: @"iphone",
        @"tag": tag ?: @"tick",
        @"ver": YSP_VER,
    };
    NSData *jd = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    if (!jd.length) return;
    NSString *hostS = [NSString stringWithUTF8String:host] ?: @"?";
    int plen = (int)jd.length;
    char *jb = (char *)malloc((size_t)plen + 1);
    memcpy(jb, jd.bytes, (size_t)plen); jb[plen] = 0;

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        int stage = 0, e = 0;
        int code = ysp_http_post(host, port, "/api/ios/push", jb, plen, &stage, &e);
        free(jb);
        NSString *desc;
        if (code == 200) {
            gOkCount += 1; gFailCount = 0;
            desc = [NSString stringWithFormat:@"成功 -> %@:%d", hostS, port];
        } else {
            gFailCount += 1;
            desc = [NSString stringWithFormat:@"失败 -> %@:%d | %@", hostS, port, ysp_err_desc(stage, e)];
            if (!gFailAlertShown) {
                gFailAlertShown = YES;
                ysp_fail_alert(desc);
            }
        }
        gLastMsg = desc;
        ysp_log_doc(@"ysp_last.txt", @"[%@] %@（抓取 jar=%ld wk=%ld 合并=%lu）",
                    tag, desc, (long)gJarN, (long)gWkDn, (unsigned long)gPairs.count);
    });
}

// ---------- 抓 cookie
static void ysp_collect(void) {
    NSArray<NSHTTPCookie *> *jar = [NSHTTPCookieStorage sharedHTTPCookieStorage].cookies ?: @[];
    for (NSHTTPCookie *c in jar) ysp_add(c);
    gJarN = (NSInteger)jar.count;

    Class storeCls = NSClassFromString(@"WKWebsiteDataStore");
    if (storeCls) {
        WKWebsiteDataStore *st = [storeCls defaultDataStore];
        [st.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *cs) {
            gWkDn = (NSInteger)cs.count;
            for (NSHTTPCookie *c in cs) ysp_add(c);
        }];
    }
}

// ---------- 🍪 状态面板
static void ysp_show_status(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *vc = ysp_top_vc();
        if (!vc) return;
        NSString *msg = [NSString stringWithFormat:
            @"版本：%@\n地址：%@\n本 App：%@\n抓到 cookie：%lu 项（jar %ld / webkit %ld）\n最近一次：%@\n成功 %ld 次 / 连败 %ld 次",
            YSP_VER, ysp_server(), [NSBundle mainBundle].bundleIdentifier ?: @"?",
            (unsigned long)gPairs.count, (long)gJarN, (long)gWkDn, gLastMsg ?: @"",
            (long)gOkCount, (long)gFailCount];
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Cookie 抓取状态"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"马上抓一次" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) {
            ysp_collect();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ ysp_flush(@"手动"); });
        }]];
        [a addAction:[UIAlertAction actionWithTitle:@"重填地址" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) { ysp_ask_server(); }]];
        [a addAction:[UIAlertAction actionWithTitle:@"用 Safari 送一次" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) { ysp_push_via_safari(); }]];
        [a addAction:[UIAlertAction actionWithTitle:@"复制状态" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) {
            [UIPasteboard generalPasteboard].string = msg;
        }]];
        [a addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
        [vc presentViewController:a animated:YES completion:nil];
    });
}

static void ysp_add_button(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *w = nil;
        if (@available(iOS 13.0, *)) {
            for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
                if (![sc isKindOfClass:[UIWindowScene class]]) continue;
                for (UIWindow *x in ((UIWindowScene *)sc).windows) { if (x.isKeyWindow) { w = x; break; } }
                if (w) break;
            }
        }
        if (!w) w = UIApplication.sharedApplication.keyWindow;
        if (!w) return;
        if ([w viewWithTag:9527]) return;
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.tag = 9527;
        b.frame = CGRectMake(10, 150, 44, 44);
        b.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
        b.layer.cornerRadius = 22;
        b.titleLabel.font = [UIFont systemFontOfSize:22];
        [b setTitle:@"\U0001F36A" forState:UIControlStateNormal];
        [b addAction:[UIAction actionWithHandler:^(__kindof UIAction *act) {
            ysp_show_status();
        }] forControlEvents:UIControlEventTouchUpInside];
        [w addSubview:b];
    });
}

__attribute__((constructor)) static void ysp_grab_init(void) {
    gPairs = [NSMutableDictionary dictionary];
    ysp_log_doc(@"ysp_boot.txt", @"dylib 已加载 v%@ bundle=%@", YSP_VER,
                [NSBundle mainBundle].bundleIdentifier ?: @"?");

    // 还没配过地址：先看剪贴板（多开克隆体不用逐个手填），没有就弹窗
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (ysp_configured()) return;
        if (ysp_adopt_clipboard_addr()) return;
        ysp_ask_server();
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ysp_collect();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            ysp_flush(@"boot");
        });
        ysp_add_button();
        [NSTimer scheduledTimerWithTimeInterval:30 repeats:YES block:^(NSTimer *t) {
            ysp_collect();
            ysp_flush(@"tick");
            ysp_add_button();
        }];
    });
}
