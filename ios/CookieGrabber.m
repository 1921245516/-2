// CookieGrabber.dylib v3.3.0 —— 打开央视频就自动把本账号 cookie 送到电脑
// 作者：晚安vx：cwl-24-60
// 编译：GitHub Actions（.github/workflows/ios-dylib.yml）或 macOS build_dylib.sh
// 注入：TrollStore + TrollFools

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <QuartzCore/QuartzCore.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <unistd.h>
#include <string.h>
#include <stdlib.h>

#define YSP_VER @"3.3.0"

// 地址不写死：优先 NSUserDefaults（弹窗存的），其次 Documents/ysp_server.txt，都没有才用这个占位
static NSString *const kDefaultServer = @"http://192.168.1.100:8321";
static NSString *const kServerKey     = @"ysp_server";
static NSMutableDictionary<NSString *, NSString *> *gPairs = nil;
static BOOL gAsked = NO;
static void ysp_ask_server(void);

// ---------- 沙盒日志（排查用：文件 App / iMazing 能直接看）
static void ysp_log_doc(NSString *name, NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc.length) return;
    NSString *path = [doc stringByAppendingPathComponent:name];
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

static NSString *ysp_server(void) {
    NSString *s = [[NSUserDefaults standardUserDefaults] stringForKey:kServerKey];
    if ([s length]) return s;

    // 沙盒里的配置文件：「文件」App / iMazing 可以直接改，改完重启 App 生效
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (doc.length) {
        NSString *path = [doc stringByAppendingPathComponent:@"ysp_server.txt"];
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:path]) {
            [[NSString stringWithFormat:@"%@\n", kDefaultServer]
                writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        NSString *f = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        f = [f stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([f length] && [f containsString:@"://"]) return f;
    }
    return kDefaultServer;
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

// 直接走 BSD socket 发 HTTP/1.1，绕开 ATS 对明文 http 的拦截
static int ysp_http_post(const char *host, int port, const char *path, const char *json, int len) {
    struct hostent *he = gethostbyname(host);
    if (!he) return -11;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -12;
    struct timeval tv; tv.tv_sec = 5; tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    struct sockaddr_in sa; memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons((uint16_t)port);
    memcpy(&sa.sin_addr, he->h_addr, he->h_length);
    if (connect(fd, (struct sockaddr *)&sa, sizeof(sa)) != 0) { int e = errno; close(fd); return -20 - (e & 0xF); }
    char head[512];
    int n = snprintf(head, sizeof(head),
        "POST %s HTTP/1.1\r\nHost: %s\r\nContent-Type: application/json\r\n"
        "Accept: */*\r\nContent-Length: %d\r\nConnection: close\r\n\r\n",
        path, host, len);
    if (send(fd, head, n, 0) <= 0) { close(fd); return -31; }
    if (send(fd, json, len, 0) <= 0) { close(fd); return -32; }
    char buf[256]; int r = (int)recv(fd, buf, sizeof(buf) - 1, 0);
    close(fd);
    if (r <= 0) return -40;
    buf[r] = 0;
    if (strstr(buf, " 200 ") || strstr(buf, " 200\r")) return 200;
    if (strstr(buf, " 400 ") || strstr(buf, " 404 ")) return 400;
    return 500;
}

static void ysp_ask_server(void) {
    if (gAsked) return;
    gAsked = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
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
        if (!vc) { ysp_log_doc(@"ysp_last.txt", @"弹窗拿不到 window/rootVC，已用默认地址继续推"); return; }
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Cookie 抓取"
                                    message:@"填电脑地址（也可改 Documents/ysp_server.txt）"
                                    preferredStyle:UIAlertControllerStyleAlert];
        [a addTextFieldWithConfigurationHandler:^(UITextField *t) {
            t.text = ysp_server();
            t.keyboardType = UIKeyboardTypeURL;
        }];
        [a addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) {
            NSString *v = a.textFields.firstObject.text;
            if (v.length) {
                [[NSUserDefaults standardUserDefaults] setObject:v forKey:kServerKey];
                [[NSUserDefaults standardUserDefaults] synchronize];
                NSString *d2 = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
                if (d2.length) {
                    [[NSString stringWithFormat:@"%@\n", v]
                        writeToFile:[d2 stringByAppendingPathComponent:@"ysp_server.txt"]
                        atomically:YES encoding:NSUTF8StringEncoding error:nil];
                }
                ysp_log_doc(@"ysp_last.txt", @"地址改为 %@", v);
            }
        }]];
        [vc presentViewController:a animated:YES completion:nil];
    });
}

static void ysp_flush(NSString *tag) {
    NSString *ck = ysp_header();
    if (ck.length < 8) return;

    // 1) 落沙盒，「文件」App / iMazing 可取
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (doc.length) {
        [ck writeToFile:[doc stringByAppendingPathComponent:@"ysp_cookie.txt"]
             atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    // 2) 剪贴板
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIPasteboard generalPasteboard].string = ck;
    });
    // 3) POST 到电脑（socket，绕 ATS）
    NSString *base = ysp_server();
    char hostBuf[128];
    int port = 8321;
    if (!ysp_parse_base(base, hostBuf, sizeof(hostBuf), &port)) {
        ysp_log_doc(@"ysp_last.txt", @"地址解析失败：%@", base);
        return;
    }

    // 关键修复：使用动态内存，block 可以安全捕获指针
    char *host = strdup(hostBuf);
    if (!host) return;

    NSDictionary *body = @{
        @"cookie": ck,
        @"bundle": [NSBundle mainBundle].bundleIdentifier ?: @"ios",
        @"device": [UIDevice currentDevice].name ?: @"iphone",
        @"tag": tag ?: @"tick",
        @"ver": YSP_VER,
    };
    NSData *jd = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    if (!jd.length) {
        free(host);
        return;
    }

    NSString *hostS = [NSString stringWithUTF8String:host];
    int plen = (int)jd.length;
    char *jb = (char *)malloc(plen + 1);
    if (!jb) {
        free(host);
        return;
    }
    memcpy(jb, jd.bytes, plen);
    jb[plen] = 0;

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        int code = ysp_http_post(host, port, "/api/ios/push", jb, plen);
        free(jb);
        free(host);
        ysp_log_doc(@"ysp_last.txt", @"POST %@:%d -> %d  (%@)", hostS, port, code, tag);
        if (code != 200) {
            // 失败一次就提示一次，方便当场改地址
            gAsked = NO;
            ysp_ask_server();
        }
    });
}

static void ysp_collect(void) {
    for (NSHTTPCookie *c in [NSHTTPCookieStorage sharedHTTPCookieStorage].cookies) ysp_add(c);
    Class storeCls = NSClassFromString(@"WKWebsiteDataStore");
    if (storeCls) {
        WKWebsiteDataStore *st = [storeCls defaultDataStore];
        [st.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *cs) {
            for (NSHTTPCookie *c in cs) ysp_add(c);
        }];
    }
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
            gAsked = NO;
            ysp_ask_server();
        }] forControlEvents:UIControlEventTouchUpInside];
        [w addSubview:b];
    });
}

__attribute__((constructor)) static void ysp_grab_init(void) {
    gPairs = [NSMutableDictionary dictionary];
    ysp_log_doc(@"ysp_boot.txt", @"dylib 已加载 v%@ bundle=%@", YSP_VER, [NSBundle mainBundle].bundleIdentifier ?: @"?");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ysp_collect();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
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
