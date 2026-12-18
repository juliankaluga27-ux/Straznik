// Strażnik – aplikacja na iPadzie. Interfejs to ta sama strona co panel w sieci (index.html),
// a ten plik to most: zamiast serwera czyta i zapisuje lokalne ustawienia Strażnika.
#import "SZAppDelegate.h"
#import <WebKit/WebKit.h>
#import <dlfcn.h>
#import <unistd.h>
#import "../SZShared.h"

@interface NSObject (SZSpeech)
+ (id)speechUtteranceWithString:(NSString *)s;
+ (id)voiceWithLanguage:(NSString *)lang;
- (void)setVoice:(id)v;
- (void)setRate:(float)r;
- (void)speakUtterance:(id)u;
- (BOOL)isSpeaking;
- (BOOL)stopSpeakingAtBoundary:(NSInteger)b;
@end

static NSString *SZJSON(id obj) {
    NSData *d = [NSJSONSerialization isValidJSONObject:obj] ? [NSJSONSerialization dataWithJSONObject:obj options:0 error:NULL] : nil;
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"{\"ok\":false,\"error\":\"Błąd danych.\"}";
}

static NSDictionary *SZFail(NSInteger status, NSString *msg) { return @{ @"ok": @NO, @"error": msg, @"_status": @(status) }; }

static NSMutableDictionary *SZReadConfig(void) {
    NSData *data = [NSData dataWithContentsOfFile:SZ_CONFIG_PATH];
    id obj = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainersAndLeaves format:NULL error:NULL] : nil;
    NSMutableDictionary *cfg = [obj isKindOfClass:[NSMutableDictionary class]] ? obj : [NSMutableDictionary dictionary];
    SZMigratePeople(cfg); // zapisze się przy najbliższej zmianie
    return cfg;
}

// Zainstalowane pakiety (baza dpkg) i stan zdalnej Cydii zapisany przez SpringBoard – do zakładki Cydia.
static NSArray *SZAppPackages(void) {
    NSString *text = [NSString stringWithContentsOfFile:@"/var/lib/dpkg/status" encoding:NSUTF8StringEncoding error:NULL];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *block in [text componentsSeparatedByString:@"\n\n"]) {
        NSMutableDictionary *f = [NSMutableDictionary dictionary];
        for (NSString *line in [block componentsSeparatedByString:@"\n"]) {
            NSRange r = [line rangeOfString:@": "];
            if (r.location == NSNotFound || [line hasPrefix:@" "]) continue;
            f[[line substringToIndex:r.location]] = [line substringFromIndex:r.location + 2];
        }
        NSString *st = f[@"Status"];
        if (!f[@"Package"] || ![st hasPrefix:@"install"] || ![st hasSuffix:@" installed"]) continue;
        [out addObject:@{ @"id": f[@"Package"], @"name": f[@"Name"] ?: f[@"Package"], @"version": f[@"Version"] ?: @"", @"section": f[@"Section"] ?: @"" }];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"name"] caseInsensitiveCompare:b[@"name"]]; }];
    return out;
}
static NSDictionary *SZAppCydiaState(void) {
    NSDictionary *c = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.cydia.plist"] ?: @{};
    NSMutableDictionary *o = [NSMutableDictionary dictionary];
    for (NSString *k in @[@"results", @"upgradable", @"aptAt", @"autoAt"]) if (c[k]) o[k] = c[k];
    o[@"helper"] = @(access("/usr/libexec/straznik/szhelper", X_OK) == 0);
    o[@"apt"] = @(access("/usr/bin/apt-get", X_OK) == 0);
    return o;
}

static NSMutableDictionary *SZMut(NSMutableDictionary *parent, NSString *key) {
    id v = parent[key];
    NSMutableDictionary *m = [v isKindOfClass:[NSDictionary class]] ? [v mutableCopy] : [NSMutableDictionary dictionary];
    parent[key] = m;
    return m;
}

static NSDictionary *SZTodayUsage(void) {
    NSDictionary *u = [NSDictionary dictionaryWithContentsOfFile:SZ_USAGE_PATH];
    return [u[@"day"] isEqual:SZToday()] ? u : @{};
}

// Uprawnienia opiekuna ustawione przez admina i ile minut może jeszcze dziś dodać (tak samo jak na serwerze).
static NSDictionary *SZGuardianPerms(NSDictionary *cfg, NSString *gpid) {
    NSDictionary *lv = [cfg[@"levels"][@"2"] isKindOfClass:[NSDictionary class]] ? cfg[@"levels"][@"2"] : @{};
    NSInteger max = MAX(0, SZInt(SZPersonRule(cfg, gpid, 2)[@"maxExtend"], 0));
    NSDictionary *b = cfg[@"bonus"];
    NSInteger usedCfg = ([b isKindOfClass:[NSDictionary class]] && [b[@"day"] isEqual:SZToday()]) ? SZInt(b[@"by"][gpid], 0) : 0;
    NSInteger usedPad = SZInt(SZTodayUsage()[@"extended"][gpid], 0);
    return @{ @"canExtend": @(SZBool(lv[@"canExtend"], NO)), @"maxExtend": @(max), @"quotaLeft": @(MAX(0, max - usedCfg - usedPad)),
              @"canHours": @(SZBool(lv[@"canHours"], NO)), @"canSetHours": @(SZBool(lv[@"canSetHours"], NO)),
              @"canRequest": @(SZBool(lv[@"canRequest"], YES)),
              @"canReduce": @(SZBool(lv[@"canReduce"], YES)) };
}

static BOOL SZValidHHMM(NSString *v) {
    if (v.length == 0) return YES;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^([01]?\\d|2[0-3]):[0-5]\\d$" options:0 error:NULL];
    return [re numberOfMatchesInString:v options:0 range:NSMakeRange(0, v.length)] == 1;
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
@property (nonatomic, copy) NSString *gpid; // zalogowany opiekun (nil = admin)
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
    if ([action isEqualToString:@"speak"]) { [self speak:[b[@"text"] isKindOfClass:[NSString class]] ? b[@"text"] : SZFactOfDay()]; return @{ @"ok": @YES }; }
    if ([action isEqualToString:@"lock"]) { self.authed = NO; self.gpid = nil; return @{ @"ok": @YES }; }
    if (!self.authed) return SZFail(401, @"Wpisz swój kod.");
    if (self.gpid) {
        // Opiekun: tylko jego akcje, sprawdzane tutaj, nie w stronie.
        if ([action isEqualToString:@"gget"]) return [self guardianGet];
        if ([@[@"gaddtime", @"gsethours", @"grequest", @"gdecide", @"gadjust", @"gdayblock"] containsObject:action]) return [self guardianApply:action body:b];
        return SZFail(403, @"Tego może dokonać tylko admin.");
    }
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

// Ciekawostka dnia na głos (synteza mowy iOS, głos polski). Drugie stuknięcie zatrzymuje.
- (void)speak:(NSString *)text {
    dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
    Class Synth = NSClassFromString(@"AVSpeechSynthesizer"), Utt = NSClassFromString(@"AVSpeechUtterance"), Voice = NSClassFromString(@"AVSpeechSynthesisVoice");
    if (!Synth || !Utt) return;
    static id synth;
    if (!synth) synth = [Synth new];
    if ([synth isSpeaking]) { [synth stopSpeakingAtBoundary:0]; return; }
    id u = [Utt speechUtteranceWithString:text];
    id voice = [Voice voiceWithLanguage:@"pl-PL"];
    if (voice) [u setVoice:voice];
    [u setRate:0.45f];
    [synth speakUtterance:u];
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
    if (SZAdminModeActive()) { self.authed = YES; self.gpid = nil; return @{ @"ok": @YES, @"role": @"admin" }; }
    if (pin.length == 0) return SZFail(401, @"");
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now < self.lockUntil) return SZFail(429, [NSString stringWithFormat:@"Za dużo prób. Spróbuj za %d s.", (int)(self.lockUntil - now) + 1]);
    if (SZIsEggCode(cfg, pin)) { // easter egg: kod-niespodzianka = admin
        self.fails = 0; self.authed = YES; self.gpid = nil;
        return @{ @"ok": @YES, @"role": @"admin", @"egg": @YES };
    }
    NSString *h = SZHashPIN(pin);
    NSString *mode = cfg[@"pins"][@"mode"];
    if ([h isEqualToString:admin] || ([mode isKindOfClass:[NSString class]] && [h isEqualToString:mode])) {
        self.fails = 0;
        self.authed = YES;
        self.gpid = nil;
        return @{ @"ok": @YES, @"role": @"admin" };
    }
    NSDictionary *who = SZPersonForPIN(cfg, pin);
    if (SZInt(who[@"rank"], 0) == 2) {
        self.fails = 0;
        self.authed = YES;
        self.gpid = who[@"id"];
        return @{ @"ok": @YES, @"role": @"guardian" };
    }
    if (++self.fails >= 5) { self.fails = 0; self.lockUntil = now + 60; }
    return SZFail(403, @"Błędny kod.");
}

- (NSDictionary *)get {
    NSMutableDictionary *cfg = SZReadConfig();
    NSDictionary *pins = [cfg[@"pins"] isKindOfClass:[NSDictionary class]] ? cfg[@"pins"] : @{};
    NSMutableDictionary *pub = [cfg mutableCopy];
    [pub removeObjectForKey:@"pins"];
    pub[@"pinsSet"] = @{ @"3": @([pins[@"3"] length] > 0), @"mode": @([pins[@"mode"] length] > 0) };
    NSMutableDictionary *people = [NSMutableDictionary dictionary];
    for (NSString *pid in cfg[@"people"]) {
        NSMutableDictionary *p = [cfg[@"people"][pid] mutableCopy];
        if (![p isKindOfClass:[NSMutableDictionary class]]) continue;
        p[@"pinSet"] = @([p[@"pin"] length] > 0);
        [p removeObjectForKey:@"pin"];
        people[pid] = p;
    }
    pub[@"people"] = people;
    NSMutableDictionary *otps = [NSMutableDictionary dictionary];
    NSDictionary *allOtp = [cfg[@"otp"] isKindOfClass:[NSDictionary class]] ? cfg[@"otp"] : @{};
    for (NSString *oid in allOtp) {
        NSMutableDictionary *o = [allOtp[oid] isKindOfClass:[NSDictionary class]] ? [allOtp[oid] mutableCopy] : nil;
        if (!o) continue;
        [o removeObjectForKey:@"pin"];
        otps[oid] = o;
    }
    pub[@"otp"] = otps;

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
              @"adminMode": @(SZAdminModeActive()), @"remote": rm, @"role": @"admin",
              @"history": [NSDictionary dictionaryWithContentsOfFile:SZ_HISTORY_PATH] ?: @{},
              @"packages": SZAppPackages(), @"cydia": SZNormalize(SZAppCydiaState()),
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
    [pins removeObjectForKey:@"1"]; [pins removeObjectForKey:@"2"];
    // Osoby: kody zostają ze starych ustawień, chyba że newPins zmienia "p:<id>".
    NSMutableDictionary *people = [NSMutableDictionary dictionary];
    NSDictionary *inPeople = [cfg[@"people"] isKindOfClass:[NSDictionary class]] ? cfg[@"people"] : @{};
    for (NSString *pid in inPeople) {
        NSMutableDictionary *p = [inPeople[pid] isKindOfClass:[NSDictionary class]] ? [inPeople[pid] mutableCopy] : nil;
        if (!p || pid.length == 0 || pid.length > 16) continue;
        [p removeObjectForKey:@"pinSet"]; [p removeObjectForKey:@"pin"];
        p[@"rank"] = @(SZInt(p[@"rank"], 1) == 2 ? 2 : 1);
        NSString *oldPin = cur[@"people"][pid][@"pin"];
        if ([oldPin isKindOfClass:[NSString class]] && oldPin.length) p[@"pin"] = oldPin;
        people[pid] = p;
    }
    // Kody jednorazowe: kod (hash) zostaje ze starych ustawień, nowy przychodzi jako "o:<id>".
    NSMutableDictionary *otps = [NSMutableDictionary dictionary];
    NSDictionary *inOtp = [cfg[@"otp"] isKindOfClass:[NSDictionary class]] ? cfg[@"otp"] : @{};
    for (NSString *oid in inOtp) {
        NSMutableDictionary *o = [inOtp[oid] isKindOfClass:[NSDictionary class]] ? [inOtp[oid] mutableCopy] : nil;
        if (!o || oid.length == 0 || oid.length > 16) continue;
        [o removeObjectForKey:@"pin"];
        NSString *oldPin = cur[@"otp"][oid][@"pin"];
        if ([oldPin isKindOfClass:[NSString class]] && oldPin.length) o[@"pin"] = oldPin;
        // „Użyty” i licznik użyć ustawia tylko iPad – panel ich nie cofa.
        if (SZBool(cur[@"otp"][oid][@"used"], NO)) o[@"used"] = @YES;
        if (cur[@"otp"][oid][@"uses"]) o[@"uses"] = cur[@"otp"][oid][@"uses"];
        o[@"level"] = @(SZInt(o[@"level"], 1) == 2 ? 2 : 1);
        otps[oid] = o;
    }
    NSDictionary *np = [b[@"newPins"] isKindOfClass:[NSDictionary class]] ? b[@"newPins"] : @{};
    for (NSString *key in np) {
        NSString *pin = [np[key] isKindOfClass:[NSString class]] ? np[key] : @"";
        if (pin.length && !SZValidPIN(pin)) return SZFail(400, @"Kod musi mieć od 4 do 8 cyfr.");
        if ([key isEqualToString:@"3"] || [key isEqualToString:@"mode"]) {
            if (pin.length == 0) {
                if ([key isEqualToString:@"3"]) return SZFail(400, @"Kodu admina nie można usunąć.");
                [pins removeObjectForKey:key];
            } else pins[key] = SZHashPIN(pin);
        } else if ([key hasPrefix:@"p:"] && people[[key substringFromIndex:2]]) {
            NSMutableDictionary *p = people[[key substringFromIndex:2]];
            if (pin.length == 0) [p removeObjectForKey:@"pin"]; else p[@"pin"] = SZHashPIN(pin);
        } else if ([key hasPrefix:@"o:"] && otps[[key substringFromIndex:2]] && pin.length) {
            otps[[key substringFromIndex:2]][@"pin"] = SZHashPIN(pin);
        }
    }
    // Kody bez kodu albo przeterminowane ponad dobę – usuń.
    double nowUnix = [[NSDate date] timeIntervalSince1970];
    for (NSString *oid in [otps allKeys]) {
        double until = [otps[oid][@"until"] respondsToSelector:@selector(doubleValue)] ? [otps[oid][@"until"] doubleValue] : 0;
        if (![otps[oid][@"pin"] length] || (until > 0 && until < nowUnix - 86400)) [otps removeObjectForKey:oid];
    }
    cfg[@"otp"] = otps;
    NSMutableArray *vals = [[pins allValues] mutableCopy];
    for (NSString *pid in people) if ([people[pid][@"pin"] length]) [vals addObject:people[pid][@"pin"]];
    if ([NSSet setWithArray:vals].count != vals.count) return SZFail(400, @"Każdy kod musi być inny.");
    cfg[@"pins"] = pins;
    cfg[@"people"] = people;
    cfg[@"rev"] = cur[@"rev"] ?: @0;
    if (!SZWriteConfig(cfg)) return SZFail(500, @"Nie udało się zapisać ustawień.");
    return @{ @"ok": @YES, @"rev": cfg[@"rev"] };
}

#pragma mark Opiekun

- (NSDictionary *)guardianGet {
    NSMutableDictionary *cfg = SZReadConfig();
    NSMutableDictionary *children = [NSMutableDictionary dictionary];
    NSArray *keep = @[@"name", @"from", @"to", @"limit", @"limit1", @"limit2", @"limit3", @"limit4", @"limit5", @"limit6", @"limit7", @"limitWe", @"fromWe", @"toWe", @"birthday"];
    for (NSString *pid in cfg[@"people"]) {
        NSDictionary *p = cfg[@"people"][pid];
        if (SZInt(p[@"rank"], 1) != 1) continue;
        NSMutableDictionary *c = [NSMutableDictionary dictionary];
        for (NSString *k in keep) if (p[k]) c[k] = p[k];
        children[pid] = c;
    }
    NSMutableDictionary *mine = [NSMutableDictionary dictionary];
    NSDictionary *reqs = [cfg[@"requests"] isKindOfClass:[NSDictionary class]] ? cfg[@"requests"] : @{};
    for (NSString *rid in reqs) {
        NSDictionary *r = reqs[rid];
        if ([r[@"by"] isEqual:self.gpid] || (SZBool(r[@"child"], NO) && [r[@"to"] isEqual:@"guardians"])) mine[rid] = r;
    }
    NSDictionary *l1 = [cfg[@"levels"][@"1"] isKindOfClass:[NSDictionary class]] ? cfg[@"levels"][@"1"] : @{};
    NSMutableDictionary *lv1 = [l1 mutableCopy]; if (!lv1[@"name"]) lv1[@"name"] = @"Dziecko";
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent() + kCFAbsoluteTimeIntervalSince1970;
    return @{ @"ok": @YES, @"role": @"guardian",
              @"me": @{ @"pid": self.gpid, @"name": SZPersonName(cfg, self.gpid) },
              @"perms": SZGuardianPerms(cfg, self.gpid),
              @"config": @{ @"levels": @{ @"1": lv1, @"2": @{ @"name": SZLevelName(cfg, 2) } }, @"people": children,
                            @"apps": cfg[@"apps"] ?: @{}, @"defaultLevel": cfg[@"defaultLevel"] ?: @0, @"bonus": cfg[@"bonus"] ?: @{},
                            @"birthdayMinutes": cfg[@"birthdayMinutes"] ?: @30, @"dayBlock": cfg[@"dayBlock"] ?: @{} },
              @"requests": mine, @"usage": SZNormalize(SZTodayUsage()),
              @"apps": [NSArray arrayWithContentsOfFile:SZ_APPS_PATH] ?: @[],
              @"history": [NSDictionary dictionaryWithContentsOfFile:SZ_HISTORY_PATH] ?: @{},
              @"device": @{ @"name": @"Ten iPad", @"seen": @((long)now), @"now": @((long)now) } };
}

- (NSDictionary *)guardianApply:(NSString *)action body:(NSDictionary *)b {
    NSMutableDictionary *cfg = SZReadConfig();
    NSDictionary *perms = SZGuardianPerms(cfg, self.gpid);
    NSMutableDictionary *people = SZMut(cfg, @"people");
    NSString *msg = @"Zapisano.";
    if ([action isEqualToString:@"gaddtime"]) {
        if (!SZBool(perms[@"canExtend"], NO)) return SZFail(403, @"Admin nie pozwolił Ci dodawać czasu.");
        NSInteger m = SZInt(b[@"minutes"], 0);
        if (m <= 0) return SZFail(400, @"Podaj liczbę minut.");
        if (m > SZInt(perms[@"quotaLeft"], 0)) return SZFail(400, [NSString stringWithFormat:@"Możesz dziś dodać jeszcze %ld min.", (long)SZInt(perms[@"quotaLeft"], 0)]);
        NSMutableDictionary *bonus = SZMut(cfg, @"bonus");
        if (![bonus[@"day"] isEqual:SZToday()]) { [bonus removeAllObjects]; bonus[@"day"] = SZToday(); }
        if ([b[@"target"] isEqual:@"app"]) {
            NSString *bid = [b[@"bid"] isKindOfClass:[NSString class]] ? b[@"bid"] : @"";
            if (!bid.length) return SZFail(400, @"Brak aplikacji.");
            NSMutableDictionary *apps = SZMut(bonus, @"apps");
            apps[bid] = @(SZInt(apps[bid], 0) + m);
            msg = [NSString stringWithFormat:@"+%ld min dla aplikacji", (long)m];
        } else {
            NSString *pid = [b[@"pid"] isKindOfClass:[NSString class]] ? b[@"pid"] : @"";
            if (SZInt(people[pid][@"rank"], 0) != 1) return SZFail(400, @"Nie ma takiego dziecka.");
            NSMutableDictionary *pp = SZMut(bonus, @"people");
            pp[pid] = @(SZInt(pp[pid], 0) + m);
            msg = [NSString stringWithFormat:@"+%ld min dla: %@", (long)m, SZPersonName(cfg, pid)];
        }
        NSMutableDictionary *by = SZMut(bonus, @"by");
        by[self.gpid] = @(SZInt(by[self.gpid], 0) + m);
    } else if ([action isEqualToString:@"gadjust"] || [action isEqualToString:@"gdayblock"]) {
        // −5 min i blokada dziecka na dziś (nie zużywa limitu dodawania czasu).
        if (!SZBool(perms[@"canReduce"], YES)) return SZFail(403, @"Admin nie pozwolił Ci odejmować czasu ani blokować.");
        NSString *pid = [b[@"pid"] isKindOfClass:[NSString class]] ? b[@"pid"] : @"";
        if (SZInt(people[pid][@"rank"], 0) != 1) return SZFail(400, @"Nie ma takiego dziecka.");
        if ([action isEqualToString:@"gadjust"]) {
            NSInteger m = SZInt(b[@"minutes"], 0);
            if (m >= 0 || m < -120) return SZFail(400, @"Można odjąć od 1 do 120 minut.");
            NSMutableDictionary *bonus = SZMut(cfg, @"bonus");
            if (![bonus[@"day"] isEqual:SZToday()]) { [bonus removeAllObjects]; bonus[@"day"] = SZToday(); }
            NSMutableDictionary *pp = SZMut(bonus, @"people");
            pp[pid] = @(SZInt(pp[pid], 0) + m);
            msg = [NSString stringWithFormat:@"%ld min dla: %@", (long)m, SZPersonName(cfg, pid)];
        } else {
            NSMutableDictionary *blk = SZMut(cfg, @"dayBlock");
            if (![blk[@"day"] isEqual:SZToday()]) { [blk removeAllObjects]; blk[@"day"] = SZToday(); }
            NSMutableDictionary *pp = SZMut(blk, @"people");
            BOOL on = SZBool(b[@"on"], NO);
            if (on) pp[pid] = @{ @"by": SZPersonName(cfg, self.gpid), @"at": @(floor([[NSDate date] timeIntervalSince1970])) };
            else [pp removeObjectForKey:pid];
            msg = [NSString stringWithFormat:@"%@%@", on ? @"⛔ Zablokowano na dziś: " : @"Zdjęto blokadę: ", SZPersonName(cfg, pid)];
        }
    } else if ([action isEqualToString:@"gsethours"]) {
        if (!SZBool(perms[@"canSetHours"], NO)) return SZFail(403, @"Admin nie pozwolił Ci zmieniać godzin.");
        NSString *pid = [b[@"pid"] isKindOfClass:[NSString class]] ? b[@"pid"] : @"";
        if (SZInt(people[pid][@"rank"], 0) != 1) return SZFail(400, @"Nie ma takiego dziecka.");
        NSString *from = [b[@"from"] isKindOfClass:[NSString class]] ? b[@"from"] : @"", *to = [b[@"to"] isKindOfClass:[NSString class]] ? b[@"to"] : @"";
        if (!SZValidHHMM(from) || !SZValidHHMM(to)) return SZFail(400, @"Godzina ma format GG:MM, np. 07:30.");
        NSMutableDictionary *child = [people[pid] mutableCopy];
        if (from.length) child[@"from"] = from; else [child removeObjectForKey:@"from"];
        if (to.length) child[@"to"] = to; else [child removeObjectForKey:@"to"];
        people[pid] = child;
        msg = [NSString stringWithFormat:@"Godziny zapisane: %@", SZPersonName(cfg, pid)];
    } else if ([action isEqualToString:@"gdecide"]) {
        // Prośba dziecka do opiekunów: spełnij w swoim limicie, odrzuć albo przekaż adminowi.
        NSString *rid = [b[@"id"] isKindOfClass:[NSString class]] ? b[@"id"] : @"";
        NSMutableDictionary *reqs = SZMut(cfg, @"requests");
        NSMutableDictionary *r = [reqs[rid] isKindOfClass:[NSDictionary class]] ? [reqs[rid] mutableCopy] : nil;
        if (!r || !SZBool(r[@"child"], NO) || ![r[@"to"] isEqual:@"guardians"] || ![r[@"status"] isEqual:@"new"]) return SZFail(400, @"Tej prośby nie można już zmienić.");
        NSString *decision = [b[@"decision"] isKindOfClass:[NSString class]] ? b[@"decision"] : @"";
        if ([decision isEqualToString:@"approve"]) {
            if (![r[@"kind"] isEqual:@"time"]) return SZFail(400, @"O dostępie do aplikacji decyduje admin – przekaż mu prośbę.");
            if (!SZBool(perms[@"canExtend"], NO)) return SZFail(403, @"Admin nie pozwolił Ci dodawać czasu.");
            NSInteger m = SZInt(r[@"minutes"], 0);
            if (m > SZInt(perms[@"quotaLeft"], 0)) return SZFail(400, [NSString stringWithFormat:@"Możesz dziś dodać jeszcze %ld min.", (long)SZInt(perms[@"quotaLeft"], 0)]);
            NSMutableDictionary *bonus = SZMut(cfg, @"bonus");
            if (![bonus[@"day"] isEqual:SZToday()]) { [bonus removeAllObjects]; bonus[@"day"] = SZToday(); }
            NSString *pid = [r[@"pid"] isKindOfClass:[NSString class]] ? r[@"pid"] : r[@"by"];
            NSMutableDictionary *pp = SZMut(bonus, @"people"); pp[pid] = @(SZInt(pp[pid], 0) + m);
            if ([r[@"bid"] isKindOfClass:[NSString class]]) {
                NSString *k = [NSString stringWithFormat:@"%@|%@", pid, r[@"bid"]];
                NSMutableDictionary *pa = SZMut(bonus, @"papps"); pa[k] = @(SZInt(pa[k], 0) + m);
            }
            NSMutableDictionary *by = SZMut(bonus, @"by"); by[self.gpid] = @(SZInt(by[self.gpid], 0) + m);
            r[@"status"] = @"approved";
            msg = [NSString stringWithFormat:@"Dodano %ld min dla: %@", (long)m, r[@"byName"] ?: @"dziecka"];
        } else if ([decision isEqualToString:@"forward"]) {
            r[@"to"] = @"admin"; r[@"forwardedBy"] = SZPersonName(cfg, self.gpid);
            msg = @"Przekazano adminowi.";
        } else {
            r[@"status"] = @"rejected";
            msg = @"Odrzucono.";
        }
        r[@"decidedBy"] = SZPersonName(cfg, self.gpid);
        r[@"decided"] = @((long)(CFAbsoluteTimeGetCurrent() + kCFAbsoluteTimeIntervalSince1970));
        reqs[rid] = r;
    } else {
        if (!SZBool(perms[@"canRequest"], YES)) return SZFail(403, @"Admin wyłączył prośby.");
        NSString *kind = [@[@"level", @"time", @"other"] containsObject:b[@"kind"]] ? b[@"kind"] : @"other";
        NSMutableDictionary *r = [@{ @"by": self.gpid, @"byName": SZPersonName(cfg, self.gpid), @"kind": kind, @"status": @"new",
                                     @"at": @((long)(CFAbsoluteTimeGetCurrent() + kCFAbsoluteTimeIntervalSince1970)) } mutableCopy];
        if ([b[@"bid"] isKindOfClass:[NSString class]]) r[@"bid"] = b[@"bid"];
        if ([b[@"note"] isKindOfClass:[NSString class]]) r[@"note"] = [b[@"note"] length] > 300 ? [b[@"note"] substringToIndex:300] : b[@"note"];
        if ([kind isEqualToString:@"level"]) r[@"level"] = @(MAX(0, MIN(3, SZInt(b[@"level"], 0))));
        if ([kind isEqualToString:@"time"]) { r[@"minutes"] = @(MAX(1, MIN(600, SZInt(b[@"minutes"], 15)))); if ([b[@"pid"] isKindOfClass:[NSString class]]) r[@"pid"] = b[@"pid"]; }
        NSMutableDictionary *reqs = SZMut(cfg, @"requests");
        reqs[[NSString stringWithFormat:@"r%08x", arc4random()]] = r;
        msg = @"Prośba zapisana. Admin dostanie ją mailem przy najbliższej synchronizacji iPada.";
    }
    if (!SZWriteConfig(cfg)) return SZFail(500, @"Nie udało się zapisać.");
    return @{ @"ok": @YES, @"msg": msg };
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
