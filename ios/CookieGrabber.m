// CookieGrabber.dylib —— 打开央视频就自动把本账号 cookie 送到电脑
// 作者：晚安vx：cwl-24-60
// 编译：见 build_dylib.sh 或 .github/workflows/ios-dylib.yml
// 注入：TrollStore + TrollFools（设备端直接注入已装 App，无需砸壳、无需 Mac）

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <QuartzCore/QuartzCore.h>

static NSString *const kDefaultServer = @"http://192.168.1.100:8321";
static NSString *const kServerKey     = @"ysp_server";
static NSMutableDictionary<NSString *, NSString *> *gPairs = nil;
static BOOL gAsked = NO;
static void ysp_ask_server(void);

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

static void ysp_ask_server(void) {
    if (gAsked) return;
    gAsked = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *w = UIApplication.sharedApplication.keyWindow;
        if (!w) {
            for (UIWindow *x in UIApplication.sharedApplication.windows) { if (x.isKeyWindow) { w = x; break; } }
        }
        UIViewController *vc = w.rootViewController;
        while (vc.presentedViewController) vc = vc.presentedViewController;
        if (!vc) return;
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Cookie 抓取"
                                    message:@"填电脑地址，例：http://192.168.1.5:8321"
                                    preferredStyle:UIAlertControllerStyleAlert];
        [a addTextFieldWithConfigurationHandler:^(UITextField *t) {
            t.text = [[NSUserDefaults standardUserDefaults] stringForKey:kServerKey] ?: kDefaultServer;
            t.keyboardType = UIKeyboardTypeURL;
        }];
        [a addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *x) {
            NSString *v = a.textFields.firstObject.text;
            if (v.length) {
                [[NSUserDefaults standardUserDefaults] setObject:v forKey:kServerKey];
                [[NSUserDefaults standardUserDefaults] synchronize];
            }
        }]];
        [vc presentViewController:a animated:YES completion:nil];
    });
}

static void ysp_flush(NSString *tag) {
    NSString *ck = ysp_header();
    if (ck.length < 8) return;

    // 1) 写进本 App 的 Documents，可用「文件」App 取
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (doc.length) {
        [ck writeToFile:[doc stringByAppendingPathComponent:@"ysp_cookie.txt"]
             atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }

    // 2) 扔到剪贴板（打开 App 后直接粘）
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIPasteboard generalPasteboard].string = ck;
    });

    // 3) POST 到电脑
    NSString *base = [[NSUserDefaults standardUserDefaults] stringForKey:kServerKey];
    if (!base.length) { ysp_ask_server(); return; }
    NSString *url = [base hasSuffix:@"/"] ? [base stringByAppendingString:@"api/ios/push"]
                                          : [base stringByAppendingString:@"/api/ios/push"];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    r.HTTPMethod = @"POST";
    r.timeoutInterval = 8;
    [r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSDictionary *body = @{
        @"cookie": ck,
        @"bundle": [NSBundle mainBundle].bundleIdentifier ?: @"ios",
        @"device": [UIDevice currentDevice].name ?: @"iphone",
        @"tag": tag ?: @"tick",
        @"ts": @([[NSDate date] timeIntervalSince1970]),
    };
    r.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:r
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
            if (err || code >= 400) {
                // 连不上/被拒：把地址作废，下次自动重新问一遍
                [[NSUserDefaults standardUserDefaults] removeObjectForKey:kServerKey];
                [[NSUserDefaults standardUserDefaults] synchronize];
                gAsked = NO;
                ysp_ask_server();
            }
        }];
    [task resume];

    NSLog(@"[ysp-grab] flushed %lu chars", (unsigned long)ck.length);
}

static void ysp_collect(void) {
    // 老容器 / 原生 HTTP 栈
    NSArray *plain = [NSHTTPCookieStorage sharedHTTPCookieStorage].cookies;
    for (NSHTTPCookie *c in plain) ysp_add(c);

    // WKWebView 的独立 cookie store（H5 走这条）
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
        for (UIWindow *x in UIApplication.sharedApplication.windows) { if (x.isKeyWindow) { w = x; break; } }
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
