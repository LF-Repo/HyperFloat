#import "HyperFloatCommon.h"
#import "HyperFloatingWindow.h"
#import "HyperFloatingViewController.h"

// ============================================================================
// 全局共享状态定义
// ============================================================================
BOOL g_debugLogEnabled = NO;
BOOL g_showTouchZoneOverlay = NO;
BOOL g_keyboardInWindowEnabled = NO;
CGFloat g_topBarInnerHeight = 24.0;
CGFloat g_topBarOuterHeight = 14.0;
CGFloat g_cornerInnerSize = 36.0;
CGFloat g_cornerOuterSize = 20.0;
CGFloat g_bottomBarInnerHeight = 24.0;
CGFloat g_bottomBarOuterHeight = 16.0;
CGFloat g_bottomBarWidth = 96.0;
NSString *g_hostedBundleID = nil;
pid_t g_hostedPid = 0;
id g_wakeAssertion = nil;
CFTimeInterval g_floatingShowTimestamp = 0.0;

static BOOL g_gestureArmed = NO;
static BOOL g_gestureIsLeft = NO;
static CGPoint g_gestureReleasePoint = {0, 0};
static id g_gestureCapturedApp = nil;
static UIImpactFeedbackGenerator *g_cornerHaptic = nil;

static void HFPrefsChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    HFReloadPreferences();
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:kHFPrefsReloadedNotification object:nil];
    });
}

static void HFOpenTestWindowCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    HFReloadPreferences();
    dispatch_async(dispatch_get_main_queue(), ^{
        [[HyperFloatingWindow sharedInstance] showBlankTestWindow];
    });
}

// ============================================================================
// 分组一：SpringBoard 侧 Hooks（手势触发 + 托管 App 前台保活）
// ============================================================================
%group SpringBoardHooks

// 1. 底部上滑手势：推至屏幕左上角 / 右上角到位震动，松手后在当前手指位置呼出小窗
%hook SBHomeGesturePanGestureRecognizer

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    %orig;
    g_gestureArmed = NO;
    g_gestureCapturedApp = nil;

    if (![HyperFloatingWindow sharedInstance].isHidden) return;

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
    if (self.state != UIGestureRecognizerStateChanged) return;
    if (![HyperFloatingWindow sharedInstance].isHidden) return;

    UITouch *touch = [touches anyObject];
    if (!touch) return;

    if (!g_gestureCapturedApp) {
        UIApplication *sharedApp = [UIApplication sharedApplication];
        if ([sharedApp respondsToSelector:@selector(_accessibilityFrontMostApplication)]) {
            g_gestureCapturedApp = [sharedApp _accessibilityFrontMostApplication];
        }
    }
    if (!g_gestureCapturedApp) return;

    CGPoint loc = [touch locationInView:nil];
    CGFloat screenW = [UIScreen mainScreen].bounds.size.width;
    CGFloat screenH = [UIScreen mainScreen].bounds.size.height;

    // 触发热区：屏幕顶部 25% 高度内，且 X 落在左侧 35% 或右侧 35% 区域
    BOOL inCornerX = (loc.x < screenW * 0.35 || loc.x > screenW * 0.65);
    BOOL inTopY = (loc.y < screenH * 0.25);

    if (!g_gestureArmed) {
        if (inCornerX && inTopY) {
            g_gestureArmed = YES;
            g_gestureIsLeft = (loc.x < screenW * 0.35);
            g_gestureReleasePoint = loc;

            // 到位震动反馈（略强于系统开关的轻触感）
            if (!g_cornerHaptic) {
                g_cornerHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
            }
            [g_cornerHaptic impactOccurredWithIntensity:1.0];
            HFLog(@"Corner zone armed (isLeft=%d, loc=(%.1f, %.1f))", g_gestureIsLeft, loc.x, loc.y);
        }
    } else {
        // 拖离触发区（带滞回防抖）则取消预备状态
        BOOL outOfZone = (loc.y > screenH * 0.32 || (loc.x > screenW * 0.40 && loc.x < screenW * 0.60));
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
    BOOL shouldTrigger = (g_gestureArmed && [HyperFloatingWindow sharedInstance].isHidden);
    UITouch *touch = [touches anyObject];
    if (shouldTrigger && touch) {
        g_gestureReleasePoint = [touch locationInView:nil];
    }

    id capturedApp = g_gestureCapturedApp;
    CGPoint releasePt = g_gestureReleasePoint;
    BOOL isLeft = g_gestureIsLeft;

    g_gestureArmed = NO;
    g_gestureCapturedApp = nil;

    %orig;

    if (shouldTrigger) {
        if (!capturedApp) {
            UIApplication *sharedApp = [UIApplication sharedApplication];
            if ([sharedApp respondsToSelector:@selector(_accessibilityFrontMostApplication)]) {
                capturedApp = [sharedApp _accessibilityFrontMostApplication];
            }
        }
        if (capturedApp) {
            HFLog(@"Corner gesture released -> showWithApp at (%.1f, %.1f) isLeft=%d", releasePt.x, releasePt.y, isLeft);
            [[HyperFloatingWindow sharedInstance] showWithApp:capturedApp atPoint:releasePt isLeft:isLeft];
        }
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    g_gestureArmed = NO;
    g_gestureCapturedApp = nil;
    %orig;
}

%end

// 1.5 检测托管 App 是否被手动以其他方式（桌面图标/后台切换/通知/Spotlight 等）全屏打开，
// 一旦检测到全屏打开则立刻解绑并关闭小窗，避免与全屏界面抢占 FBScene 导致 UI Bug
%hook SpringBoard

- (void)frontDisplayDidChange:(id)newDisplay {
    %orig;
    if (!g_hostedBundleID || [HyperFloatingWindow sharedInstance].isHidden) {
        return;
    }
    // 刚通过底部上滑进入小窗的 0.8s 内，原 App 仍在退回桌面过渡，忽略此期间回调
    if (CACurrentMediaTime() - g_floatingShowTimestamp < 0.8) {
        return;
    }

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

    if (frontBundleID && [frontBundleID isEqualToString:g_hostedBundleID]) {
        HFLog(@"Hosted app %@ manually opened fullscreen -> instant-cut closing floating window", frontBundleID);
        void (^closeBlock)(void) = ^{
            HyperFloatingWindow *win = [HyperFloatingWindow sharedInstance];
            if (!win.isHidden) {
                HyperFloatingViewController *vc = (HyperFloatingViewController *)win.rootViewController;
                [vc dismissWithShrinkAnimation];
            }
        };
        if ([NSThread isMainThread]) {
            closeBlock();
        } else {
            dispatch_async(dispatch_get_main_queue(), closeBlock);
        }
    }
}

%end

// 1.6 锁屏自动隐藏悬浮窗；面容解锁上拉过程中不抢跑，等 CoverSheet 锁屏界面彻底消失后再优雅动画恢复显示
static void HFTryRestoreAfterUnlockIfCoverSheetDismissed(void) {
    void (^run)(void) = ^{
        HyperFloatingWindow *win = [HyperFloatingWindow sharedInstance];
        HyperFloatingViewController *vc = (HyperFloatingViewController *)win.rootViewController;
        if (!vc || !vc.hiddenForLockScreen || vc.currentState == HyperFloatingStateHidden) return;

        // 确认锁屏 CoverSheet 已彻底退出且设备已解锁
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

        HFLog(@"CoverSheet completely dismissed -> restoring floating window with spring animation");
        [vc restoreAfterUnlock];
    };
    if ([NSThread isMainThread]) {
        run();
    } else {
        dispatch_async(dispatch_get_main_queue(), run);
    }
}

%hook SBLockScreenManager

- (void)_setUILocked:(BOOL)locked {
    %orig;
    if (locked) {
        void (^hideBlock)(void) = ^{
            HyperFloatingWindow *win = [HyperFloatingWindow sharedInstance];
            HyperFloatingViewController *vc = (HyperFloatingViewController *)win.rootViewController;
            if (vc && !win.isHidden && vc.currentState != HyperFloatingStateHidden) {
                HFLog(@"Device locked -> hiding floating window");
                [vc hideForLockScreen];
            }
        };
        if ([NSThread isMainThread]) {
            hideBlock();
        } else {
            dispatch_async(dispatch_get_main_queue(), hideBlock);
        }
    } else {
        // 面容解锁时 CoverSheet 通常还在屏幕上，此处仅在 CoverSheet 已不在时才恢复；否则交由下方 CoverSheet 退出回调触发
        HFTryRestoreAfterUnlockIfCoverSheetDismissed();
    }
}

%end

%hook SBCoverSheetPresentationManager

- (void)_notifyDelegateDidDismiss {
    %orig;
    HFTryRestoreAfterUnlockIfCoverSheetDismissed();
}

- (void)setCoverSheetPresented:(BOOL)presented animated:(BOOL)animated options:(unsigned long long)options withCompletion:(void (^)(void))completion {
    if (!presented) {
        void (^wrapped)(void) = ^{
            if (completion) completion();
            HFTryRestoreAfterUnlockIfCoverSheetDismissed();
        };
        %orig(presented, animated, options, wrapped);
    } else {
        %orig;
    }
}

%end

// 2. 场景与进程保活：精确匹配当前小窗托管的 App，避免影响其他 App 或锁屏/通知中心
%hook SBApplication

- (BOOL)isForeground {
    if (g_hostedBundleID && [[self bundleIdentifier] isEqualToString:g_hostedBundleID]) {
        return YES;
    }
    return %orig;
}

- (BOOL)_isForeground {
    if (g_hostedBundleID && [[self bundleIdentifier] isEqualToString:g_hostedBundleID]) {
        return YES;
    }
    return %orig;
}

%end

%hook SBApplicationSceneHandle

- (BOOL)isEffectivelyForeground {
    id app = [self application];
    if (app && g_hostedBundleID && [[app bundleIdentifier] isEqualToString:g_hostedBundleID]) {
        return YES;
    }
    return %orig;
}

- (BOOL)isVisible {
    id app = [self application];
    if (app && g_hostedBundleID && [[app bundleIdentifier] isEqualToString:g_hostedBundleID]) {
        return YES;
    }
    return %orig;
}

- (BOOL)isForeground {
    id app = [self application];
    if (app && g_hostedBundleID && [[app bundleIdentifier] isEqualToString:g_hostedBundleID]) {
        return YES;
    }
    return %orig;
}

%end

%hook FBProcess

- (BOOL)isForeground {
    if (g_hostedBundleID && [[self bundleIdentifier] isEqualToString:g_hostedBundleID]) {
        return YES;
    }
    return %orig;
}

- (BOOL)isRunning {
    if (g_hostedBundleID && [[self bundleIdentifier] isEqualToString:g_hostedBundleID]) {
        return YES;
    }
    return %orig;
}

%end

%hook FBProcessState

// [稳定性修复] 原版对所有进程一律返回 taskState=2，容易干扰锁屏与系统守护进程；
// 改为仅在匹配当前托管进程 PID（或旧版无法获取 PID 时）才返回 Running(2)
- (int)taskState {
    if (g_hostedBundleID) {
        if (g_hostedPid > 0 && [self respondsToSelector:@selector(pid)]) {
            if ([self pid] == g_hostedPid) {
                return 2;
            }
            return %orig;
        }
        return 2;
    }
    return %orig;
}

%end

%hook FBScene

- (BOOL)isActive {
    NSString *ident = [self identifier];
    if (ident && g_hostedBundleID && [ident containsString:g_hostedBundleID]) {
        return YES;
    }
    return %orig;
}

- (BOOL)isForeground {
    NSString *ident = [self identifier];
    if (ident && g_hostedBundleID && [ident containsString:g_hostedBundleID]) {
        return YES;
    }
    return %orig;
}

- (BOOL)isBackgrounded {
    NSString *ident = [self identifier];
    if (ident && g_hostedBundleID && [ident containsString:g_hostedBundleID]) {
        return NO;
    }
    return %orig;
}

- (BOOL)isSuspended {
    NSString *ident = [self identifier];
    if (ident && g_hostedBundleID && [ident containsString:g_hostedBundleID]) {
        return NO;
    }
    return %orig;
}

- (void)updateSettings:(id)settings withTransitionContext:(id)context completion:(id)completion {
    NSString *ident = [self identifier];
    if (ident && g_hostedBundleID && [ident containsString:g_hostedBundleID]) {
        if ([settings respondsToSelector:@selector(setBackgrounded:)]) {
            [settings setBackgrounded:NO];
        }
        if ([settings respondsToSelector:@selector(setSuspended:)]) {
            [settings setSuspended:NO];
        }
        if ([settings respondsToSelector:@selector(setForeground:)]) {
            [settings setForeground:YES];
        }
        if ([settings respondsToSelector:@selector(setOccluded:)]) {
            [settings setOccluded:NO];
        }
        if ([settings respondsToSelector:@selector(setDeactivationReasons:)]) {
            [settings setDeactivationReasons:0];
        }
    }
    %orig(settings, context, completion);
}

// [稳定性增强] 拦截 updateSettingsWithBlock:，仅对当前小窗托管的 FBScene 保持前台活跃，
// 替代原版对全局所有 UIMutableApplicationSceneSettings 无差别覆盖的做法，避免影响锁屏/控制中心/其他 App
- (void)updateSettingsWithBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block {
    NSString *ident = [self identifier];
    if (ident && g_hostedBundleID && [ident containsString:g_hostedBundleID] && block) {
        %orig(^(UIMutableApplicationSceneSettings *settings) {
            block(settings);
            if ([settings respondsToSelector:@selector(setBackgrounded:)]) settings.backgrounded = NO;
            if ([settings respondsToSelector:@selector(setSuspended:)]) settings.suspended = NO;
            if ([settings respondsToSelector:@selector(setForeground:)]) settings.foreground = YES;
            if ([settings respondsToSelector:@selector(setOccluded:)]) settings.occluded = NO;
            if ([settings respondsToSelector:@selector(setDeactivationReasons:)]) settings.deactivationReasons = 0;
        });
        return;
    }
    %orig(block);
}

%end

%end // SpringBoardHooks

// ============================================================================
// 分组二：App 侧 Hooks（保留原版多场景自定义 Scene 兜底支持；当前 plist 仅注入 SpringBoard）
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
        HFReloadPreferences();
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            NULL,
            HFPrefsChangedCallback,
            CFSTR("com.lf.hyperfloat/prefsChanged"),
            NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately
        );
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            NULL,
            HFOpenTestWindowCallback,
            CFSTR("com.lf.hyperfloat/openTestWindow"),
            NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately
        );
        HFLog(@"Loaded in SpringBoard (iOS %@)", [UIDevice currentDevice].systemVersion);
        %init(SpringBoardHooks);
    } else {
        %init(AppHooks);
    }
}
