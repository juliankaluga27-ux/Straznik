#import <sys/stat.h>
#import <math.h>
#import <spawn.h>
#import <sys/wait.h>

// Selektory wywoływane dynamicznie na obiektach typu id (AVFoundation, CoreLocation, NSURLSession).
@interface NSObject (SZDynamic)
- (BOOL)setCategory:(NSString *)c error:(NSError **)e;
- (BOOL)setActive:(BOOL)a error:(NSError **)e;
- (id)initWithData:(NSData *)d error:(NSError **)e;
- (void)setNumberOfLoops:(NSInteger)n;
- (void)setVolume:(float)v;
- (BOOL)play;
- (void)stop;
- (void)startUpdatingLocation;
- (void)stopUpdatingLocation;
- (void)setDesiredAccuracy:(double)a;
- (void)requestAlwaysAuthorization;
+ (NSArray *)devicesWithMediaType:(NSString *)t;
+ (id)deviceInputWithDevice:(id)d error:(NSError **)e;
- (BOOL)canAddInput:(id)i;
- (void)addInput:(id)i;
- (BOOL)canAddOutput:(id)o;
- (void)addOutput:(id)o;
- (void)startRunning;
- (void)stopRunning;
- (id)connectionWithMediaType:(NSString *)t;
- (void)captureStillImageAsynchronouslyFromConnection:(id)c completionHandler:(void (^)(id buf, id err))h;
+ (NSData *)jpegStillImageNSDataRepresentation:(id)buf;
- (id)dataTaskWithRequest:(NSURLRequest *)r;
- (void)resume;
@end
#import <SystemConfiguration/SystemConfiguration.h>
#include <netinet/in.h>

static NSString *gServerBase; // adres panelu (do wysyłania zdjęć), ustawiany przy synchronizacji
#import <objc/message.h>
// Strażnik – kontrola rodzicielska dla iOS 9 (SpringBoard).
// Blokada aplikacji kodem z 3 poziomami, limity czasu, godziny, przedłużanie czasu w granicach ustalonych przez admina.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <Security/Security.h>
#import <dlfcn.h>
#import "SZShared.h"
#import "SZAnchors.h"

@interface SBApplication : NSObject
- (NSString *)bundleIdentifier;
- (int)pid;
- (NSArray *)tags;
- (NSString *)displayName;
@end

@interface SpringBoard : UIApplication
- (SBApplication *)_accessibilityFrontMostApplication;
- (void)_simulateHomeButtonPress;
@end

@interface SBLockScreenManager : NSObject
+ (id)sharedInstance;
- (BOOL)isUILocked;
@end

@interface SBUIController : NSObject
+ (id)sharedInstance;
- (BOOL)clickedMenuButton;
- (BOOL)handleMenuButtonTap;
@end

@interface NSObject (SZPrivateLS)
+ (id)defaultWorkspace;
+ (id)applicationProxyForIdentifier:(NSString *)bid;
- (NSString *)applicationType;
- (BOOL)uninstallApplication:(NSString *)bid withOptions:(NSDictionary *)options;
@end

@interface SBApplicationController : NSObject
+ (id)sharedInstance;
- (void)uninstallApplication:(id)app;
- (NSArray *)allApplications;
- (SBApplication *)applicationWithBundleIdentifier:(NSString *)bid;
@end

@interface SBIconView : UIView
- (id)icon;
@end

@interface NSObject (SZIcon)
- (NSString *)applicationBundleIdentifier;
- (NSString *)displayName;
@end

@interface SBIconController : NSObject
+ (id)sharedInstance;
@end

@interface SBIcon : NSObject
- (NSString *)applicationBundleID;
- (NSString *)displayName;
@end
@interface SBApplicationIcon : SBIcon
- (void)launchFromLocation:(int)location context:(id)context;
- (void)launchFromLocation:(int)location;
@end

@interface NSObject (SZSpeech)
+ (id)speechUtteranceWithString:(NSString *)s;
+ (id)voiceWithLanguage:(NSString *)lang;
- (void)setVoice:(id)v;
- (void)setRate:(float)r;
- (void)speakUtterance:(id)u;
- (BOOL)isSpeaking;
- (BOOL)stopSpeakingAtBoundary:(NSInteger)b;
@end

#pragma mark - Mowa i komunikaty

static id gSpeech;
static id SZSynth(void) {
    if (!gSpeech) {
        dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
        Class Synth = NSClassFromString(@"AVSpeechSynthesizer");
        if (Synth) gSpeech = [Synth new];
    }
    return gSpeech;
}
static BOOL SZIsSpeaking(void) { id s = SZSynth(); return [s respondsToSelector:@selector(isSpeaking)] && [s isSpeaking]; }
static void SZStopSpeaking(void) { id s = SZSynth(); if ([s respondsToSelector:@selector(stopSpeakingAtBoundary:)]) [s stopSpeakingAtBoundary:0]; }
// Mówi tekst po polsku (synteza mowy iOS).
static void SZSpeak(NSString *text) {
    id synth = SZSynth();
    Class Utt = NSClassFromString(@"AVSpeechUtterance"), Voice = NSClassFromString(@"AVSpeechSynthesisVoice");
    if (!synth || !Utt || !text.length) return;
    if (SZIsSpeaking()) SZStopSpeaking();
    id u = [Utt speechUtteranceWithString:text];
    id voice = [Voice voiceWithLanguage:@"pl-PL"];
    if (voice) [u setVoice:voice];
    [u setRate:0.45f];
    [synth speakUtterance:u];
}

typedef NS_ENUM(NSInteger, SZBlock) {
    SZBlockNone = 0,
    SZBlockAppLimit,
    SZBlockLevelLimit,
    SZBlockAppHours,
    SZBlockLevelHours,
    SZBlockDay,         // opiekun albo admin zablokował na dziś (dziecko albo cały iPad)
    SZBlockSchedule,    // poza godzinami z kalendarza tygodniowego
    SZBlockCategory,    // wyczerpany wspólny limit kategorii aplikacji
};

typedef NS_ENUM(NSInteger, SZState) {
    SZStatePin = 0,
    SZStateBlocked,
    SZStateMinutes,
    SZStateAsk,         // dziecko prosi opiekuna albo admina o czas lub dostęp
};

typedef NS_ENUM(NSInteger, SZPinPurpose) {
    SZPurposeUnlock = 0,
    SZPurposeExtend,
    SZPurposeAny,       // kod poziomu otwiera aplikację, kod trybu admina włącza tryb admina
    SZPurposeElevate,   // dwa szybkie stuknięcia ikony: wejście jako opiekun albo admin
};

static NSDictionary *gConfig;
static NSMutableDictionary *gUsage;
static NSMutableDictionary *gSessions;   // bid → @{ @"level": n, @"last": t }
static CFAbsoluteTime gLastTick;
static CFAbsoluteTime gLastSave;
static BOOL gUsageDirty;
static BOOL gBypassLaunch;
static NSInteger gFailures;
static CFAbsoluteTime gLockoutUntil;
static CFAbsoluteTime gLastSync;
static CFAbsoluteTime gChatHotUntil; // do kiedy synchronizować co minutę (czat)        // ostatnia synchronizacja z panelem (0 = jak najszybciej)
static BOOL gAdminMode;                  // tryb admina: wszystko odblokowane, czas się nie liczy
static CFAbsoluteTime gAdminArmUntil;    // kod admina wpisany na ekranie blokady: po odblokowaniu włącz tryb admina
static void SZSetAdminMode(BOOL on);

#pragma mark - Konfiguracja i użycie

// Reguły stron dla Safari (osobny proces z własnym folderem). Tryb admina = bez blokad.
static void SZWriteWebRules(void) {
    if (![[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.apple.springboard"]) return;
    NSDictionary *web = [gConfig[@"web"] isKindOfClass:[NSDictionary class]] ? gConfig[@"web"] : @{};
    NSString *mode = [web[@"mode"] isKindOfClass:[NSString class]] ? web[@"mode"] : @"off";
    NSString *list = [web[@"list"] isKindOfClass:[NSString class]] ? web[@"list"] : @"";
    NSString *admin = gConfig[@"pins"][@"3"];
    BOOL on = SZBool(gConfig[@"enabled"], YES) && [admin isKindOfClass:[NSString class]] && admin.length > 0 && !gAdminMode;
    // Strony z kodem: { domena: poziom 1–3 } i skróty kodów osób według rangi (do sprawdzenia w Safari).
    NSMutableDictionary *codes = [NSMutableDictionary dictionary];
    NSDictionary *inCodes = [web[@"codes"] isKindOfClass:[NSDictionary class]] ? web[@"codes"] : @{};
    for (NSString *d in inCodes) {
        NSInteger lvl = MAX(1, MIN(3, SZInt(inCodes[d], 1)));
        NSString *k = [[d lowercaseString] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([k hasPrefix:@"www."]) k = [k substringFromIndex:4];
        if ([k rangeOfString:@"."].location != NSNotFound) codes[k] = @(lvl);
    }
    NSMutableDictionary *hashes = [NSMutableDictionary dictionary];
    NSDictionary *people = [gConfig[@"people"] isKindOfClass:[NSDictionary class]] ? gConfig[@"people"] : @{};
    for (NSString *pid in people) {
        NSString *h = people[pid][@"pin"];
        if ([h isKindOfClass:[NSString class]] && h.length) hashes[h] = @(MAX(1, MIN(2, SZInt(people[pid][@"rank"], 1))));
    }
    for (NSString *k in @[@"3", @"mode"]) { NSString *h = gConfig[@"pins"][k]; if ([h isKindOfClass:[NSString class]] && h.length) hashes[h] = @3; }
    NSMutableDictionary *names = [NSMutableDictionary dictionary];
    for (NSInteger l = 1; l <= 3; l++) names[[NSString stringWithFormat:@"%ld", (long)l]] = SZLevelName(gConfig, l);
    NSDictionary *rules = @{ @"mode": on ? mode : @"off", @"list": list, @"codes": on ? codes : @{}, @"pins": hashes, @"names": names,
                             @"unlockMinutes": @(MAX(1, MIN(240, SZInt(web[@"unlockMinutes"], 30)))) };
    NSDictionary *old = [NSDictionary dictionaryWithContentsOfFile:SZ_WEB_PATH];
    if ([old isEqual:rules]) return;
    [rules writeToFile:SZ_WEB_PATH atomically:YES];
}

static void SZLoadConfig(void) {
    NSMutableDictionary *d = [[NSDictionary dictionaryWithContentsOfFile:SZ_CONFIG_PATH] mutableCopy] ?: [NSMutableDictionary dictionary];
    SZMigratePeople(d); // stare kody poziomów 1 i 2 działają dalej jako osoby
    gConfig = d;
    SZWriteWebRules();
}

static BOOL SZEnabled(void) {
    NSString *admin = gConfig[@"pins"][@"3"];
    return SZBool(gConfig[@"enabled"], YES) && [admin isKindOfClass:[NSString class]] && admin.length > 0;
}

static NSString *SZKey(NSInteger level) { return [NSString stringWithFormat:@"%ld", (long)level]; }

static NSDictionary *SZLevelCfg(NSInteger level) {
    NSDictionary *d = gConfig[@"levels"][SZKey(level)];
    return [d isKindOfClass:[NSDictionary class]] ? d : @{};
}

static NSDictionary *SZAppRule(NSString *bid) {
    NSDictionary *d = bid ? gConfig[@"apps"][bid] : nil;
    return [d isKindOfClass:[NSDictionary class]] ? d : nil;
}

// Blokada na dziś z panelu: config.dayBlock = { day, all, people: { pid: … } }.
static NSDictionary *SZDayBlock(void) {
    NSDictionary *d = [gConfig[@"dayBlock"] isKindOfClass:[NSDictionary class]] ? gConfig[@"dayBlock"] : nil;
    return [d[@"day"] isEqual:SZToday()] ? d : nil;
}
static BOOL SZDayBlockedAll(void) { return SZBool(SZDayBlock()[@"all"], NO); }
static BOOL SZDayBlockedPerson(NSString *pid) {
    NSDictionary *p = [SZDayBlock()[@"people"] isKindOfClass:[NSDictionary class]] ? SZDayBlock()[@"people"] : nil;
    return pid && p[pid] && ![p[pid] isEqual:@NO];
}
// Przy blokadzie całego iPada działają tylko telefon, FaceTime, Ustawienia i Strażnik.
static BOOL SZDayBlockExempt(NSString *bid) {
    return [@[@"com.apple.mobilephone", @"com.apple.facetime", @"com.apple.Preferences", @"com.apple.springboard", @"pl.juliankaluga.straznik.app"] containsObject:bid ?: @""];
}

static NSInteger SZRequiredLevel(NSString *bid) {
    if (!bid || [bid isEqualToString:@"com.apple.springboard"]) return 0;
    if ([bid isEqualToString:@"pl.juliankaluga.straznik.app"]) return 0; // aplikacja Strażnik sama pyta o kod admina
    NSInteger def = MAX(0, MIN(3, SZInt(gConfig[@"defaultLevel"], 0)));
    NSDictionary *rule = SZAppRule(bid);
    NSInteger l = rule ? SZInt(rule[@"level"], -1) : -1;
    if (l < 0) l = def;
    if (SZDayBlockedAll() && !SZDayBlockExempt(bid)) l = MAX(l, 2); // cały iPad na dziś: tylko kod opiekuna lub admina
    return MIN(3, l);
}

static NSMutableDictionary *SZSub(NSString *key) {
    NSMutableDictionary *d = gUsage[key];
    if (![d isKindOfClass:[NSMutableDictionary class]]) {
        d = [d isKindOfClass:[NSDictionary class]] ? [d mutableCopy] : [NSMutableDictionary dictionary];
        gUsage[key] = d;
    }
    return d;
}

static void SZSaveUsage(void) {
    [gUsage writeToFile:SZ_USAGE_PATH atomically:YES];
    gUsageDirty = NO;
    gLastSave = CFAbsoluteTimeGetCurrent();
}

static NSInteger SZPersonLimitToday(NSString *pid, NSInteger rank);

// Koniec dnia: historia (60 dni), seria dobrych dni i bank czasu.
// Zwraca to, co przechodzi na nowy dzień: { bank: {pid: min}, streakBonus: {pid: min}, streakWin: {pid: n} }.
static NSDictionary *SZCloseDay(NSDictionary *u) {
    NSString *day = u[@"day"];
    if (![day isKindOfClass:[NSString class]]) return nil;
    NSDictionary *people = [u[@"people"] isKindOfClass:[NSDictionary class]] ? u[@"people"] : @{};
    NSDictionary *apps = [u[@"apps"] isKindOfClass:[NSDictionary class]] ? u[@"apps"] : @{};
    NSDictionary *plimit = [u[@"plimit"] isKindOfClass:[NSDictionary class]] ? u[@"plimit"] : @{};
    NSDictionary *hit = [u[@"hit"] isKindOfClass:[NSDictionary class]] ? u[@"hit"] : @{};
    NSDictionary *got = [u[@"gotExtra"] isKindOfClass:[NSDictionary class]] ? u[@"gotExtra"] : @{};
    if (!people.count && !apps.count) return nil;
    BOOL yesterday = [day isEqualToString:SZDayOffset(-1)];
    NSInteger bankMax = MAX(0, SZInt(gConfig[@"bankMax"], 0));
    NSInteger sDays = MAX(0, SZInt(gConfig[@"streakDays"], 5));
    NSInteger sMin = MAX(0, SZInt(gConfig[@"streakMinutes"], 20));
    NSMutableDictionary *streaks = [[NSDictionary dictionaryWithContentsOfFile:SZ_STREAK_PATH] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *bank = [NSMutableDictionary dictionary], *sBonus = [NSMutableDictionary dictionary], *sWin = [NSMutableDictionary dictionary];
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    for (NSString *pid in people) {
        NSInteger rank = SZInt(SZPerson(gConfig, pid)[@"rank"], 1);
        double used = [people[pid] doubleValue];
        NSInteger limit = plimit[pid] ? SZInt(plimit[pid], 0) : SZPersonLimitToday(pid, rank);
        NSInteger extra = SZInt(got[pid], 0);
        BOOL hitLimit = SZBool(hit[pid], NO);
        NSMutableDictionary *e = [@{ @"used": @(used), @"limit": @(limit), @"extra": @(extra) } mutableCopy];
        if (hitLimit) e[@"hit"] = @YES;
        NSDictionary *lcnt = [u[@"learnCount"] isKindOfClass:[NSDictionary class]] ? u[@"learnCount"][pid] : nil;
        NSInteger lmin = [u[@"learned"] isKindOfClass:[NSDictionary class]] ? SZInt(u[@"learned"][pid], 0) : 0;
        if ([lcnt isKindOfClass:[NSDictionary class]] || lmin) {
            NSMutableDictionary *l = [([lcnt isKindOfClass:[NSDictionary class]] ? lcnt : @{}) mutableCopy];
            l[@"min"] = @(lmin);
            e[@"learn"] = l;
        }
        if (rank == 1 && limit > 0) {
            // Seria: kolejne dni korzystania z iPada bez wyczerpania limitu i bez dodatkowego czasu.
            if (sDays > 0) {
                NSDictionary *st = [streaks[pid] isKindOfClass:[NSDictionary class]] ? streaks[pid] : @{};
                if (![st[@"last"] isEqual:day]) {
                    BOOL good = !hitLimit && extra == 0;
                    NSInteger n = good ? SZInt(st[@"n"], 0) + 1 : 0;
                    NSInteger best = MAX(n, SZInt(st[@"best"], 0));
                    streaks[pid] = @{ @"n": @(n), @"best": @(best), @"last": day };
                    if (good && n > 0 && fmod((double)n, (double)sDays) == 0 && yesterday) {
                        if (sMin > 0) sBonus[pid] = @(sMin);
                        sWin[pid] = @(n);
                    }
                }
                e[@"streak"] = @(SZInt(streaks[pid][@"n"], 0));
            }
            // Bank: niewykorzystane minuty z wczoraj (bez dodatków) przechodzą na dziś, najwyżej bankMax.
            if (bankMax > 0 && yesterday) {
                NSInteger left = limit - (NSInteger)floor(used / 60.0);
                if (left > 0) bank[pid] = @(MIN(bankMax, left));
            }
        }
        entry[pid] = e;
    }
    if (apps.count) {
        NSMutableDictionary *a = [NSMutableDictionary dictionary];
        for (NSString *bid in apps) { NSInteger sec = (NSInteger)[apps[bid] doubleValue]; if (sec >= 30) a[bid] = @(sec); }
        if (a.count) entry[@"_apps"] = a;
    }
    NSMutableDictionary *h = [[NSDictionary dictionaryWithContentsOfFile:SZ_HISTORY_PATH] mutableCopy] ?: [NSMutableDictionary dictionary];
    h[day] = entry;
    NSArray *days = [[h allKeys] sortedArrayUsingSelector:@selector(compare:)];
    for (NSUInteger i = 0; i + 60 < days.count; i++) [h removeObjectForKey:days[i]];
    [h writeToFile:SZ_HISTORY_PATH atomically:YES];
    [streaks writeToFile:SZ_STREAK_PATH atomically:YES];
    return @{ @"bank": bank, @"streakBonus": sBonus, @"streakWin": sWin };
}

static void SZEnsureDay(void) {
    NSString *today = SZToday();
    NSDictionary *carry = nil;
    if (!gUsage) {
        NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:SZ_USAGE_PATH];
        gUsage = [NSMutableDictionary dictionary];
        if ([saved[@"day"] isEqual:today]) {
            for (NSString *k in saved) {
                id v = saved[k];
                gUsage[k] = [v isKindOfClass:[NSDictionary class]] ? [v mutableCopy] : v;
            }
        } else if (saved) {
            carry = SZCloseDay(saved);
        }
    }
    if (![gUsage[@"day"] isEqual:today]) {
        if (gUsage[@"day"]) carry = SZCloseDay(gUsage);
        [gUsage removeAllObjects];
        gUsage[@"day"] = today;
        for (NSString *k in @[@"bank", @"streakBonus", @"streakWin"]) {
            NSDictionary *v = carry[k];
            if ([v isKindOfClass:[NSDictionary class]] && v.count) gUsage[k] = [v mutableCopy];
        }
        gUsageDirty = YES;
    }
}

static double SZUsed(NSString *group, NSString *key) { return [SZSub(group)[key] doubleValue]; }
static void SZAdd(NSString *group, NSString *key, double v) {
    NSMutableDictionary *d = SZSub(group);
    d[key] = @([d[key] doubleValue] + v);
    gUsageDirty = YES;
}

// Czas dodany dziś w Ustawieniach przez admina.
static NSInteger SZConfigBonus(NSString *group, NSString *key) {
    NSDictionary *b = gConfig[@"bonus"];
    if (![b isKindOfClass:[NSDictionary class]] || ![b[@"day"] isEqual:SZToday()]) return 0;
    return SZInt(b[group][key], 0);
}

#pragma mark - Ustawienia: tylko Wi-Fi i Bluetooth bez kodu

static int gPrefsLimited = -1; // -1 nieznane, 0 pełne, 1 tylko Wi-Fi i Bluetooth
static void SZSetPrefsLimited(BOOL on) {
    if (gPrefsLimited == (on ? 1 : 0)) return;
    gPrefsLimited = on ? 1 : 0;
    [@{ @"limited": @(on), @"at": [NSDate date] } writeToFile:SZ_PREFSMODE_PATH atomically:YES];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR(SZ_PREFSMODE_NOTIFY), NULL, NULL, YES);
}

// Zamyka Ustawienia, żeby po wejściu bez kodu otworzyły się od strony głównej.
static void SZKillPrefs(void) {
    SBApplication *app = [[%c(SBApplicationController) sharedInstance] applicationWithBundleIdentifier:SZ_PREFS_BID];
    int pid = [app respondsToSelector:@selector(pid)] ? [app pid] : 0;
    if (pid > 0) kill(pid, SIGKILL);
}

#pragma mark - Sesje i blokady

static NSInteger SZSessionLevel(NSString *bid, NSString *frontBid) {
    NSDictionary *s = gSessions[bid];
    if (!s) return -1;
    // "last" odświeża się co 0,5 s, gdy aplikacja jest na wierzchu; 5 s zapasu na animację otwierania.
    double grace = MAX(5.0, SZInt(gConfig[@"grace"], 1) * 60.0);
    if (CFAbsoluteTimeGetCurrent() - [s[@"last"] doubleValue] <= grace)
        return [s[@"level"] integerValue];
    [gSessions removeObjectForKey:bid];
    return -1;
}

static void SZSetSession(NSString *bid, NSInteger level, NSString *who) {
    if (!bid) return;
    if ([bid isEqualToString:SZ_PREFS_BID]) SZSetPrefsLimited(NO); // kod wpisany = pełne Ustawienia
    NSMutableDictionary *s = [@{ @"level": @(level), @"last": @(CFAbsoluteTimeGetCurrent()) } mutableCopy];
    if (who) s[@"who"] = who;
    gSessions[bid] = s;
}

static NSString *SZSessionWho(NSString *bid) {
    NSString *w = bid ? gSessions[bid][@"who"] : nil;
    return [w isKindOfClass:[NSString class]] ? w : nil;
}

static NSString *SZPairKey(NSString *who, NSString *bid) { return who ? [NSString stringWithFormat:@"%@|%@", who, bid] : bid; }

// Dzienny limit osoby (minuty, 0 = brak, -1 = zablokowane dziś) z bonusem urodzinowym dla dziecka.
static NSInteger SZPersonLimitToday(NSString *pid, NSInteger rank) {
    NSInteger limit = SZLimitToday(SZPersonRule(gConfig, pid, rank));
    if (rank == 1 && limit > 0 && SZBirthdayToday(SZPerson(gConfig, pid))) limit += MAX(0, SZInt(gConfig[@"birthdayMinutes"], 30));
    return limit;
}

// Odznaki dziecka z ostatnich 7 zapisanych dni.
static NSString *SZBadges(NSString *pid) {
    NSDictionary *h = [NSDictionary dictionaryWithContentsOfFile:SZ_HISTORY_PATH];
    NSArray *days = [[[h allKeys] sortedArrayUsingSelector:@selector(compare:)] reverseObjectEnumerator].allObjects;
    NSMutableArray *mine = [NSMutableArray array];
    for (NSString *d in days) if ([h[d][pid] isKindOfClass:[NSDictionary class]]) [mine addObject:h[d][pid]];
    if (mine.count < 7) return @"";
    BOOL under = YES, noExtra = YES;
    for (NSUInteger i = 0; i < 7; i++) {
        NSDictionary *e = mine[i];
        NSInteger lim = SZInt(e[@"limit"], 0);
        if (lim <= 0 || [e[@"used"] doubleValue] >= lim * 60.0) under = NO;
        if (SZInt(e[@"extra"], 0) > 0) noExtra = NO;
    }
    NSMutableString *b = [NSMutableString stringWithString:@"⭐"];
    if (under) [b appendString:@" 🏅"];
    if (noExtra) [b appendString:@" 🌱"];
    return b;
}

// Dozwolony dziś czas osoby w sekundach (z dodatkami, bankiem i nagrodą za serię); -1 = bez limitu.
static double SZPersonAllowed(NSString *who, NSInteger sess) {
    NSInteger limit = SZPersonLimitToday(who, sess);
    if (limit == 0) return -1;
    return (MAX(0, limit) + SZInt(SZSub(@"levelBonus")[who], 0) + SZConfigBonus(@"people", who)
            + SZInt(SZSub(@"bank")[who], 0) + SZInt(SZSub(@"streakBonus")[who], 0) + SZInt(SZSub(@"learned")[who], 0)) * 60.0;
}

static BOOL SZScheduleBlocksNow(void);
static BOOL SZCategoryBlocked(NSString *bid);
static void SZCapturePhoto(NSString *reason);
static void SZAddAlert(NSString *kind, NSString *detail);
static NSDictionary *SZCategoryFor(NSString *bid);

// Limity liczą się osobno dla każdej osoby (who). Admin (ranga 3) nie ma limitów.
static SZBlock SZCheckBlock(NSString *bid, NSInteger sess, NSString *who) {
    if (sess >= 3) return SZBlockNone;
    if (SZRequiredLevel(bid) == 0) return SZBlockNone; // aplikacje bez kodu nie mają limitów czasu ani godzin
    if (sess <= 1 && (SZDayBlockedAll() || SZDayBlockedPerson(who))) return SZBlockDay;
    if (sess <= 1 && SZScheduleBlocksNow() && !SZDayBlockExempt(bid)) return SZBlockSchedule;
    if (SZCategoryBlocked(bid)) {
        if (sess == 1 && who) { SZSub(@"hit")[who] = @YES; gUsageDirty = YES; }
        return SZBlockCategory;
    }
    double now = CFAbsoluteTimeGetCurrent();
    NSDictionary *rule = SZAppRule(bid);
    if (rule) {
        if (!SZInHours(rule) && [SZSub(@"hoursUntil")[bid] doubleValue] < now) return SZBlockAppHours;
        NSInteger limit = SZLimitToday(rule);
        if (limit != 0) {
            NSString *key = SZPairKey(who, bid);
            double allowed = (MAX(0, limit) + SZInt(SZSub(@"appBonus")[key], 0) + SZConfigBonus(@"apps", bid) + (who ? SZConfigBonus(@"papps", key) : 0)) * 60.0;
            double used = who ? SZUsed(@"papps", key) : SZUsed(@"apps", bid);
            if (used >= allowed) {
                if (sess == 1 && who) { SZSub(@"hit")[who] = @YES; gUsageDirty = YES; }
                return SZBlockAppLimit;
            }
        }
    }
    if ((sess == 1 || sess == 2) && who) {
        NSDictionary *pr = SZPersonRule(gConfig, who, sess);
        if (!SZInHours(pr) && [SZSub(@"hoursUntil")[[@"P" stringByAppendingString:who]] doubleValue] < now) return SZBlockLevelHours;
        // Aplikacje oznaczone „nie liczy się do limitu” działają też po wyczerpaniu limitu osoby.
        if (SZBool(rule[@"countLevel"], YES)) {
            double allowed = SZPersonAllowed(who, sess);
            if (allowed >= 0 && SZUsed(@"people", who) >= allowed) {
                if (sess == 1) { SZSub(@"hit")[who] = @YES; gUsageDirty = YES; }
                return SZBlockLevelLimit;
            }
        }
    }
    return SZBlockNone;
}

// Sekundy do końca dozwolonych godzin (-1 = bez godzin).
static double SZSecondsToHoursEnd(NSDictionary *rule) {
    NSInteger from = SZHoursFrom(rule), to = SZHoursTo(rule);
    if (from < 0 || to < 0 || from == to) return -1;
    NSDateComponents *c = [[NSCalendar currentCalendar] components:NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond fromDate:[NSDate date]];
    double r = to * 60.0 - (c.hour * 3600.0 + c.minute * 60.0 + c.second);
    if (r <= 0) r += 86400;
    return r;
}

// Ile sekund zostało do blokady (limit albo koniec godzin); -1 = bez ograniczeń.
static double SZRemaining(NSString *bid, NSInteger sess, NSString *who) {
    if (sess >= 3 || SZRequiredLevel(bid) == 0) return -1;
    double best = -1, now = CFAbsoluteTimeGetCurrent(), r;
    NSDictionary *rule = SZAppRule(bid);
    if (rule) {
        if ([SZSub(@"hoursUntil")[bid] doubleValue] < now && (r = SZSecondsToHoursEnd(rule)) >= 0) best = r;
        NSInteger limit = SZLimitToday(rule);
        if (limit != 0) {
            NSString *key = SZPairKey(who, bid);
            double allowed = (MAX(0, limit) + SZInt(SZSub(@"appBonus")[key], 0) + SZConfigBonus(@"apps", bid) + (who ? SZConfigBonus(@"papps", key) : 0)) * 60.0;
            r = MAX(0, allowed - (who ? SZUsed(@"papps", key) : SZUsed(@"apps", bid)));
            if (best < 0 || r < best) best = r;
        }
    }
    if ((sess == 1 || sess == 2) && who) {
        NSDictionary *pr = SZPersonRule(gConfig, who, sess);
        if ([SZSub(@"hoursUntil")[[@"P" stringByAppendingString:who]] doubleValue] < now && (r = SZSecondsToHoursEnd(pr)) >= 0 && (best < 0 || r < best)) best = r;
        if (SZBool(rule[@"countLevel"], YES)) {
            double allowed = SZPersonAllowed(who, sess);
            if (allowed >= 0) { r = MAX(0, allowed - SZUsed(@"people", who)); if (best < 0 || r < best) best = r; }
        }
    }
    return best;
}

// Kod trybu admina; gdy nie ustawiono osobnego, działa kod poziomu 3.
static BOOL SZIsAdminModePIN(NSString *pin) {
    NSString *h = SZHashPIN(pin);
    NSString *mode = gConfig[@"pins"][@"mode"];
    if ([mode isKindOfClass:[NSString class]] && mode.length) return [mode isEqualToString:h];
    NSString *admin = gConfig[@"pins"][@"3"];
    return [admin isKindOfClass:[NSString class]] && [admin isEqualToString:h];
}

static NSDictionary *SZWhoForPIN(NSString *pin) { return SZPersonForPIN(gConfig, pin); }

// Kod jednorazowy użyty: zapisz to (kod „na raz” przestaje działać) i wyślij do panelu.
static void SZUseOTP(NSString *oid) {
    if (!oid) return;
    NSData *data = [NSData dataWithContentsOfFile:SZ_CONFIG_PATH];
    NSMutableDictionary *cfg = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainersAndLeaves format:NULL error:NULL] : nil;
    if (![cfg isKindOfClass:[NSMutableDictionary class]] || ![cfg[@"otp"][oid] isKindOfClass:[NSDictionary class]]) return;
    NSMutableDictionary *o = [cfg[@"otp"][oid] mutableCopy];
    o[@"uses"] = @(SZInt(o[@"uses"], 0) + 1);
    o[@"lastUsed"] = @((long)[[NSDate date] timeIntervalSince1970]);
    if (SZBool(o[@"once"], NO)) o[@"used"] = @YES;
    NSMutableDictionary *all = [cfg[@"otp"] mutableCopy];
    all[oid] = o;
    cfg[@"otp"] = all;
    cfg[@"rev"] = @(SZInt(cfg[@"rev"], 0) + 1);
    SZMigratePeople(cfg);
    if ([cfg writeToFile:SZ_CONFIG_PATH atomically:YES]) gConfig = cfg;
    gLastSync = 0;
}

static NSString *SZAppName(NSString *bid) {
    SBApplication *app = [[%c(SBApplicationController) sharedInstance] applicationWithBundleIdentifier:bid];
    NSString *n = [app respondsToSelector:@selector(displayName)] ? [app displayName] : nil;
    return n.length ? n : bid;
}

static void SZGoHome(void) {
    UIApplication *a = [UIApplication sharedApplication];
    if ([a respondsToSelector:@selector(_simulateHomeButtonPress)]) {
        [(SpringBoard *)a _simulateHomeButtonPress];
        return;
    }
    id ui = [%c(SBUIController) sharedInstance];
    if ([ui respondsToSelector:@selector(clickedMenuButton)]) [ui clickedMenuButton];
    else if ([ui respondsToSelector:@selector(handleMenuButtonTap)]) [ui handleMenuButtonTap];
}

#pragma mark - Nakładka z klawiaturą kodu

@interface SZPadController : UIViewController
@property (nonatomic, copy) NSString *bid;
@property (nonatomic) BOOL launchMode;              // pokazana przy stuknięciu ikony (aplikacja jeszcze nie działa)
@property (nonatomic, copy) void (^onSuccess)(void);
- (void)showUnlockFor:(NSString *)bid level:(NSInteger)req launch:(BOOL)launch success:(void (^)(void))success;
- (void)showBlocked:(SZBlock)block bid:(NSString *)bid session:(NSInteger)sess launch:(BOOL)launch success:(void (^)(void))success;
- (void)showAnyFor:(NSString *)bid success:(void (^)(void))success;
- (void)showElevateFor:(NSString *)bid success:(void (^)(void))success;
- (void)celebrateTitle:(NSString *)title message:(NSString *)message then:(void (^)(void))next;
@end

@interface SZOverlayWindow : UIWindow
@end
@implementation SZOverlayWindow
@end

static SZOverlayWindow *gWindow;
static SZPadController *gPad;
static __weak UIWindow *gPrevKey;

static BOOL SZOverlayVisible(void) { return gWindow && !gWindow.hidden; }

static void SZHideOverlay(void) {
    if (!gWindow) return;
    gWindow.hidden = YES;
    gPad.onSuccess = nil;
    UIWindow *prev = gPrevKey;
    if (prev && prev != gWindow && !prev.hidden) [prev makeKeyWindow];
}

@implementation SZPadController {
    UIView *_box;
    UILabel *_title;
    UILabel *_message;
    UILabel *_dots;
    UIView *_keypad;
    UIView *_actions;
    NSMutableString *_entry;
    SZState _state;
    SZPinPurpose _purpose;
    NSInteger _required;
    NSInteger _session;
    SZBlock _block;
    NSInteger _extendLevel;
    NSString *_who;        // kto korzysta z aplikacji (osoba z sesji)
    NSString *_extender;   // kto dodaje czas
    BOOL _shaking;
    UILabel *_fact;        // ciekawostka dnia (stuknięcie = czytanie na głos)
    id _speech;
    NSString *_askWho;     // dziecko, które prosi
    NSString *_askKind;    // "time" albo "level"
    NSInteger _askMinutes;
    SZState _askBack;      // dokąd wrócić po prośbie
}

- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAll; }

- (void)loadView {
    UIView *v = [[UIView alloc] initWithFrame:[UIScreen mainScreen].bounds];
    v.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.96];
    v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.view = v;
    _entry = [NSMutableString string];

    CGFloat w = 300, h = 520;
    _box = [[UIView alloc] initWithFrame:CGRectMake((v.bounds.size.width - w) / 2, (v.bounds.size.height - h) / 2, w, h)];
    _box.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    [v addSubview:_box];

    _title = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, w, 30)];
    _title.textColor = [UIColor whiteColor];
    _title.font = [UIFont boldSystemFontOfSize:22];
    _title.textAlignment = NSTextAlignmentCenter;
    _title.adjustsFontSizeToFitWidth = YES;
    [_box addSubview:_title];

    _message = [[UILabel alloc] initWithFrame:CGRectMake(0, 34, w, 62)];
    _message.textColor = [UIColor colorWithWhite:0.8 alpha:1];
    _message.font = [UIFont systemFontOfSize:15];
    _message.textAlignment = NSTextAlignmentCenter;
    _message.numberOfLines = 4;
    _message.adjustsFontSizeToFitWidth = YES;
    [_box addSubview:_message];

    _dots = [[UILabel alloc] initWithFrame:CGRectMake(0, 100, w, 30)];
    _dots.textColor = [UIColor whiteColor];
    _dots.font = [UIFont systemFontOfSize:26];
    _dots.textAlignment = NSTextAlignmentCenter;
    [_box addSubview:_dots];

    _keypad = [[UIView alloc] initWithFrame:CGRectMake(0, 138, w, 300)];
    [_box addSubview:_keypad];
    NSArray *keys = @[@"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"9", @"⌫", @"0", @"OK"];
    CGFloat bw = 80, bh = 66, gapX = (w - 3 * bw) / 2;
    for (NSUInteger i = 0; i < keys.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = CGRectMake((i % 3) * (bw + gapX), (i / 3) * (bh + 9), bw, bh);
        [b setTitle:keys[i] forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:30];
        b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
        b.layer.cornerRadius = 14;
        b.tag = i;
        [b addTarget:self action:@selector(keyTapped:) forControlEvents:UIControlEventTouchUpInside];
        [_keypad addSubview:b];
    }

    _actions = [[UIView alloc] initWithFrame:CGRectMake(0, 446, w, 74)];
    [_box addSubview:_actions];

    // Ciekawostka dnia na dole ekranu.
    CGFloat fw = MIN(v.bounds.size.width - 40, 560);
    _fact = [[UILabel alloc] initWithFrame:CGRectMake((v.bounds.size.width - fw) / 2, v.bounds.size.height - 96, fw, 80)];
    _fact.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin;
    _fact.textColor = [UIColor colorWithRed:1 green:0.86 blue:0.45 alpha:0.95];
    _fact.font = [UIFont systemFontOfSize:14];
    _fact.numberOfLines = 3;
    _fact.textAlignment = NSTextAlignmentCenter;
    _fact.userInteractionEnabled = YES;
    [_fact addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(speakFact)]];
    [v addSubview:_fact];
}

// Strażnik czyta ciekawostkę na głos (synteza mowy iOS, głos polski). Drugie stuknięcie przerywa.
- (void)speakFact {
    if (SZIsSpeaking()) { SZStopSpeaking(); return; }
    SZSpeak([@"Ciekawostka dnia. " stringByAppendingString:SZFactOfDay()]);
}

#pragma mark Wejścia

- (void)resetCommon:(NSString *)bid launch:(BOOL)launch success:(void (^)(void))success {
    [self view];
    self.bid = bid;
    self.launchMode = launch;
    self.onSuccess = success;
    [_entry setString:@""];
}

- (void)showUnlockFor:(NSString *)bid level:(NSInteger)req launch:(BOOL)launch success:(void (^)(void))success {
    [self resetCommon:bid launch:launch success:success];
    _required = req;
    _purpose = SZPurposeUnlock;
    _state = SZStatePin;
    [self render];
}

- (void)showElevateFor:(NSString *)bid success:(void (^)(void))success {
    [self resetCommon:bid launch:YES success:success];
    _required = MAX(2, SZRequiredLevel(bid));
    _purpose = SZPurposeElevate;
    _state = SZStatePin;
    [self render];
}

- (void)showAnyFor:(NSString *)bid success:(void (^)(void))success {
    [self resetCommon:bid launch:YES success:success];
    _required = bid ? SZRequiredLevel(bid) : 3;
    _purpose = SZPurposeAny;
    _state = SZStatePin;
    [self render];
}

- (void)showBlocked:(SZBlock)block bid:(NSString *)bid session:(NSInteger)sess launch:(BOOL)launch success:(void (^)(void))success {
    [self resetCommon:bid launch:launch success:success];
    _block = block;
    _session = sess;
    _who = SZSessionWho(bid);
    _state = SZStateBlocked;
    [self render];
}

#pragma mark Rysowanie

- (UIButton *)actionButton:(NSString *)title frame:(CGRect)f sel:(SEL)sel tag:(NSInteger)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = f;
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:18];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    b.layer.cornerRadius = 12;
    b.tag = tag;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    [_actions addSubview:b];
    return b;
}

- (NSString *)blockText {
    NSString *app = SZAppName(self.bid);
    NSString *who = _who ? SZPersonName(gConfig, _who) : SZLevelName(gConfig, _session);
    NSString *t;
    switch (_block) {
        case SZBlockAppLimit:   t = [NSString stringWithFormat:@"Dzisiejszy czas dla „%@” się skończył.", app]; break;
        case SZBlockLevelLimit: t = [NSString stringWithFormat:@"%@: dzisiejszy czas się skończył.", who]; break;
        case SZBlockAppHours:   t = [NSString stringWithFormat:@"„%@” jest teraz poza dozwolonymi godzinami.", app]; break;
        case SZBlockLevelHours: t = [NSString stringWithFormat:@"%@: teraz poza dozwolonymi godzinami.", who]; break;
        case SZBlockDay: t = SZDayBlockedAll() ? @"iPad jest zablokowany na dziś." : [NSString stringWithFormat:@"%@: zablokowane na dziś przez rodzica.", who]; break;
        case SZBlockSchedule: t = @"Teraz poza dozwolonymi godzinami (kalendarz)."; break;
        case SZBlockCategory: t = @"Skończył się wspólny czas tej grupy aplikacji."; break;
        default: t = @"";
    }
    NSString *badges = (_who && _session == 1) ? SZBadges(_who) : @"";
    return badges.length ? [t stringByAppendingFormat:@" Odznaki: %@.", badges] : t;
}

- (void)updateDots {
    // Przy długich kodach (np. kod główny) pokazujemy liczbę cyfr zamiast rzędu kropek, żeby się zmieścił.
    if (_entry.length > 12) { _dots.text = [NSString stringWithFormat:@"•••• %lu cyfr", (unsigned long)_entry.length]; return; }
    NSMutableString *s = [NSMutableString string];
    for (NSUInteger i = 0; i < _entry.length; i++) [s appendString:i ? @" ●" : @"●"];
    _dots.text = s.length ? s : @" ";
}

- (void)render {
    for (UIView *v in [_actions.subviews copy]) [v removeFromSuperview];
    BOOL facts = SZBool(gConfig[@"facts"], YES);
    _fact.hidden = !facts;
    if (facts) _fact.text = [NSString stringWithFormat:@"💡 %@  🔊", SZFactOfDay()];
    CGFloat w = _actions.bounds.size.width;
    _keypad.hidden = (_state == SZStateMinutes || _state == SZStateAsk);
    _dots.hidden = (_state == SZStateMinutes || _state == SZStateAsk);
    [self updateDots];

    if (_state == SZStatePin) {
        if (_purpose == SZPurposeUnlock) {
            _title.text = SZAppName(self.bid);
            _message.text = [NSString stringWithFormat:@"Wpisz kod poziomu „%@” lub wyższego.", SZLevelName(gConfig, _required)];
        } else if (_purpose == SZPurposeElevate) {
            _title.text = SZAppName(self.bid);
            _message.text = @"Wejście jako opiekun lub admin. Wpisz swój kod.";
        } else if (_purpose == SZPurposeAny) {
            _title.text = self.bid ? SZAppName(self.bid) : @"Kod";
            _message.text = self.bid ? @"Wpisz kod, żeby otworzyć aplikację, albo kod trybu admina." : @"Wpisz kod trybu admina.";
        } else {
            _title.text = @"Dodaj czas";
            _message.text = @"Wpisz kod osoby, która może dodać czas.";
        }
        if (_purpose == SZPurposeUnlock && [self.bid isEqualToString:SZ_PREFS_BID] && SZBool(gConfig[@"wifiFree"], YES)) {
            CGFloat half = (w - 10) / 2;
            [self actionButton:@"Anuluj" frame:CGRectMake(0, 10, half, 54) sel:@selector(cancelTapped:) tag:0];
            [self actionButton:@"📶 Wi-Fi i Bluetooth" frame:CGRectMake(half + 10, 10, half, 54) sel:@selector(wifiOnlyTapped:) tag:0];
            _message.text = [_message.text stringByAppendingString:@" Bez kodu otworzysz tylko Wi-Fi i Bluetooth."];
        } else {
            [self actionButton:@"Anuluj" frame:CGRectMake(0, 10, w, 54) sel:@selector(cancelTapped:) tag:0];
        }
        [self nightNote];
    } else if (_state == SZStateBlocked) {
        [self becomeFirstResponder]; // easter egg: potrząśnięcie iPadem
        // Od razu klawiatura: opiekun albo admin wpisuje kod i dodaje tyle czasu, ile pozwala mu admin.
        _title.text = (_block == SZBlockAppHours || _block == SZBlockLevelHours) ? @"Poza godzinami" : @"Czas minął";
        _message.text = [[self blockText] stringByAppendingString:@" Opiekun lub admin może wpisać kod i dodać czas."];
        if ([self childMayAsk:_who]) {
            CGFloat half = (w - 10) / 2;
            [self actionButton:@"Wyjdź" frame:CGRectMake(0, 10, half, 54) sel:@selector(cancelTapped:) tag:0];
            [self actionButton:@"🙋 Poproś" frame:CGRectMake(half + 10, 10, half, 54) sel:@selector(askTimeTapped:) tag:0];
        } else {
            [self actionButton:@"Wyjdź" frame:CGRectMake(0, 10, w, 54) sel:@selector(cancelTapped:) tag:0];
        }
        [self nightNote];
    } else if (_state == SZStateAsk) {
        [self renderAsk];
    } else {
        [self renderMinutes];
    }
}

// Ile minut osoba dodająca czas może jeszcze dziś dodać (na iPadzie i w panelu łącznie).
#pragma mark Prośby dziecka

- (BOOL)childMayAsk:(NSString *)pid {
    if (!pid || !SZBool(gConfig[@"childRequests"], YES)) return NO;
    return SZInt(SZPerson(gConfig, pid)[@"rank"], 0) == 1;
}

static BOOL SZHasGuardians(void) {
    NSDictionary *people = gConfig[@"people"];
    for (NSString *pid in people) if (SZInt(people[pid][@"rank"], 1) == 2) return YES;
    return NO;
}

- (void)askTimeTapped:(id)sender {
    _askWho = _who; _askKind = @"time"; _askMinutes = 0; _askBack = _state;
    _state = SZStateAsk; [self render];
}

- (void)askAccessTapped:(id)sender {
    _askKind = @"level"; _askMinutes = 0; _askBack = SZStatePin;
    _state = SZStateAsk; [self render];
}

- (UIButton *)padButton:(NSString *)title frame:(CGRect)f sel:(SEL)sel tag:(NSInteger)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = f;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:20];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.backgroundColor = [UIColor colorWithRed:0.2 green:0.35 blue:0.6 alpha:0.9];
    b.layer.cornerRadius = 12;
    b.tag = tag;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    [b setAccessibilityIdentifier:@"szMinutes"];
    [_keypad addSubview:b];
    return b;
}

// Krok 1 (czas): ile minut. Krok 2: do kogo – opiekuna albo admina.
- (void)renderAsk {
    _keypad.hidden = NO;
    for (UIView *v in [_keypad.subviews copy]) {
        if ([v.accessibilityIdentifier isEqualToString:@"szMinutes"]) [v removeFromSuperview]; else v.hidden = YES;
    }
    _title.text = @"🙋 Prośba";
    CGFloat w = _keypad.bounds.size.width;
    if ([_askKind isEqualToString:@"time"] && _askMinutes == 0) {
        _message.text = [NSString stringWithFormat:@"%@, ile czasu potrzebujesz?", SZPersonName(gConfig, _askWho)];
        NSArray *opts = @[@15, @30, @60];
        for (NSUInteger i = 0; i < opts.count; i++)
            [self padButton:[NSString stringWithFormat:@"+ %@", SZFormatMinutes([opts[i] integerValue])] frame:CGRectMake(0, i * 70, w, 60) sel:@selector(askMinutesTapped:) tag:[opts[i] integerValue]];
    } else {
        _message.text = [_askKind isEqualToString:@"time"]
            ? [NSString stringWithFormat:@"Prośba o %@ dla „%@”. Do kogo wysłać?", SZFormatMinutes(_askMinutes), SZAppName(self.bid)]
            : [NSString stringWithFormat:@"Prośba o dostęp do „%@”. Do kogo wysłać?", SZAppName(self.bid)];
        NSInteger row = 0;
        if (SZHasGuardians()) [self padButton:@"👨‍👩‍👧 Do opiekuna" frame:CGRectMake(0, (row++) * 70, w, 60) sel:@selector(askSendTapped:) tag:2];
        [self padButton:@"🛡 Do admina" frame:CGRectMake(0, (row++) * 70, w, 60) sel:@selector(askSendTapped:) tag:3];
    }
    for (UIView *v in [_actions.subviews copy]) [v removeFromSuperview];
    [self actionButton:@"Wróć" frame:CGRectMake(0, 10, _actions.bounds.size.width, 54) sel:@selector(askBackTapped:) tag:0];
}

- (void)askMinutesTapped:(UIButton *)b { _askMinutes = b.tag; [self renderAsk]; }

- (void)askBackTapped:(id)sender {
    [self restoreKeypad];
    _state = _askBack;
    [_entry setString:@""];
    [self render];
}

// Prośba trafia do ustawień Strażnika i od razu idzie na serwer (mail do admina albo opiekunów).
- (void)askSendTapped:(UIButton *)b {
    NSString *key = SZPairKey(_askWho, self.bid);
    double now = CFAbsoluteTimeGetCurrent();
    if (now - [SZSub(@"asked")[key] doubleValue] < 600) {
        [self askBackTapped:nil];
        [self flash:@"Już poprosiłeś – poczekaj chwilę na odpowiedź."];
        return;
    }
    NSData *data = [NSData dataWithContentsOfFile:SZ_CONFIG_PATH];
    NSMutableDictionary *cfg = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainersAndLeaves format:NULL error:NULL] : nil;
    if (![cfg isKindOfClass:[NSMutableDictionary class]]) cfg = [NSMutableDictionary dictionary];
    SZMigratePeople(cfg);
    NSMutableDictionary *reqs = [cfg[@"requests"] isKindOfClass:[NSDictionary class]] ? [cfg[@"requests"] mutableCopy] : [NSMutableDictionary dictionary];
    NSMutableDictionary *r = [@{ @"by": _askWho, @"byName": SZPersonName(cfg, _askWho), @"child": @YES, @"status": @"new",
                                 @"at": @((long)(now + kCFAbsoluteTimeIntervalSince1970)), @"kind": _askKind,
                                 @"to": b.tag == 2 ? @"guardians" : @"admin" } mutableCopy];
    if (self.bid) r[@"bid"] = self.bid;
    if ([_askKind isEqualToString:@"time"]) { r[@"minutes"] = @(_askMinutes); r[@"pid"] = _askWho; }
    else r[@"level"] = @1;
    reqs[[NSString stringWithFormat:@"k%08x", arc4random()]] = r;
    cfg[@"requests"] = reqs;
    cfg[@"rev"] = @(SZInt(cfg[@"rev"], 0) + 1);
    if ([cfg writeToFile:SZ_CONFIG_PATH atomically:YES]) gConfig = cfg;
    SZSub(@"asked")[key] = @(now); gUsageDirty = YES;
    gLastSync = 0; // wyślij od razu przy następnym tyknięciu
    [self restoreKeypad];
    _state = _askBack;
    [self render];
    [self flash:b.tag == 2 ? @"📨 Prośba wysłana do opiekuna!" : @"📨 Prośba wysłana do admina!"];
}

// Easter egg: między północą a 5 rano Strażnik ziewa.
- (void)nightNote {
    NSInteger m = SZMinutesNow();
    if (m < 5 * 60) _message.text = [_message.text stringByAppendingString:@" 🌙 Strażnik ziewa… pora spać!"];
}

- (NSInteger)extendQuota {
    if (_extendLevel >= 3) return 240;
    NSInteger max = MAX(0, SZInt(SZPersonRule(gConfig, _extender, _extendLevel)[@"maxExtend"], 0));
    NSInteger used = SZInt(SZSub(@"extended")[_extender ?: @"?"], 0) + SZConfigBonus(@"by", _extender ?: @"?");
    return MAX(0, max - used);
}

- (void)renderMinutes {
    _title.text = @"Ile czasu dodać?";
    NSInteger quota = [self extendQuota];
    if (_extendLevel >= 3) {
        _message.text = @"Admin: wybierz czas albo otwórz bez limitu.";
    } else {
        _message.text = [NSString stringWithFormat:@"%@ może dziś dodać jeszcze %@.", SZPersonName(gConfig, _extender), SZFormatMinutes(quota)];
    }
    // Przyciski z minutami na miejscu klawiatury.
    _keypad.hidden = NO;
    for (UIView *v in [_keypad.subviews copy]) v.hidden = YES;
    NSMutableArray *opts = [NSMutableArray array];
    for (NSNumber *n in @[@5, @10, @15, @30, @60, @120]) if (n.integerValue <= quota) [opts addObject:n];
    if (quota > 0 && quota < 120 && ![opts containsObject:@(quota)]) [opts addObject:@(quota)];
    NSInteger i = 0;
    for (NSNumber *n in opts) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = CGRectMake((i % 2) * 155, (i / 2) * 70, 145, 60);
        [b setTitle:[@"+ " stringByAppendingString:SZFormatMinutes(n.integerValue)] forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:22];
        b.backgroundColor = [UIColor colorWithRed:0.15 green:0.45 blue:0.3 alpha:0.9];
        b.layer.cornerRadius = 12;
        b.tag = n.integerValue;
        [b addTarget:self action:@selector(minutesTapped:) forControlEvents:UIControlEventTouchUpInside];
        [b setAccessibilityIdentifier:@"szMinutes"];
        [_keypad addSubview:b];
        i++;
    }
    CGFloat w = _actions.bounds.size.width;
    if (_extendLevel >= 3) {
        CGFloat half = (w - 10) / 2;
        [self actionButton:@"Anuluj" frame:CGRectMake(0, 10, half, 54) sel:@selector(cancelTapped:) tag:0];
        [self actionButton:@"Bez limitu" frame:CGRectMake(half + 10, 10, half, 54) sel:@selector(adminOpenTapped:) tag:0];
    } else {
        [self actionButton:@"Anuluj" frame:CGRectMake(0, 10, w, 54) sel:@selector(cancelTapped:) tag:0];
    }
}

- (void)restoreKeypad {
    for (UIView *v in [_keypad.subviews copy]) {
        if ([v.accessibilityIdentifier isEqualToString:@"szMinutes"]) [v removeFromSuperview];
        else v.hidden = NO;
    }
}

- (void)flash:(NSString *)text {
    _message.text = text;
    _message.textColor = [UIColor colorWithRed:1 green:0.45 blue:0.4 alpha:1];
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
    a.fromValue = @(-12); a.toValue = @(12); a.duration = 0.06; a.autoreverses = YES; a.repeatCount = 3;
    [_dots.layer addAnimation:a forKey:@"shake"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        _message.textColor = [UIColor colorWithWhite:0.8 alpha:1];
    });
}

#pragma mark Akcje

- (void)keyTapped:(UIButton *)b {
    if (_state == SZStateMinutes) return;
    NSInteger t = b.tag;
    if (t == 9) { if (_entry.length) [_entry deleteCharactersInRange:NSMakeRange(_entry.length - 1, 1)]; }
    else if (t == 11) { [self submit]; return; }
    else if (_entry.length < 36) [_entry appendString:(t == 10 ? @"0" : [NSString stringWithFormat:@"%ld", (long)t + 1])]; // 36 = długość kodu głównego
    [self updateDots];
}

// Ustawienia bez kodu: tylko Wi-Fi i Bluetooth (pozostałe części zasłonięte w aplikacji Ustawienia).
- (void)wifiOnlyTapped:(id)sender {
    NSString *bid = self.bid;
    BOOL wasFull = gPrefsLimited != 1;
    SZSetSession(bid, _required, nil);
    SZSetPrefsLimited(YES);
    if (wasFull && self.launchMode) {
        SZKillPrefs(); // otworzy się od strony głównej
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self finishSuccess]; });
        return;
    }
    [self finishSuccess];
}

- (void)finishSuccess {
    void (^cb)(void) = self.onSuccess;
    SZHideOverlay();
    if (cb) cb();
}

- (void)cancelTapped:(id)sender {
    BOOL launch = self.launchMode;
    if (_state == SZStateMinutes || (_state == SZStatePin && _purpose == SZPurposeExtend)) {
        [self restoreKeypad];
        _state = SZStateBlocked;
        [_entry setString:@""];
        [self render];
        return;
    }
    SZHideOverlay();
    if (!launch) SZGoHome();
}

- (void)extendTapped:(id)sender {
    [self restoreKeypad];
    _purpose = SZPurposeExtend;
    _state = SZStatePin;
    [_entry setString:@""];
    [self render];
}

- (void)submit {
    double now = CFAbsoluteTimeGetCurrent();
    if (now < gLockoutUntil) {
        [self flash:[NSString stringWithFormat:@"Za dużo prób. Spróbuj za %d s.", (int)(gLockoutUntil - now) + 1]];
        [_entry setString:@""]; [self updateDots];
        return;
    }
    if (_entry.length < SZ_MIN_PIN) { [self flash:@"Kod ma co najmniej 4 cyfry."]; return; }
    if (_state == SZStateBlocked) _purpose = SZPurposeExtend; // kod wpisany na ekranie limitu = dodawanie czasu
    if (SZIsEggCode(gConfig, _entry)) {
        // Easter egg: kod-niespodzianka włącza tryb admina.
        [_entry setString:@""]; [self updateDots];
        gFailures = 0;
        _title.text = @"🥚 Znalazłeś easter egga!";
        _message.text = @"Tryb admina włączony.";
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            SZSetAdminMode(YES);
            if (self.bid && !self.launchMode) { SZHideOverlay(); return; }
            [self finishSuccess];
        });
        return;
    }
    BOOL isPi = [_entry isEqualToString:@"3141"];
    BOOL modePin = SZIsAdminModePIN(_entry);
    NSDictionary *person = SZWhoForPIN(_entry);
    NSDictionary *otp = (person || modePin) ? nil : SZOTPForPIN(gConfig, _entry); // kod jednorazowy z panelu
    if (otp) person = otp;
    NSInteger lvl = SZInt(person[@"rank"], 0);
    NSString *pid = person[@"id"]; // dla kodu jednorazowego nil: nie liczy się do limitu żadnej osoby
    [_entry setString:@""];
    [self updateDots];
    if (modePin && _purpose == SZPurposeElevate) {
        lvl = 3; // dwa stuknięcia + kod trybu admina = ta aplikacja jako admin, bez włączania trybu admina
    } else if (modePin && _purpose != SZPurposeExtend) {
        // Kod trybu admina wpisany w dowolnym polu kodu: włącz tryb admina i otwórz to, co było otwierane.
        gFailures = 0;
        SZSetAdminMode(YES);
        if (self.bid && !self.launchMode) { SZHideOverlay(); return; }
        [self finishSuccess];
        return;
    }
    if (modePin) { lvl = 3; pid = @"admin"; }
    if (_purpose == SZPurposeElevate && lvl > 0 && lvl < 2) { [self flash:@"Potrzebny kod opiekuna lub admina."]; return; }
    if (lvl == 0 && isPi) { [self flash:@"π-ękny wynik! 3,14159… ale to nie jest kod 😉"]; return; } // easter egg
    if (lvl == 0) {
        gFailures++;
        NSInteger after = MAX(1, SZInt(gConfig[@"failPhotoAfter"], 3));
        if (gFailures == after) SZCapturePhoto(@"Błędne kody na ekranie blokady"); // zdjęcie po N złych kodach
        if (gFailures >= 5) { gLockoutUntil = now + 60; SZAddAlert(@"codes", @"Pięć błędnych kodów z rzędu."); gFailures = 0; [self flash:@"Za dużo prób. Poczekaj minutę."]; }
        else [self flash:@"Błędny kod."];
        return;
    }
    gFailures = 0;

    if (otp && (_purpose == SZPurposeExtend || (_purpose == SZPurposeAny && !self.bid))) {
        [self flash:@"Kod jednorazowy tylko otwiera aplikacje."];
        return;
    }

    if (_purpose == SZPurposeAny) {
        if (!self.bid) { [self flash:@"To nie jest kod trybu admina."]; return; }
        _purpose = SZPurposeUnlock;
    }
    if (_purpose == SZPurposeElevate) _purpose = SZPurposeUnlock;

    if (_purpose == SZPurposeUnlock) {
        if (lvl < _required) {
            [self flash:@"Ten kod ma za niski poziom."];
            if (lvl == 1 && [self childMayAsk:pid]) {
                // Dziecko może poprosić o dostęp do tej aplikacji.
                _askWho = pid;
                for (UIView *v in [_actions.subviews copy]) [v removeFromSuperview];
                CGFloat w = _actions.bounds.size.width, half = (w - 10) / 2;
                [self actionButton:@"Anuluj" frame:CGRectMake(0, 10, half, 54) sel:@selector(cancelTapped:) tag:0];
                [self actionButton:@"🙋 Poproś o dostęp" frame:CGRectMake(half + 10, 10, half, 54) sel:@selector(askAccessTapped:) tag:0];
            }
            return;
        }
        SZSetSession(self.bid, lvl, pid);
        _who = pid; _session = lvl;
        if (otp) SZUseOTP(otp[@"otp"]);
        void (^next)(void) = ^{
            SZBlock block = SZCheckBlock(self.bid, lvl, pid);
            if (block != SZBlockNone) {
                _block = block; _state = SZStateBlocked;
                [self render];
                return;
            }
            [self finishSuccess];
        };
        // Easter egg: urodziny dziecka – życzenia, konfetti i dodatkowy czas (raz dziennie).
        NSDictionary *p = SZPerson(gConfig, pid);
        if (lvl == 1 && SZBirthdayToday(p) && !SZSub(@"bday")[pid]) {
            SZSub(@"bday")[pid] = @YES; gUsageDirty = YES;
            [self celebrate:SZPersonName(gConfig, pid) then:next];
            return;
        }
        // Seria dobrych dni: gratulacje i nagroda (raz, rano po zdobyciu).
        NSInteger win = SZInt(SZSub(@"streakWin")[pid ?: @""], 0);
        if (lvl == 1 && pid && win > 0 && !SZSub(@"streakShown")[pid]) {
            SZSub(@"streakShown")[pid] = @YES; gUsageDirty = YES;
            NSInteger bonus = SZInt(SZSub(@"streakBonus")[pid], 0);
            [self celebrateTitle:[NSString stringWithFormat:@"🔥 %ld dni z rzędu, %@!", (long)win, SZPersonName(gConfig, pid)]
                         message:bonus ? [NSString stringWithFormat:@"Super! Dziś masz %@ więcej w nagrodę 🏆", SZFormatMinutes(bonus)] : @"Super, trzymaj tak dalej! 🏆"
                            then:next];
            SZSpeak([NSString stringWithFormat:@"Brawo! %ld dni z rzędu.", (long)win]);
            return;
        }
        next();
        return;
    }

    // Dodawanie czasu
    if (![self level:lvl mayExtend:_block]) return;
    _extendLevel = lvl;
    _extender = pid;
    if (lvl < 3 && [self extendQuota] <= 0) { [self flash:@"Twój dzisiejszy limit dodawania czasu się skończył."]; return; }
    _state = SZStateMinutes;
    [self render];
}

- (BOOL)level:(NSInteger)lvl mayExtend:(SZBlock)block {
    if (lvl >= 3) return YES;
    if (lvl < 2) { [self flash:@"Czas może dodać tylko opiekun albo admin."]; return NO; }
    NSDictionary *lv = SZLevelCfg(lvl);
    NSDictionary *rule = SZAppRule(self.bid);
    switch (block) {
        case SZBlockAppLimit: {
            NSInteger need = MAX(1, SZInt(rule[@"extendLevel"], 1));
            if (lvl < need) { [self flash:[NSString stringWithFormat:@"Czas tej aplikacji może dodać poziom „%@” lub wyższy.", SZLevelName(gConfig, need)]]; return NO; }
            if (!SZBool(lv[@"canExtend"], NO)) { [self flash:@"Ten poziom nie może dodawać czasu."]; return NO; }
            return YES;
        }
        case SZBlockLevelLimit:
            if (lvl < _session) { [self flash:@"Potrzebny kod co najmniej tego samego poziomu."]; return NO; }
            if (!SZBool(lv[@"canExtend"], NO)) { [self flash:@"Ten poziom nie może dodawać czasu."]; return NO; }
            return YES;
        case SZBlockDay:
            [self flash:@"Blokadę na dziś zdejmie opiekun albo admin w panelu."];
            return NO;
        case SZBlockSchedule:
            [self flash:@"Teraz poza godzinami. Otworzy opiekun albo admin."];
            return NO;
        case SZBlockCategory:
            if (lvl < _session) { [self flash:@"Potrzebny kod co najmniej tego samego poziomu."]; return NO; }
            if (!SZBool(lv[@"canExtend"], NO)) { [self flash:@"Ten poziom nie może dodawać czasu."]; return NO; }
            return YES;
        case SZBlockAppHours:
        case SZBlockLevelHours:
            if (block == SZBlockLevelHours && lvl < _session) { [self flash:@"Potrzebny kod co najmniej tego samego poziomu."]; return NO; }
            if (!SZBool(lv[@"canHours"], NO)) { [self flash:@"Ten poziom nie może odblokować poza godzinami."]; return NO; }
            return YES;
        default:
            return NO;
    }
}

- (void)minutesTapped:(UIButton *)b {
    NSInteger m = b.tag;
    if (_extendLevel < 3) {
        m = MIN(m, [self extendQuota]);
        if (m <= 0) return;
        SZAdd(@"extended", _extender ?: @"?", m);
    }
    if (_who) SZAdd(@"gotExtra", _who, m); // do odznaki „Bez dogrywek”
    switch (_block) {
        case SZBlockAppLimit: {
            // Dzień zablokowany limitem 0 lub wyczerpany: dodaj tyle, by było m minut od teraz.
            NSString *key = SZPairKey(_who, self.bid);
            NSDictionary *rule = SZAppRule(self.bid);
            NSInteger limit = MAX(0, SZLimitToday(rule));
            double used = (_who ? SZUsed(@"papps", key) : SZUsed(@"apps", self.bid)) / 60.0;
            NSInteger bonus = SZInt(SZSub(@"appBonus")[key], 0) + SZConfigBonus(@"apps", self.bid) + (_who ? SZConfigBonus(@"papps", key) : 0);
            NSInteger missing = MAX(0, (NSInteger)ceil(used) - limit - bonus);
            SZAdd(@"appBonus", key, missing + m);
            break;
        }
        case SZBlockLevelLimit: {
            if (!_who) break;
            NSInteger limit = MAX(0, SZPersonLimitToday(_who, _session));
            double used = SZUsed(@"people", _who) / 60.0;
            NSInteger bonus = SZInt(SZSub(@"levelBonus")[_who], 0) + SZConfigBonus(@"people", _who);
            NSInteger missing = MAX(0, (NSInteger)ceil(used) - limit - bonus);
            SZAdd(@"levelBonus", _who, missing + m);
            break;
        }
        case SZBlockCategory: {
            NSDictionary *c = SZCategoryFor(self.bid);
            if (c) {
                NSString *cid = c[@"id"];
                NSInteger limit = MAX(0, SZInt(c[@"cat"][@"limit"], 0));
                double used = [SZSub(@"cats")[cid] doubleValue] / 60.0;
                NSInteger bonus = SZConfigBonus(@"cats", cid);
                NSInteger missing = MAX(0, (NSInteger)ceil(used) - limit - bonus);
                NSMutableDictionary *cb = SZSub(@"catBonus");
                cb[cid] = @(SZInt(cb[cid], 0) + missing + m);
            }
            break;
        }
        case SZBlockAppHours:
            SZSub(@"hoursUntil")[self.bid] = @(CFAbsoluteTimeGetCurrent() + m * 60.0);
            break;
        case SZBlockLevelHours:
            if (_who) SZSub(@"hoursUntil")[[@"P" stringByAppendingString:_who]] = @(CFAbsoluteTimeGetCurrent() + m * 60.0);
            break;
        default: break;
    }
    gUsageDirty = YES;
    SZSaveUsage();
    [self restoreKeypad];
    SZBlock next = SZCheckBlock(self.bid, _session, _who);
    if (next != SZBlockNone) { _block = next; _state = SZStateBlocked; [self render]; return; }
    [self finishSuccess];
}

- (void)adminOpenTapped:(id)sender {
    [self restoreKeypad];
    SZSetSession(self.bid, 3, @"admin");
    [self finishSuccess];
}

#pragma mark Easter eggi

- (BOOL)canBecomeFirstResponder { return YES; }

// Potrząśnięcie iPadem na ekranie „Czas minął”: kłódka spada i odbija się.
- (void)motionEnded:(UIEventSubtype)motion withEvent:(UIEvent *)event {
    if (motion != UIEventSubtypeMotionShake || _state != SZStateBlocked || _shaking) return;
    _shaking = YES;
    UILabel *lock = [[UILabel alloc] initWithFrame:CGRectMake((_box.bounds.size.width - 90) / 2, -120, 90, 90)];
    lock.text = @"🔒";
    lock.font = [UIFont systemFontOfSize:70];
    lock.textAlignment = NSTextAlignmentCenter;
    [_box addSubview:lock];
    NSString *old = _message.text;
    _message.text = @"Niezła próba 😄 Strażnik nie śpi.";
    [UIView animateWithDuration:1.1 delay:0 usingSpringWithDamping:0.35 initialSpringVelocity:0.6 options:0 animations:^{
        lock.frame = CGRectMake(lock.frame.origin.x, 150, 90, 90);
        lock.transform = CGAffineTransformMakeRotation(0.35);
    } completion:^(BOOL done) {
        [UIView animateWithDuration:0.6 delay:1.4 options:0 animations:^{ lock.alpha = 0; } completion:^(BOOL d2) {
            [lock removeFromSuperview];
            if (_state == SZStateBlocked) _message.text = old;
            _shaking = NO;
        }];
    }];
}

static UIImage *SZConfettiPiece(UIColor *c) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(8, 14), NO, 0);
    [c setFill];
    UIRectFill(CGRectMake(0, 0, 8, 14));
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

// Urodziny: życzenia z konfetti, potem dalej zwykłe otwarcie aplikacji.
- (void)celebrate:(NSString *)name then:(void (^)(void))next {
    NSInteger bonus = MAX(0, SZInt(gConfig[@"birthdayMinutes"], 30));
    [self celebrateTitle:[NSString stringWithFormat:@"🎂 Wszystkiego najlepszego, %@!", name]
                 message:bonus ? [NSString stringWithFormat:@"Dziś masz %@ więcej w prezencie od Strażnika 🎁", SZFormatMinutes(bonus)] : @"Miłego dnia! 🎁"
                    then:next];
}

// Gratulacje z konfetti, potem dalej zwykłe otwarcie aplikacji.
- (void)celebrateTitle:(NSString *)title message:(NSString *)message then:(void (^)(void))next {
    _keypad.hidden = YES; _dots.hidden = YES;
    for (UIView *v in [_actions.subviews copy]) [v removeFromSuperview];
    _title.text = title;
    _message.text = message;
    CAEmitterLayer *em = [CAEmitterLayer layer];
    em.emitterPosition = CGPointMake(self.view.bounds.size.width / 2, -10);
    em.emitterShape = kCAEmitterLayerLine;
    em.emitterSize = CGSizeMake(self.view.bounds.size.width, 1);
    NSMutableArray *cells = [NSMutableArray array];
    for (UIColor *c in @[[UIColor colorWithRed:0.95 green:0.3 blue:0.35 alpha:1], [UIColor colorWithRed:0.3 green:0.75 blue:0.45 alpha:1],
                         [UIColor colorWithRed:0.25 green:0.55 blue:0.95 alpha:1], [UIColor colorWithRed:1 green:0.8 blue:0.2 alpha:1]]) {
        CAEmitterCell *cell = [CAEmitterCell emitterCell];
        cell.contents = (__bridge id)SZConfettiPiece(c).CGImage;
        cell.birthRate = 12; cell.lifetime = 6; cell.velocity = 160; cell.velocityRange = 60;
        cell.emissionLongitude = M_PI; cell.emissionRange = M_PI / 5; cell.spin = 3; cell.spinRange = 4; cell.scaleRange = 0.4;
        [cells addObject:cell];
    }
    em.emitterCells = cells;
    [self.view.layer addSublayer:em];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ em.birthRate = 0; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [em removeFromSuperlayer];
        [self restoreKeypad];
        _dots.hidden = NO;
        next();
    });
}

@end

static void SZPresent(void (^configure)(SZPadController *pad)) {
    if (!gWindow) {
        gWindow = [[SZOverlayWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        gWindow.windowLevel = UIWindowLevelStatusBar + 100;
        gWindow.backgroundColor = [UIColor clearColor];
        gPad = [SZPadController new];
        gWindow.rootViewController = gPad;
    }
    configure(gPad);
    if (gWindow.hidden || !gPrevKey) {
        UIWindow *key = [UIApplication sharedApplication].keyWindow;
        if (key != gWindow) gPrevKey = key;
    }
    gWindow.hidden = NO;
    [gWindow makeKeyAndVisible];
}

#pragma mark - Synchronizacja ze zdalnym panelem

static NSURLSession *gURLSession;
static BOOL gSyncing;
static NSArray *gAppsCache;
static CFAbsoluteTime gAppsCacheTime;

@interface SZSyncDelegate : NSObject <NSURLSessionDelegate>
@end

@implementation SZSyncDelegate

static BOOL SZTrustOK(SecTrustRef trust) {
    SecTrustResultType res = kSecTrustResultInvalid;
    if (SecTrustEvaluate(trust, &res) != errSecSuccess) return NO;
    return res == kSecTrustResultProceed || res == kSecTrustResultUnspecified;
}

- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
 completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))done {
    if (![challenge.protectionSpace.authenticationMethod isEqualToString:@"NSURLAuthenticationMethodServerTrust"]) {
        done(NSURLSessionAuthChallengePerformDefaultHandling, nil);
        return;
    }
    SecTrustRef trust = challenge.protectionSpace.serverTrust;
    if (!SZTrustOK(trust)) {
        // iOS 9 nie zna nowych certyfikatów głównych Let's Encrypt – dodajemy je obok systemowych.
        NSMutableArray *anchors = [NSMutableArray array];
        for (NSData *der in SZAnchorData()) {
            SecCertificateRef c = SecCertificateCreateWithData(NULL, (__bridge CFDataRef)der);
            if (c) { [anchors addObject:(__bridge_transfer id)c]; }
        }
        SecTrustSetAnchorCertificates(trust, (__bridge CFArrayRef)anchors);
        SecTrustSetAnchorCertificatesOnly(trust, false);
        if (!SZTrustOK(trust)) { done(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil); return; }
    }
    done(NSURLSessionAuthChallengeUseCredential, [NSClassFromString(@"NSURLCredential") credentialForTrust:trust]);
}

@end

static NSArray *SZInstalledApps(void) {
    double now = CFAbsoluteTimeGetCurrent();
    if (gAppsCache && now - gAppsCacheTime < 1800) return gAppsCache;
    id ctl = [%c(SBApplicationController) sharedInstance];
    NSArray *all = [ctl respondsToSelector:@selector(allApplications)] ? [ctl allApplications] : nil;
    NSMutableArray *out = [NSMutableArray array];
    for (SBApplication *app in all) {
        NSString *bid = [app bundleIdentifier];
        if (!bid.length) continue;
        if ([app respondsToSelector:@selector(tags)] && [[app tags] containsObject:@"hidden"]) continue;
        NSString *name = [app respondsToSelector:@selector(displayName)] ? [app displayName] : nil;
        id proxy = [objc_getClass("LSApplicationProxy") applicationProxyForIdentifier:bid];
        BOOL user = [proxy respondsToSelector:@selector(applicationType)] && [[proxy applicationType] isEqualToString:@"User"];
        [out addObject:@{ @"bid": bid, @"name": name.length ? name : bid, @"user": @(user) }];
    }
    gAppsCache = out;
    gAppsCacheTime = now;
    [out writeToFile:SZ_APPS_PATH atomically:YES]; // lista dla aplikacji Strażnik
    return out;
}

// Usuwanie aplikacji zleconych w aplikacji Strażnik albo w panelu (tylko aplikacje użytkownika, każda raz).
static void SZProcessUninstalls(void) {
    NSDictionary *todo = gConfig[@"uninstall"];
    if (![todo isKindOfClass:[NSDictionary class]] || todo.count == 0) return;
    NSMutableDictionary *done = [[NSDictionary dictionaryWithContentsOfFile:SZ_DONE_PATH] mutableCopy] ?: [NSMutableDictionary dictionary];
    BOOL changed = NO;
    for (NSString *bid in todo) {
        double ts = [todo[bid] respondsToSelector:@selector(doubleValue)] ? [todo[bid] doubleValue] : 0;
        if ([done[bid] doubleValue] >= ts) continue;
        done[bid] = @(ts);
        changed = YES;
        id proxy = [objc_getClass("LSApplicationProxy") applicationProxyForIdentifier:bid];
        if (![proxy respondsToSelector:@selector(applicationType)] || ![[proxy applicationType] isEqualToString:@"User"]) continue;
        id ctl = [%c(SBApplicationController) sharedInstance];
        SBApplication *app = [ctl applicationWithBundleIdentifier:bid];
        if (app && [ctl respondsToSelector:@selector(uninstallApplication:)]) {
            [ctl uninstallApplication:app];
        } else {
            id ws = [objc_getClass("LSApplicationWorkspace") defaultWorkspace];
            if ([ws respondsToSelector:@selector(uninstallApplication:withOptions:)]) [ws uninstallApplication:bid withOptions:nil];
        }
        gAppsCache = nil;
    }
    if (changed) [done writeToFile:SZ_DONE_PATH atomically:YES];
}

static void SZWriteStatus(NSString *error) {
    NSMutableDictionary *st = [[NSDictionary dictionaryWithContentsOfFile:SZ_REMOTE_STATUS_PATH] mutableCopy] ?: [NSMutableDictionary dictionary];
    st[@"attempt"] = [NSDate date];
    if (error) st[@"error"] = error;
    else { [st removeObjectForKey:@"error"]; st[@"ok"] = [NSDate date]; }
    [st writeToFile:SZ_REMOTE_STATUS_PATH atomically:YES];
}

static void SZCydiaAddToSync(NSMutableDictionary *body);
static void SZCydiaSyncOK(void);
static void SZProcessCommands(void);
static void SZLocationUpdate(void);
static void SZTamperTick(void);
static void SZAddExtrasToSync(NSMutableDictionary *body);
static void SZExtrasSyncOK(void);
static void SZCapturePhoto(NSString *reason);
static NSDictionary *SZCategoryFor(NSString *bid);
static void SZPlayAlarm(void);
static void SZShowMessage(NSString *text, NSString *from);
static void SZNotice(NSString *text, NSString *from);
static void SZChatFromServer(NSDictionary *r);
static BOOL gLiveServer; // serwer ma usługę „na żywo” (mówi o tym odpowiedź synchronizacji)

static void SZSync(void) {
    if (gSyncing) return;
    NSDictionary *remote = [NSDictionary dictionaryWithContentsOfFile:SZ_REMOTE_PATH];
    if (!SZBool(remote[@"enabled"], NO)) return;
    NSString *device = remote[@"device"], *token = remote[@"token"];
    if (![device isKindOfClass:[NSString class]] || ![token isKindOfClass:[NSString class]] || device.length != 8 || token.length != 64) return;
    NSString *server = [remote[@"server"] isKindOfClass:[NSString class]] && [remote[@"server"] length] ? remote[@"server"] : SZ_DEFAULT_SERVER;
    while ([server hasSuffix:@"/"]) server = [server substringToIndex:server.length - 1];
    gServerBase = server; // do wysyłania zdjęć
    NSURL *url = [NSURL URLWithString:[server stringByAppendingString:@"/api.php"]];
    if (!url || ![url.scheme isEqualToString:@"https"]) { SZWriteStatus(@"Adres serwera musi zaczynać się od https://"); return; }

    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    body[@"action"] = @"sync";
    body[@"device"] = device;
    body[@"token"] = token;
    body[@"version"] = SZ_VERSION;
    NSInteger rev = SZInt(gConfig[@"rev"], 0);
    body[@"rev"] = @(rev);
    NSString *admin = gConfig[@"pins"][@"3"];
    if ([admin isKindOfClass:[NSString class]] && admin.length) body[@"config"] = gConfig;
    if (gUsage) body[@"usage"] = [gUsage copy];
    NSDictionary *hist = [NSDictionary dictionaryWithContentsOfFile:SZ_HISTORY_PATH];
    if (hist) body[@"history"] = hist; // do odznak w panelu
    body[@"apps"] = SZInstalledApps();
    SZCydiaAddToSync(body);
    SZAddExtrasToSync(body);
    body[@"chatSeen"] = @(SZInt([NSDictionary dictionaryWithContentsOfFile:SZ_CHAT_PATH][@"seen"], 0));
    NSData *json = [NSJSONSerialization isValidJSONObject:body] ? [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL] : nil;
    if (!json) { SZWriteStatus(@"Nie udało się przygotować danych."); return; }

    if (!gURLSession) {
        // Klasy sieciowe przez NSClassFromString: na iOS 9 leżą w CFNetwork, a SDK 10.3 przypisuje je do Foundation.
        NSURLSessionConfiguration *c = [NSClassFromString(@"NSURLSessionConfiguration") ephemeralSessionConfiguration];
        c.timeoutIntervalForRequest = 20;
        c.timeoutIntervalForResource = 40;
        c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        gURLSession = [NSClassFromString(@"NSURLSession") sessionWithConfiguration:c delegate:[SZSyncDelegate new] delegateQueue:nil];
    }
    NSMutableURLRequest *req = [NSClassFromString(@"NSMutableURLRequest") requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.HTTPBody = json;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:[@"Straznik/" stringByAppendingString:SZ_VERSION] forHTTPHeaderField:@"User-Agent"];

    gSyncing = YES;
    gLastSync = CFAbsoluteTimeGetCurrent();
    [[gURLSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSDictionary *r = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            gSyncing = NO;
            if (err || ![r isKindOfClass:[NSDictionary class]]) {
                SZWriteStatus(err ? err.localizedDescription : [NSString stringWithFormat:@"Serwer odpowiedział kodem %ld.", (long)[(NSHTTPURLResponse *)resp statusCode]]);
                return;
            }
            if (!SZBool(r[@"ok"], NO)) {
                SZWriteStatus([r[@"error"] isKindOfClass:[NSString class]] ? r[@"error"] : @"Błąd serwera.");
                return;
            }
            NSDictionary *cfg = SZNormalize(r[@"config"]);
            if ([cfg isKindOfClass:[NSDictionary class]] && [cfg[@"pins"][@"3"] length] > 0) {
                NSMutableDictionary *m = [cfg mutableCopy];
                SZMigratePeople(m);
                m[@"rev"] = @(SZInt(r[@"rev"], SZInt(cfg[@"rev"], 0)));
                if ([m writeToFile:SZ_CONFIG_PATH atomically:YES]) { gConfig = m; SZWriteWebRules(); SZProcessUninstalls(); }
            }
            SZCydiaSyncOK();
            SZExtrasSyncOK();
            SZChatFromServer(r);
            gLiveServer = SZBool(r[@"liveOn"], NO);
            SZProcessCommands();
            SZWriteStatus(nil);
        });
    }] resume];
}

#pragma mark - Tryb admina

@interface SZBannerWindow : UIWindow
@end
@implementation SZBannerWindow
@end

static SZBannerWindow *gBanner;

@interface SZBannerTarget : NSObject
@end
@implementation SZBannerTarget
- (void)tapped:(id)sender { SZSetAdminMode(NO); }
@end

static SZBannerTarget *gBannerTarget;

@interface SZBannerController : UIViewController
@end
@implementation SZBannerController
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAll; }
- (void)dismissMsg { self.view.window.hidden = YES; }
@end

// Mały przycisk „ADMIN” na środku u góry ekranu, nad wszystkimi aplikacjami. Stuknięcie = wyjście z trybu admina.
static void SZShowBanner(BOOL show) {
    if (!show) { gBanner.hidden = YES; return; }
    if (!gBanner) {
        CGRect screen = [UIScreen mainScreen].bounds;
        CGFloat w = 150, h = 30;
        gBanner = [[SZBannerWindow alloc] initWithFrame:CGRectMake((screen.size.width - w) / 2, 2, w, h)];
        gBanner.windowLevel = UIWindowLevelStatusBar + 150;
        gBanner.backgroundColor = [UIColor clearColor];
        gBanner.rootViewController = [SZBannerController new];
        gBanner.rootViewController.view.backgroundColor = [UIColor clearColor];
        gBannerTarget = [SZBannerTarget new];
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(0, 0, w, h);
        b.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        b.backgroundColor = [UIColor colorWithRed:0.75 green:0.18 blue:0.14 alpha:0.95];
        b.layer.cornerRadius = h / 2;
        b.titleLabel.font = [UIFont boldSystemFontOfSize:15];
        [b setTitle:@"ADMIN  ✕" forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [b addTarget:gBannerTarget action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
        [gBanner.rootViewController.view addSubview:b];
    }
    gBanner.hidden = NO;
}

// Komunikat u góry ekranu na kilka sekund (np. „Zostało 5 minut”). Nie przechwytuje dotyku.
@interface SZToastWindow : UIWindow
@end
@implementation SZToastWindow
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e { return nil; }
@end

static SZToastWindow *gToast;
static UILabel *gToastLabel;
static NSUInteger gToastToken;

static void SZToast(NSString *text) {
    CGRect screen = [UIScreen mainScreen].bounds;
    CGFloat w = MIN(screen.size.width - 40, 460), h = 58;
    if (!gToast) {
        gToast = [[SZToastWindow alloc] initWithFrame:CGRectMake((screen.size.width - w) / 2, 26, w, h)];
        gToast.windowLevel = UIWindowLevelStatusBar + 140;
        gToast.backgroundColor = [UIColor clearColor];
        gToast.rootViewController = [SZBannerController new];
        gToast.rootViewController.view.backgroundColor = [UIColor clearColor];
        gToastLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, w, h)];
        gToastLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        gToastLabel.backgroundColor = [UIColor colorWithRed:0.12 green:0.16 blue:0.26 alpha:0.94];
        gToastLabel.textColor = [UIColor whiteColor];
        gToastLabel.font = [UIFont boldSystemFontOfSize:19];
        gToastLabel.textAlignment = NSTextAlignmentCenter;
        gToastLabel.numberOfLines = 2;
        gToastLabel.layer.cornerRadius = 16;
        gToastLabel.clipsToBounds = YES;
        [gToast.rootViewController.view addSubview:gToastLabel];
    }
    gToast.frame = CGRectMake((screen.size.width - w) / 2, 26, w, h);
    gToastLabel.text = text;
    gToast.alpha = 0;
    gToast.hidden = NO;
    [UIView animateWithDuration:0.25 animations:^{ gToast.alpha = 1; }];
    NSUInteger token = ++gToastToken;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (token != gToastToken) return;
        [UIView animateWithDuration:0.3 animations:^{ gToast.alpha = 0; } completion:^(BOOL f) { if (token == gToastToken) gToast.hidden = YES; }];
    });
}

static NSString *SZMinutesWord(NSInteger m) {
    if (m == 1) return @"minuta";
    NSInteger last = m - (m / 10) * 10, last2 = m - (m / 100) * 100;
    if (last >= 2 && last <= 4 && !(last2 >= 12 && last2 <= 14)) return @"minuty";
    return @"minut";
}

// Ostrzeżenie 5 minut i 1 minutę przed końcem czasu (baner + głos). Po dodaniu czasu ostrzega ponownie.
static void SZMaybeWarn(NSString *bid, NSInteger sess, NSString *who) {
    if (!SZBool(gConfig[@"warn"], YES)) return;
    double rem = SZRemaining(bid, sess, who);
    if (rem < 0 || rem > 300 || rem < 1) return;
    double now = CFAbsoluteTimeGetCurrent();
    NSMutableDictionary *w = SZSub(@"warned");
    NSString *k = SZPairKey(who, bid);
    NSDictionary *prev = [w[k] isKindOfClass:[NSDictionary class]] ? w[k] : nil;
    NSInteger stage = rem <= 60 ? 2 : 1;
    // Ten sam koniec czasu (±2 min) i ten sam etap = już ostrzeżono.
    if (prev && fabs([prev[@"end"] doubleValue] - (now + rem)) < 120 && SZInt(prev[@"stage"], 0) >= stage) return;
    w[k] = @{ @"end": @(now + rem), @"stage": @(stage) };
    gUsageDirty = YES;
    NSInteger m = MAX(1, (NSInteger)ceil(rem / 60.0));
    NSString *txt = m == 1 ? @"Została 1 minuta" : [NSString stringWithFormat:@"Zostało %ld %@", (long)m, SZMinutesWord(m)];
    SZToast([NSString stringWithFormat:@"⏳ %@ – %@", txt, SZAppName(bid)]);
    SZSpeak([txt stringByAppendingString:@"."]);
}

// Ustawienia (osobny proces) czytają ten plik: w trybie admina panel Strażnika nie pyta o kod.
static void SZWriteState(void) {
    [@{ @"adminMode": @(gAdminMode), @"since": [NSDate date] } writeToFile:SZ_STATE_PATH atomically:YES];
}

static void SZSetAdminMode(BOOL on) {
    gAdminMode = on;
    if (on) SZSetPrefsLimited(NO);
    if (on) SZHideOverlay();
    SZShowBanner(on);
    if (!on) [gSessions removeAllObjects];
    SZWriteState();
    SZWriteWebRules();
}

#pragma mark - Zegar

#pragma mark - Zdalna Cydia (instalowanie, aktualizacje, restart)

// Panel dopisuje polecenia do config.commands = { cid: { action, pkg, term, at, by } }.
// iPad wykonuje każde raz, wyniki trzyma w osobnym pliku i wysyła je w synchronizacji (nie w ustawieniach).
#define SZ_CYDIA_PATH @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.cydia.plist"
#define SZ_HELPER     "/usr/libexec/straznik/szhelper"
#define SZ_APT_LOG    @"/var/mobile/Library/Logs/straznik-apt.log"
#define SZ_SELF_PKG   @"pl.juliankaluga.straznik"

extern char **environ;
static NSMutableDictionary *gCydia;      // { results: {cid: …}, upgradable: [...], aptAt, autoAt, job: {...}, pkgHash }
static BOOL gCmdBusy;
static NSString *gCmdCurrent;

static NSMutableDictionary *SZCydia(void) {
    if (!gCydia) {
        NSData *d = [NSData dataWithContentsOfFile:SZ_CYDIA_PATH];
        id pl = d ? [NSPropertyListSerialization propertyListWithData:d options:NSPropertyListMutableContainersAndLeaves format:NULL error:NULL] : nil;
        gCydia = [pl isKindOfClass:[NSMutableDictionary class]] ? pl : [NSMutableDictionary dictionary];
    }
    return gCydia;
}
static void SZCydiaSave(void) { [SZCydia() writeToFile:SZ_CYDIA_PATH atomically:YES]; }
static NSMutableDictionary *SZCydiaSub(NSString *k) {
    NSMutableDictionary *d = SZCydia()[k];
    if (![d isKindOfClass:[NSMutableDictionary class]]) { d = [d isKindOfClass:[NSDictionary class]] ? [d mutableCopy] : [NSMutableDictionary dictionary]; SZCydia()[k] = d; }
    return d;
}

// Zainstalowane pakiety z bazy dpkg (czyta każdy, bez roota).
static NSArray *SZInstalledPackages(void) {
    NSString *text = [NSString stringWithContentsOfFile:@"/var/lib/dpkg/status" encoding:NSUTF8StringEncoding error:NULL];
    if (!text) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *block in [text componentsSeparatedByString:@"\n\n"]) {
        NSMutableDictionary *f = [NSMutableDictionary dictionary];
        for (NSString *line in [block componentsSeparatedByString:@"\n"]) {
            NSRange r = [line rangeOfString:@": "];
            if (r.location == NSNotFound || [line hasPrefix:@" "]) continue;
            NSString *k = [line substringToIndex:r.location];
            if ([@[@"Package", @"Name", @"Version", @"Section", @"Status", @"Author"] containsObject:k]) f[k] = [line substringFromIndex:r.location + 2];
        }
        if (!f[@"Package"] || ![f[@"Status"] hasSuffix:@"installed"] || [f[@"Status"] rangeOfString:@"not-installed"].location != NSNotFound) continue;
        if ([f[@"Status"] hasPrefix:@"deinstall"]) continue;
        [out addObject:@{ @"id": f[@"Package"], @"name": f[@"Name"] ?: f[@"Package"], @"version": f[@"Version"] ?: @"", @"section": f[@"Section"] ?: @"" }];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"name"] caseInsensitiveCompare:b[@"name"]]; }];
    return out;
}

// Stan pakietu Strażnika w bazie dpkg, np. „install ok installed” albo „install ok half-configured” (niedokończona instalacja).
static NSString *SZSelfPackageStatus(void) {
    NSString *text = [NSString stringWithContentsOfFile:@"/var/lib/dpkg/status" encoding:NSUTF8StringEncoding error:NULL];
    if (!text) return @"brak dostępu do bazy dpkg";
    for (NSString *block in [text componentsSeparatedByString:@"\n\n"]) {
        NSArray *lines = [block componentsSeparatedByString:@"\n"];
        if (![lines containsObject:@"Package: " SZ_SELF_PKG]) continue;
        for (NSString *l in lines) if ([l hasPrefix:@"Status: "]) return [l substringFromIndex:8];
    }
    return @"nie ma w bazie dpkg";
}

// Dane do synchronizacji: lista pakietów (tylko gdy się zmieniła) i stan poleceń.
static void SZCydiaAddToSync(NSMutableDictionary *body) {
    NSArray *pk = SZInstalledPackages();
    NSString *sig = [NSString stringWithFormat:@"%lu|%@", (unsigned long)pk.count, [[pk valueForKey:@"version"] componentsJoinedByString:@","]];
    NSString *hash = SZHashPIN(sig);
    if (![SZCydia()[@"pkgHash"] isEqual:hash] || !SZCydia()[@"pkgSent"]) {
        body[@"packages"] = pk;
        SZCydia()[@"pkgHashPending"] = hash;
    }
    NSMutableDictionary *c = [NSMutableDictionary dictionary];
    c[@"results"] = SZCydiaSub(@"results");
    if (SZCydia()[@"upgradable"]) c[@"upgradable"] = SZCydia()[@"upgradable"];
    if (SZCydia()[@"aptAt"]) c[@"aptAt"] = SZCydia()[@"aptAt"];
    if (SZCydia()[@"autoAt"]) c[@"autoAt"] = SZCydia()[@"autoAt"];
    c[@"helper"] = @(access(SZ_HELPER, X_OK) == 0);
    struct stat hs; // właściciel root i setuid – bez tego pomocnik nic nie zainstaluje
    c[@"helperRoot"] = @((stat(SZ_HELPER, &hs) == 0 && hs.st_uid == 0 && (hs.st_mode & S_ISUID)) ? 1 : 0);
    c[@"selfPkg"] = SZSelfPackageStatus();
    c[@"apt"] = @(access("/usr/bin/apt-get", X_OK) == 0);
    c[@"busy"] = @(gCmdBusy);
    body[@"cydia"] = c;
}
static void SZCydiaSyncOK(void) {
    if (SZCydia()[@"pkgHashPending"]) {
        SZCydia()[@"pkgHash"] = SZCydia()[@"pkgHashPending"];
        SZCydia()[@"pkgSent"] = @YES;
        [SZCydia() removeObjectForKey:@"pkgHashPending"];
        SZCydiaSave();
    }
}

#pragma mark Czarny ekran „Cydia pracuje”

@interface SZWorkWindow : UIWindow
@property (strong) UILabel *title, *detail, *line;
@end
@implementation SZWorkWindow
@end
static SZWorkWindow *gWork;

static void SZWorkShow(NSString *detail) {
    if (!gWork) {
        gWork = [[SZWorkWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        gWork.windowLevel = UIWindowLevelStatusBar + 300;
        gWork.backgroundColor = [UIColor blackColor];
        gWork.rootViewController = [SZBannerController new];
        UIView *v = gWork.rootViewController.view;
        v.backgroundColor = [UIColor blackColor];
        CGRect b = v.bounds;
        UILabel *icon = [[UILabel alloc] initWithFrame:CGRectMake(0, b.size.height / 2 - 170, b.size.width, 80)];
        icon.text = @"📦"; icon.font = [UIFont systemFontOfSize:64]; icon.textAlignment = NSTextAlignmentCenter;
        icon.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
        [v addSubview:icon];
        gWork.title = [[UILabel alloc] initWithFrame:CGRectMake(20, b.size.height / 2 - 80, b.size.width - 40, 44)];
        gWork.title.text = @"Cydia pracuje…";
        gWork.title.font = [UIFont boldSystemFontOfSize:30];
        gWork.title.textColor = [UIColor whiteColor];
        gWork.detail = [[UILabel alloc] initWithFrame:CGRectMake(20, b.size.height / 2 - 30, b.size.width - 40, 50)];
        gWork.detail.font = [UIFont systemFontOfSize:18];
        gWork.detail.textColor = [UIColor colorWithWhite:0.8 alpha:1];
        gWork.detail.numberOfLines = 2;
        UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
        sp.center = CGPointMake(b.size.width / 2, b.size.height / 2 + 50);
        sp.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
        [sp startAnimating];
        [v addSubview:sp];
        gWork.line = [[UILabel alloc] initWithFrame:CGRectMake(20, b.size.height / 2 + 100, b.size.width - 40, 40)];
        gWork.line.font = [UIFont fontWithName:@"Menlo" size:12] ?: [UIFont systemFontOfSize:12];
        gWork.line.textColor = [UIColor colorWithWhite:0.5 alpha:1];
        gWork.line.numberOfLines = 2;
        UILabel *warn = [[UILabel alloc] initWithFrame:CGRectMake(20, b.size.height - 70, b.size.width - 40, 30)];
        warn.text = @"Nie wyłączaj iPada. Strażnik instaluje zmiany zlecone przez admina.";
        warn.font = [UIFont systemFontOfSize:14];
        warn.textColor = [UIColor colorWithWhite:0.6 alpha:1];
        warn.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
        warn.textAlignment = NSTextAlignmentCenter;
        for (UILabel *l in @[gWork.title, gWork.detail, gWork.line]) {
            l.textAlignment = NSTextAlignmentCenter;
            l.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
            [v addSubview:l];
        }
        [v addSubview:warn];
    }
    gWork.detail.text = detail;
    gWork.line.text = @"";
    gWork.hidden = NO;
}
static void SZWorkLine(NSString *line) { if (gWork && !gWork.hidden) gWork.line.text = line; }
static void SZWorkHide(void) { gWork.hidden = YES; }

#pragma mark Odliczanie do restartu (wstrzymać może tylko kod admina)

static void SZRunHelper(NSArray *args, void (^line)(NSString *), void (^done)(int, NSString *));

@interface SZRestartWindow : UIWindow
@end
@implementation SZRestartWindow
@end

@interface SZRestartController : SZBannerController
@property (assign) NSInteger left;
@property (assign) BOOL reboot;
@property (copy) NSString *cid;
@property (strong) NSTimer *timer;
@property (strong) UILabel *count, *info, *dots, *msg;
@property (strong) UIView *pad;
@property (strong) NSMutableString *entry;
@end

static SZRestartWindow *gRestart;
static void SZCommandNote(NSString *cid, NSString *note);

@implementation SZRestartController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.94];
    self.entry = [NSMutableString string];
    CGRect b = self.view.bounds;
    CGFloat cx = b.size.width / 2;
    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(20, 60, b.size.width - 40, 40)];
    t.text = self.reboot ? @"🔄 Restart iPada" : @"🔄 Restart SpringBoardu";
    t.font = [UIFont boldSystemFontOfSize:28];
    self.count = [[UILabel alloc] initWithFrame:CGRectMake(cx - 80, 110, 160, 110)];
    self.count.font = [UIFont boldSystemFontOfSize:96];
    self.info = [[UILabel alloc] initWithFrame:CGRectMake(20, 225, b.size.width - 40, 60)];
    self.info.text = @"Strażnik wprowadził zmiany zlecone przez admina. Za chwilę wszystkie aplikacje zostaną zamknięte.";
    self.info.font = [UIFont systemFontOfSize:17];
    self.info.numberOfLines = 3;
    for (UILabel *l in @[t, self.count, self.info]) {
        l.textColor = [UIColor whiteColor];
        l.textAlignment = NSTextAlignmentCenter;
        l.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleWidth;
        [self.view addSubview:l];
    }
    UIButton *stop = [UIButton buttonWithType:UIButtonTypeSystem];
    stop.frame = CGRectMake(cx - 150, 300, 300, 50);
    [stop setTitle:@"Wstrzymaj – kod admina" forState:UIControlStateNormal];
    stop.titleLabel.font = [UIFont boldSystemFontOfSize:19];
    stop.layer.cornerRadius = 12;
    stop.backgroundColor = [UIColor colorWithWhite:1 alpha:0.15];
    [stop setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    stop.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    [stop addTarget:self action:@selector(showPad) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:stop];

    self.pad = [[UIView alloc] initWithFrame:CGRectMake(cx - 130, 360, 260, 360)];
    self.pad.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    self.pad.hidden = YES;
    self.dots = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 260, 36)];
    self.dots.textColor = [UIColor whiteColor];
    self.dots.font = [UIFont boldSystemFontOfSize:26];
    self.dots.textAlignment = NSTextAlignmentCenter;
    [self.pad addSubview:self.dots];
    self.msg = [[UILabel alloc] initWithFrame:CGRectMake(0, 34, 260, 22)];
    self.msg.textColor = [UIColor colorWithRed:1 green:0.5 blue:0.5 alpha:1];
    self.msg.font = [UIFont systemFontOfSize:14];
    self.msg.textAlignment = NSTextAlignmentCenter;
    [self.pad addSubview:self.msg];
    NSArray *keys = @[@"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"9", @"⌫", @"0", @"OK"];
    for (NSUInteger i = 0; i < keys.count; i++) {
        UIButton *k = [UIButton buttonWithType:UIButtonTypeSystem];
        NSUInteger row = i / 3, col = i - row * 3;
        k.frame = CGRectMake(col * 88, 62 + row * 74, 80, 66);
        [k setTitle:keys[i] forState:UIControlStateNormal];
        k.titleLabel.font = [UIFont systemFontOfSize:28];
        [k setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        k.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
        k.layer.cornerRadius = 33;
        [k addTarget:self action:@selector(key:) forControlEvents:UIControlEventTouchUpInside];
        [self.pad addSubview:k];
    }
    [self.view addSubview:self.pad];
    [self render];
}
- (void)start {
    self.timer = [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(tick) userInfo:nil repeats:YES];
}
- (void)render {
    self.count.text = [NSString stringWithFormat:@"%ld", (long)self.left];
    NSMutableString *d = [NSMutableString string];
    for (NSUInteger i = 0; i < self.entry.length; i++) [d appendString:@"● "];
    self.dots.text = d.length ? d : @"Kod admina";
}
- (void)showPad { self.pad.hidden = NO; }
- (void)key:(UIButton *)b {
    NSString *k = [b titleForState:UIControlStateNormal];
    self.msg.text = @"";
    if ([k isEqualToString:@"⌫"]) { if (self.entry.length) [self.entry deleteCharactersInRange:NSMakeRange(self.entry.length - 1, 1)]; }
    else if ([k isEqualToString:@"OK"]) {
        NSString *h = SZHashPIN(self.entry);
        NSDictionary *pins = gConfig[@"pins"];
        if (h && ([h isEqual:pins[@"3"]] || [h isEqual:pins[@"mode"]])) { [self cancelRestart]; return; }
        self.msg.text = @"Zły kod";
        [self.entry setString:@""];
    } else if (self.entry.length < 8) [self.entry appendString:k];
    [self render];
}
- (void)cancelRestart {
    [self.timer invalidate];
    SZCommandNote(self.cid, @"Restart wstrzymany kodem admina na iPadzie.");
    gRestart.hidden = YES;
    gRestart = nil;
    SZToast(@"⏸ Restart wstrzymany. Zmiany zadziałają po następnym restarcie.");
}
- (void)tick {
    self.left--;
    [self render];
    if (self.left > 0) return;
    [self.timer invalidate];
    self.info.text = self.reboot ? @"Uruchamiam iPada ponownie…" : @"Uruchamiam SpringBoard ponownie…";
    SZGoHome(); // wyjście z aplikacji
    BOOL reboot = self.reboot;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SZRunHelper(@[reboot ? @"reboot" : @"respring"], nil, ^(int code, NSString *o) {
            if (!reboot) exit(0); // gdy pomocnik nie zadziałał – SpringBoard i tak uruchomi się ponownie
        });
    });
}
@end

// 15 sekund odliczania, potem wyjście z aplikacji i restart. Zatrzymać może tylko kod admina.
static void SZRestartCountdown(NSString *cid, BOOL reboot) {
    if (gRestart) return;
    gRestart = [[SZRestartWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    gRestart.windowLevel = UIWindowLevelStatusBar + 320;
    SZRestartController *c = [SZRestartController new];
    c.left = 15;
    c.reboot = reboot;
    c.cid = cid;
    gRestart.rootViewController = c;
    gRestart.hidden = NO;
    [gRestart makeKeyAndVisible];
    [c start];
    SZSpeak(reboot ? @"Za piętnaście sekund iPad uruchomi się ponownie." : @"Za piętnaście sekund Strażnik uruchomi ekran główny ponownie.");
}

#pragma mark Pomocnik i polecenia

// Uruchamia pomocnika (root) w tle; wyjście linia po linii i na końcu kod wyjścia z całym tekstem.
static void SZRunHelper(NSArray *args, void (^line)(NSString *), void (^done)(int, NSString *)) {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        int fds[2];
        if (pipe(fds)) { dispatch_async(dispatch_get_main_queue(), ^{ if (done) done(127, @"Nie udało się uruchomić pomocnika."); }); return; }
        posix_spawn_file_actions_t fa;
        posix_spawn_file_actions_init(&fa);
        posix_spawn_file_actions_adddup2(&fa, fds[1], 1);
        posix_spawn_file_actions_adddup2(&fa, fds[1], 2);
        posix_spawn_file_actions_addclose(&fa, fds[0]);
        NSUInteger n = args.count;
        char **argv = calloc(n + 2, sizeof(char *));
        argv[0] = strdup(SZ_HELPER);
        for (NSUInteger i = 0; i < n; i++) argv[i + 1] = strdup([args[i] UTF8String]);
        pid_t pid = 0;
        int rc = posix_spawn(&pid, SZ_HELPER, &fa, NULL, argv, environ);
        posix_spawn_file_actions_destroy(&fa);
        close(fds[1]);
        for (NSUInteger i = 0; i < n + 1; i++) free(argv[i]);
        free(argv);
        if (rc != 0) {
            close(fds[0]);
            dispatch_async(dispatch_get_main_queue(), ^{ if (done) done(127, @"Brak pomocnika Strażnika – przeinstaluj Strażnika w Cydii."); });
            return;
        }
        if (pid > 0 && [args.firstObject length] && ![@[@"search", @"upgradable", @"respring", @"reboot"] containsObject:args.firstObject]) {
            pid_t p = pid;
            dispatch_async(dispatch_get_main_queue(), ^{ SZCydiaSub(@"job")[@"pid"] = @(p); SZCydiaSave(); });
        }
        NSMutableData *all = [NSMutableData data];
        NSMutableString *partial = [NSMutableString string];
        char buf[4096];
        ssize_t r;
        while ((r = read(fds[0], buf, sizeof buf)) > 0) {
            [all appendBytes:buf length:r];
            if (all.length > 400000) [all replaceBytesInRange:NSMakeRange(0, all.length - 300000) withBytes:NULL length:0];
            NSString *chunk = [[NSString alloc] initWithBytes:buf length:r encoding:NSUTF8StringEncoding] ?: @"";
            [partial appendString:chunk];
            NSArray *lines = [partial componentsSeparatedByString:@"\n"];
            if (lines.count > 1) {
                NSString *last = lines[lines.count - 2];
                [partial setString:lines.lastObject];
                if (line && last.length) dispatch_async(dispatch_get_main_queue(), ^{ line(last); });
            }
        }
        close(fds[0]);
        int st = 0;
        waitpid(pid, &st, 0);
        int code = WIFEXITED(st) ? WEXITSTATUS(st) : 128;
        NSString *text = [[NSString alloc] initWithData:all encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:all encoding:NSISOLatin1StringEncoding] ?: @"";
        dispatch_async(dispatch_get_main_queue(), ^{ if (done) done(code, text); });
    });
}

// Kolejne kroki pomocnika; przerywa na pierwszym błędzie.
static void SZRunStepsFrom(NSArray *steps, NSUInteger i, NSMutableString *acc, void (^line)(NSString *), void (^done)(int, NSString *)) {
    if (i >= steps.count) { done(0, acc); return; }
    SZRunHelper(steps[i], line, ^(int code, NSString *o) {
        [acc appendString:o];
        if (code != 0) { done(code, acc); return; }
        SZRunStepsFrom(steps, i + 1, acc, line, done);
    });
}
static void SZRunSteps(NSArray *steps, void (^line)(NSString *), void (^done)(int, NSString *)) {
    SZRunStepsFrom(steps, 0, [NSMutableString string], line, done);
}

static NSArray *SZParseUpgradable(NSString *o) {
    NSMutableArray *list = [NSMutableArray array];
    for (NSString *l in [o componentsSeparatedByString:@"\n"]) {
        if (![l hasPrefix:@"Inst "]) continue;
        NSArray *p = [l componentsSeparatedByString:@" "];
        if (p.count < 3) continue;
        NSString *from = @"", *to = @"";
        NSRange a = [l rangeOfString:@"["], b = [l rangeOfString:@"]"];
        if (a.location != NSNotFound && b.location != NSNotFound && b.location > a.location) from = [l substringWithRange:NSMakeRange(a.location + 1, b.location - a.location - 1)];
        NSRange c = [l rangeOfString:@"("];
        if (c.location != NSNotFound) {
            NSString *rest = [l substringFromIndex:c.location + 1];
            NSRange sp = [rest rangeOfString:@" "];
            to = sp.location != NSNotFound ? [rest substringToIndex:sp.location] : rest;
        }
        [list addObject:@{ @"id": p[1], @"from": from, @"to": to }];
    }
    return list;
}

static BOOL SZOutputChanged(NSString *o) {
    return [o rangeOfString:@"Setting up "].location != NSNotFound || [o rangeOfString:@"Removing "].location != NSNotFound
        || [o rangeOfString:@"Unpacking "].location != NSNotFound;
}

static NSString *SZTail(NSString *s, NSUInteger n) { return s.length > n ? [@"…" stringByAppendingString:[s substringFromIndex:s.length - n]] : s; }

static double SZNowUnix(void) { return [[NSDate date] timeIntervalSince1970]; }

static void SZCommandResult(NSString *cid, NSDictionary *fields) {
    NSMutableDictionary *res = SZCydiaSub(@"results");
    NSMutableDictionary *r = [res[cid] isKindOfClass:[NSDictionary class]] ? [res[cid] mutableCopy] : [NSMutableDictionary dictionary];
    [r addEntriesFromDictionary:fields];
    res[cid] = r;
    // Najwyżej 25 ostatnich wyników.
    if (res.count > 25) {
        NSArray *keys = [[res allKeys] sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            return [@([res[a][@"started"] doubleValue]) compare:@([res[b][@"started"] doubleValue])];
        }];
        for (NSUInteger i = 0; i + 25 < keys.count; i++) [res removeObjectForKey:keys[i]];
    }
    SZCydiaSave();
    gLastSync = 0; // panel zobaczy wynik przy najbliższym takcie
}
static void SZCommandNote(NSString *cid, NSString *note) { if (cid) SZCommandResult(cid, @{ @"note": note }); }

static void SZRunUicache(void (^done)(void)) {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        pid_t pid = 0;
        char *argv[] = { "/usr/bin/uicache", NULL };
        if (access(argv[0], X_OK) == 0 && posix_spawn(&pid, argv[0], NULL, NULL, argv, environ) == 0) { int st; waitpid(pid, &st, 0); }
        dispatch_async(dispatch_get_main_queue(), ^{ if (done) done(); });
    });
}

static NSString *SZCommandTitle(NSDictionary *c) {
    NSString *a = c[@"action"], *pkg = [c[@"pkg"] isKindOfClass:[NSString class]] ? c[@"pkg"] : @"";
    if ([a isEqual:@"install"]) return [NSString stringWithFormat:@"Instalowanie: %@", pkg];
    if ([a isEqual:@"remove"]) return [NSString stringWithFormat:@"Usuwanie: %@", pkg];
    if ([a isEqual:@"upgrade"]) return @"Aktualizowanie wszystkich pakietów";
    if ([a isEqual:@"upgrade_self"] || [a isEqual:@"auto"]) return @"Aktualizowanie Strażnika";
    if ([a isEqual:@"sound"]) return @"Dźwięk „Znajdź iPad”";
    if ([a isEqual:@"message"]) return @"Komunikat na cały ekran";
    if ([a isEqual:@"notice"]) return @"Komunikat";
    return @"Odświeżanie źródeł";
}

static void SZFinishPackageJob(NSString *cid, int code, NSString *o);

// Wykonuje jedno polecenie z panelu.
static void SZStartCommand(NSString *cid, NSDictionary *c) {
    NSString *a = [c[@"action"] isKindOfClass:[NSString class]] ? c[@"action"] : @"";
    NSString *pkg = [c[@"pkg"] isKindOfClass:[NSString class]] ? [c[@"pkg"] lowercaseString] : @"";
    gCmdBusy = YES;
    gCmdCurrent = cid;
    SZCommandResult(cid, @{ @"action": a, @"status": @"running", @"started": @(SZNowUnix()) });
    void (^finish)(int, NSString *, NSDictionary *) = ^(int code, NSString *o, NSDictionary *extra) {
        NSMutableDictionary *f = [@{ @"status": code == 0 ? @"done" : @"error", @"code": @(code), @"finished": @(SZNowUnix()), @"log": SZTail(o, 4000) } mutableCopy];
        if (extra) [f addEntriesFromDictionary:extra];
        SZCommandResult(cid, f);
        gCmdBusy = NO;
        gCmdCurrent = nil;
    };
    if ([a isEqual:@"respring"] || [a isEqual:@"reboot"]) {
        finish(0, @"", @{ @"restart": a });
        SZRestartCountdown(cid, [a isEqual:@"reboot"]);
        return;
    }
    if ([a isEqual:@"uicache"]) { SZRunUicache(^{ finish(0, @"uicache gotowe.", nil); }); return; }
    if ([a isEqual:@"sound"]) { SZPlayAlarm(); finish(0, @"Odtwarzam dźwięk.", nil); return; }
    if ([a isEqual:@"message"] || [a isEqual:@"notice"]) {
        NSString *t = [c[@"text"] isKindOfClass:[NSString class]] ? c[@"text"] : @"";
        NSString *from = [c[@"from"] isKindOfClass:[NSString class]] && [c[@"from"] length] ? c[@"from"] : @"Rodzic";
        if ([a isEqual:@"message"]) SZShowMessage(t, from); else SZNotice(t, from);
        finish(0, @"Pokazano komunikat.", nil);
        return;
    }
    if ([a isEqual:@"search"]) {
        NSString *term = [c[@"term"] isKindOfClass:[NSString class]] ? c[@"term"] : @"";
        SZRunHelper(@[@"search", term], nil, ^(int code, NSString *o) { finish(code, o, nil); });
        return;
    }
    if ([a isEqual:@"update"]) {
        SZRunSteps(@[@[@"update"], @[@"upgradable"]], nil, ^(int code, NSString *o) {
            if (code == 0) { SZCydia()[@"upgradable"] = SZParseUpgradable(o); SZCydia()[@"aptAt"] = @(SZNowUnix()); SZCydiaSave(); }
            finish(code, o, nil);
        });
        return;
    }
    NSArray *steps = nil;
    if ([a isEqual:@"install"] && pkg.length) steps = @[@[@"install", pkg]];
    else if ([a isEqual:@"remove"] && pkg.length) steps = @[@[@"remove", pkg]];
    else if ([a isEqual:@"upgrade"]) steps = @[@[@"update"], @[@"upgrade"]];
    else if ([a isEqual:@"upgrade_self"] || [a isEqual:@"auto"]) steps = @[@[@"update"], @[@"install", SZ_SELF_PKG]];
    if (!steps) { finish(64, @"Nieznane polecenie.", nil); return; }
    // Zmiany pakietów: czarny ekran, wyjście z aplikacji, potem restart z odliczaniem.
    SZGoHome();
    SZWorkShow(SZCommandTitle(c));
    SZCydiaSub(@"job")[@"cid"] = cid;
    SZCydiaSub(@"job")[@"started"] = @(SZNowUnix());
    SZCydiaSave();
    SZRunSteps(steps, ^(NSString *l) { SZWorkLine(l); }, ^(int code, NSString *o) {
        finish(code, o, nil);
        gCmdBusy = YES; // jeszcze uicache i restart
        SZFinishPackageJob(cid, code, o);
    });
}

// Po instalacji: lista pakietów, ikony (uicache) i – gdy coś się zmieniło – restart z odliczaniem.
static void SZFinishPackageJob(NSString *cid, int code, NSString *o) {
    [SZCydia() removeObjectForKey:@"job"];
    [SZCydia() removeObjectForKey:@"pkgSent"];
    SZCydiaSave();
    BOOL changed = SZOutputChanged(o);
    if (!changed) {
        SZWorkHide();
        gCmdBusy = NO;
        SZToast(code == 0 ? @"✅ Cydia: nic do zmiany." : @"⚠️ Cydia: błąd – szczegóły w panelu.");
        return;
    }
    SZWorkLine(@"Odświeżanie ikon…");
    SZRunUicache(^{
        SZWorkHide();
        gCmdBusy = NO;
        SZCommandResult(cid, @{ @"restart": @"respring" });
        SZRestartCountdown(cid, NO);
    });
}

// Polecenia z panelu, których iPad jeszcze nie wykonał (każde raz, najstarsze pierwsze, ważne 3 dni).
static void SZProcessCommands(void) {
    if (gCmdBusy || gRestart) return;
    NSDictionary *cmds = [gConfig[@"commands"] isKindOfClass:[NSDictionary class]] ? gConfig[@"commands"] : nil;
    if (!cmds.count) return;
    NSMutableDictionary *res = SZCydiaSub(@"results");
    NSString *best = nil;
    double bestAt = 0, now = SZNowUnix();
    for (NSString *cid in cmds) {
        NSDictionary *c = cmds[cid];
        if (![c isKindOfClass:[NSDictionary class]] || res[cid] || cid.length > 24) continue;
        double at = [c[@"at"] respondsToSelector:@selector(doubleValue)] ? [c[@"at"] doubleValue] : 0;
        if (at < now - 3 * 86400) { SZCommandResult(cid, @{ @"status": @"expired", @"started": @(now) }); continue; }
        if (!best || at < bestAt) { best = cid; bestAt = at; }
    }
    if (best) SZStartCommand(best, cmds[best]);
}

// Po restarcie SpringBoardu: dokończ przerwane zadanie (pomocnik działa dalej jako osobny proces).
static void SZResumeJob(void) {
    NSDictionary *job = [SZCydia()[@"job"] isKindOfClass:[NSDictionary class]] ? SZCydia()[@"job"] : nil;
    NSString *cid = job[@"cid"];
    if (!cid) return;
    pid_t pid = (pid_t)SZInt(job[@"pid"], 0);
    if (pid > 0 && kill(pid, 0) == 0) {
        gCmdBusy = YES;
        SZWorkShow(@"Kończenie instalacji po restarcie…");
        NSString *log = [NSString stringWithContentsOfFile:SZ_APT_LOG encoding:NSUTF8StringEncoding error:NULL];
        SZWorkLine([[log componentsSeparatedByString:@"\n"] lastObject]);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ SZResumeJob(); });
        return;
    }
    NSString *log = [NSString stringWithContentsOfFile:SZ_APT_LOG encoding:NSUTF8StringEncoding error:NULL] ?: @"";
    int code = [log rangeOfString:@"\nE: "].location != NSNotFound || [log hasPrefix:@"E: "] || [log rangeOfString:@"BŁĄD"].location != NSNotFound ? 1 : 0;
    SZCommandResult(cid, @{ @"status": code ? @"error" : @"done", @"finished": @(SZNowUnix()), @"log": SZTail(log, 4000), @"note": @"Dokończone po restarcie SpringBoardu." });
    SZFinishPackageJob(cid, code, log);
}

// Autoaktualizacja Strażnika: co 6 godzin, gdy nikt nie używa aplikacji (ekran główny albo zablokowany).
static void SZAutoUpdateTick(BOOL idle) {
    if (!SZBool(gConfig[@"autoUpdate"], NO) || gCmdBusy || gRestart || !idle) return;
    double now = SZNowUnix();
    if (now - [SZCydia()[@"autoAt"] doubleValue] < 6 * 3600) return;
    if (access(SZ_HELPER, X_OK) != 0) return;
    SZCydia()[@"autoAt"] = @(now);
    SZCydiaSave();
    gCmdBusy = YES;
    SZRunSteps(@[@[@"update"], @[@"upgradable"]], nil, ^(int code, NSString *o) {
        gCmdBusy = NO;
        if (code != 0) return;
        NSArray *up = SZParseUpgradable(o);
        SZCydia()[@"upgradable"] = up;
        SZCydia()[@"aptAt"] = @(SZNowUnix());
        SZCydiaSave();
        for (NSDictionary *p in up) {
            if (![p[@"id"] isEqual:SZ_SELF_PKG]) continue;
            NSString *cid = [NSString stringWithFormat:@"auto%lx", (unsigned long)now];
            SZStartCommand(cid, @{ @"action": @"auto", @"to": p[@"to"] ?: @"" });
            return;
        }
    });
}

#pragma mark - Dodatki 1.11 (dźwięk, komunikat, lokalizacja, podgląd, alarm, zdjęcie)

// ---- Kalendarz tygodniowy: config.schedule = { "1".."7": ciąg 24 znaków 0/1 (godziny dozwolone) }
static BOOL SZScheduleBlocksNow(void) {
    NSDictionary *sch = [gConfig[@"schedule"] isKindOfClass:[NSDictionary class]] ? gConfig[@"schedule"] : nil;
    if (!sch || !SZBool(gConfig[@"scheduleOn"], NO)) return NO;
    NSString *day = sch[SZKey(SZWeekday())];
    if (![day isKindOfClass:[NSString class]] || day.length < 24) return NO;
    NSDateComponents *c = [[NSCalendar currentCalendar] components:NSCalendarUnitHour fromDate:[NSDate date]];
    unichar ch = [day characterAtIndex:MAX(0, MIN(23, c.hour))];
    return ch == '0'; // 0 = godzina zablokowana
}

// ---- Limit kategorii: config.categories = { catId: { name, limit, apps:[bid] } }
static NSDictionary *SZCategoryFor(NSString *bid) {
    NSDictionary *cats = [gConfig[@"categories"] isKindOfClass:[NSDictionary class]] ? gConfig[@"categories"] : nil;
    for (NSString *cid in cats) {
        NSArray *apps = [cats[cid][@"apps"] isKindOfClass:[NSArray class]] ? cats[cid][@"apps"] : nil;
        if ([apps containsObject:bid]) return @{ @"id": cid, @"cat": cats[cid] };
    }
    return nil;
}
// Zwraca YES, gdy kategoria aplikacji wyczerpała dziś wspólny limit.
static BOOL SZCategoryBlocked(NSString *bid) {
    NSDictionary *c = SZCategoryFor(bid);
    if (!c) return NO;
    NSInteger limit = SZInt(c[@"cat"][@"limit"], 0);
    if (limit <= 0) return NO;
    NSString *cid = c[@"id"];
    double used = [SZSub(@"cats")[cid] doubleValue];
    double allowed = (limit + SZConfigBonus(@"cats", cid) + SZInt(SZSub(@"catBonus")[cid], 0)) * 60.0;
    return used >= allowed;
}

#pragma mark Dźwięk „Znajdź iPad”

static id gAlarmPlayer;
// Generuje krótki głośny sygnał WAV (naprzemienne tony) do zapętlenia.
static NSData *SZAlarmWav(void) {
    int rate = 44100, secs = 2, n = rate * secs;
    int dataLen = n * 2;
    NSMutableData *d = [NSMutableData dataWithCapacity:44 + dataLen];
    #define PUT32(v) { unsigned int _x = (v); [d appendBytes:&_x length:4]; }
    #define PUT16(v) { unsigned short _x = (v); [d appendBytes:&_x length:2]; }
    [d appendBytes:"RIFF" length:4]; PUT32(36 + dataLen); [d appendBytes:"WAVE" length:4];
    [d appendBytes:"fmt " length:4]; PUT32(16); PUT16(1); PUT16(1); PUT32(rate); PUT32(rate * 2); PUT16(2); PUT16(16);
    [d appendBytes:"data" length:4]; PUT32(dataLen);
    for (int i = 0; i < n; i++) {
        double freq = ((i / (rate / 2)) % 2) ? 1100.0 : 760.0; // na przemian wysoki/niski
        double s = sin(2.0 * M_PI * freq * i / rate);
        short v = (short)(s * 30000);
        [d appendBytes:&v length:2];
    }
    return d;
    #undef PUT32
    #undef PUT16
}
static void SZPlayAlarm(void) {
    dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
    Class Sess = NSClassFromString(@"AVAudioSession"), Player = NSClassFromString(@"AVAudioPlayer");
    if (Sess) {
        id s = [Sess sharedInstance];
        [s setCategory:@"AVAudioSessionCategoryPlayback" error:NULL]; // gra mimo wyciszenia
        [s setActive:YES error:NULL];
    }
    if (!Player) return;
    id p = [[Player alloc] initWithData:SZAlarmWav() error:NULL];
    if (!p) return;
    gAlarmPlayer = p;
    [p setNumberOfLoops:14]; // ~30 s
    [p setVolume:1.0];
    [p play];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (gAlarmPlayer == p) { [p stop]; gAlarmPlayer = nil; }
    });
}

#pragma mark Komunikat na ekranie

// Cały ekran z dużym napisem; OK działa dopiero po 5 sekundach.
@interface SZMsgController : SZBannerController
@property (strong) UIButton *ok;
@property (assign) NSInteger left;
@property (strong) NSTimer *timer;
@end
@implementation SZMsgController
- (void)tick {
    self.left--;
    if (self.left > 0) { [self.ok setTitle:[NSString stringWithFormat:@"OK (%ld)", (long)self.left] forState:UIControlStateNormal]; return; }
    [self.timer invalidate];
    self.ok.enabled = YES;
    self.ok.alpha = 1;
    [self.ok setTitle:@"OK" forState:UIControlStateNormal];
}
- (void)close { [self.timer invalidate]; self.view.window.hidden = YES; }
@end

@interface SZMsgWindow : UIWindow
@end
@implementation SZMsgWindow
@end
static SZMsgWindow *gMsgWin;

static void SZShowMessage(NSString *text, NSString *from) {
    if (!text.length) return;
    gMsgWin = [[SZMsgWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    gMsgWin.windowLevel = UIWindowLevelStatusBar + 260;
    SZMsgController *mc = [SZMsgController new];
    gMsgWin.rootViewController = mc;
    UIView *v = mc.view;
    v.backgroundColor = [UIColor colorWithRed:0.05 green:0.09 blue:0.19 alpha:0.97];
    CGRect b = v.bounds;
    UILabel *head = [[UILabel alloc] initWithFrame:CGRectMake(24, 50, b.size.width - 48, 40)];
    head.text = [NSString stringWithFormat:@"💬 Wiadomość od: %@", from];
    head.font = [UIFont boldSystemFontOfSize:22];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(24, 110, b.size.width - 48, b.size.height - 260)];
    l.text = text;
    l.numberOfLines = 0;
    l.adjustsFontSizeToFitWidth = YES;
    l.minimumScaleFactor = 0.4;
    l.font = [UIFont boldSystemFontOfSize:b.size.width > 600 ? 54 : 38];
    for (UILabel *x in @[head, l]) {
        x.textColor = [UIColor whiteColor];
        x.textAlignment = NSTextAlignmentCenter;
        x.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [v addSubview:x];
    }
    UIButton *ok = [UIButton buttonWithType:UIButtonTypeSystem];
    ok.frame = CGRectMake(b.size.width / 2 - 120, b.size.height - 130, 240, 70);
    ok.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin;
    ok.titleLabel.font = [UIFont boldSystemFontOfSize:30];
    [ok setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [ok setTitleColor:[UIColor colorWithWhite:1 alpha:0.6] forState:UIControlStateDisabled];
    ok.backgroundColor = [UIColor colorWithRed:0.2 green:0.55 blue:0.95 alpha:1];
    ok.layer.cornerRadius = 16;
    ok.enabled = NO;
    ok.alpha = 0.6;
    [ok setTitle:@"OK (5)" forState:UIControlStateNormal];
    [ok addTarget:mc action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [v addSubview:ok];
    mc.ok = ok;
    mc.left = 5;
    mc.timer = [NSTimer scheduledTimerWithTimeInterval:1 target:mc selector:@selector(tick) userInfo:nil repeats:YES];
    gMsgWin.hidden = NO;
    [gMsgWin makeKeyAndVisible];
    SZSpeak([NSString stringWithFormat:@"Wiadomość od: %@. %@", from, text]);
}

// Komunikat „tylko pokaż”: pasek u góry na 10 s (do 4 linii), z głosem; nie zasłania ekranu.
@interface SZNoticeWindow : UIWindow
@end
@implementation SZNoticeWindow
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e { return nil; }
@end
static SZNoticeWindow *gNotice;
static NSUInteger gNoticeToken;
static void SZNotice(NSString *text, NSString *from) {
    if (!text.length) return;
    CGRect screen = [UIScreen mainScreen].bounds;
    CGFloat w = MIN(screen.size.width - 30, 560);
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, w, 10)];
    l.text = [NSString stringWithFormat:@"💬 %@: %@", from, text];
    l.numberOfLines = 4;
    l.font = [UIFont boldSystemFontOfSize:19];
    l.textColor = [UIColor whiteColor];
    l.textAlignment = NSTextAlignmentCenter;
    CGFloat h = MIN(140, [l sizeThatFits:CGSizeMake(w - 30, 200)].height + 26);
    l.frame = CGRectMake(15, 0, w - 30, h);
    if (!gNotice) {
        gNotice = [[SZNoticeWindow alloc] initWithFrame:CGRectZero];
        gNotice.windowLevel = UIWindowLevelStatusBar + 150;
        gNotice.rootViewController = [SZBannerController new];
    }
    gNotice.frame = CGRectMake((screen.size.width - w) / 2, 26, w, h);
    UIView *v = gNotice.rootViewController.view;
    for (UIView *x in [v.subviews copy]) [x removeFromSuperview];
    v.backgroundColor = [UIColor colorWithRed:0.12 green:0.32 blue:0.62 alpha:0.96];
    v.layer.cornerRadius = 16;
    v.clipsToBounds = YES;
    [v addSubview:l];
    gNotice.alpha = 0;
    gNotice.hidden = NO;
    [UIView animateWithDuration:0.25 animations:^{ gNotice.alpha = 1; }];
    SZSpeak([NSString stringWithFormat:@"%@: %@", from, text]);
    NSUInteger token = ++gNoticeToken;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (token != gNoticeToken) return;
        [UIView animateWithDuration:0.3 animations:^{ gNotice.alpha = 0; } completion:^(BOOL f) { if (token == gNoticeToken) gNotice.hidden = YES; }];
    });
}

// Czat: nowe wiadomości od rodziców pokazujemy jako pasek; czytanie i odpowiadanie – w panelu (logowanie kodem dziecka).
static void SZChatFromServer(NSDictionary *r) {
    if (SZBool(r[@"chatHot"], NO)) gChatHotUntil = CFAbsoluteTimeGetCurrent() + 900;
    NSMutableDictionary *st = [[NSDictionary dictionaryWithContentsOfFile:SZ_CHAT_PATH] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSInteger seen = SZInt(st[@"seen"], 0);
    NSArray *list = [r[@"chatNew"] isKindOfClass:[NSArray class]] ? r[@"chatNew"] : @[];
    if (!st[@"seen"]) {
        // Pierwsze połączenie: nie pokazujemy starych wiadomości.
        st[@"seen"] = @(MAX(seen, SZInt(r[@"chatLast"], 0)));
        [st writeToFile:SZ_CHAT_PATH atomically:YES];
        return;
    }
    NSInteger maxId = seen;
    NSDictionary *last = nil;
    for (NSDictionary *m in list) {
        if (![m isKindOfClass:[NSDictionary class]] || SZInt(m[@"id"], 0) <= seen) continue;
        maxId = MAX(maxId, SZInt(m[@"id"], 0));
        last = m;
    }
    if (!last) return;
    st[@"seen"] = @(maxId);
    [st writeToFile:SZ_CHAT_PATH atomically:YES];
    NSString *kid = SZPersonName(gConfig, last[@"kid"]);
    NSString *text = [last[@"text"] isKindOfClass:[NSString class]] ? last[@"text"] : @"";
    SZNotice([text stringByAppendingFormat:@"  (czat%@%@)", kid.length ? @" – " : @"", kid ?: @""], [last[@"from"] isKindOfClass:[NSString class]] ? last[@"from"] : @"Rodzic");
    if (list.count >= 10) gLastSync = 0; // może być więcej wiadomości – pobierz od razu
}

#pragma mark Lokalizacja

@interface SZLocDelegate : NSObject
@property (strong) id manager;
@property (strong) NSDictionary *last;
@end
static SZLocDelegate *gLoc;
@implementation SZLocDelegate
- (void)locationManager:(id)m didUpdateLocations:(NSArray *)locs {
    id loc = locs.lastObject;
    if (!loc) return;
    struct { double lat, lng; } coord = {0, 0};
    NSValue *cv = [loc valueForKey:@"coordinate"]; // CLLocationCoordinate2D
    if (![cv isKindOfClass:[NSValue class]]) return;
    [cv getValue:&coord];
    double acc = [[loc valueForKey:@"horizontalAccuracy"] doubleValue];
    self.last = @{ @"lat": @(coord.lat), @"lng": @(coord.lng), @"acc": @(acc), @"at": @(floor(SZNowUnix())) };
}
- (void)locationManager:(id)m didFailWithError:(id)e {}
@end
static void SZLocationUpdate(void) {
    if (!SZBool(gConfig[@"locate"], NO)) { if (gLoc.manager) { [gLoc.manager stopUpdatingLocation]; gLoc = nil; } return; }
    Class CLM = NSClassFromString(@"CLLocationManager");
    if (!CLM) return;
    if (!gLoc) {
        gLoc = [SZLocDelegate new];
        id m = [CLM new];
        ((void (*)(id, SEL, id))objc_msgSend)(m, @selector(setDelegate:), gLoc);
        if ([m respondsToSelector:@selector(setDesiredAccuracy:)]) [m setDesiredAccuracy:100.0];
        if ([m respondsToSelector:@selector(requestAlwaysAuthorization)]) [m requestAlwaysAuthorization];
        gLoc.manager = m;
    }
    [gLoc.manager startUpdatingLocation];
}

#pragma mark Zdjęcie po złych kodach

static id gCapSession;
static BOOL gCapturing;
// Wysyła zdjęcie (base64 JPEG) do panelu: akcja "photo".
static void SZUploadPhoto(NSData *jpeg, NSString *reason) {
    if (!gServerBase.length || !jpeg.length) return;
    NSString *dev = [[NSDictionary dictionaryWithContentsOfFile:SZ_REMOTE_PATH] objectForKey:@"device"];
    NSString *tok = [[NSDictionary dictionaryWithContentsOfFile:SZ_REMOTE_PATH] objectForKey:@"token"];
    if (!dev || !tok) return;
    NSDictionary *body = @{ @"action": @"photo", @"device": dev, @"token": tok, @"reason": reason ?: @"",
                            @"image": [jpeg base64EncodedStringWithOptions:0], @"at": @(floor(SZNowUnix())) };
    NSData *json = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
    if (!json) return;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[gServerBase stringByAppendingString:@"/api.php"]]];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"Straznik" forHTTPHeaderField:@"X-Requested-With"];
    req.HTTPBody = json;
    Class Sess = NSClassFromString(@"NSURLSession");
    id session = [Sess respondsToSelector:@selector(sharedSession)] ? [Sess sharedSession] : nil;
    id task = [session dataTaskWithRequest:req];
    if (task) [task resume];
}
static void SZCapturePhoto(NSString *reason) {
    if (!SZBool(gConfig[@"failPhoto"], NO) || gCapturing) return;
    dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
    Class Session = NSClassFromString(@"AVCaptureSession"), Device = NSClassFromString(@"AVCaptureDevice"),
          Input = NSClassFromString(@"AVCaptureDeviceInput"), Output = NSClassFromString(@"AVCaptureStillImageOutput"), Img = NSClassFromString(@"AVCaptureStillImageOutput");
    if (!Session || !Device || !Input || !Output) return;
    id front = nil;
    for (id dev in [Device devicesWithMediaType:@"vide"]) if ([[dev valueForKey:@"position"] integerValue] == 2) front = dev; // 2 = przednia
    if (!front) return;
    id in = [Input deviceInputWithDevice:front error:NULL];
    id sess = [Session new], out = [Output new];
    if (![sess canAddInput:in]) return;
    [sess addInput:in];
    if ([sess canAddOutput:out]) [sess addOutput:out]; else return;
    gCapSession = sess;
    gCapturing = YES;
    [sess startRunning];
    id conn = [out connectionWithMediaType:@"vide"];
    if (!conn) { [sess stopRunning]; gCapSession = nil; gCapturing = NO; return; }
    // Chwila na ekspozycję, potem zrób zdjęcie.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        {
            [out captureStillImageAsynchronouslyFromConnection:conn completionHandler:^(id buf, id err) {
                NSData *jpeg = buf ? [Img jpegStillImageNSDataRepresentation:buf] : nil;
                if (jpeg) {
                    // zmniejsz do ~640 px
                    UIImage *im = [UIImage imageWithData:jpeg];
                    CGFloat sc = im.size.width > 640 ? 640.0 / im.size.width : 1.0;
                    if (sc < 1.0) {
                        UIGraphicsBeginImageContext(CGSizeMake(im.size.width * sc, im.size.height * sc));
                        [im drawInRect:CGRectMake(0, 0, im.size.width * sc, im.size.height * sc)];
                        im = UIGraphicsGetImageFromCurrentImageContext();
                        UIGraphicsEndImageContext();
                    }
                    SZUploadPhoto(UIImageJPEGRepresentation(im, 0.5), reason);
                }
                [sess stopRunning];
                gCapSession = nil; gCapturing = NO;
            }];
        }
    });
}

#pragma mark Alarm o próbie obejścia (zmiana zegara, serie złych kodów)

static NSMutableDictionary *gAlerts;  // wysyłane w synchronizacji, czyszczone po OK
static void SZAddAlert(NSString *kind, NSString *detail) {
    if (!SZBool(gConfig[@"tamper"], NO)) return;
    if (!gAlerts) { NSMutableDictionary *a = [[NSDictionary dictionaryWithContentsOfFile:SZ_ALERTS_PATH] mutableCopy]; gAlerts = a ?: [NSMutableDictionary dictionary]; }
    NSMutableArray *list = [gAlerts[@"list"] isKindOfClass:[NSArray class]] ? [gAlerts[@"list"] mutableCopy] : [NSMutableArray array];
    [list addObject:@{ @"kind": kind, @"detail": detail ?: @"", @"at": @(floor(SZNowUnix())) }];
    if (list.count > 50) [list removeObjectsInRange:NSMakeRange(0, list.count - 50)];
    gAlerts[@"list"] = list;
    [gAlerts writeToFile:SZ_ALERTS_PATH atomically:YES];
    gLastSync = 0;
}
// Wykrywanie ręcznej zmiany zegara: porównujemy czas ścienny z czasem pracy systemu (monotoniczny).
static void SZTamperTick(void) {
    if (!SZBool(gConfig[@"tamper"], NO)) return;
    static double lastWall, lastUptime;
    double wall = SZNowUnix();
    double uptime = [[NSProcessInfo processInfo] systemUptime];
    if (lastWall > 0) {
        double expected = lastWall + (uptime - lastUptime);
        double diff = wall - expected;
        if (fabs(diff) > 600) // skok większy niż 10 min = ręczna zmiana zegara
            SZAddAlert(@"clock", [NSString stringWithFormat:@"Zegar przesunięty o %ld min.", (long)(diff / 60)]);
    }
    lastWall = wall;
    lastUptime = uptime;
}

#pragma mark Dane do synchronizacji (podgląd, lokalizacja, alarmy)

static BOOL SZOnWifi(void);

// Co się teraz dzieje na iPadzie: aplikacja, osoba, ile czasu zostało, bateria, Wi-Fi.
static NSDictionary *SZLiveInfo(void) {
    SpringBoard *sb = (SpringBoard *)[UIApplication sharedApplication];
    SBApplication *front = [sb respondsToSelector:@selector(_accessibilityFrontMostApplication)] ? [sb _accessibilityFrontMostApplication] : nil;
    NSString *bid = [front bundleIdentifier];
    id lsm = [%c(SBLockScreenManager) sharedInstance];
    BOOL locked = [lsm respondsToSelector:@selector(isUILocked)] && [lsm isUILocked];
    NSMutableDictionary *live = [NSMutableDictionary dictionary];
    live[@"at"] = @(floor(SZNowUnix()));
    live[@"locked"] = @(locked);
    live[@"admin"] = @(gAdminMode);
    live[@"wifi"] = @(SZOnWifi());
    if (locked) live[@"app"] = @"Ekran zablokowany";
    else if (bid) { live[@"bid"] = bid; live[@"app"] = SZAppName(bid) ?: bid; }
    else live[@"app"] = @"Ekran główny";
    UIDevice *dv = [UIDevice currentDevice];
    dv.batteryMonitoringEnabled = YES;
    if (dv.batteryLevel >= 0) live[@"battery"] = @((int)(dv.batteryLevel * 100));
    live[@"charging"] = @(dv.batteryState == UIDeviceBatteryStateCharging || dv.batteryState == UIDeviceBatteryStateFull);
    if (bid && !locked) {
        NSString *who = SZSessionWho(bid);
        NSString *name = who ? SZPersonName(gConfig, who) : nil;
        if (name) live[@"who"] = name;
        double left = gAdminMode ? -1 : SZRemaining(bid, SZSessionLevel(bid, bid), who);
        if (left >= 0) live[@"left"] = @((int)left);
    }
    return live;
}

static void SZAddExtrasToSync(NSMutableDictionary *body) {
    body[@"live"] = SZLiveInfo();
    if (gLoc.last) body[@"location"] = gLoc.last;
    if (gAlerts[@"list"]) body[@"alerts"] = gAlerts[@"list"];
}
static void SZExtrasSyncOK(void) {
    if (gAlerts[@"list"]) { [gAlerts removeObjectForKey:@"list"]; [[NSFileManager defaultManager] removeItemAtPath:SZ_ALERTS_PATH error:NULL]; }
}

#pragma mark - Połączenie na żywo (1.18)

// iPad trzyma jedno długie zapytanie do serwera. Serwer odpowiada od razu, gdy jest polecenie, wiadomość albo zmiana ustawień –
// wtedy robimy zwykłą synchronizację. Bez usługi na serwerze zostaje synchronizacja co kilka minut.
static NSURLSession *gLiveSession;
static BOOL gPolling, gWatching, gStateBusy;
static double gPollNext, gPollDelay = 5, gStateAt;   // czas pracy systemu (nie zegar – ten można przestawić)
static NSInteger gWokeRev = -1, gWokeChat = -1;      // przy jakim stanie serwer ostatnio nas obudził

static BOOL SZOnWifi(void) {
    static SCNetworkReachabilityRef ref;
    if (!ref) {
        struct sockaddr_in a;
        memset(&a, 0, sizeof(a));
        a.sin_len = sizeof(a);
        a.sin_family = AF_INET;
        ref = SCNetworkReachabilityCreateWithAddress(NULL, (const struct sockaddr *)&a);
    }
    SCNetworkReachabilityFlags f = 0;
    if (!ref || !SCNetworkReachabilityGetFlags(ref, &f)) return NO;
    return (f & kSCNetworkReachabilityFlagsReachable) && !(f & kSCNetworkReachabilityFlagsConnectionRequired) && !(f & kSCNetworkReachabilityFlagsIsWWAN);
}

// Bez Wi-Fi, przy oszczędzaniu baterii i poniżej 10% (bez ładowarki) nie trzymamy połączenia.
static BOOL SZLiveAllowed(void) {
    if (!SZOnWifi()) return NO;
    NSProcessInfo *pi = [NSProcessInfo processInfo];
    SEL low = NSSelectorFromString(@"isLowPowerModeEnabled");
    if ([pi respondsToSelector:low] && ((BOOL (*)(id, SEL))objc_msgSend)(pi, low)) return NO;
    UIDevice *dv = [UIDevice currentDevice];
    dv.batteryMonitoringEnabled = YES;
    return !(dv.batteryLevel >= 0 && dv.batteryLevel < 0.10f && dv.batteryState == UIDeviceBatteryStateUnplugged);
}

static NSMutableURLRequest *SZLiveRequest(NSString *path, NSInteger *rev, NSInteger *chat) {
    NSDictionary *remote = [NSDictionary dictionaryWithContentsOfFile:SZ_REMOTE_PATH];
    NSString *device = remote[@"device"], *token = remote[@"token"];
    if (!SZBool(remote[@"enabled"], NO) || !gServerBase.length || ![device isKindOfClass:[NSString class]] || ![token isKindOfClass:[NSString class]]) return nil;
    NSString *u = [NSString stringWithFormat:@"%@/live/%@?device=%@", gServerBase, path, device];
    if (rev) {
        *rev = SZInt(gConfig[@"rev"], 0);
        *chat = SZInt([NSDictionary dictionaryWithContentsOfFile:SZ_CHAT_PATH][@"seen"], 0);
        u = [u stringByAppendingFormat:@"&rev=%ld&chat=%ld&watch=%d", (long)*rev, (long)*chat, gWatching ? 1 : 0];
    }
    NSURL *url = [NSURL URLWithString:u];
    if (!url) return nil;
    if (!gLiveSession) {
        NSURLSessionConfiguration *c = [NSClassFromString(@"NSURLSessionConfiguration") ephemeralSessionConfiguration];
        c.timeoutIntervalForRequest = 75;
        c.timeoutIntervalForResource = 90;
        c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        gLiveSession = [NSClassFromString(@"NSURLSession") sessionWithConfiguration:c delegate:[SZSyncDelegate new] delegateQueue:nil];
    }
    NSMutableURLRequest *req = [NSClassFromString(@"NSMutableURLRequest") requestWithURL:url];
    [req setValue:token forHTTPHeaderField:@"X-SZ-Token"]; // w nagłówku, żeby nie trafiał do logów serwera
    [req setValue:[@"Straznik/" stringByAppendingString:SZ_VERSION] forHTTPHeaderField:@"User-Agent"];
    return req;
}

static void SZLiveSend(NSURLRequest *req, void (^done)(NSDictionary *r)) {
    [[gLiveSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSDictionary *r = data && !err ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        BOOL ok = [r isKindOfClass:[NSDictionary class]] && SZBool(r[@"ok"], NO);
        dispatch_async(dispatch_get_main_queue(), ^{ done(ok ? r : nil); });
    }] resume];
}

static void SZPollFailed(double now) {
    gWatching = NO;
    gPollNext = now + gPollDelay;
    gPollDelay = MIN(60, gPollDelay * 2); // 5, 10, 20, 40, 60 s
}

static void SZLiveTick(void) {
    if (!gLiveServer) return;
    double now = [[NSProcessInfo processInfo] systemUptime];
    // Ktoś ma otwarty panel: co 5 s wysyłamy, co jest na ekranie. Gdy przestanie patrzeć, serwer odpowie watch = NO.
    if (gWatching && !gStateBusy && now - gStateAt >= 5) {
        gStateAt = now;
        NSMutableURLRequest *req = SZLiveRequest(@"state", NULL, NULL);
        NSData *json = req ? [NSJSONSerialization dataWithJSONObject:SZLiveInfo() options:0 error:NULL] : nil;
        if (json) {
            req.HTTPMethod = @"POST";
            req.HTTPBody = json;
            req.timeoutInterval = 15;
            [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
            gStateBusy = YES;
            SZLiveSend(req, ^(NSDictionary *r) { gStateBusy = NO; if (!SZBool(r[@"watch"], NO)) gWatching = NO; });
        }
    }
    if (gPolling || gSyncing || gLastSync == 0 || now < gPollNext) return;
    if (!SZLiveAllowed()) { gWatching = NO; gPollNext = now + 10; return; }
    NSInteger rev = 0, chat = 0;
    NSMutableURLRequest *req = SZLiveRequest(@"poll", &rev, &chat);
    if (!req) { gPollNext = now + 60; return; }
    gPolling = YES;
    SZLiveSend(req, ^(NSDictionary *r) {
        double t = [[NSProcessInfo processInfo] systemUptime];
        gPolling = NO;
        if (!r) { SZPollFailed(t); return; }
        gWatching = SZBool(r[@"watch"], NO);
        if (!SZBool(r[@"sync"], NO)) { gPollDelay = 5; gPollNext = t + 1; return; }
        gLastSync = 0; // zsynchronizuj przy najbliższym tyknięciu (do 1 s)
        if (rev == gWokeRev && chat == gWokeChat) { SZPollFailed(t); return; } // poprzednia synchronizacja nic nie dała – nie kręć się w kółko
        gWokeRev = rev; gWokeChat = chat;
        gPollDelay = 5;
        gPollNext = t + 1;
    });
}

#pragma mark - Nagrody za naukę (integracja ze Skokiem)

// Skok zapisuje zdarzenia (lekcja, egzamin, skok) w pliku straznik-zdarzenia.json w swoim folderze Dokumenty.
// Strażnik czyta go co kilka sekund, daje czas według ustawień admina i odpisuje wynik w straznik-nagrody.json.
#define SZ_LEARN_EVENTS  @"straznik-zdarzenia.json"
#define SZ_LEARN_RESULTS @"straznik-nagrody.json"
#define SZ_LEARN_STATE   @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.learn.plist"
#define SZ_LEARN_NOTIFY  "pl.juliankaluga.straznik/skok"

static NSArray *gLearnDirs;            // [{dir, bid}]
static CFAbsoluteTime gLearnDirsAt, gLearnCheckAt;
static NSMutableDictionary *gLearnMtimes;

static NSDictionary *SZLearnConfig(void) {
    return [gConfig[@"learn"] isKindOfClass:[NSDictionary class]] ? gConfig[@"learn"] : @{};
}

// Foldery Dokumenty wszystkich zainstalowanych wersji Skoku (z Cydii: /var/mobile/Documents; z IPA: kontener aplikacji).
static NSArray *SZLearnDirs(void) {
    if (gLearnDirs && CFAbsoluteTimeGetCurrent() - gLearnDirsAt < 120) return gLearnDirs;
    NSMutableArray *dirs = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    Class WS = NSClassFromString(@"LSApplicationWorkspace");
    id ws = [WS respondsToSelector:@selector(defaultWorkspace)] ? [WS performSelector:@selector(defaultWorkspace)] : nil;
    NSArray *apps = [ws respondsToSelector:@selector(allInstalledApplications)] ? [ws performSelector:@selector(allInstalledApplications)] : nil;
    for (id proxy in apps) {
        NSString *bid = [proxy respondsToSelector:@selector(applicationIdentifier)] ? [proxy performSelector:@selector(applicationIdentifier)] : nil;
        if (![bid isKindOfClass:[NSString class]] || ![bid hasPrefix:@"pl.skok."]) continue;
        NSURL *data = [proxy respondsToSelector:@selector(dataContainerURL)] ? [proxy performSelector:@selector(dataContainerURL)] : nil;
        NSString *dir = [data isKindOfClass:[NSURL class]] && data.path.length && ![data.path isEqualToString:@"/var/mobile"]
            ? [data.path stringByAppendingPathComponent:@"Documents"] : @"/var/mobile/Documents";
        if ([seen containsObject:dir]) continue;
        [seen addObject:dir];
        [dirs addObject:@{ @"dir": dir, @"bid": bid }];
    }
    gLearnDirs = dirs;
    gLearnDirsAt = CFAbsoluteTimeGetCurrent();
    return dirs;
}

// Komu dać czas: dziecku, które otworzyło Skok swoim kodem, albo dziecku wybranemu przez admina, albo jedynemu dziecku.
static NSString *SZLearnChild(NSString *bid) {
    NSString *who = SZSessionWho(bid);
    if (who && SZInt(SZPerson(gConfig, who)[@"rank"], 1) == 1) return who;
    NSString *pid = SZLearnConfig()[@"pid"];
    if ([pid isKindOfClass:[NSString class]] && pid.length && SZPerson(gConfig, pid)) return pid;
    NSString *only = nil;
    NSDictionary *people = [gConfig[@"people"] isKindOfClass:[NSDictionary class]] ? gConfig[@"people"] : @{};
    for (NSString *p in people) {
        if (SZInt(people[p][@"rank"], 1) != 1) continue;
        if (only) return nil; // kilkoro dzieci i nikt nie wybrany – nie zgadujemy
        only = p;
    }
    return only;
}

static NSString *SZLearnTypeName(NSString *type) {
    if ([type isEqualToString:@"exam"]) return @"zdany egzamin";
    if ([type isEqualToString:@"skok"]) return @"skok";
    return @"lekcję";
}

// Wynik dla Skoku: zasady, ile dziś zdobyto i co Strażnik zrobił z każdym zdarzeniem.
static void SZLearnWriteResults(NSString *dir, NSString *bid, NSDictionary *results) {
    NSDictionary *lc = SZLearnConfig();
    NSString *pid = SZLearnChild(bid);
    BOOL on = SZBool(lc[@"enabled"], NO) && SZEnabled();
    NSDictionary *out = @{
        @"format": @"straznik-rewards-1",
        @"updated": @(floor([[NSDate date] timeIntervalSince1970] * 1000)),
        @"enabled": @(on),
        @"child": pid ? SZPersonName(gConfig, pid) : @"",
        @"rules": @{ @"lesson": @(MAX(0, SZInt(lc[@"lesson"], 5))), @"exam": @(MAX(0, SZInt(lc[@"exam"], 15))),
                     @"skok": @(MAX(0, SZInt(lc[@"skok"], 20))), @"perfect": @(MAX(0, SZInt(lc[@"perfect"], 0))),
                     @"repeat": @(SZBool(lc[@"repeat"], NO)) },
        @"today": @{ @"day": SZToday(), @"earned": @(pid ? SZInt(SZSub(@"learned")[pid], 0) : 0), @"max": @(MAX(0, SZInt(lc[@"dailyMax"], 60))) },
        @"results": results ?: @{}
    };
    NSData *json = [NSJSONSerialization dataWithJSONObject:out options:0 error:NULL];
    if (json) [json writeToFile:[dir stringByAppendingPathComponent:SZ_LEARN_RESULTS] atomically:YES];
}

static void SZLearnProcess(BOOL force) {
    NSMutableDictionary *state = [[NSDictionary dictionaryWithContentsOfFile:SZ_LEARN_STATE] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *seen = [state[@"seen"] isKindOfClass:[NSDictionary class]] ? [state[@"seen"] mutableCopy] : [NSMutableDictionary dictionary];
    NSMutableDictionary *allResults = [state[@"results"] isKindOfClass:[NSDictionary class]] ? [state[@"results"] mutableCopy] : [NSMutableDictionary dictionary];
    if (!gLearnMtimes) gLearnMtimes = [NSMutableDictionary dictionary];
    NSDictionary *lc = SZLearnConfig();
    BOOL on = SZBool(lc[@"enabled"], NO) && SZEnabled();
    double nowMs = [[NSDate date] timeIntervalSince1970] * 1000.0;
    BOOL changed = NO;
    for (NSDictionary *d in SZLearnDirs()) {
        NSString *dir = d[@"dir"], *bid = d[@"bid"];
        NSString *path = [dir stringByAppendingPathComponent:SZ_LEARN_EVENTS];
        NSDate *m = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL].fileModificationDate;
        if (!m) continue;
        if (!force && [gLearnMtimes[path] isEqual:m]) continue;
        gLearnMtimes[path] = m;
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (data.length > 512 * 1024) continue;
        NSDictionary *file = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        NSArray *events = [file isKindOfClass:[NSDictionary class]] && [file[@"events"] isKindOfClass:[NSArray class]] ? file[@"events"] : @[];
        NSString *pid = SZLearnChild(bid);
        NSMutableArray *won = [NSMutableArray array];
        NSInteger total = 0;
        for (NSDictionary *e in events) {
            if (![e isKindOfClass:[NSDictionary class]]) continue;
            NSString *eid = [e[@"id"] isKindOfClass:[NSString class]] ? e[@"id"] : nil;
            NSString *type = [e[@"type"] isKindOfClass:[NSString class]] ? e[@"type"] : nil;
            if (!eid.length || eid.length > 80 || !type || seen[eid]) continue;
            double at = [e[@"at"] respondsToSelector:@selector(doubleValue)] ? [e[@"at"] doubleValue] : 0;
            seen[eid] = @(nowMs);
            changed = YES;
            NSString *status = @"ok";
            NSInteger minutes = 0;
            NSString *key = [e[@"key"] isKindOfClass:[NSString class]] ? [NSString stringWithFormat:@"%@:%@", e[@"course"] ?: @"", e[@"key"]] : nil;
            NSInteger max = MAX(0, SZInt(lc[@"dailyMax"], 60));
            NSInteger earned = pid ? SZInt(SZSub(@"learned")[pid], 0) : 0;
            if (!on) status = @"off";
            else if (!pid) status = @"nochild";
            else if (at < nowMs - 36 * 3600 * 1000.0 || at > nowMs + 10 * 60 * 1000.0) status = @"old"; // tylko świeże zdarzenia
            else if ([type isEqualToString:@"exam"] && !SZBool(e[@"passed"], YES)) status = @"failed";
            else if (![@[@"lesson", @"exam", @"skok"] containsObject:type]) status = @"unknown";
            else if (key && !SZBool(lc[@"repeat"], NO) && SZSub(@"learnDone")[[NSString stringWithFormat:@"%@|%@", pid, key]]) status = @"repeat";
            else {
                minutes = MAX(0, SZInt(lc[type], [type isEqualToString:@"exam"] ? 15 : [type isEqualToString:@"skok"] ? 20 : 5));
                if (SZBool(e[@"perfect"], NO)) minutes += MAX(0, SZInt(lc[@"perfect"], 0));
                if (max > 0) minutes = MIN(minutes, MAX(0, max - earned));
                if (minutes <= 0) { minutes = 0; status = @"limit"; }
                if (key) SZSub(@"learnDone")[[NSString stringWithFormat:@"%@|%@", pid, key]] = @YES;
                NSMutableDictionary *cnt = [[SZSub(@"learnCount")[pid] isKindOfClass:[NSDictionary class]] ? SZSub(@"learnCount")[pid] : @{} mutableCopy];
                cnt[type] = @(SZInt(cnt[type], 0) + 1);
                SZSub(@"learnCount")[pid] = cnt;
                if (minutes > 0) {
                    SZSub(@"learned")[pid] = @(earned + minutes);
                    total += minutes;
                    [won addObject:type];
                }
                gUsageDirty = YES;
            }
            allResults[eid] = @{ @"minutes": @(minutes), @"status": status, @"at": @(floor(nowMs)) };
        }
        if (total > 0) {
            NSString *what = won.count == 1 ? SZLearnTypeName(won[0]) : @"naukę";
            NSString *txt = [NSString stringWithFormat:@"🎉 +%@ za %@ w Skoku!", SZFormatMinutes(total), what];
            SZToast(txt);
            SZSpeak([NSString stringWithFormat:@"Brawo! Plus %ld %@ za %@.", (long)total, SZMinutesWord(total), what]);
            gLastSync = 0; // panel szybko zobaczy nagrodę
        }
        // Wyniki tylko dla zdarzeń z tego pliku.
        NSMutableDictionary *mine = [NSMutableDictionary dictionary];
        for (NSDictionary *e in events) {
            NSString *eid = [e isKindOfClass:[NSDictionary class]] && [e[@"id"] isKindOfClass:[NSString class]] ? e[@"id"] : nil;
            if (eid && allResults[eid]) mine[eid] = allResults[eid];
        }
        SZLearnWriteResults(dir, bid, mine);
    }
    if (changed) {
        // Pamiętamy zdarzenia z ostatnich 3 dni.
        for (NSString *k in [seen allKeys]) if ([seen[k] doubleValue] < nowMs - 3 * 86400 * 1000.0) { [seen removeObjectForKey:k]; [allResults removeObjectForKey:k]; }
        state[@"seen"] = seen;
        state[@"results"] = allResults;
        [state writeToFile:SZ_LEARN_STATE atomically:YES];
        if (gUsageDirty) SZSaveUsage();
    }
}

static void SZLearnNotified(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, NSDictionary *info) {
    dispatch_async(dispatch_get_main_queue(), ^{ SZLearnProcess(NO); });
}

static void SZLearnTick(void) {
    double now = CFAbsoluteTimeGetCurrent();
    if (now - gLearnCheckAt < 3) return;
    gLearnCheckAt = now;
    SZLearnProcess(NO);
}

static void SZTick(void) {
    double now = CFAbsoluteTimeGetCurrent();
    double dt = now - gLastTick;
    gLastTick = now;
    if (dt < 0 || dt > 3) dt = 0;

    SZEnsureDay();
    id lsm = [%c(SBLockScreenManager) sharedInstance];
    BOOL locked = [lsm respondsToSelector:@selector(isUILocked)] && [lsm isUILocked];
    // Pobieranie ustawień z panelu co 10 minut (zmiany zrobione na iPadzie wysyłają się od razu).
    double interval = SZSyncInterval(gConfig);
    if (gChatHotUntil > now) interval = MIN(interval, 60); // trwa rozmowa na czacie
    if (now - gLastSync > interval) SZSync();
    SZLiveTick();
    {
        // Kilka poleceń naraz: kolejne po 12 s (żeby napisy się nie zasłaniały), a nie dopiero po pół minuty.
        static double lastCmdCheck;
        if (fabs(now - lastCmdCheck) > 12) { lastCmdCheck = now; SZProcessCommands(); }
    }
    {
        static double lastCydiaCheck;
        if (now - lastCydiaCheck > 30) {
            lastCydiaCheck = now;
            id sbApp = [UIApplication sharedApplication];
            SBApplication *front = [sbApp respondsToSelector:@selector(_accessibilityFrontMostApplication)] ? [sbApp _accessibilityFrontMostApplication] : nil;
            SZAutoUpdateTick(locked || !front);
            SZLocationUpdate();
            SZTamperTick();
        }
    }
    if (!SZEnabled()) {
        SZHideOverlay();
        if (gAdminMode) SZSetAdminMode(NO);
        return;
    }
    SZLearnTick();

    if (locked) {
        // Ekran zablokowany: nic nie liczymy, odblokowania wygasają, tryb admina się kończy (chyba że admin wyłączył tę opcję).
        [gSessions removeAllObjects];
        SZHideOverlay();
        if (gAdminMode && gAdminArmUntil < now && SZBool(gConfig[@"adminExitOnLock"], YES)) SZSetAdminMode(NO);
        if (gUsageDirty) SZSaveUsage();
        return;
    }
    if (gAdminArmUntil > 0) {
        // iPad odblokowano kodem admina: włącz tryb admina.
        if (gAdminArmUntil >= now && !gAdminMode) SZSetAdminMode(YES);
        gAdminArmUntil = 0;
    }
    if (gAdminMode) {
        SZHideOverlay();
        if (gBanner.hidden) SZShowBanner(YES);
        if (gUsageDirty && now - gLastSave > 15) SZSaveUsage();
        return; // w trybie admina nic nie blokujemy i nie liczymy czasu
    }

    SpringBoard *sb = (SpringBoard *)[UIApplication sharedApplication];
    SBApplication *front = [sb respondsToSelector:@selector(_accessibilityFrontMostApplication)] ? [sb _accessibilityFrontMostApplication] : nil;
    NSString *bid = [front bundleIdentifier];

    if (SZOverlayVisible()) {
        if (gPad.launchMode) {
            if (bid && ![bid isEqualToString:gPad.bid]) SZHideOverlay(); // użytkownik otworzył coś innego
            else return;
        } else if (![bid isEqualToString:gPad.bid]) {
            SZHideOverlay(); // wyszedł z zablokowanej aplikacji
        } else {
            return; // nakładka dalej zakrywa aplikację
        }
    }
    if (!bid) {
        if (gUsageDirty && now - gLastSave > 15) SZSaveUsage();
        return;
    }

    NSInteger req = SZRequiredLevel(bid);
    NSInteger sess = SZSessionLevel(bid, bid);
    if (req == 0) {
        // Aplikacje bez kodu: bez limitów i bez liczenia czasu.
        if (gUsageDirty && now - gLastSave > 15) SZSaveUsage();
        return;
    }
    if (sess < req) {
        SZPresent(^(SZPadController *pad) { [pad showUnlockFor:bid level:req launch:NO success:nil]; });
        return;
    }
    NSString *who = SZSessionWho(bid);
    SZBlock block = SZCheckBlock(bid, sess, who);
    if (block != SZBlockNone) {
        SZPresent(^(SZPadController *pad) { [pad showBlocked:block bid:bid session:sess launch:NO success:nil]; });
        return;
    }

    // Liczenie czasu osobno dla każdej osoby (aplikacja z „nie liczy się do limitu” nie zużywa jej dziennego czasu)
    if (dt > 0 && sess < 3) {
        SZAdd(@"apps", bid, dt);
        if (who) SZAdd(@"papps", SZPairKey(who, bid), dt);
        NSDictionary *cat = SZCategoryFor(bid);
        if (cat) SZAdd(@"cats", cat[@"id"], dt); // wspólny czas kategorii
        NSDictionary *rule = SZAppRule(bid);
        if ((sess == 1 || sess == 2) && SZBool(rule[@"countLevel"], YES)) {
            SZAdd(@"levels", SZKey(sess), dt);
            if (who) {
                SZAdd(@"people", who, dt);
                SZSub(@"plimit")[who] = @(SZPersonLimitToday(who, sess)); // limit tego dnia do historii i banku
            }
        }
        SZMaybeWarn(bid, sess, who);
    }
    if (gSessions[bid]) SZSetSession(bid, [gSessions[bid][@"level"] integerValue], who);
    if (gUsageDirty && now - gLastSave > 15) SZSaveUsage();
}

static void SZReload(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, NSDictionary *info) {
    dispatch_async(dispatch_get_main_queue(), ^{
        SZLoadConfig();
        gLastSync = CFAbsoluteTimeGetCurrent() - (SZSyncInterval(gConfig) - 3); // wyślij zmianę z iPada za ok. 3 s
        SZProcessUninstalls();
    });
}

#pragma mark - Hooki

// Zwykłe otwarcie: kod, gdy aplikacja go wymaga, albo ekran limitu z klawiaturą.
static void SZNormalLaunch(NSString *bid, void (^go)(void)) {
    NSInteger req = SZRequiredLevel(bid);
    NSInteger sess = SZSessionLevel(bid, nil);
    if (req == 0 && [bid isEqualToString:SZ_PREFS_BID]) SZSetPrefsLimited(NO);
    if (req > 0 && sess < req) {
        SZPresent(^(SZPadController *pad) { [pad showUnlockFor:bid level:req launch:YES success:go]; });
        return;
    }
    if (req > 0) {
        SZBlock block = SZCheckBlock(bid, sess, SZSessionWho(bid));
        if (block != SZBlockNone) {
            SZPresent(^(SZPadController *pad) { [pad showBlocked:block bid:bid session:sess launch:YES success:go]; });
            return;
        }
    }
    go();
}

static NSString *gTapBid;
static CFAbsoluteTime gTapTime;
static NSUInteger gTapToken;
#define SZ_DOUBLE_TAP 0.3

// Stuknięcie ikony czeka 0,3 s: drugie stuknięcie w tym czasie = wejście jako opiekun albo admin.
static BOOL SZInterceptLaunch(SBApplicationIcon *icon, void (^launch)(void)) {
    if (gBypassLaunch || gAdminMode || !SZEnabled()) return NO;
    NSString *bid = [icon respondsToSelector:@selector(applicationBundleID)] ? [icon applicationBundleID] : nil;
    if (!bid) return NO;
    SZEnsureDay();
    void (^go)(void) = ^{ gBypassLaunch = YES; launch(); gBypassLaunch = NO; };
    double now = CFAbsoluteTimeGetCurrent();
    if (gTapBid && [gTapBid isEqualToString:bid] && now - gTapTime < SZ_DOUBLE_TAP) {
        gTapToken++;
        gTapBid = nil;
        SZPresent(^(SZPadController *pad) { [pad showElevateFor:bid success:go]; });
        return YES;
    }
    gTapBid = bid;
    gTapTime = now;
    NSUInteger token = ++gTapToken;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SZ_DOUBLE_TAP * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (token != gTapToken) return;
        gTapBid = nil;
        if (gAdminMode || !SZEnabled()) { go(); return; }
        SZNormalLaunch(bid, go);
    });
    return YES;
}

static BOOL SZDeleteBlocked(SBIcon *icon) {
    if (!SZEnabled() || gAdminMode) return NO;
    if (SZBool(gConfig[@"childNoDelete"], YES)) return YES; // poza trybem admina dziecko niczego nie usuwa
    if (SZBool(gConfig[@"blockDelete"], NO)) return YES;
    NSString *bid = [icon respondsToSelector:@selector(applicationBundleID)] ? [icon applicationBundleID] : nil;
    return SZBool(SZAppRule(bid)[@"noDelete"], NO);
}

@interface SZTimerTarget : NSObject
@end
@implementation SZTimerTarget
- (void)fire:(NSTimer *)t { SZTick(); }
@end

static SZTimerTarget *gTimerTarget;

%group SB

%hook SBApplicationIcon

- (void)launchFromLocation:(int)location context:(id)context {
    __unsafe_unretained SBApplicationIcon *weakSelf = self;
    if (SZInterceptLaunch(self, ^{ [weakSelf launchFromLocation:location context:context]; })) return;
    %orig;
}

- (void)launchFromLocation:(int)location {
    __unsafe_unretained SBApplicationIcon *weakSelf = self;
    if (SZInterceptLaunch(self, ^{ [weakSelf launchFromLocation:location]; })) return;
    %orig;
}

- (BOOL)allowsUninstall {
    if (SZDeleteBlocked(self)) return NO;
    return %orig;
}

- (BOOL)isUninstallSupported {
    if (SZDeleteBlocked(self)) return NO;
    return %orig;
}

%end

// W trybie admina zapis zmiany reguły aplikacji (wymagany poziom) do pliku i wysłanie do panelu.
static void SZSetAppLevel(NSString *bid, NSInteger level) {
    NSData *data = [NSData dataWithContentsOfFile:SZ_CONFIG_PATH];
    NSMutableDictionary *cfg = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainersAndLeaves format:NULL error:NULL] : nil;
    if (![cfg isKindOfClass:[NSMutableDictionary class]]) cfg = [NSMutableDictionary dictionary];
    NSMutableDictionary *apps = [cfg[@"apps"] isKindOfClass:[NSMutableDictionary class]] ? cfg[@"apps"] : [NSMutableDictionary dictionary];
    NSMutableDictionary *rule = [apps[bid] isKindOfClass:[NSDictionary class]] ? [apps[bid] mutableCopy] : [NSMutableDictionary dictionary];
    if (level < 0) [rule removeObjectForKey:@"level"]; else rule[@"level"] = @(level);
    apps[bid] = rule;
    cfg[@"apps"] = apps;
    cfg[@"rev"] = @(SZInt(cfg[@"rev"], 0) + 1);
    SZMigratePeople(cfg);
    if ([cfg writeToFile:SZ_CONFIG_PATH atomically:YES]) gConfig = cfg;
    gLastSync = 0;
}

static void SZShowLevelPicker(NSString *bid, NSString *name) {
    NSInteger cur = SZRequiredLevel(bid);
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:name
        message:[NSString stringWithFormat:@"Wymagany kod teraz: %@. Wybierz nowy:", cur == 0 ? @"brak" : SZLevelName(gConfig, cur)]
        preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *opts = @[@[@"Bez kodu", @0], @[SZLevelName(gConfig, 1), @1], @[SZLevelName(gConfig, 2), @2], @[SZLevelName(gConfig, 3), @3]];
    for (NSArray *o in opts) {
        NSInteger lvl = [o[1] integerValue];
        UIAlertAction *a = [UIAlertAction actionWithTitle:(lvl == cur ? [o[0] stringByAppendingString:@" ✓"] : o[0]) style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            SZSetAppLevel(bid, lvl);
            SZToast([NSString stringWithFormat:@"%@: wymaga teraz %@", name, lvl == 0 ? @"– bez kodu" : SZLevelName(gConfig, lvl)]);
        }];
        [ac addAction:a];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Anuluj" style:UIAlertActionStyleCancel handler:nil]];
    UIWindow *w = [UIApplication sharedApplication].keyWindow;
    UIViewController *root = w.rootViewController;
    while (root.presentedViewController) root = root.presentedViewController;
    if (ac.popoverPresentationController) { ac.popoverPresentationController.sourceView = root.view; ac.popoverPresentationController.sourceRect = CGRectMake(root.view.bounds.size.width / 2, root.view.bounds.size.height / 2, 1, 1); ac.popoverPresentationController.permittedArrowDirections = 0; }
    [root presentViewController:ac animated:YES completion:nil];
}

// Przytrzymanie ikony poza trybem admina nic nie robi: przestawianie i usuwanie aplikacji tylko w trybie admina.
%hook SBIconController

- (void)iconHandleLongPress:(SBIconView *)iconView {
    if (!SZEnabled()) { %orig; return; }
    if (!gAdminMode) return; // poza trybem admina przytrzymanie nic nie robi
    id icon = [iconView respondsToSelector:@selector(icon)] ? [iconView icon] : nil;
    NSString *bid = [icon respondsToSelector:@selector(applicationBundleIdentifier)] ? [icon applicationBundleIdentifier] : nil;
    if (!bid.length) { %orig; return; } // foldery itp. – zwykłe zachowanie
    SZShowLevelPicker(bid, [icon respondsToSelector:@selector(displayName)] ? [icon displayName] : bid);
}

%end

// Kod admina wpisany zamiast zwykłego kodu iPada odblokowuje iPada w trybie admina.
%hook SBLockScreenManager

- (BOOL)attemptUnlockWithPasscode:(NSString *)passcode {
    if (SZEnabled() && [passcode isKindOfClass:[NSString class]] && passcode.length && SZIsAdminModePIN(passcode)) {
        NSString *real = SZLoadDevicePasscode(passcode);
        if (real) {
            gAdminArmUntil = CFAbsoluteTimeGetCurrent() + 15;
            BOOL ok = %orig(real);
            if (!ok) gAdminArmUntil = 0;
            return ok;
        }
    }
    return %orig;
}

%end



%hook SpringBoard

- (void)applicationDidFinishLaunching:(id)app {
    %orig;
    gLastTick = CFAbsoluteTimeGetCurrent();
    SZLoadConfig();
    SZEnsureDay();
    SZWriteState();
    SZProcessUninstalls();
    // Dokończ zadanie Cydii przerwane restartem i zapisz, że restart się odbył.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSMutableDictionary *res = SZCydiaSub(@"results");
        for (NSString *cid in [res allKeys]) {
            if (res[cid][@"restart"] && !res[cid][@"restartedAt"]) SZCommandResult(cid, @{ @"restartedAt": @(SZNowUnix()) });
        }
        SZResumeJob();
    });
    if (!gTimerTarget) {
        gTimerTarget = [SZTimerTarget new];
        NSTimer *t = [NSTimer timerWithTimeInterval:0.5 target:gTimerTarget selector:@selector(fire:) userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:t forMode:NSRunLoopCommonModes];
    }
}

%end

%end // group SB

#pragma mark - Safari: blokada stron i strony z kodem

@interface NSObject (SZSafari)
- (NSURLRequest *)request;
- (id)targetFrame;
- (BOOL)isMainFrame;
@end

static NSDictionary *gWebRules;
static NSDate *gWebRulesAt;
static NSArray *gWebList;
static NSMutableDictionary *gWebUnlocked;   // domena → czas (CFAbsoluteTime), do kiedy odblokowana kodem
static NSInteger gWebFails;
static CFAbsoluteTime gWebLockUntil;

static NSString *SZCleanDomain(NSString *raw) {
    NSString *d = [raw lowercaseString];
    NSRange r = [d rangeOfString:@"://"];
    if (r.location != NSNotFound) d = [d substringFromIndex:r.location + 3];
    r = [d rangeOfString:@"/"];
    if (r.location != NSNotFound) d = [d substringToIndex:r.location];
    if ([d hasPrefix:@"www."]) d = [d substringFromIndex:4];
    while ([d hasSuffix:@"."]) d = [d substringToIndex:d.length - 1];
    return [d rangeOfString:@"."].location != NSNotFound ? d : nil;
}

// Reguły zapisuje SpringBoard; czytamy ponownie, gdy plik się zmieni.
static NSDictionary *SZWebRules(void) {
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:SZ_WEB_PATH error:NULL];
    NSDate *m = attrs.fileModificationDate;
    if (!gWebRules || (m && ![m isEqual:gWebRulesAt]) || (!m && gWebRulesAt)) {
        gWebRules = [NSDictionary dictionaryWithContentsOfFile:SZ_WEB_PATH] ?: @{};
        gWebRulesAt = m;
        NSMutableArray *list = [NSMutableArray array];
        NSString *text = [gWebRules[@"list"] isKindOfClass:[NSString class]] ? gWebRules[@"list"] : @"";
        NSCharacterSet *seps = [NSCharacterSet characterSetWithCharactersInString:@"\n\r,; \t"];
        for (NSString *raw in [text componentsSeparatedByCharactersInSet:seps]) {
            NSString *d = SZCleanDomain(raw);
            if (d) [list addObject:d];
        }
        gWebList = list;
    }
    return gWebRules;
}

static BOOL SZHostIn(NSString *host, NSString *d) { return [host isEqualToString:d] || [host hasSuffix:[@"." stringByAppendingString:d]]; }

// Domena z listy „strony z kodem” pasująca do adresu (najdłuższa) albo nil.
static NSString *SZCodeDomain(NSString *host, NSInteger *level) {
    NSDictionary *codes = [SZWebRules()[@"codes"] isKindOfClass:[NSDictionary class]] ? SZWebRules()[@"codes"] : @{};
    NSString *best = nil;
    for (NSString *d in codes) if (SZHostIn(host, d) && d.length > best.length) best = d;
    if (best && level) *level = MAX(1, MIN(3, SZInt(codes[best], 1)));
    return best;
}

typedef NS_ENUM(NSInteger, SZWebVerdict) { SZWebOK, SZWebBlocked, SZWebNeedsCode };

static SZWebVerdict SZWebCheck(NSURL *url, NSString **domain, NSInteger *level) {
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return SZWebOK;
    NSString *host = url.host.lowercaseString;
    if (!host.length) return SZWebOK;
    if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
    NSString *mode = SZWebRules()[@"mode"];
    NSString *cd = SZCodeDomain(host, level);
    if ([mode isEqual:@"block"] || [mode isEqual:@"allow"]) {
        BOOL listed = NO;
        for (NSString *d in gWebList) if (SZHostIn(host, d)) { listed = YES; break; }
        BOOL blocked = [mode isEqual:@"block"] ? listed : !listed;
        if (blocked && !cd) return SZWebBlocked; // strona z kodem działa też w trybie „tylko z listy”
    }
    if (!cd) return SZWebOK;
    if (domain) *domain = cd;
    if ([gWebUnlocked[cd] doubleValue] > CFAbsoluteTimeGetCurrent()) return SZWebOK;
    return SZWebNeedsCode;
}

static NSString *SZEsc(NSString *s) {
    return [[[[s ?: @"" stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"] stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"]
             stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"] stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
}

static NSString *SZPageShell(NSString *body) {
    return [NSString stringWithFormat:@"<!doctype html><html lang=\"pl\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
            "<title>Strażnik</title></head><body style=\"margin:0;font:18px -apple-system,Helvetica,sans-serif;background:#13203a;color:#fff;"
            "display:flex;align-items:center;justify-content:center;min-height:100vh;text-align:center\"><div style=\"padding:30px;max-width:420px\">%@</div></body></html>", body];
}

static NSString *SZBlockedHTML(NSURL *u) {
    return SZPageShell([NSString stringWithFormat:@"<div style=\"font-size:72px\">🛡️</div><h1 style=\"font-size:26px\">Ta strona jest zablokowana</h1>"
            "<p style=\"opacity:.8\">%@</p><p style=\"opacity:.8\">Strażnik nie pozwala jej otworzyć.<br>Poproś rodzica, jeśli jest potrzebna.</p>", SZEsc(u.host)]);
}

// Ekran z polem na kod; wysłanie kodu to przejście na adres x-straznik-unlock:, które przechwytujemy niżej.
static NSString *SZCodeHTML(NSURL *u, NSString *domain, NSInteger level, NSString *error) {
    NSString *name = SZWebRules()[@"names"][SZKey(level)] ?: @"";
    NSString *who = level >= 3 ? @"kodu admina" : level == 2 ? [NSString stringWithFormat:@"kodu poziomu „%@” lub wyższego", name] : @"Twojego kodu";
    NSInteger mins = SZInt(SZWebRules()[@"unlockMinutes"], 30);
    NSString *target = [u.absoluteString stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet alphanumericCharacterSet]] ?: @"";
    NSString *body = [NSString stringWithFormat:
        @"<div style=\"font-size:64px\">🔒</div><h1 style=\"font-size:24px;margin:10px 0\">Ta strona wymaga %@</h1>"
         "<p style=\"opacity:.8\">%@</p>"
         "%@"
         "<form onsubmit=\"var c=document.getElementById('c').value;if(!c)return false;location.href='x-straznik-unlock:%@/'+encodeURIComponent(c)+'/%@';return false;\">"
         "<input id=\"c\" type=\"password\" inputmode=\"numeric\" pattern=\"[0-9]*\" autocomplete=\"off\" maxlength=\"15\" autofocus "
         "style=\"font-size:28px;text-align:center;letter-spacing:6px;width:220px;padding:12px;border-radius:12px;border:0;margin:12px 0\"><br>"
         "<button style=\"font-size:20px;padding:12px 36px;border-radius:12px;border:0;background:#3b82f6;color:#fff\">Otwórz</button></form>"
         "<p style=\"opacity:.6;font-size:14px;margin-top:18px\">Po wpisaniu kodu strona będzie otwarta przez %ld min.</p>",
        who, SZEsc(domain), error.length ? [NSString stringWithFormat:@"<p style=\"color:#ff8a8a\">%@</p>", SZEsc(error)] : @"",
        SZEsc(domain), target, (long)mins];
    return SZPageShell(body);
}

static NSURL *SZDataURL(NSString *html) {
    NSString *enc = [html stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    enc = [enc stringByReplacingOccurrencesOfString:@"#" withString:@"%23"];
    return [NSURL URLWithString:[@"data:text/html;charset=utf-8," stringByAppendingString:enc]];
}

static void SZLoadHTML(id webView, NSString *html) {
    if ([webView respondsToSelector:@selector(loadHTMLString:baseURL:)])
        ((id (*)(id, SEL, NSString *, NSURL *))objc_msgSend)(webView, @selector(loadHTMLString:baseURL:), html, nil);
}

// x-straznik-unlock:<domena>/<kod>/<adres docelowy (zakodowany)>
static void SZHandleUnlock(id webView, NSURL *u) {
    NSString *rest = [u.absoluteString substringFromIndex:[@"x-straznik-unlock:" length]];
    NSArray *p = [rest componentsSeparatedByString:@"/"];
    if (p.count < 3) return;
    NSString *domain = [p[0] stringByRemovingPercentEncoding] ?: @"";
    NSString *code = [p[1] stringByRemovingPercentEncoding] ?: @"";
    NSString *targetStr = [[[p subarrayWithRange:NSMakeRange(2, p.count - 2)] componentsJoinedByString:@"/"] stringByRemovingPercentEncoding] ?: @"";
    NSURL *target = [NSURL URLWithString:targetStr];
    NSInteger level = 1;
    NSString *cd = target ? SZCodeDomain([target.host.lowercaseString hasPrefix:@"www."] ? [target.host.lowercaseString substringFromIndex:4] : target.host.lowercaseString, &level) : nil;
    if (!target || !cd || ![cd isEqualToString:domain]) return;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now < gWebLockUntil) { SZLoadHTML(webView, SZCodeHTML(target, cd, level, @"Za dużo prób. Spróbuj za minutę.")); return; }
    NSString *h = SZHashPIN(code);
    NSInteger got = h ? SZInt(SZWebRules()[@"pins"][h], 0) : 0;
    if (got < level) {
        if (++gWebFails >= 5) { gWebFails = 0; gWebLockUntil = now + 60; }
        SZLoadHTML(webView, SZCodeHTML(target, cd, level, got ? @"Ten kod ma za niski poziom." : @"Zły kod."));
        return;
    }
    gWebFails = 0;
    if (!gWebUnlocked) gWebUnlocked = [NSMutableDictionary dictionary];
    gWebUnlocked[cd] = @(now + MAX(1, SZInt(SZWebRules()[@"unlockMinutes"], 30)) * 60.0);
    if ([webView respondsToSelector:@selector(loadRequest:)])
        ((id (*)(id, SEL, NSURLRequest *))objc_msgSend)(webView, @selector(loadRequest:), [NSURLRequest requestWithURL:target]);
}

%group Safari

%hook TabDocument

// Każde przejście na stronę (link, adres, przekierowanie, ramki) w Safari z iOS 8–10.
- (void)webView:(id)webView decidePolicyForNavigationAction:(id)action decisionHandler:(void (^)(NSInteger))handler {
    NSURL *u = [action respondsToSelector:@selector(request)] ? [[action request] URL] : nil;
    if ([u.scheme.lowercaseString isEqualToString:@"x-straznik-unlock"]) {
        handler(0);
        SZHandleUnlock(webView, u);
        return;
    }
    NSString *domain = nil;
    NSInteger level = 1;
    SZWebVerdict v = u ? SZWebCheck(u, &domain, &level) : SZWebOK;
    if (v != SZWebOK) {
        handler(0); // WKNavigationActionPolicyCancel
        id frame = [action respondsToSelector:@selector(targetFrame)] ? [action targetFrame] : nil;
        BOOL main = !frame || ([frame respondsToSelector:@selector(isMainFrame)] && [frame isMainFrame]);
        if (main) SZLoadHTML(webView, v == SZWebBlocked ? SZBlockedHTML(u) : SZCodeHTML(u, domain, level, nil));
        return;
    }
    %orig;
}

// Adres wpisany w pasku albo otwarty z innej aplikacji.
- (void)loadURL:(NSURL *)url userDriven:(BOOL)userDriven {
    if ([url isKindOfClass:[NSURL class]]) {
        NSString *domain = nil;
        NSInteger level = 1;
        SZWebVerdict v = SZWebCheck(url, &domain, &level);
        if (v == SZWebBlocked) { %orig(SZDataURL(SZBlockedHTML(url)), userDriven); return; }
        if (v == SZWebNeedsCode) { %orig(SZDataURL(SZCodeHTML(url, domain, level, nil)), userDriven); return; }
    }
    %orig;
}

%end

%end // group Safari

#pragma mark - Aplikacja Ustawienia: tryb „tylko Wi-Fi i Bluetooth”

@interface PSSpecifier : NSObject
- (NSString *)identifier;
@end
@interface PSViewController : UIViewController
- (PSSpecifier *)specifier;
@end

static BOOL gPrefsLim;
static NSDate *gPrefsLimAt;
static NSHashTable *gBlockedVCs;

static BOOL SZPrefsLimitedNow(void) {
    NSDate *m = [[NSFileManager defaultManager] attributesOfItemAtPath:SZ_PREFSMODE_PATH error:NULL].fileModificationDate;
    if (!m) return NO;
    if (![m isEqual:gPrefsLimAt]) {
        gPrefsLimAt = m;
        gPrefsLim = SZBool([NSDictionary dictionaryWithContentsOfFile:SZ_PREFSMODE_PATH][@"limited"], NO);
    }
    return gPrefsLim;
}

static BOOL SZIsPrefsRoot(UIViewController *vc) {
    return [NSStringFromClass([vc class]) hasSuffix:@"PrefsListController"];
}

static BOOL SZWifiBtName(NSString *s) {
    s = [s lowercaseString];
    for (NSString *k in @[@"wifi", @"wi-fi", @"bluetooth", @"airport", @"wlan"]) if ([s rangeOfString:k].location != NSNotFound) return YES;
    return NO;
}

// Ekran z Wi-Fi albo Bluetooth (sam albo głębiej w ich gałęzi, także okna z hasłem sieci).
static BOOL SZPaneAllowed(UIViewController *vc) {
    for (UIViewController *c = vc; c; c = c.presentingViewController) {
        NSArray *stack = c.navigationController ? c.navigationController.viewControllers : @[c];
        for (UIViewController *x in stack) {
            if (SZIsPrefsRoot(x)) continue;
            if (SZWifiBtName(NSStringFromClass([x class]))) return YES;
            if ([x respondsToSelector:@selector(specifier)]) {
                PSSpecifier *sp = [(PSViewController *)x specifier];
                if ([sp respondsToSelector:@selector(identifier)] && SZWifiBtName([sp identifier])) return YES;
            }
        }
        if (c.navigationController.presentingViewController) c = c.navigationController;
    }
    return NO;
}

#define SZ_COVER_TAG 0x5a5a01

@interface SZPrefsCover : UIView
@property (weak) UIViewController *owner;
@end
@implementation SZPrefsCover
- (void)back:(id)s {
    UINavigationController *n = self.owner.navigationController;
    if (n.viewControllers.count > 1 && n.topViewController == self.owner) [n popViewControllerAnimated:YES];
    else if (self.owner.presentingViewController) [self.owner dismissViewControllerAnimated:YES completion:nil];
}
@end

static void SZCover(UIViewController *vc, BOOL on) {
    if (![vc isViewLoaded]) return;
    UIView *v = vc.view;
    UIView *old = [v viewWithTag:SZ_COVER_TAG];
    UIScrollView *sv = [v isKindOfClass:[UIScrollView class]] ? (UIScrollView *)v : nil;
    if (!on) {
        if (old) { [old removeFromSuperview]; sv.scrollEnabled = YES; }
        [gBlockedVCs removeObject:vc];
        return;
    }
    if (!gBlockedVCs) gBlockedVCs = [NSHashTable weakObjectsHashTable];
    [gBlockedVCs addObject:vc];
    CGRect f = v.bounds;
    if (sv) { sv.scrollEnabled = NO; f.origin.y = sv.contentOffset.y; }
    if (old) { old.frame = f; [v bringSubviewToFront:old]; return; }
    SZPrefsCover *c = [[SZPrefsCover alloc] initWithFrame:f];
    c.owner = vc;
    c.tag = SZ_COVER_TAG;
    c.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    c.backgroundColor = [UIColor colorWithRed:0.07 green:0.12 blue:0.23 alpha:1];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(20, f.size.height / 2 - 120, f.size.width - 40, 170)];
    l.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    l.numberOfLines = 0;
    l.textAlignment = NSTextAlignmentCenter;
    l.textColor = [UIColor whiteColor];
    l.font = [UIFont systemFontOfSize:19];
    l.text = @"🔒\n\nTa część Ustawień wymaga kodu.\nBez kodu możesz zmieniać tylko Wi-Fi i Bluetooth.";
    [c addSubview:l];
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = CGRectMake(f.size.width / 2 - 90, f.size.height / 2 + 60, 180, 48);
    b.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    [b setTitle:@"Wróć" forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:19];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.18];
    b.layer.cornerRadius = 12;
    [b addTarget:c action:@selector(back:) forControlEvents:UIControlEventTouchUpInside];
    [c addSubview:b];
    [v addSubview:c];
}

static void SZPrefsCheck(UIViewController *vc) {
    if (![vc isKindOfClass:%c(PSViewController)] || SZIsPrefsRoot(vc)) return;
    SZCover(vc, SZPrefsLimitedNow() && !SZPaneAllowed(vc));
}

// Sprawdza widoczne ekrany (po powrocie do aplikacji albo po zmianie trybu).
static void SZPrefsWalk(UIViewController *vc) {
    if (!vc) return;
    if ([vc isKindOfClass:[UINavigationController class]]) SZPrefsWalk([(UINavigationController *)vc topViewController]);
    else if ([vc isKindOfClass:[UISplitViewController class]]) for (UIViewController *c in [(UISplitViewController *)vc viewControllers]) SZPrefsWalk(c);
    else SZPrefsCheck(vc);
    for (UIViewController *c in vc.childViewControllers) if (![vc isKindOfClass:[UINavigationController class]]) SZPrefsWalk(c);
    if (vc.presentedViewController) SZPrefsWalk(vc.presentedViewController);
}
static void SZPrefsRecheck(void) {
    gPrefsLimAt = nil;
    for (UIWindow *w in [UIApplication sharedApplication].windows) SZPrefsWalk(w.rootViewController);
    if (!SZPrefsLimitedNow()) for (UIViewController *vc in [gBlockedVCs allObjects]) SZCover(vc, NO);
}
static void SZPrefsModeChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(), ^{ SZPrefsRecheck(); });
}

%group Prefs

%hook PSViewController
- (void)viewWillAppear:(BOOL)animated { %orig; SZPrefsCheck(self); }
- (void)viewDidLayoutSubviews { %orig; if ([self.view viewWithTag:SZ_COVER_TAG]) SZPrefsCheck(self); }
%end

%end // group Prefs

%ctor {
    if ([[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.apple.mobilesafari"]) {
        %init(Safari);
        return;
    }
    if ([[NSBundle mainBundle].bundleIdentifier isEqualToString:SZ_PREFS_BID]) {
        %init(Prefs);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            (CFNotificationCallback)SZPrefsModeChanged, CFSTR(SZ_PREFSMODE_NOTIFY), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *n) { SZPrefsRecheck(); }];
        return;
    }
    gSessions = [NSMutableDictionary dictionary];
    gConfig = @{};
    %init(SB);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        (CFNotificationCallback)SZReload, CFSTR(SZ_NOTIFY), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        (CFNotificationCallback)SZLearnNotified, CFSTR(SZ_LEARN_NOTIFY), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
}
