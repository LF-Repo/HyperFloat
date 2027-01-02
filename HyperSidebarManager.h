#import <UIKit/UIKit.h>

@interface HyperSidebarManager : NSObject

+ (instancetype)sharedManager;

- (void)startIfNeeded;
- (void)reloadFromPreferences;
- (void)applyInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration force:(BOOL)force;
- (void)hideForLockScreen;
- (void)restoreAfterUnlock;
- (void)hideForNotificationCenterAnimated:(BOOL)animated;
- (void)restoreAfterNotificationCenterAnimated:(BOOL)animated;
- (void)hideForControlCenterAnimated:(BOOL)animated;
- (void)restoreAfterControlCenterAnimated:(BOOL)animated;
- (void)collapseIfExpandedAnimated:(BOOL)animated;

@end
