#import "HyperSidebarManager.h"
#import "HyperWindowManager.h"
#import "HyperFloatCommon.h"
#import <objc/message.h>

// ============================================================================
// 辅助工具：应用查询、自定义图标加载与持久化
// ============================================================================

static inline void HFSidebarSetLayerHitTestsAsOpaque(CALayer *layer, BOOL opaqueHit) {
    if (!layer) return;
    static SEL sel = nil;
    static BOOL supported = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sel = NSSelectorFromString(@"setHitTestsAsOpaque:");
        supported = [CALayer instancesRespondToSelector:sel];
    });
    if (supported) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(layer, sel, opaqueHit);
    }
}

static SBApplication *HFSidebarApplicationForBundleID(NSString *bundleID) {
    if (!bundleID.length) return nil;
    Class cls = NSClassFromString(@"SBApplicationController");
    if (!cls || ![cls respondsToSelector:@selector(sharedInstance)]) return nil;
    id ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
    if (!ctrl || ![ctrl respondsToSelector:@selector(applicationWithBundleIdentifier:)]) return nil;
    return ((SBApplication *(*)(id, SEL, id))objc_msgSend)(ctrl, @selector(applicationWithBundleIdentifier:), bundleID);
}

static UIImage *HFSidebarIconForBundleID(NSString *bundleID) {
    if (!bundleID.length) return nil;
    NSString *customFile = g_sidebarCustomIcons[bundleID];
    if ([customFile isKindOfClass:[NSString class]] && customFile.length > 0) {
        NSString *fullPath = [HFSidebarCustomIconsDirectoryPath() stringByAppendingPathComponent:customFile];
        UIImage *img = [UIImage imageWithContentsOfFile:fullPath];
        if (img) return img;
    }
    if ([UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) {
        UIImage *sysIcon = [UIImage _applicationIconImageForBundleIdentifier:bundleID format:2 scale:[UIScreen mainScreen].scale];
        if (sysIcon) return sysIcon;
    }
    return nil;
}

static NSArray<NSString *> *HFSidebarResolvedAppBundleIDs(void) {
    if (g_sidebarApps.count > 0) {
        return g_sidebarApps;
    }
    // 首次未配置时自动提供常用已装系统应用作为默认展示，立即可体验
    NSArray<NSString *> *candidates = @[
        @"com.apple.mobilesafari",
        @"com.apple.MobileSMS",
        @"com.apple.mobilenotes",
        @"com.apple.Preferences",
        @"com.apple.mobileslideshow",
        @"com.apple.calculator",
        @"com.apple.mobilecal",
        @"com.apple.AppStore",
    ];
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    for (NSString *bid in candidates) {
        if (HFSidebarApplicationForBundleID(bid)) {
            [found addObject:bid];
        }
    }
    return found;
}

static void HFSidebarPersistPosition(BOOL isRight, CGFloat yRatio) {
    NSString *path = HFPreferencesPath();
    if (!path.length) return;
    NSMutableDictionary *dict = [[NSDictionary dictionaryWithContentsOfFile:path] mutableCopy] ?: [NSMutableDictionary dictionary];
    dict[HF_KEY_SIDEBAR_IS_RIGHT] = @(isRight);
    dict[HF_KEY_SIDEBAR_Y_RATIO] = @(yRatio);
    NSString *dir = [path stringByDeletingLastPathComponent];
    if (dir.length) {
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    [dict writeToFile:path atomically:YES];
}

static BOOL HFSidebarValidOrientation(UIInterfaceOrientation orientation) {
    return orientation == UIInterfaceOrientationPortrait ||
           orientation == UIInterfaceOrientationPortraitUpsideDown ||
           orientation == UIInterfaceOrientationLandscapeLeft ||
           orientation == UIInterfaceOrientationLandscapeRight;
}

static CGFloat HFSidebarRotationAngle(UIInterfaceOrientation orientation) {
    switch (orientation) {
        case UIInterfaceOrientationLandscapeRight: return (CGFloat)M_PI_2;
        case UIInterfaceOrientationLandscapeLeft:  return (CGFloat)(-M_PI_2);
        case UIInterfaceOrientationPortraitUpsideDown: return (CGFloat)M_PI;
        case UIInterfaceOrientationPortrait:
        default: return 0.0;
    }
}

// ============================================================================
// 侧边栏专用顶层窗口（层级高于所有浮窗，空闲态仅命中边缘触发热区）
// ============================================================================

@class HyperSidebarViewController;

@interface HyperSidebarWindow : UIWindow
@property (nonatomic, weak) HyperSidebarViewController *sidebarVC;
@property (nonatomic, assign) UIInterfaceOrientation sidebarOrientation;
@property (nonatomic, assign) NSUInteger orientationGeneration;
- (void)ensureBoundToMainScene;
- (void)applyInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration force:(BOOL)force;
@end

@interface HyperSidebarViewController : UIViewController <UIGestureRecognizerDelegate>
@property (nonatomic, assign, readonly) BOOL isExpanded;
@property (nonatomic, assign, readonly) BOOL isDraggingIcon;
@property (nonatomic, strong, readonly) UIView *handleHitView;
@property (nonatomic, strong, readonly) UIView *panelShadowWrapper;
- (void)reloadAppearanceAndApps;
- (void)collapseAnimated:(BOOL)animated;
- (void)relayoutForCurrentBounds;
@end

@implementation HyperSidebarWindow

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        // 永远位于所有 HyperFloatingWindow (+500) 之上
        self.windowLevel = UIWindowLevelStatusBar + 900.0;
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.hidden = YES;
        self.sidebarOrientation = UIInterfaceOrientationPortrait;
    }
    return self;
}

- (BOOL)_canAffectStatusBarAppearance { return NO; }
- (BOOL)_shouldControlAutorotation { return NO; }
- (BOOL)_shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation {
    (void)orientation;
    return NO;
}
- (BOOL)_shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation
                              checkForDismissal:(BOOL)check
                             isRotationDisabled:(BOOL *)disabled {
    (void)orientation;
    (void)check;
    if (disabled) *disabled = YES;
    return NO;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.isHidden || self.alpha <= 0.01 || !g_sidebarEnabled) return nil;
    HyperSidebarViewController *vc = self.sidebarVC;
    if (!vc) return nil;

    if (vc.isDraggingIcon) {
        return [super hitTest:point withEvent:event];
    }

    if (vc.isExpanded) {
        UIView *panel = vc.panelShadowWrapper;
        if (panel && !panel.hidden) {
            CGPoint ptInPanel = [panel convertPoint:point fromView:self];
            if ([panel pointInside:ptInPanel withEvent:event]) {
                return [super hitTest:point withEvent:event];
            }
        }
        // 点击/触摸侧边栏外部任意区域（桌面、小窗内、全屏 App 内）：
        // 立刻收起侧边栏，同时返回 nil 彻底放行触摸事件，绝不阻拦小窗拖动或 App 正常操作
        [vc collapseAnimated:YES];
        return nil;
    }

    UIView *hitZone = vc.handleHitView;
    if (hitZone && !hitZone.hidden && hitZone.alpha > 0.01) {
        CGPoint pt = [hitZone convertPoint:point fromView:self];
        if ([hitZone pointInside:pt withEvent:event]) {
            return hitZone;
        }
    }
    return nil;
}

- (CGSize)_portraitScreenSize {
    CGRect rawBounds = CGRectZero;
    if (@available(iOS 13.0, *)) {
        if (self.windowScene) {
            rawBounds = self.windowScene.coordinateSpace.bounds;
        }
    }
    if (CGRectIsEmpty(rawBounds)) {
        rawBounds = [UIScreen mainScreen].bounds;
    }
    return CGSizeMake(MIN(CGRectGetWidth(rawBounds), CGRectGetHeight(rawBounds)),
                      MAX(CGRectGetWidth(rawBounds), CGRectGetHeight(rawBounds)));
}

- (void)_applyTransformAndBoundsForOrientation:(UIInterfaceOrientation)orientation {
    CGSize portraitSize = [self _portraitScreenSize];
    BOOL isLandscape = UIInterfaceOrientationIsLandscape(orientation);
    CGRect targetBounds = isLandscape
        ? CGRectMake(0.0, 0.0, portraitSize.height, portraitSize.width)
        : CGRectMake(0.0, 0.0, portraitSize.width, portraitSize.height);

    UIInterfaceOrientation winIntOri = UIInterfaceOrientationPortrait;
    if ([self respondsToSelector:@selector(interfaceOrientation)]) {
        NSInteger raw = ((NSInteger (*)(id, SEL))objc_msgSend)(self, @selector(interfaceOrientation));
        if (HFSidebarValidOrientation((UIInterfaceOrientation)raw)) {
            winIntOri = (UIInterfaceOrientation)raw;
        }
    }
    BOOL isWinIntLandscape = UIInterfaceOrientationIsLandscape(winIntOri);
    CGPoint targetCenter = isWinIntLandscape
        ? CGPointMake(portraitSize.height * 0.5, portraitSize.width * 0.5)
        : CGPointMake(portraitSize.width * 0.5, portraitSize.height * 0.5);
    CGFloat deltaAngle = HFSidebarRotationAngle(orientation) - HFSidebarRotationAngle(winIntOri);

    self.center = targetCenter;
    self.bounds = targetBounds;
    self.transform = CGAffineTransformMakeRotation(deltaAngle);
    if (self.rootViewController.isViewLoaded) {
        self.rootViewController.view.frame = targetBounds;
    }
}

- (void)ensureBoundToMainScene {
    if (@available(iOS 13.0, *)) {
        UIWindowScene *best = nil;
        UIWindowScene *fallback = nil;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            NSString *identifier = ws.session.persistentIdentifier ?: @"";
            NSString *role = ws.session.role ?: @"";
            NSString *cls = NSStringFromClass(ws.class);
            NSString *lower = [[identifier stringByAppendingFormat:@" %@ %@", role, cls] lowercaseString];
            if ([lower containsString:@"systemaperture"] || [lower containsString:@"keyboard"]) continue;
            if ([lower containsString:@"springboard"]) { best = ws; break; }
            if ([cls isEqualToString:@"SBWindowScene"] && !best) best = ws;
            if (ws.activationState == UISceneActivationStateForegroundActive && !fallback) fallback = ws;
        }
        UIWindowScene *scene = best ?: fallback;
        if (scene && self.windowScene != scene) {
            self.windowScene = scene;
        }
    }
    [self _applyTransformAndBoundsForOrientation:self.sidebarOrientation];
}

- (void)applyInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration force:(BOOL)force {
    if (!HFSidebarValidOrientation(orientation)) return;
    if (!force && self.sidebarOrientation == orientation) {
        [self _applyTransformAndBoundsForOrientation:orientation];
        return;
    }
    self.sidebarOrientation = orientation;
    NSUInteger generation = ++self.orientationGeneration;

    void (^apply)(void) = ^{
        [self _applyTransformAndBoundsForOrientation:orientation];
        [self.sidebarVC relayoutForCurrentBounds];
    };

    UIView *contentView = self.rootViewController.view;
    if (duration > 0.01 && !self.isHidden && contentView) {
        NSTimeInterval fadeOutDuration = MAX(0.08, MIN(0.12, duration * 0.35));
        NSTimeInterval fadeInDelay = MAX(0.0, duration * 0.65 - fadeOutDuration);
        NSTimeInterval fadeInDuration = 0.16;

        __weak typeof(self) weakSelf = self;
        void (^switchAndFadeIn)(void) = ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.orientationGeneration != generation) return;

            // 在完全不可见时瞬间切换到新方向与新位置，避免侧边条随屏幕旋转飞移
            [UIView performWithoutAnimation:^{
                [strongSelf _applyTransformAndBoundsForOrientation:orientation];
                [strongSelf.sidebarVC relayoutForCurrentBounds];
                strongSelf.rootViewController.view.alpha = 0.0;
            }];

            [UIView animateWithDuration:fadeInDuration
                                  delay:fadeInDelay
                                options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction)
                             animations:^{
                strongSelf.rootViewController.view.alpha = 1.0;
            } completion:^(BOOL finished) {
                (void)finished;
                __strong typeof(weakSelf) innerSelf = weakSelf;
                if (!innerSelf || innerSelf.orientationGeneration != generation) return;
                innerSelf.rootViewController.view.alpha = 1.0;
            }];
        };

        if (contentView.alpha <= 0.02) {
            switchAndFadeIn();
        } else {
            [UIView animateWithDuration:fadeOutDuration
                                  delay:0.0
                                options:(UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState)
                             animations:^{
                contentView.alpha = 0.0;
            } completion:^(BOOL finished) {
                (void)finished;
                switchAndFadeIn();
            }];
        }
    } else {
        [UIView performWithoutAnimation:^{
            apply();
            if (contentView) {
                contentView.alpha = 1.0;
            }
        }];
    }
}

@end

// ============================================================================
// 侧边栏主控制器：触发条 + 展开胶囊 + 边缘淡出滚动 + 点击起飞 + 长按拖出预览卡
// ============================================================================

@implementation HyperSidebarViewController {
    // 展开态全屏外区触控感知层（仅用 hitTestsAsOpaque 让 WindowServer 把 App 内/小窗内点击送到 hitTest，随后透传不阻拦）
    UIView *_outsideTouchSensorView;

    // 边缘触发条（热区 + 硬件级防截屏容器 + 视觉条 + 苹果官方 MTLumaDodgePillView 局部亮度采样器）
    UIView *_handleHitView;
    UITextField *_handleSecureField;
    UIView *_handleSecureCanvas;
    UIView *_handleVisualBar;
    UIView *_lumaPillSampler;
    NSInteger _detectedBarLuminance; // 0=未知, 1=暗背景(用白色), 2=亮背景(用黑色)
    UIPanGestureRecognizer *_handlePanGesture;
    UILongPressGestureRecognizer *_handleLongPressGesture;
    BOOL _handleArmedOpen;
    BOOL _isRepositioningHandle;
    BOOL _draftIsRight;
    CGFloat _draftYRatio;

    // 展开态毛玻璃胶囊
    UIView *_panelShadowWrapper;
    UIView *_panelClipView;
    UIVisualEffectView *_panelBlurView;
    UIView *_scrollMaskContainer;
    CAGradientLayer *_scrollFadeMask;
    UIScrollView *_iconScrollView;
    NSArray<NSString *> *_currentBundleIDs;
    NSMutableArray<UIView *> *_iconItemViews;

    // 灵动岛/刘海实时适配框覆盖层（纯展示、不拦截触控）
    UIView *_cutoutOverlayView;

    // 状态与动画代际防竞态
    BOOL _isExpanded;
    NSUInteger _animGeneration;

    // 长按拖出小窗预览卡
    BOOL _isDraggingIcon;
    BOOL _dragInPreviewMode;
    NSString *_dragBundleID;
    UIImage *_dragIconImage;
    __weak UIView *_dragSourceSlotView;
    UIView *_dragFloatingView;
    UIView *_dragPreviewCard;
    UIVisualEffectView *_dragPreviewBlurView;
    UIImageView *_dragCardIconView;

    UIImpactFeedbackGenerator *_lightHaptic;
    UIImpactFeedbackGenerator *_mediumHaptic;
}

- (BOOL)isExpanded { return _isExpanded; }
- (BOOL)isDraggingIcon { return _isDraggingIcon; }
- (UIView *)handleHitView { return _handleHitView; }
- (UIView *)panelShadowWrapper { return _panelShadowWrapper; }

// 禁止 UIKit 对 HyperSidebarWindow 做底层自动旋转，避免与手动 transform 叠加导致二次旋转和系统黑边旋转动画
- (BOOL)shouldAutorotate { return NO; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskPortrait; }
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation { return UIInterfaceOrientationPortrait; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    _iconItemViews = [NSMutableArray array];
    _lightHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    _mediumHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];

    // 0. 展开态全屏外区触控感知层（仅在展开时开启 hitTestsAsOpaque，确保在全屏 App / 小窗内部点击也能触发收起并透传触摸）
    _outsideTouchSensorView = [[UIView alloc] initWithFrame:self.view.bounds];
    _outsideTouchSensorView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _outsideTouchSensorView.backgroundColor = [UIColor clearColor];
    _outsideTouchSensorView.hidden = YES;
    HFSidebarSetLayerHitTestsAsOpaque(_outsideTouchSensorView.layer, NO);
    [self.view addSubview:_outsideTouchSensorView];

    // 1. 静息态边缘触发条热区 + 硬件防截屏视觉条（无阴影无边框，截图时 WindowServer 硬件级不截入，非隐藏）
    _handleHitView = [[UIView alloc] initWithFrame:CGRectZero];
    _handleHitView.backgroundColor = [UIColor clearColor];
    // 开启 hitTestsAsOpaque 确保在任何全屏 App 内边缘滑动都能 100% 稳定命中侧边条，避免被 App 返回手势抢走
    HFSidebarSetLayerHitTestsAsOpaque(_handleHitView.layer, YES);
    [self.view addSubview:_handleHitView];

    _handleSecureField = [[UITextField alloc] initWithFrame:CGRectZero];
    _handleSecureField.secureTextEntry = YES;
    _handleSecureField.userInteractionEnabled = NO;
    _handleSecureField.backgroundColor = [UIColor clearColor];
    _handleSecureField.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_handleHitView addSubview:_handleSecureField];

    UIView *secureCanvas = _handleSecureField.subviews.firstObject;
    if (secureCanvas) {
        secureCanvas.userInteractionEnabled = NO;
        secureCanvas.clipsToBounds = NO;
        secureCanvas.backgroundColor = [UIColor clearColor];
        secureCanvas.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _handleSecureCanvas = secureCanvas;
    }

    _handleVisualBar = [[UIView alloc] initWithFrame:CGRectZero];
    _handleVisualBar.userInteractionEnabled = NO;
    _handleVisualBar.backgroundColor = [UIColor whiteColor];
    if (_handleSecureCanvas) {
        [_handleSecureCanvas addSubview:_handleVisualBar];
    } else {
        [_handleHitView addSubview:_handleVisualBar];
    }

    [self _setupLumaDodgeSampler];

    _handlePanGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(_handleEdgePan:)];
    _handlePanGesture.delegate = self;
    [_handleHitView addGestureRecognizer:_handlePanGesture];

    _handleLongPressGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(_handleEdgeLongPress:)];
    // 严格区分“原地长按移动”与“横向拖拽呼出”：需原地按住 0.42s 且移动不超过 8pt 才激活调位
    _handleLongPressGesture.minimumPressDuration = 0.42;
    _handleLongPressGesture.allowableMovement = 8.0;
    _handleLongPressGesture.delegate = self;
    [_handleHitView addGestureRecognizer:_handleLongPressGesture];

    // 2. 展开态高通透毛玻璃胶囊（背景毛玻璃独立设置 0.80 透明度，前景图标保持 100% 清晰）
    _panelShadowWrapper = [[UIView alloc] initWithFrame:CGRectZero];
    _panelShadowWrapper.backgroundColor = [UIColor clearColor];
    _panelShadowWrapper.layer.shadowColor = [UIColor blackColor].CGColor;
    _panelShadowWrapper.layer.shadowOpacity = 0.18;
    _panelShadowWrapper.layer.shadowRadius = 16.0;
    _panelShadowWrapper.layer.shadowOffset = CGSizeMake(0, 6);
    _panelShadowWrapper.hidden = YES;
    _panelShadowWrapper.alpha = 0.0;
    [self.view addSubview:_panelShadowWrapper];

    _panelClipView = [[UIView alloc] initWithFrame:CGRectZero];
    _panelClipView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _panelClipView.backgroundColor = [UIColor clearColor];
    _panelClipView.clipsToBounds = YES;
    _panelClipView.layer.cornerCurve = kCACornerCurveContinuous;
    _panelClipView.layer.borderWidth = 0.6;
    [_panelShadowWrapper addSubview:_panelClipView];

    _panelBlurView = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    _panelBlurView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _panelBlurView.alpha = 1.0;
    [_panelClipView addSubview:_panelBlurView];

    // 上下边缘渐变淡出遮罩容器（位于毛玻璃之上，图标不受背景透明度影响）
    _scrollMaskContainer = [[UIView alloc] initWithFrame:CGRectZero];
    _scrollMaskContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _scrollMaskContainer.backgroundColor = [UIColor clearColor];
    [_panelClipView addSubview:_scrollMaskContainer];

    _scrollFadeMask = [CAGradientLayer layer];
    _scrollFadeMask.colors = @[
        (id)[UIColor clearColor].CGColor,
        (id)[UIColor blackColor].CGColor,
        (id)[UIColor blackColor].CGColor,
        (id)[UIColor clearColor].CGColor,
    ];
    _scrollFadeMask.startPoint = CGPointMake(0.5, 0.0);
    _scrollFadeMask.endPoint = CGPointMake(0.5, 1.0);
    _scrollMaskContainer.layer.mask = _scrollFadeMask;

    _iconScrollView = [[UIScrollView alloc] initWithFrame:CGRectZero];
    _iconScrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _iconScrollView.showsVerticalScrollIndicator = NO;
    _iconScrollView.showsHorizontalScrollIndicator = NO;
    _iconScrollView.alwaysBounceVertical = YES;
    _iconScrollView.delaysContentTouches = NO;
    if (@available(iOS 11.0, *)) {
        _iconScrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    }
    [_scrollMaskContainer addSubview:_iconScrollView];

    // 3. 灵动岛/刘海适配框实时预览层（纯视觉提示，完全透传触控）
    _cutoutOverlayView = [[UIView alloc] initWithFrame:CGRectZero];
    _cutoutOverlayView.userInteractionEnabled = NO;
    _cutoutOverlayView.backgroundColor = [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:0.28];
    _cutoutOverlayView.layer.borderColor = [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:0.92].CGColor;
    _cutoutOverlayView.layer.borderWidth = 2.0;
    _cutoutOverlayView.layer.cornerCurve = kCACornerCurveContinuous;
    _cutoutOverlayView.hidden = YES;
    [self.view addSubview:_cutoutOverlayView];

    [self _updateSidebarAppearance];
    [self reloadAppearanceAndApps];
}

- (void)_setupLumaDodgeSampler {
    Class pillCls = NSClassFromString(@"MTLumaDodgePillView");
    if (!pillCls) return;
    id settings = nil;
    Class domainCls = NSClassFromString(@"MTLumaDodgePillDomain");
    SEL rootSel = NSSelectorFromString(@"rootSettings");
    if (domainCls && [domainCls respondsToSelector:rootSel]) {
        settings = ((id (*)(id, SEL))objc_msgSend)(domainCls, rootSel);
    }
    UIView *pill = nil;
    SEL initSettingsSel = NSSelectorFromString(@"initWithFrame:settings:");
    if (settings && [pillCls instancesRespondToSelector:initSettingsSel]) {
        pill = ((id (*)(id, SEL, CGRect, id))objc_msgSend)([pillCls alloc], initSettingsSel, CGRectMake(0, 0, 4, 96), settings);
    } else {
        pill = [[pillCls alloc] initWithFrame:CGRectMake(0, 0, 4, 96)];
    }
    if (!pill) return;
    pill.userInteractionEnabled = NO;
    // 严格 clipsToBounds 裁剪在触发条 4pt 范围内（防止系统横向小白条探出形成旁边残影），
    // 并以 alpha=0.01 保持 WindowServer CABackdropLayer 实时局部亮度采样 100% 生效
    pill.clipsToBounds = YES;
    pill.alpha = 0.01;
    SEL setStyleSel = NSSelectorFromString(@"setStyle:");
    if ([pill respondsToSelector:setStyleSel]) {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(pill, setStyleSel, 3);
    }
    // 兼容苹果 MaterialKit 原始拼写 (Lumninance) 与修正拼写 (Luminance)
    SEL obsTypoSel = NSSelectorFromString(@"setBackgroundLumninanceObserver:");
    SEL obsCleanSel = NSSelectorFromString(@"setBackgroundLuminanceObserver:");
    if ([pill respondsToSelector:obsTypoSel]) {
        ((void (*)(id, SEL, id))objc_msgSend)(pill, obsTypoSel, self);
    } else if ([pill respondsToSelector:obsCleanSel]) {
        ((void (*)(id, SEL, id))objc_msgSend)(pill, obsCleanSel, self);
    }
    _lumaPillSampler = pill;
    [_handleHitView insertSubview:pill atIndex:0];
}

- (void)lumaDodgePillDidDetectBackgroundLuminanceChange:(id)pill {
    SEL lumaSel = NSSelectorFromString(@"backgroundLuminance");
    if (!pill || ![pill respondsToSelector:lumaSel]) return;
    NSInteger luma = ((NSInteger (*)(id, SEL))objc_msgSend)(pill, lumaSel);
    _detectedBarLuminance = luma;
    [self _updateHandleBarColorAnimated:YES];
}

- (void)_updateHandleBarColorAnimated:(BOOL)animated {
    BOOL useLightBar;
    if (_detectedBarLuminance == 1) {
        useLightBar = YES;  // 局部背景偏暗 -> 用半透明白色
    } else if (_detectedBarLuminance == 2) {
        useLightBar = NO;   // 局部背景偏亮 -> 用半透明深黑色
    } else {
        useLightBar = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    }
    UIColor *targetColor = useLightBar ? [UIColor whiteColor] : [UIColor blackColor];
    if (animated) {
        [UIView animateWithDuration:0.22 delay:0 options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState) animations:^{
            self->_handleVisualBar.backgroundColor = targetColor;
        } completion:nil];
    } else {
        _handleVisualBar.backgroundColor = targetColor;
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (@available(iOS 13.0, *)) {
        if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
            [self _updateSidebarAppearance];
            [self _updateHandleBarColorAnimated:YES];
        }
    }
}

- (void)_updateSidebarAppearance {
    BOOL isDark = NO;
    if (g_sidebarAppearanceMode == 1) {
        isDark = NO;
        _panelBlurView.effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialLight];
    } else if (g_sidebarAppearanceMode == 2) {
        isDark = YES;
        _panelBlurView.effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark];
    } else {
        isDark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
        _panelBlurView.effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
    }
    _panelBlurView.alpha = 1.0;
    // 实时更新 CALayer 描边颜色，确保深浅色切换时描边同步变色
    _panelClipView.layer.borderColor = isDark
        ? [UIColor colorWithWhite:0.35 alpha:0.42].CGColor
        : [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
    _panelShadowWrapper.layer.shadowOpacity = isDark ? 0.32f : 0.18f;
    [self _updateHandleBarColorAnimated:NO];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!_isRepositioningHandle && !_isDraggingIcon) {
        [self relayoutForCurrentBounds];
    }
}

#pragma mark - 几何布局计算与灵动岛/刘海横屏避让

- (UIInterfaceOrientation)_currentSidebarOrientation {
    if ([self.view.window isKindOfClass:[HyperSidebarWindow class]]) {
        UIInterfaceOrientation winOri = ((HyperSidebarWindow *)self.view.window).sidebarOrientation;
        if (HFSidebarValidOrientation(winOri)) return winOri;
    }
    if (HFSidebarValidOrientation(g_hfActiveOrientation)) {
        return g_hfActiveOrientation;
    }
    return UIInterfaceOrientationPortrait;
}

- (BOOL)_isCutoutOnSide:(BOOL)isRight {
    UIInterfaceOrientation ori = [self _currentSidebarOrientation];
    // 仅在横屏且侧边栏位于物理刘海/灵动岛一侧时生效：
    // LandscapeRight -> 刘海/灵动岛在屏幕左侧；LandscapeLeft -> 刘海/灵动岛在屏幕右侧
    if (ori == UIInterfaceOrientationLandscapeRight) return !isRight;
    if (ori == UIInterfaceOrientationLandscapeLeft)  return isRight;
    return NO;
}

- (CGRect)_cutoutRectInCurrentBounds {
    CGRect b = self.view.bounds;
    CGFloat W = b.size.width;
    CGFloat H = b.size.height;
    CGFloat topOffset = MAX(0.0, MIN(g_sidebarCutoutTopOffset, 120.0));
    CGFloat cutoutLen = MAX(40.0, MIN(g_sidebarCutoutLength, 320.0));
    CGFloat cutoutDepth = MAX(10.0, MIN(g_sidebarCutoutWidth, 120.0));

    UIInterfaceOrientation ori = [self _currentSidebarOrientation];
    if (ori == UIInterfaceOrientationLandscapeRight) {
        // 刘海/灵动岛在左侧边缘
        return CGRectMake(topOffset, (H - cutoutLen) * 0.5, cutoutDepth, cutoutLen);
    }
    if (ori == UIInterfaceOrientationLandscapeLeft) {
        // 刘海/灵动岛在右侧边缘
        return CGRectMake(W - topOffset - cutoutDepth, (H - cutoutLen) * 0.5, cutoutDepth, cutoutLen);
    }
    if (ori == UIInterfaceOrientationPortraitUpsideDown) {
        return CGRectMake((W - cutoutLen) * 0.5, H - topOffset - cutoutDepth, cutoutLen, cutoutDepth);
    }
    // Portrait: 刘海/灵动岛在物理顶部居中
    return CGRectMake((W - cutoutLen) * 0.5, topOffset, cutoutLen, cutoutDepth);
}

- (void)_updateCutoutOverlay {
    if (!_cutoutOverlayView) return;
    if (!g_sidebarCutoutShowOverlay || CGRectIsEmpty(self.view.bounds)) {
        _cutoutOverlayView.hidden = YES;
        return;
    }
    CGRect r = [self _cutoutRectInCurrentBounds];
    _cutoutOverlayView.frame = r;
    CGFloat minSide = MIN(r.size.width, r.size.height);
    _cutoutOverlayView.layer.cornerRadius = (g_sidebarCutoutTopOffset > 0.5)
        ? MIN(18.5, minSide * 0.48)
        : MIN(12.0, minSide * 0.35);
    _cutoutOverlayView.hidden = NO;
}

- (void)_safeInsetsTop:(CGFloat *)outTop bottom:(CGFloat *)outBottom {
    CGRect b = self.view.bounds;
    BOOL landscape = (b.size.width > b.size.height);
    if (outTop) *outTop = landscape ? 16.0 : 58.0;
    if (outBottom) *outBottom = landscape ? 16.0 : 54.0;
}

- (CGRect)_restHandleHitFrameForIsRight:(BOOL)isRight yRatio:(CGFloat)yRatio {
    CGRect b = self.view.bounds;
    CGFloat topSafe = 58.0, bottomSafe = 54.0;
    [self _safeInsetsTop:&topSafe bottom:&bottomSafe];

    CGFloat barLen = MAX(40.0, MIN(g_sidebarBarLength, 320.0));
    CGFloat edgeInset = MAX(0.0, MIN(g_sidebarEdgeInset, 16.0));
    CGFloat hitH = barLen + 16.0;
    CGFloat hitW = MAX(22.0, edgeInset + 14.0);

    CGFloat minCenterY = topSafe + barLen * 0.5 + 8.0;
    CGFloat maxCenterY = MAX(minCenterY, b.size.height - bottomSafe - barLen * 0.5 - 8.0);
    CGFloat centerY = MAX(minCenterY, MIN(b.size.height * yRatio, maxCenterY));

    CGFloat x = isRight ? (b.size.width - hitW) : 0.0;

    // 1. 横屏侧边条自动避开灵动岛/刘海：仅在横屏且位于刘海/灵动岛一侧时生效
    if (g_sidebarCutoutAvoidBar && [self _isCutoutOnSide:isRight]) {
        CGRect cutout = [self _cutoutRectInCurrentBounds];
        CGFloat gap = 6.0;
        CGFloat cutoutMinY = CGRectGetMinY(cutout) - gap;
        CGFloat cutoutMaxY = CGRectGetMaxY(cutout) + gap;
        CGFloat barTop = centerY - barLen * 0.5;
        CGFloat barBottom = centerY + barLen * 0.5;

        if (barBottom > cutoutMinY && barTop < cutoutMaxY) {
            CGFloat aboveMinTop = topSafe + 4.0;
            CGFloat belowMaxBottom = b.size.height - bottomSafe - 4.0;
            CGFloat availAbove = cutoutMinY - aboveMinTop;
            CGFloat availBelow = belowMaxBottom - cutoutMaxY;
            BOOL canAbove = (availAbove >= barLen);
            BOOL canBelow = (availBelow >= barLen);
            CGFloat aboveCenterY = cutoutMinY - barLen * 0.5;
            CGFloat belowCenterY = cutoutMaxY + barLen * 0.5;

            if (canAbove && canBelow) {
                centerY = (fabs(centerY - aboveCenterY) <= fabs(centerY - belowCenterY)) ? aboveCenterY : belowCenterY;
            } else if (canAbove) {
                centerY = aboveCenterY;
            } else if (canBelow) {
                centerY = belowCenterY;
            } else {
                // 上下边缘空间均不足以容纳当前侧边条长度时，兜底向屏幕内侧避让出刘海/灵动岛区域
                x = isRight ? (CGRectGetMinX(cutout) - 4.0 - hitW) : (CGRectGetMaxX(cutout) + 4.0);
                x = MAX(0.0, MIN(x, b.size.width - hitW));
            }
        }
    }

    return CGRectMake(x, centerY - hitH * 0.5, hitW, hitH);
}

- (CGRect)_restVisualBarFrameInHitViewForIsRight:(BOOL)isRight {
    CGFloat barLen = MAX(40.0, MIN(g_sidebarBarLength, 320.0));
    CGFloat barW = 4.0;
    CGFloat edgeInset = MAX(0.0, MIN(g_sidebarEdgeInset, 16.0));
    CGFloat hitW = _handleHitView.bounds.size.width;
    CGFloat hitH = _handleHitView.bounds.size.height;
    CGFloat x = isRight ? (hitW - barW - edgeInset) : edgeInset;
    return CGRectMake(x, (hitH - barLen) * 0.5, barW, barLen);
}

- (CGRect)_expandedPanelFrame {
    CGRect b = self.view.bounds;
    CGFloat topSafe = 58.0, bottomSafe = 54.0;
    [self _safeInsetsTop:&topSafe bottom:&bottomSafe];

    CGFloat panelW = 64.0;
    CGFloat iconSlotH = 54.0; // 44pt 图标 + 10pt 间距
    CGFloat visibleCount = MAX(2.0, MIN(g_sidebarVisibleCount, 12.0));
    CGFloat desiredH = 12.0 + visibleCount * iconSlotH + 8.0;
    CGFloat maxAvailH = MAX(140.0, b.size.height - topSafe - bottomSafe - 24.0);
    CGFloat panelH = MIN(desiredH, maxAvailH);

    // 以触发条最上方再抬高半个应用图标（22pt）为起点向下展开；若下方空间不够则自动上移钳制在安全区内
    CGRect handleHit = [self _restHandleHitFrameForIsRight:g_sidebarIsRight yRatio:g_sidebarYRatio];
    CGFloat barLen = MAX(40.0, MIN(g_sidebarBarLength, 320.0));
    CGFloat triggerTopY = CGRectGetMidY(handleHit) - barLen * 0.5 - 22.0;
    CGFloat minY = topSafe + 8.0;
    CGFloat maxY = MAX(minY, b.size.height - bottomSafe - panelH - 12.0);
    CGFloat y = MAX(minY, MIN(triggerTopY, maxY));

    CGFloat edgeMargin = 12.0;
    CGFloat x = g_sidebarIsRight ? (b.size.width - panelW - edgeMargin) : edgeMargin;
    CGRect panelFrame = CGRectMake(x, y, panelW, panelH);

    // 2. 横屏侧边栏展开自动避开灵动岛/刘海：展开至刘海之外的就近位置
    if (g_sidebarCutoutAvoidPanel && [self _isCutoutOnSide:g_sidebarIsRight]) {
        CGRect cutout = [self _cutoutRectInCurrentBounds];
        CGFloat gap = 8.0;
        if (CGRectIntersectsRect(panelFrame, CGRectInset(cutout, -4.0, -4.0))) {
            // 候选 1：水平向屏内避开刘海/灵动岛（横屏宽度充足，恒可行）
            CGFloat inwardX = g_sidebarIsRight
                ? (CGRectGetMinX(cutout) - gap - panelW)
                : (CGRectGetMaxX(cutout) + gap);
            inwardX = MAX(8.0, MIN(inwardX, b.size.width - panelW - 8.0));
            CGRect bestFrame = CGRectMake(inwardX, y, panelW, panelH);
            CGFloat bestDist = fabs(inwardX - x);

            // 候选 2：刘海/灵动岛上方（若面板高度放得下且更近）
            CGFloat aboveY = CGRectGetMinY(cutout) - gap - panelH;
            if (aboveY >= minY) {
                CGFloat d = fabs(aboveY - y);
                if (d < bestDist) {
                    bestDist = d;
                    bestFrame = CGRectMake(x, aboveY, panelW, panelH);
                }
            }

            // 候选 3：刘海/灵动岛下方（若面板高度放得下且更近）
            CGFloat belowY = CGRectGetMaxY(cutout) + gap;
            if (belowY + panelH <= b.size.height - bottomSafe - 8.0) {
                CGFloat d = fabs(belowY - y);
                if (d < bestDist) {
                    bestDist = d;
                    bestFrame = CGRectMake(x, belowY, panelW, panelH);
                }
            }

            panelFrame = bestFrame;
        }
    }

    return panelFrame;
}

- (void)_updateScrollFadeMask {
    CGFloat h = _scrollMaskContainer.bounds.size.height;
    if (h <= 1.0) return;
    _scrollFadeMask.frame = _scrollMaskContainer.bounds;
    CGFloat topFrac = MIN(0.14, 14.0 / h);
    CGFloat botFrac = MIN(0.16, 20.0 / h);
    _scrollFadeMask.locations = @[@0.0, @(topFrac), @(1.0 - botFrac), @1.0];
}

- (void)relayoutForCurrentBounds {
    if (CGRectIsEmpty(self.view.bounds)) return;
    _handleHitView.hidden = !g_sidebarEnabled;
    _handleHitView.frame = [self _restHandleHitFrameForIsRight:g_sidebarIsRight yRatio:g_sidebarYRatio];
    _handleSecureField.frame = _handleHitView.bounds;
    if (_handleSecureCanvas) {
        _handleSecureCanvas.frame = _handleSecureField.bounds;
    }
    _handleVisualBar.transform = CGAffineTransformIdentity;
    _handleVisualBar.frame = [self _restVisualBarFrameInHitViewForIsRight:g_sidebarIsRight];
    _handleVisualBar.layer.cornerRadius = _handleVisualBar.bounds.size.width * 0.5;
    _handleVisualBar.alpha = _isExpanded ? 0.0 : g_sidebarBarAlpha;
    if (_lumaPillSampler) {
        _lumaPillSampler.frame = _handleVisualBar.frame;
        _lumaPillSampler.layer.cornerRadius = _handleVisualBar.layer.cornerRadius;
    }

    if (!_isDraggingIcon) {
        CGRect panelFrame = [self _expandedPanelFrame];
        CGAffineTransform savedTransform = _panelShadowWrapper.transform;
        _panelShadowWrapper.transform = CGAffineTransformIdentity;
        _panelShadowWrapper.frame = panelFrame;
        _panelClipView.frame = _panelShadowWrapper.bounds;
        // 实测原图侧边栏圆角约占宽度的 0.34（64pt 宽对应 22pt 连续超椭圆，与图标同心圆角）
        _panelClipView.layer.cornerRadius = round(panelFrame.size.width * 0.34);
        _panelBlurView.frame = _panelClipView.bounds;
        _scrollMaskContainer.frame = _panelClipView.bounds;
        _iconScrollView.frame = _scrollMaskContainer.bounds;
        [self _updateScrollFadeMask];
        _panelShadowWrapper.transform = savedTransform;
    }
    [self _updateCutoutOverlay];
}

- (void)reloadAppearanceAndApps {
    _currentBundleIDs = HFSidebarResolvedAppBundleIDs();
    for (UIView *v in _iconItemViews) {
        [v removeFromSuperview];
    }
    [_iconItemViews removeAllObjects];

    CGFloat panelW = 64.0;
    CGFloat iconSize = 44.0;
    CGFloat spacing = 10.0;
    CGFloat topPad = 14.0;
    CGFloat bottomPad = 18.0;

    for (NSUInteger i = 0; i < _currentBundleIDs.count; i++) {
        NSString *bid = _currentBundleIDs[i];
        CGFloat y = topPad + i * (iconSize + spacing);
        UIView *slot = [[UIView alloc] initWithFrame:CGRectMake((panelW - iconSize) * 0.5, y, iconSize, iconSize)];
        slot.tag = (NSInteger)i;
        slot.backgroundColor = [UIColor clearColor];

        UIImageView *iv = [[UIImageView alloc] initWithFrame:slot.bounds];
        iv.contentMode = UIViewContentModeScaleAspectFill;
        iv.clipsToBounds = YES;
        iv.layer.cornerRadius = iconSize * 0.23;
        iv.layer.cornerCurve = kCACornerCurveContinuous;
        iv.image = HFSidebarIconForBundleID(bid);
        if (!iv.image) {
            iv.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.25];
        }
        [slot addSubview:iv];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(_handleIconTap:)];
        [slot addGestureRecognizer:tap];

        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(_handleIconLongPress:)];
        lp.minimumPressDuration = 0.26;
        lp.allowableMovement = 12.0;
        [slot addGestureRecognizer:lp];

        [_iconScrollView addSubview:slot];
        [_iconItemViews addObject:slot];
    }

    CGFloat totalContentH = topPad + _currentBundleIDs.count * (iconSize + spacing) - (_currentBundleIDs.count ? spacing : 0.0) + bottomPad;
    _iconScrollView.contentSize = CGSizeMake(panelW, MAX(totalContentH, 1.0));
    [self _updateSidebarAppearance];
    [self relayoutForCurrentBounds];
}

#pragma mark - 展开 / 收起核心动效（非等比弹性形变 + 原路坍缩）

- (CGAffineTransform)_collapsedPanelTransformForFrame:(CGRect)panelFrame {
    // 锚点偏移到触发条位置，实现“从触发条撑开 / 坍缩回触发条”的非等比缩放形变（兼容刘海避让偏移）
    CGRect handleFrame = [self _restHandleHitFrameForIsRight:g_sidebarIsRight yRatio:g_sidebarYRatio];
    CGFloat edgeShift = CGRectGetMidX(handleFrame) - CGRectGetMidX(panelFrame);
    edgeShift = MAX(-120.0, MIN(edgeShift, 120.0));
    CGFloat dy = (CGRectGetMidY(handleFrame) - CGRectGetMidY(panelFrame)) * 0.35;
    CGAffineTransform scale = CGAffineTransformMakeScale(0.24, 0.56);
    CGAffineTransform trans = CGAffineTransformMakeTranslation(edgeShift, dy);
    return CGAffineTransformConcat(scale, trans);
}

- (void)expandAnimated:(BOOL)animated {
    if (!g_sidebarEnabled) return;
    _isExpanded = YES;
    NSUInteger gen = ++_animGeneration;

    // 恢复所有被剥离的图标槽位可见性
    for (UIView *slot in _iconItemViews) {
        slot.alpha = 1.0;
        slot.transform = CGAffineTransformIdentity;
    }

    [self relayoutForCurrentBounds];
    CGRect targetFrame = [self _expandedPanelFrame];
    _outsideTouchSensorView.hidden = NO;
    HFSidebarSetLayerHitTestsAsOpaque(_outsideTouchSensorView.layer, YES);
    HFSidebarSetLayerHitTestsAsOpaque(_handleHitView.layer, NO);
    _panelShadowWrapper.hidden = NO;

    if (!animated) {
        _panelShadowWrapper.transform = CGAffineTransformIdentity;
        _panelShadowWrapper.alpha = 1.0;
        _handleVisualBar.alpha = 0.0;
        return;
    }

    // 若当前尚未展开到位（如从完全关闭态或快速打断），确保从边缘压缩态起飞
    if (_panelShadowWrapper.alpha < 0.05) {
        _panelShadowWrapper.transform = [self _collapsedPanelTransformForFrame:targetFrame];
        _panelShadowWrapper.alpha = 0.0;
    }

    [UIView animateWithDuration:0.10
                          delay:0.0
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        self->_handleVisualBar.alpha = 0.0;
    } completion:nil];

    [UIView animateWithDuration:0.30
                          delay:0.0
         usingSpringWithDamping:0.78
          initialSpringVelocity:0.75
                        options:(UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        self->_panelShadowWrapper.transform = CGAffineTransformIdentity;
        self->_panelShadowWrapper.alpha = 1.0;
    } completion:^(BOOL finished) {
        (void)finished;
        if (gen != self->_animGeneration) return;
        self->_panelShadowWrapper.transform = CGAffineTransformIdentity;
        self->_panelShadowWrapper.alpha = 1.0;
    }];
}

- (void)collapseAnimated:(BOOL)animated {
    if (!_isExpanded && _panelShadowWrapper.hidden) return;
    _isExpanded = NO;
    NSUInteger gen = ++_animGeneration;
    _outsideTouchSensorView.hidden = YES;
    HFSidebarSetLayerHitTestsAsOpaque(_outsideTouchSensorView.layer, NO);
    HFSidebarSetLayerHitTestsAsOpaque(_handleHitView.layer, YES);

    CGRect targetFrame = [self _expandedPanelFrame];
    CGAffineTransform collapsedTransform = [self _collapsedPanelTransformForFrame:targetFrame];

    if (!animated) {
        _panelShadowWrapper.hidden = YES;
        _panelShadowWrapper.alpha = 0.0;
        _panelShadowWrapper.transform = CGAffineTransformIdentity;
        _handleVisualBar.alpha = g_sidebarBarAlpha;
        return;
    }

    [UIView animateWithDuration:0.17
                          delay:0.0
                        options:(UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        self->_panelShadowWrapper.transform = collapsedTransform;
        self->_panelShadowWrapper.alpha = 0.0;
    } completion:^(BOOL finished) {
        (void)finished;
        if (gen != self->_animGeneration) return;
        if (!self->_isExpanded) {
            self->_panelShadowWrapper.hidden = YES;
            self->_panelShadowWrapper.transform = CGAffineTransformIdentity;
        }
    }];

    [UIView animateWithDuration:0.14
                          delay:0.06
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        if (!self->_isExpanded) {
            self->_handleVisualBar.alpha = g_sidebarBarAlpha;
            self->_lumaPillSampler.alpha = 0.01;
        }
    } completion:nil];
}

#pragma mark - 边缘触发条手势（内滑呼出 & 长按调位换边）

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return NO;
}

- (void)_handleEdgePan:(UIPanGestureRecognizer *)pan {
    if (_isRepositioningHandle || _isExpanded) return;

    CGPoint trans = [pan translationInView:self.view];
    CGPoint vel = [pan velocityInView:self.view];
    CGFloat inward = g_sidebarIsRight ? -trans.x : trans.x;
    CGFloat inwardVel = g_sidebarIsRight ? -vel.x : vel.x;

    if (pan.state == UIGestureRecognizerStateBegan) {
        _handleArmedOpen = NO;
        _lumaPillSampler.alpha = 0.0;
        [_lightHaptic prepare];
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        // 拖动未松手前绝不展开，仅做强阻尼感横向跟手位移 + 轻微增宽/提亮反馈
        CGFloat posInward = MAX(0.0, inward);
        CGFloat dampedShift = 18.0 * (1.0 - exp(-posInward / 55.0));
        CGFloat progress = MIN(posInward / 36.0, 1.0);
        CGFloat shiftX = (g_sidebarIsRight ? -1.0 : 1.0) * dampedShift;
        _handleVisualBar.transform = CGAffineTransformConcat(
            CGAffineTransformMakeScale(1.0 + progress * 0.35, 1.0 + progress * 0.06),
            CGAffineTransformMakeTranslation(shiftX, 0.0)
        );
        _handleVisualBar.alpha = MIN(0.88, g_sidebarBarAlpha + progress * 0.38);

        if (!_handleArmedOpen && posInward >= 32.0) {
            _handleArmedOpen = YES;
            [_lightHaptic impactOccurredWithIntensity:0.75];
        } else if (_handleArmedOpen && posInward < 22.0) {
            _handleArmedOpen = NO;
        }
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        BOOL shouldOpen = (pan.state == UIGestureRecognizerStateEnded) &&
                          (_handleArmedOpen || (inward >= 24.0 && inwardVel >= 260.0));
        _handleArmedOpen = NO;
        if (shouldOpen) {
            _handleVisualBar.transform = CGAffineTransformIdentity;
            [self expandAnimated:YES];
        } else {
            [UIView animateWithDuration:0.24 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.4 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
                self->_handleVisualBar.transform = CGAffineTransformIdentity;
                self->_handleVisualBar.alpha = g_sidebarBarAlpha;
            } completion:^(BOOL finished) {
                (void)finished;
                if (!self->_isExpanded && !self->_isRepositioningHandle) {
                    self->_lumaPillSampler.alpha = 0.01;
                }
            }];
        }
    }
}

- (void)_handleEdgeLongPress:(UILongPressGestureRecognizer *)lp {
    if (g_sidebarLockPosition || _isExpanded) return;

    CGPoint loc = [lp locationInView:self.view];
    CGRect b = self.view.bounds;
    CGFloat topSafe = 58.0, bottomSafe = 54.0;
    [self _safeInsetsTop:&topSafe bottom:&bottomSafe];

    if (lp.state == UIGestureRecognizerStateBegan) {
        _isRepositioningHandle = YES;
        _lumaPillSampler.alpha = 0.0;
        _draftIsRight = g_sidebarIsRight;
        _draftYRatio = g_sidebarYRatio;
        [_mediumHaptic impactOccurredWithIntensity:0.85];

        // 膨大加粗成半透明白色大胶囊
        CGFloat pillW = 18.0;
        CGFloat pillH = MIN(76.0, MAX(56.0, g_sidebarBarLength * 0.72));
        CGFloat hitW = _handleHitView.bounds.size.width;
        CGFloat hitH = _handleHitView.bounds.size.height;
        CGFloat pillX = _draftIsRight ? (hitW - pillW - 4.0) : 4.0;

        [UIView animateWithDuration:0.24 delay:0 usingSpringWithDamping:0.74 initialSpringVelocity:0.6 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
            self->_handleVisualBar.transform = CGAffineTransformIdentity;
            self->_handleVisualBar.frame = CGRectMake(pillX, (hitH - pillH) * 0.5, pillW, pillH);
            self->_handleVisualBar.layer.cornerRadius = pillW * 0.5;
            self->_handleVisualBar.alpha = 0.92;
        } completion:nil];
    } else if (lp.state == UIGestureRecognizerStateChanged && _isRepositioningHandle) {
        CGFloat barLen = MAX(40.0, MIN(g_sidebarBarLength, 320.0));
        CGFloat minY = topSafe + barLen * 0.5 + 8.0;
        CGFloat maxY = MAX(minY, b.size.height - bottomSafe - barLen * 0.5 - 8.0);
        CGFloat clampedY = MAX(minY, MIN(loc.y, maxY));
        _draftYRatio = (b.size.height > 1.0) ? (clampedY / b.size.height) : 0.26;

        BOOL wantRight = (loc.x > b.size.width * 0.5);
        BOOL sideChanged = (wantRight != _draftIsRight);
        _draftIsRight = wantRight;

        CGRect targetHit = [self _restHandleHitFrameForIsRight:_draftIsRight yRatio:_draftYRatio];
        CGFloat pillW = 18.0;
        CGFloat pillH = MIN(76.0, MAX(56.0, g_sidebarBarLength * 0.72));
        CGFloat pillX = _draftIsRight ? (targetHit.size.width - pillW - 4.0) : 4.0;

        if (sideChanged) {
            [_lightHaptic impactOccurredWithIntensity:0.85];
            [UIView animateWithDuration:0.26 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.5 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
                self->_handleHitView.frame = targetHit;
                self->_handleVisualBar.frame = CGRectMake(pillX, (targetHit.size.height - pillH) * 0.5, pillW, pillH);
            } completion:nil];
        } else {
            _handleHitView.frame = targetHit;
        }
    } else if ((lp.state == UIGestureRecognizerStateEnded || lp.state == UIGestureRecognizerStateCancelled) && _isRepositioningHandle) {
        _isRepositioningHandle = NO;
        g_sidebarIsRight = _draftIsRight;
        g_sidebarYRatio = _draftYRatio;
        HFSidebarPersistPosition(g_sidebarIsRight, g_sidebarYRatio);

        CGRect restHit = [self _restHandleHitFrameForIsRight:g_sidebarIsRight yRatio:g_sidebarYRatio];
        _handleHitView.frame = restHit;
        CGRect restBar = [self _restVisualBarFrameInHitViewForIsRight:g_sidebarIsRight];
        if (_lumaPillSampler) {
            _lumaPillSampler.frame = restBar;
            _lumaPillSampler.layer.cornerRadius = restBar.size.width * 0.5;
            _lumaPillSampler.alpha = 0.01;
        }

        [UIView animateWithDuration:0.24 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.3 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
            self->_handleVisualBar.frame = restBar;
            self->_handleVisualBar.layer.cornerRadius = restBar.size.width * 0.5;
            self->_handleVisualBar.alpha = g_sidebarBarAlpha;
        } completion:nil];
    }
}

#pragma mark - 点击侧边栏图标 → 原地起飞呼出小窗

- (void)_handleIconTap:(UITapGestureRecognizer *)tap {
    UIView *slot = tap.view;
    if (!slot || slot.tag < 0 || slot.tag >= (NSInteger)_currentBundleIDs.count) return;
    NSString *bid = _currentBundleIDs[slot.tag];
    SBApplication *app = HFSidebarApplicationForBundleID(bid);
    if (!app) {
        [self collapseAnimated:YES];
        return;
    }

    [_lightHaptic impactOccurredWithIntensity:0.7];
    CGRect iconRect = [slot convertRect:slot.bounds toView:self.view];
    UIImage *iconImg = HFSidebarIconForBundleID(bid);

    // 图标剥离效果：如果当前未打开为小窗且并非全屏同应用收缩，原槽位瞬间空出
    BOOL alreadyHosted = [[HyperWindowManager sharedManager] isHostingBundleID:bid];
    BOOL isFrontmostFullscreen = HFIsBundleIDFrontmostFullscreen(bid);
    if (!alreadyHosted && !isFrontmostFullscreen) {
        slot.alpha = 0.0;
    }

    // 双线并行：侧边栏同步坍缩退场 + 小窗从该图标精确坐标起飞展开
    [self collapseAnimated:YES];
    [[HyperWindowManager sharedManager] showSidebarWindowForApp:app
                                                   fromIconRect:iconRect
                                                     customIcon:iconImg
                                                     dropCenter:CGPointZero
                                                  useDropCenter:NO];
}

#pragma mark - 长按侧边栏图标 → 拖拽自由放置预览卡呼出小窗

- (CGSize)_previewFloatingWindowSize {
    CGRect b = self.view.bounds;
    CGFloat screenW = b.size.width;
    CGFloat screenH = b.size.height;
    BOOL landscape = (screenW > screenH);
    CGFloat topSafe = landscape ? 12.0 : 54.0;
    CGFloat bottomSafe = landscape ? 12.0 : 45.0;
    CGFloat aspect = (MIN(screenW, screenH) > 0.0) ? (MAX(screenW, screenH) / MIN(screenW, screenH)) : 2.16;
    if (landscape) {
        CGFloat h = MIN(screenH - topSafe - bottomSafe, 320.0);
        return CGSizeMake(h / aspect, h);
    }
    CGFloat w = screenW * 0.70;
    CGFloat h = MIN(w * aspect, screenH - topSafe - bottomSafe);
    return CGSizeMake(w, h);
}

- (void)_handleIconLongPress:(UILongPressGestureRecognizer *)lp {
    UIView *slot = lp.view;
    if (!slot || slot.tag < 0 || slot.tag >= (NSInteger)_currentBundleIDs.count) return;
    CGPoint loc = [lp locationInView:self.view];

    if (lp.state == UIGestureRecognizerStateBegan) {
        NSString *bid = _currentBundleIDs[slot.tag];
        if (!HFSidebarApplicationForBundleID(bid)) return;

        _isDraggingIcon = YES;
        _dragInPreviewMode = NO;
        _dragBundleID = bid;
        _dragIconImage = HFSidebarIconForBundleID(bid);
        _dragSourceSlotView = slot;
        [_mediumHaptic impactOccurredWithIntensity:0.8];

        // 原槽位暗化半透明占位
        slot.alpha = 0.32;

        // 创建手指下方的悬浮拖动卡片容器（默认半透明毛玻璃 + 居中图标，与原生从 0 呼出小窗风格一致）
        CGRect slotRect = [slot convertRect:slot.bounds toView:self.view];
        UIView *card = [[UIView alloc] initWithFrame:slotRect];
        card.backgroundColor = [UIColor clearColor];
        card.layer.shadowColor = [UIColor blackColor].CGColor;
        card.layer.shadowOpacity = 0.22;
        card.layer.shadowRadius = 16.0;
        card.layer.shadowOffset = CGSizeMake(0, 8);

        UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:HFAdaptiveFloatingBlurEffect()];
        blur.frame = card.bounds;
        blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        blur.clipsToBounds = YES;
        blur.layer.cornerRadius = slotRect.size.width * 0.23;
        blur.layer.cornerCurve = kCACornerCurveContinuous;
        blur.alpha = 0.0;
        [card addSubview:blur];

        UIImageView *iv = [[UIImageView alloc] initWithFrame:card.bounds];
        iv.contentMode = UIViewContentModeScaleAspectFill;
        iv.clipsToBounds = YES;
        iv.layer.cornerRadius = slotRect.size.width * 0.23;
        iv.layer.cornerCurve = kCACornerCurveContinuous;
        iv.image = _dragIconImage;
        [card addSubview:iv];

        [self.view addSubview:card];
        _dragPreviewCard = card;
        _dragPreviewBlurView = blur;
        _dragCardIconView = iv;

        [UIView animateWithDuration:0.18 delay:0 usingSpringWithDamping:0.76 initialSpringVelocity:0.6 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
            card.transform = CGAffineTransformMakeScale(1.14, 1.14);
        } completion:nil];
    } else if (lp.state == UIGestureRecognizerStateChanged && _isDraggingIcon && _dragPreviewCard) {
        if (!_dragInPreviewMode) {
            _dragPreviewCard.center = loc;
            // 检测是否已拖出侧边栏区域
            CGFloat panelMidX = CGRectGetMidX(_panelShadowWrapper.frame);
            if (fabs(loc.x - panelMidX) > 46.0) {
                _dragInPreviewMode = YES;
                [_lightHaptic impactOccurredWithIntensity:0.75];

                // 侧边栏向边缘滑出淡出退场
                CGFloat slideOutX = g_sidebarIsRight ? 90.0 : -90.0;
                [UIView animateWithDuration:0.20 delay:0 options:(UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState) animations:^{
                    self->_panelShadowWrapper.transform = CGAffineTransformMakeTranslation(slideOutX, 0.0);
                    self->_panelShadowWrapper.alpha = 0.0;
                } completion:nil];

                // 图标膨胀变形为半透明毛玻璃小窗预览卡（图标 68pt 居中，与真实大窗无缝衔接不二次起飞）
                CGSize cardSz = [self _previewFloatingWindowSize];
                CGPoint targetCenter = CGPointMake(loc.x, loc.y + cardSz.height * 0.5 - 24.0);
                [UIView animateWithDuration:0.26 delay:0 usingSpringWithDamping:0.84 initialSpringVelocity:0.5 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
                    self->_dragPreviewCard.transform = CGAffineTransformIdentity;
                    self->_dragPreviewCard.bounds = CGRectMake(0, 0, cardSz.width, cardSz.height);
                    self->_dragPreviewCard.center = targetCenter;
                    self->_dragPreviewBlurView.alpha = 1.0;
                    self->_dragPreviewBlurView.layer.cornerRadius = g_cornerRadius;
                    self->_dragCardIconView.frame = CGRectMake((cardSz.width - 68.0) * 0.5, (cardSz.height - 68.0) * 0.5, 68.0, 68.0);
                    self->_dragCardIconView.layer.cornerRadius = 68.0 * 0.22;
                } completion:nil];
            }
        } else {
            CGSize cardSz = _dragPreviewCard.bounds.size;
            _dragPreviewCard.center = CGPointMake(loc.x, loc.y + cardSz.height * 0.5 - 24.0);
        }
    } else if ((lp.state == UIGestureRecognizerStateEnded || lp.state == UIGestureRecognizerStateCancelled) && _isDraggingIcon) {
        BOOL shouldDrop = (lp.state == UIGestureRecognizerStateEnded && _dragInPreviewMode && _dragBundleID.length > 0);
        UIView *card = _dragPreviewCard;
        UIView *srcSlot = _dragSourceSlotView;
        NSString *bid = _dragBundleID;
        UIImage *iconImg = _dragIconImage;

        _isDraggingIcon = NO;
        _dragInPreviewMode = NO;
        _dragPreviewCard = nil;
        _dragPreviewBlurView = nil;
        _dragCardIconView = nil;
        _dragBundleID = nil;
        _dragIconImage = nil;
        _dragSourceSlotView = nil;

        if (shouldDrop && card) {
            CGRect dropFrame = card.frame;
            CGPoint dropCenter = card.center;
            SBApplication *app = HFSidebarApplicationForBundleID(bid);

            // 重置侧边栏为静息态触发条
            _isExpanded = NO;
            _outsideTouchSensorView.hidden = YES;
            HFSidebarSetLayerHitTestsAsOpaque(_outsideTouchSensorView.layer, NO);
            HFSidebarSetLayerHitTestsAsOpaque(_handleHitView.layer, YES);
            _panelShadowWrapper.hidden = YES;
            _panelShadowWrapper.transform = CGAffineTransformIdentity;
            _panelShadowWrapper.alpha = 0.0;
            srcSlot.alpha = 1.0;
            _handleVisualBar.alpha = g_sidebarBarAlpha;

            if (app) {
                [[HyperWindowManager sharedManager] showSidebarWindowForApp:app
                                                               fromIconRect:dropFrame
                                                                 customIcon:iconImg
                                                                 dropCenter:dropCenter
                                                              useDropCenter:YES];
            }
            [card removeFromSuperview];
        } else {
            // 未拖出侧边栏取消：弹性飞回原槽位
            CGRect backRect = srcSlot ? [srcSlot convertRect:srcSlot.bounds toView:self.view] : card.frame;
            [UIView animateWithDuration:0.22 delay:0 usingSpringWithDamping:0.84 initialSpringVelocity:0.3 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
                card.transform = CGAffineTransformIdentity;
                card.frame = backRect;
                card.alpha = 0.0;
                srcSlot.alpha = 1.0;
            } completion:^(BOOL finished) {
                (void)finished;
                [card removeFromSuperview];
            }];
        }
    }
}

@end

// ============================================================================
// HyperSidebarManager 单例
// ============================================================================

@implementation HyperSidebarManager {
    HyperSidebarWindow *_window;
    HyperSidebarViewController *_vc;
    BOOL _hiddenForLockScreen;
    BOOL _hiddenForNC;
    BOOL _hiddenForCC;
}

+ (instancetype)sharedManager {
    static HyperSidebarManager *mgr = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        mgr = [[HyperSidebarManager alloc] init];
    });
    return mgr;
}

- (void)_ensureWindowCreated {
    if (_window) return;
    _vc = [[HyperSidebarViewController alloc] init];
    _window = [[HyperSidebarWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    _window.rootViewController = _vc;
    _window.sidebarVC = _vc;
    _window.sidebarOrientation = HFSidebarValidOrientation(g_hfActiveOrientation)
        ? g_hfActiveOrientation
        : UIInterfaceOrientationPortrait;
    [_window ensureBoundToMainScene];
}

- (void)_updateWindowVisibilityAnimated:(BOOL)animated {
    BOOL shouldShow = ((g_sidebarEnabled || g_sidebarCutoutShowOverlay) && !_hiddenForLockScreen && !_hiddenForNC && !_hiddenForCC);
    if (!shouldShow) {
        if (!_window) return;
        [_vc collapseAnimated:NO];
        if (animated && !_window.isHidden) {
            [UIView animateWithDuration:0.16 delay:0 options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState) animations:^{
                self->_window.alpha = 0.0;
            } completion:^(BOOL finished) {
                (void)finished;
                if ((!g_sidebarEnabled && !g_sidebarCutoutShowOverlay) || self->_hiddenForLockScreen || self->_hiddenForNC || self->_hiddenForCC) {
                    self->_window.hidden = YES;
                }
            }];
        } else {
            _window.alpha = 0.0;
            _window.hidden = YES;
        }
        return;
    }

    [self _ensureWindowCreated];
    [_window ensureBoundToMainScene];
    if (!g_sidebarEnabled) {
        [_vc collapseAnimated:NO];
    }
    [_vc reloadAppearanceAndApps];
    if (_window.isHidden || _window.alpha < 0.99) {
        _window.hidden = NO;
        if (animated) {
            [UIView animateWithDuration:0.18 delay:0 options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState) animations:^{
                self->_window.alpha = 1.0;
            } completion:nil];
        } else {
            _window.alpha = 1.0;
        }
    }
}

- (void)startIfNeeded {
    [self _updateWindowVisibilityAnimated:NO];
}

- (void)reloadFromPreferences {
    [self _updateWindowVisibilityAnimated:NO];
}

- (void)applyInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration force:(BOOL)force {
    if (!_window) return;
    [_window applyInterfaceOrientation:orientation duration:duration force:force];
}

- (void)hideForLockScreen {
    _hiddenForLockScreen = YES;
    [self _updateWindowVisibilityAnimated:NO];
}

- (void)restoreAfterUnlock {
    _hiddenForLockScreen = NO;
    _hiddenForNC = NO;
    [self _updateWindowVisibilityAnimated:YES];
}

- (void)hideForNotificationCenterAnimated:(BOOL)animated {
    _hiddenForNC = YES;
    [self _updateWindowVisibilityAnimated:animated];
}

- (void)restoreAfterNotificationCenterAnimated:(BOOL)animated {
    _hiddenForNC = NO;
    [self _updateWindowVisibilityAnimated:animated];
}

- (void)hideForControlCenterAnimated:(BOOL)animated {
    _hiddenForCC = YES;
    [self _updateWindowVisibilityAnimated:animated];
}

- (void)restoreAfterControlCenterAnimated:(BOOL)animated {
    _hiddenForCC = NO;
    [self _updateWindowVisibilityAnimated:animated];
}

- (void)collapseIfExpandedAnimated:(BOOL)animated {
    if (_vc && _vc.isExpanded) {
        [_vc collapseAnimated:animated];
    }
}

@end
