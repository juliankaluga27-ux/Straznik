// Strażnik – aplikacja na iPadzie. Interfejs to ta sama strona co panel w sieci (index.html),
// a ten plik to most: zamiast serwera czyta i zapisuje lokalne ustawienia Strażnika.
#import "SZAppDelegate.h"
#import <WebKit/WebKit.h>
#import "../SZShared.h"

static NSString *SZJSON(id obj) {
    NSData *d = [NSJSONSerialization isValidJSONObject:obj] ? [NSJSONSerialization dataWithJSONObject:obj options:0 error:NULL] : nil;
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"{\"ok\":false,\"error\":\"Błąd danych.\"}";
}

static NSDictionary *SZFail(NSInteger status, NSString *msg) { return @{ @"ok": @NO, @"error": msg, @"_status": @(status) }; }

static NSMutableDictionary *SZReadConfig(void) {
    NSData *data = [NSData dataWithContentsOfFile:SZ_CONFIG_PATH];
    id obj = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainersAndLeaves format:NULL error:NULL] : nil;
    return [obj isKindOfClass:[NSMutableDictionary class]] ? obj : [NSMutableDictionary dictionary];
}

static void SZNotify(void) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR(SZ_NOTIFY), NULL, NULL, YES);
}

static BOOL SZWriteConfig(NSMutableDictionary *cfg) {
    cfg[@"rev"] = @(SZInt(cfg[@"rev"], 0) + 1);
    BOOL ok = [cfg writeToFile:SZ_CONFIG_PATH atomically:YES];
    SZNotify();
    return ok;
}

// Skrót kodu, którym szyfrujemy kod iPada: kod trybu admina, a bez niego kod poziomu 3.
static NSString *SZAdminModeHash(NSDictionary *cfg) {
    NSString *mode = cfg[@"pins"][@"mode"];
    if ([mode isKindOfClass:[NSString class]] && mode.length) return mode;
    NSString *admin = cfg[@"pins"][@"3"];
    return [admin isKindOfClass:[NSString class]] ? admin : nil;
}

static BOOL SZAdminModeActive(void) {
    return SZBool([NSDictionary dictionaryWithContentsOfFile:SZ_STATE_PATH][@"adminMode"], NO);
}

@interface SZWebController : UIViewController <WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate>
@property (nonatomic, strong) WKWebView *web;
@property (nonatomic) BOOL authed;
@property (nonatomic) NSInteger fails;
@property (nonatomic) CFAbsoluteTime lockUntil;
- (void)lock;
@end

@implementation SZWebController

- (void)loadView {
    WKWebViewConfiguration *c = [WKWebViewConfiguration new];
    [c.userContentController addScriptMessageHandler:self name:@"straznik"];
    self.web = [[WKWebView alloc] initWithFrame:[UIScreen mainScreen].bounds configuration:c];
    self.web.UIDelegate = self;
    self.web.navigationDelegate = self;
    self.web.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.web.backgroundColor = [UIColor colorWithRed:0.95 green:0.96 blue:0.96 alpha:1];
    self.view = self.web;
    NSString *path = [[NSBundle mainBundle] pathForResource:@"index" ofType:@"html"];
    NSString *html = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] ?: @"<p>Brak index.html</p>";
    [self.web loadHTMLString:html baseURL:[[NSBundle mainBundle] bundleURL]];
}

- (UIStatusBarStyle)preferredStatusBarStyle { return UIStatusBarStyleLightContent; }
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAll; }

- (void)lock {
    self.authed = NO;
    [self.web evaluateJavaScript:@"window.__szLock && window.__szLock()" completionHandler:nil];
}

// Linki zewnętrzne (np. do panelu w sieci) otwieramy w Safari.
- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decision {
    NSURL *u = action.request.URL;
    if (action.navigationType == WKNavigationTypeLinkActivated && ([u.scheme isEqualToString:@"http"] || [u.scheme isEqualToString:@"https"])) {
        [[UIApplication sharedApplication] openURL:u];
        decision(WKNavigationActionPolicyCancel);
        return;
    }
    decision(WKNavigationActionPolicyAllow);
}

#pragma mark - alert / confirm / prompt ze strony

- (void)webView:(WKWebView *)webView runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(void))done {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:message preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { done(); }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)webView:(WKWebView *)webView runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))done {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:message preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) { done(NO); }]];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { done(YES); }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)webView:(WKWebView *)webView runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)def initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSString *))done {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:prompt preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *f) { f.text = def; f.keyboardType = UIKeyboardTypeNumberPad; }];
    [a addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) { done(nil); }]];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { done(a.textFields.firstObject.text); }]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - Most JS → aplikacja

- (void)userContentController:(WKUserContentController *)ucc didReceiveScriptMessage:(WKScriptMessage *)message {
    NSDictionary *m = [message.body isKindOfClass:[NSDictionary class]] ? message.body : nil;
    NSInteger cid = SZInt(m[@"id"], 0);
    NSDictionary *body = [m[@"body"] isKindOfClass:[NSDictionary class]] ? m[@"body"] : @{};
    NSDictionary *res = [self handle:body] ?: SZFail(500, @"Błąd.");
    NSString *js = [NSString stringWithFormat:@"window.__szReply(%ld, %@)", (long)cid, SZJSON(res)];
    [self.web evaluateJavaScript:js completionHandler:nil];
}

- (NSDictionary *)handle:(NSDictionary *)b {
    NSString *action = [b[@"action"] isKindOfClass:[NSString class]] ? b[@"action"] : @"";
    if ([action isEqualToString:@"auth"]) return [self auth:b];
    if ([action isEqualToString:@"lock"]) { self.authed = NO; return @{ @"ok": @YES }; }
    if (!self.authed) return SZFail(401, @"Wpisz kod admina.");
    if ([action isEqualToString:@"get"]) return [self get];
    if ([action isEqualToString:@"save"]) return [self save:b];
    if ([action isEqualToString:@"remote_set"]) return [self remoteSet:b];
    if ([action isEqualToString:@"devpass_set"]) return [self devpassSet:b];
    if ([action isEqualToString:@"devpass_clear"]) {
        [[NSFileManager defaultManager] removeItemAtPath:SZ_DEVICE_PATH error:NULL];
        return @{ @"ok": @YES };
    }
    return SZFail(400, @"Nieznana akcja.");
}

- (NSDictionary *)auth:(NSDictionary *)b {
    NSMutableDictionary *cfg = SZReadConfig();
    NSString *pin = [b[@"pin"] isKindOfClass:[NSString class]] ? b[@"pin"] : @"";
    NSString *admin = cfg[@"pins"][@"3"];
    BOOL hasAdmin = [admin isKindOfClass:[NSString class]] && admin.length > 0;

    if (!hasAdmin) {
        // Pierwsze uruchomienie: wpisany kod zostaje kodem admina.
        if (pin.length == 0) return @{ @"ok": @NO, @"setup": @YES, @"error": @"Ustaw kod admina (4–8 cyfr) i zapamiętaj go." };
        if (!SZValidPIN(pin)) return @{ @"ok": @NO, @"setup": @YES, @"error": @"Kod musi mieć od 4 do 8 cyfr." };
        NSMutableDictionary *pins = [cfg[@"pins"] isKindOfClass:[NSDictionary class]] ? [cfg[@"pins"] mutableCopy] : [NSMutableDictionary dictionary];
        pins[@"3"] = SZHashPIN(pin);
        cfg[@"pins"] = pins;
        if (!cfg[@"enabled"]) cfg[@"enabled"] = @YES;
        if (!cfg[@"defaultLevel"]) cfg[@"defaultLevel"] = @0;
        if (!cfg[@"grace"]) cfg[@"grace"] = @1;
        NSMutableDictionary *apps = [cfg[@"apps"] isKindOfClass:[NSDictionary class]] ? [cfg[@"apps"] mutableCopy] : [NSMutableDictionary dictionary];
        for (NSString *bid in @[@"com.apple.Preferences", @"com.saurik.Cydia"])
            if (!apps[bid]) apps[bid] = @{ @"level": @3, @"noDelete": @YES };
        cfg[@"apps"] = apps;
        NSMutableDictionary *levels = [cfg[@"levels"] isKindOfClass:[NSDictionary class]] ? [cfg[@"levels"] mutableCopy] : [NSMutableDictionary dictionary];
        if (!levels[@"1"]) levels[@"1"] = @{ @"name": @"Dziecko" };
        if (!levels[@"2"]) levels[@"2"] = @{ @"name": @"Opiekun", @"canExtend": @YES, @"maxExtend": @"30" };
        cfg[@"levels"] = levels;
        SZWriteConfig(cfg);
        self.authed = YES;
        return @{ @"ok": @YES };
    }
    if (SZAdminModeActive()) { self.authed = YES; return @{ @"ok": @YES }; }
    if (pin.length == 0) return SZFail(401, @"");
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now < self.lockUntil) return SZFail(429, [NSString stringWithFormat:@"Za dużo prób. Spróbuj za %d s.", (int)(self.lockUntil - now) + 1]);
    NSString *h = SZHashPIN(pin);
    NSString *mode = cfg[@"pins"][@"mode"];
    if ([h isEqualToString:admin] || ([mode isKindOfClass:[NSString class]] && [h isEqualToString:mode])) {
        self.fails = 0;
        self.authed = YES;
        return @{ @"ok": @YES };
    }
    if (++self.fails >= 5) { self.fails = 0; self.lockUntil = now + 60; }
    return SZFail(403, @"Błędny kod admina.");
}

- (NSDictionary *)get {
    NSMutableDictionary *cfg = SZReadConfig();
    NSDictionary *pins = [cfg[@"pins"] isKindOfClass:[NSDictionary class]] ? cfg[@"pins"] : @{};
    NSMutableDictionary *pub = [cfg mutableCopy];
    [pub removeObjectForKey:@"pins"];
    pub[@"pinsSet"] = @{ @"1": @([pins[@"1"] length] > 0), @"2": @([pins[@"2"] length] > 0),
                         @"3": @([pins[@"3"] length] > 0), @"mode": @([pins[@"mode"] length] > 0) };

    NSDictionary *usage = [NSDictionary dictionaryWithContentsOfFile:SZ_USAGE_PATH];
    if (![usage[@"day"] isEqual:SZToday()]) usage = @{};

    NSArray *apps = [NSArray arrayWithContentsOfFile:SZ_APPS_PATH] ?: @[];

    NSDictionary *remote = [NSDictionary dictionaryWithContentsOfFile:SZ_REMOTE_PATH] ?: @{};
    NSDictionary *st = [NSDictionary dictionaryWithContentsOfFile:SZ_REMOTE_STATUS_PATH] ?: @{};
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateStyle = NSDateFormatterShortStyle; df.timeStyle = NSDateFormatterShortStyle;
    NSMutableDictionary *rm = [NSMutableDictionary dictionary];
    rm[@"enabled"] = @(SZBool(remote[@"enabled"], NO));
    rm[@"device"] = [remote[@"device"] isKindOfClass:[NSString class]] ? remote[@"device"] : @"";
    rm[@"server"] = [remote[@"server"] isKindOfClass:[NSString class]] ? remote[@"server"] : @"";
    rm[@"defaultServer"] = SZ_DEFAULT_SERVER;
    if ([st[@"ok"] isKindOfClass:[NSDate class]]) rm[@"lastOk"] = [df stringFromDate:st[@"ok"]];
    if ([st[@"error"] isKindOfClass:[NSString class]]) rm[@"error"] = st[@"error"];

    NSDictionary *dev = [NSDictionary dictionaryWithContentsOfFile:SZ_DEVICE_PATH];
    BOOL dset = dev[@"blob"] != nil;
    BOOL dvalid = dset && [dev[@"admin"] isEqual:SZAdminModeHash(cfg)];

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent() + kCFAbsoluteTimeIntervalSince1970;
    return @{ @"ok": @YES, @"rev": @(SZInt(cfg[@"rev"], 0)), @"name": @"Ten iPad",
              @"config": SZNormalize(pub), @"usage": SZNormalize(usage), @"apps": apps,
              @"seen": @((long)now), @"now": @((long)now), @"version": SZ_VERSION,
              @"adminMode": @(SZAdminModeActive()), @"remote": rm,
              @"devicePass": @{ @"set": @(dset), @"valid": @(dvalid) } };
}

- (NSDictionary *)save:(NSDictionary *)b {
    NSMutableDictionary *cur = SZReadConfig();
    if (SZInt(b[@"baseRev"], -1) != SZInt(cur[@"rev"], 0))
        return SZFail(409, @"Ustawienia zmieniły się w międzyczasie (np. z panelu w sieci). Dane zostaną odświeżone.");
    NSMutableDictionary *cfg = [SZNormalize(b[@"config"]) mutableCopy];
    if (![cfg isKindOfClass:[NSMutableDictionary class]]) return SZFail(400, @"Brak ustawień.");
    [cfg removeObjectForKey:@"pinsSet"];
    NSMutableDictionary *pins = [cur[@"pins"] isKindOfClass:[NSDictionary class]] ? [cur[@"pins"] mutableCopy] : [NSMutableDictionary dictionary];
    NSDictionary *np = [b[@"newPins"] isKindOfClass:[NSDictionary class]] ? b[@"newPins"] : @{};
    for (NSString *key in np) {
        if (![@[@"1", @"2", @"3", @"mode"] containsObject:key]) continue;
        NSString *pin = [np[key] isKindOfClass:[NSString class]] ? np[key] : @"";
        if (pin.length == 0) {
            if ([key isEqualToString:@"3"]) return SZFail(400, @"Kodu admina nie można usunąć.");
            [pins removeObjectForKey:key];
            continue;
        }
        if (!SZValidPIN(pin)) return SZFail(400, @"Kod musi mieć od 4 do 8 cyfr.");
        pins[key] = SZHashPIN(pin);
    }
    NSArray *vals = [pins allValues];
    if ([NSSet setWithArray:vals].count != vals.count) return SZFail(400, @"Każdy kod musi być inny.");
    cfg[@"pins"] = pins;
    cfg[@"rev"] = cur[@"rev"] ?: @0;
    if (!SZWriteConfig(cfg)) return SZFail(500, @"Nie udało się zapisać ustawień.");
    return @{ @"ok": @YES, @"rev": cfg[@"rev"] };
}

- (NSDictionary *)remoteSet:(NSDictionary *)b {
    NSMutableDictionary *r = [[NSDictionary dictionaryWithContentsOfFile:SZ_REMOTE_PATH] mutableCopy] ?: [NSMutableDictionary dictionary];
    BOOL newCode = SZBool(b[@"newCode"], NO);
    if (b[@"enabled"]) {
        r[@"enabled"] = @(SZBool(b[@"enabled"], NO));
        if (SZBool(b[@"enabled"], NO) && [r[@"device"] length] != 8) newCode = YES;
    }
    if ([b[@"server"] isKindOfClass:[NSString class]]) {
        NSString *srv = [b[@"server"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (srv.length && ![srv hasPrefix:@"https://"]) return SZFail(400, @"Adres serwera musi zaczynać się od https://");
        if (srv.length) r[@"server"] = srv; else [r removeObjectForKey:@"server"];
    }
    if (newCode) {
        // 8 znaków bez mylących I, O, 0, 1 i tajny token iPada (alfabety 32 i 16 znaków: maska bitowa zamiast dzielenia).
        NSString *a32 = @"ABCDEFGHJKLMNPQRSTUVWXYZ23456789", *a16 = @"0123456789abcdef";
        uint8_t bytes[72];
        if (SecRandomCopyBytes(kSecRandomDefault, sizeof(bytes), bytes) != 0) arc4random_buf(bytes, sizeof(bytes));
        NSMutableString *dev = [NSMutableString string], *tok = [NSMutableString string];
        for (int i = 0; i < 8; i++) [dev appendString:[a32 substringWithRange:NSMakeRange(bytes[i] & 31, 1)]];
        for (int i = 0; i < 64; i++) [tok appendString:[a16 substringWithRange:NSMakeRange(bytes[8 + i] & 15, 1)]];
        r[@"device"] = dev;
        r[@"token"] = tok;
        [[NSFileManager defaultManager] removeItemAtPath:SZ_REMOTE_STATUS_PATH error:NULL];
    }
    [r writeToFile:SZ_REMOTE_PATH atomically:YES];
    SZNotify(); // SpringBoard zsynchronizuje się za kilka sekund
    return @{ @"ok": @YES };
}

- (NSDictionary *)devpassSet:(NSDictionary *)b {
    NSMutableDictionary *cfg = SZReadConfig();
    NSString *pass = [b[@"passcode"] isKindOfClass:[NSString class]] ? b[@"passcode"] : @"";
    NSString *adminPin = [b[@"adminPin"] isKindOfClass:[NSString class]] ? b[@"adminPin"] : @"";
    NSString *modeHash = SZAdminModeHash(cfg);
    if (pass.length < 4) return SZFail(400, @"Wpisz kod blokady iPada.");
    if (!modeHash || ![SZHashPIN(adminPin) isEqualToString:modeHash])
        return SZFail(403, [cfg[@"pins"][@"mode"] length] ? @"Błędny kod trybu admina." : @"Błędny kod admina (poziom 3).");
    if ([pass isEqualToString:adminPin]) return SZFail(400, @"Kod admina musi być inny niż kod blokady iPada.");
    if (!SZStoreDevicePasscode(pass, adminPin, modeHash)) return SZFail(500, @"Nie udało się zapisać.");
    return @{ @"ok": @YES };
}

@end

@implementation SZAppDelegate {
    SZWebController *_web;
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    _web = [SZWebController new];
    self.window.rootViewController = _web;
    [self.window makeKeyAndVisible];
    return YES;
}

// Po wyjściu z aplikacji trzeba znowu podać kod admina.
- (void)applicationDidEnterBackground:(UIApplication *)application {
    [_web lock];
}

@end
