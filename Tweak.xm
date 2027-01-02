#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
#import "HyperFloatCommon.h"
#import "HyperFloatingWindow.h"
#import "HyperFloatingViewController.h"
#import "HyperWindowManager.h"
#import "HyperSidebarManager.h"
#import "POCameraGrantState.h"
#import "HyperFloatNotificationFeatures.h"

#ifdef __cplusplus
extern "C" {
#endif
extern void HFFloatShortcutForBundleIdentifier(NSString *bundleID, BOOL maxWindow);
extern void HFDidMoveSwitcherCardToWindow(id card);
extern BOOL HFIsSwitcherMenuActive(void);
#ifdef __cplusplus
}
#endif

// ============================================================================
// 全局共享状态定义
// ============================================================================
BOOL g_singleWindowMode = NO;
NSInteger g_maxWindows = 4;
BOOL g_doubleTapMiniFullscreen = YES;
CGFloat g_doubleTapMiniInterval = 0.20;
BOOL g_switcherLongPressEnabled = YES;
BOOL g_iconMenuEnabled = YES;

BOOL g_notifMiniWindow = NO;
BOOL g_notifBannerTapEnabled = NO;
NSInteger g_notifBannerHoldMode = HFNotifHoldModeHoldPullRelease;
BOOL g_notifNCTapEnabled = NO;
NSInteger g_notifNCHoldMode = HFNotifHoldModeHoldPullRelease;

CGFloat g_cornerRadius = 28.0;
CGFloat g_miniWindowWidth = 110.0;
CGFloat g_switcherIconScale = 100.0;
BOOL g_blurBackgroundEnabled = YES;
BOOL g_keepWindowInNC = YES;
BOOL g_keepWindowInCC = YES;
BOOL g_freeResizeEnabled = YES;
BOOL g_keyboardInWindowEnabled = NO;
BOOL g_keyboardForceStretchEnabled = NO;
BOOL g_newSwipeUpCloseAnim = YES;
BOOL g_fullscreenExpandAnim = YES;
NSInteger g_sidebarAppearanceMode = 0;
NSInteger g_windowMaskAppearanceMode = 0;

BOOL g_sidebarEnabled = YES;
BOOL g_sidebarLockPosition = NO;
CGFloat g_sidebarBarLength = 96.0;
CGFloat g_sidebarBarAlpha = 0.22;
CGFloat g_sidebarEdgeInset = 2.0;
CGFloat g_sidebarVisibleCount = 6.5;
BOOL g_sidebarIsRight = NO;
CGFloat g_sidebarYRatio = 0.26;
NSArray<NSString *> *g_sidebarApps = nil;
NSDictionary<NSString *, NSString *> *g_sidebarCustomIcons = nil;
BOOL g_sidebarCutoutShowOverlay = NO;
BOOL g_sidebarCutoutAvoidBar = NO;
BOOL g_sidebarCutoutAvoidPanel = NO;
CGFloat g_sidebarCutoutTopOffset = 11.0;
CGFloat g_sidebarCutoutLength = 126.0;
CGFloat g_sidebarCutoutWidth = 37.0;

BOOL g_sideDockingEnabled = YES;
BOOL g_disableBottomBarQuickClose = NO;
BOOL g_tapTopBarSideMini = NO;
BOOL g_flingTopCornerMini = NO;
BOOL g_longPressMenuEnabled = YES;
BOOL g_gestureEnabled = YES;
NSArray<NSString *> *g_pillButtonsNormal = nil;
NSArray<NSString *> *g_pillButtonsCompact = nil;

BOOL g_cameraBackgroundEnabled = YES;
BOOL g_forceForegroundEnabled = YES;
BOOL g_customSceneEnabled = YES;

BOOL g_debugLogEnabled = NO;
NSInteger g_touchZoneMode = HFTouchZoneModeOpaqueHit;
BOOL g_showTouchZoneOverlay = NO;
CGFloat g_topBarInnerHeight = 24.0;
CGFloat g_topBarOuterHeight = 14.0;
CGFloat g_topBarWidth = 88.0;
CGFloat g_topDragBarInnerHeight = 24.0;
CGFloat g_topDragBarOuterHeight = 14.0;
CGFloat g_cornerInnerSize = 16.0;
CGFloat g_cornerOuterSize = 24.0;
CGFloat g_bottomBarInnerHeight = 20.0;
CGFloat g_bottomBarOuterHeight = 18.0;
CGFloat g_bottomBarWidth = 96.0;

NSMutableSet<NSString *> *g_hostedBundleIDs = nil;
NSMutableDictionary<NSString *, NSNumber *> *g_hostedPids = nil;
NSMutableDictionary<NSString *, id> *g_wakeAssertions = nil;
NSMutableDictionary<NSString *, NSNumber *> *g_floatingShowTimestamps = nil;

static NSString *g_hfSuppressLaunchAnimBundleID = nil;
static CFTimeInterval g_hfSuppressLaunchAnimDeadline = 0.0;
static CFTimeInterval g_hfSuppressHomeAnimDeadline = 0.0;
static CFTimeInterval g_hfLastCornerGestureReleaseTs = 0.0;

CFTimeInterval HFLastCornerGestureReleaseTimestamp(void) {
    return g_hfLastCornerGestureReleaseTs;
}

void HFArmSuppressLaunchAnimationForBundleID(NSString *bundleID, NSTimeInterval duration) {
    if (!bundleID.length) return;
    g_hfSuppressLaunchAnimBundleID = [bundleID copy];
    g_hfSuppressLaunchAnimDeadline = CACurrentMediaTime() + MAX(0.3, duration);
    HFLog(@"[FullscreenExpand] Armed system launch animation suppression for %@ (%.2fs)", bundleID, duration);
}

void HFClearSuppressLaunchAnimation(void) {
    g_hfSuppressLaunchAnimBundleID = nil;
    g_hfSuppressLaunchAnimDeadline = 0.0;
}

BOOL HFHasPendingFullscreenExpandHandoff(void) {
    if (!g_hfSuppressLaunchAnimBundleID.length) return NO;
    if (CACurrentMediaTime() > g_hfSuppressLaunchAnimDeadline) {
        g_hfSuppressLaunchAnimBundleID = nil;
        g_hfSuppressLaunchAnimDeadline = 0.0;
        return NO;
    }
    return YES;
}

static id HFValueForKeySafe(id obj, NSString *key) {
    if (!obj || !key.length) return nil;
    @try {
        SEL sel = NSSelectorFromString(key);
        if ([obj respondsToSelector:sel]) {
            return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
        }
        return [obj valueForKey:key];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

static BOOL HFApplySuppressLaunchAnimationIfNeeded(id request) {
    if (!request) return NO;
    BOOL suppressHome = (g_hfSuppressHomeAnimDeadline > 0.0 && CACurrentMediaTime() <= g_hfSuppressHomeAnimDeadline);
    BOOL suppressLaunch = HFHasPendingFullscreenExpandHandoff();
    if (!suppressHome && !suppressLaunch) return NO;

    @try {
        id appCtx = HFValueForKeySafe(request, @"applicationContext");
        if (!appCtx) return NO;

        BOOL matched = NO;
        id actEntity = HFValueForKeySafe(appCtx, @"activatingEntity");
        if (suppressHome) {
            NSString *actClsName = actEntity ? NSStringFromClass([actEntity class]) : nil;
            if (actClsName && [actClsName containsString:@"HomeScreen"]) {
                matched = YES;
            }
        }
        if (!matched && suppressLaunch) {
            NSString *targetBid = g_hfSuppressLaunchAnimBundleID;
            if (targetBid.length) {
                if (actEntity) {
                    id app = HFValueForKeySafe(actEntity, @"application");
                    NSString *bid = HFValueForKeySafe(app, @"bundleIdentifier");
                    if (!bid.length) {
                        id sceneEntity = HFValueForKeySafe(actEntity, @"applicationSceneEntity");
                        id sApp = HFValueForKeySafe(sceneEntity, @"application");
                        bid = HFValueForKeySafe(sApp, @"bundleIdentifier");
                    }
                    if ([bid isKindOfClass:[NSString class]] && [bid isEqualToString:targetBid]) {
                        matched = YES;
                    }
                }
                if (!matched) {
                    id entities = HFValueForKeySafe(appCtx, @"applicationSceneEntities");
                    if ([entities isKindOfClass:[NSSet class]]) {
                        for (id entity in (NSSet *)entities) {
                            id app = HFValueForKeySafe(entity, @"application");
                            NSString *bid = HFValueForKeySafe(app, @"bundleIdentifier");
                            if ([bid isKindOfClass:[NSString class]] && [bid isEqualToString:targetBid]) {
                                matched = YES;
                                break;
                            }
                        }
                    }
                }
                if (!matched) {
                    id label = HFValueForKeySafe(request, @"eventLabel");
                    if ([label isKindOfClass:[NSString class]] && [(NSString *)label containsString:@"SBFluidSwitcherGesture"]) {
                        matched = YES;
                    }
                }
            }
        }
        if (!matched) return NO;

        SEL setAnimDisSel = NSSelectorFromString(@"setAnimationDisabled:");
        if ([appCtx respondsToSelector:setAnimDisSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(appCtx, setAnimDisSel, YES);
        }
        if ([request respondsToSelector:setAnimDisSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(request, setAnimDisSel, YES);
        }
        HFLog(@"[TransitionSuppress] Suppressed system transition animation (home=%d, target=%@)",
              suppressHome, g_hfSuppressLaunchAnimBundleID ?: @"HomeScreen");
        return YES;
    } @catch (NSException *e) {
        HFLog(@"[TransitionSuppress] suppress check exception: %@", e);
        return NO;
    }
}

void HFGoHomeWithoutAnimation(void) {
    g_hfSuppressHomeAnimDeadline = CACurrentMediaTime() + 1.2;
    BOOL ok = NO;
    @try {
        Class wsClass = NSClassFromString(@"SBMainWorkspace");
        Class homeEntityClass = NSClassFromString(@"SBHomeScreenEntity");
        if (wsClass && homeEntityClass) {
            id ws = [wsClass respondsToSelector:@selector(_instanceIfExists)]
                ? ((id (*)(id, SEL))objc_msgSend)(wsClass, @selector(_instanceIfExists))
                : ([wsClass respondsToSelector:@selector(sharedInstance)]
                    ? ((id (*)(id, SEL))objc_msgSend)(wsClass, @selector(sharedInstance))
                    : nil);
            SEL reqSel = NSSelectorFromString(@"requestTransitionWithOptions:builder:validator:");
            if (ws && [ws respondsToSelector:reqSel]) {
                id homeEntity = [[homeEntityClass alloc] init];
                void (^builder)(id) = ^(id request) {
                    SEL modSel = NSSelectorFromString(@"modifyApplicationContext:");
                    if ([request respondsToSelector:modSel]) {
                        void (^ctxBlock)(id) = ^(id ctx) {
                            SEL setActSel = NSSelectorFromString(@"setActivatingEntity:");
                            if ([ctx respondsToSelector:setActSel]) {
                                ((void (*)(id, SEL, id))objc_msgSend)(ctx, setActSel, homeEntity);
                            }
                            SEL setAnimDisSel = NSSelectorFromString(@"setAnimationDisabled:");
                            if ([ctx respondsToSelector:setAnimDisSel]) {
                                ((void (*)(id, SEL, BOOL))objc_msgSend)(ctx, setAnimDisSel, YES);
                            }
                        };
                        ((void (*)(id, SEL, id))objc_msgSend)(request, modSel, ctxBlock);
                    }
                    SEL setAnimDisSel = NSSelectorFromString(@"setAnimationDisabled:");
                    if ([request respondsToSelector:setAnimDisSel]) {
                        ((void (*)(id, SEL, BOOL))objc_msgSend)(request, setAnimDisSel, YES);
                    }
                };
                BOOL (^validator)(id) = ^BOOL(id request) {
                    (void)request;
                    return YES;
                };
                ok = ((BOOL (*)(id, SEL, NSUInteger, id, id))objc_msgSend)(ws, reqSel, 0, builder, validator);
                HFLog(@"[FullscreenShrink] SBMainWorkspace -> SBHomeScreenEntity (silent) ok=%d", ok);
            }
        }
    } @catch (NSException *e) {
        HFLog(@"[FullscreenShrink] SBMainWorkspace home transition exception: %@", e);
    }

    if (!ok) {
        Class uiControllerClass = NSClassFromString(@"SBUIController");
        if (uiControllerClass && [uiControllerClass respondsToSelector:@selector(sharedInstance)]) {
            id controller = ((id (*)(id, SEL))objc_msgSend)(uiControllerClass, @selector(sharedInstance));
            SEL homeUpSel = NSSelectorFromString(@"handleHomeButtonSinglePressUp");
            if (controller && [controller respondsToSelector:homeUpSel]) {
                @try {
                    ((BOOL (*)(id, SEL))objc_msgSend)(controller, homeUpSel);
                    HFLog(@"[FullscreenShrink] Fallback SBUIController handleHomeButtonSinglePressUp");
                } @catch (__unused NSException *e) {}
            }
        }
    }
}

void HFLaunchAppFullscreenWithoutAnimation(NSString *bundleID) {
    if (!bundleID.length) return;
    HFArmSuppressLaunchAnimationForBundleID(bundleID, 1.5);

    BOOL launched = NO;
    @try {
        Class wsClass = NSClassFromString(@"SBMainWorkspace");
        Class appCtrlCls = NSClassFromString(@"SBApplicationController");
        Class entityCls = NSClassFromString(@"SBDeviceApplicationSceneEntity");
        if (wsClass && appCtrlCls && entityCls) {
            id ws = [wsClass respondsToSelector:@selector(_instanceIfExists)]
                ? ((id (*)(id, SEL))objc_msgSend)(wsClass, @selector(_instanceIfExists))
                : ([wsClass respondsToSelector:@selector(sharedInstance)]
                    ? ((id (*)(id, SEL))objc_msgSend)(wsClass, @selector(sharedInstance))
                    : nil);
            id appCtrl = [appCtrlCls respondsToSelector:@selector(sharedInstance)]
                ? ((id (*)(id, SEL))objc_msgSend)(appCtrlCls, @selector(sharedInstance))
                : nil;
            id sbApp = (appCtrl && [appCtrl respondsToSelector:@selector(applicationWithBundleIdentifier:)])
                ? ((id (*)(id, SEL, id))objc_msgSend)(appCtrl, @selector(applicationWithBundleIdentifier:), bundleID)
                : nil;
            SEL initEntSel = NSSelectorFromString(@"initWithApplicationForMainDisplay:");
            id entity = (sbApp && [entityCls instancesRespondToSelector:initEntSel])
                ? ((id (*)(id, SEL, id))objc_msgSend)([entityCls alloc], initEntSel, sbApp)
                : nil;
            SEL reqSel = NSSelectorFromString(@"requestTransitionWithOptions:builder:validator:");
            if (ws && entity && [ws respondsToSelector:reqSel]) {
                void (^builder)(id) = ^(id request) {
                    SEL modSel = NSSelectorFromString(@"modifyApplicationContext:");
                    if ([request respondsToSelector:modSel]) {
                        void (^ctxBlock)(id) = ^(id ctx) {
                            SEL setRoleSel = NSSelectorFromString(@"setEntity:forLayoutRole:");
                            SEL setActSel = NSSelectorFromString(@"setActivatingEntity:");
                            if ([ctx respondsToSelector:setRoleSel]) {
                                ((void (*)(id, SEL, id, NSInteger))objc_msgSend)(ctx, setRoleSel, entity, 1);
                            } else if ([ctx respondsToSelector:setActSel]) {
                                ((void (*)(id, SEL, id))objc_msgSend)(ctx, setActSel, entity);
                            }
                            SEL setAnimDisSel = NSSelectorFromString(@"setAnimationDisabled:");
                            if ([ctx respondsToSelector:setAnimDisSel]) {
                                ((void (*)(id, SEL, BOOL))objc_msgSend)(ctx, setAnimDisSel, YES);
                            }
                        };
                        ((void (*)(id, SEL, id))objc_msgSend)(request, modSel, ctxBlock);
                    }
                    SEL setAnimDisSel = NSSelectorFromString(@"setAnimationDisabled:");
                    if ([request respondsToSelector:setAnimDisSel]) {
                        ((void (*)(id, SEL, BOOL))objc_msgSend)(request, setAnimDisSel, YES);
                    }
                };
                BOOL (^validator)(id) = ^BOOL(id request) {
                    (void)request;
                    return YES;
                };
                launched = ((BOOL (*)(id, SEL, NSUInteger, id, id))objc_msgSend)(ws, reqSel, 0, builder, validator);
                HFLog(@"[FullscreenExpand] SBMainWorkspace silent launch %@ -> ok=%d", bundleID, launched);
            }
        }
    } @catch (NSException *e) {
        HFLog(@"[FullscreenExpand] SBMainWorkspace silent launch exception: %@", e);
    }

    if (!launched) {
        UIApplication *app = [UIApplication sharedApplication];
        if ([app respondsToSelector:@selector(launchApplicationWithIdentifier:suspended:)]) {
            [app launchApplicationWithIdentifier:bundleID suspended:NO];
            HFLog(@"[FullscreenExpand] Fallback launchApplicationWithIdentifier: %@ (suppressed via hook)", bundleID);
        }
    }
}

BOOL HFIsMainWorkspaceTransactionBusy(void) {
    Class wsClass = NSClassFromString(@"SBMainWorkspace");
    if (!wsClass) return NO;
    id ws = [wsClass respondsToSelector:@selector(_instanceIfExists)]
        ? ((id (*)(id, SEL))objc_msgSend)(wsClass, @selector(_instanceIfExists))
        : ([wsClass respondsToSelector:@selector(sharedInstance)]
            ? ((id (*)(id, SEL))objc_msgSend)(wsClass, @selector(sharedInstance))
            : nil);
    if (!ws) return NO;
    id tx = HFValueForKeySafe(ws, @"currentTransaction");
    if (!tx) return NO;
    BOOL running = [tx respondsToSelector:@selector(isRunning)] ? ((BOOL (*)(id, SEL))objc_msgSend)(tx, @selector(isRunning)) : YES;
    BOOL complete = [tx respondsToSelector:@selector(isComplete)] ? ((BOOL (*)(id, SEL))objc_msgSend)(tx, @selector(isComplete)) : NO;
    return (running && !complete);
}

static void HFPollWorkspaceIdle(CFTimeInterval deadline, dispatch_block_t block) {
    if (!HFIsMainWorkspaceTransactionBusy() || CACurrentMediaTime() >= deadline) {
        if (block) block();
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.025 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        HFPollWorkspaceIdle(deadline, block);
    });
}

void HFWaitForMainWorkspaceIdleThen(NSTimeInterval maxWait, dispatch_block_t block) {
    if (!block) return;
    if (!HFIsMainWorkspaceTransactionBusy()) {
        block();
        return;
    }
    CFTimeInterval deadline = CACurrentMediaTime() + MAX(0.05, maxWait);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.025 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        HFPollWorkspaceIdle(deadline, block);
    });
}

static BOOL g_gestureArmed = NO;
static BOOL g_gestureIsLeft = NO;
static CGPoint g_gestureReleasePoint = {0, 0};
static id g_gestureCapturedApp = nil;
static __weak UITouch *g_gesturePrimaryTouch = nil;
static UIImpactFeedbackGenerator *g_cornerHaptic = nil;

static FBSOrientationObserver *g_hfOrientationObserver = nil;
UIInterfaceOrientation g_hfActiveOrientation = UIInterfaceOrientationPortrait;
static NSUInteger g_hfEarlyOrientationGen = 0;
static CFTimeInterval g_hfLastSystemOriUpdateTs = 0.0;

// 将触摸点统一换算到当前视觉屏幕方向坐标系（解决横屏 App 内上滑挂起坐标错位问题）
static CGPoint HFOrientedPointFromTouch(UITouch *touch, CGSize *outScreenSize) {
    CGPoint loc = [touch locationInView:nil];
    CGRect winBounds = touch.window ? touch.window.bounds : [UIScreen mainScreen].bounds;
    CGFloat w = winBounds.size.width;
    CGFloat h = winBounds.size.height;
    if (w <= 0.0 || h <= 0.0) {
        winBounds = [UIScreen mainScreen].bounds;
        w = winBounds.size.width;
        h = winBounds.size.height;
    }

    // 如果触摸所属窗口本身已旋转为横屏，直接返回其坐标
    if (w > h) {
        if (outScreenSize) *outScreenSize = CGSizeMake(w, h);
        return loc;
    }

    UIInterfaceOrientation ori = g_hfActiveOrientation;
    if (ori == UIInterfaceOrientationLandscapeRight) {
        // 刘海/灵动岛在左：竖屏 (x, y) -> 横屏 (visX = y, visY = w - x)
        if (outScreenSize) *outScreenSize = CGSizeMake(h, w);
        return CGPointMake(loc.y, w - loc.x);
    }
    if (ori == UIInterfaceOrientationLandscapeLeft) {
        // 刘海/灵动岛在右：竖屏 (x, y) -> 横屏 (visX = h - y, visY = x)
        if (outScreenSize) *outScreenSize = CGSizeMake(h, w);
        return CGPointMake(h - loc.y, loc.x);
    }
    if (ori == UIInterfaceOrientationPortraitUpsideDown) {
        if (outScreenSize) *outScreenSize = CGSizeMake(w, h);
        return CGPointMake(w - loc.x, h - loc.y);
    }

    if (outScreenSize) *outScreenSize = CGSizeMake(w, h);
    return loc;
}

static BOOL HFIsConcreteOrientation(UIInterfaceOrientation orientation) {
    return orientation == UIInterfaceOrientationPortrait ||
           orientation == UIInterfaceOrientationPortraitUpsideDown ||
           orientation == UIInterfaceOrientationLandscapeLeft ||
           orientation == UIInterfaceOrientationLandscapeRight;
}

static void HFApplyOrientationToWindows(UIInterfaceOrientation orientation, NSTimeInterval duration, BOOL force) {
    if (!HFIsConcreteOrientation(orientation)) return;
    void (^applyBlock)(void) = ^{
        if (!force && g_hfActiveOrientation == orientation) {
            return;
        }
        g_hfActiveOrientation = orientation;
        [[HyperWindowManager sharedManager] applyInterfaceOrientation:orientation duration:duration force:force];
        [[HyperSidebarManager sharedManager] applyInterfaceOrientation:orientation duration:duration force:force];
    };
    if ([NSThread isMainThread]) {
        applyBlock();
    } else {
        dispatch_async(dispatch_get_main_queue(), applyBlock);
    }
}

static void HFStartOrientationObserver(void) {
    if (g_hfOrientationObserver) return;
    Class cls = NSClassFromString(@"FBSOrientationObserver");
    if (!cls) return;
    g_hfOrientationObserver = [[cls alloc] init];
    if (!g_hfOrientationObserver) return;

    if ([g_hfOrientationObserver respondsToSelector:@selector(activeInterfaceOrientation)]) {
        NSInteger initial = [g_hfOrientationObserver activeInterfaceOrientation];
        if (HFIsConcreteOrientation((UIInterfaceOrientation)initial)) {
            g_hfActiveOrientation = (UIInterfaceOrientation)initial;
        }
    }

    if (![g_hfOrientationObserver respondsToSelector:@selector(setHandler:)]) {
        g_hfOrientationObserver = nil;
        return;
    }

    [g_hfOrientationObserver setHandler:^(FBSOrientationUpdate *update) {
        if (!update) return;
        if (![update respondsToSelector:@selector(orientation)] ||
            ![update respondsToSelector:@selector(duration)]) {
            return;
        }
        UIInterfaceOrientation orientation = (UIInterfaceOrientation)update.orientation;
        if (!HFIsConcreteOrientation(orientation)) return;
        NSTimeInterval duration = MAX(0.0, update.duration);
        dispatch_async(dispatch_get_main_queue(), ^{
            g_hfLastSystemOriUpdateTs = CACurrentMediaTime();
            g_hfEarlyOrientationGen++;
            HFApplyOrientationToWindows(orientation, duration, NO);
        });
    }];
}

static void HFPrefsChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    HFReloadPreferences();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!g_cameraBackgroundEnabled) {
            POSetCameraForegroundGrantBundleIdentifier(nil);
        }
        [[HyperSidebarManager sharedManager] reloadFromPreferences];
        [[NSNotificationCenter defaultCenter] postNotificationName:kHFPrefsReloadedNotification object:nil];
    });
}

static void HFOpenTestWindowCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    HFReloadPreferences();
    dispatch_async(dispatch_get_main_queue(), ^{
        [[HyperWindowManager sharedManager] showBlankTestWindow];
    });
}

// ============================================================================
// 分组一：SpringBoard 侧 Hooks（手势触发 + 锁屏联动 + 多窗保活）
// ============================================================================
%group SpringBoardHooks

// 1. 底部上滑手势：推至屏幕左上角 / 右上角到位震动，松手后在当前手指位置呼出小窗（支持多窗）
%hook SBHomeGesturePanGestureRecognizer

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    %orig;
    if (!g_gestureEnabled) return;
    // 只有屏幕已有活跃主手指且这是多指新增触点时才忽略；单指新触摸永远重置并重新绑定，保证 100% 触发率
    if (event.allTouches.count > 1 &&
        g_gesturePrimaryTouch != nil &&
        g_gesturePrimaryTouch.phase != UITouchPhaseEnded &&
        g_gesturePrimaryTouch.phase != UITouchPhaseCancelled) {
        return;
    }

    g_gestureArmed = NO;
    g_gestureCapturedApp = nil;
    g_gesturePrimaryTouch = [touches anyObject];

    UIApplication *sharedApp = [UIApplication sharedApplication];
    if ([sharedApp respondsToSelector:@selector(_accessibilityFrontMostApplication)]) {
        g_gestureCapturedApp = [sharedApp _accessibilityFrontMostApplication];
    }
    if (!g_cornerHaptic) {
        g_cornerHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    }
    [g_cornerHaptic prepare];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    %orig;
    if (!g_gestureEnabled) return;
    if (self.state != UIGestureRecognizerStateChanged) return;

    UITouch *touch = g_gesturePrimaryTouch;
    if (!touch || ![touches containsObject:touch]) return;

    if (!g_gestureCapturedApp) {
        UIApplication *sharedApp = [UIApplication sharedApplication];
        if ([sharedApp respondsToSelector:@selector(_accessibilityFrontMostApplication)]) {
            g_gestureCapturedApp = [sharedApp _accessibilityFrontMostApplication];
        }
    }
    if (!g_gestureCapturedApp) return;

    CGSize screenSz = CGSizeZero;
    CGPoint loc = HFOrientedPointFromTouch(touch, &screenSz);
    CGFloat screenW = screenSz.width;
    CGFloat screenH = screenSz.height;

    BOOL inCornerX = (loc.x < screenW * 0.35 || loc.x > screenW * 0.65);
    BOOL inTopY = (loc.y < screenH * 0.28);

    if (!g_gestureArmed) {
        if (inCornerX && inTopY) {
            g_gestureArmed = YES;
            g_gestureIsLeft = (loc.x < screenW * 0.35);
            g_gestureReleasePoint = loc;

            NSString *bid = [g_gestureCapturedApp respondsToSelector:@selector(bundleIdentifier)]
                ? [g_gestureCapturedApp bundleIdentifier] : nil;

            // 提前下发相机后台授权，避免松手退后台瞬间 mediaserverd 立即掐断相机
            if (g_cameraBackgroundEnabled && bid.length > 0) {
                POSetCameraForegroundGrantBundleIdentifier(bid);
            }

            // 相机使用时全局禁用震动暂无法解决（iOS mediaserverd 在摄像头采集期间会静音普通 UIFeedbackGenerator）
            if (!g_cornerHaptic) {
                g_cornerHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
            }
            [g_cornerHaptic impactOccurredWithIntensity:1.0];
            HFLog(@"Corner zone armed (isLeft=%d, loc=(%.1f, %.1f), app=%@)", g_gestureIsLeft, loc.x, loc.y, bid);
        }
    } else {
        BOOL outOfZone = (loc.y > screenH * 0.35 || (loc.x > screenW * 0.40 && loc.x < screenW * 0.60));
        if (outOfZone) {
            g_gestureArmed = NO;
            HFLog(@"Corner zone disarmed (loc=(%.1f, %.1f))", loc.x, loc.y);
        } else {
            g_gestureReleasePoint = loc;
            g_gestureIsLeft = (loc.x < screenW * 0.5);
        }
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *primary = g_gesturePrimaryTouch;
    // 若本次松手不是主手势手指（例如另一根手指点击屏幕），忽略，等待主手指松开
    if (primary && ![touches containsObject:primary]) {
        %orig;
        return;
    }

    BOOL shouldTrigger = (g_gestureEnabled && g_gestureArmed);
    if (shouldTrigger && primary) {
        g_gestureReleasePoint = HFOrientedPointFromTouch(primary, NULL);
    }

    id capturedApp = g_gestureCapturedApp;
    CGPoint releasePt = g_gestureReleasePoint;
    BOOL isLeft = g_gestureIsLeft;

    g_gestureArmed = NO;
    g_gestureCapturedApp = nil;
    g_gesturePrimaryTouch = nil;

    if (shouldTrigger && g_cameraBackgroundEnabled && capturedApp && [capturedApp respondsToSelector:@selector(bundleIdentifier)]) {
        NSString *bid = [capturedApp bundleIdentifier];
        if (bid.length > 0) {
            POSetCameraForegroundGrantBundleIdentifier(bid);
        }
    }

    %orig;

    if (shouldTrigger) {
        if (!capturedApp) {
            UIApplication *sharedApp = [UIApplication sharedApplication];
            if ([sharedApp respondsToSelector:@selector(_accessibilityFrontMostApplication)]) {
                capturedApp = [sharedApp _accessibilityFrontMostApplication];
            }
        }
        if (capturedApp) {
            g_hfLastCornerGestureReleaseTs = CACurrentMediaTime();
            HFLog(@"Corner gesture released -> showWindowForApp at (%.1f, %.1f) isLeft=%d", releasePt.x, releasePt.y, isLeft);
            [[HyperWindowManager sharedManager] showWindowForApp:capturedApp atPoint:releasePt isLeft:isLeft];
        }
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!g_gesturePrimaryTouch || [touches containsObject:g_gesturePrimaryTouch]) {
        g_gestureArmed = NO;
        g_gestureCapturedApp = nil;
        g_gesturePrimaryTouch = nil;
    }
    %orig;
}

%end

// 1.5 检测托管 App 是否被手动以全屏打开，若是则立刻解绑并关闭该 App 对应的小窗
%hook SpringBoard

- (void)frontDisplayDidChange:(id)newDisplay {
    %orig;
    if (!g_hostedBundleIDs.count && !HFHasPendingFullscreenExpandHandoff()) return;

    NSString *frontBundleID = nil;
    if (newDisplay && [newDisplay respondsToSelector:@selector(bundleIdentifier)]) {
        frontBundleID = [newDisplay bundleIdentifier];
    }
    if (!frontBundleID) {
        UIApplication *sharedApp = [UIApplication sharedApplication];
        if ([sharedApp respondsToSelector:@selector(_accessibilityFrontMostApplication)]) {
            id frontApp = [sharedApp _accessibilityFrontMostApplication];
            if (frontApp && [frontApp respondsToSelector:@selector(bundleIdentifier)]) {
                frontBundleID = [frontApp bundleIdentifier];
            }
        }
    }

    if (frontBundleID.length > 0 && ([g_hostedBundleIDs containsObject:frontBundleID] || HFHasPendingFullscreenExpandHandoff())) {
        NSString *bidCopy = [frontBundleID copy];
        void (^closeBlock)(void) = ^{
            [[HyperWindowManager sharedManager] handleFrontDisplayDidChangeToBundleID:bidCopy];
        };
        if ([NSThread isMainThread]) {
            closeBlock();
        } else {
            dispatch_async(dispatch_get_main_queue(), closeBlock);
        }
    }
}

%end

// 1.6 息屏/真正锁屏自动隐藏全部浮窗（亮屏已解锁下拉通知中心时保持正常显示）；
//     等 CoverSheet 锁屏界面彻底消失后再优雅恢复
static BOOL g_hfScreenBlanked = NO;

static void HFHideAllForScreenOffOrLock(void) {
    void (^hideBlock)(void) = ^{
        [[HyperWindowManager sharedManager] hideAllForLockScreen];
        [[HyperSidebarManager sharedManager] hideForLockScreen];
    };
    if ([NSThread isMainThread]) {
        hideBlock();
    } else {
        dispatch_async(dispatch_get_main_queue(), hideBlock);
    }
}

static void HFHideAllForNotificationCenter(BOOL animated) {
    void (^hideBlock)(void) = ^{
        [[HyperWindowManager sharedManager] hideAllForNotificationCenterAnimated:animated];
    };
    if ([NSThread isMainThread]) {
        hideBlock();
    } else {
        dispatch_async(dispatch_get_main_queue(), hideBlock);
    }
}

static void HFHideAllForControlCenter(BOOL animated) {
    void (^hideBlock)(void) = ^{
        [[HyperWindowManager sharedManager] hideAllForControlCenterAnimated:animated];
    };
    if ([NSThread isMainThread]) {
        hideBlock();
    } else {
        dispatch_async(dispatch_get_main_queue(), hideBlock);
    }
}

static void HFHideSidebarForNotificationCenter(BOOL animated) {
    void (^block)(void) = ^{
        [[HyperSidebarManager sharedManager] hideForNotificationCenterAnimated:animated];
    };
    if ([NSThread isMainThread]) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

static void HFHideSidebarForControlCenter(BOOL animated) {
    void (^block)(void) = ^{
        [[HyperSidebarManager sharedManager] hideForControlCenterAnimated:animated];
    };
    if ([NSThread isMainThread]) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

static void HFRestoreAllAfterControlCenter(BOOL animated) {
    void (^restoreBlock)(void) = ^{
        [[HyperWindowManager sharedManager] restoreAllAfterControlCenterAnimated:animated];
        [[HyperSidebarManager sharedManager] restoreAfterControlCenterAnimated:animated];
    };
    if ([NSThread isMainThread]) {
        restoreBlock();
    } else {
        dispatch_async(dispatch_get_main_queue(), restoreBlock);
    }
}

static BOOL HFIsScreenOffOrDimmed(void) {
    if (g_hfScreenBlanked) return YES;
    Class blCls = NSClassFromString(@"SBBacklightController");
    if (!blCls) return NO;
    id bl = nil;
    if ([blCls respondsToSelector:@selector(sharedInstanceIfExists)]) {
        bl = ((id (*)(id, SEL))objc_msgSend)(blCls, @selector(sharedInstanceIfExists));
    } else if ([blCls respondsToSelector:@selector(sharedInstance)]) {
        bl = ((id (*)(id, SEL))objc_msgSend)(blCls, @selector(sharedInstance));
    }
    if (bl && [bl respondsToSelector:@selector(screenIsOn)]) {
        BOOL on = ((BOOL (*)(id, SEL))objc_msgSend)(bl, @selector(screenIsOn));
        if (!on) return YES;
    }
    return NO;
}

static BOOL HFIsDevicePasscodeLocked(id lockMgr) {
    if (lockMgr && [lockMgr respondsToSelector:@selector(isPasscodeLocked)]) {
        if (((BOOL (*)(id, SEL))objc_msgSend)(lockMgr, @selector(isPasscodeLocked))) {
            return YES;
        }
    }
    Class aggCls = NSClassFromString(@"SBLockStateAggregator");
    if (aggCls && [aggCls respondsToSelector:@selector(sharedInstance)]) {
        id agg = ((id (*)(id, SEL))objc_msgSend)(aggCls, @selector(sharedInstance));
        if (agg && [agg respondsToSelector:@selector(lockState)]) {
            // SBLockState: bit0=UILocked, bit1=PasscodeLocked, bit2=Blocked
            unsigned long long state = ((unsigned long long (*)(id, SEL))objc_msgSend)(agg, @selector(lockState));
            if ((state & ((1ULL << 1) | (1ULL << 2))) != 0) {
                return YES;
            }
        }
    }
    return NO;
}

static void HFTryRestoreAfterUnlockIfCoverSheetDismissed(void) {
    void (^run)(void) = ^{
        if (HFIsScreenOffOrDimmed()) {
            return;
        }
        Class lockMgrCls = NSClassFromString(@"SBLockScreenManager");
        id lockMgr = (lockMgrCls && [lockMgrCls respondsToSelector:@selector(sharedInstance)]) ? [lockMgrCls sharedInstance] : nil;
        if (lockMgr && [lockMgr respondsToSelector:@selector(isUILocked)] && [lockMgr isUILocked]) {
            return;
        }
        Class csMgrCls = NSClassFromString(@"SBCoverSheetPresentationManager");
        id csMgr = (csMgrCls && [csMgrCls respondsToSelector:@selector(sharedInstance)]) ? [csMgrCls sharedInstance] : nil;
        if (csMgr && [csMgr respondsToSelector:@selector(isPresented)] && [csMgr isPresented]) {
            return;
        }
        [[HyperWindowManager sharedManager] restoreAllAfterUnlock];
        [[HyperSidebarManager sharedManager] restoreAfterUnlock];
        [[HyperWindowManager sharedManager] restoreAllAfterNotificationCenterAnimated:YES];
        [[HyperWindowManager sharedManager] refreshVisibleScenesAfterCoverSheetDismiss];
    };
    if ([NSThread isMainThread]) {
        run();
    } else {
        dispatch_async(dispatch_get_main_queue(), run);
    }
}

%hook SBBacklightController

- (void)_startFadeOutAnimationIfNecessary {
    %orig;
    HFHideAllForScreenOffOrLock();
}

- (void)setBacklightFactor:(float)factor source:(long long)source animated:(BOOL)animated completion:(id)completion {
    %orig;
    if (factor <= 0.001f) {
        HFHideAllForScreenOffOrLock();
    }
}

%end

%hook SBLockScreenManager

- (void)_setUILocked:(BOOL)locked {
    %orig;
    if (locked) {
        // 下拉通知中心时屏幕亮着且处于已解锁态，也会回调 _setUILocked:YES；
        // 仅在真正息屏或密码锁屏时才隐藏小窗，亮屏下拉通知中心保持正常显示
        if (HFIsScreenOffOrDimmed() || HFIsDevicePasscodeLocked(self)) {
            HFHideAllForScreenOffOrLock();
        } else {
            HFHideSidebarForNotificationCenter(YES);
            if (!g_keepWindowInNC) {
                HFHideAllForNotificationCenter(YES);
            }
        }
    } else {
        HFTryRestoreAfterUnlockIfCoverSheetDismissed();
    }
}

%end

%hook SBCoverSheetPresentationManager

- (void)_notifyDelegateWillPresent {
    %orig;
    HFHideSidebarForNotificationCenter(YES);
    if (!g_keepWindowInNC) {
        HFHideAllForNotificationCenter(YES);
    }
}

- (void)_notifyDelegateDidDismiss {
    %orig;
    HFTryRestoreAfterUnlockIfCoverSheetDismissed();
}

- (void)setCoverSheetPresented:(BOOL)presented animated:(BOOL)animated options:(unsigned long long)options withCompletion:(void (^)(void))completion {
    if (presented) {
        HFHideSidebarForNotificationCenter(animated);
        if (!g_keepWindowInNC) {
            HFHideAllForNotificationCenter(animated);
        }
        %orig;
    } else {
        void (^wrapped)(void) = ^{
            if (completion) completion();
            HFTryRestoreAfterUnlockIfCoverSheetDismissed();
        };
        %orig(presented, animated, options, wrapped);
    }
}

%end

%hook SBControlCenterController

- (void)_willPresent {
    %orig;
    HFHideSidebarForControlCenter(YES);
    if (!g_keepWindowInCC) {
        HFHideAllForControlCenter(YES);
    }
}

- (void)presentAnimated:(BOOL)animated completion:(id)completion {
    HFHideSidebarForControlCenter(animated);
    if (!g_keepWindowInCC) {
        HFHideAllForControlCenter(animated);
    }
    %orig;
}

- (void)_didDismiss {
    %orig;
    HFRestoreAllAfterControlCenter(YES);
}

- (void)dismissAnimated:(BOOL)animated completion:(void (^)(void))completion {
    void (^wrapped)(void) = ^{
        if (completion) completion();
        HFRestoreAllAfterControlCenter(animated);
    };
    %orig(animated, wrapped);
}

%end

// 2. 多窗场景与进程保活（精确匹配所有托管 App）
%hook SBApplication

- (BOOL)isForeground {
    if (HFIsBundleIDHosted([self bundleIdentifier])) return YES;
    return %orig;
}

- (BOOL)_isForeground {
    if (HFIsBundleIDHosted([self bundleIdentifier])) return YES;
    return %orig;
}

%end

%hook SBApplicationSceneHandle

- (BOOL)isEffectivelyForeground {
    id app = [self application];
    if (app && HFIsBundleIDHosted([app bundleIdentifier])) return YES;
    return %orig;
}

- (BOOL)isVisible {
    id app = [self application];
    if (app && HFIsBundleIDHosted([app bundleIdentifier])) return YES;
    return %orig;
}

- (BOOL)isForeground {
    id app = [self application];
    if (app && HFIsBundleIDHosted([app bundleIdentifier])) return YES;
    return %orig;
}

%end

%hook FBProcess

- (BOOL)isForeground {
    if (HFIsBundleIDHosted([self bundleIdentifier])) return YES;
    return %orig;
}

- (BOOL)isRunning {
    if (HFIsBundleIDHosted([self bundleIdentifier])) return YES;
    return %orig;
}

%end

%hook FBProcessState

- (int)taskState {
    if (g_forceForegroundEnabled && g_hostedPids.count > 0 && [self respondsToSelector:@selector(pid)]) {
        if (HFIsPidHosted([self pid])) {
            return 2;
        }
    }
    return %orig;
}

%end

%hook FBScene

- (BOOL)isActive {
    if (HFIsSceneIdentifierHosted([self identifier])) return YES;
    return %orig;
}

- (BOOL)isForeground {
    if (HFIsSceneIdentifierHosted([self identifier])) return YES;
    return %orig;
}

- (BOOL)isBackgrounded {
    if (HFIsSceneIdentifierHosted([self identifier])) return NO;
    return %orig;
}

- (BOOL)isSuspended {
    if (HFIsSceneIdentifierHosted([self identifier])) return NO;
    return %orig;
}

- (void)updateSettings:(id)settings withTransitionContext:(id)context {
    NSString *ident = [self identifier];
    if (HFIsSceneIdentifierHosted(ident)) {
        settings = HFPrepareHostedSceneSettingsForUpdate(settings, ident);
    }
    %orig(settings, context);
}

- (void)updateSettings:(id)settings withTransitionContext:(id)context completion:(id)completion {
    NSString *ident = [self identifier];
    if (HFIsSceneIdentifierHosted(ident)) {
        settings = HFPrepareHostedSceneSettingsForUpdate(settings, ident);
    }
    %orig(settings, context, completion);
}

- (void)updateSettingsWithBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block {
    NSString *ident = [self identifier];
    if (HFIsSceneIdentifierHosted(ident) && block) {
        %orig(^(UIMutableApplicationSceneSettings *settings) {
            block(settings);
            HFApplyHostedMutableSceneSettings(settings, ident);
        });
        return;
    }
    %orig(block);
}

// 监听托管 App 主动发起的横竖屏旋转请求（例如小窗内点视频播放器的全屏/横屏按钮）
// 同时监听前台全屏 App（如抖音）提前通过 clientSettings.interfaceOrientation 发起的方向切换，
// 避免其延迟更新 supportedInterfaceOrientations 导致小窗晚半拍旋转并触发二次动画。
// 注意：必须在主线程异步延迟一个 runloop 再调用 updateSettingsWithBlock:，绝不可在 clientSettings 事务锁内同步重入！
- (void)client:(id)client didUpdateClientSettings:(id)clientSettings withDiff:(id)diff transitionContext:(id)context {
    %orig(client, clientSettings, diff, context);
    NSString *ident = [self identifier];
    BOOL hosted = HFIsSceneIdentifierHosted(ident);
    if (!hosted) {
        if (!clientSettings || !ident.length) return;
        UIInterfaceOrientation cOri = UIInterfaceOrientationUnknown;
        UIInterfaceOrientation sOri = UIInterfaceOrientationUnknown;
        @try {
            if ([clientSettings respondsToSelector:@selector(interfaceOrientation)]) {
                cOri = [clientSettings interfaceOrientation];
            }
            id curSettings = [self respondsToSelector:@selector(settings)] ? [self settings] : nil;
            if (curSettings && [curSettings respondsToSelector:@selector(interfaceOrientation)]) {
                sOri = [curSettings interfaceOrientation];
            }
        } @catch (__unused NSException *e) {
            return;
        }
        if (!HFIsConcreteOrientation(cOri) || !HFIsConcreteOrientation(sOri)) return;
        if (cOri == sOri) return;

        NSString *identCopy = [ident copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![[HyperWindowManager sharedManager] hasVisibleWindows]) return;
            if (cOri == g_hfActiveOrientation) return;
            // 系统刚完成横竖屏切换后的 0.8s 内，前台 App 的 clientSettings.interfaceOrientation 可能短暂滞留在旧方向，
            // 必须忽略，避免误将小窗掰回旧方向后又等待 1.0s 兜底纠偏。
            if (CACurrentMediaTime() - g_hfLastSystemOriUpdateTs < 0.8) return;

            UIApplication *sbApp = [UIApplication sharedApplication];
            id frontApp = [sbApp respondsToSelector:@selector(_accessibilityFrontMostApplication)]
                ? [sbApp _accessibilityFrontMostApplication] : nil;
            NSString *frontBid = (frontApp && [frontApp respondsToSelector:@selector(bundleIdentifier)])
                ? [frontApp bundleIdentifier] : nil;
            if (!frontBid.length || [frontBid isEqualToString:@"com.apple.springboard"]) return;
            if (![identCopy containsString:frontBid]) return;

            HFLog(@"[EarlyRotate] frontApp=%@ cOri=%ld sOri=%ld -> sync floating windows early",
                  frontBid, (long)cOri, (long)sOri);
            NSUInteger gen = ++g_hfEarlyOrientationGen;
            HFApplyOrientationToWindows(cOri, 0.30, NO);

            // 兜底校验：若 1.0s 后系统实际方向并未跟进（如 App 取消了旋转），纠正回系统真实方向
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (gen != g_hfEarlyOrientationGen || !g_hfOrientationObserver) return;
                if (![g_hfOrientationObserver respondsToSelector:@selector(activeInterfaceOrientation)]) return;
                UIInterfaceOrientation actual = (UIInterfaceOrientation)[g_hfOrientationObserver activeInterfaceOrientation];
                if (HFIsConcreteOrientation(actual) && actual != g_hfActiveOrientation) {
                    HFLog(@"[EarlyRotate] revert to actual activeInterfaceOrientation=%ld", (long)actual);
                    HFApplyOrientationToWindows(actual, 0.25, NO);
                }
            });
        });
        return;
    }
    if (!clientSettings) return;

    UIInterfaceOrientation curSettingsOri = UIInterfaceOrientationPortrait;
    UIInterfaceOrientation clientOri = UIInterfaceOrientationUnknown;
    UIInterfaceOrientationMask supportedMask = 0;

    @try {
        id curSettings = [self respondsToSelector:@selector(settings)] ? [self settings] : nil;
        if (curSettings && [curSettings respondsToSelector:@selector(interfaceOrientation)]) {
            curSettingsOri = [curSettings interfaceOrientation];
        }
        if ([clientSettings respondsToSelector:@selector(interfaceOrientation)]) {
            clientOri = [clientSettings interfaceOrientation];
        }
        if ([clientSettings respondsToSelector:@selector(supportedInterfaceOrientations)]) {
            supportedMask = [clientSettings supportedInterfaceOrientations];
        }
    } @catch (__unused NSException *e) {
        return;
    }

    UIInterfaceOrientation targetOri = UIInterfaceOrientationUnknown;
    if (supportedMask != 0 && curSettingsOri >= 1 && curSettingsOri <= 4) {
        UIInterfaceOrientationMask curBit = (1UL << curSettingsOri);
        if ((supportedMask & curBit) == 0) {
            if (supportedMask & UIInterfaceOrientationMaskLandscapeRight) {
                targetOri = UIInterfaceOrientationLandscapeRight;
            } else if (supportedMask & UIInterfaceOrientationMaskLandscapeLeft) {
                targetOri = UIInterfaceOrientationLandscapeLeft;
            } else if (supportedMask & UIInterfaceOrientationMaskPortrait) {
                targetOri = UIInterfaceOrientationPortrait;
            }
        }
    }
    if (targetOri == UIInterfaceOrientationUnknown &&
        clientOri >= UIInterfaceOrientationPortrait && clientOri <= UIInterfaceOrientationLandscapeLeft &&
        clientOri != curSettingsOri) {
        targetOri = clientOri;
    }

    if (targetOri == UIInterfaceOrientationUnknown || targetOri == curSettingsOri) return;

    static CFTimeInterval s_lastSceneRotateTs = 0.0;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - s_lastSceneRotateTs < 0.35) return;
    s_lastSceneRotateTs = now;

    __weak FBScene *weakScene = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        FBScene *strongScene = weakScene;
        if (!strongScene || !HFIsSceneIdentifierHosted([strongScene identifier])) return;
        if ([strongScene respondsToSelector:@selector(isValid)] && ![strongScene isValid]) return;

        HFLog(@"[SceneRotate] async applying orientation %ld -> %ld for %@",
              (long)curSettingsOri, (long)targetOri, [strongScene identifier]);
        @try {
            [strongScene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                if ([settings respondsToSelector:@selector(setInterfaceOrientation:)]) {
                    settings.interfaceOrientation = targetOri;
                }
            }];
            [[HyperWindowManager sharedManager] handleHostedScene:strongScene didChangeOrientation:targetOri];
        } @catch (NSException *e) {
            HFLog(@"[SceneRotate] exception: %@", e);
        }
    });
}

- (void)_invalidateWithTransitionContext:(id)context {
    NSString *ident = [self identifier];
    BOOL shouldCheck = (ident.length > 0 && g_hostedBundleIDs.count > 0);
    if (shouldCheck) {
        shouldCheck = NO;
        for (NSString *bid in [g_hostedBundleIDs copy]) {
            if ([ident containsString:bid]) {
                shouldCheck = YES;
                break;
            }
        }
    }
    if (shouldCheck) {
        __weak FBScene *weakScene = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            FBScene *strongScene = weakScene;
            if (strongScene) {
                [[HyperWindowManager sharedManager] handleHostedSceneDidInvalidate:strongScene];
            }
        });
    }
    %orig(context);
}

%end

%end // SpringBoardHooks

// ============================================================================
// 分组二：桌面图标长按菜单（Float -> Mini / Max）
// ============================================================================
static const void *kHFContextMenuPatchedKey = &kHFContextMenuPatchedKey;

%group HyperIconHooks

%hook SBIconView

- (id)contextMenuInteraction:(id)interaction configurationForMenuAtLocation:(CGPoint)location {
    id original = %orig(interaction, location);
    if (!original || !g_iconMenuEnabled) return original;
    if (objc_getAssociatedObject(original, kHFContextMenuPatchedKey)) return original;

    NSString *bundleID = nil;
    @try {
        if ([self respondsToSelector:@selector(applicationBundleIdentifier)]) {
            bundleID = [self applicationBundleIdentifier];
        }
        if (!bundleID.length && [self respondsToSelector:@selector(applicationBundleIdentifierForShortcuts)]) {
            bundleID = [self applicationBundleIdentifierForShortcuts];
        }
    } @catch (__unused NSException *exception) {}
    if (!bundleID.length || [bundleID isEqualToString:@"com.apple.springboard"]) return original;

    UIMenu *(^originalActionProvider)(NSArray<UIMenuElement *> *) = nil;
    @try {
        originalActionProvider = [original valueForKey:@"actionProvider"];
    } @catch (__unused NSException *exception) {
        return original;
    }

    NSString *capturedBundleID = [bundleID copy];
    UIMenu *(^wrappedProvider)(NSArray<UIMenuElement *> *) = ^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        UIMenu *baseMenu = nil;
        if (originalActionProvider) {
            baseMenu = originalActionProvider(suggestedActions);
        }
        if (!baseMenu) {
            baseMenu = [UIMenu menuWithTitle:@"" children:suggestedActions ?: @[]];
        }

        for (UIMenuElement *element in baseMenu.children) {
            id elementIdentifier = nil;
            @try { elementIdentifier = [element valueForKey:@"identifier"]; } @catch (__unused NSException *exception) {}
            if ([elementIdentifier isEqualToString:@"com.hyperfloat.float"]) {
                return baseMenu;
            }
        }

        UIAction *maxAction = [UIAction actionWithTitle:@"大窗"
                                                  image:[UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right"]
                                             identifier:@"com.hyperfloat.float.max"
                                                handler:^(__kindof UIAction *action) {
            (void)action;
            HFFloatShortcutForBundleIdentifier(capturedBundleID, YES);
        }];
        UIAction *miniAction = [UIAction actionWithTitle:@"小窗"
                                                   image:[UIImage systemImageNamed:@"pip.enter"]
                                              identifier:@"com.hyperfloat.float.mini"
                                                 handler:^(__kindof UIAction *action) {
            (void)action;
            HFFloatShortcutForBundleIdentifier(capturedBundleID, NO);
        }];
        UIMenu *floatMenu = [UIMenu menuWithTitle:@"Float"
                                            image:[UIImage systemImageNamed:@"macwindow"]
                                       identifier:@"com.hyperfloat.float"
                                          options:0
                                         children:@[maxAction, miniAction]];
        NSMutableArray *children = [baseMenu.children mutableCopy] ?: [NSMutableArray array];
        [children addObject:floatMenu];
        return [UIMenu menuWithTitle:baseMenu.title
                               image:baseMenu.image
                          identifier:baseMenu.identifier
                             options:baseMenu.options
                            children:children];
    };

    // 原地替换 actionProvider，不新建 UIContextMenuConfiguration，避免导致 SwitchAccounts 等插件重复注入两次
    @try {
        [original setValue:[wrappedProvider copy] forKey:@"actionProvider"];
        objc_setAssociatedObject(original, kHFContextMenuPatchedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } @catch (__unused NSException *exception) {}
    return original;
}

%end

%end // HyperIconHooks

// ============================================================================
// 分组三：多任务卡片长按唤起（iOS 15 & iOS 16–17）
// ============================================================================
%group HyperSwitcher15Hooks
%hook SBReusableSnapshotItemContainer
- (void)didMoveToWindow {
    %orig;
    HFDidMoveSwitcherCardToWindow(self);
}
- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if (HFIsSwitcherMenuActive()) return;
    %orig(touches, event);
}
%end
%end

%group HyperSwitcher16PlusHooks
%hook SBFluidSwitcherItemContainer
- (void)didMoveToWindow {
    %orig;
    HFDidMoveSwitcherCardToWindow(self);
}
- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if (HFIsSwitcherMenuActive()) return;
    %orig(touches, event);
}
%end
%end

// ============================================================================
// 分组三·五：通知打开小窗（横幅通知 + 已解锁通知中心，锁屏不触发）
// ============================================================================
%group HyperNotificationHooks

%hook NCNotificationShortLookViewController

- (void)viewDidLoad {
    %orig;
    HFNotificationAttachGestureIfNeeded((UIViewController *)self);
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    HFNotificationAttachGestureIfNeeded((UIViewController *)self);
}

- (void)_handleTapOnView:(id)sender {
    if (HFNotificationHandleTapIfIntercepted((UIViewController *)self)) {
        return;
    }
    %orig;
}

- (BOOL)clickPresentationInteractionShouldBegin:(id)interaction {
    if (HFNotificationShouldSuppressNativeLongLook(self)) {
        return NO;
    }
    return %orig;
}

%end

%hook PLClickPresentationInteractionManager

- (BOOL)clickPresentationInteractionShouldBegin:(id)interaction {
    if (HFNotificationShouldSuppressNativeLongLook(self)) {
        return NO;
    }
    return %orig;
}

%end

%hook SBMainWorkspace

- (BOOL)executeTransitionRequest:(id)request {
    if (HFNotificationShouldInterceptWorkspaceTransition(self, request)) {
        return NO;
    }
    HFApplySuppressLaunchAnimationIfNeeded(request);
    return %orig;
}

- (BOOL)executeTransitionRequest:(id)request withValidator:(id)validator {
    if (HFNotificationShouldInterceptWorkspaceTransition(self, request)) {
        return NO;
    }
    HFApplySuppressLaunchAnimationIfNeeded(request);
    return %orig;
}

- (id)transactionForTransitionRequest:(id)request {
    HFApplySuppressLaunchAnimationIfNeeded(request);
    return %orig;
}

%end

%end

// ============================================================================
// 分组四：App 侧 Hooks（自定义 Scene 兜底支持）
// ============================================================================
%group AppHooks

%hook NSBundle

- (id)objectForInfoDictionaryKey:(NSString *)key {
    if ([key isEqualToString:@"UIRequiresFullScreen"]) return @NO;
    if ([key isEqualToString:@"UIApplicationSupportsMultipleScenes"]) return @YES;
    return %orig;
}

- (NSDictionary *)infoDictionary {
    NSDictionary *orig = %orig;
    NSMutableDictionary *dict = orig ? [orig mutableCopy] : [NSMutableDictionary dictionary];
    dict[@"UIRequiresFullScreen"] = @NO;
    dict[@"UIApplicationSupportsMultipleScenes"] = @YES;
    return dict;
}

%end

%hook UIApplication

- (BOOL)supportsMultipleScenes {
    return YES;
}

%end

%hook UIWindowScene

%new
+ (UIWindowScene *)_hypercc_hyperSceneIfExists {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] && [scene respondsToSelector:@selector(_FBSScene)]) {
            id fbs = [scene performSelector:@selector(_FBSScene)];
            if (fbs && [fbs respondsToSelector:@selector(identifier)]) {
                NSString *ident = [fbs performSelector:@selector(identifier)];
                if (ident && [ident containsString:@"hypercc"]) {
                    return (UIWindowScene *)scene;
                }
            }
        }
    }
    return nil;
}

- (void)_readySceneForConnection {
    %orig;
    [self _hypercc_hijackWindowIfNeeded];
}

- (void)_prepareForResume {
    %orig;
    [self _hypercc_hijackWindowIfNeeded];
}

- (void)_didMoveFromScene:(id)scene {
    %orig;
    [self _hypercc_hijackWindowIfNeeded];
}

%new
- (void)_hypercc_hijackWindowIfNeeded {
    id fbs = [self respondsToSelector:@selector(_FBSScene)] ? [self performSelector:@selector(_FBSScene)] : nil;
    NSString *ident = (fbs && [fbs respondsToSelector:@selector(identifier)]) ? [fbs performSelector:@selector(identifier)] : nil;
    if (!ident || ![ident containsString:@"hypercc"]) return;

    if ([self respondsToSelector:@selector(_setBackgrounded:)]) [self _setBackgrounded:NO];
    if ([self respondsToSelector:@selector(_setSuspended:)]) [self _setSuspended:NO];

    void (^attachBlock)(void) = ^{
        UIApplication *app = [UIApplication sharedApplication];
        NSMutableArray<UIWindow *> *allWindows = [NSMutableArray array];
        for (UIScene *s in app.connectedScenes) {
            if ([s isKindOfClass:[UIWindowScene class]]) {
                [allWindows addObjectsFromArray:((UIWindowScene *)s).windows];
            }
        }
        if (allWindows.count == 0) {
            UIWindow *delegateWin = nil;
            if ([app.delegate respondsToSelector:@selector(window)]) {
                delegateWin = [app.delegate window];
                if ([delegateWin isKindOfClass:[UIWindow class]] && !delegateWin.windowScene) {
                    delegateWin.windowScene = self;
                    [delegateWin makeKeyAndVisible];
                    [allWindows addObject:delegateWin];
                }
            }
            if (!delegateWin) {
                UIWindow *w = [[UIWindow alloc] initWithWindowScene:self];
                w.backgroundColor = [UIColor clearColor];
                w.rootViewController = [[UIViewController alloc] init];
                [w makeKeyAndVisible];
                [allWindows addObject:w];
            }
        }
        for (UIWindow *w in allWindows) {
            if (w.windowScene != self) {
                w.windowScene = self;
                [w setNeedsLayout];
                [w layoutIfNeeded];
                [w setNeedsDisplay];
            }
        }
    };

    dispatch_async(dispatch_get_main_queue(), attachBlock);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), attachBlock);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), attachBlock);
}

%end

%hook UIWindow

- (instancetype)initWithFrame:(CGRect)frame {
    UIWindow *w = %orig;
    if (w) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [w _hypercc_tryAttachToHyperScene];
        });
    }
    return w;
}

- (void)setWindowScene:(UIWindowScene *)windowScene {
    UIWindowScene *hyperScene = [UIWindowScene _hypercc_hyperSceneIfExists];
    if (hyperScene && hyperScene != windowScene) {
        %orig(hyperScene);
        [self setNeedsLayout];
        [self layoutIfNeeded];
    } else {
        %orig(windowScene);
    }
}

%new
- (void)_hypercc_tryAttachToHyperScene {
    if (self.windowScene) return;
    UIWindowScene *hyperScene = [UIWindowScene _hypercc_hyperSceneIfExists];
    if (hyperScene) {
        self.windowScene = hyperScene;
        [self setNeedsLayout];
        [self layoutIfNeeded];
    }
}

%end

%end // AppHooks

// ============================================================================
// 插件入口构造器
// ============================================================================
%ctor {
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    if (!bundleID || [bundleID isEqualToString:@""] || [bundleID hasPrefix:@"com.apple.WebKit"]) {
        return;
    }

    if ([bundleID hasPrefix:@"com.apple.springboard"]) {
        g_hostedBundleIDs = [NSMutableSet set];
        g_hostedPids = [NSMutableDictionary dictionary];
        g_wakeAssertions = [NSMutableDictionary dictionary];
        g_floatingShowTimestamps = [NSMutableDictionary dictionary];

        HFReloadPreferences();
        POSetCameraForegroundGrantBundleIdentifier(nil);

        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            NULL,
            HFPrefsChangedCallback,
            (__bridge CFStringRef)HF_PREFS_CHANGED_NOTIFICATION,
            NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately
        );
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            NULL,
            HFOpenTestWindowCallback,
            (__bridge CFStringRef)HF_OPEN_TEST_WIN_NOTIFICATION,
            NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately
        );

        int blankToken = 0;
        if (notify_register_dispatch("com.apple.springboard.hasBlankedScreen", &blankToken, dispatch_get_main_queue(), ^(int token) {
            uint64_t state = 0;
            notify_get_state(token, &state);
            g_hfScreenBlanked = (state != 0);
            if (g_hfScreenBlanked) {
                [[HyperWindowManager sharedManager] hideAllForLockScreen];
                [[HyperSidebarManager sharedManager] hideForLockScreen];
            }
        }) == NOTIFY_STATUS_OK) {
            uint64_t initState = 0;
            if (notify_get_state(blankToken, &initState) == NOTIFY_STATUS_OK) {
                g_hfScreenBlanked = (initState != 0);
            }
        }

        HFLog(@"Loaded in SpringBoard (iOS %@)", [UIDevice currentDevice].systemVersion);
        %init(SpringBoardHooks);
        %init(HyperIconHooks);
        %init(HyperNotificationHooks);

        NSOperatingSystemVersion ver = [NSProcessInfo processInfo].operatingSystemVersion;
        if (ver.majorVersion == 15) {
            %init(HyperSwitcher15Hooks);
        } else if (ver.majorVersion >= 16) {
            %init(HyperSwitcher16PlusHooks);
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            HFStartOrientationObserver();
            HFApplyOrientationToWindows(g_hfActiveOrientation, 0.0, YES);
            [[HyperSidebarManager sharedManager] startIfNeeded];
        });
    } else {
        %init(AppHooks);
    }
}
