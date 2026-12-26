#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
// Powiadomienia aplikacji. Apple pozwala na prawdziwy push tylko z płatnym kontem twórcy, więc aplikacja sama pyta serwer:
// gdy jest otwarta co 30 s, chwilę po wyjściu co 5 s, a zamknięta wtedy, gdy iOS da jej czas (BGAppRefreshTask).
@interface SZNotify : NSObject <UNUserNotificationCenterDelegate>
@property (copy) void (^open)(NSString *go);   // stuknięte powiadomienie: adres „?go=…”
@property (copy) void (^changed)(void);        // włączone albo wyłączone
@property (copy) NSURL *(^api)(void);
@property (nonatomic) BOOL on;
@property (readonly) NSString *token;
+ (instancetype)shared;
- (void)start;
- (void)ask:(void (^)(BOOL ok))done;
- (void)pollTest;
@end
