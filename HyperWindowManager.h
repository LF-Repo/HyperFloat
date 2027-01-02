#import <UIKit/UIKit.h>

@class HyperFloatingWindow;

@interface HyperWindowManager : NSObject

+ (instancetype)sharedManager;

- (NSArray<HyperFloatingWindow *> *)windows;
- (BOOL)hasVisibleWindows;
- (BOOL)isHostingBundleID:(NSString *)bundleID;
- (HyperFloatingWindow *)windowForBundleID:(NSString *)bundleID;

- (HyperFloatingWindow *)showWindowForApp:(id)app atPoint:(CGPoint)point isLeft:(BOOL)isLeft;
- (HyperFloatingWindow *)showMiniWindowForApp:(id)app;
- (HyperFloatingWindow *)showMaxWindowForApp:(id)app;
- (HyperFloatingWindow *)showWindowForApp:(id)app maxWindow:(BOOL)maxWindow fromRect:(CGRect)fromRect;
- (HyperFloatingWindow *)showSidebarWindowForApp:(id)app
                                    fromIconRect:(CGRect)iconRect
                                      customIcon:(UIImage *)customIcon
                                      dropCenter:(CGPoint)dropCenter
                                   useDropCenter:(BOOL)useDropCenter;
- (HyperFloatingWindow *)showBlankTestWindow;

- (void)removeWindow:(HyperFloatingWindow *)window;
- (void)bringWindowToFront:(HyperFloatingWindow *)window;
- (CGFloat)resolveDockedYForWindow:(HyperFloatingWindow *)targetWindow proposedCenterY:(CGFloat)proposedY;

- (void)applyInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration force:(BOOL)force;
- (void)handleHostedScene:(id)scene didChangeOrientation:(UIInterfaceOrientation)orientation;
- (void)handleHostedSceneDidInvalidate:(id)scene;
- (void)hideAllForLockScreen;
- (void)restoreAllAfterUnlock;
- (void)hideAllForNotificationCenterAnimated:(BOOL)animated;
- (void)restoreAllAfterNotificationCenterAnimated:(BOOL)animated;
- (void)hideAllForControlCenterAnimated:(BOOL)animated;
- (void)restoreAllAfterControlCenterAnimated:(BOOL)animated;
- (void)refreshVisibleScenesAfterCoverSheetDismiss;
- (void)handleFrontDisplayDidChangeToBundleID:(NSString *)bundleID;

@end
