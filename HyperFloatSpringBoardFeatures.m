#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import "HyperFloatCommon.h"
#import "HyperWindowManager.h"

extern void HFFloatShortcutForBundleIdentifier(NSString *bundleID, BOOL maxWindow);

static id HFValueForKeySilently(id object, NSString *key) {
    if (!object || !key.length) return nil;
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSString *HFStringValue(id object) {
    return [object isKindOfClass:[NSString class]] ? object : nil;
}

static NSString *HFDisplayIdentifierFromObject(id object) {
    for (NSString *key in @[@"displayIdentifier", @"bundleIdentifier", @"identifier"]) {
        NSString *value = HFStringValue(HFValueForKeySilently(object, key));
        if (value.length && [value rangeOfString:@"."].location != NSNotFound) {
            return value;
        }
    }
    return nil;
}

static NSString *HFBundleIdentifierFromAppLayout(id appLayout) {
    if (!appLayout) return nil;

    NSArray *items = nil;
    @try {
        id allItems = [appLayout respondsToSelector:@selector(allItems)] ? [appLayout performSelector:@selector(allItems)] : nil;
        if ([allItems isKindOfClass:[NSArray class]]) items = allItems;
    } @catch (__unused NSException *exception) {}

    if (items.count) {
        for (id item in items) {
            NSString *bid = HFDisplayIdentifierFromObject(item);
            if (bid.length) return bid;
        }
    }

    id roleMap = HFValueForKeySilently(appLayout, @"rolesToLayoutItemsMap");
    if ([roleMap isKindOfClass:[NSDictionary class]]) {
        NSArray *preferredKeys = @[@1, @2, @0, @"1", @"2", @"0"];
        for (id key in preferredKeys) {
            id item = roleMap[key];
            NSString *bid = HFDisplayIdentifierFromObject(item);
            if (bid.length) return bid;
        }
        for (id item in [roleMap allValues]) {
            NSString *bid = HFDisplayIdentifierFromObject(item);
            if (bid.length) return bid;
        }
    }

    for (NSString *key in @[@"primaryDisplayItem", @"displayItem", @"item"]) {
        id item = HFValueForKeySilently(appLayout, key);
        NSString *bid = HFDisplayIdentifierFromObject(item);
        if (bid.length) return bid;
    }

    return HFDisplayIdentifierFromObject(appLayout);
}

static NSString *HFBundleIdentifierFromCard(UIView *card) {
    if (!card) return nil;

    UIView *cursor = card;
    for (NSInteger depth = 0; cursor && depth < 8; depth++, cursor = cursor.superview) {
        for (NSString *layoutKey in @[@"appLayout", @"_appLayout", @"displayLayout"]) {
            id layout = HFValueForKeySilently(cursor, layoutKey);
            NSString *bid = HFBundleIdentifierFromAppLayout(layout);
            if (bid.length) return bid;
        }

        for (NSString *key in @[@"displayItem", @"_displayItem", @"item", @"_item"]) {
            NSString *bid = HFDisplayIdentifierFromObject(HFValueForKeySilently(cursor, key));
            if (bid.length) return bid;
        }
    }

    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:card];
    for (NSInteger depth = 0; pending.count && depth < 3; depth++) {
        NSArray<UIView *> *current = [pending copy];
        [pending removeAllObjects];
        for (UIView *view in current) {
            id layout = HFValueForKeySilently(view, @"appLayout");
            NSString *bid = HFBundleIdentifierFromAppLayout(layout);
            if (bid.length) return bid;
            [pending addObjectsFromArray:view.subviews];
        }
    }
    return nil;
}

static SBApplication *HFApplicationForBundleIdentifier(NSString *bundleID) {
    if (!bundleID.length) return nil;
    Class cls = NSClassFromString(@"SBApplicationController");
    if (!cls || ![cls respondsToSelector:@selector(sharedInstance)]) return nil;
    id controller = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
    if (!controller || ![controller respondsToSelector:@selector(applicationWithBundleIdentifier:)]) return nil;
    return ((SBApplication *(*)(id, SEL, id))objc_msgSend)(controller, @selector(applicationWithBundleIdentifier:), bundleID);
}

// 安全退出多任务视图回到桌面：使用 iOS 15/16 原生 Switcher Coordinator / MainWorkspace 回主屏接口，绝不隐藏任何系统 UIWindow
static void HFDismissSystemAppSwitcherSafely(UIWindow *switcherWindow) {
    (void)switcherWindow;
    void (^work)(void) = ^{
        // 1. 最稳妥的 iOS 15/16 原生方式：通过 SBMainWorkspace 发起一次切换到 SBHomeScreenEntity 的标准过渡
        Class wsClass = NSClassFromString(@"SBMainWorkspace");
        Class homeEntityClass = NSClassFromString(@"SBHomeScreenEntity");
        if (wsClass && homeEntityClass && [wsClass respondsToSelector:@selector(sharedInstance)]) {
            id ws = ((id (*)(id, SEL))objc_msgSend)(wsClass, @selector(sharedInstance));
            SEL reqSel = NSSelectorFromString(@"requestTransitionWithOptions:builder:validator:");
            if (ws && [ws respondsToSelector:reqSel]) {
                @try {
                    id homeEntity = [[homeEntityClass alloc] init];
                    void (^builder)(id) = ^(id request) {
                        SEL modSel = NSSelectorFromString(@"modifyApplicationContext:");
                        if ([request respondsToSelector:modSel]) {
                            void (^ctxBlock)(id) = ^(id ctx) {
                                SEL setActSel = NSSelectorFromString(@"setActivatingEntity:");
                                if ([ctx respondsToSelector:setActSel]) {
                                    ((void (*)(id, SEL, id))objc_msgSend)(ctx, setActSel, homeEntity);
                                }
                            };
                            ((void (*)(id, SEL, id))objc_msgSend)(request, modSel, ctxBlock);
                        }
                    };
                    BOOL (^validator)(id) = ^BOOL(id request) {
                        (void)request;
                        return YES;
                    };
                    BOOL ok = ((BOOL (*)(id, SEL, NSUInteger, id, id))objc_msgSend)(ws, reqSel, 0, builder, validator);
                    HFLog(@"[SwitcherDismiss] SBMainWorkspace -> SBHomeScreenEntity ok=%d", ok);
                    if (ok) return;
                } @catch (NSException *e) {
                    HFLog(@"[SwitcherDismiss] SBMainWorkspace exception: %@", e);
                }
            }
        }

        // 2. 备选：SBMainSwitcherControllerCoordinator toggleSwitcherNoninteractively（系统辅助触控同款）
        Class coordClass = NSClassFromString(@"SBMainSwitcherControllerCoordinator");
        if (coordClass) {
            id coord = nil;
            if ([coordClass respondsToSelector:@selector(sharedInstance)]) {
                coord = ((id (*)(id, SEL))objc_msgSend)(coordClass, @selector(sharedInstance));
            } else if ([coordClass respondsToSelector:NSSelectorFromString(@"sharedInstanceIfExists")]) {
                coord = ((id (*)(id, SEL))objc_msgSend)(coordClass, NSSelectorFromString(@"sharedInstanceIfExists"));
            }
            SEL toggleSel = NSSelectorFromString(@"toggleSwitcherNoninteractively");
            if (coord && [coord respondsToSelector:toggleSel]) {
                @try {
                    ((void (*)(id, SEL))objc_msgSend)(coord, toggleSel);
                    HFLog(@"[SwitcherDismiss] SBMainSwitcherControllerCoordinator toggleSwitcherNoninteractively");
                    return;
                } @catch (__unused NSException *e) {}
            }
        }

        // 3. 兜底：SBUIController handleHomeButtonSinglePressUp
        Class uiControllerClass = NSClassFromString(@"SBUIController");
        if (uiControllerClass && [uiControllerClass respondsToSelector:@selector(sharedInstance)]) {
            id controller = ((id (*)(id, SEL))objc_msgSend)(uiControllerClass, @selector(sharedInstance));
            SEL homeUpSel = NSSelectorFromString(@"handleHomeButtonSinglePressUp");
            if (controller && [controller respondsToSelector:homeUpSel]) {
                @try {
                    ((BOOL (*)(id, SEL))objc_msgSend)(controller, homeUpSel);
                } @catch (__unused NSException *e) {}
            }
        }
    };
    if ([NSThread isMainThread]) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

static BOOL HFApplicationHasLiveProcess(SBApplication *app) {
    if (!app) return NO;
    SEL pidSEL = NSSelectorFromString(@"pid");
    if (![app respondsToSelector:pidSEL]) return NO;
    int pid = ((int (*)(id, SEL))objc_msgSend)(app, pidSEL);
    return pid > 0;
}

static void HFForceCreateMainSceneForApp(SBApplication *app) {
    if (!app) return;
    @try {
        if ([app respondsToSelector:@selector(mainSceneHandle)]) {
            id handle = [app mainSceneHandle];
            if (handle) {
                if ([handle respondsToSelector:@selector(_createSceneIfNeeded)]) {
                    ((void (*)(id, SEL))objc_msgSend)(handle, @selector(_createSceneIfNeeded));
                }
                if ([handle respondsToSelector:@selector(_activateSceneIfNeeded)]) {
                    ((void (*)(id, SEL))objc_msgSend)(handle, @selector(_activateSceneIfNeeded));
                }
                if ([handle respondsToSelector:@selector(scene)]) {
                    FBScene *scene = ((FBScene *(*)(id, SEL))objc_msgSend)(handle, @selector(scene));
                    if (scene && [scene respondsToSelector:@selector(updateSettingsWithBlock:)]) {
                        [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                            HFSanitizeHostedSceneSettings(settings, scene.identifier);
                        }];
                    }
                }
            }
        }
    } @catch (__unused NSException *e) {}
}

static void HFWakeApplicationWithoutForegrounding(SBApplication *app) {
    if (!app) return;
    NSString *bundleID = HFStringValue(HFValueForKeySilently(app, @"bundleIdentifier"));
    if (!bundleID.length || HFApplicationHasLiveProcess(app)) return;

    UIApplication *springBoard = [UIApplication sharedApplication];
    SEL launchSEL = @selector(launchApplicationWithIdentifier:suspended:);
    if ([springBoard respondsToSelector:launchSEL]) {
        ((void (*)(id, SEL, NSString *, BOOL))objc_msgSend)(springBoard, launchSEL, bundleID, YES);
    }
    Class processManagerClass = NSClassFromString(@"FBProcessManager");
    if (processManagerClass && [processManagerClass respondsToSelector:@selector(sharedInstance)]) {
        id manager = ((id (*)(id, SEL))objc_msgSend)(processManagerClass, @selector(sharedInstance));
        SEL createSEL = NSSelectorFromString(@"createApplicationProcessForBundleID:");
        if ([manager respondsToSelector:createSEL]) {
            @try {
                ((void (*)(id, SEL, NSString *))objc_msgSend)(manager, createSEL, bundleID);
            } @catch (__unused NSException *exception) {}
        }
    }
}

static void HFOpenFloatingNowFromRect(SBApplication *app, BOOL maxWindow, CGRect fromRect) {
    if (!app) return;
    HyperWindowManager *manager = [HyperWindowManager sharedManager];
    if (!CGRectIsEmpty(fromRect)) {
        [manager showWindowForApp:app maxWindow:maxWindow fromRect:fromRect];
    } else if (maxWindow) {
        [manager showMaxWindowForApp:app];
    } else {
        [manager showMiniWindowForApp:app];
    }
}

static void HFFloatShortcutAttemptFromRect(NSString *bundleID, BOOL maxWindow, CGRect fromRect, NSInteger attempt) {
    if (!bundleID.length) return;
    SBApplication *app = HFApplicationForBundleIdentifier(bundleID);
    if (!app) return;

    // 进程已存活时零延迟直接弹窗（由 HyperFloatingViewController 自身高速异步拉取 Scene，不再阻塞等待）
    if (HFApplicationHasLiveProcess(app) || attempt >= 3) {
        HFForceCreateMainSceneForApp(app);
        HFOpenFloatingNowFromRect(app, maxWindow, fromRect);
        return;
    }

    HFWakeApplicationWithoutForegrounding(app);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        HFFloatShortcutAttemptFromRect(bundleID, maxWindow, fromRect, attempt + 1);
    });
}

void HFFloatShortcutForBundleIdentifierFromRect(NSString *bundleID, BOOL maxWindow, CGRect fromRect) {
    if (!bundleID.length) return;

    SBApplication *app = HFApplicationForBundleIdentifier(bundleID);
    if (!app) return;

    if ([[HyperWindowManager sharedManager] isHostingBundleID:bundleID] || HFApplicationHasLiveProcess(app)) {
        HFForceCreateMainSceneForApp(app);
        HFOpenFloatingNowFromRect(app, maxWindow, fromRect);
        return;
    }

    HFWakeApplicationWithoutForegrounding(app);
    HFFloatShortcutAttemptFromRect(bundleID, maxWindow, fromRect, 0);
}

void HFFloatShortcutForBundleIdentifier(NSString *bundleID, BOOL maxWindow) {
    HFFloatShortcutForBundleIdentifierFromRect(bundleID, maxWindow, CGRectZero);
}

// ============================================================================
// 多任务卡片长按浮窗菜单（直接接入 HyperWindowManager，无卡死风险）
// ============================================================================

static const void *kHFCardLongPressTargetKey = &kHFCardLongPressTargetKey;
static const void *kHFCardLongPressGestureKey = &kHFCardLongPressGestureKey;

@interface HFAppSwitcherMenuController : NSObject
@property (nonatomic, weak) UIView *selectedCard;
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, strong) UIControl *dismissOverlay;
@property (nonatomic, strong) UIVisualEffectView *menuPill;
+ (instancetype)sharedController;
- (void)presentForCard:(UIView *)card bundleID:(NSString *)bundleID atPointInWindow:(CGPoint)pointInWindow;
- (void)dismiss;
@end

@implementation HFAppSwitcherMenuController

+ (instancetype)sharedController {
    static HFAppSwitcherMenuController *controller;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        controller = [[self alloc] init];
    });
    return controller;
}

- (UIButton *)_iconButtonWithSymbol:(NSString *)symbol action:(SEL)action accessibilityLabel:(NSString *)label scale:(CGFloat)scale {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:(25.0 * scale) weight:UIImageSymbolWeightMedium];
    UIImage *img = [UIImage systemImageNamed:symbol withConfiguration:cfg];
    [btn setImage:img forState:UIControlStateNormal];
    btn.tintColor = UIColor.labelColor;
    btn.accessibilityLabel = label;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)dismiss {
    UIControl *overlay = self.dismissOverlay;
    UIVisualEffectView *pill = self.menuPill;
    self.dismissOverlay = nil;
    self.menuPill = nil;
    self.selectedCard = nil;
    self.bundleID = nil;

    if (!overlay) return;
    overlay.userInteractionEnabled = NO;
    [UIView animateWithDuration:0.16 animations:^{
        pill.alpha = 0.0;
        pill.transform = CGAffineTransformMakeScale(0.85, 0.85);
    } completion:^(__unused BOOL finished) {
        [overlay removeFromSuperview];
    }];
}

- (void)outsideTapped:(id)sender {
    (void)sender;
    [self dismiss];
}

- (void)_openFloatingWithMax:(BOOL)isMax {
    NSString *bid = [self.bundleID copy];
    UIWindow *switcherWin = self.selectedCard.window;
    [self dismiss];
    if (!bid.length) return;

    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [feedback impactOccurred];

    // 先安全退出多任务页面，再直接通过 HyperWindowManager 弹出大窗/小窗
    HFDismissSystemAppSwitcherSafely(switcherWin);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.22 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        HFFloatShortcutForBundleIdentifier(bid, isMax);
    });
}

- (void)maxTapped:(id)sender {
    (void)sender;
    [self _openFloatingWithMax:YES];
}

- (void)miniTapped:(id)sender {
    (void)sender;
    [self _openFloatingWithMax:NO];
}

- (void)killCardTapGestures:(UIView *)card {
    if (!card) return;
    UIGestureRecognizer *ownGesture = objc_getAssociatedObject(card, kHFCardLongPressGestureKey);
    // 仅重置卡片自身的点击手势，绝不触碰外层 FluidSwitcher 的 UIScrollView/UIPan 手势，避免第一张卡片聚焦偏移到第二张
    for (UIGestureRecognizer *gr in [card.gestureRecognizers copy]) {
        if (!gr || gr == ownGesture) continue;
        if ([gr isKindOfClass:[UIPanGestureRecognizer class]]) continue;
        if (gr.state == UIGestureRecognizerStatePossible ||
            gr.state == UIGestureRecognizerStateBegan ||
            gr.state == UIGestureRecognizerStateChanged) {
            gr.enabled = NO;
            gr.enabled = YES;
        }
    }
}

- (void)presentForCard:(UIView *)card bundleID:(NSString *)bundleID atPointInWindow:(CGPoint)pointInWindow {
    if (!card || !bundleID.length || !card.window) return;
    [self dismiss];
    [self killCardTapGestures:card];

    self.selectedCard = card;
    self.bundleID = bundleID;

    UIWindow *win = card.window;
    UIControl *overlay = [[UIControl alloc] initWithFrame:win.bounds];
    overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    overlay.backgroundColor = [UIColor clearColor];
    [overlay addTarget:self action:@selector(outsideTapped:) forControlEvents:UIControlEventTouchUpInside];
    [win addSubview:overlay];
    self.dismissOverlay = overlay;

    // 横向大矩形毛玻璃弹窗（默认 192×72，按多任务长按图标大小设置 25%~200% 等比缩放）
    CGFloat scale = MAX(0.25, MIN(2.0, g_switcherIconScale / 100.0));
    CGFloat pillW = round(192.0 * scale);
    CGFloat pillH = round(72.0 * scale);
    CGFloat x = pointInWindow.x - pillW * 0.5;
    CGFloat y = pointInWindow.y - pillH * 0.5;
    x = MAX(14.0, MIN(x, win.bounds.size.width - pillW - 14.0));
    y = MAX(64.0, MIN(y, win.bounds.size.height - pillH - 36.0));

    UIVisualEffectView *pill = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial]];
    pill.frame = CGRectMake(x, y, pillW, pillH);
    pill.layer.cornerRadius = 20.0 * scale;
    pill.layer.masksToBounds = YES;
    pill.layer.borderWidth = 0.5;
    pill.layer.borderColor = [[UIColor labelColor] colorWithAlphaComponent:0.16].CGColor;

    CGFloat halfW = pillW * 0.5;
    UIButton *maxBtn = [self _iconButtonWithSymbol:@"arrow.up.left.and.arrow.down.right" action:@selector(maxTapped:) accessibilityLabel:@"大窗" scale:scale];
    maxBtn.frame = CGRectMake(0.0, 0.0, halfW, pillH);

    UIButton *miniBtn = [self _iconButtonWithSymbol:@"pip.enter" action:@selector(miniTapped:) accessibilityLabel:@"小窗" scale:scale];
    miniBtn.frame = CGRectMake(halfW, 0.0, halfW, pillH);

    CGFloat sepW = 1.0 / [UIScreen mainScreen].scale;
    CGFloat sepInset = 14.0 * scale;
    UIView *divider = [[UIView alloc] initWithFrame:CGRectMake(halfW - sepW * 0.5, sepInset, sepW, MAX(4.0, pillH - sepInset * 2.0))];
    divider.backgroundColor = [UIColor separatorColor];
    divider.userInteractionEnabled = NO;

    [pill.contentView addSubview:maxBtn];
    [pill.contentView addSubview:miniBtn];
    [pill.contentView addSubview:divider];

    pill.alpha = 0.0;
    pill.transform = CGAffineTransformMakeScale(0.80, 0.80);
    [overlay addSubview:pill];
    self.menuPill = pill;

    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [haptic impactOccurred];

    [UIView animateWithDuration:0.24
                          delay:0.0
         usingSpringWithDamping:0.80
          initialSpringVelocity:0.4
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction)
                     animations:^{
        pill.alpha = 1.0;
        pill.transform = CGAffineTransformIdentity;
    } completion:nil];
}

@end

BOOL HFIsSwitcherMenuActive(void) {
    return [HFAppSwitcherMenuController sharedController].dismissOverlay != nil;
}

@interface HFCardLongPressTarget : NSObject
@property (nonatomic, weak) UIView *card;
- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture;
@end

@implementation HFCardLongPressTarget
- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (!g_switcherLongPressEnabled) return;
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    UIView *card = self.card;
    if (!card || !card.window) return;

    NSString *bundleID = HFBundleIdentifierFromCard(card);
    if (!bundleID.length || [bundleID isEqualToString:@"com.apple.springboard"]) return;

    CGPoint ptInWin = [gesture locationInView:card.window];
    [[HFAppSwitcherMenuController sharedController] presentForCard:card bundleID:bundleID atPointInWindow:ptInWin];
}
@end

static void HFInstallLongPressIfNeeded(UIView *card) {
    if (!card || ![card isKindOfClass:[UIView class]]) return;
    if (objc_getAssociatedObject(card, kHFCardLongPressTargetKey)) return;

    HFCardLongPressTarget *target = [[HFCardLongPressTarget alloc] init];
    target.card = card;
    UILongPressGestureRecognizer *gesture = [[UILongPressGestureRecognizer alloc] initWithTarget:target action:@selector(handleLongPress:)];
    gesture.minimumPressDuration = 0.50;
    gesture.allowableMovement = 12.0;
    gesture.cancelsTouchesInView = YES;
    [card addGestureRecognizer:gesture];

    objc_setAssociatedObject(card, kHFCardLongPressTargetKey, target, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(card, kHFCardLongPressGestureKey, gesture, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void HFDidMoveSwitcherCardToWindow(id rawCard) {
    UIView *card = [rawCard isKindOfClass:[UIView class]] ? (UIView *)rawCard : nil;
    if (!card) return;
    if (card.window) {
        dispatch_async(dispatch_get_main_queue(), ^{
            HFInstallLongPressIfNeeded(card);
        });
    } else if ([[HFAppSwitcherMenuController sharedController] selectedCard] == card) {
        [[HFAppSwitcherMenuController sharedController] dismiss];
    }
}
