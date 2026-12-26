// Strażnik – wspólne definicje dla tweaka (SpringBoard) i panelu w Ustawieniach.
#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <CommonCrypto/CommonCryptor.h>
#import <Security/Security.h>
#include <math.h>

#define SZ_CONFIG_PATH @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.plist"
#define SZ_USAGE_PATH  @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.usage.plist"
#define SZ_NOTIFY      "pl.juliankaluga.straznik/reload"
#define SZ_STREAK_PATH @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.streak.plist"
// Safari ma dostęp do własnego folderu, więc reguły stron SpringBoard zapisuje tam.
#define SZ_WEB_PATH    @"/var/mobile/Library/Safari/pl.juliankaluga.straznik.web.plist"

#define SZ_MIN_PIN 4
#define SZ_MAX_PIN 8

// Liczba całkowita z NSNumber lub NSString. Pusty/niepoprawny → def.
static inline NSInteger SZInt(id v, NSInteger def) {
    if ([v isKindOfClass:[NSNumber class]]) return [v integerValue];
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (s.length == 0) return def;
        NSScanner *sc = [NSScanner scannerWithString:s];
        NSInteger r = 0;
        if ([sc scanInteger:&r]) return r;
    }
    return def;
}

static inline BOOL SZBool(id v, BOOL def) {
    if ([v respondsToSelector:@selector(boolValue)]) return [v boolValue];
    return def;
}

static inline NSString *SZHashPIN(NSString *pin) {
    if (pin.length == 0) return nil;
    NSString *salted = [@"straznik-v1:" stringByAppendingString:pin];
    NSData *d = [salted dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char out[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, out);
    NSMutableString *hex = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", out[i]];
    return hex;
}

static inline BOOL SZValidPIN(NSString *pin) {
    if (pin.length < SZ_MIN_PIN || pin.length > SZ_MAX_PIN) return NO;
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    return [pin rangeOfCharacterFromSet:nonDigits].location == NSNotFound;
}

static inline NSString *SZToday(void) {
    NSDateComponents *c = [[NSCalendar currentCalendar] components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay fromDate:[NSDate date]];
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld", (long)c.year, (long)c.month, (long)c.day];
}

// 1 = poniedziałek … 7 = niedziela
static inline NSInteger SZWeekday(void) {
    NSInteger w = [[NSCalendar currentCalendar] component:NSCalendarUnitWeekday fromDate:[NSDate date]]; // 1 = niedziela
    return ((w + 5) % 7) + 1;
}

static inline BOOL SZIsWeekend(void) { return SZWeekday() >= 6; }

// Dzień w formacie RRRR-MM-DD przesunięty o offset dni od dziś (np. -1 = wczoraj).
static inline NSString *SZDayOffset(NSInteger offset) {
    NSDate *d = [[NSCalendar currentCalendar] dateByAddingUnit:NSCalendarUnitDay value:offset toDate:[NSDate date] options:0];
    NSDateComponents *c = [[NSCalendar currentCalendar] components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay fromDate:d];
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld", (long)c.year, (long)c.month, (long)c.day];
}

// Dzień przed podanym dniem RRRR-MM-DD.
static inline NSString *SZDayBefore(NSString *day) {
    NSArray *p = [day componentsSeparatedByString:@"-"];
    if (p.count != 3) return @"";
    NSDateComponents *c = [NSDateComponents new];
    c.year = SZInt(p[0], 2000); c.month = SZInt(p[1], 1); c.day = SZInt(p[2], 1); c.hour = 12;
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *d = [cal dateByAddingUnit:NSCalendarUnitDay value:-1 toDate:[cal dateFromComponents:c] options:0];
    NSDateComponents *o = [cal components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay fromDate:d];
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld", (long)o.year, (long)o.month, (long)o.day];
}

static inline NSInteger SZMinutesNow(void) {
    NSDateComponents *c = [[NSCalendar currentCalendar] components:NSCalendarUnitHour | NSCalendarUnitMinute fromDate:[NSDate date]];
    return c.hour * 60 + c.minute;
}

// "7:30" / "07:30" / "7" → minuty od północy, -1 jeśli puste lub błędne.
static inline NSInteger SZParseHHMM(id v) {
    if (![v isKindOfClass:[NSString class]]) return -1;
    NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (s.length == 0) return -1;
    s = [s stringByReplacingOccurrencesOfString:@"." withString:@":"];
    NSArray *p = [s componentsSeparatedByString:@":"];
    NSInteger h = SZInt(p[0], -1);
    NSInteger m = p.count > 1 ? SZInt(p[1], -1) : 0;
    if (h < 0 || h > 24 || m < 0 || m > 59) return -1;
    if (h == 24) { h = 23; m = 59; }
    return h * 60 + m;
}

// Czy teraz mieści się w godzinach od–do. Brak godzin = zawsze.
// W weekend (sobota, niedziela) obowiązują godziny „fromWe–toWe”, jeśli są ustawione.
static inline NSInteger SZHoursFrom(NSDictionary *rule) {
    if (SZIsWeekend() && SZParseHHMM(rule[@"fromWe"]) >= 0 && SZParseHHMM(rule[@"toWe"]) >= 0) return SZParseHHMM(rule[@"fromWe"]);
    return SZParseHHMM(rule[@"from"]);
}
static inline NSInteger SZHoursTo(NSDictionary *rule) {
    if (SZIsWeekend() && SZParseHHMM(rule[@"fromWe"]) >= 0 && SZParseHHMM(rule[@"toWe"]) >= 0) return SZParseHHMM(rule[@"toWe"]);
    return SZParseHHMM(rule[@"to"]);
}
static inline BOOL SZInHours(NSDictionary *rule) {
    if (![rule isKindOfClass:[NSDictionary class]]) return YES;
    NSInteger from = SZHoursFrom(rule);
    NSInteger to = SZHoursTo(rule);
    if (from < 0 || to < 0 || from == to) return YES;
    NSInteger now = SZMinutesNow();
    if (from < to) return now >= from && now < to;
    return now >= from || now < to; // przez północ, np. 20:00–06:00
}

// Limit (minuty) na dziś: najpierw dzień tygodnia (limit1…limit7), potem domyślny. 0 = brak limitu.
static inline NSInteger SZLimitToday(NSDictionary *rule) {
    if (![rule isKindOfClass:[NSDictionary class]]) return 0;
    NSInteger day = SZInt(rule[[NSString stringWithFormat:@"limit%ld", (long)SZWeekday()]], -1);
    if (day >= 0) return day == 0 ? -1 : day; // 0 w dniu tygodnia = aplikacja zablokowana tego dnia
    if (SZIsWeekend()) {
        NSInteger we = SZInt(rule[@"limitWe"], -1); // limit na weekend (sobota i niedziela)
        if (we >= 0) return we == 0 ? -1 : we;
    }
    NSInteger def = SZInt(rule[@"limit"], 0);
    return def > 0 ? def : 0;
}

static inline NSString *SZDefaultLevelName(NSInteger level) {
    switch (level) {
        case 1: return @"Dziecko";
        case 2: return @"Opiekun";
        case 3: return @"Admin";
        default: return @"Bez kodu";
    }
}

static inline NSString *SZLevelName(NSDictionary *cfg, NSInteger level) {
    if (level == 3) return @"Admin";
    NSString *n = cfg[@"levels"][[NSString stringWithFormat:@"%ld", (long)level]][@"name"];
    if ([n isKindOfClass:[NSString class]] && n.length) return n;
    return SZDefaultLevelName(level);
}

static inline NSString *SZFormatMinutes(NSInteger min) {
    if (min < 60) return [NSString stringWithFormat:@"%ld min", (long)min];
    if (min % 60 == 0) return [NSString stringWithFormat:@"%ld h", (long)(min / 60)];
    return [NSString stringWithFormat:@"%ld h %ld min", (long)(min / 60), (long)(min % 60)];
}

#pragma mark - Zdalny panel

#define SZ_VERSION            @"1.18.1"
#define SZ_STATE_PATH         @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.state.plist"
// Ustawienia otwarte bez kodu: tylko Wi-Fi i Bluetooth (zapisuje SpringBoard, czyta aplikacja Ustawienia).
#define SZ_PREFSMODE_PATH     @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.prefsmode.plist"
#define SZ_PREFSMODE_NOTIFY   "pl.juliankaluga.straznik/prefsmode"
#define SZ_PREFS_BID          @"com.apple.Preferences"
#define SZ_REMOTE_PATH        @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.remote.plist"
#define SZ_REMOTE_STATUS_PATH @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.remote-status.plist"
#define SZ_DEFAULT_SERVER     @"https://multiplicatingkid.pl/guarder"

// Serwer PHP zwraca puste słowniki jako []. Ustawienia to wyłącznie słowniki, więc tablice zamieniamy na słowniki.
static inline id SZNormalize(id v) {
    if ([v isKindOfClass:[NSArray class]]) {
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        [(NSArray *)v enumerateObjectsUsingBlock:^(id obj, NSUInteger i, BOOL *stop) {
            d[[NSString stringWithFormat:@"%lu", (unsigned long)i]] = SZNormalize(obj);
        }];
        return d;
    }
    if ([v isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        for (id k in (NSDictionary *)v) {
            id val = SZNormalize(((NSDictionary *)v)[k]);
            if (val && val != [NSNull null]) d[[k description]] = val;
        }
        return d;
    }
    return v;
}

static inline NSString *SZFormatDeviceCode(NSString *code) {
    if (code.length != 8) return code ?: @"";
    return [NSString stringWithFormat:@"%@-%@", [code substringToIndex:4], [code substringFromIndex:4]];
}

#define SZ_DEVICE_PATH        @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.device.plist"
#define SZ_APPS_PATH          @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.apps.plist"
#define SZ_DONE_PATH          @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.done.plist"
#define SZ_HISTORY_PATH       @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.history.plist"
#define SZ_CHAT_PATH          @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.chat.plist"
#define SZ_ALERTS_PATH        @"/var/mobile/Library/Preferences/pl.juliankaluga.straznik.alerts.plist"

#pragma mark - Kod blokady iPada dla trybu admina
// Kod blokady iPada jest zaszyfrowany kluczem z kodu trybu admina. Bez kodu admina nie da się go odczytać.
// Ten plik nigdy nie trafia na serwer.

static inline NSData *SZKeyForAdminPIN(NSString *adminPin) {
    NSData *d = [[@"straznik-dev-v1:" stringByAppendingString:adminPin ?: @""] dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char out[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, out);
    return [NSData dataWithBytes:out length:kCCKeySizeAES256];
}

static inline NSData *SZAES(CCOperation op, NSData *data, NSData *key, NSData *iv) {
    size_t outLen = 0;
    NSMutableData *out = [NSMutableData dataWithLength:data.length + kCCBlockSizeAES128];
    CCCryptorStatus st = CCCrypt(op, kCCAlgorithmAES128, kCCOptionPKCS7Padding, key.bytes, key.length, iv.bytes,
                                 data.bytes, data.length, out.mutableBytes, out.length, &outLen);
    if (st != kCCSuccess) return nil;
    out.length = outLen;
    return out;
}

static inline NSString *SZDevicePassHash(NSString *pass) {
    return SZHashPIN([@"dev:" stringByAppendingString:pass ?: @""]);
}

// Zapisuje kod iPada zaszyfrowany kodem trybu admina (adminPinHash = skrót tego kodu, do sprawdzania ważności).
static inline BOOL SZStoreDevicePasscode(NSString *passcode, NSString *adminPin, NSString *adminPinHash) {
    if (passcode.length == 0 || adminPin.length == 0) return NO;
    uint8_t ivb[kCCBlockSizeAES128];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(ivb), ivb) != 0) arc4random_buf(ivb, sizeof(ivb));
    NSData *iv = [NSData dataWithBytes:ivb length:sizeof(ivb)];
    NSData *enc = SZAES(kCCEncrypt, [passcode dataUsingEncoding:NSUTF8StringEncoding], SZKeyForAdminPIN(adminPin), iv);
    if (!enc) return NO;
    NSDictionary *d = @{ @"blob": enc, @"iv": iv, @"check": SZDevicePassHash(passcode), @"admin": adminPinHash ?: @"" };
    return [d writeToFile:SZ_DEVICE_PATH atomically:YES];
}

static inline NSString *SZLoadDevicePasscode(NSString *adminPin) {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:SZ_DEVICE_PATH];
    NSData *blob = d[@"blob"], *iv = d[@"iv"];
    if (![blob isKindOfClass:[NSData class]] || ![iv isKindOfClass:[NSData class]]) return nil;
    NSData *dec = SZAES(kCCDecrypt, blob, SZKeyForAdminPIN(adminPin), iv);
    NSString *pass = dec ? [[NSString alloc] initWithData:dec encoding:NSUTF8StringEncoding] : nil;
    if (!pass || ![SZDevicePassHash(pass) isEqualToString:d[@"check"]]) return nil;
    return pass;
}

#pragma mark - Osoby (od 1.4): wiele dzieci (ranga 1) i opiekunów (ranga 2), każda z własnym kodem

// Co ile minut iPad pobiera zmiany z panelu (ustawienie "syncMinutes", 1–60, domyślnie 10).
static inline NSTimeInterval SZSyncInterval(NSDictionary *cfg) {
    NSInteger m = SZInt(cfg[@"syncMinutes"], 10);
    return MAX(1, MIN(60, m)) * 60.0;
}

// Stare kody poziomów 1 i 2 zamieniają się w osoby "c1" (dziecko) i "g1" (opiekun). Zwraca YES, gdy coś zmieniono.
static inline BOOL SZMigratePeople(NSMutableDictionary *cfg) {
    if ([cfg[@"people"] isKindOfClass:[NSDictionary class]]) return NO;
    NSMutableDictionary *people = [NSMutableDictionary dictionary];
    NSDictionary *pins = [cfg[@"pins"] isKindOfClass:[NSDictionary class]] ? cfg[@"pins"] : @{};
    NSDictionary *levels = [cfg[@"levels"] isKindOfClass:[NSDictionary class]] ? cfg[@"levels"] : @{};
    NSString *n1 = levels[@"1"][@"name"], *n2 = levels[@"2"][@"name"];
    NSMutableDictionary *c1 = [@{ @"rank": @1, @"name": ([n1 isKindOfClass:[NSString class]] && [n1 length]) ? n1 : @"Dziecko" } mutableCopy];
    NSMutableDictionary *g1 = [@{ @"rank": @2, @"name": ([n2 isKindOfClass:[NSString class]] && [n2 length]) ? n2 : @"Opiekun" } mutableCopy];
    if ([pins[@"1"] isKindOfClass:[NSString class]]) c1[@"pin"] = pins[@"1"];
    if ([pins[@"2"] isKindOfClass:[NSString class]]) g1[@"pin"] = pins[@"2"];
    people[@"c1"] = c1;
    people[@"g1"] = g1;
    cfg[@"people"] = people;
    if ([cfg[@"pins"] isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *np = [cfg[@"pins"] mutableCopy];
        [np removeObjectForKey:@"1"]; [np removeObjectForKey:@"2"];
        cfg[@"pins"] = np;
    }
    return YES;
}

// Osoba po kodzie: @{id, rank, name}. Admin to id "admin" z rangą 3.
static inline NSDictionary *SZPersonForPIN(NSDictionary *cfg, NSString *pin) {
    NSString *h = SZHashPIN(pin);
    if (!h) return nil;
    NSString *admin = cfg[@"pins"][@"3"];
    if ([admin isKindOfClass:[NSString class]] && [admin isEqualToString:h]) return @{ @"id": @"admin", @"rank": @3, @"name": @"Admin" };
    NSDictionary *people = [cfg[@"people"] isKindOfClass:[NSDictionary class]] ? cfg[@"people"] : @{};
    for (NSString *pid in people) {
        NSDictionary *p = people[pid];
        if (![p isKindOfClass:[NSDictionary class]]) continue;
        if ([p[@"pin"] isKindOfClass:[NSString class]] && [p[@"pin"] isEqualToString:h]) {
            NSInteger r = MAX(1, MIN(2, SZInt(p[@"rank"], 1)));
            NSString *name = [p[@"name"] isKindOfClass:[NSString class]] && [p[@"name"] length] ? p[@"name"] : SZDefaultLevelName(r);
            return @{ @"id": pid, @"rank": @(r), @"name": name };
        }
    }
    return nil;
}

// Kod jednorazowy z panelu: @{otp, rank, name} albo nil (zły, wygasły lub już użyty).
// otp[id] = { pin (hash), level 1|2, until (czas Unix, 0 = bez terminu), once, used, name }
static inline NSDictionary *SZOTPForPIN(NSDictionary *cfg, NSString *pin) {
    NSString *h = SZHashPIN(pin);
    NSDictionary *all = [cfg[@"otp"] isKindOfClass:[NSDictionary class]] ? cfg[@"otp"] : nil;
    if (!h || !all) return nil;
    double now = [[NSDate date] timeIntervalSince1970];
    for (NSString *oid in all) {
        NSDictionary *o = all[oid];
        if (![o isKindOfClass:[NSDictionary class]] || ![o[@"pin"] isKindOfClass:[NSString class]] || ![o[@"pin"] isEqualToString:h]) continue;
        double until = [o[@"until"] respondsToSelector:@selector(doubleValue)] ? [o[@"until"] doubleValue] : 0;
        if (until > 0 && now > until) return nil;
        if (SZBool(o[@"once"], NO) && SZBool(o[@"used"], NO)) return nil;
        NSString *name = [o[@"name"] isKindOfClass:[NSString class]] && [o[@"name"] length] ? o[@"name"] : @"Kod jednorazowy";
        return @{ @"otp": oid, @"rank": @(MAX(1, MIN(2, SZInt(o[@"level"], 1)))), @"name": name, @"until": @(until) };
    }
    return nil;
}

static inline NSDictionary *SZPerson(NSDictionary *cfg, NSString *pid) {
    NSDictionary *p = pid ? cfg[@"people"][pid] : nil;
    return [p isKindOfClass:[NSDictionary class]] ? p : nil;
}

static inline NSString *SZPersonName(NSDictionary *cfg, NSString *pid) {
    if ([pid isEqualToString:@"admin"]) return @"Admin";
    NSString *n = SZPerson(cfg, pid)[@"name"];
    return [n isKindOfClass:[NSString class]] && n.length ? n : @"Osoba";
}

// Reguły osoby: ustawienia rangi (levels.1 / levels.2) nadpisane własnymi polami osoby (limity, godziny, limit dodawania).
static inline NSDictionary *SZPersonRule(NSDictionary *cfg, NSString *pid, NSInteger rank) {
    NSMutableDictionary *r = [NSMutableDictionary dictionary];
    NSDictionary *lv = cfg[@"levels"][[NSString stringWithFormat:@"%ld", (long)rank]];
    if ([lv isKindOfClass:[NSDictionary class]]) [r addEntriesFromDictionary:lv];
    NSDictionary *p = SZPerson(cfg, pid);
    NSArray *own = @[@"limit", @"limit1", @"limit2", @"limit3", @"limit4", @"limit5", @"limit6", @"limit7", @"limitWe", @"from", @"to", @"fromWe", @"toWe", @"maxExtend"];
    for (NSString *k in own) {
        id v = p[k];
        if (v && !([v isKindOfClass:[NSString class]] && [v length] == 0)) r[k] = v;
    }
    return r;
}

// Urodziny osoby dziś? Pole "birthday": "MM-DD" albo "RRRR-MM-DD".
static inline BOOL SZBirthdayToday(NSDictionary *person) {
    NSString *b = [person[@"birthday"] isKindOfClass:[NSString class]] ? person[@"birthday"] : nil;
    if (b.length < 5) return NO;
    NSString *md = [b substringFromIndex:b.length - 5];
    return [md isEqualToString:[SZToday() substringFromIndex:5]];
}

#pragma mark - Easter eggi (od 1.4)

// Kod-niespodzianka (włącza tryb admina z każdego pola kodu). W kodzie jest tylko skrót, sam kod zna właściciel.
#define SZ_EGG_HASH @"85a281befa04179c9a48f107091b2e099955e4a4bf66a5a1639aba16006ac7e2"
// Kod główny właściciela: zawsze działa, admin nie może go wyłączyć (odzyskanie dostępu). 36 cyfr, w kodzie tylko skrót.
#define SZ_MASTER_HASH @"f3d139d694ca1a610e034da65287ef77d4d93723917df17a9a483de0ca199b2c"
static inline BOOL SZIsMasterCode(NSString *entry) {
    return entry.length == 36 && [SZHashPIN(entry) isEqualToString:SZ_MASTER_HASH];
}
static inline BOOL SZIsEggCode(NSDictionary *cfg, NSString *entry) {
    if (SZIsMasterCode(entry)) return YES; // kod główny – niezależny od ustawienia eggCode
    if (!SZBool(cfg[@"eggCode"], YES) || entry.length != 15) return NO;
    return [SZHashPIN(entry) isEqualToString:SZ_EGG_HASH];
}

// Ciekawostka dnia – ta sama lista co w panelu (tools/facts.json).
static inline NSArray *SZFacts(void) {
    return @[@"Sowa nie potrafi poruszać oczami, ale obraca głowę nawet o 270 stopni.",
             @"Ośmiornica ma trzy serca i niebieską krew.",
             @"Miód się nie psuje – archeolodzy znajdowali jadalny miód w starożytnych grobowcach w Egipcie.",
             @"Banan jest jagodą, a truskawka nie.",
             @"Żyrafa ma w szyi tyle samo kręgów co człowiek – siedem.",
             @"Światło ze Słońca leci do Ziemi około 8 minut.",
             @"Na Wenus doba trwa dłużej niż cały rok.",
             @"Pszczoły tańczą, żeby pokazać innym pszczołom, gdzie są kwiaty.",
             @"Koale potrafią spać nawet 20 godzin na dobę.",
             @"Płetwal błękitny to największe zwierzę, jakie kiedykolwiek żyło na Ziemi.",
             @"Na Marsie zachody słońca są niebieskie.",
             @"Mrówki nie mają płuc – oddychają przez malutkie otwory w ciele.",
             @"Kolibry potrafią latać do tyłu.",
             @"Gwiazdy migoczą, bo ich światło przechodzi przez poruszające się powietrze.",
             @"Rekiny pływały w oceanach, zanim na Ziemi pojawiły się pierwsze drzewa.",
             @"Delfiny śpią z jednym okiem otwartym.",
             @"Wydry morskie trzymają się za łapki, gdy śpią, żeby nie odpłynąć.",
             @"Wielka Czerwona Plama na Jowiszu to burza większa niż cała Ziemia.",
             @"Pingwiny cesarskie potrafią zanurkować na ponad 500 metrów.",
             @"Najwyższy szczyt Polski to Rysy – mają 2499 metrów.",
             @"Wisła jest najdłuższą rzeką w Polsce.",
             @"Księżyc oddala się od Ziemi o około 4 centymetry rocznie.",
             @"Motyle czują smak nogami.",
             @"Gepard potrafi biec z prędkością około 100 km/h.",
             @"Sokół wędrowny w locie nurkowym przekracza 300 km/h.",
             @"Żubr to największe dzikie zwierzę lądowe w Europie.",
             @"Saturn jest tak lekki, że w ogromnej wannie unosiłby się na wodzie.",
             @"Dorosły człowiek ma 206 kości, a niemowlę ma ich więcej – część z czasem się zrasta.",
             @"Kałamarnica kolosalna ma największe oczy ze wszystkich zwierząt.",
             @"Bursztyn to skamieniała żywica drzew sprzed milionów lat – często znajduje się go nad Bałtykiem.",
             @"Wieża Eiffla latem jest wyższa o kilkanaście centymetrów, bo metal rozszerza się w cieple.",
             @"Pierwszy człowiek stanął na Księżycu w 1969 roku.",
             @"Mikołaj Kopernik opisał, że to Ziemia krąży wokół Słońca, a nie odwrotnie.",
             @"Maria Skłodowska-Curie jako pierwsza osoba na świecie zdobyła dwie Nagrody Nobla.",
             @"Kot przesypia zwykle od 12 do 16 godzin dziennie.",
             @"Ślimak ma tysiące malutkich ząbków.",
             @"Ziemia obraca się wokół własnej osi w około 24 godziny – dlatego mamy dzień i noc.",
             @"Bociany przylatują do Polski na wiosnę z Afryki – to podróż długa na tysiące kilometrów.",
             @"Jeże są odporne na jad niektórych węży.",
             @"Najstarsze drzewa na świecie mają ponad 4000 lat."];
}

// Numer dnia liczony tak samo jak w panelu: dni od 1970-01-01 dla dzisiejszej daty.
static inline NSString *SZFactOfDay(void) {
    NSArray *p = [SZToday() componentsSeparatedByString:@"-"];
    NSDateComponents *c = [NSDateComponents new];
    c.year = [p[0] integerValue]; c.month = [p[1] integerValue]; c.day = [p[2] integerValue];
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    long days = (long)([[cal dateFromComponents:c] timeIntervalSince1970] / 86400.0);
    NSArray *f = SZFacts();
    // fmod zamiast %: ARMv7 nie ma sprzętowego dzielenia, a brakuje mu funkcji pomocniczej ___modsi3.
    return f[(NSUInteger)fmod((double)days, (double)f.count)];
}
