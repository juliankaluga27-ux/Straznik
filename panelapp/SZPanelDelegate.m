// Strażnik Panel – aplikacja na telefon admina lub opiekuna.
// Otwiera zdalny panel (multiplicatingkid.pl/guarder) na pełnym ekranie,
// pamięta logowanie (ciasteczka), ma ekran błędu i zmianę adresu serwera.
// Od 1.18: zdjęcia i nagrania na czacie oraz powiadomienia (SZNotify).
#import "SZPanelDelegate.h"
#import "SZNotify.h"
#import <WebKit/WebKit.h>
#import <SafariServices/SafariServices.h>

static NSString *const kDefaultServer = @"https://multiplicatingkid.pl/guarder/";
static NSString *const kServerKey = @"server";

@interface SZPanelController : UIViewController <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler>
@property (strong) WKWebView *web;
@property (strong) UIView *errorView;
@property (strong) UILabel *errorLabel;
@property (strong) UIActivityIndicatorView *spinner;
@property (copy) NSString *go;     // powiadomienie stuknięte, zanim panel się wczytał
@property BOOL loaded;
@end

@implementation SZPanelController

+ (NSString *)server {
    NSString *s = [[NSUserDefaults standardUserDefaults] stringForKey:kServerKey];
    return s.length ? s : kDefaultServer;
}

+ (NSString *)normalize:(NSString *)s {
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!s.length) return nil;
    if (![s.lowercaseString hasPrefix:@"http://"] && ![s.lowercaseString hasPrefix:@"https://"]) s = [@"https://" stringByAppendingString:s];
    if (![s hasSuffix:@"/"] && ![s.lowercaseString hasSuffix:@".html"] && ![s.lowercaseString hasSuffix:@".php"]) s = [s stringByAppendingString:@"/"];
    NSURL *u = [NSURL URLWithString:s];
    return u.host.length ? s : nil;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.07 green:0.10 blue:0.16 alpha:1];

    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.websiteDataStore = [WKWebsiteDataStore defaultDataStore]; // zostaje zalogowany
    cfg.allowsInlineMediaPlayback = YES;
    cfg.applicationNameForUserAgent = [@"StraznikPanel/" stringByAppendingString:NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"1"];
    [cfg.userContentController addScriptMessageHandler:self name:@"szPanel"];
    [self inject:cfg.userContentController];
    __weak SZPanelController *me = self;
    SZNotify *nt = SZNotify.shared;
    nt.changed = ^{ [me inject:me.web.configuration.userContentController]; };
    nt.api = ^{ return [NSURL URLWithString:@"api.php" relativeToURL:[NSURL URLWithString:[SZPanelController server]]].absoluteURL; };
    nt.open = ^(NSString *go) { [me openGo:go]; };
    self.web = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:cfg];
    self.web.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.web.navigationDelegate = self;
    self.web.UIDelegate = self;
    self.web.opaque = NO;
    self.web.backgroundColor = UIColor.clearColor;
    self.web.allowsBackForwardNavigationGestures = YES;
    self.web.customUserAgent = nil;
    [self.view addSubview:self.web];

    UIRefreshControl *rc = [UIRefreshControl new];
    rc.tintColor = UIColor.whiteColor;
    [rc addTarget:self action:@selector(pulled:) forControlEvents:UIControlEventValueChanged];
    self.web.scrollView.refreshControl = rc;

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    self.spinner.color = UIColor.whiteColor;
    self.spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.spinner];
    [NSLayoutConstraint activateConstraints:@[[self.spinner.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
                                              [self.spinner.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor]]];
    [self buildErrorView];

    // Przytrzymaj trzema palcami = zmiana adresu serwera
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(threeFinger:)];
    lp.numberOfTouchesRequired = 3;
    [self.view addGestureRecognizer:lp];

    [self load];
}

// Panel dowiaduje się, że działa w aplikacji (window.SZ_APP); prosi o resztę przez webkit.messageHandlers.szPanel.
- (void)inject:(WKUserContentController *)uc {
    NSDictionary *d = @{@"v": NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"", @"token": SZNotify.shared.token, @"on": @(SZNotify.shared.on)};
    NSString *j = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:d options:0 error:nil] encoding:NSUTF8StringEncoding];
    [uc removeAllUserScripts];
    [uc addUserScript:[[WKUserScript alloc] initWithSource:[NSString stringWithFormat:@"window.SZ_APP=%@;", j] injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
}

- (void)userContentController:(WKUserContentController *)uc didReceiveScriptMessage:(WKScriptMessage *)m {
    NSURL *base = [NSURL URLWithString:[SZPanelController server]];
    if (!m.frameInfo.isMainFrame || ![m.frameInfo.securityOrigin.host.lowercaseString isEqualToString:base.host.lowercaseString]) return;
    NSString *op = [m.body isKindOfClass:NSDictionary.class] ? m.body[@"op"] : nil;
    if ([op isEqual:@"ask"]) [SZNotify.shared ask:^(BOOL ok) {
        [self.web evaluateJavaScript:[NSString stringWithFormat:@"window.szAppAsked&&szAppAsked(%@)", ok ? @"true" : @"false"] completionHandler:nil];
    }];
    else if ([op isEqual:@"on"]) SZNotify.shared.on = YES;
    else if ([op isEqual:@"off"]) SZNotify.shared.on = NO;
    else if ([op isEqual:@"poll"]) [SZNotify.shared pollTest];
}

- (void)openGo:(NSString *)go {
    if (!self.loaded) { self.go = go; return; }
    NSString *j = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:@[go] options:0 error:nil] encoding:NSUTF8StringEncoding];
    [self.web evaluateJavaScript:[NSString stringWithFormat:@"window.szGo&&szGo(%@[0])", j] completionHandler:nil];
}

- (UIStatusBarStyle)preferredStatusBarStyle { return UIStatusBarStyleLightContent; }

- (void)buildErrorView {
    UIStackView *st = [UIStackView new];
    st.axis = UILayoutConstraintAxisVertical;
    st.spacing = 14;
    st.alignment = UIStackViewAlignmentCenter;
    st.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *icon = [UILabel new];
    icon.text = @"🛡️";
    icon.font = [UIFont systemFontOfSize:64];
    UILabel *title = [UILabel new];
    title.text = @"Nie mogę połączyć się z panelem";
    title.font = [UIFont boldSystemFontOfSize:20];
    title.textColor = UIColor.whiteColor;
    title.textAlignment = NSTextAlignmentCenter;
    title.numberOfLines = 0;
    self.errorLabel = [UILabel new];
    self.errorLabel.font = [UIFont systemFontOfSize:15];
    self.errorLabel.textColor = [UIColor colorWithWhite:0.75 alpha:1];
    self.errorLabel.numberOfLines = 0;
    self.errorLabel.textAlignment = NSTextAlignmentCenter;

    UIButton *retry = [self button:@"Spróbuj ponownie" primary:YES action:@selector(load)];
    UIButton *addr = [self button:@"Zmień adres serwera" primary:NO action:@selector(askServer)];
    for (UIView *v in @[icon, title, self.errorLabel, retry, addr]) [st addArrangedSubview:v];

    self.errorView = [UIView new];
    self.errorView.translatesAutoresizingMaskIntoConstraints = NO;
    self.errorView.backgroundColor = self.view.backgroundColor;
    self.errorView.hidden = YES;
    [self.errorView addSubview:st];
    [self.view addSubview:self.errorView];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.errorView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.errorView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.errorView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.errorView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [st.centerYAnchor constraintEqualToAnchor:g.centerYAnchor],
        [st.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:28],
        [st.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-28],
        [retry.widthAnchor constraintEqualToConstant:240], [addr.widthAnchor constraintEqualToConstant:240],
        [retry.heightAnchor constraintEqualToConstant:48], [addr.heightAnchor constraintEqualToConstant:48]]];
}

- (UIButton *)button:(NSString *)t primary:(BOOL)p action:(SEL)a {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:t forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    b.layer.cornerRadius = 12;
    b.backgroundColor = p ? [UIColor colorWithRed:0.20 green:0.55 blue:0.95 alpha:1] : [UIColor colorWithWhite:1 alpha:0.12];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)load {
    self.errorView.hidden = YES;
    [self.spinner startAnimating];
    NSURL *u = [NSURL URLWithString:[SZPanelController server]];
    [self.web loadRequest:[NSURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadRevalidatingCacheData timeoutInterval:20]];
}

- (void)pulled:(UIRefreshControl *)rc {
    if (self.web.URL) [self.web reload]; else [self load];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [rc endRefreshing]; });
}

- (void)threeFinger:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) [self askServer];
}

- (void)askServer {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Adres panelu"
        message:@"Adres, pod którym jest Twój panel Strażnika." preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = [SZPanelController server];
        tf.keyboardType = UIKeyboardTypeURL;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak UIAlertController *wac = ac;
    [ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Domyślny" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:kServerKey];
        [self load];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Zapisz" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *s = [SZPanelController normalize:wac.textFields.firstObject.text];
        if (!s) return;
        [[NSUserDefaults standardUserDefaults] setObject:s forKey:kServerKey];
        [self load];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (BOOL)isPanelURL:(NSURL *)u {
    NSURL *base = [NSURL URLWithString:[SZPanelController server]];
    return [u.host.lowercaseString isEqualToString:base.host.lowercaseString];
}

#pragma mark - WKNavigationDelegate

- (void)webView:(WKWebView *)w decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))h {
    NSURL *u = a.request.URL;
    NSString *sch = u.scheme.lowercaseString;
    if ([sch isEqualToString:@"about"] || [sch isEqualToString:@"blob"] || [sch isEqualToString:@"data"]) { h(WKNavigationActionPolicyAllow); return; }
    if (([sch isEqualToString:@"http"] || [sch isEqualToString:@"https"]) && [self isPanelURL:u]) { h(WKNavigationActionPolicyAllow); return; }
    h(WKNavigationActionPolicyCancel);
    if ([sch isEqualToString:@"http"] || [sch isEqualToString:@"https"]) {
        // Linki na zewnątrz (np. GitHub) – w przeglądarce w aplikacji.
        [self presentViewController:[[SFSafariViewController alloc] initWithURL:u] animated:YES completion:nil];
    } else if ([sch isEqualToString:@"mailto"] || [sch isEqualToString:@"tel"]) {
        [UIApplication.sharedApplication openURL:u options:@{} completionHandler:nil];
    }
}

- (void)webView:(WKWebView *)w didFinishNavigation:(WKNavigation *)n {
    [self.spinner stopAnimating];
    self.loaded = YES;
    if (self.go) { NSString *g = self.go; self.go = nil; [self openGo:g]; }
}

- (void)fail:(NSError *)e {
    [self.spinner stopAnimating];
    if ([e.domain isEqualToString:NSURLErrorDomain] && e.code == NSURLErrorCancelled) return;
    NSString *why = e.localizedDescription ?: @"Nieznany błąd.";
    if ([e.domain isEqualToString:NSURLErrorDomain]) {
        if (e.code == NSURLErrorNotConnectedToInternet) why = @"Brak internetu w telefonie.";
        else if (e.code == NSURLErrorTimedOut) why = @"Serwer nie odpowiada.";
        else if (e.code == NSURLErrorCannotFindHost || e.code == NSURLErrorDNSLookupFailed) why = @"Nie ma takiego serwera – sprawdź adres.";
        else if (e.code <= NSURLErrorSecureConnectionFailed && e.code >= NSURLErrorClientCertificateRequired) why = @"Problem z certyfikatem HTTPS serwera.";
    }
    self.errorLabel.text = [NSString stringWithFormat:@"%@\n\n%@", why, [SZPanelController server]];
    self.errorView.hidden = NO;
}

- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e { [self fail:e]; }
- (void)webView:(WKWebView *)w didFailNavigation:(WKNavigation *)n withError:(NSError *)e { [self fail:e]; }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w { [w reload]; }

#pragma mark - WKUIDelegate (alert/confirm/prompt z panelu)

- (void)webView:(WKWebView *)w runJavaScriptAlertPanelWithMessage:(NSString *)m initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(void))h {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:nil message:m preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { h(); }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)webView:(WKWebView *)w runJavaScriptConfirmPanelWithMessage:(NSString *)m initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(BOOL))h {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:nil message:m preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) { h(NO); }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { h(YES); }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)webView:(WKWebView *)w runJavaScriptTextInputPanelWithPrompt:(NSString *)p defaultText:(NSString *)d initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(NSString *))h {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:nil message:p preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = d; }];
    __weak UIAlertController *wac = ac;
    [ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) { h(nil); }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { h(wac.textFields.firstObject.text); }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (WKWebView *)webView:(WKWebView *)w createWebViewWithConfiguration:(WKWebViewConfiguration *)c forNavigationAction:(WKNavigationAction *)a windowFeatures:(WKWindowFeatures *)f {
    // target=_blank: otwórz w tym samym widoku (panel) albo w Safari (zewnętrzne)
    NSURL *u = a.request.URL;
    if ([self isPanelURL:u] && [u.lastPathComponent isEqualToString:@"media.php"]) [self showMedia:a.request];
    else if ([self isPanelURL:u]) [w loadRequest:a.request];
    else if (u) [self presentViewController:[[SFSafariViewController alloc] initWithURL:u] animated:YES completion:nil];
    return nil;
}

// Zdjęcie z czatu na cały ekran, z przyciskiem „Gotowe”.
- (void)showMedia:(NSURLRequest *)r {
    WKWebViewConfiguration *c = [WKWebViewConfiguration new];
    c.websiteDataStore = self.web.configuration.websiteDataStore; // to samo logowanie
    WKWebView *w = [[WKWebView alloc] initWithFrame:CGRectZero configuration:c];
    w.backgroundColor = UIColor.blackColor; w.opaque = NO;
    UIViewController *vc = [UIViewController new];
    vc.view = w;
    vc.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(closeMedia)];
    [w loadRequest:r];
    [self presentViewController:[[UINavigationController alloc] initWithRootViewController:vc] animated:YES completion:nil];
}
- (void)closeMedia { [self dismissViewControllerAnimated:YES completion:nil]; }

// Mikrofon tylko dla panelu; iPhone i tak osobno pyta o zgodę aplikacji.
- (void)webView:(WKWebView *)w requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)o initiatedByFrame:(WKFrameInfo *)f type:(WKMediaCaptureType)t decisionHandler:(void (^)(WKPermissionDecision))h API_AVAILABLE(ios(15.0)) {
    NSURL *base = [NSURL URLWithString:[SZPanelController server]];
    BOOL ok = f.isMainFrame && t == WKMediaCaptureTypeMicrophone && [o.host.lowercaseString isEqualToString:base.host.lowercaseString];
    h(ok ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
}

@end

@implementation SZPanelDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)opts {
    [SZNotify.shared start];
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [SZPanelController new];
    [self.window makeKeyAndVisible];
    return YES;
}
@end
