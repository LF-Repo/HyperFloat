#import <UIKit/UIKit.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import "HyperFloatCommon.h"
#import "HyperWindowManager.h"
#import "HyperFloatingWindow.h"
#import "HyperFloatingViewController.h"
#import "HyperFloatNotificationFeatures.h"

extern void HFFloatShortcutForBundleIdentifier(NSString *bundleID, BOOL maxWindow);
extern void HFFloatShortcutForBundleIdentifierFromRect(NSString *bundleID, BOOL maxWindow, CGRect fromRect);

// ============================================================================
// 场景分类与常量
// ============================================================================

typedef NS_ENUM(NSInteger, HFNotifScene) {
    HFNotifSceneIgnored            = 0, // 锁屏 / 息屏 / 未知场景
    HFNotifSceneBanner             = 1, // 横幅通知
    HFNotifSceneNotificationCenter = 2, // 已解锁下拉的通知中心
};

typedef NS_ENUM(NSInteger, HFNotifTouchPhase) {
    HFNotifTouchPhaseIdle    = 0,
    HFNotifTouchPhaseWaiting = 1, // 按下等待长按定时
    HFNotifTouchPhaseGrabbed = 2, // 已进入抓取态（长按并下拉模式）
    HFNotifTouchPhaseArmed   = 3, // 已下拉超过阈值（松手打开模式）
    HFNotifTouchPhaseFired   = 4, // 已触发打开小窗
};

static const NSTimeInterval kHFNotifGrabDelay        = 0.25; // 长按并下拉：进入抓取态时长
static const NSTimeInterval kHFNotifLongPressDelay   = 0.35; // 仅长按：直接触发时长
static const CGFloat        kHFNotifMoveSlop         = 12.0; // 等待阶段允许手指微动容差
static const CGFloat        kHFNotifPullArmDistance  = 48.0; // 下拉武装/触发阈值
static const CGFloat        kHFNotifPullDisarmDist   = 34.0; // 上滑回退取消武装阈值（带迟滞）
static const CGFloat        kHFNotifSwipeDirectDist  = 36.0; // 横幅下滑直接打开阈值

static const void *kHFNotifGestureKey = &kHFNotifGestureKey;

// 当前正在进行通知手势抓取的视图（用于临时抑制系统原生 Long Look / 滚动）
static __weak UIView *g_hfActiveNotifGrabView = nil;
static CFTimeInterval g_hfLastNotifTriggerTime = 0;

// 通知动作直达路由状态（拦截 SBMainWorkspace 全屏跳转 -> 提取 BSAction 投递到小窗 FBScene）
static NSString *g_hfRouteTargetBundleID = nil;
static CFTimeInterval g_hfRouteDeadline = 0;
static BOOL g_hfRouteActionDelivered = NO;

// ============================================================================
// 工具函数：安全 KVC / 设备锁屏态 / 场景识别 / 折叠堆叠 / 前台 App 检测
// ============================================================================

static id HFNotifValueForKey(id obj, NSString *key) {
    if (!obj || !key.length) return nil;
    @try {
        return [obj valueForKey:key];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

static BOOL HFNotifBoolFromSelector(id obj, SEL sel, BOOL fallback) {
    if (!obj || ![obj respondsToSelector:sel]) return fallback;
    @try {
        return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
    } @catch (__unused NSException *e) {
        return fallback;
    }
}

static NSUInteger HFNotifUIntFromSelector(id obj, SEL sel, NSUInteger fallback) {
    if (!obj || ![obj respondsToSelector:sel]) return fallback;
    @try {
        return ((NSUInteger (*)(id, SEL))objc_msgSend)(obj, sel);
    } @catch (__unused NSException *e) {
        return fallback;
    }
}

static BOOL HFNotifIsScreenOff(void) {
    Class cls = NSClassFromString(@"SBBacklightController");
    if (!cls || ![cls respondsToSelector:@selector(sharedInstanceIfExists)]) return NO;
    id ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstanceIfExists));
    if (!ctrl) return NO;
    if ([ctrl respondsToSelector:@selector(screenIsOn)]) {
        return !HFNotifBoolFromSelector(ctrl, @selector(screenIsOn), YES);
    }
    if ([ctrl respondsToSelector:@selector(backlightFactor)]) {
        float factor = ((float (*)(id, SEL))objc_msgSend)(ctrl, @selector(backlightFactor));
        return factor <= 0.01f;
    }
    return NO;
}

static BOOL HFNotifIsDeviceAuthenticated(void) {
    // 1. 优先检查 SBFUserAuthenticationController
    Class authCls = NSClassFromString(@"SBFUserAuthenticationController");
    id auth = nil;
    if (authCls && [authCls respondsToSelector:@selector(sharedInstance)]) {
        auth = ((id (*)(id, SEL))objc_msgSend)(authCls, @selector(sharedInstance));
    }
    if (!auth) {
        Class sbCls = NSClassFromString(@"SpringBoard");
        id sb = (sbCls && [sbCls respondsToSelector:@selector(sharedApplication)])
            ? ((id (*)(id, SEL))objc_msgSend)(sbCls, @selector(sharedApplication)) : [UIApplication sharedApplication];
        auth = HFNotifValueForKey(sb, @"authenticationController");
    }
    if (auth && [auth respondsToSelector:NSSelectorFromString(@"isAuthenticated")]) {
        return HFNotifBoolFromSelector(auth, NSSelectorFromString(@"isAuthenticated"), YES);
    }

    // 2. 兜底检查 SBLockStateAggregator（bit 2 为 passcode locked）
    Class aggCls = NSClassFromString(@"SBLockStateAggregator");
    if (aggCls && [aggCls respondsToSelector:@selector(sharedInstance)]) {
        id agg = ((id (*)(id, SEL))objc_msgSend)(aggCls, @selector(sharedInstance));
        if (agg && [agg respondsToSelector:NSSelectorFromString(@"lockState")]) {
            NSUInteger state = HFNotifUIntFromSelector(agg, NSSelectorFromString(@"lockState"), 0);
            if (state & 2) return NO;
        }
    }
    return YES;
}

static BOOL HFNotifIsCoverSheetPresented(void) {
    Class csCls = NSClassFromString(@"SBCoverSheetPresentationManager");
    if (!csCls || ![csCls respondsToSelector:@selector(sharedInstance)]) return NO;
    id csMgr = ((id (*)(id, SEL))objc_msgSend)(csCls, @selector(sharedInstance));
    return HFNotifBoolFromSelector(csMgr, @selector(isPresented), NO);
}

// 区分「真正锁屏（含亮屏未上滑进桌面）」与「已解锁后下拉的通知中心」
static BOOL HFNotifIsTrueLockScreen(void) {
    if (HFNotifIsScreenOff()) return YES;
    if (!HFNotifIsDeviceAuthenticated()) return YES;

    Class csCls = NSClassFromString(@"SBCoverSheetPresentationManager");
    id csMgr = (csCls && [csCls respondsToSelector:@selector(sharedInstance)])
        ? ((id (*)(id, SEL))objc_msgSend)(csCls, @selector(sharedInstance)) : nil;

    // 关键判定：iOS 14-16 中，每次锁屏后 hasBeenDismissedSinceKeybagLock 会重置为 NO；
    // 即使 Face ID 解锁了小锁图标，只要用户还没上滑离开锁屏，该值仍为 NO；
    // 进入桌面后从顶部下拉通知中心时，该值为 YES。
    SEL dismissedSel = NSSelectorFromString(@"hasBeenDismissedSinceKeybagLock");
    if (csMgr && [csMgr respondsToSelector:dismissedSel]) {
        BOOL dismissedSinceLock = HFNotifBoolFromSelector(csMgr, dismissedSel, YES);
        if (!dismissedSinceLock) {
            return YES;
        }
    }

    // 辅助判定：若 lockState 包含密码锁定标志直接排除
    Class aggCls = NSClassFromString(@"SBLockStateAggregator");
    if (aggCls && [aggCls respondsToSelector:@selector(sharedInstance)]) {
        id agg = ((id (*)(id, SEL))objc_msgSend)(aggCls, @selector(sharedInstance));
        if (agg && [agg respondsToSelector:NSSelectorFromString(@"lockState")]) {
            NSUInteger state = HFNotifUIntFromSelector(agg, NSSelectorFromString(@"lockState"), 0);
            if (state & 2) return YES;
        }
    }

    return NO;
}

static BOOL HFNotifViewOrVCIsBanner(UIViewController *vc) {
    if (!vc) return NO;

    // 1. 检查控制器与父控制器链路类名
    UIViewController *cursor = vc;
    for (NSInteger i = 0; cursor && i < 6; i++, cursor = cursor.parentViewController) {
        NSString *clsName = NSStringFromClass([cursor class]);
        if ([clsName containsString:@"Banner"] || [clsName containsString:@"Presentable"]) {
            return YES;
        }
    }

    // 2. 检查 delegate 类名（横幅一般为 SBNotificationBannerDestination / NCNotificationPresentableViewController）
    id delegate = HFNotifValueForKey(vc, @"delegate");
    if (delegate) {
        NSString *delName = NSStringFromClass([delegate class]);
        if ([delName containsString:@"Banner"] || [delName containsString:@"Presentable"]) {
            return YES;
        }
    }

    // 3. 检查所在 window 类名
    UIWindow *win = vc.view.window;
    if (win) {
        NSString *winName = NSStringFromClass([win class]);
        if ([winName containsString:@"Banner"] || [winName containsString:@"Transient"]) {
            return YES;
        }
    }

    // 4. 若 CoverSheet 未展示，则是横幅通知
    if (!HFNotifIsCoverSheetPresented()) {
        return YES;
    }

    return NO;
}

static HFNotifScene HFNotifResolveScene(UIViewController *vc) {
    if (!vc) return HFNotifSceneIgnored;
    if (HFNotifIsScreenOff()) return HFNotifSceneIgnored;

    if (HFNotifViewOrVCIsBanner(vc)) {
        // 锁屏下不拦截横幅
        if (!HFNotifIsDeviceAuthenticated()) return HFNotifSceneIgnored;
        return HFNotifSceneBanner;
    }

    // 非横幅：只有在已解锁且离开过锁屏（即通知中心）时生效
    if (HFNotifIsTrueLockScreen()) {
        return HFNotifSceneIgnored;
    }
    if (HFNotifIsCoverSheetPresented()) {
        return HFNotifSceneNotificationCenter;
    }
    return HFNotifSceneBanner;
}

static BOOL HFNotifTapEnabledForScene(HFNotifScene scene) {
    if (scene == HFNotifSceneBanner) return g_notifBannerTapEnabled;
    if (scene == HFNotifSceneNotificationCenter) return g_notifNCTapEnabled;
    return NO;
}

static HFNotifHoldMode HFNotifHoldModeForScene(HFNotifScene scene) {
    if (scene == HFNotifSceneBanner) return (HFNotifHoldMode)g_notifBannerHoldMode;
    if (scene == HFNotifSceneNotificationCenter) return (HFNotifHoldMode)g_notifNCHoldMode;
    return HFNotifHoldModeOff;
}

// 检查通知中心中的该卡片是否属于「折叠的通知堆叠组（Stack）」
static BOOL HFNotifIsInCollapsedStack(UIViewController *vc) {
    if (!vc || !vc.view) return NO;
    UIView *v = vc.view.superview;
    for (NSInteger depth = 0; v && depth < 10; depth++, v = v.superview) {
        NSString *clsName = NSStringFromClass([v class]);
        if ([clsName isEqualToString:@"NCNotificationListView"]) {
            BOOL isGrouped = HFNotifBoolFromSelector(v, NSSelectorFromString(@"isGrouped"), NO);
            if (isGrouped) {
                NSUInteger count = HFNotifUIntFromSelector(v, NSSelectorFromString(@"count"), 0);
                if (count == 0) {
                    id visibleViews = HFNotifValueForKey(v, @"visibleViews");
                    if ([visibleViews respondsToSelector:@selector(count)]) {
                        count = [(NSArray *)visibleViews count];
                    }
                }
                if (count > 1) {
                    return YES;
                }
            }
        }
    }
    return NO;
}

static id HFNotifRequestFromVC(UIViewController *vc) {
    if (!vc) return nil;
    if ([vc respondsToSelector:NSSelectorFromString(@"notificationRequest")]) {
        return ((id (*)(id, SEL))objc_msgSend)(vc, NSSelectorFromString(@"notificationRequest"));
    }
    return HFNotifValueForKey(vc, @"notificationRequest");
}

static NSString *HFNotifBundleIDFromRequest(id request) {
    if (!request) return nil;
    NSString *bid = nil;
    if ([request respondsToSelector:NSSelectorFromString(@"sectionIdentifier")]) {
        bid = ((NSString *(*)(id, SEL))objc_msgSend)(request, NSSelectorFromString(@"sectionIdentifier"));
    }
    if (![bid isKindOfClass:[NSString class]] || !bid.length) {
        id v = HFNotifValueForKey(request, @"sectionIdentifier");
        if ([v isKindOfClass:[NSString class]]) bid = v;
    }
    if (!bid.length || [bid rangeOfString:@"."].location == NSNotFound) return nil;
    return bid;
}

static SBApplication *HFNotifApplicationForBundleID(NSString *bundleID) {
    if (!bundleID.length) return nil;
    Class cls = NSClassFromString(@"SBApplicationController");
    if (!cls || ![cls respondsToSelector:@selector(sharedInstance)]) return nil;
    id ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
    if (!ctrl || ![ctrl respondsToSelector:@selector(applicationWithBundleIdentifier:)]) return nil;
    return ((SBApplication *(*)(id, SEL, id))objc_msgSend)(ctrl, @selector(applicationWithBundleIdentifier:), bundleID);
}

// 获取当前全屏前台 App 的 bundleID（用于避免把正在全屏使用的同款 App 强行抽成小窗）
static NSString *HFNotifCurrentFullscreenFrontBundleID(void) {
    UIApplication *app = [UIApplication sharedApplication];
    if ([app respondsToSelector:@selector(_accessibilityFrontMostApplication)]) {
        id frontApp = [app _accessibilityFrontMostApplication];
        if (frontApp && [frontApp respondsToSelector:@selector(bundleIdentifier)]) {
            NSString *bid = [frontApp bundleIdentifier];
            if ([bid isKindOfClass:[NSString class]] && bid.length > 0) {
                return bid;
            }
        }
    }

    // 通知中心下拉时 _accessibilityFrontMostApplication 可能为空，尝试从主布局状态读取底层全屏 App
    Class wsCls = NSClassFromString(@"SBMainWorkspace");
    if (wsCls && [wsCls respondsToSelector:@selector(sharedInstance)]) {
        id ws = ((id (*)(id, SEL))objc_msgSend)(wsCls, @selector(sharedInstance));
        id trans = HFNotifValueForKey(ws, @"currentTransaction");
        id layoutState = HFNotifValueForKey(trans, @"toApplicationSceneEntities");
        if ([layoutState isKindOfClass:[NSSet class]]) {
            for (id entity in (NSSet *)layoutState) {
                id sbApp = HFNotifValueForKey(entity, @"application");
                NSString *bid = HFNotifValueForKey(sbApp, @"bundleIdentifier");
                if ([bid isKindOfClass:[NSString class]] && bid.length > 0) return bid;
            }
        }
    }
    return nil;
}

static BOOL HFNotifShouldSkipForBundleID(NSString *bundleID) {
    if (!bundleID.length) return YES;
    // 排除纯系统无实体 App 通知
    if (!HFNotifApplicationForBundleID(bundleID)) {
        HFLog(@"[NotifFloat] skip non-app notification bid=%@", bundleID);
        return YES;
    }
    // 排除当前正在全屏前台使用的同款 App（若该 App 仅在浮窗托管中则不排除）
    NSString *frontBid = HFNotifCurrentFullscreenFrontBundleID();
    if (frontBid.length && [frontBid isEqualToString:bundleID] &&
        ![[HyperWindowManager sharedManager] isHostingBundleID:bundleID]) {
        HFLog(@"[NotifFloat] skip because %@ is already fullscreen foreground", bundleID);
        return YES;
    }
    return NO;
}

// ============================================================================
// 收起横幅 / 收起通知中心
// ============================================================================

static void HFNotifDismissCoverSheetIfNeeded(void) {
    if (!HFNotifIsCoverSheetPresented()) return;
    Class csCls = NSClassFromString(@"SBCoverSheetPresentationManager");
    if (!csCls || ![csCls respondsToSelector:@selector(sharedInstance)]) return;
    id csMgr = ((id (*)(id, SEL))objc_msgSend)(csCls, @selector(sharedInstance));
    SEL dismissSel = NSSelectorFromString(@"setCoverSheetPresented:animated:withCompletion:");
    if (csMgr && [csMgr respondsToSelector:dismissSel]) {
        @try {
            ((void (*)(id, SEL, BOOL, BOOL, id))objc_msgSend)(csMgr, dismissSel, NO, YES, nil);
            HFLog(@"[NotifFloat] dismissed CoverSheet/NotificationCenter");
        } @catch (NSException *e) {
            HFLog(@"[NotifFloat] dismiss CoverSheet exception: %@", e);
        }
    }
}

static void HFNotifDismissBannerForVC(UIViewController *vc) {
    if (!vc) return;

    // 1. 尝试沿父控制器找 PresentableVC / BannerDestination 并调用收起方法
    UIViewController *cursor = vc;
    for (NSInteger i = 0; cursor && i < 6; i++, cursor = cursor.parentViewController) {
        SEL dismissSel = NSSelectorFromString(@"dismissViewControllerAnimated:completion:");
        id delegate = HFNotifValueForKey(cursor, @"delegate");
        SEL reqDismiss = NSSelectorFromString(@"notificationViewController:requestsDismissalOfLongLookWithCompletion:");
        (void)reqDismiss;

        // BannerKit: BNBannerController / SBBannerManager revokePresentablesWithIdentification:reason:animated:userInfo:error:
        if ([cursor respondsToSelector:NSSelectorFromString(@"requesterIdentifier")] &&
            [cursor respondsToSelector:NSSelectorFromString(@"requestIdentifier")]) {
            NSString *requester = ((NSString *(*)(id, SEL))objc_msgSend)(cursor, NSSelectorFromString(@"requesterIdentifier"));
            NSString *reqID = ((NSString *(*)(id, SEL))objc_msgSend)(cursor, NSSelectorFromString(@"requestIdentifier"));
            Class idCls = NSClassFromString(@"BNPresentableIdentification");
            Class mgrCls = NSClassFromString(@"SBBannerManager");
            id mgr = nil;
            if (mgrCls && [mgrCls respondsToSelector:@selector(sharedInstance)]) {
                mgr = ((id (*)(id, SEL))objc_msgSend)(mgrCls, @selector(sharedInstance));
            }
            if (!mgr) {
                id sb = [UIApplication sharedApplication];
                mgr = HFNotifValueForKey(sb, @"bannerManager");
            }
            if (idCls && mgr && requester.length && reqID.length) {
                SEL identSel = NSSelectorFromString(@"identificationWithRequesterIdentifier:requestIdentifier:");
                SEL revokeSel = NSSelectorFromString(@"revokePresentablesWithIdentification:reason:animated:userInfo:error:");
                if ([idCls respondsToSelector:identSel] && [mgr respondsToSelector:revokeSel]) {
                    @try {
                        id ident = ((id (*)(id, SEL, id, id))objc_msgSend)(idCls, identSel, requester, reqID);
                        NSError *err = nil;
                        ((id (*)(id, SEL, id, id, BOOL, id, NSError **))objc_msgSend)(
                            mgr, revokeSel, ident, @"HyperFloatOpened", YES, nil, &err);
                        HFLog(@"[NotifFloat] revoked banner via SBBannerManager (err=%@)", err);
                        return;
                    } @catch (NSException *e) {
                        HFLog(@"[NotifFloat] revokePresentables exception: %@", e);
                    }
                }
            }
        }

        if (delegate) {
            SEL clearSel = NSSelectorFromString(@"notificationPresentableViewController:shouldRevokePresentableWithReason:");
            (void)clearSel;
            SEL dismissBannerSel = NSSelectorFromString(@"dismissModalFullScreenIfNeeded");
            if ([delegate respondsToSelector:dismissBannerSel]) {
                @try {
                    ((void (*)(id, SEL))objc_msgSend)(delegate, dismissBannerSel);
                } @catch (__unused NSException *e) {}
            }
        }
        (void)dismissSel;
    }

    // 2. 兜底：通过 SBBannerManager dismissAllBannersInWindowScene:animated:reason:
    id sb = [UIApplication sharedApplication];
    id mgr = HFNotifValueForKey(sb, @"bannerManager");
    SEL dismissAllSel = NSSelectorFromString(@"dismissAllBannersInWindowScene:animated:reason:");
    if (mgr && [mgr respondsToSelector:dismissAllSel]) {
        UIWindowScene *scene = vc.view.window.windowScene;
        @try {
            ((void (*)(id, SEL, id, BOOL, id))objc_msgSend)(mgr, dismissAllSel, scene, YES, @"HyperFloatOpened");
            HFLog(@"[NotifFloat] dismissed banner via dismissAllBannersInWindowScene");
            return;
        } @catch (NSException *e) {
            HFLog(@"[NotifFloat] dismissAllBanners exception: %@", e);
        }
    }
}

// ============================================================================
// 通知动作直达路由：把从 SBMainWorkspace 截获的 BSAction 投递到小窗 FBScene
// ============================================================================

static void HFNotifDeliverActionsToHostedScene(NSString *bundleID, NSSet *actions, NSInteger attempt) {
    if (!bundleID.length || !actions.count) return;

    HyperFloatingWindow *win = [[HyperWindowManager sharedManager] windowForBundleID:bundleID];
    FBScene *scene = win.hyperVC.hostedFBScene;
    if (!scene) {
        SBApplication *app = HFNotifApplicationForBundleID(bundleID);
        if (app && [app respondsToSelector:@selector(mainScene)]) {
            scene = [app mainScene];
        }
    }

    if (scene && [scene respondsToSelector:@selector(updateSettings:withTransitionContext:completion:)]) {
        Class txCls = NSClassFromString(@"UIApplicationSceneTransitionContext")
                   ?: NSClassFromString(@"FBSSceneTransitionContext");
        if (txCls) {
            @try {
                id txCtx = [[txCls alloc] init];
                if ([txCtx respondsToSelector:@selector(setActions:)]) {
                    ((void (*)(id, SEL, id))objc_msgSend)(txCtx, @selector(setActions:), actions);
                    [scene updateSettings:[scene settings] withTransitionContext:txCtx completion:nil];
                    g_hfRouteActionDelivered = YES;
                    HFLog(@"[NotifFloat] delivered %lu BSAction(s) to FBScene %@ (attempt=%ld)",
                          (unsigned long)actions.count, scene.identifier, (long)attempt);
                    return;
                }
            } @catch (NSException *e) {
                HFLog(@"[NotifFloat] deliver actions exception: %@", e);
            }
        }
    }

    if (attempt < 10) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            HFNotifDeliverActionsToHostedScene(bundleID, actions, attempt + 1);
        });
    } else {
        HFLog(@"[NotifFloat] gave up delivering BSAction to %@ (scene not ready)", bundleID);
    }
}

static void HFNotifTryInvokeDefaultActionForDeepLink(UIViewController *vc, id request) {
    if (!request) return;

    id defaultAction = HFNotifValueForKey(request, @"defaultAction");
    if (!defaultAction) {
        HFLog(@"[NotifFloat] no defaultAction on request %@", NSStringFromClass([request class]));
        return;
    }

    id runner = HFNotifValueForKey(defaultAction, @"actionRunner");
    SEL execSel = NSSelectorFromString(@"executeAction:fromOrigin:endpoint:withParameters:completion:");
    if (runner && [runner respondsToSelector:execSel]) {
        @try {
            HFLog(@"[NotifFloat] invoking defaultAction runner=%@ for deep-link", NSStringFromClass([runner class]));
            void (^comp)(BOOL) = ^(BOOL success) {
                HFLog(@"[NotifFloat] defaultAction runner completion success=%d", success);
            };
            ((void (*)(id, SEL, id, id, id, id, id))objc_msgSend)(
                runner, execSel, defaultAction, @"HyperFloat", nil, @{}, comp);
            return;
        } @catch (NSException *e) {
            HFLog(@"[NotifFloat] defaultAction runner exception: %@", e);
        }
    }

    // 备选：通过 vc 的 delegate 执行 action
    id delegate = HFNotifValueForKey(vc, @"delegate");
    SEL delExecSel = NSSelectorFromString(@"notificationViewController:executeAction:withParameters:completion:");
    if (delegate && [delegate respondsToSelector:delExecSel]) {
        @try {
            HFLog(@"[NotifFloat] invoking delegate executeAction for deep-link");
            void (^comp)(BOOL) = ^(BOOL success) {
                HFLog(@"[NotifFloat] delegate executeAction completion success=%d", success);
            };
            ((void (*)(id, SEL, id, id, id, id))objc_msgSend)(
                delegate, delExecSel, vc, defaultAction, @{}, comp);
        } @catch (NSException *e) {
            HFLog(@"[NotifFloat] delegate executeAction exception: %@", e);
        }
    }
}

// 优先直接从 NCNotificationRequest.userNotification 构造 UINotificationResponseAction 投递到小窗 FBScene，
// 彻底绕开 NCBulletinActionRunner -> SBMainWorkspace 引发的横屏 5ms 竖屏闪切（半屏黑块右移残影）！
static BOOL HFNotifTryDirectUNResponseDelivery(id request, NSString *bundleID) {
    if (!request || !bundleID.length) return NO;
    @try {
        id unNotif = HFNotifValueForKey(request, @"userNotification");
        if (!unNotif) {
            HFLog(@"[NotifFloat] direct UNResponse skipped: no userNotification on %@", NSStringFromClass([request class]));
            return NO;
        }

        Class respCls = NSClassFromString(@"UNNotificationResponse");
        Class actCls = NSClassFromString(@"UINotificationResponseAction");
        if (!respCls || !actCls) {
            HFLog(@"[NotifFloat] direct UNResponse skipped: respCls=%@ actCls=%@", respCls, actCls);
            return NO;
        }

        NSString *defaultActionID = @"com.apple.UNNotificationDefaultActionIdentifier";
        id response = nil;
        SEL sel4 = NSSelectorFromString(@"responseWithNotification:actionIdentifier:originIdentifier:targetConnectionEndpoint:");
        SEL sel2 = NSSelectorFromString(@"responseWithNotification:actionIdentifier:");
        if ([respCls respondsToSelector:sel4]) {
            response = ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(respCls, sel4, unNotif, defaultActionID, @"", nil);
        } else if ([respCls respondsToSelector:sel2]) {
            response = ((id (*)(id, SEL, id, id))objc_msgSend)(respCls, sel2, unNotif, defaultActionID);
        }
        if (!response) {
            HFLog(@"[NotifFloat] direct UNResponse failed to build UNNotificationResponse");
            return NO;
        }

        id bsAction = nil;
        SEL initHandlerSel = NSSelectorFromString(@"initWithResponse:withHandler:");
        if ([actCls instancesRespondToSelector:initHandlerSel]) {
            bsAction = ((id (*)(id, SEL, id, id))objc_msgSend)([actCls alloc], initHandlerSel, response, nil);
        }
        if (!bsAction) {
            HFLog(@"[NotifFloat] direct UNResponse failed to build UINotificationResponseAction");
            return NO;
        }

        NSSet *actions = [NSSet setWithObject:bsAction];
        HFLog(@"[NotifFloat] built direct UINotificationResponseAction for %@ (bypassing SBMainWorkspace)", bundleID);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            HFNotifDeliverActionsToHostedScene(bundleID, actions, 0);
        });
        return YES;
    } @catch (NSException *e) {
        HFLog(@"[NotifFloat] direct UNResponse exception: %@", e);
        return NO;
    }
}

// 统一触发入口：打开小窗 + 收起横幅/通知中心 + 尝试直达通知详情
// fromRect 非空时，小窗将从该横向通知圆角矩形位置形变展开
static void HFNotifTriggerOpenFloatingWindowFromRect(UIViewController *vc, HFNotifScene scene, NSString *reason, CGRect fromRect) {
    if (!vc) return;

    // 防抖：避免同一次交互同时触发点击和长按
    CFTimeInterval now = CACurrentMediaTime();
    if (now - g_hfLastNotifTriggerTime < 0.35) {
        return;
    }

    id request = HFNotifRequestFromVC(vc);
    NSString *bundleID = HFNotifBundleIDFromRequest(request);
    if (HFNotifShouldSkipForBundleID(bundleID)) {
        return;
    }

    g_hfLastNotifTriggerTime = now;
    BOOL openMaxWindow = !g_notifMiniWindow;

    HFLog(@"[NotifFloat] TRIGGER reason=%@ scene=%ld bid=%@ maxWindow=%d fromRect=%@",
          reason, (long)scene, bundleID, openMaxWindow, NSStringFromCGRect(fromRect));

    // 1. 先收起横幅或通知中心
    if (scene == HFNotifSceneBanner) {
        HFNotifDismissBannerForVC(vc);
    } else if (scene == HFNotifSceneNotificationCenter) {
        HFNotifDismissCoverSheetIfNeeded();
    }

    // 2. 立即以小窗拉起目标 App（带 fromRect 走通知卡片原位形变动画）
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!CGRectIsEmpty(fromRect)) {
            HFFloatShortcutForBundleIdentifierFromRect(bundleID, openMaxWindow, fromRect);
        } else {
            HFFloatShortcutForBundleIdentifier(bundleID, openMaxWindow);
        }
    });

    // 3. 优先直接构造 UINotificationResponseAction 投递到小窗 FBScene（不惊动 SBMainWorkspace，彻底消除横屏半屏黑块）；
    //    若无法直接构造，再回退到 NCBulletinActionRunner + SBMainWorkspace 拦截提取 BSAction
    if (!HFNotifTryDirectUNResponseDelivery(request, bundleID)) {
        g_hfRouteTargetBundleID = [bundleID copy];
        g_hfRouteDeadline = now + 1.5;
        g_hfRouteActionDelivered = NO;

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            HFNotifTryInvokeDefaultActionForDeepLink(vc, request);
        });
    }
}

static CGRect HFNotifCaptureCardMorphRect(UIView *view) {
    if (!view) return CGRectZero;
    CGRect rect = view.superview ? [view.superview convertRect:view.frame toView:nil] : view.frame;
    if (rect.size.width < 120.0 || rect.size.height < 40.0) {
        CGFloat sw = [UIScreen mainScreen].bounds.size.width;
        return CGRectMake(12.0, 56.0, sw - 24.0, 84.0);
    }
    return rect;
}

// 从 SBWorkspaceTransitionRequest 中提取目标 bundleID 与 BSAction 集合
BOOL HFNotificationShouldInterceptWorkspaceTransition(id workspace, id request) {
    (void)workspace;
    if (!g_hfRouteTargetBundleID.length) return NO;

    CFTimeInterval now = CACurrentMediaTime();
    if (now > g_hfRouteDeadline) {
        g_hfRouteTargetBundleID = nil;
        return NO;
    }
    if (!request) return NO;

    @try {
        id appCtx = HFNotifValueForKey(request, @"applicationContext");
        if (!appCtx) return NO;

        NSMutableSet *collectedActions = [NSMutableSet set];
        BOOL matchedTarget = NO;

        // 1. 检查 activatingEntity
        id actEntity = HFNotifValueForKey(appCtx, @"activatingEntity");
        if (actEntity) {
            id app = HFNotifValueForKey(actEntity, @"application");
            NSString *bid = HFNotifValueForKey(app, @"bundleIdentifier");
            if (!bid.length) {
                id sceneEntity = [actEntity respondsToSelector:NSSelectorFromString(@"applicationSceneEntity")]
                    ? ((id (*)(id, SEL))objc_msgSend)(actEntity, NSSelectorFromString(@"applicationSceneEntity")) : nil;
                id sApp = HFNotifValueForKey(sceneEntity, @"application");
                bid = HFNotifValueForKey(sApp, @"bundleIdentifier");
                id sActions = HFNotifValueForKey(sceneEntity, @"actions");
                if ([sActions isKindOfClass:[NSSet class]]) [collectedActions unionSet:sActions];
            }
            if ([bid isKindOfClass:[NSString class]] && [bid isEqualToString:g_hfRouteTargetBundleID]) {
                matchedTarget = YES;
            }
            id eActions = HFNotifValueForKey(actEntity, @"actions");
            if ([eActions isKindOfClass:[NSSet class]]) [collectedActions unionSet:eActions];
        }

        // 2. 检查 entities / applicationSceneEntities
        id entities = HFNotifValueForKey(appCtx, @"applicationSceneEntities");
        if ([entities isKindOfClass:[NSSet class]]) {
            for (id entity in (NSSet *)entities) {
                id app = HFNotifValueForKey(entity, @"application");
                NSString *bid = HFNotifValueForKey(app, @"bundleIdentifier");
                if ([bid isKindOfClass:[NSString class]] && [bid isEqualToString:g_hfRouteTargetBundleID]) {
                    matchedTarget = YES;
                    id eActions = HFNotifValueForKey(entity, @"actions");
                    if ([eActions isKindOfClass:[NSSet class]]) [collectedActions unionSet:eActions];
                }
            }
        }

        if (!matchedTarget) {
            return NO;
        }

        // 同时收集 applicationContext 上的 actions（如有）
        id ctxActions = HFNotifValueForKey(appCtx, @"actions");
        if ([ctxActions isKindOfClass:[NSSet class]]) {
            [collectedActions unionSet:ctxActions];
        }

        NSString *targetBid = [g_hfRouteTargetBundleID copy];
        g_hfRouteTargetBundleID = nil; // 只拦截这一次通知路由过渡

        // 必须规范地 decline/finalize 过渡请求，否则 SBWorkspaceApplicationSceneTransitionContext dealloc 会触发断言崩溃
        SEL declineSel = NSSelectorFromString(@"declineWithReason:");
        if ([request respondsToSelector:declineSel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(request, declineSel, @"HyperFloatNotificationFloat");
        }
        SEL isFinSel = NSSelectorFromString(@"isFinalized");
        SEL finSel = NSSelectorFromString(@"finalize");
        BOOL finalized = [request respondsToSelector:isFinSel]
            ? ((BOOL (*)(id, SEL))objc_msgSend)(request, isFinSel) : NO;
        if (!finalized && [request respondsToSelector:finSel]) {
            ((void (*)(id, SEL))objc_msgSend)(request, finSel);
        }
        if ([appCtx respondsToSelector:isFinSel] && !((BOOL (*)(id, SEL))objc_msgSend)(appCtx, isFinSel)) {
            if ([appCtx respondsToSelector:finSel]) {
                ((void (*)(id, SEL))objc_msgSend)(appCtx, finSel);
            }
        }

        HFLog(@"[NotifFloat] INTERCEPTED fullscreen transition for %@, extracted %lu BSAction(s), declined cleanly",
              targetBid, (unsigned long)collectedActions.count);

        if (collectedActions.count > 0) {
            NSSet *actionsCopy = [collectedActions copy];
            dispatch_async(dispatch_get_main_queue(), ^{
                HFNotifDeliverActionsToHostedScene(targetBid, actionsCopy, 0);
            });
        }
        return YES;
    } @catch (NSException *e) {
        HFLog(@"[NotifFloat] inspect workspace transition exception: %@", e);
        return NO;
    }
}

// ============================================================================
// 自定义手势识别器：兼容通知中心滚动 + 长按抓取 + 下拉阻尼跟随 + 防误触
// ============================================================================

@interface HFNotificationGestureRecognizer : UIGestureRecognizer <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIViewController *shortLookVC;
@property (nonatomic, assign) HFNotifTouchPhase phase;
@property (nonatomic, assign) HFNotifScene activeScene;
@property (nonatomic, assign) HFNotifHoldMode activeHoldMode;
@property (nonatomic, assign) CGPoint startPointInWindow;
@property (nonatomic, strong) NSTimer *holdTimer;
@property (nonatomic, strong) UIImpactFeedbackGenerator *lightHaptic;
@property (nonatomic, strong) UIImpactFeedbackGenerator *mediumHaptic;
@end

@implementation HFNotificationGestureRecognizer

- (instancetype)initWithShortLookVC:(UIViewController *)vc {
    self = [super initWithTarget:nil action:nil];
    if (self) {
        _shortLookVC = vc;
        _phase = HFNotifTouchPhaseIdle;
        self.cancelsTouchesInView = YES;
        self.delaysTouchesBegan = NO;
        self.delaysTouchesEnded = NO;
        self.delegate = self;
    }
    return self;
}

- (void)dealloc {
    [self _cancelTimer];
}

- (void)_cancelTimer {
    if (self.holdTimer) {
        [self.holdTimer invalidate];
        self.holdTimer = nil;
    }
}

- (void)_resetCardTransformAnimated:(BOOL)animated {
    UIView *v = self.view;
    if (!v) return;
    if (g_hfActiveNotifGrabView == v) {
        g_hfActiveNotifGrabView = nil;
    }
    if (CGAffineTransformIsIdentity(v.transform)) return;
    if (animated) {
        [UIView animateWithDuration:0.32
                              delay:0.0
             usingSpringWithDamping:0.78
              initialSpringVelocity:0.4
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            v.transform = CGAffineTransformIdentity;
        } completion:nil];
    } else {
        v.transform = CGAffineTransformIdentity;
    }
}

- (void)_applyCardTransformScale:(CGFloat)scale translateY:(CGFloat)ty animated:(BOOL)animated {
    UIView *v = self.view;
    if (!v) return;
    CGAffineTransform t = CGAffineTransformConcat(
        CGAffineTransformMakeScale(scale, scale),
        CGAffineTransformMakeTranslation(0.0, ty));
    if (animated) {
        [UIView animateWithDuration:0.18
                              delay:0.0
             usingSpringWithDamping:0.82
              initialSpringVelocity:0.2
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            v.transform = t;
        } completion:nil];
    } else {
        v.transform = t;
    }
}

- (void)_playLightHaptic {
    if (!self.lightHaptic) {
        self.lightHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    }
    [self.lightHaptic impactOccurred];
}

- (void)_playMediumHaptic {
    if (!self.mediumHaptic) {
        self.mediumHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    }
    [self.mediumHaptic impactOccurredWithIntensity:1.0];
}

- (void)reset {
    [super reset];
    [self _cancelTimer];
    [self _resetCardTransformAnimated:YES];
    self.phase = HFNotifTouchPhaseIdle;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    if (touches.count > 1 || event.allTouches.count > 1) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }

    UIViewController *vc = self.shortLookVC;
    HFNotifScene scene = HFNotifResolveScene(vc);
    HFNotifHoldMode holdMode = HFNotifHoldModeForScene(scene);

    if (scene == HFNotifSceneIgnored || holdMode == HFNotifHoldModeOff) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }

    id request = HFNotifRequestFromVC(vc);
    NSString *bundleID = HFNotifBundleIDFromRequest(request);
    if (HFNotifShouldSkipForBundleID(bundleID)) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }

    UITouch *touch = [touches anyObject];
    self.activeScene = scene;
    self.activeHoldMode = holdMode;
    self.startPointInWindow = [touch locationInView:nil];
    self.phase = HFNotifTouchPhaseWaiting;

    if (!self.lightHaptic) {
        self.lightHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    }
    if (!self.mediumHaptic) {
        self.mediumHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    }
    [self.lightHaptic prepare];
    [self.mediumHaptic prepare];

    // 横幅「下滑直接打开」模式：不启动长按定时器，在 touchesMoved 中直接响应下滑
    if (holdMode == HFNotifHoldModeSwipeDownDirect) {
        if (scene != HFNotifSceneBanner) {
            self.phase = HFNotifTouchPhaseIdle;
            self.state = UIGestureRecognizerStateFailed;
            return;
        }
        [self _cancelTimer];
        return;
    }

    NSTimeInterval delay = (holdMode == HFNotifHoldModeLongPressOnly) ? kHFNotifLongPressDelay : kHFNotifGrabDelay;
    [self _cancelTimer];
    __weak typeof(self) weakSelf = self;
    self.holdTimer = [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) {
        (void)timer;
        [weakSelf _handleHoldTimerFired];
    }];
}

- (void)_handleHoldTimerFired {
    self.holdTimer = nil;
    if (self.phase != HFNotifTouchPhaseWaiting) return;
    if (self.state == UIGestureRecognizerStateFailed || self.state == UIGestureRecognizerStateCancelled) return;

    UIViewController *vc = self.shortLookVC;
    if (!vc) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }

    g_hfActiveNotifGrabView = self.view;

    if (self.activeHoldMode == HFNotifHoldModeLongPressOnly) {
        CGRect morphRect = HFNotifCaptureCardMorphRect(self.view);
        self.phase = HFNotifTouchPhaseFired;
        self.state = UIGestureRecognizerStateBegan;
        [self _playMediumHaptic];
        [self _resetCardTransformAnimated:YES];
        HFNotifTriggerOpenFloatingWindowFromRect(vc, self.activeScene, @"longPressOnly", morphRect);
        self.state = UIGestureRecognizerStateEnded;
        return;
    }

    // 长按并下拉模式：进入抓取态，设置 state = Began 以接管触摸并停止列表滚动 / 原生 Long Look
    self.phase = HFNotifTouchPhaseGrabbed;
    self.state = UIGestureRecognizerStateBegan;
    [self _playLightHaptic];
    [self _applyCardTransformScale:1.025 translateY:0.0 animated:YES];
    HFLog(@"[NotifFloat] grabbed card (scene=%ld mode=%ld)", (long)self.activeScene, (long)self.activeHoldMode);
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    UITouch *touch = [touches anyObject];
    if (!touch) return;
    CGPoint pt = [touch locationInView:nil];
    CGFloat dx = pt.x - self.startPointInWindow.x;
    CGFloat dy = pt.y - self.startPointInWindow.y;

    if (self.phase == HFNotifTouchPhaseWaiting) {
        if (self.activeHoldMode == HFNotifHoldModeSwipeDownDirect) {
            // 横幅上滑（收起横幅）或明显横向滑动：立刻放行给系统原生手势
            if (dy < -10.0 || (fabs(dx) > 16.0 && fabs(dx) > fabs(dy))) {
                self.phase = HFNotifTouchPhaseIdle;
                self.state = UIGestureRecognizerStateFailed;
                return;
            }
            // 横幅明显向下滑动：立即接管触摸，拦截系统原生下拉快捷回复
            if (dy > 10.0 && dy > fabs(dx) * 1.15) {
                g_hfActiveNotifGrabView = self.view;
                self.phase = HFNotifTouchPhaseGrabbed;
                self.state = UIGestureRecognizerStateBegan;
                CGFloat visualY = MIN(dy * 0.45, 36.0);
                [self _applyCardTransformScale:1.02 translateY:visualY animated:NO];
                HFLog(@"[NotifFloat] banner direct swipe-down began (dy=%.1f)", dy);
                if (dy >= kHFNotifSwipeDirectDist) {
                    CGRect morphRect = HFNotifCaptureCardMorphRect(self.view);
                    self.phase = HFNotifTouchPhaseFired;
                    [self _playMediumHaptic];
                    [self _resetCardTransformAnimated:YES];
                    HFNotifTriggerOpenFloatingWindowFromRect(self.shortLookVC, self.activeScene, @"bannerSwipeDown", morphRect);
                    self.state = UIGestureRecognizerStateEnded;
                }
            }
            return;
        }

        // 等待长按期间若手指发生明显移动，立即放弃，把触摸完全交还给通知中心滚动 / 横幅原生手势
        if (hypot(dx, dy) > kHFNotifMoveSlop) {
            [self _cancelTimer];
            self.phase = HFNotifTouchPhaseIdle;
            self.state = UIGestureRecognizerStateFailed;
        }
        return;
    }

    if (self.phase == HFNotifTouchPhaseGrabbed || self.phase == HFNotifTouchPhaseArmed) {
        self.state = UIGestureRecognizerStateChanged;

        if (self.activeHoldMode == HFNotifHoldModeSwipeDownDirect) {
            CGFloat visualY = (dy >= 0.0) ? MIN(dy * 0.45, 36.0) : 0.0;
            [self _applyCardTransformScale:1.02 translateY:visualY animated:NO];
            if (dy >= kHFNotifSwipeDirectDist) {
                CGRect morphRect = HFNotifCaptureCardMorphRect(self.view);
                self.phase = HFNotifTouchPhaseFired;
                [self _playMediumHaptic];
                [self _resetCardTransformAnimated:YES];
                HFNotifTriggerOpenFloatingWindowFromRect(self.shortLookVC, self.activeScene, @"bannerSwipeDown", morphRect);
                self.state = UIGestureRecognizerStateEnded;
            }
            return;
        }

        // 轻量阻尼跟随视觉反馈
        CGFloat visualY = (dy >= 0.0) ? MIN(dy * 0.45, 36.0) : MAX(dy * 0.15, -8.0);
        CGFloat scale = (self.phase == HFNotifTouchPhaseArmed) ? 1.035 : 1.025;
        [self _applyCardTransformScale:scale translateY:visualY animated:NO];

        if (self.phase == HFNotifTouchPhaseGrabbed && dy >= kHFNotifPullArmDistance) {
            if (self.activeHoldMode == HFNotifHoldModeHoldPullImmediate) {
                CGRect morphRect = HFNotifCaptureCardMorphRect(self.view);
                self.phase = HFNotifTouchPhaseFired;
                [self _playMediumHaptic];
                [self _resetCardTransformAnimated:YES];
                HFNotifTriggerOpenFloatingWindowFromRect(self.shortLookVC, self.activeScene, @"holdPullImmediate", morphRect);
                self.state = UIGestureRecognizerStateEnded;
            } else {
                self.phase = HFNotifTouchPhaseArmed;
                [self _playMediumHaptic];
                [self _applyCardTransformScale:1.035 translateY:visualY animated:YES];
                HFLog(@"[NotifFloat] pull armed (dy=%.1f)", dy);
            }
        } else if (self.phase == HFNotifTouchPhaseArmed && dy < kHFNotifPullDisarmDist) {
            self.phase = HFNotifTouchPhaseGrabbed;
            [self _applyCardTransformScale:1.025 translateY:visualY animated:YES];
            HFLog(@"[NotifFloat] pull disarmed (dy=%.1f)", dy);
        }
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    [self _cancelTimer];

    if (self.phase == HFNotifTouchPhaseWaiting) {
        // 未达到长按时长就松手 -> 交回给点击逻辑
        self.phase = HFNotifTouchPhaseIdle;
        self.state = UIGestureRecognizerStateFailed;
        return;
    }

    BOOL shouldOpen = (self.phase == HFNotifTouchPhaseArmed &&
                       self.activeHoldMode == HFNotifHoldModeHoldPullRelease);
    UIViewController *vc = self.shortLookVC;
    HFNotifScene scene = self.activeScene;
    CGRect morphRect = shouldOpen ? HFNotifCaptureCardMorphRect(self.view) : CGRectZero;

    self.phase = HFNotifTouchPhaseIdle;
    [self _resetCardTransformAnimated:YES];

    if (shouldOpen && vc) {
        HFNotifTriggerOpenFloatingWindowFromRect(vc, scene, @"holdPullRelease", morphRect);
    }

    if (self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged) {
        self.state = UIGestureRecognizerStateEnded;
    } else {
        self.state = UIGestureRecognizerStateFailed;
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    [self _cancelTimer];
    self.phase = HFNotifTouchPhaseIdle;
    [self _resetCardTransformAnimated:YES];
    if (self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged) {
        self.state = UIGestureRecognizerStateCancelled;
    } else {
        self.state = UIGestureRecognizerStateFailed;
    }
}

#pragma mark - UIGestureRecognizerDelegate

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    (void)gestureRecognizer;
    // 在等待长按阶段允许与系统滚动/点击共存；一旦进入 Grabbed/Armed 状态则独占触摸
    if (self.phase == HFNotifTouchPhaseGrabbed ||
        self.phase == HFNotifTouchPhaseArmed ||
        self.phase == HFNotifTouchPhaseFired) {
        return NO;
    }
    // 禁止与系统原生 LongPress / Preview 抢占
    if ([otherGestureRecognizer isKindOfClass:[UILongPressGestureRecognizer class]]) {
        return YES;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    (void)gestureRecognizer;
    // 横幅「下滑直接打开」模式下，让系统横幅下拉 Pan 手势等待我们先判定方向：
    // 上滑立即 fail 放行给系统收起横幅，下滑则立即 began 拦截原生下拉快捷回复
    if (self.activeScene == HFNotifSceneBanner &&
        self.activeHoldMode == HFNotifHoldModeSwipeDownDirect &&
        [otherGestureRecognizer isKindOfClass:[UIPanGestureRecognizer class]]) {
        return YES;
    }
    return NO;
}

@end

// ============================================================================
// 对外暴露的 Hook 桥接函数
// ============================================================================

void HFNotificationAttachGestureIfNeeded(UIViewController *shortLookVC) {
    if (!shortLookVC || !shortLookVC.isViewLoaded || !shortLookVC.view) return;
    UIView *view = shortLookVC.view;
    HFNotificationGestureRecognizer *existing = objc_getAssociatedObject(view, kHFNotifGestureKey);
    if (existing) {
        existing.shortLookVC = shortLookVC;
        return;
    }
    HFNotificationGestureRecognizer *gr = [[HFNotificationGestureRecognizer alloc] initWithShortLookVC:shortLookVC];
    [view addGestureRecognizer:gr];
    objc_setAssociatedObject(view, kHFNotifGestureKey, gr, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

BOOL HFNotificationShouldSuppressNativeLongLook(id senderOrVC) {
    // 1. 若当前正在抓取某张通知卡片，无条件抑制系统原生 Long Look
    if (g_hfActiveNotifGrabView != nil) {
        return YES;
    }

    // 2. 若传入的是 ShortLookVC，且对应场景开启了任意长按触发方式（非关闭），抑制原生 Long Look 避免在 0.35s-0.5s 抢夺触摸
    UIViewController *vc = [senderOrVC isKindOfClass:[UIViewController class]] ? senderOrVC : nil;
    if (!vc && senderOrVC) {
        id cand = HFNotifValueForKey(senderOrVC, @"presentedViewController")
               ?: HFNotifValueForKey(senderOrVC, @"delegate");
        if ([cand isKindOfClass:[UIViewController class]]) {
            vc = cand;
        }
    }
    if (!vc) return NO;

    HFNotifScene scene = HFNotifResolveScene(vc);
    if (scene == HFNotifSceneIgnored) return NO;
    HFNotifHoldMode mode = HFNotifHoldModeForScene(scene);
    // 仅关闭或横幅「下滑直接打开」模式（非下滑进行中）时，保留系统原生纯长按快捷回复
    if (mode == HFNotifHoldModeOff || mode == HFNotifHoldModeSwipeDownDirect) return NO;

    id request = HFNotifRequestFromVC(vc);
    NSString *bundleID = HFNotifBundleIDFromRequest(request);
    if (HFNotifShouldSkipForBundleID(bundleID)) return NO;

    HFLog(@"[NotifFloat] suppressing native Long Look for %@ (scene=%ld)", bundleID, (long)scene);
    return YES;
}

BOOL HFNotificationHandleTapIfIntercepted(UIViewController *shortLookVC) {
    if (!shortLookVC) return NO;

    HFNotifScene scene = HFNotifResolveScene(shortLookVC);
    if (scene == HFNotifSceneIgnored) return NO;
    if (!HFNotifTapEnabledForScene(scene)) return NO;

    // 通知中心折叠堆叠组：点击走原生展开，展开后即复用正常通知逻辑
    if (scene == HFNotifSceneNotificationCenter && HFNotifIsInCollapsedStack(shortLookVC)) {
        HFLog(@"[NotifFloat] tap on collapsed stack -> let iOS expand natively");
        return NO;
    }

    id request = HFNotifRequestFromVC(shortLookVC);
    NSString *bundleID = HFNotifBundleIDFromRequest(request);
    if (HFNotifShouldSkipForBundleID(bundleID)) return NO;

    CGRect morphRect = HFNotifCaptureCardMorphRect(shortLookVC.view);
    HFNotifTriggerOpenFloatingWindowFromRect(shortLookVC, scene, @"tap", morphRect);
    return YES;
}
