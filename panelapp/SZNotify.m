#import "SZNotify.h"
#import <BackgroundTasks/BackgroundTasks.h>
#import <Security/Security.h>

static NSString *const kTask = @"pl.juliankaluga.straznikpanel.odswiez";

@implementation SZNotify {
    NSTimer *_timer;
    NSURLSession *_net;
    BOOL _busy;
    UIBackgroundTaskIdentifier _bg;
}

+ (instancetype)shared { static SZNotify *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [SZNotify new]; }); return s; }

- (instancetype)init {
    if ((self = [super init])) {
        _bg = UIBackgroundTaskInvalid;
        NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        c.timeoutIntervalForRequest = 12;
        _net = [NSURLSession sessionWithConfiguration:c delegate:nil delegateQueue:NSOperationQueue.mainQueue];
    }
    return self;
}

- (NSString *)token {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *t = [d stringForKey:@"notifyToken"];
    if (t.length == 64) return t;
    uint8_t b[32];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof b, b) != errSecSuccess) return @"";
    NSMutableString *m = [NSMutableString string];
    for (int i = 0; i < 32; i++) [m appendFormat:@"%02x", b[i]];
    [d setObject:m forKey:@"notifyToken"];
    return m;
}

- (BOOL)on { return [NSUserDefaults.standardUserDefaults boolForKey:@"notifyOn"]; }
- (void)setOn:(BOOL)on {
    if (on == self.on) return;
    [NSUserDefaults.standardUserDefaults setBool:on forKey:@"notifyOn"];
    if (on) [self timer:30]; else { [_timer invalidate]; _timer = nil; [BGTaskScheduler.sharedScheduler cancelAllTaskRequests]; }
    if (self.changed) self.changed();
}

// Wywołać w didFinishLaunching (tak wymaga BGTaskScheduler).
- (void)start {
    UNUserNotificationCenter.currentNotificationCenter.delegate = self;
    [BGTaskScheduler.sharedScheduler registerForTaskWithIdentifier:kTask usingQueue:dispatch_get_main_queue() launchHandler:^(BGTask *t) {
        [self schedule];
        __block BOOL ended = NO;
        void (^end)(BOOL) = ^(BOOL ok) { if (!ended) { ended = YES; [t setTaskCompletedWithSuccess:ok]; } };
        t.expirationHandler = ^{ dispatch_async(dispatch_get_main_queue(), ^{ end(NO); }); };
        [self fetch:YES done:end];
    }];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(active) name:UIApplicationDidBecomeActiveNotification object:nil];
    [nc addObserver:self selector:@selector(background) name:UIApplicationDidEnterBackgroundNotification object:nil];
}

- (void)ask:(void (^)(BOOL))done {
    [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge
        completionHandler:^(BOOL ok, NSError *e) { dispatch_async(dispatch_get_main_queue(), ^{ done(ok); }); }];
}

- (void)schedule {
    if (!self.on) return;
    BGAppRefreshTaskRequest *r = [[BGAppRefreshTaskRequest alloc] initWithIdentifier:kTask];
    r.earliestBeginDate = [NSDate dateWithTimeIntervalSinceNow:15 * 60];
    [BGTaskScheduler.sharedScheduler submitTaskRequest:r error:nil];
}

- (void)timer:(NSTimeInterval)s {
    [_timer invalidate];
    _timer = [NSTimer scheduledTimerWithTimeInterval:s target:self selector:@selector(tick) userInfo:nil repeats:YES];
}
- (void)tick { [self fetch:UIApplication.sharedApplication.applicationState == UIApplicationStateBackground done:nil]; }

- (void)active {
    [self endBackground];
    UIApplication.sharedApplication.applicationIconBadgeNumber = 0;
    [UNUserNotificationCenter.currentNotificationCenter removeAllDeliveredNotifications];
    if (!self.on) return;
    [self timer:30];
    [self fetch:NO done:nil];
}

- (void)background {
    [_timer invalidate]; _timer = nil;
    if (!self.on) return;
    [self schedule];
    _bg = [UIApplication.sharedApplication beginBackgroundTaskWithExpirationHandler:^{ [self endBackground]; }];
    // Najpierw odbieramy to, co było widać w otwartym panelu, a potem jeszcze ok. 25 s pytamy na bieżąco.
    [self fetch:NO done:^(BOOL ok) { if (self->_bg != UIBackgroundTaskInvalid) [self timer:5]; }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) [self endBackground];
    });
}
- (void)endBackground {
    if (_bg == UIBackgroundTaskInvalid) return;
    [_timer invalidate]; _timer = nil;
    UIBackgroundTaskIdentifier b = _bg; _bg = UIBackgroundTaskInvalid;
    [UIApplication.sharedApplication endBackgroundTask:b];
}

- (void)pollTest {
    for (int i = 1; i <= 4; i++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, i * 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self fetch:NO done:nil]; });
}

// chat = pokaż też wiadomości z czatu (w otwartym panelu widać je od razu, więc wtedy nie).
- (void)fetch:(BOOL)chat done:(void (^)(BOOL))done {
    NSURL *u = self.api ? self.api() : nil;
    if (!self.on || _busy || !u) { if (done) done(NO); return; }
    _busy = YES;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSInteger ack = [d integerForKey:@"notifyAck"];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u];
    r.HTTPMethod = @"POST";
    [r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [r setValue:@"Straznik" forHTTPHeaderField:@"X-Requested-With"];
    r.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"action": @"app_fetch", @"token": self.token, @"ack": @(ack)} options:0 error:nil];
    [[_net dataTaskWithRequest:r completionHandler:^(NSData *data, NSURLResponse *resp, NSError *e) {
        self->_busy = NO;
        NSDictionary *j = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![j isKindOfClass:NSDictionary.class] || ![j[@"ok"] isEqual:@YES] || !self.on) { if (done) done(NO); return; }
        if ([j[@"off"] isEqual:@YES]) { self.on = NO; if (done) done(YES); return; } // wylogowane albo wyłączone na serwerze
        NSArray *items = [j[@"items"] isKindOfClass:NSArray.class] ? j[@"items"] : @[];
        NSInteger last = ack;
        for (NSDictionary *m in items) {
            if (![m isKindOfClass:NSDictionary.class] || ![m[@"id"] isKindOfClass:NSNumber.class]) continue;
            NSInteger n = [m[@"id"] integerValue];
            if (n <= ack) continue;
            last = MAX(last, n);
            if (chat || ![m[@"ev"] isEqual:@"chat"]) [self show:m];
        }
        if (last != ack) [d setInteger:last forKey:@"notifyAck"];
        if (done) done(YES);
    }] resume];
}

- (void)show:(NSDictionary *)m {
    NSString *(^s)(NSString *) = ^(NSString *k) { return [m[k] isKindOfClass:NSString.class] ? (NSString *)m[k] : @""; };
    UNMutableNotificationContent *c = [UNMutableNotificationContent new];
    c.title = s(@"title"); c.body = s(@"body"); c.sound = UNNotificationSound.defaultSound; c.badge = @1;
    c.threadIdentifier = s(@"ev"); c.userInfo = @{@"go": s(@"url")};
    UNNotificationRequest *r = [UNNotificationRequest requestWithIdentifier:[NSString stringWithFormat:@"sz%@", m[@"id"]] content:c trigger:nil];
    [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:r withCompletionHandler:nil];
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)c willPresentNotification:(UNNotification *)n withCompletionHandler:(void (^)(UNNotificationPresentationOptions))h {
    h(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound);
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)c didReceiveNotificationResponse:(UNNotificationResponse *)r withCompletionHandler:(void (^)(void))h {
    NSString *go = r.notification.request.content.userInfo[@"go"];
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([go isKindOfClass:NSString.class] && [go hasPrefix:@"?go="] && self.open) self.open(go);
        h();
    });
}
@end
