#import "HyperFloatingViewController.h"
#import "HyperFloatingWindow.h"
#import "HyperWindowManager.h"
#import "POCameraGrantState.h"
#import <objc/message.h>
#import <signal.h>

static inline BOOL HFLayerSupportsHitTestsAsOpaque(void) {
    static BOOL supported = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        supported = [[CALayer class] instancesRespondToSelector:NSSelectorFromString(@"setHitTestsAsOpaque:")];
    });
    return supported;
}

static inline BOOL HFUseOpaqueHitTouchZones(void) {
    return (g_touchZoneMode == HFTouchZoneModeOpaqueHit) && HFLayerSupportsHitTestsAsOpaque();
}

static inline void HFSetLayerHitTestsAsOpaque(CALayer *layer, BOOL opaqueHit) {
    if (!layer || !HFLayerSupportsHitTestsAsOpaque()) return;
    static SEL sel = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sel = NSSelectorFromString(@"setHitTestsAsOpaque:");
    });
    ((void (*)(id, SEL, BOOL))objc_msgSend)(layer, sel, opaqueHit);
}

// ============================================================================
// 精确弧形带底角触控视图（用加粗圆弧 CGPath 同时驱动 pointInside 命中与半透明红框渲染，彻底告别正方形热区）
// ============================================================================
@interface HFCornerArcTouchView : UIView {
    CGPathRef _strokedHitPath;
    CAShapeLayer *_shapeLayer;
    NSMutableArray<CALayer *> *_opaqueHitSegments;
}
- (void)configureForIsLeft:(BOOL)isLeft
              windowSize:(CGSize)windowSize
            cornerRadius:(CGFloat)cornerRadius
          innerThickness:(CGFloat)innerThickness
          outerThickness:(CGFloat)outerThickness
            showDebugRed:(BOOL)showDebugRed;
- (void)deactivateOpaqueHitSegments;
@end

@implementation HFCornerArcTouchView

static const NSInteger kHFCornerArcChordSegments = 6;
static const NSInteger kHFCornerArcTotalSegments = 8; // 6 段切线矩形 + 2 端内接圆帽

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = YES;
        self.hidden = YES;
        // 严禁对正方形容器层本身开启 hitTestsAsOpaque，避免吞掉底角内侧 App 点击
        HFSetLayerHitTestsAsOpaque(self.layer, NO);

        _shapeLayer = [CAShapeLayer layer];
        HFSetLayerHitTestsAsOpaque(_shapeLayer, NO);
        _shapeLayer.fillColor = HFUseOpaqueHitTouchZones()
            ? [UIColor clearColor].CGColor
            : [UIColor colorWithWhite:0.0 alpha:0.01].CGColor;
        _shapeLayer.strokeColor = [UIColor clearColor].CGColor;
        _shapeLayer.lineWidth = 0.0;
        _shapeLayer.hidden = HFUseOpaqueHitTouchZones();
        [self.layer addSublayer:_shapeLayer];

        _opaqueHitSegments = [NSMutableArray arrayWithCapacity:kHFCornerArcTotalSegments];
        for (NSInteger i = 0; i < kHFCornerArcTotalSegments; i++) {
            CALayer *seg = [CALayer layer];
            seg.backgroundColor = [UIColor clearColor].CGColor;
            seg.hidden = YES;
            HFSetLayerHitTestsAsOpaque(seg, NO);
            [self.layer addSublayer:seg];
            [_opaqueHitSegments addObject:seg];
        }
    }
    return self;
}

- (void)dealloc {
    if (_strokedHitPath) {
        CGPathRelease(_strokedHitPath);
        _strokedHitPath = NULL;
    }
}

- (void)deactivateOpaqueHitSegments {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *seg in _opaqueHitSegments) {
        seg.hidden = YES;
        HFSetLayerHitTestsAsOpaque(seg, NO);
    }
    [CATransaction commit];
}

- (void)configureForIsLeft:(BOOL)isLeft
                windowSize:(CGSize)windowSize
              cornerRadius:(CGFloat)cornerRadius
            innerThickness:(CGFloat)innerThickness
            outerThickness:(CGFloat)outerThickness
              showDebugRed:(BOOL)showDebugRed {
    CGFloat rInner = MAX(4.0, cornerRadius - innerThickness);
    CGFloat rOuter = cornerRadius + outerThickness;
    CGFloat rMid = (rInner + rOuter) * 0.5;
    CGFloat bandWidth = MAX(4.0, rOuter - rInner);

    // 视图以窗口底角圆弧圆心为中心，边长完整包住加粗后的弧形带与圆头
    CGFloat halfExtent = rOuter + bandWidth * 0.5 + 4.0;
    CGPoint centerInWrapper = isLeft
        ? CGPointMake(cornerRadius, windowSize.height - cornerRadius)
        : CGPointMake(windowSize.width - cornerRadius, windowSize.height - cornerRadius);

    self.frame = CGRectMake(centerInWrapper.x - halfExtent,
                            centerInWrapper.y - halfExtent,
                            halfExtent * 2.0,
                            halfExtent * 2.0);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    HFSetLayerHitTestsAsOpaque(self.layer, NO);
    _shapeLayer.frame = self.bounds;

    CGPoint localCenter = CGPointMake(halfExtent, halfExtent);
    CGFloat startAngle = isLeft ? (98.0 * M_PI / 180.0) : (8.0 * M_PI / 180.0);
    CGFloat endAngle   = isLeft ? (172.0 * M_PI / 180.0) : (82.0 * M_PI / 180.0);

    UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:localCenter
                                                       radius:rMid
                                                   startAngle:startAngle
                                                     endAngle:endAngle
                                                    clockwise:YES];
    CGPathRef stroked = CGPathCreateCopyByStrokingPath(arc.CGPath, NULL, bandWidth, kCGLineCapRound, kCGLineJoinRound, 0.0);
    if (_strokedHitPath) {
        CGPathRelease(_strokedHitPath);
    }
    _strokedHitPath = stroked;

    _shapeLayer.path = _strokedHitPath;
    BOOL useOpaqueHit = HFUseOpaqueHitTouchZones();
    BOOL active = !self.hidden;

    if (useOpaqueHit) {
        if (showDebugRed) {
            _shapeLayer.hidden = NO;
            _shapeLayer.fillColor = [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:0.34].CGColor;
            _shapeLayer.strokeColor = [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:0.88].CGColor;
            _shapeLayer.lineWidth = 1.2;
        } else {
            _shapeLayer.hidden = YES;
            _shapeLayer.fillColor = [UIColor clearColor].CGColor;
            _shapeLayer.strokeColor = [UIColor clearColor].CGColor;
            _shapeLayer.lineWidth = 0.0;
        }

        // 用 6 段切线胶囊 + 2 端内接圆帽贴合弧形带，所有子图层均严格落在 _strokedHitPath 内，
        // 既实现 0 像素完全不可见，又保证 BackBoardd 按弧形精确路由且不吞 App 内侧点击
        CGFloat step = (endAngle - startAngle) / (CGFloat)kHFCornerArcChordSegments;
        CGFloat chordLen = 2.0 * rMid * sin(step * 0.5);
        CGFloat segH = MAX(4.0, bandWidth - 1.0);
        CGFloat segW = chordLen + 2.0;

        for (NSInteger i = 0; i < kHFCornerArcChordSegments; i++) {
            CALayer *seg = _opaqueHitSegments[i];
            CGFloat midAngle = startAngle + (i + 0.5) * step;
            seg.transform = CATransform3DIdentity;
            seg.bounds = CGRectMake(0.0, 0.0, segW, segH);
            seg.position = CGPointMake(localCenter.x + rMid * cos(midAngle),
                                       localCenter.y + rMid * sin(midAngle));
            seg.cornerRadius = MIN(segW, segH) * 0.5;
            seg.masksToBounds = YES;
            seg.backgroundColor = [UIColor clearColor].CGColor;
            seg.transform = CATransform3DMakeRotation(midAngle + M_PI_2, 0.0, 0.0, 1.0);
            seg.hidden = !active;
            HFSetLayerHitTestsAsOpaque(seg, active);
        }

        CGFloat capSize = MAX(4.0, bandWidth * 0.70);
        CGFloat capAngles[2] = { startAngle, endAngle };
        for (NSInteger c = 0; c < 2; c++) {
            CALayer *cap = _opaqueHitSegments[kHFCornerArcChordSegments + c];
            CGFloat ang = capAngles[c];
            cap.transform = CATransform3DIdentity;
            cap.bounds = CGRectMake(0.0, 0.0, capSize, capSize);
            cap.position = CGPointMake(localCenter.x + rMid * cos(ang),
                                       localCenter.y + rMid * sin(ang));
            cap.cornerRadius = capSize * 0.5;
            cap.masksToBounds = YES;
            cap.backgroundColor = [UIColor clearColor].CGColor;
            cap.hidden = !active;
            HFSetLayerHitTestsAsOpaque(cap, active);
        }
    } else {
        for (CALayer *seg in _opaqueHitSegments) {
            seg.hidden = YES;
            HFSetLayerHitTestsAsOpaque(seg, NO);
        }
        _shapeLayer.hidden = NO;
        if (showDebugRed) {
            _shapeLayer.fillColor = [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:0.34].CGColor;
            _shapeLayer.strokeColor = [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:0.88].CGColor;
            _shapeLayer.lineWidth = 1.2;
        } else {
            _shapeLayer.fillColor = [UIColor colorWithWhite:0.0 alpha:0.01].CGColor;
            _shapeLayer.strokeColor = [UIColor clearColor].CGColor;
            _shapeLayer.lineWidth = 0.0;
        }
    }
    [CATransaction commit];
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || !_strokedHitPath) return NO;
    return CGPathContainsPoint(_strokedHitPath, NULL, point, false);
}

@end

// ============================================================================
// 全屏输入法宿主容器（1:1 全屏尺寸渲染键盘图层，UIKit hitTest 透传，
// 实际键盘按键触摸由 BackBoardd 通过 CALayerHost 直接路由至输入法进程，不阻塞上方小窗与底层 App）
// ============================================================================
@interface HFFullscreenKeyboardContainerView : UIView
@end

@implementation HFFullscreenKeyboardContainerView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    return nil;
}

@end

typedef NS_ENUM(NSInteger, HyperPanMode) {
    HyperPanModeNone = -1,
    HyperPanModeMove = 0,
    HyperPanModeResizeBottomLeft,
    HyperPanModeResizeBottomRight,
    HyperPanModeBottomBar,
};

@interface HyperFloatingViewController () {
    CGPoint _panStartFrameOrigin;
    CGRect _panStartFrame;
    CGPoint _panTouchDownInView;
    CGFloat _resizeStartOffsetW;
    CGSize _lastViewportSize;
    HyperPanMode _pendingPanMode;
    HyperPanMode _panMode;
    HyperFloatingState _stateBeforeDock;
    BOOL _bottomBarHapticFired;
    BOOL _hangUpArmed;
    BOOL _hangUpIsLeft;
    BOOL _skipBackgroundSceneOnRelease;
    UIImpactFeedbackGenerator *_actionHaptic;
    UIPanGestureRecognizer *_panGesture;
    UITapGestureRecognizer *_tapGesture;
    UILongPressGestureRecognizer *_longPressGesture;
    dispatch_source_t _procExitSource;
    UIControl *_miniDoubleTapOverlay;
    dispatch_block_t _miniDoubleTapExpireBlock;
    UIView *_fullscreenExpandBackdropView;
    UIView *_fullscreenExpandSnapshotView;
    BOOL _fullscreenHandoffFinished;
    BOOL _fullscreenVisualReady;
    BOOL _fullscreenAppFrontReady;
    BOOL _fullscreenWaitingTxIdle;
}
@end

@implementation HyperFloatingViewController

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self _cancelMiniDoubleTapOverlay];
    [self _stopProcessExitMonitor];
    [self _cancelCornerArcsTimer];
    [self _cancelShellOutlineTimer];
    [self _invalidateForegroundAssertions];
    [self _invalidateKeyboardExtensionAssertions];
    [self stopObservingLayerManager];
}

- (void)_stopProcessExitMonitor {
    if (_procExitSource) {
        dispatch_source_cancel(_procExitSource);
        _procExitSource = nil;
    }
}

- (void)_startProcessExitMonitorForPid:(pid_t)pid {
    [self _stopProcessExitMonitor];
    if (pid <= 0) return;

    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    if (!source) return;

    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(source, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.hostedPid != pid || strongSelf.currentState == HyperFloatingStateHidden) return;
        HFLog(@"Hosted app process exited (pid=%d, app=%@) -> closing floating window", pid, strongSelf.hostedBundleID);
        [strongSelf dismissWithShrinkAnimation];
    });
    _procExitSource = source;
    dispatch_resume(source);
}

- (void)setHostedPid:(pid_t)hostedPid {
    if (_hostedPid == hostedPid) return;
    _hostedPid = hostedPid;
    if (hostedPid > 0) {
        [self _startProcessExitMonitorForPid:hostedPid];
    } else {
        [self _stopProcessExitMonitor];
    }
}

- (void)_prefsDidReload {
    [self _applyAppearancePreferences];
    [self _updateTouchZonesForSize:self.windowWrapperView.bounds.size expanded:(_currentState == HyperFloatingStateExpanded)];
    if (self.hostedFBScene && self.hostedView && !self.isPresenterFallback) {
        NSArray<UIView *> *kbdViews = nil;
        BOOL hasKbd = NO;
        UIView *newHostView = [self fetchHostViewFromScene:self.hostedFBScene keyboardHostViews:&kbdViews hasKeyboardLayer:&hasKbd];
        if (newHostView && newHostView.subviews.count > 0) {
            [self injectHostView:newHostView keyboardHostViews:kbdViews hasKeyboardLayer:hasKbd isPresenter:NO];
        }
    } else {
        [self _updateFullscreenKeyboardVisibility];
    }
}

- (void)_applyAppearancePreferences {
    if (g_blurBackgroundEnabled) {
        self.containerBlurView.effect = HFAdaptiveFloatingBlurEffect();
        self.containerBlurView.backgroundColor = [UIColor clearColor];
    } else {
        self.containerBlurView.effect = nil;
        self.containerBlurView.backgroundColor = [UIColor systemBackgroundColor];
    }
    if (_currentState == HyperFloatingStateExpanded) {
        [self _setWindowCornerRadius:g_cornerRadius];
    } else if (_currentState == HyperFloatingStateMini) {
        CGRect physical = [self hyperPhysicalScreenBounds];
        UIEdgeInsets safe = [self _safeMarginsForViewportSize:physical.size];
        CGRect logical = [self hyperLogicalScreenBounds];
        CGFloat portraitAspect = (logical.size.width > 0.0) ? (logical.size.height / logical.size.width) : 2.16;
        BOOL isViewportLandscape = (physical.size.width > physical.size.height);
        BOOL isAppLandscape = [self isHostedSceneLandscape];
        CGFloat miniW, miniH;
        if (isAppLandscape) {
            CGFloat maxAvailW = physical.size.width - safe.left - safe.right;
            CGFloat maxAvailH = physical.size.height - safe.top - safe.bottom;
            miniH = g_miniWindowWidth;
            miniW = miniH * portraitAspect;
            if (miniW > maxAvailW) {
                miniW = maxAvailW;
                miniH = miniW / portraitAspect;
            }
            if (miniH > maxAvailH) {
                miniH = maxAvailH;
                miniW = miniH * portraitAspect;
            }
        } else {
            miniW = g_miniWindowWidth;
            miniH = MIN(miniW * portraitAspect, physical.size.height - safe.top - safe.bottom);
            if (isViewportLandscape) miniW = miniH / portraitAspect;
        }
        CGRect f = self.miniFrame;
        f.size = CGSizeMake(miniW, miniH);
        f.origin.x = MAX(safe.left, MIN(f.origin.x, physical.size.width - miniW - safe.right));
        f.origin.y = MAX(safe.top, MIN(f.origin.y, physical.size.height - miniH - safe.bottom));
        self.miniFrame = f;
        self.windowWrapperView.frame = f;
        [self syncSceneFrame];
    }
    if (self.pillDockBtn) {
        self.pillDockBtn.hidden = !g_sideDockingEnabled;
    }
    if (_isPillVisible) {
        CGFloat containerW = self.containerBlurView.bounds.size.width;
        CGFloat pillW = [self _rebuildPillButtonsForWidth:containerW];
        CGFloat targetX = (containerW - pillW) * 0.5;
        self.pillContainer.frame = CGRectMake(targetX, 8.0, pillW, 36.0);
    }
    [self syncSceneFrame];
}

- (void)setWindowFocusedForAssertions:(BOOL)focused {
    [self _updateForegroundAssertionsForExpanded:(focused && _currentState == HyperFloatingStateExpanded)];
}

- (CGRect)hyperLogicalScreenBounds {
    CGRect screenBounds = [UIScreen mainScreen].bounds;
    CGFloat shortSide = MIN(CGRectGetWidth(screenBounds), CGRectGetHeight(screenBounds));
    CGFloat longSide  = MAX(CGRectGetWidth(screenBounds), CGRectGetHeight(screenBounds));
    return CGRectMake(0, 0, shortSide, longSide);
}

- (CGRect)hyperPhysicalScreenBounds {
    if (self.isViewLoaded && self.view.bounds.size.width > 0.0 && self.view.bounds.size.height > 0.0) {
        return self.view.bounds;
    }
    return [UIScreen mainScreen].bounds;
}

- (UIEdgeInsets)_safeMarginsForViewportSize:(CGSize)vpSize {
    if (vpSize.width > vpSize.height) {
        // 横屏四边统一 12pt，与左右边缘完全对齐
        return UIEdgeInsetsMake(12.0, 12.0, 12.0, 12.0);
    }
    return UIEdgeInsetsMake(54.0, 12.0, 45.0, 12.0);
}

// 按屏幕可移动安全区内的相对比例 (rx, ry) 将矩形从旧视口映射到新视口，确保竖->横->竖可逆一致
- (CGRect)_mapRect:(CGRect)oldRect
      fromViewport:(CGSize)oldSize
        toViewport:(CGSize)newSize
       newRectSize:(CGSize)newRectSize {
    UIEdgeInsets oldIn = [self _safeMarginsForViewportSize:oldSize];
    UIEdgeInsets newIn = [self _safeMarginsForViewportSize:newSize];

    CGFloat oldSpanX = oldSize.width  - oldIn.left - oldIn.right  - oldRect.size.width;
    CGFloat oldSpanY = oldSize.height - oldIn.top  - oldIn.bottom - oldRect.size.height;

    CGFloat rx = (oldSpanX > 1.0)
        ? ((oldRect.origin.x - oldIn.left) / oldSpanX)
        : ((oldSize.width > 1.0) ? (CGRectGetMidX(oldRect) / oldSize.width) : 0.5);
    CGFloat ry = (oldSpanY > 1.0)
        ? ((oldRect.origin.y - oldIn.top) / oldSpanY)
        : ((oldSize.height > 1.0) ? (CGRectGetMidY(oldRect) / oldSize.height) : 0.5);

    rx = MAX(0.0, MIN(rx, 1.0));
    ry = MAX(0.0, MIN(ry, 1.0));

    CGFloat newSpanX = MAX(0.0, newSize.width  - newIn.left - newIn.right  - newRectSize.width);
    CGFloat newSpanY = MAX(0.0, newSize.height - newIn.top  - newIn.bottom - newRectSize.height);

    CGFloat newX = newIn.left + rx * newSpanX;
    CGFloat newY = newIn.top  + ry * newSpanY;
    return CGRectMake(newX, newY, newRectSize.width, newRectSize.height);
}

- (UIInterfaceOrientation)hostedSceneInterfaceOrientation {
    FBScene *scene = self.hostedFBScene;
    if (scene) {
        @try {
            if ([scene respondsToSelector:@selector(clientSettings)]) {
                id cs = [scene clientSettings];
                if (cs && [cs respondsToSelector:@selector(interfaceOrientation)]) {
                    UIInterfaceOrientation ori = [cs interfaceOrientation];
                    if (ori >= UIInterfaceOrientationPortrait && ori <= UIInterfaceOrientationLandscapeLeft) {
                        return ori;
                    }
                }
            }
            if ([scene respondsToSelector:@selector(settings)]) {
                id st = [scene settings];
                if (st && [st respondsToSelector:@selector(interfaceOrientation)]) {
                    UIInterfaceOrientation ori = [st interfaceOrientation];
                    if (ori >= UIInterfaceOrientationPortrait && ori <= UIInterfaceOrientationLandscapeLeft) {
                        return ori;
                    }
                }
            }
        } @catch (__unused NSException *e) {}
    }
    return UIInterfaceOrientationPortrait;
}

- (BOOL)isHostedSceneLandscape {
    return UIInterfaceOrientationIsLandscape([self hostedSceneInterfaceOrientation]);
}

- (void)handleHostedSceneOrientationChanged:(UIInterfaceOrientation)orientation {
    if (!self.isViewLoaded || _currentState == HyperFloatingStateHidden) return;
    BOOL toLandscape = UIInterfaceOrientationIsLandscape(orientation);

    CGRect vp = [self hyperPhysicalScreenBounds];
    CGFloat screenW = vp.size.width;
    CGFloat screenH = vp.size.height;
    BOOL isViewportLandscape = (screenW > screenH);
    CGFloat topSafe = isViewportLandscape ? 12.0 : 54.0;
    CGFloat bottomSafe = isViewportLandscape ? 12.0 : 45.0;
    CGRect logical = [self hyperLogicalScreenBounds];
    CGFloat portraitAspect = (logical.size.width > 0.0) ? (logical.size.height / logical.size.width) : 2.16;

    // 同步更新迷你窗与大窗尺寸为目标方向比例
    CGFloat miniW, miniH;
    if (toLandscape) {
        CGFloat maxAvailW = screenW - 24.0;
        CGFloat maxAvailH = screenH - topSafe - bottomSafe;
        miniH = g_miniWindowWidth;
        miniW = miniH * portraitAspect;
        if (miniW > maxAvailW) {
            miniW = maxAvailW;
            miniH = miniW / portraitAspect;
        }
        if (miniH > maxAvailH) {
            miniH = maxAvailH;
            miniW = miniH * portraitAspect;
        }
    } else {
        miniW = g_miniWindowWidth;
        miniH = MIN(miniW * portraitAspect, screenH - topSafe - bottomSafe);
        if (isViewportLandscape) miniW = miniH / portraitAspect;
    }
    CGRect newMini = self.miniFrame;
    newMini.size = CGSizeMake(miniW, miniH);
    newMini.origin.x = MAX(12.0, MIN(newMini.origin.x, screenW - miniW - 12.0));
    newMini.origin.y = MAX(topSafe, MIN(newMini.origin.y, screenH - miniH - bottomSafe));
    self.miniFrame = newMini;

    CGFloat expW, expH;
    if (toLandscape) {
        expW = isViewportLandscape ? MIN(screenW * 0.52, 420.0) : (screenW * 0.86);
        expH = MIN(expW / portraitAspect, screenH - topSafe - bottomSafe);
    } else if (isViewportLandscape) {
        expH = MIN(screenH - topSafe - bottomSafe, 320.0);
        expW = expH / portraitAspect;
    } else {
        expW = screenW * 0.70;
        expH = MIN(expW * portraitAspect, screenH - topSafe - bottomSafe);
    }
    CGPoint curCenter = self.windowWrapperView.center;
    CGRect newExp = CGRectMake(
        MAX(12.0, MIN(curCenter.x - expW * 0.5, screenW - expW - 12.0)),
        MAX(topSafe, MIN(curCenter.y - expH * 0.5, screenH - expH - bottomSafe)),
        expW,
        expH
    );
    self.expandedFrame = newExp;

    if (_currentState == HyperFloatingStateExpanded || _currentState == HyperFloatingStateMini) {
        CGRect target = (_currentState == HyperFloatingStateExpanded) ? newExp : newMini;
        BOOL isExp = (_currentState == HyperFloatingStateExpanded);
        [UIView animateWithDuration:0.32
                              delay:0.0
             usingSpringWithDamping:0.88
              initialSpringVelocity:0.0
                            options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                         animations:^{
            self.windowWrapperView.frame = target;
            self.headerHandleBar.frame = CGRectMake((target.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0);
            [self _layoutBottomChromeForFrame:target expanded:isExp];
            [UIView performWithoutAnimation:^{
                [self _updateTouchZonesForSize:target.size expanded:isExp];
            }];
            [self.view layoutIfNeeded];
            [self syncSceneFrame];
        } completion:nil];
    } else {
        [self syncSceneFrame];
    }
}

// 禁止 UIKit 对 HyperFloatingWindow 做底层自动旋转，避免与 HyperFloatingWindow 手动 transform 叠加导致横屏首帧双重旋转歪 90°
- (BOOL)shouldAutorotate { return NO; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskPortrait; }
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation { return UIInterfaceOrientationPortrait; }

- (void)handleOrientationChange {
    if (!self.isViewLoaded || self.isExpandingToFullscreen) return;
    CGRect vp = [self hyperPhysicalScreenBounds];
    CGSize newSize = vp.size;
    CGFloat screenW = newSize.width;
    CGFloat screenH = newSize.height;
    if (screenW <= 1.0 || screenH <= 1.0) return;

    CGSize oldSize = (_lastViewportSize.width > 1.0 && _lastViewportSize.height > 1.0)
        ? _lastViewportSize
        : newSize;
    BOOL viewportChanged = (fabs(oldSize.width - newSize.width) > 1.0 ||
                            fabs(oldSize.height - newSize.height) > 1.0);

    BOOL isViewportLandscape = (screenW > screenH);
    UIEdgeInsets safe = [self _safeMarginsForViewportSize:newSize];
    CGFloat leftSafe = safe.left;
    CGFloat rightSafe = safe.right;
    CGFloat topSafe = safe.top;
    CGFloat bottomSafe = safe.bottom;

    CGRect logical = [self hyperLogicalScreenBounds];
    CGFloat portraitAspect = (logical.size.width > 0.0) ? (logical.size.height / logical.size.width) : 2.16;
    BOOL isAppLandscape = [self isHostedSceneLandscape];

    CGFloat miniW, miniH;
    if (isAppLandscape) {
        CGFloat maxAvailW = screenW - leftSafe - rightSafe;
        CGFloat maxAvailH = screenH - topSafe - bottomSafe;
        miniH = g_miniWindowWidth;
        miniW = miniH * portraitAspect;
        if (miniW > maxAvailW) {
            miniW = maxAvailW;
            miniH = miniW / portraitAspect;
        }
        if (miniH > maxAvailH) {
            miniH = maxAvailH;
            miniW = miniH * portraitAspect;
        }
    } else {
        miniW = g_miniWindowWidth;
        miniH = MIN(miniW * portraitAspect, screenH - topSafe - bottomSafe);
        if (isViewportLandscape) {
            miniW = miniH / portraitAspect;
        }
    }
    CGSize targetMiniSize = CGSizeMake(miniW, miniH);

    // 迷你小窗：按屏幕相对比例 (rx, ry) 映射位置
    CGRect srcMini = (_currentState == HyperFloatingStateMini) ? self.windowWrapperView.frame : self.miniFrame;
    CGRect mappedMini = viewportChanged
        ? [self _mapRect:srcMini fromViewport:oldSize toViewport:newSize newRectSize:targetMiniSize]
        : CGRectMake(MAX(leftSafe, MIN(srcMini.origin.x, screenW - miniW - rightSafe)),
                     MAX(topSafe, MIN(srcMini.origin.y, screenH - miniH - bottomSafe)),
                     miniW, miniH);
    self.miniFrame = mappedMini;

    // 大窗：先确保尺寸适合新视口安全区，再按屏幕相对比例 (rx, ry) 映射位置
    CGRect srcExp = (_currentState == HyperFloatingStateExpanded) ? self.windowWrapperView.frame : self.expandedFrame;
    CGSize targetExpSize = srcExp.size;
    CGFloat maxExpW = screenW - leftSafe - rightSafe;
    CGFloat maxExpH = screenH - topSafe - bottomSafe;
    if (targetExpSize.width <= 1.0 || targetExpSize.height <= 1.0 ||
        targetExpSize.width > maxExpW || targetExpSize.height > maxExpH) {
        CGFloat expW, expH;
        if (isAppLandscape) {
            expW = isViewportLandscape ? MIN(screenW * 0.52, 420.0) : (screenW * 0.86);
            expH = MIN(expW / portraitAspect, maxExpH);
        } else if (isViewportLandscape) {
            expH = MIN(maxExpH, 320.0);
            expW = expH / portraitAspect;
        } else {
            expW = screenW * 0.70;
            expH = MIN(expW * portraitAspect, maxExpH);
        }
        targetExpSize = CGSizeMake(MIN(expW, maxExpW), MIN(expH, maxExpH));
    }
    CGRect mappedExp = viewportChanged
        ? [self _mapRect:srcExp fromViewport:oldSize toViewport:newSize newRectSize:targetExpSize]
        : CGRectMake(MAX(leftSafe, MIN(srcExp.origin.x, screenW - targetExpSize.width - rightSafe)),
                     MAX(topSafe, MIN(srcExp.origin.y, screenH - targetExpSize.height - bottomSafe)),
                     targetExpSize.width, targetExpSize.height);
    self.expandedFrame = mappedExp;

    if (_currentState == HyperFloatingStateExpanded) {
        self.windowWrapperView.frame = mappedExp;
        self.headerHandleBar.frame = CGRectMake((mappedExp.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0);
        [self _layoutBottomChromeForFrame:mappedExp expanded:YES];
        [self _updateTouchZonesForSize:mappedExp.size expanded:YES];
    } else if (_currentState == HyperFloatingStateMini) {
        self.windowWrapperView.frame = mappedMini;
        [self _layoutBottomChromeForFrame:mappedMini expanded:NO];
        [self _updateTouchZonesForSize:mappedMini.size expanded:NO];
    } else if (_currentState == HyperFloatingStateDockedLeft || _currentState == HyperFloatingStateDockedRight) {
        CGRect srcDock = self.windowWrapperView.frame;
        CGFloat dockSize = (srcDock.size.width > 1.0) ? srcDock.size.width : 48.0;
        CGRect mappedDock = viewportChanged
            ? [self _mapRect:srcDock fromViewport:oldSize toViewport:newSize newRectSize:CGSizeMake(dockSize, dockSize)]
            : CGRectMake(0.0, MAX(topSafe, MIN(srcDock.origin.y, screenH - dockSize - bottomSafe)), dockSize, dockSize);
        CGFloat dockX = (_currentState == HyperFloatingStateDockedLeft) ? (-dockSize * 0.5) : (screenW - dockSize * 0.5);
        self.windowWrapperView.frame = CGRectMake(dockX, mappedDock.origin.y, dockSize, dockSize);
    }

    _lastViewportSize = newSize;

    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    [self syncSceneFrame];
}

- (void)_clearFullscreenKeyboardViews {
    for (UIView *sub in self.fullscreenKeyboardContainer.subviews) {
        [sub removeFromSuperview];
    }
    self.fullscreenKeyboardContainer.hidden = YES;
}

static CGFloat HFKeyboardRotationAngleForOrientation(UIInterfaceOrientation orientation) {
    switch (orientation) {
        case UIInterfaceOrientationLandscapeRight:
            return (CGFloat)M_PI_2;
        case UIInterfaceOrientationLandscapeLeft:
            return (CGFloat)(-M_PI_2);
        case UIInterfaceOrientationPortraitUpsideDown:
            return (CGFloat)M_PI;
        case UIInterfaceOrientationPortrait:
        default:
            return 0.0;
    }
}

/**
 * 独立计算全屏键盘宿主容器的几何与旋转补偿（完全不触碰小窗/窗口横屏逻辑）：
 * 真机实测 _UIKeyboardLayerHostView 内部始终以物理竖屏尺寸 (shortSide × longSide) 渲染，
 * 且键盘内容已按小窗 App 自身方向 (hostedOri) 预旋转在画布边缘。
 * - 双竖屏 / 双横屏：反向抵消 hostedOri 旋转角，1:1 居中摆正于屏幕底部全宽显示；
 * - 主竖 + 小窗横：旋转摆正后按竖屏宽度等宽贴底，并适度拉高纵向比例保证按键可点按；
 * - 主横 + 小窗竖：保持竖屏键盘正向，按 0.80 比例贴底居中显示于横屏内，避免掉出屏幕外。
 */
- (void)_layoutFullscreenKeyboardContainer {
    UIView *container = self.fullscreenKeyboardContainer;
    if (!container) return;

    CGSize viewSize = self.view.bounds.size;
    if (viewSize.width <= 1.0 || viewSize.height <= 1.0) return;

    CGRect logical = [self hyperLogicalScreenBounds];
    CGFloat shortSide = MIN(logical.size.width, logical.size.height);
    CGFloat longSide  = MAX(logical.size.width, logical.size.height);
    if (shortSide <= 1.0 || longSide <= 1.0) {
        shortSide = MIN(viewSize.width, viewSize.height);
        longSide  = MAX(viewSize.width, viewSize.height);
    }

    BOOL isViewportLandscape = (viewSize.width > viewSize.height);
    UIInterfaceOrientation hostedOri = [self hostedSceneInterfaceOrientation];
    BOOL isHostedLandscape = UIInterfaceOrientationIsLandscape(hostedOri);
    CGFloat rotAngle = -HFKeyboardRotationAngleForOrientation(hostedOri);

    CGRect portraitBounds = CGRectMake(0.0, 0.0, shortSide, longSide);
    CGFloat scaleX = 1.0;
    CGFloat scaleY = 1.0;
    CGPoint targetCenter = CGPointMake(viewSize.width * 0.5, viewSize.height * 0.5);

    if (!isViewportLandscape && isHostedLandscape) {
        // 主 App 竖屏 + 小窗横屏：横屏键盘画布旋转摆正后为 longSide × shortSide，
        // 裁剪两侧约 12.5% 安全区空白并居中放大至竖屏全宽，纵向拉伸至接近原生竖屏键盘高度，
        // 以视觉底边居中对齐并抬高 bottomLift 补偿竖屏底部 Home 条/小地球区域
        CGFloat baseScaleX = viewSize.width / longSide;
        CGFloat baseScaleY = MIN(1.0, baseScaleX * 1.55);
        scaleX = baseScaleX * 1.333;
        scaleY = baseScaleY * 1.888;
        CGFloat bottomLift = (self.view.safeAreaInsets.bottom > 0.0) ? 47.1 : 0.0;
        CGFloat offsetX = 0.0;
        targetCenter = CGPointMake(viewSize.width * 0.5 + offsetX,
                                   viewSize.height - bottomLift - (shortSide * 0.5) * scaleY);
    } else if (isViewportLandscape && !isHostedLandscape) {
        // 主 App 横屏 + 小窗竖屏：竖屏键盘画布为 shortSide × longSide，适度缩放后贴底居中防止超出屏幕底部
        scaleX = 0.80;
        scaleY = 0.80;
        targetCenter = CGPointMake(viewSize.width * 0.5, viewSize.height - (longSide * 0.5) * scaleY);
    }

    CGAffineTransform targetTransform = CGAffineTransformConcat(
        CGAffineTransformMakeRotation(rotAngle),
        CGAffineTransformMakeScale(scaleX, scaleY)
    );

    if (!CGSizeEqualToSize(container.bounds.size, portraitBounds.size)) {
        container.bounds = portraitBounds;
    }
    if (!CGPointEqualToPoint(container.center, targetCenter)) {
        container.center = targetCenter;
    }
    if (!CGAffineTransformEqualToTransform(container.transform, targetTransform)) {
        container.transform = targetTransform;
    }
    for (UIView *kbdView in container.subviews) {
        if (!CGRectEqualToRect(kbdView.frame, portraitBounds)) {
            kbdView.frame = portraitBounds;
        }
    }
}

- (BOOL)_shouldKeepKeyboardInWindow {
    if (g_keyboardInWindowEnabled) return YES;
    // 仅在「主 App 竖屏 + 小窗横屏」且未开启「输入法强制拉伸」时，回退为小窗内显示输入法
    if (!g_keyboardForceStretchEnabled) {
        CGRect vp = [self hyperPhysicalScreenBounds];
        BOOL isViewportLandscape = (vp.size.width > vp.size.height);
        BOOL isHostedLandscape = [self isHostedSceneLandscape];
        if (!isViewportLandscape && isHostedLandscape) {
            return YES;
        }
    }
    return NO;
}

- (void)_updateFullscreenKeyboardVisibility {
    BOOL shouldShow = (![self _shouldKeepKeyboardInWindow] &&
                       _currentState == HyperFloatingStateExpanded &&
                       self.fullscreenKeyboardContainer.subviews.count > 0);
    self.fullscreenKeyboardContainer.hidden = !shouldShow;
    if (shouldShow) {
        [self _layoutFullscreenKeyboardContainer];
        [self.view bringSubviewToFront:self.fullscreenKeyboardContainer];
    }
}

#pragma mark - RunningBoard 前台可见性与焦点断言（恢复小窗内官方及第三方输入法触感震动）

- (void)_invalidateAssertionList:(NSArray *)assertions {
    for (id assertion in assertions) {
        @try {
            [assertion invalidate];
        } @catch (__unused NSException *e) {}
    }
}

- (void)_invalidateForegroundAssertions {
    if (self.foregroundAssertions.count == 0) return;
    [self _invalidateAssertionList:self.foregroundAssertions];
    [self.foregroundAssertions removeAllObjects];
    HFLog(@"Invalidated foreground/visibility RBSAssertions");
}

- (void)_invalidateKeyboardExtensionAssertions {
    if (self.keyboardExtensionAssertions.count == 0) return;
    for (NSArray *list in self.keyboardExtensionAssertions.allValues) {
        [self _invalidateAssertionList:list];
    }
    [self.keyboardExtensionAssertions removeAllObjects];
    HFLog(@"Invalidated keyboard extension RBSAssertions");
}

- (NSMutableArray *)_acquireForegroundAssertionsForPid:(pid_t)pid explanationPrefix:(NSString *)prefix {
    Class targetCls = NSClassFromString(@"RBSTarget");
    Class assertCls = NSClassFromString(@"RBSAssertion");
    Class domainAttrCls = NSClassFromString(@"RBSDomainAttribute");
    if (!targetCls || !assertCls || !domainAttrCls) return nil;
    if (![domainAttrCls respondsToSelector:@selector(attributeWithDomain:name:)]) return nil;

    NSMutableArray *acquired = [NSMutableArray array];
    BOOL (^tryOne)(NSString *, NSString *) = ^BOOL(NSString *attrName, NSString *suffix) {
        @try {
            id target = [targetCls targetWithPid:pid];
            id attr = [domainAttrCls attributeWithDomain:@"com.apple.frontboard" name:attrName];
            if (!target || !attr) return NO;

            NSString *exp = [NSString stringWithFormat:@"%@_%@", prefix, suffix];
            RBSAssertion *assertion = [[assertCls alloc] initWithExplanation:exp target:target attributes:@[attr]];
            NSError *err = nil;
            BOOL ok = [assertion acquireWithError:&err];
            if (ok && !err) {
                [acquired addObject:assertion];
                HFLog(@"Acquired %@ com.apple.frontboard:%@ for pid=%d", prefix, attrName, pid);
                return YES;
            }
            HFLog(@"Failed %@ com.apple.frontboard:%@ for pid=%d -> %@", prefix, attrName, pid, err);
            @try { [assertion invalidate]; } @catch (__unused NSException *e) {}
            return NO;
        } @catch (NSException *e) {
            HFLog(@"Exception %@ com.apple.frontboard:%@ for pid=%d -> %@", prefix, attrName, pid, e);
            return NO;
        }
    };

    // 1. 声明 Visibility，使 runningboardd / mediaserverd 识别该进程处于可见态
    tryOne(@"Visibility", @"Visibility");
    // 2. 按优先级赋予前台焦点角色（UserInteractiveFocal），供 CoreHaptics / HapticServer 放行触感反馈
    for (NSString *attrName in @[@"Workspace-ForegroundFocal", @"Workspace-Foreground", @"Bootstrap-Foreground"]) {
        if (tryOne(attrName, @"Focal")) {
            break;
        }
    }
    return acquired;
}

- (void)_updateForegroundAssertionsForExpanded:(BOOL)expanded {
    if (!expanded || self.hostedPid <= 0 || self.hiddenForLockScreen) {
        [self _invalidateForegroundAssertions];
        [self _invalidateKeyboardExtensionAssertions];
        return;
    }
    if (self.foregroundAssertions.count == 0) {
        self.foregroundAssertions = [self _acquireForegroundAssertionsForPid:self.hostedPid explanationPrefix:@"HyperFloat_App"];
    }
    if (self.hasActiveKeyboardLayer) {
        [self _updateKeyboardExtensionAssertionsForActive:YES allowRetry:NO];
    }
}

- (NSArray<NSNumber *> *)_activeKeyboardExtensionPids {
    NSMutableOrderedSet<NSNumber *> *pids = [NSMutableOrderedSet orderedSet];
    @try {
        Class predCls = NSClassFromString(@"RBSProcessPredicate");
        id pred = nil;
        if (predCls && [predCls respondsToSelector:@selector(predicateMatchingExtensionPoint:)]) {
            pred = [predCls predicateMatchingExtensionPoint:@"com.apple.keyboard-service"];
        }
        if (!pred) {
            Class extPredCls = NSClassFromString(@"RBSProcessExtensionPointPredicate");
            if (extPredCls && [extPredCls instancesRespondToSelector:@selector(initWithIdentifier:)]) {
                pred = ((id (*)(id, SEL, id))objc_msgSend)([extPredCls alloc], @selector(initWithIdentifier:), @"com.apple.keyboard-service");
            }
        }
        if (!pred) return @[];

        NSArray *states = nil;
        Class stateCls = NSClassFromString(@"RBSProcessState");
        Class descCls = NSClassFromString(@"RBSProcessStateDescriptor");
        id desc = (descCls && [descCls respondsToSelector:@selector(descriptor)]) ? [descCls descriptor] : nil;

        if (stateCls && [stateCls respondsToSelector:@selector(statesForPredicate:withDescriptor:error:)]) {
            NSError *err = nil;
            states = [stateCls statesForPredicate:pred withDescriptor:desc error:&err];
            if (err) {
                HFLog(@"RBSProcessState statesForPredicate error: %@", err);
            }
        }
        if (!states) {
            Class connCls = NSClassFromString(@"RBSConnection");
            id conn = (connCls && [connCls respondsToSelector:@selector(sharedInstance)]) ? [connCls sharedInstance] : nil;
            if (conn && [conn respondsToSelector:@selector(statesForPredicate:withDescriptor:error:)]) {
                NSError *err = nil;
                states = ((id (*)(id, SEL, id, id, NSError **))objc_msgSend)(conn, @selector(statesForPredicate:withDescriptor:error:), pred, desc, &err);
            }
        }

        for (RBSProcessState *st in states) {
            id handle = [st respondsToSelector:@selector(process)] ? [st process] : nil;
            pid_t p = (handle && [handle respondsToSelector:@selector(pid)]) ? [handle pid] : 0;
            unsigned char ts = [st respondsToSelector:@selector(taskState)] ? [st taskState] : 0;
            // taskState: 1=Unknown/None, 2=Running, 3=Suspended, 4=RunningScheduled
            if (p > 0 && p != self.hostedPid && ts != 1) {
                [pids addObject:@(p)];
            }
        }

        if (pids.count == 0) {
            Class handleCls = NSClassFromString(@"RBSProcessHandle");
            if (handleCls && [handleCls respondsToSelector:@selector(handleForPredicate:error:)]) {
                NSError *err = nil;
                RBSProcessHandle *h = [handleCls handleForPredicate:pred error:&err];
                pid_t p = h ? [h pid] : 0;
                if (p > 0 && p != self.hostedPid) {
                    [pids addObject:@(p)];
                }
            }
        }
    } @catch (NSException *e) {
        HFLog(@"_activeKeyboardExtensionPids exception: %@", e);
    }
    return pids.array;
}

- (void)_updateKeyboardExtensionAssertionsForActive:(BOOL)active allowRetry:(BOOL)allowRetry {
    if (!active || _currentState != HyperFloatingStateExpanded || self.hiddenForLockScreen || self.hostedPid <= 0) {
        [self _invalidateKeyboardExtensionAssertions];
        return;
    }

    NSArray<NSNumber *> *kbdPids = [self _activeKeyboardExtensionPids];
    HFLog(@"Active keyboard-service extension PIDs: %@", kbdPids);

    if (kbdPids.count == 0) {
        if (allowRetry) {
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (strongSelf && strongSelf.hasActiveKeyboardLayer && strongSelf.currentState == HyperFloatingStateExpanded) {
                    [strongSelf _updateKeyboardExtensionAssertionsForActive:YES allowRetry:NO];
                }
            });
        }
        return;
    }

    if (!self.keyboardExtensionAssertions) {
        self.keyboardExtensionAssertions = [NSMutableDictionary dictionary];
    }

    NSSet<NSNumber *> *activeSet = [NSSet setWithArray:kbdPids];
    for (NSNumber *oldPid in [self.keyboardExtensionAssertions.allKeys copy]) {
        if (![activeSet containsObject:oldPid]) {
            [self _invalidateAssertionList:self.keyboardExtensionAssertions[oldPid]];
            [self.keyboardExtensionAssertions removeObjectForKey:oldPid];
        }
    }

    for (NSNumber *pidNum in kbdPids) {
        if (self.keyboardExtensionAssertions[pidNum].count > 0) continue;
        NSMutableArray *list = [self _acquireForegroundAssertionsForPid:pidNum.intValue explanationPrefix:@"HyperFloat_KbdExt"];
        if (list.count > 0) {
            self.keyboardExtensionAssertions[pidNum] = list;
        }
    }
}

- (void)_applyOpaqueHitStyleToBlockerView:(UIView *)v {
    if (!v) return;
    BOOL useOpaqueHit = HFUseOpaqueHitTouchZones();
    v.backgroundColor = useOpaqueHit
        ? [UIColor clearColor]
        : [UIColor colorWithWhite:0.0 alpha:0.01];
    HFSetLayerHitTestsAsOpaque(v.layer, useOpaqueHit && !v.hidden);
}

- (UIView *)_makeRealTouchZoneView {
    UIView *v = [[UIView alloc] initWithFrame:CGRectZero];
    v.userInteractionEnabled = YES;
    v.backgroundColor = HFUseOpaqueHitTouchZones()
        ? [UIColor clearColor]
        : [UIColor colorWithWhite:0.0 alpha:0.01];
    v.layer.cornerRadius = 6.0;
    v.hidden = YES;
    HFSetLayerHitTestsAsOpaque(v.layer, NO);
    return v;
}

- (void)_styleTouchZoneView:(UIView *)v {
    if (!v) return;
    BOOL useOpaqueHit = HFUseOpaqueHitTouchZones();
    if (g_showTouchZoneOverlay) {
        v.backgroundColor = [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:0.34];
        v.layer.borderWidth = 1.2;
        v.layer.borderColor = [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:0.88].CGColor;
    } else {
        v.backgroundColor = useOpaqueHit
            ? [UIColor clearColor]
            : [UIColor colorWithWhite:0.0 alpha:0.01];
        v.layer.borderWidth = 0.0;
        v.layer.borderColor = nil;
    }
    HFSetLayerHitTestsAsOpaque(v.layer, useOpaqueHit && !v.hidden);
}

/**
 * 统一更新 4 个真实触控热区视图（它们本身既是实际接管手势的 View，开启红框时也直接染红，100% 物理一致）
 */
- (void)_updateTouchZonesForSize:(CGSize)sz expanded:(BOOL)expanded {
    [self _applyOpaqueHitStyleToBlockerView:_touchBlockerView];
    [self _applyOpaqueHitStyleToBlockerView:_pillDismissOverlay];

    BOOL expandedActive = (expanded && sz.width > 10.0 && sz.height > 10.0);
    // 顶部横条仅在药丸未展开时激活；底部三控（底条与左右底角）即使药丸展开也常驻最上层，保证随时一拖即响应
    _topTouchOverlay.hidden = (!expandedActive || _isPillVisible);
    _topLeftDragOverlay.hidden = (!expandedActive || _isPillVisible);
    _topRightDragOverlay.hidden = (!expandedActive || _isPillVisible);
    _bottomTouchOverlay.hidden = !expandedActive;
    _bottomLeftCornerOverlay.hidden = !expandedActive;
    _bottomRightCornerOverlay.hidden = !expandedActive;
    _leftDragEdge.frame = CGRectZero;
    _rightDragEdge.frame = CGRectZero;
    HFSetLayerHitTestsAsOpaque(_leftDragEdge.layer, NO);
    HFSetLayerHitTestsAsOpaque(_rightDragEdge.layer, NO);

    if (!expandedActive) {
        HFSetLayerHitTestsAsOpaque(_topTouchOverlay.layer, NO);
        HFSetLayerHitTestsAsOpaque(_topLeftDragOverlay.layer, NO);
        HFSetLayerHitTestsAsOpaque(_topRightDragOverlay.layer, NO);
        HFSetLayerHitTestsAsOpaque(_bottomTouchOverlay.layer, NO);
        [(HFCornerArcTouchView *)_bottomLeftCornerOverlay deactivateOpaqueHitSegments];
        [(HFCornerArcTouchView *)_bottomRightCornerOverlay deactivateOpaqueHitSegments];
        if (_miniDoubleTapOverlay && !_miniDoubleTapOverlay.hidden) {
            BOOL useOpaqueHit = HFUseOpaqueHitTouchZones();
            _miniDoubleTapOverlay.backgroundColor = g_showTouchZoneOverlay
                ? [UIColor colorWithRed:1.0 green:0.15 blue:0.15 alpha:0.32]
                : (useOpaqueHit ? [UIColor clearColor] : [UIColor colorWithWhite:0.0 alpha:0.01]);
            _miniDoubleTapOverlay.layer.borderWidth = g_showTouchZoneOverlay ? 1.5 : 0.0;
            _miniDoubleTapOverlay.layer.borderColor = g_showTouchZoneOverlay
                ? [UIColor colorWithRed:1.0 green:0.0 blue:0.0 alpha:0.9].CGColor
                : nil;
            HFSetLayerHitTestsAsOpaque(_miniDoubleTapOverlay.layer, useOpaqueHit);
            [self.view bringSubviewToFront:_miniDoubleTapOverlay];
        }
        return;
    }

    [_windowWrapperView bringSubviewToFront:_topLeftDragOverlay];
    [_windowWrapperView bringSubviewToFront:_topRightDragOverlay];
    [_windowWrapperView bringSubviewToFront:_topTouchOverlay];
    [_windowWrapperView bringSubviewToFront:_bottomTouchOverlay];
    [_windowWrapperView bringSubviewToFront:_bottomLeftCornerOverlay];
    [_windowWrapperView bringSubviewToFront:_bottomRightCornerOverlay];

    CGFloat topInH     = g_topBarInnerHeight;
    CGFloat topOutH    = g_topBarOuterHeight;
    CGFloat pillW      = g_topBarWidth;
    CGFloat dragInH    = g_topDragBarInnerHeight;
    CGFloat dragOutH   = g_topDragBarOuterHeight;
    CGFloat segW       = MAX(0.0, (sz.width - pillW) * 0.5);
    CGFloat cornerIn   = g_cornerInnerSize;
    CGFloat cornerOut  = g_cornerOuterSize;
    CGFloat barW       = g_bottomBarWidth;
    CGFloat barInH     = g_bottomBarInnerHeight;
    CGFloat barOutH    = g_bottomBarOuterHeight;

    CGFloat pillX = (sz.width - pillW) * 0.5;
    _topTouchOverlay.frame = CGRectMake(pillX, -topOutH, pillW, topInH + topOutH);
    _topLeftDragOverlay.hidden = (_isPillVisible || segW <= 0.5);
    _topRightDragOverlay.hidden = (_isPillVisible || segW <= 0.5);
    if (segW > 0.5) {
        _topLeftDragOverlay.frame = CGRectMake(0.0, -dragOutH, segW, dragInH + dragOutH);
        _topRightDragOverlay.frame = CGRectMake(pillX + pillW, -dragOutH, segW, dragInH + dragOutH);
    } else {
        _topLeftDragOverlay.frame = CGRectZero;
        _topRightDragOverlay.frame = CGRectZero;
    }
    _bottomTouchOverlay.frame = CGRectMake((sz.width - barW) * 0.5, sz.height - barInH, barW, barInH + barOutH);
    [self _styleTouchZoneView:_topTouchOverlay];
    [self _styleTouchZoneView:_topLeftDragOverlay];
    [self _styleTouchZoneView:_topRightDragOverlay];
    [self _styleTouchZoneView:_bottomTouchOverlay];

    // 左右底角使用与外观弧线同形状的加粗弧形带（非正方形），同时驱动真实触控与红框显示
    [(HFCornerArcTouchView *)_bottomLeftCornerOverlay configureForIsLeft:YES
                                                              windowSize:sz
                                                            cornerRadius:28.0
                                                          innerThickness:cornerIn
                                                          outerThickness:cornerOut
                                                            showDebugRed:g_showTouchZoneOverlay];
    [(HFCornerArcTouchView *)_bottomRightCornerOverlay configureForIsLeft:NO
                                                               windowSize:sz
                                                             cornerRadius:28.0
                                                           innerThickness:cornerIn
                                                           outerThickness:cornerOut
                                                             showDebugRed:g_showTouchZoneOverlay];

    [_windowWrapperView bringSubviewToFront:_topTouchOverlay];
    [_windowWrapperView bringSubviewToFront:_bottomTouchOverlay];
    [_windowWrapperView bringSubviewToFront:_bottomLeftCornerOverlay];
    [_windowWrapperView bringSubviewToFront:_bottomRightCornerOverlay];
    if (_miniDoubleTapOverlay && !_miniDoubleTapOverlay.hidden) {
        BOOL useOpaqueHit = HFUseOpaqueHitTouchZones();
        _miniDoubleTapOverlay.backgroundColor = g_showTouchZoneOverlay
            ? [UIColor colorWithRed:1.0 green:0.15 blue:0.15 alpha:0.32]
            : (useOpaqueHit ? [UIColor clearColor] : [UIColor colorWithWhite:0.0 alpha:0.01]);
        _miniDoubleTapOverlay.layer.borderWidth = g_showTouchZoneOverlay ? 1.5 : 0.0;
        _miniDoubleTapOverlay.layer.borderColor = g_showTouchZoneOverlay
            ? [UIColor colorWithRed:1.0 green:0.0 blue:0.0 alpha:0.9].CGColor
            : nil;
        HFSetLayerHitTestsAsOpaque(_miniDoubleTapOverlay.layer, useOpaqueHit);
        [self.view bringSubviewToFront:_miniDoubleTapOverlay];
    }
}

- (void)_setWindowCornerRadius:(CGFloat)radius {
    self.containerBlurView.layer.cornerRadius = radius;
    self.shellOutlineView.layer.cornerRadius = radius + 3.5;
}

#pragma mark - 生命周期与视图搭建

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    CGFloat screenW = [UIScreen mainScreen].bounds.size.width;
    CGFloat screenH = [UIScreen mainScreen].bounds.size.height;
    CGFloat aspect = (screenW > 0) ? (screenH / screenW) : 2.16;

    // 小窗初始尺寸：宽度取自设置，高度按屏幕纵横比计算，默认停靠右上角
    CGFloat miniW = g_miniWindowWidth;
    CGFloat miniH = MIN(miniW * aspect, screenH - 90.0);
    self.miniFrame = CGRectMake(screenW - miniW - 12.0, 70.0, miniW, miniH);

    // 大窗初始尺寸：屏幕宽度 70%（对照小米实测截图比例），居中显示
    CGFloat expW = screenW * 0.70;
    CGFloat expH = expW * aspect;
    self.expandedFrame = CGRectMake((screenW - expW) * 0.5, (screenH - expH) * 0.5, expW, expH);

    // 父容器包装视图：同时承载半透明 PP 手机壳白边与悬浮毛玻璃本体，保证所有位移动画与拖拽 100% 物理绑定、绝不残留错位
    _windowWrapperView = [[UIView alloc] initWithFrame:self.miniFrame];
    _windowWrapperView.backgroundColor = [UIColor clearColor];
    _windowWrapperView.clipsToBounds = NO;
    [self.view addSubview:_windowWrapperView];

    // 挂起态半透明 PP 手机壳质感白色轮廓框（作为父容器底层子视图，外扩 3.5pt 并随父容器自动缩放）
    _shellOutlineView = [[UIView alloc] initWithFrame:CGRectInset(_windowWrapperView.bounds, -3.5, -3.5)];
    _shellOutlineView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _shellOutlineView.userInteractionEnabled = NO;
    _shellOutlineView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    _shellOutlineView.layer.borderWidth = 3.0;
    _shellOutlineView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.68].CGColor;
    _shellOutlineView.layer.cornerRadius = 23.5;
    _shellOutlineView.layer.shadowColor = [UIColor whiteColor].CGColor;
    _shellOutlineView.layer.shadowOpacity = 0.35f;
    _shellOutlineView.layer.shadowRadius = 6.0;
    _shellOutlineView.layer.shadowOffset = CGSizeZero;
    _shellOutlineView.alpha = 0.0;
    [_windowWrapperView addSubview:_shellOutlineView];

    // 统一深浅色自适应半透明毛玻璃容器（浅色半透明白底 / 深色半透明灰黑底）
    UIBlurEffect *blur = g_blurBackgroundEnabled ? HFAdaptiveFloatingBlurEffect() : nil;
    _containerBlurView = [[UIVisualEffectView alloc] initWithEffect:blur];
    if (!g_blurBackgroundEnabled) {
        _containerBlurView.backgroundColor = [UIColor systemBackgroundColor];
    }
    _containerBlurView.frame = _windowWrapperView.bounds;
    _containerBlurView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _containerBlurView.layer.masksToBounds = YES;
    _containerBlurView.layer.shadowColor = [UIColor blackColor].CGColor;
    _containerBlurView.layer.shadowOpacity = 0.3f;
    _containerBlurView.layer.shadowRadius = 20.0;
    _containerBlurView.layer.shadowOffset = CGSizeMake(0.0, 10.0);
    [_windowWrapperView addSubview:_containerBlurView];

    // App Scene 承载视图
    _contentView = [[UIView alloc] initWithFrame:_containerBlurView.bounds];
    _contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _contentView.clipsToBounds = YES;
    [_containerBlurView.contentView addSubview:_contentView];

    // 点击拦截层（用于小窗/贴边态拦截触摸，防止误触 App 内部）
    UIColor *touchHitColor = HFUseOpaqueHitTouchZones()
        ? [UIColor clearColor]
        : [UIColor colorWithWhite:0.0 alpha:0.01];
    _touchBlockerView = [[UIView alloc] initWithFrame:_containerBlurView.bounds];
    _touchBlockerView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self _applyOpaqueHitStyleToBlockerView:_touchBlockerView];
    [_containerBlurView.contentView addSubview:_touchBlockerView];

    // 大窗真实触控热区视图（小药丸居中 + 顶部拖动条左右两段无重叠 + 底部横条 + 左右底角弧形带，与红框完全合一）
    _topTouchOverlay = [self _makeRealTouchZoneView];
    _topLeftDragOverlay = [self _makeRealTouchZoneView];
    _topRightDragOverlay = [self _makeRealTouchZoneView];
    _bottomTouchOverlay = [self _makeRealTouchZoneView];
    _bottomLeftCornerOverlay = [[HFCornerArcTouchView alloc] initWithFrame:CGRectZero];
    _bottomRightCornerOverlay = [[HFCornerArcTouchView alloc] initWithFrame:CGRectZero];
    [_windowWrapperView addSubview:_topLeftDragOverlay];
    [_windowWrapperView addSubview:_topRightDragOverlay];
    [_windowWrapperView addSubview:_topTouchOverlay];
    [_windowWrapperView addSubview:_bottomTouchOverlay];
    [_windowWrapperView addSubview:_bottomLeftCornerOverlay];
    [_windowWrapperView addSubview:_bottomRightCornerOverlay];

    // 顶部居中横条（纯中性灰胶囊，无白边，黑底白底均自然清晰）
    _headerHandleBar = [[UIView alloc] initWithFrame:CGRectMake((self.expandedFrame.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0)];
    _headerHandleBar.layer.cornerRadius = 2.5;
    [_containerBlurView.contentView addSubview:_headerHandleBar];

    // 底部居中横条（小米风格常驻显示：下拉直接全屏，慢拖至顶角挂起，快甩关闭；无白边）
    _bottomHandleBar = [[UIView alloc] initWithFrame:CGRectMake((self.expandedFrame.size.width - 56.0) * 0.5, self.expandedFrame.size.height - 9.0, 56.0, 4.5)];
    _bottomHandleBar.layer.cornerRadius = 2.25;
    _bottomHandleBar.alpha = 0.0;
    _bottomHandleBar.transform = CGAffineTransformMakeScale(0.35, 1.0);
    [_containerBlurView.contentView addSubview:_bottomHandleBar];

    // 底部左右圆弧缩放手柄（小米风格外侧弧线，紧贴窗口底部左右圆角；仅大窗态显示）
    _bottomLeftArcView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 44.0, 44.0)];
    _bottomLeftArcView.userInteractionEnabled = NO;
    _bottomLeftArcView.backgroundColor = [UIColor clearColor];
    _bottomLeftArcView.alpha = 0.0;
    _bottomLeftArcLayer = [CAShapeLayer layer];
    _bottomLeftArcLayer.fillColor = [UIColor clearColor].CGColor;
    _bottomLeftArcLayer.lineWidth = 4.0;
    _bottomLeftArcLayer.lineCap = kCALineCapRound;
    _bottomLeftArcLayer.shadowColor = [UIColor blackColor].CGColor;
    _bottomLeftArcLayer.shadowOpacity = 0.4f;
    _bottomLeftArcLayer.shadowRadius = 3.0;
    _bottomLeftArcLayer.shadowOffset = CGSizeMake(0.0, 1.0);
    // 左下角圆弧（圆心在右上角 (36, 8)，半径 31，从 105° 到 165°）
    UIBezierPath *leftArcPath = [UIBezierPath bezierPathWithArcCenter:CGPointMake(36.0, 8.0)
                                                               radius:31.0
                                                           startAngle:(105.0 * M_PI / 180.0)
                                                             endAngle:(165.0 * M_PI / 180.0)
                                                            clockwise:YES];
    _bottomLeftArcLayer.path = leftArcPath.CGPath;
    [_bottomLeftArcView.layer addSublayer:_bottomLeftArcLayer];
    [self.view addSubview:_bottomLeftArcView];

    _bottomRightArcView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 44.0, 44.0)];
    _bottomRightArcView.userInteractionEnabled = NO;
    _bottomRightArcView.backgroundColor = [UIColor clearColor];
    _bottomRightArcView.alpha = 0.0;
    _bottomRightArcLayer = [CAShapeLayer layer];
    _bottomRightArcLayer.fillColor = [UIColor clearColor].CGColor;
    _bottomRightArcLayer.lineWidth = 4.0;
    _bottomRightArcLayer.lineCap = kCALineCapRound;
    _bottomRightArcLayer.shadowColor = [UIColor blackColor].CGColor;
    _bottomRightArcLayer.shadowOpacity = 0.4f;
    _bottomRightArcLayer.shadowRadius = 3.0;
    _bottomRightArcLayer.shadowOffset = CGSizeMake(0.0, 1.0);
    // 右下角圆弧（圆心在左上角 (8, 8)，半径 31，从 15° 到 75°）
    UIBezierPath *rightArcPath = [UIBezierPath bezierPathWithArcCenter:CGPointMake(8.0, 8.0)
                                                                radius:31.0
                                                            startAngle:(15.0 * M_PI / 180.0)
                                                              endAngle:(75.0 * M_PI / 180.0)
                                                             clockwise:YES];
    _bottomRightArcLayer.path = rightArcPath.CGPath;
    [_bottomRightArcView.layer addSublayer:_bottomRightArcLayer];
    [self.view addSubview:_bottomRightArcView];

    // 全屏大尺寸输入法宿主容器（默认关闭「输入法在小窗内显示」时，以 1:1 全屏尺寸置顶承载键盘图层）
    _fullscreenKeyboardContainer = [[HFFullscreenKeyboardContainerView alloc] initWithFrame:self.view.bounds];
    _fullscreenKeyboardContainer.autoresizingMask = UIViewAutoresizingNone;
    _fullscreenKeyboardContainer.backgroundColor = [UIColor clearColor];
    _fullscreenKeyboardContainer.clipsToBounds = NO;
    _fullscreenKeyboardContainer.hidden = YES;
    [self.view addSubview:_fullscreenKeyboardContainer];

    _actionHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];

    // App 图标视图（用于启动遮罩以及贴边收起时的图标显示）
    _appIconView = [[UIImageView alloc] initWithFrame:CGRectMake(0.0, 0.0, 48.0, 48.0)];
    _appIconView.contentMode = UIViewContentModeScaleAspectFit;
    _appIconView.clipsToBounds = YES;
    _appIconView.alpha = 0.0;
    [_containerBlurView.contentView addSubview:_appIconView];

    // 长按微缩放反馈手势
    _longPressGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
    _longPressGesture.minimumPressDuration = 0.15;
    _longPressGesture.delegate = self;
    [self.view addGestureRecognizer:_longPressGesture];

    // 点击手势（小窗/贴边点击放大，大窗顶部点击呼出/收起胶囊）
    _tapGesture = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    _tapGesture.delegate = self;
    _tapGesture.cancelsTouchesInView = YES;
    [self.view addGestureRecognizer:_tapGesture];

    // 拖动手势（移动小窗/大窗、甩向角落变小窗、拖至侧边收起、上甩关闭）
    _panGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    _panGesture.delegate = self;
    _panGesture.cancelsTouchesInView = YES;
    [self.view addGestureRecognizer:_panGesture];

    // 大窗左右两侧 16pt 拖动热区
    _leftDragEdge = [[UIView alloc] init];
    _leftDragEdge.backgroundColor = touchHitColor;
    [_containerBlurView.contentView addSubview:_leftDragEdge];

    _rightDragEdge = [[UIView alloc] init];
    _rightDragEdge.backgroundColor = touchHitColor;
    [_containerBlurView.contentView addSubview:_rightDragEdge];

    // 胶囊展开时的全小窗点击收回遮罩（展开时拦截小窗内任意位置点击，直接收回胶囊而不误触 App）
    _pillDismissOverlay = [[UIView alloc] initWithFrame:_containerBlurView.bounds];
    _pillDismissOverlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _pillDismissOverlay.hidden = YES;
    [self _applyOpaqueHitStyleToBlockerView:_pillDismissOverlay];
    [_containerBlurView.contentView addSubview:_pillDismissOverlay];

    // 顶部悬浮小胶囊操作栏（采用毛玻璃 + 细描边 + 阴影，确保纯白/纯黑背景下都清晰可辨）
    _pillContainer = [[UIView alloc] initWithFrame:CGRectZero];
    _pillContainer.layer.cornerRadius = 18.0;
    _pillContainer.layer.masksToBounds = NO;
    _pillContainer.layer.shadowColor = [UIColor blackColor].CGColor;
    _pillContainer.layer.shadowOpacity = 0.22f;
    _pillContainer.layer.shadowRadius = 10.0;
    _pillContainer.layer.shadowOffset = CGSizeMake(0.0, 4.0);
    _pillDismissOverlay.hidden = YES;
    [self _applyOpaqueHitStyleToBlockerView:_pillDismissOverlay];
    _pillContainer.hidden = YES;
    _pillContainer.alpha = 0.0;
    [_containerBlurView.contentView addSubview:_pillContainer];

    _pillBlurView = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial]];
    _pillBlurView.frame = _pillContainer.bounds;
    _pillBlurView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _pillBlurView.layer.cornerRadius = 18.0;
    _pillBlurView.layer.masksToBounds = YES;
    _pillBlurView.layer.borderWidth = 0.5;
    [_pillContainer addSubview:_pillBlurView];

    _pillDockBtn       = [self _makePillButtonWithSymbol:@"arrow.left.and.right" action:@selector(_pillDockTapped:)      label:@"靠边"];
    _pillMiniBtn       = [self _makePillButtonWithSymbol:@"arrow.down"           action:@selector(_pillMiniTapped:)      label:@"小窗"];
    _pillDismissBtn    = [self _makePillButtonWithSymbol:@"chevron.up"           action:@selector(_pillDismissTapped:)   label:@"收起"];
    _pillCloseOnlyBtn  = [self _makePillButtonWithSymbol:@"xmark"                action:@selector(_pillCloseOnlyTapped:) label:@"关闭"];
    _pillFullscreenBtn = [self _makePillButtonWithSymbol:@"arrow.up.left.and.arrow.down.right" action:@selector(_pillCloseTapped:) label:@"全屏"];

    _pillStackView = [[UIStackView alloc] initWithArrangedSubviews:@[
        _pillDockBtn, _pillMiniBtn, _pillDismissBtn, _pillCloseOnlyBtn, _pillFullscreenBtn
    ]];
    _pillStackView.axis = UILayoutConstraintAxisHorizontal;
    _pillStackView.distribution = UIStackViewDistributionEqualSpacing;
    _pillStackView.alignment = UIStackViewAlignmentCenter;
    _pillStackView.spacing = 12.0;
    _pillStackView.translatesAutoresizingMaskIntoConstraints = NO;
    [_pillBlurView.contentView addSubview:_pillStackView];

    [NSLayoutConstraint activateConstraints:@[
        [_pillStackView.centerXAnchor constraintEqualToAnchor:_pillBlurView.contentView.centerXAnchor],
        [_pillStackView.centerYAnchor constraintEqualToAnchor:_pillBlurView.contentView.centerYAnchor],
        [_pillStackView.leadingAnchor constraintEqualToAnchor:_pillBlurView.contentView.leadingAnchor constant:14.0],
        [_pillStackView.trailingAnchor constraintEqualToAnchor:_pillBlurView.contentView.trailingAnchor constant:-14.0],
    ]];

    [self _updateAdaptiveChromeAppearance];

    _isPillVisible = NO;
    _currentState = HyperFloatingStateHidden;
    _stateBeforeDock = HyperFloatingStateExpanded;
    _retryCount = 0;
    _presenterRetryCount = 0;
    _isPresenterFallback = NO;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(_prefsDidReload)
                                                 name:kHFPrefsReloadedNotification
                                               object:nil];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self syncSceneFrame];
}

#pragma mark - 手势代理（控制大窗热区，避免拦截 App 内部正常点击）

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (_miniDoubleTapOverlay && !_miniDoubleTapOverlay.hidden && touch.view == _miniDoubleTapOverlay) {
        return NO;
    }
    CGPoint ptInSelf = [touch locationInView:self.view];

    // 非大窗态（小窗/贴边态）整个容器都响应点击、长按与拖动
    if (_currentState != HyperFloatingStateExpanded) {
        CGRect hitArea = CGRectInset(self.windowWrapperView.frame, -24.0, -24.0);
        if (!CGRectContainsPoint(hitArea, ptInSelf)) {
            return NO;
        }
        if (gestureRecognizer == _panGesture) {
            _pendingPanMode = HyperPanModeMove;
            _panTouchDownInView = ptInSelf;
        }
        return YES;
    }

    UIView *v = touch.view;
    if (gestureRecognizer == _tapGesture) {
        if (_isPillVisible) {
            CGPoint pt = [touch locationInView:self.windowWrapperView];
            return CGRectContainsPoint(self.windowWrapperView.bounds, pt) && !CGRectContainsPoint(_pillContainer.frame, pt);
        }
        // 大窗态小药丸热区点击呼出胶囊；开启左右空白缩小开关后，顶部拖动条左右两段也响应点击
        if (v == _topTouchOverlay) return YES;
        if (g_tapTopBarSideMini && (v == _topLeftDragOverlay || v == _topRightDragOverlay)) return YES;
        return NO;
    }

    if (gestureRecognizer == _panGesture) {
        // 底部三控优先于小药丸：即使药丸正在展开，触碰左下角/右下角/底条时立即收起药丸并直接跟手拖动
        _panTouchDownInView = ptInSelf;
        if (v == _bottomLeftCornerOverlay) {
            if (_isPillVisible) [self hidePillForBottomInteraction];
            _pendingPanMode = HyperPanModeResizeBottomLeft;
            return YES;
        }
        if (v == _bottomRightCornerOverlay) {
            if (_isPillVisible) [self hidePillForBottomInteraction];
            _pendingPanMode = HyperPanModeResizeBottomRight;
            return YES;
        }
        if (v == _bottomTouchOverlay) {
            if (_isPillVisible) [self hidePillForBottomInteraction];
            _pendingPanMode = HyperPanModeBottomBar;
            return YES;
        }
        if (_isPillVisible) {
            _pendingPanMode = HyperPanModeNone;
            return NO;
        }
        if (v == _topTouchOverlay || v == _topLeftDragOverlay || v == _topRightDragOverlay) {
            _pendingPanMode = HyperPanModeMove;
            return YES;
        }
        _pendingPanMode = HyperPanModeNone;
        return NO;
    }

    if (gestureRecognizer == _longPressGesture) {
        if (_isPillVisible) return NO;
        return (v == _topTouchOverlay || v == _topLeftDragOverlay || v == _topRightDragOverlay);
    }

    return NO;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

#pragma mark - 边框深浅色适配

- (UIColor *)adaptiveBorderColor {
    BOOL isDark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    return [UIColor colorWithWhite:(isDark ? 0.0 : 1.0) alpha:0.45];
}

#pragma mark - LayerManager KVO（监听键盘弹出/图层变化，实时重建 LayerHostView）

- (void)startObservingLayerManager:(id)layerManager {
    [self stopObservingLayerManager];
    if (!layerManager) return;
    self.observedLayerManager = layerManager;
    @try {
        [layerManager addObserver:self forKeyPath:@"layers" options:NSKeyValueObservingOptionNew context:NULL];
    } @catch (NSException *e) {
        HFLog(@"startObservingLayerManager exception: %@", e);
    }
}

- (void)stopObservingLayerManager {
    if (self.observedLayerManager) {
        @try {
            [self.observedLayerManager removeObserver:self forKeyPath:@"layers"];
        } @catch (NSException *e) {
            HFLog(@"stopObservingLayerManager exception: %@", e);
        }
        self.observedLayerManager = nil;
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary<NSKeyValueChangeKey, id> *)change context:(void *)context {
    if ([keyPath isEqualToString:@"layers"] && object == self.observedLayerManager) {
        if (![NSThread isMainThread]) {
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf observeValueForKeyPath:keyPath ofObject:object change:change context:context];
            });
            return;
        }
        // 当 Scene 的 layers 发生变化（例如输入法键盘弹出/收起、外部图层变化）时重新拉取 LayerHostView
        if (self.hostedFBScene && self.hostedView && !self.isPresenterFallback) {
            NSArray<UIView *> *kbdViews = nil;
            BOOL hasKbd = NO;
            UIView *newHostView = [self fetchHostViewFromScene:self.hostedFBScene keyboardHostViews:&kbdViews hasKeyboardLayer:&hasKbd];
            if (newHostView && newHostView.subviews.count > 0) {
                [self injectHostView:newHostView keyboardHostViews:kbdViews hasKeyboardLayer:hasKbd isPresenter:NO];
            }
        }
    }
}

#pragma mark - 自然 FBScene 激活与图层提取（PullOver-X 键盘与图层托管核心）

- (void)ensureSceneActive:(FBScene *)scene {
    if (!scene) return;
    @try {
        if ([scene respondsToSelector:@selector(updateSettingsWithBlock:)]) {
            [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                HFSanitizeHostedSceneSettings(settings, scene.identifier);
                if ([settings respondsToSelector:@selector(setForeground:)]) {
                    settings.foreground = YES;
                }
                if ([settings respondsToSelector:@selector(setOccluded:)]) {
                    settings.occluded = NO;
                }
                if ([settings respondsToSelector:@selector(setDeactivationReasons:)]) {
                    settings.deactivationReasons = 0;
                }
                if ([settings respondsToSelector:@selector(setBackgrounded:)]) {
                    settings.backgrounded = NO;
                }
                if ([settings respondsToSelector:@selector(setSuspended:)]) {
                    settings.suspended = NO;
                }
            }];
        }

        if ([scene respondsToSelector:@selector(_scene)]) {
            id uiScene = ((id (*)(id, SEL))objc_msgSend)(scene, @selector(_scene));
            Class uiSceneClass = NSClassFromString(@"UIScene");
            if (uiSceneClass && [uiScene isKindOfClass:uiSceneClass]) {
                if ([uiScene respondsToSelector:@selector(_prepareForResume)]) {
                    [uiScene _prepareForResume];
                }
                if ([uiScene respondsToSelector:@selector(_readySceneForConnection)]) {
                    [uiScene _readySceneForConnection];
                }
            }
        }
    } @catch (NSException *e) {
        HFLog(@"ensureSceneActive exception: %@", e);
    }
}

/**
 * 从自然 FBScene 提取所有渲染图层并构建托管视图：
 * - 键盘图层（isKeyboardLayer / isKeyboardProxyLayer / Keyboard externalSceneID）：
 *   - 开启「输入法在小窗内显示」时，放入小窗 container 内随小窗等比缩放显示；
 *   - 关闭（默认）时，分离至 outKeyboardViews，由全屏 1:1 容器承载大尺寸系统输入法；
 * - 外部 Scene 图层（externalSceneID != nil）：使用 _UIExternalSceneLayerHostView(initWithSceneLayer:parentScene:)；
 * - 普通上下文图层：使用 _UIContextLayerHostView(initWithSceneLayer:)。
 */
- (UIView *)fetchHostViewFromScene:(FBScene *)scene keyboardHostViews:(NSArray<UIView *> **)outKeyboardViews hasKeyboardLayer:(BOOL *)outHasKeyboardLayer {
    if (outKeyboardViews) {
        *outKeyboardViews = nil;
    }
    if (outHasKeyboardLayer) {
        *outHasKeyboardLayer = NO;
    }
    if (!scene) return nil;

    id layerManager = nil;
    for (NSString *key in @[@"_layerManager", @"layerManager"]) {
        @try {
            layerManager = [scene valueForKey:key];
            if (layerManager) break;
        } @catch (__unused NSException *e) {}
    }

    NSArray *layers = nil;
    if (layerManager) {
        @try {
            id raw = [layerManager valueForKey:@"layers"];
            if ([raw isKindOfClass:[NSArray class]]) {
                layers = (NSArray *)raw;
            } else if ([raw isKindOfClass:[NSSet class]]) {
                layers = [(NSSet *)raw allObjects];
            } else if ([raw respondsToSelector:@selector(array)]) {
                layers = [raw performSelector:@selector(array)];
            }
        } @catch (__unused NSException *e) {}
    }

    if (!layers || layers.count == 0) {
        @try {
            id raw = [scene valueForKey:@"layers"];
            if ([raw isKindOfClass:[NSArray class]]) {
                layers = (NSArray *)raw;
            } else if ([raw isKindOfClass:[NSSet class]]) {
                layers = [(NSSet *)raw allObjects];
            } else if ([raw respondsToSelector:@selector(array)]) {
                layers = [raw performSelector:@selector(array)];
            }
        } @catch (__unused NSException *e) {}
    }

    if (!layers || layers.count == 0) {
        return nil;
    }

    UIView *container = [[UIView alloc] initWithFrame:self.contentView.bounds];
    container.backgroundColor = [UIColor clearColor];
    container.clipsToBounds = YES;
    // 禁止 autoresizingMask：hostedView 由 syncSceneFrame 通过 bounds/center/transform 精确驱动（含横屏旋转），
    // 若保留 FlexibleWidth|Height 会在 transform 非单位矩阵时被 UIKit 布局系统破坏几何导致画面偏移/半屏
    container.autoresizingMask = UIViewAutoresizingNone;

    NSMutableArray<UIView *> *kbdViews = [NSMutableArray array];
    BOOL foundAnyKeyboardLayer = NO;
    BOOL keepKeyboardInWindow = [self _shouldKeepKeyboardInWindow];
    CGRect screenBounds = [UIScreen mainScreen].bounds;

    Class contextHostCls  = NSClassFromString(@"_UIContextLayerHostView");
    Class keyboardHostCls = NSClassFromString(@"_UIKeyboardLayerHostView");
    Class externalHostCls = NSClassFromString(@"_UIExternalSceneLayerHostView");

    SEL initContextSel  = NSSelectorFromString(@"initWithSceneLayer:");
    SEL initKeyboardSel = NSSelectorFromString(@"initWithKeyboardLayer:owningScene:");
    SEL initExternalSel = NSSelectorFromString(@"initWithSceneLayer:parentScene:");

    for (id layer in layers) {
        @try {
            id externalSceneID = nil;
            if ([layer respondsToSelector:@selector(externalSceneID)]) {
                externalSceneID = ((id (*)(id, SEL))objc_msgSend)(layer, @selector(externalSceneID));
            }

            UIView *layerHost = nil;
            BOOL isKbd = ([layer respondsToSelector:@selector(isKeyboardLayer)] &&
                          ((BOOL (*)(id, SEL))objc_msgSend)(layer, @selector(isKeyboardLayer)));
            BOOL isKbdProxy = ([layer respondsToSelector:@selector(isKeyboardProxyLayer)] &&
                               ((BOOL (*)(id, SEL))objc_msgSend)(layer, @selector(isKeyboardProxyLayer)));
            BOOL isKbdExternal = ([externalSceneID isKindOfClass:[NSString class]] &&
                                  ([(NSString *)externalSceneID rangeOfString:@"Keyboard" options:NSCaseInsensitiveSearch].location != NSNotFound));
            BOOL isAnyKeyboardLayer = (isKbd || isKbdProxy || isKbdExternal);
            if (isAnyKeyboardLayer) {
                foundAnyKeyboardLayer = YES;
            }

            if (isKbd && keyboardHostCls && [keyboardHostCls instancesRespondToSelector:initKeyboardSel]) {
                layerHost = ((id (*)(id, SEL, id, id))objc_msgSend)([keyboardHostCls alloc], initKeyboardSel, layer, scene);
            } else if (externalSceneID && externalHostCls && [externalHostCls instancesRespondToSelector:initExternalSel]) {
                layerHost = ((id (*)(id, SEL, id, id))objc_msgSend)([externalHostCls alloc], initExternalSel, layer, scene);
            } else if (contextHostCls && [contextHostCls instancesRespondToSelector:initContextSel]) {
                layerHost = ((id (*)(id, SEL, id))objc_msgSend)([contextHostCls alloc], initContextSel, layer);
            }

            if (layerHost) {
                if (isAnyKeyboardLayer && !keepKeyboardInWindow) {
                    layerHost.frame = screenBounds;
                    layerHost.autoresizingMask = UIViewAutoresizingNone;
                    layerHost.clipsToBounds = NO;
                    [kbdViews addObject:layerHost];
                } else {
                    if (isAnyKeyboardLayer) {
                        objc_setAssociatedObject(layerHost, "hfInWindowKeyboardLayer", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        layerHost.autoresizingMask = UIViewAutoresizingNone;
                        layerHost.clipsToBounds = NO;
                    } else {
                        layerHost.frame = container.bounds;
                        layerHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                        layerHost.clipsToBounds = YES;
                    }
                    [container addSubview:layerHost];
                }
            }
        } @catch (NSException *e) {
            HFLog(@"fetchHostViewFromScene layer error: %@", e);
        }
    }

    if (outKeyboardViews) {
        *outKeyboardViews = kbdViews;
    }
    if (outHasKeyboardLayer) {
        *outHasKeyboardLayer = foundAnyKeyboardLayer;
    }
    HFLog(@"fetchHostViewFromScene: contentLayers=%lu, fullscreenKeyboardLayers=%lu, hasKeyboard=%d (inWindow=%d)",
          (unsigned long)container.subviews.count, (unsigned long)kbdViews.count, foundAnyKeyboardLayer, g_keyboardInWindowEnabled);

    return (container.subviews.count > 0) ? container : nil;
}

- (void)retryFetchHostView:(FBScene *)scene maxAttempts:(NSInteger)maxAttempts delay:(NSTimeInterval)delay {
    if (!scene || self.retryCount >= maxAttempts) {
        if (self.isCustomScene) {
            // 自定义 Scene 多次重试无图层，销毁之并回退查找自然 Scene
            if (self.hostedFBScene) {
                Class smCls = NSClassFromString(@"FBSceneManager");
                id sm = smCls ? [smCls sharedInstance] : nil;
                if (sm && self.sceneID && [sm respondsToSelector:@selector(destroyScene:withTransitionContext:)]) {
                    [sm destroyScene:self.sceneID withTransitionContext:nil];
                }
                self.hostedFBScene = nil;
            }
            self.isCustomScene = NO;
            FBScene *natural = [self findExistingSceneForBundleID:self.hostedBundleID application:nil];
            if (natural) {
                [self setupHostedScene:natural isCustom:NO maxAttempts:10];
            } else {
                [self fallbackToPresenter:scene];
            }
        } else {
            [self fallbackToPresenter:scene];
        }
        return;
    }

    self.retryCount += 1;

    // 若当前在用自定义 Scene，重试期间如果系统自然 Scene 已就绪，则优先切回自然 Scene
    if (self.isCustomScene && self.hostedBundleID) {
        FBScene *natural = [self findExistingSceneForBundleID:self.hostedBundleID application:nil];
        if (natural) {
            HFLog(@"Switching from custom scene to natural scene: %@", natural.identifier);
            if (self.hostedFBScene) {
                Class smCls = NSClassFromString(@"FBSceneManager");
                id sm = smCls ? [smCls sharedInstance] : nil;
                if (sm && self.sceneID && [sm respondsToSelector:@selector(destroyScene:withTransitionContext:)]) {
                    [sm destroyScene:self.sceneID withTransitionContext:nil];
                }
                self.hostedFBScene = nil;
            }
            self.isCustomScene = NO;
            self.sceneID = nil;
            [self setupHostedScene:natural isCustom:NO maxAttempts:10];
            return;
        }
    }

    [self ensureSceneActive:scene];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.hostedFBScene != scene) return;
        NSArray<UIView *> *kbdViews = nil;
        BOOL hasKbd = NO;
        UIView *hostView = [self fetchHostViewFromScene:scene keyboardHostViews:&kbdViews hasKeyboardLayer:&hasKbd];
        if (hostView && hostView.subviews.count > 0) {
            [self injectHostView:hostView keyboardHostViews:kbdViews hasKeyboardLayer:hasKbd isPresenter:NO];
        } else {
            [self retryFetchHostView:scene maxAttempts:maxAttempts delay:0.15];
        }
    });
}

- (void)injectHostView:(UIView *)hostView isPresenter:(BOOL)isPresenter {
    [self injectHostView:hostView keyboardHostViews:nil hasKeyboardLayer:NO isPresenter:isPresenter];
}

- (void)injectHostView:(UIView *)hostView keyboardHostViews:(NSArray<UIView *> *)keyboardViews hasKeyboardLayer:(BOOL)hasKeyboardLayer isPresenter:(BOOL)isPresenter {
    if (!hostView) return;

    [self stopObservingLayerManager];

    for (UIView *sub in self.contentView.subviews) {
        [sub removeFromSuperview];
    }
    [self _clearFullscreenKeyboardViews];

    if (self.scenePresenter && !isPresenter) {
        [self.scenePresenter deactivate];
        [self.scenePresenter invalidate];
        self.scenePresenter = nil;
    }

    hostView.transform = CGAffineTransformIdentity;
    hostView.autoresizingMask = UIViewAutoresizingNone;
    hostView.frame = self.contentView.bounds;
    hostView.clipsToBounds = YES;
    hostView.backgroundColor = [UIColor clearColor];
    [self.contentView addSubview:hostView];
    [self.contentView sendSubviewToBack:hostView];

    if (!isPresenter && ![self _shouldKeepKeyboardInWindow] && keyboardViews.count > 0) {
        for (UIView *kbdView in keyboardViews) {
            kbdView.autoresizingMask = UIViewAutoresizingNone;
            [self.fullscreenKeyboardContainer addSubview:kbdView];
        }
        [self _layoutFullscreenKeyboardContainer];
    }

    self.hostedView = hostView;
    self.isPresenterFallback = isPresenter;
    self.hasActiveKeyboardLayer = (!isPresenter && hasKeyboardLayer);
    [self syncSceneFrame];
    [self _updateFullscreenKeyboardVisibility];
    [self _updateKeyboardExtensionAssertionsForActive:self.hasActiveKeyboardLayer allowRetry:YES];

    // 贴边单图标态下绝不淡出 appIconView 或显示 contentView，彻底修复 KVO 刷新图层导致贴边图标消失变回 App 画面的 Bug
    BOOL isDocked = (_currentState == HyperFloatingStateDockedLeft || _currentState == HyperFloatingStateDockedRight);
    if (isDocked) {
        self.appIconView.alpha = 1.0;
        self.contentView.alpha = 0.0;
        [_containerBlurView.contentView bringSubviewToFront:_appIconView];
    } else if (self.appIconView.alpha > 0.01) {
        // 仅在非贴边态下淡出启动图标遮罩，显现真实画面
        [UIView animateWithDuration:0.18 delay:0.0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            self.appIconView.alpha = 0.0;
            self.contentView.alpha = 1.0;
        } completion:nil];
    }

    // 非 Presenter 回退模式下，重新挂载 LayerManager KVO 以监听键盘图层
    if (!isPresenter && self.hostedFBScene) {
        id layerManager = nil;
        for (NSString *key in @[@"_layerManager", @"layerManager"]) {
            @try {
                layerManager = [self.hostedFBScene valueForKey:key];
                if (layerManager) break;
            } @catch (__unused NSException *e) {}
        }
        if (layerManager) {
            [self startObservingLayerManager:layerManager];
        }
    }
}

#pragma mark - Presenter 回退机制

- (void)fallbackToPresenter:(FBScene *)scene {
    if ((self.hostedView && !self.isPresenterFallback) || self.scenePresenter) {
        return;
    }
    if (!scene || ![scene respondsToSelector:@selector(uiPresentationManager)]) {
        return;
    }

    id presentationManager = [scene uiPresentationManager];
    if (!presentationManager) return;

    NSString *presenterID = [NSString stringWithFormat:@"hypercc-presenter-%@", self.sceneID ?: @"unknown"];
    HFLog(@"Falling back to _UIScenePresenter: %@", presenterID);
    self.scenePresenter = [presentationManager createPresenterWithIdentifier:presenterID];
    if (!self.scenePresenter) return;

    [self.scenePresenter modifyPresentationContext:^(id context) {
        if ([context respondsToSelector:@selector(setAppearanceStyle:)]) {
            ((void (*)(id, SEL, NSUInteger))objc_msgSend)(context, @selector(setAppearanceStyle:), 0);
        }
    }];

    @try {
        SEL updateClientSel = NSSelectorFromString(@"_updateClientSettings");
        if ([self.scenePresenter respondsToSelector:updateClientSel]) {
            ((void (*)(id, SEL))objc_msgSend)(self.scenePresenter, updateClientSel);
        }
    } @catch (__unused NSException *e) {}

    [self.scenePresenter activate];
    self.presenterRetryCount = 0;
    [self performSelector:@selector(attemptPresenterInjection) withObject:nil afterDelay:0.1];
}

- (void)attemptPresenterInjection {
    if (!self.scenePresenter || self.presenterRetryCount > 4) return;
    self.presenterRetryCount += 1;

    UIView *presView = self.scenePresenter.presentationView;
    if (presView) {
        [self injectHostView:presView isPresenter:YES];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self syncSceneFrame];
            [self.hostedView setNeedsDisplay];
        });
        self.presenterRetryCount = 5;
    } else {
        [self performSelector:@selector(attemptPresenterInjection) withObject:nil afterDelay:0.2];
    }
}

#pragma mark - 查找自然 Scene 与创建自定义 Scene

- (FBScene *)findExistingSceneForBundleID:(NSString *)bundleID application:(id)application {
    if (bundleID.length == 0) return nil;

    Class smCls = NSClassFromString(@"FBSceneManager");
    id sm = (smCls && [smCls respondsToSelector:@selector(sharedInstance)]) ? [smCls sharedInstance] : nil;

    __block FBScene *bestScene = nil;
    __block NSInteger bestScore = NSIntegerMin;

    if (sm && [sm respondsToSelector:@selector(enumerateScenesWithBlock:)]) {
        [sm enumerateScenesWithBlock:^(FBScene *scene) {
            if (![scene respondsToSelector:@selector(identifier)]) return;
            NSString *ident = scene.identifier;
            if (!ident || ![ident containsString:bundleID] || [ident containsString:@"hypercc"]) return;
            if ([scene respondsToSelector:@selector(isValid)] && ![scene isValid]) return;

            // 评分优先匹配 "bundleID-" 前缀的主场景，且有效/活跃/前台加权
            NSInteger score = [ident hasPrefix:[bundleID stringByAppendingString:@"-"]] ? 100 : 10;
            if ([scene respondsToSelector:@selector(isValid)] && [scene isValid]) score += 10;
            if ([scene respondsToSelector:@selector(isActive)] && [scene isActive]) score += 5;
            if ([scene respondsToSelector:@selector(isForeground)] && [scene isForeground]) score += 20;

            if (score > bestScore) {
                bestScore = score;
                bestScene = scene;
            }
        }];
    }

    if (bestScene) return bestScene;

    // 兜底：直接从 SBApplication 获取主场景
    if (application) {
        if ([application respondsToSelector:@selector(mainSceneHandle)]) {
            id handle = [application mainSceneHandle];
            if (handle && [handle respondsToSelector:@selector(scene)]) {
                FBScene *s = [(SBApplicationSceneHandle *)handle scene];
                if (s) return s;
            }
        }
        if ([application respondsToSelector:@selector(mainScene)]) {
            FBScene *s = [application mainScene];
            if (s) return s;
        }
        @try {
            FBScene *s = [application valueForKey:@"_mainScene"];
            if (s) return s;
            s = [application valueForKey:@"scene"];
            if (s) return s;
        } @catch (__unused NSException *e) {}
    }

    return nil;
}

- (BOOL)fetchHostViewImmediatelyIfReady {
    FBScene *scene = self.hostedFBScene;
    if (!scene) return NO;
    if (self.hostedView && self.hostedView.superview == self.contentView) return YES;
    NSArray<UIView *> *kbdViews = nil;
    BOOL hasKbd = NO;
    UIView *hostView = [self fetchHostViewFromScene:scene keyboardHostViews:&kbdViews hasKeyboardLayer:&hasKbd];
    if (hostView && hostView.subviews.count > 0) {
        [self injectHostView:hostView keyboardHostViews:kbdViews hasKeyboardLayer:hasKbd isPresenter:NO];
        return YES;
    }
    return NO;
}

- (void)setupHostedScene:(FBScene *)scene isCustom:(BOOL)isCustom maxAttempts:(NSInteger)maxAttempts {
    if (!scene) return;
    self.sceneID = scene.identifier;
    self.hostedFBScene = scene;
    self.isCustomScene = isCustom;
    HFLog(@"setupHostedScene: %@ (isCustom=%d, maxAttempts=%ld)", self.sceneID, isCustom, (long)maxAttempts);

    [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        HFSanitizeHostedSceneSettings(settings, scene.identifier);
        if ([settings respondsToSelector:@selector(setForeground:)]) settings.foreground = YES;
        if ([settings respondsToSelector:@selector(setOccluded:)]) settings.occluded = NO;
        if ([settings respondsToSelector:@selector(setDeactivationReasons:)]) settings.deactivationReasons = 0;
        if ([settings respondsToSelector:@selector(setBackgrounded:)]) settings.backgrounded = NO;
        if ([settings respondsToSelector:@selector(setSuspended:)]) settings.suspended = NO;
    }];

    [self ensureSceneActive:scene];

    self.retryCount = 0;
    self.presenterRetryCount = 0;
    self.isPresenterFallback = NO;

    // 延迟 0.1s（100,000,000 ns）后开始尝试拉取 LayerHostView（若已被同步立即拉取则跳过）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.hostedFBScene != scene || self.hostedView != nil) return;
        [self retryFetchHostView:scene maxAttempts:maxAttempts delay:0.15];
    });
}

- (FBScene *)createCustomSceneForApp:(id)app bundleID:(NSString *)bundleID {
    if (!g_customSceneEnabled) return nil;
    self.isCustomScene = YES;

    Class rbsIdCls     = NSClassFromString(@"RBSProcessIdentity");
    Class rbsPredCls   = NSClassFromString(@"RBSProcessPredicate");
    Class fbProcMgrCls = NSClassFromString(@"FBProcessManager");
    Class fbSceneMgrCls= NSClassFromString(@"FBSceneManager");
    Class defCls       = NSClassFromString(@"FBSMutableSceneDefinition");
    Class sceneIdCls   = NSClassFromString(@"FBSSceneIdentity");
    Class clientIdCls  = NSClassFromString(@"FBSSceneClientIdentity");
    Class specCls      = NSClassFromString(@"UIApplicationSceneSpecification");
    Class paramsCls    = NSClassFromString(@"FBSMutableSceneParameters");
    Class handleCls    = NSClassFromString(@"RBSProcessHandle");
    Class cornerCls    = NSClassFromString(@"BSCornerRadiusConfiguration");

    if (!rbsIdCls || !fbProcMgrCls || !fbSceneMgrCls || !defCls || !sceneIdCls || !clientIdCls || !specCls || !paramsCls) {
        return nil;
    }

    @try {
        id procIdentity = [rbsIdCls identityForEmbeddedApplicationIdentifier:bundleID];
        id predicate = [rbsPredCls predicateMatchingIdentity:procIdentity];
        id procMgr = [fbProcMgrCls sharedInstance];
        RBSProcessHandle *handle = [handleCls handleForPredicate:predicate error:nil];
        if (handle) {
            self.hostedPid = [handle pid];
            if (bundleID.length && self.hostedPid > 0) {
                g_hostedPids[bundleID] = @(self.hostedPid);
            }
            if ([handle respondsToSelector:@selector(auditToken)] && [procMgr respondsToSelector:@selector(registerProcessForAuditToken:)]) {
                audit_token_t token = [handle auditToken];
                [procMgr registerProcessForAuditToken:token];
            }
        }

        self.sceneID = [NSString stringWithFormat:@"hypercc-scene-%@-%@", bundleID, @(arc4random())];

        FBSMutableSceneDefinition *definition = [defCls definition];
        definition.identity = [sceneIdCls identityForIdentifier:self.sceneID];
        definition.clientIdentity = [clientIdCls identityForProcessIdentity:procIdentity];
        definition.specification = [specCls specification];

        Class settingsCls = NSClassFromString(@"UIMutableApplicationSceneSettings");
        Class clientSettingsCls = NSClassFromString(@"UIMutableApplicationSceneClientSettings");
        if (!settingsCls || !clientSettingsCls) return nil;

        FBSMutableSceneParameters *params = [paramsCls parametersForSpecification:definition.specification];
        UIMutableApplicationSceneSettings *settings = [[settingsCls alloc] init];
        settings.canShowAlerts = YES;
        if (cornerCls) {
            id cornerConfig = [[cornerCls alloc] initWithTopLeft:g_cornerRadius bottomLeft:g_cornerRadius bottomRight:g_cornerRadius topRight:g_cornerRadius];
            [settings setCornerRadiusConfiguration:cornerConfig];
        }
        [settings setDisplayConfiguration:[[UIScreen mainScreen] displayConfiguration]];
        settings.foreground = YES;
        settings.frame = [UIScreen mainScreen].bounds;
        settings.interfaceOrientation = UIInterfaceOrientationPortrait;
        settings.level = 1.0;
        settings.statusBarDisabled = YES;
        params.settings = settings;

        UIMutableApplicationSceneClientSettings *clientSettings = [[clientSettingsCls alloc] init];
        clientSettings.interfaceOrientation = UIInterfaceOrientationPortrait;
        clientSettings.statusBarStyle = UIStatusBarStyleDefault;
        params.clientSettings = clientSettings;

        FBScene *created = [[fbSceneMgrCls sharedInstance] createSceneWithDefinition:definition initialParameters:params];
        if (created) {
            [self ensureSceneActive:created];
        }
        return created;
    } @catch (NSException *e) {
        HFLog(@"createCustomSceneForApp exception: %@", e);
        return nil;
    }
}

#pragma mark - 托管入口与清理

- (void)hostApplication:(id)app {
    [self _cancelMiniDoubleTapOverlay];
    [self stopObservingLayerManager];
    [self _clearFullscreenKeyboardViews];
    [self _invalidateForegroundAssertions];
    [self _invalidateKeyboardExtensionAssertions];
    self.hasActiveKeyboardLayer = NO;

    if (self.hostedView) {
        [self.hostedView removeFromSuperview];
        self.hostedView = nil;
    }

    if (self.scenePresenter) {
        [self.scenePresenter deactivate];
        [self.scenePresenter invalidate];
        self.scenePresenter = nil;
    }

    FBScene *oldScene = self.hostedFBScene;
    BOOL wasCustomScene = self.isCustomScene;
    NSString *oldSceneID = [self.sceneID copy];
    NSString *oldBid = [self.hostedBundleID copy];
    BOOL skipBackground = _skipBackgroundSceneOnRelease;
    _skipBackgroundSceneOnRelease = NO;

    self.hostedFBScene = nil;

    // 释放本窗口对应的 RunningBoard 强制唤醒/保活断言与全局登记（必须先移除全局托管标记，再把主 Scene 退回后台，避免 FBScene hook 再次改回 foreground=YES）
    if (oldBid.length > 0) {
        id oldAssertion = g_wakeAssertions[oldBid];
        if (oldAssertion) {
            @try { [oldAssertion invalidate]; } @catch (__unused NSException *e) {}
            [g_wakeAssertions removeObjectForKey:oldBid];
        }
        [g_hostedBundleIDs removeObject:oldBid];
        [g_hostedPids removeObjectForKey:oldBid];
        NSString *grantedBid = POCameraForegroundGrantBundleIdentifier();
        if ([grantedBid isEqualToString:oldBid]) {
            POSetCameraForegroundGrantBundleIdentifier(nil);
        }
    }

    if (oldScene) {
        if (wasCustomScene) {
            Class smCls = NSClassFromString(@"FBSceneManager");
            id sm = smCls ? [smCls sharedInstance] : nil;
            if (sm && oldSceneID && [sm respondsToSelector:@selector(destroyScene:withTransitionContext:)]) {
                [sm destroyScene:oldSceneID withTransitionContext:nil];
            }
        } else if (!skipBackground && oldBid.length > 0) {
            // 若不是切回全屏且该 App 当前并不在全屏前台，将主 FBScene 恢复为后台态，
            // 否则 App 与系统会误判其仍在前台导致后续收不到横幅通知
            NSString *frontBid = nil;
            UIApplication *sharedApp = [UIApplication sharedApplication];
            if ([sharedApp respondsToSelector:@selector(_accessibilityFrontMostApplication)]) {
                id frontApp = [sharedApp _accessibilityFrontMostApplication];
                if (frontApp && [frontApp respondsToSelector:@selector(bundleIdentifier)]) {
                    frontBid = [frontApp bundleIdentifier];
                }
            }
            BOOL isAlreadyFullscreen = (frontBid.length > 0 && [frontBid isEqualToString:oldBid]);
            if (!isAlreadyFullscreen && [oldScene respondsToSelector:@selector(updateSettingsWithBlock:)]) {
                @try {
                    [oldScene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                        if ([settings respondsToSelector:@selector(setForeground:)]) settings.foreground = NO;
                        if ([settings respondsToSelector:@selector(setBackgrounded:)]) settings.backgrounded = YES;
                        if ([settings respondsToSelector:@selector(setOccluded:)]) settings.occluded = YES;
                    }];
                    HFLog(@"Restored FBScene %@ (%@) to background state on close", oldScene.identifier, oldBid);
                } @catch (NSException *e) {
                    HFLog(@"Restore FBScene background exception: %@", e);
                }
            }
        }
    }

    self.retryCount = 0;
    self.presenterRetryCount = 0;
    self.isPresenterFallback = NO;
    self.isCustomScene = NO;
    self.sceneID = nil;
    self.hostedBundleID = nil;

    if (!app) {
        self.hostedPid = 0;
        HFLog(@"hostApplication:nil -> cleared floating state");
        return;
    }

    NSString *bundleID = [app bundleIdentifier];
    self.hostedBundleID = bundleID;
    if (bundleID.length > 0) {
        [g_hostedBundleIDs addObject:bundleID];
        if (g_cameraBackgroundEnabled) {
            POSetCameraForegroundGrantBundleIdentifier(bundleID);
        }
    }

    // 后台异步加载 App 图标作为启动遮罩与贴边图标，避免冷启动图标 I/O 阻塞主线程动画
    if (bundleID.length > 0) {
        NSString *bidCopy = [bundleID copy];
        CGFloat iconScale = [UIScreen mainScreen].scale;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            UIImage *icon = [UIImage _applicationIconImageForBundleIdentifier:bidCopy format:2 scale:iconScale];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (strongSelf && [strongSelf.hostedBundleID isEqualToString:bidCopy]) {
                    strongSelf.appIconView.image = icon;
                }
            });
        });
    }

    // 获取目标进程 PID
    pid_t pid = 0;
    if ([app respondsToSelector:@selector(pid)]) {
        pid = [app pid];
    } else if ([app respondsToSelector:@selector(processState)]) {
        id ps = [app processState];
        if (ps && [ps respondsToSelector:@selector(pid)]) {
            pid = [ps pid];
        }
    }
    self.hostedPid = pid;
    if (bundleID.length > 0 && pid > 0) {
        g_hostedPids[bundleID] = @(pid);
    }

    // 通过 RunningBoard Assertion + SIGCONT 强制唤醒并防止目标 App 被系统挂起
    if (pid > 0 && g_forceForegroundEnabled) {
        @try {
            Class targetCls = NSClassFromString(@"RBSTarget");
            Class assertCls = NSClassFromString(@"RBSAssertion");
            Class attrCls   = NSClassFromString(@"RBSLegacyAttribute");
            if (targetCls && assertCls && attrCls) {
                id target = [targetCls targetWithPid:pid];
                NSMutableArray *attrs = [NSMutableArray array];
                id attr = [attrCls attributeWithReason:10004 flags:0x1f];
                if (attr) [attrs addObject:attr];
                if (target && attrs.count > 0) {
                    RBSAssertion *assertion = [[assertCls alloc] initWithExplanation:@"HyperCC_ForceWakeApp" target:target attributes:attrs];
                    NSError *err = nil;
                    [assertion acquireWithError:&err];
                    if (err) {
                        HFLog(@"RBSAssertion acquire error: %@", err);
                    } else if (bundleID.length > 0) {
                        g_wakeAssertions[bundleID] = assertion;
                    }
                }
            }
        } @catch (NSException *e) {
            HFLog(@"RBSAssertion exception: %@", e);
        }
    }

    // 优先获取自然 FBScene（修复大部分 App 无法显示的核心思路）：
    // 先将合法几何与前台 settings 写入 FBScene，再发送 SIGCONT 唤醒进程，避免冷启动首帧抢跑读到空 frame/orientation
    FBScene *existing = [self findExistingSceneForBundleID:bundleID application:app];
    if (existing) {
        [self setupHostedScene:existing isCustom:NO maxAttempts:10];
        if (pid > 0 && g_forceForegroundEnabled) {
            kill(pid, SIGCONT);
        }
        return;
    }

    // 冷启动 App 尚未生成自然 Scene：先尝试促使主 Scene 创建并异步轮询等待真正的自然 Scene（避免过早创建无法渲染的 hypercc 自定义 Scene）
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
            }
        }
    } @catch (__unused NSException *e) {}

    FBScene *retryExisting = [self findExistingSceneForBundleID:bundleID application:app];
    if (retryExisting) {
        [self setupHostedScene:retryExisting isCustom:NO maxAttempts:10];
        if (pid > 0 && g_forceForegroundEnabled) {
            kill(pid, SIGCONT);
        }
        return;
    }

    if (pid > 0 && g_forceForegroundEnabled) {
        kill(pid, SIGCONT);
    }

    // 异步持续轮询等待进程与自然 Scene 出现（最长 3 秒），期间展示图标占位
    [self _retryAcquireColdSceneForBundleID:bundleID application:app attempt:0];
}

- (void)_retryAcquireColdSceneForBundleID:(NSString *)bundleID application:(id)app attempt:(NSInteger)attempt {
    if (!bundleID.length || ![self.hostedBundleID isEqualToString:bundleID] || self.hostedFBScene != nil || attempt >= 30) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || ![strongSelf.hostedBundleID isEqualToString:bundleID] || strongSelf.hostedFBScene != nil) {
            return;
        }
        // 更新刚启动出来的 PID 并补挂 RunningBoard 保活
        if (strongSelf.hostedPid <= 0 && app) {
            pid_t pid = 0;
            if ([app respondsToSelector:@selector(pid)]) pid = [app pid];
            else if ([app respondsToSelector:@selector(processState)]) {
                id ps = [app processState];
                if (ps && [ps respondsToSelector:@selector(pid)]) pid = [ps pid];
            }
            if (pid > 0) {
                strongSelf.hostedPid = pid;
                g_hostedPids[bundleID] = @(pid);
                if (g_forceForegroundEnabled) {
                    @try {
                        Class targetCls = NSClassFromString(@"RBSTarget");
                        Class assertCls = NSClassFromString(@"RBSAssertion");
                        Class attrCls   = NSClassFromString(@"RBSLegacyAttribute");
                        if (targetCls && assertCls && attrCls) {
                            id target = [targetCls targetWithPid:pid];
                            id attr = [attrCls attributeWithReason:10004 flags:0x1f];
                            if (target && attr) {
                                RBSAssertion *assertion = [[assertCls alloc] initWithExplanation:@"HyperCC_ForceWakeApp" target:target attributes:@[attr]];
                                NSError *err = nil;
                                [assertion acquireWithError:&err];
                                if (!err) g_wakeAssertions[bundleID] = assertion;
                            }
                        }
                    } @catch (__unused NSException *e) {}
                }
                kill(pid, SIGCONT);
            }
        }
        // 周期性促使主场景激活（冷启动首 1 秒内最有效）
        if ((attempt == 2 || attempt == 5 || attempt == 10) && app) {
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
                    }
                }
            } @catch (__unused NSException *e) {}
            UIApplication *sb = [UIApplication sharedApplication];
            if ([sb respondsToSelector:@selector(launchApplicationWithIdentifier:suspended:)]) {
                [sb launchApplicationWithIdentifier:bundleID suspended:YES];
            }
        }
        FBScene *existing = [strongSelf findExistingSceneForBundleID:bundleID application:app];
        if (existing) {
            HFLog(@"Cold-start natural scene ready after %ld ticks: %@", (long)attempt, existing.identifier);
            [strongSelf setupHostedScene:existing isCustom:NO maxAttempts:10];
            return;
        }
        [strongSelf _retryAcquireColdSceneForBundleID:bundleID application:app attempt:attempt + 1];
    });
}

#pragma mark - 画面等比缩放同步

- (void)syncSceneFrame {
    if (!self.hostedFBScene) return;

    CGSize contentSize = self.contentView.bounds.size;
    if (contentSize.width <= 0.0 || contentSize.height <= 0.0) return;

    if (!self.hostedView || self.hostedView.superview != self.contentView) return;

    // _UIContextLayerHostView 在 iOS 上已按 App 自身方向摆正渲染（横屏为 longSide×shortSide，竖屏为 shortSide×longSide），
    // 无需对 hostedView 额外叠加 ±90° 旋转，只需将画布 bounds 设为 visW×visH 再按比例缩放即可
    CGRect logicalBounds = [self hyperLogicalScreenBounds];
    CGFloat shortSide = MAX(1.0, logicalBounds.size.width);
    CGFloat longSide  = MAX(1.0, logicalBounds.size.height);

    UIInterfaceOrientation sceneOri = [self hostedSceneInterfaceOrientation];
    BOOL isSceneLandscape = UIInterfaceOrientationIsLandscape(sceneOri);
    CGFloat visW = isSceneLandscape ? longSide : shortSide;
    CGFloat visH = isSceneLandscape ? shortSide : longSide;

    CGRect bufferBounds = CGRectMake(0.0, 0.0, visW, visH);
    if (!CGSizeEqualToSize(self.hostedView.bounds.size, bufferBounds.size)) {
        self.hostedView.bounds = bufferBounds;
    }
    CGRect portraitKbdBounds = CGRectMake(0.0, 0.0, shortSide, longSide);
    CGPoint bufferCenter = CGPointMake(visW * 0.5, visH * 0.5);
    CGAffineTransform inWindowKbdTransform = CGAffineTransformMakeRotation(-HFKeyboardRotationAngleForOrientation(sceneOri));
    for (UIView *sub in self.hostedView.subviews) {
        if ([objc_getAssociatedObject(sub, "hfInWindowKeyboardLayer") boolValue]) {
            if (!CGSizeEqualToSize(sub.bounds.size, portraitKbdBounds.size)) {
                sub.bounds = portraitKbdBounds;
            }
            if (!CGPointEqualToPoint(sub.center, bufferCenter)) {
                sub.center = bufferCenter;
            }
            if (!CGAffineTransformEqualToTransform(sub.transform, inWindowKbdTransform)) {
                sub.transform = inWindowKbdTransform;
            }
        } else if (!CGRectEqualToRect(sub.frame, bufferBounds)) {
            sub.frame = bufferBounds;
        }
    }
    CGPoint centerPt = CGPointMake(contentSize.width * 0.5, contentSize.height * 0.5);
    if (!CGPointEqualToPoint(self.hostedView.center, centerPt)) {
        self.hostedView.center = centerPt;
    }

    CGAffineTransform targetTransform;
    if (g_freeResizeEnabled) {
        CGFloat scale = MAX(contentSize.width / visW, contentSize.height / visH);
        targetTransform = CGAffineTransformMakeScale(scale, scale);
    } else {
        CGFloat scaleX = contentSize.width / visW;
        CGFloat scaleY = contentSize.height / visH;
        targetTransform = CGAffineTransformMakeScale(scaleX, scaleY);
    }
    if (!CGAffineTransformEqualToTransform(self.hostedView.transform, targetTransform)) {
        self.hostedView.transform = targetTransform;
    }

    if (self.isPresenterFallback) {
        [self.hostedView setNeedsDisplay];
        [self.hostedView.layer setNeedsDisplay];
    }

    if (self.hasActiveKeyboardLayer && !self.isPresenterFallback && self.hostedFBScene) {
        BOOL wantFullscreenKbd = ![self _shouldKeepKeyboardInWindow];
        BOOL hasFullscreenKbd = (self.fullscreenKeyboardContainer.subviews.count > 0);
        if (wantFullscreenKbd != hasFullscreenKbd) {
            NSArray<UIView *> *kbdViews = nil;
            BOOL hasKbd = NO;
            UIView *newHostView = [self fetchHostViewFromScene:self.hostedFBScene keyboardHostViews:&kbdViews hasKeyboardLayer:&hasKbd];
            if (newHostView && newHostView.subviews.count > 0) {
                [self injectHostView:newHostView keyboardHostViews:kbdViews hasKeyboardLayer:hasKbd isPresenter:NO];
                return;
            }
        }
    }

    if (self.fullscreenKeyboardContainer && !self.fullscreenKeyboardContainer.hidden) {
        [self _layoutFullscreenKeyboardContainer];
    }
}

- (void)_performActionsForUIScene:(id)uiScene withUpdatedFBSScene:(id)fbsScene settingsDiff:(id)diff fromSettings:(id)oldSettings transitionContext:(id)ctx lifecycleActionType:(unsigned int)type {
    if (self.hostedFBScene && diff) {
        [self syncSceneFrame];
    }
}

#pragma mark - 状态机切换动画

- (void)switchToState:(HyperFloatingState)state animated:(BOOL)animated {
    HyperFloatingState previousState = _currentState;
    _currentState = state;
    if (state != HyperFloatingStateHidden) {
        CGRect curVp = [self hyperPhysicalScreenBounds];
        if (curVp.size.width > 1.0 && curVp.size.height > 1.0) {
            _lastViewportSize = curVp.size;
        }
    }

    // 确保手势遮罩、图标、顶部/底部横条、胶囊收回遮罩与胶囊位于托管画面之上
    [_containerBlurView.contentView bringSubviewToFront:_touchBlockerView];
    [_containerBlurView.contentView bringSubviewToFront:_leftDragEdge];
    [_containerBlurView.contentView bringSubviewToFront:_rightDragEdge];
    [_containerBlurView.contentView bringSubviewToFront:_appIconView];
    [_containerBlurView.contentView bringSubviewToFront:_headerHandleBar];
    [_containerBlurView.contentView bringSubviewToFront:_bottomHandleBar];
    [_containerBlurView.contentView bringSubviewToFront:_pillDismissOverlay];
    [_containerBlurView.contentView bringSubviewToFront:_pillContainer];
    [self.view bringSubviewToFront:_bottomLeftArcView];
    [self.view bringSubviewToFront:_bottomRightArcView];
    [self _updateFullscreenKeyboardVisibility];
    [self _updateForegroundAssertionsForExpanded:(state == HyperFloatingStateExpanded)];

    BOOL isExpanded = (state == HyperFloatingStateExpanded);
    self.contentView.userInteractionEnabled = isExpanded;
    self.touchBlockerView.hidden = isExpanded;
    [self _applyOpaqueHitStyleToBlockerView:self.touchBlockerView];

    CGFloat screenW = [self hyperPhysicalScreenBounds].size.width;
    CGRect targetFrame = self.windowWrapperView.frame;
    CGFloat targetAlpha = 1.0;
    CGFloat targetRadius = 24.0;
    BOOL showIconMask = NO;

    switch (state) {
        case HyperFloatingStateHidden:
            targetFrame = CGRectMake(self.miniFrame.origin.x + 40.0, self.miniFrame.origin.y, 20.0, 20.0);
            targetAlpha = 0.0;
            targetRadius = 24.0;
            showIconMask = NO;
            break;
        case HyperFloatingStateMini:
            targetFrame = self.miniFrame;
            targetAlpha = 1.0;
            targetRadius = 20.0;
            // 若真实画面尚未注入，显示 App 图标作为启动遮罩，视觉更快
            showIconMask = (self.hostedView == nil);
            break;
        case HyperFloatingStateDockedLeft:
            targetFrame = CGRectMake(-24.0, self.miniFrame.origin.y, 48.0, 48.0);
            targetAlpha = 1.0;
            targetRadius = 14.0;
            showIconMask = YES;
            break;
        case HyperFloatingStateDockedRight:
            targetFrame = CGRectMake(screenW - 24.0, self.miniFrame.origin.y, 48.0, 48.0);
            targetAlpha = 1.0;
            targetRadius = 14.0;
            showIconMask = YES;
            break;
        case HyperFloatingStateExpanded:
            targetFrame = self.expandedFrame;
            targetAlpha = 1.0;
            targetRadius = g_cornerRadius;
            // 若真实画面尚未注入，大窗同样先展示 App 图标遮罩，画面就绪后再平滑淡出渐变
            showIconMask = (self.hostedView == nil);
            break;
    }

    [self _hidePillImmediately];

    // 从零呼出普通大窗时，先无动画摆好顶部小药丸、底部滑条和左右底角弧线并保持隐形，
    // 待窗口展开到位后再延迟渐变显示，避免底角弧线从屏幕左上角飞入
    BOOL deferChromeFadeIn = (animated && previousState == HyperFloatingStateHidden && state == HyperFloatingStateExpanded);
    if (deferChromeFadeIn) {
        [self _cancelCornerArcsTimer];
        [UIView performWithoutAnimation:^{
            self.headerHandleBar.frame = CGRectMake((targetFrame.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0);
            self.headerHandleBar.alpha = 0.0;
            [self _layoutBottomChromeForFrame:targetFrame expanded:YES];
            self.bottomHandleBar.alpha = 0.0;
            self.bottomLeftArcView.alpha = 0.0;
            self.bottomRightArcView.alpha = 0.0;
        }];
    }

    // 收缩进入贴边单图标前，先无动画将 appIconView 置于当前窗口正中心，避免从左上角 (0,0) 滑入
    BOOL enteringDock = (state == HyperFloatingStateDockedLeft || state == HyperFloatingStateDockedRight);
    if (enteringDock && self.appIconView.alpha < 0.05) {
        [UIView performWithoutAnimation:^{
            CGSize curSz = self.containerBlurView.bounds.size;
            CGFloat startIconSize = MIN(targetFrame.size.width, targetFrame.size.height) - 4.0;
            self.appIconView.frame = CGRectMake((curSz.width - startIconSize) * 0.5,
                                                (curSz.height - startIconSize) * 0.5,
                                                startIconSize, startIconSize);
            self.appIconView.layer.cornerRadius = startIconSize * 0.22;
            self.appIconView.alpha = 0.0;
        }];
    }

    void (^animations)(void) = ^{
        self.windowWrapperView.transform = CGAffineTransformIdentity;
        self.windowWrapperView.frame = targetFrame;
        self.windowWrapperView.alpha = targetAlpha;
        self.containerBlurView.layer.shadowOpacity = (state == HyperFloatingStateHidden) ? 0.0f : 0.3f;
        [self _setWindowCornerRadius:targetRadius];

        self.headerHandleBar.frame = CGRectMake((targetFrame.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0);
        if (!deferChromeFadeIn) {
            [self _layoutBottomChromeForFrame:targetFrame expanded:(state == HyperFloatingStateExpanded)];
        } else {
            self.bottomHandleBar.alpha = 0.0;
            self.bottomLeftArcView.alpha = 0.0;
            self.bottomRightArcView.alpha = 0.0;
        }
        [UIView performWithoutAnimation:^{
            [self _updateTouchZonesForSize:targetFrame.size expanded:(state == HyperFloatingStateExpanded)];
        }];
        if (state != HyperFloatingStateMini) {
            self.shellOutlineView.alpha = 0.0;
        }

        // 顶部横条仅在大窗态显示；缩至迷你挂起小窗或贴边态时直接隐藏（从零呼出大窗时延后淡入）
        self.headerHandleBar.alpha = (state == HyperFloatingStateExpanded && !deferChromeFadeIn) ? 1.0 : 0.0;
        self.contentView.alpha = showIconMask ? 0.0 : 1.0;

        if (showIconMask) {
            CGFloat iconSize = (state == HyperFloatingStateExpanded) ? 68.0
                             : ((state == HyperFloatingStateMini) ? 52.0
                                : (MIN(targetFrame.size.width, targetFrame.size.height) - 4.0));
            CGFloat iconX = (targetFrame.size.width - iconSize) * 0.5;
            CGFloat iconY = (targetFrame.size.height - iconSize) * 0.5;
            self.appIconView.frame = CGRectMake(iconX, iconY, iconSize, iconSize);
            self.appIconView.layer.cornerRadius = iconSize * 0.22;
            self.appIconView.alpha = 1.0;

            CGFloat scale = [UIScreen mainScreen].scale;
            self.containerBlurView.layer.borderWidth = (state == HyperFloatingStateMini) ? 0.0 : (1.0 / scale);
            self.containerBlurView.layer.borderColor = [self adaptiveBorderColor].CGColor;
        } else {
            // 从贴边单图标放大展开时，保持图标始终位于目标窗口正中心淡出（不往左上角跑）
            self.appIconView.frame = CGRectMake((targetFrame.size.width - 48.0) * 0.5,
                                                (targetFrame.size.height - 48.0) * 0.5,
                                                48.0, 48.0);
            self.appIconView.layer.cornerRadius = 48.0 * 0.22;
            self.appIconView.alpha = 0.0;

            self.containerBlurView.layer.borderWidth = 0.5;
            self.containerBlurView.layer.borderColor = [self adaptiveBorderColor].CGColor;
        }

        [self.view layoutIfNeeded];
        [self.windowWrapperView layoutIfNeeded];
        [self.containerBlurView layoutIfNeeded];
        [self syncSceneFrame];
    };

    void (^completion)(BOOL) = ^(BOOL finished) {
        if (state == HyperFloatingStateHidden) {
            HyperFloatingWindow *win = (HyperFloatingWindow *)self.view.window;
            if (win) {
                [[HyperWindowManager sharedManager] removeWindow:win];
            } else {
                [self hostApplication:nil];
            }
        }
    };

    if (state == HyperFloatingStateExpanded) {
        if (deferChromeFadeIn) {
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.28 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || strongSelf.currentState != HyperFloatingStateExpanded || strongSelf.isExpandingToFullscreen) return;
                [UIView animateWithDuration:0.22
                                      delay:0.0
                                    options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                                 animations:^{
                    if (!strongSelf.isPillVisible) {
                        strongSelf.headerHandleBar.alpha = 1.0;
                    }
                    strongSelf.bottomHandleBar.alpha = 1.0;
                } completion:nil];
                [strongSelf wakeCornerArcs];
            });
        } else {
            [self wakeCornerArcs];
        }
    } else {
        [self _cancelCornerArcsTimer];
    }
    if (state != HyperFloatingStateMini) {
        [self _cancelShellOutlineTimer];
    }

    if (animated) {
        [UIView animateWithDuration:0.5
                              delay:0.0
             usingSpringWithDamping:0.95
              initialSpringVelocity:0.0
                            options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction)
                         animations:animations
                         completion:completion];
    } else {
        animations();
        completion(YES);
    }
}

#pragma mark - 长按缩放反馈

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (!g_longPressMenuEnabled) return;
    if (_currentState != HyperFloatingStateMini && _currentState != HyperFloatingStateExpanded) {
        return;
    }

    if (gesture.state == UIGestureRecognizerStateBegan) {
        [UIView animateWithDuration:0.3
                              delay:0.0
             usingSpringWithDamping:0.85
              initialSpringVelocity:0.0
                            options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction)
                         animations:^{
            self.windowWrapperView.transform = CGAffineTransformMakeScale(1.04, 1.04);
        } completion:nil];
    } else if (gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled) {
        [UIView animateWithDuration:0.3
                              delay:0.0
             usingSpringWithDamping:0.85
              initialSpringVelocity:0.0
                            options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction)
                         animations:^{
            self.windowWrapperView.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
}

#pragma mark - 顶部小胶囊菜单

- (UIButton *)_makePillButtonWithSymbol:(NSString *)symbolName action:(SEL)action label:(NSString *)label {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    UIImage *img = [UIImage systemImageNamed:symbolName];

    BOOL isDark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    UIColor *tint = isDark ? [UIColor colorWithWhite:1.0 alpha:0.9] : [UIColor colorWithWhite:0.15 alpha:1.0];

    if (img) {
        [btn setImage:[img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
        btn.tintColor = tint;
        btn.imageView.contentMode = UIViewContentModeScaleAspectFit;
    } else {
        NSDictionary *fallbackMap = @{
            @"arrow.left.and.right": @"↔",
            @"arrow.down": @"↓",
            @"chevron.up": @"⌃",
            @"xmark": @"✕",
            @"arrow.up.left.and.arrow.down.right": @"⤢",
        };
        NSString *title = fallbackMap[symbolName] ?: @"●";
        [btn setTitle:title forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
        [btn setTitleColor:tint forState:UIControlStateNormal];
    }

    btn.accessibilityLabel = label;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    [btn.widthAnchor constraintEqualToConstant:30.0].active = YES;
    [btn.heightAnchor constraintEqualToConstant:30.0].active = YES;
    return btn;
}

- (UIButton *)_pillButtonForKey:(NSString *)key {
    if ([key isEqualToString:@"dock"])       return _pillDockBtn;
    if ([key isEqualToString:@"mini"])       return _pillMiniBtn;
    if ([key isEqualToString:@"dismiss"])    return _pillDismissBtn;
    if ([key isEqualToString:@"close"])      return _pillCloseOnlyBtn;
    if ([key isEqualToString:@"fullscreen"]) return _pillFullscreenBtn;
    return nil;
}

- (CGFloat)_rebuildPillButtonsForWidth:(CGFloat)containerW {
    NSArray<NSString *> *normalKeys = (g_pillButtonsNormal.count > 0)
        ? g_pillButtonsNormal : @[@"dock", @"mini", @"dismiss", @"close", @"fullscreen"];
    NSArray<NSString *> *compactKeys = (g_pillButtonsCompact.count > 0)
        ? g_pillButtonsCompact : @[@"dock", @"mini", @"close"];

    CGFloat neededNormalW = normalKeys.count * 30.0 + MAX(0, (NSInteger)normalKeys.count - 1) * 14.0 + 28.0;
    BOOL useCompact = (containerW < 236.0 || neededNormalW > (containerW - 16.0));
    NSArray<NSString *> *activeKeys = useCompact ? compactKeys : normalKeys;

    for (UIView *sub in [_pillStackView.arrangedSubviews copy]) {
        [_pillStackView removeArrangedSubview:sub];
        [sub removeFromSuperview];
    }

    NSInteger visibleCount = 0;
    for (NSString *key in activeKeys) {
        if ([key isEqualToString:@"dock"] && !g_sideDockingEnabled) continue;
        UIButton *btn = [self _pillButtonForKey:key];
        if (btn) {
            btn.hidden = NO;
            [_pillStackView addArrangedSubview:btn];
            visibleCount++;
        }
    }
    if (visibleCount == 0 && _pillCloseOnlyBtn) {
        _pillCloseOnlyBtn.hidden = NO;
        [_pillStackView addArrangedSubview:_pillCloseOnlyBtn];
        visibleCount = 1;
    }

    CGFloat idealW = visibleCount * 30.0 + MAX(0, visibleCount - 1) * 14.0 + 28.0;
    return MIN(MAX(68.0, containerW - 16.0), MAX(68.0, idealW));
}

- (void)_pillDismissTapped:(id)sender {
    (void)sender;
    [self _hidePill];
}

- (void)hidePillForBottomInteraction {
    [self _hidePill];
}

- (void)_showPill {
    if (_isPillVisible) return;
    _isPillVisible = YES;

    [_pillContainer.layer removeAllAnimations];
    [_headerHandleBar.layer removeAllAnimations];

    CGFloat containerW = self.containerBlurView.bounds.size.width;
    CGFloat pillW = [self _rebuildPillButtonsForWidth:containerW];
    [self _updateAdaptiveChromeAppearance];

    _pillDismissOverlay.hidden = NO;
    [self _applyOpaqueHitStyleToBlockerView:_pillDismissOverlay];
    [self _updateTouchZonesForSize:self.windowWrapperView.bounds.size expanded:(_currentState == HyperFloatingStateExpanded)];
    _pillContainer.hidden = NO;
    _pillContainer.alpha = 0.0;
    _pillContainer.transform = CGAffineTransformIdentity;
    _pillContainer.frame = _headerHandleBar.frame;

    _headerHandleBar.alpha = 1.0;
    _headerHandleBar.transform = CGAffineTransformIdentity;

    CGFloat targetX = (containerW - pillW) * 0.5;
    CGRect targetPillFrame = CGRectMake(targetX, 8.0, pillW, 36.0);

    [UIView animateWithDuration:0.48
                          delay:0.0
         usingSpringWithDamping:0.88
          initialSpringVelocity:0.0
                        options:(UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        self.headerHandleBar.alpha = 0.0;
        self.headerHandleBar.transform = CGAffineTransformMakeScale(0.01, 0.01);
        self.pillContainer.alpha = 1.0;
        self.pillContainer.frame = targetPillFrame;
    } completion:nil];
}

- (void)_hidePillImmediately {
    if (!_isPillVisible) return;
    _isPillVisible = NO;

    [_pillContainer.layer removeAllAnimations];
    [_headerHandleBar.layer removeAllAnimations];

    _pillDismissOverlay.hidden = YES;
    [self _applyOpaqueHitStyleToBlockerView:_pillDismissOverlay];
    _pillContainer.hidden = YES;
    _pillContainer.alpha = 0.0;
    _pillContainer.transform = CGAffineTransformIdentity;

    _headerHandleBar.alpha = (_currentState == HyperFloatingStateExpanded) ? 1.0 : 0.0;
    _headerHandleBar.transform = CGAffineTransformIdentity;
    [self _updateTouchZonesForSize:self.windowWrapperView.bounds.size expanded:(_currentState == HyperFloatingStateExpanded)];
}

- (void)_hidePill {
    if (!_isPillVisible) return;
    _isPillVisible = NO;

    [_pillContainer.layer removeAllAnimations];
    [_headerHandleBar.layer removeAllAnimations];

    _pillDismissOverlay.hidden = YES;
    [self _applyOpaqueHitStyleToBlockerView:_pillDismissOverlay];
    [self _updateTouchZonesForSize:self.windowWrapperView.bounds.size expanded:(_currentState == HyperFloatingStateExpanded)];
    CGRect handleFrame = _headerHandleBar.frame;
    [UIView animateWithDuration:0.38
                          delay:0.0
         usingSpringWithDamping:0.88
          initialSpringVelocity:0.0
                        options:(UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        self.pillContainer.alpha = 0.0;
        self.pillContainer.frame = handleFrame;
        self.headerHandleBar.alpha = (self.currentState == HyperFloatingStateExpanded) ? 1.0 : 0.0;
        self.headerHandleBar.transform = CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        // 仅当当前确实仍处于收起状态时才隐藏，彻底修复手快连续开关时被打断导致胶囊不可见的竞态 Bug
        if (!self->_isPillVisible) {
            self.pillContainer.hidden = YES;
        }
    }];
}

- (void)_layoutBottomChromeForFrame:(CGRect)frame expanded:(BOOL)expanded {
    CGFloat barW = MIN(64.0, MAX(44.0, frame.size.width * 0.22));
    self.bottomHandleBar.bounds = CGRectMake(0.0, 0.0, barW, 4.5);
    self.bottomHandleBar.center = CGPointMake(frame.size.width * 0.5, frame.size.height - 7.0);
    self.bottomHandleBar.alpha = expanded ? 1.0 : 0.0;
    if (_panMode != HyperPanModeBottomBar) {
        self.bottomHandleBar.transform = expanded ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.35, 1.0);
    }

    // 外侧左右圆弧紧贴 containerBlurView 底部圆角外缘 5pt 处
    self.bottomLeftArcView.frame = CGRectMake(frame.origin.x - 8.0, CGRectGetMaxY(frame) - 36.0, 44.0, 44.0);
    self.bottomRightArcView.frame = CGRectMake(CGRectGetMaxX(frame) - 36.0, CGRectGetMaxY(frame) - 36.0, 44.0, 44.0);
    if (!expanded) {
        self.bottomLeftArcView.alpha = 0.0;
        self.bottomRightArcView.alpha = 0.0;
    }
}

- (void)_cancelCornerArcsTimer {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_autoHideCornerArcs) object:nil];
}

- (void)wakeCornerArcs {
    if (_currentState != HyperFloatingStateExpanded) return;
    [self _cancelCornerArcsTimer];

    if (self.bottomLeftArcView.alpha < 0.99 || self.bottomRightArcView.alpha < 0.99) {
        [UIView animateWithDuration:0.22
                              delay:0.0
                            options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                         animations:^{
            self.bottomLeftArcView.alpha = 1.0;
            self.bottomRightArcView.alpha = 1.0;
        } completion:nil];
    }

    // 约 4 秒无接触自动渐隐隐藏，触碰底角或再次操作时立即重新亮起
    [self performSelector:@selector(_autoHideCornerArcs) withObject:nil afterDelay:4.0];
}

- (void)_autoHideCornerArcs {
    if (_currentState != HyperFloatingStateExpanded) return;
    if (_panMode == HyperPanModeResizeBottomLeft || _panMode == HyperPanModeResizeBottomRight) return;

    [UIView animateWithDuration:0.38
                          delay:0.0
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        self.bottomLeftArcView.alpha = 0.0;
        self.bottomRightArcView.alpha = 0.0;
    } completion:nil];
}

#pragma mark - 挂起半透明 PP 手机壳白色轮廓（物理绑定于 windowWrapperView，永不错位残留）

- (void)_cancelShellOutlineTimer {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_autoHideShellOutline) object:nil];
}

- (void)_setShellOutlineVisible:(BOOL)visible animated:(BOOL)animated {
    if (visible) {
        [self _cancelShellOutlineTimer];
    }
    void (^block)(void) = ^{
        self.shellOutlineView.alpha = visible ? 1.0 : 0.0;
    };
    if (animated) {
        [UIView animateWithDuration:0.22
                              delay:0.0
                            options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                         animations:block
                         completion:nil];
    } else {
        block();
    }
}

- (void)_scheduleShellOutlineAutoHide {
    [self _cancelShellOutlineTimer];
    // 挂起模式后延长显示 4 秒，再平滑渐隐
    [self performSelector:@selector(_autoHideShellOutline) withObject:nil afterDelay:4.0];
}

- (void)showShellOutlineForAutoHide {
    self.shellOutlineView.alpha = 1.0;
    [self _scheduleShellOutlineAutoHide];
}

/**
 * 手动全屏打开同名 App 时的零延迟退场动画：
 * 立刻同步切断托管（不截取实时 Scene 快照，避免阻塞 CA 渲染导致全屏启动变慢/闪屏），
 * 动画期间改用已缓存的 App 图标缩略图做快速缩小渐隐。
 */
- (void)dismissWithShrinkAnimation {
    if (_currentState == HyperFloatingStateHidden) return;

    [self _cancelMiniDoubleTapOverlay];
    [self _cancelCornerArcsTimer];
    [self _cancelShellOutlineTimer];
    [self _hidePillImmediately];
    [self _updateTouchZonesForSize:self.windowWrapperView.bounds.size expanded:NO];

    // 第一时间直接切断 FBScene 与保活断言，让全屏 App 零延迟接管画面
    _skipBackgroundSceneOnRelease = YES;
    [self hostApplication:nil];

    // 动画期间展示已缓存的 App 图标缩略图（零 GPU 回读开销）
    CGRect bounds = self.containerBlurView.bounds;
    CGFloat iconSize = MIN(64.0, MIN(bounds.size.width, bounds.size.height) * 0.45);
    self.appIconView.frame = CGRectMake((bounds.size.width - iconSize) * 0.5,
                                        (bounds.size.height - iconSize) * 0.5,
                                        iconSize, iconSize);
    self.appIconView.layer.cornerRadius = iconSize * 0.22;
    self.appIconView.alpha = 1.0;
    self.contentView.alpha = 0.0;

    _currentState = HyperFloatingStateHidden;
    self.hiddenForLockScreen = NO;
    self.hiddenForNotificationCenter = NO;
    self.hiddenForControlCenter = NO;
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.22
                          delay:0.0
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        weakSelf.windowWrapperView.transform = CGAffineTransformMakeScale(0.65, 0.65);
        weakSelf.windowWrapperView.alpha = 0.0;
        weakSelf.bottomLeftArcView.alpha = 0.0;
        weakSelf.bottomRightArcView.alpha = 0.0;
        weakSelf.shellOutlineView.alpha = 0.0;
    } completion:^(BOOL finished) {
        weakSelf.windowWrapperView.transform = CGAffineTransformIdentity;
        weakSelf.appIconView.alpha = 0.0;
        HyperFloatingWindow *win = (HyperFloatingWindow *)weakSelf.view.window;
        if (win) {
            [[HyperWindowManager sharedManager] removeWindow:win];
        }
    }];
}

#pragma mark - 锁屏隐藏与解锁自动唤醒刷新

- (void)hideForLockScreen {
    if (_currentState == HyperFloatingStateHidden) return;
    self.hiddenForLockScreen = YES;
    self.hiddenForNotificationCenter = NO;
    self.hiddenForControlCenter = NO;
    [self _invalidateForegroundAssertions];
    [self _invalidateKeyboardExtensionAssertions];
    [self _hidePillImmediately];
    self.view.window.hidden = YES;
}

- (void)_fadeOutWindowForOverlayAnimated:(BOOL)animated {
    [self _hidePillImmediately];
    HyperFloatingWindow *win = (HyperFloatingWindow *)self.view.window;
    if (!win) return;
    win.userInteractionEnabled = NO;
    if (!animated) {
        win.alpha = 0.0;
        win.hidden = YES;
        return;
    }
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.22
                          delay:0.0
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        HyperFloatingWindow *w = (HyperFloatingWindow *)weakSelf.view.window;
        if (w) w.alpha = 0.0;
    } completion:^(BOOL finished) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if ((strongSelf.hiddenForNotificationCenter || strongSelf.hiddenForControlCenter) && !strongSelf.hiddenForLockScreen) {
            HyperFloatingWindow *w = (HyperFloatingWindow *)strongSelf.view.window;
            if (w) w.hidden = YES;
        }
    }];
}

- (void)_fadeInWindowFromOverlayAnimated:(BOOL)animated {
    HyperFloatingWindow *win = (HyperFloatingWindow *)self.view.window;
    if (!win) return;
    [win ensureBoundToMainScene];
    win.hidden = NO;
    win.userInteractionEnabled = YES;
    if (!animated) {
        win.alpha = 1.0;
        return;
    }
    [UIView animateWithDuration:0.25
                          delay:0.0
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        win.alpha = 1.0;
    } completion:nil];
}

- (void)hideForNotificationCenterAnimated:(BOOL)animated {
    if (_currentState == HyperFloatingStateHidden || self.hiddenForLockScreen || self.hiddenForNotificationCenter) return;
    self.hiddenForNotificationCenter = YES;
    if (!self.hiddenForControlCenter) {
        [self _fadeOutWindowForOverlayAnimated:animated];
    }
}

- (void)restoreAfterNotificationCenterAnimated:(BOOL)animated {
    if (!self.hiddenForNotificationCenter || self.hiddenForLockScreen || _currentState == HyperFloatingStateHidden) return;
    self.hiddenForNotificationCenter = NO;
    if (!self.hiddenForControlCenter) {
        [self _fadeInWindowFromOverlayAnimated:animated];
    }
}

- (void)hideForControlCenterAnimated:(BOOL)animated {
    if (_currentState == HyperFloatingStateHidden || self.hiddenForLockScreen || self.hiddenForControlCenter) return;
    self.hiddenForControlCenter = YES;
    if (!self.hiddenForNotificationCenter) {
        [self _fadeOutWindowForOverlayAnimated:animated];
    }
}

- (void)restoreAfterControlCenterAnimated:(BOOL)animated {
    if (!self.hiddenForControlCenter || self.hiddenForLockScreen || _currentState == HyperFloatingStateHidden) return;
    self.hiddenForControlCenter = NO;
    if (!self.hiddenForNotificationCenter) {
        [self _fadeInWindowFromOverlayAnimated:animated];
    }
}

- (void)_refreshHostedSceneAfterUnlock {
    if (_currentState == HyperFloatingStateHidden || self.hiddenForLockScreen) return;
    NSString *bundleID = self.hostedBundleID;
    if (bundleID.length == 0) return;

    // 1. 重新申请 RunningBoard 保活断言并 SIGCONT 唤醒可能被息屏挂起的进程
    if (self.hostedPid > 0 && g_forceForegroundEnabled) {
        id oldAssertion = g_wakeAssertions[bundleID];
        if (oldAssertion) {
            @try { [oldAssertion invalidate]; } @catch (__unused NSException *e) {}
            [g_wakeAssertions removeObjectForKey:bundleID];
        }
        @try {
            Class targetCls = NSClassFromString(@"RBSTarget");
            Class assertCls = NSClassFromString(@"RBSAssertion");
            Class attrCls   = NSClassFromString(@"RBSLegacyAttribute");
            if (targetCls && assertCls && attrCls) {
                id target = [targetCls targetWithPid:self.hostedPid];
                id attr = [attrCls attributeWithReason:10004 flags:0x1f];
                if (target && attr) {
                    RBSAssertion *assertion = [[assertCls alloc] initWithExplanation:@"HyperCC_ForceWakeApp"
                                                                              target:target
                                                                          attributes:@[attr]];
                    NSError *err = nil;
                    [assertion acquireWithError:&err];
                    if (!err) {
                        g_wakeAssertions[bundleID] = assertion;
                    }
                }
            }
        } @catch (__unused NSException *e) {}
        kill(self.hostedPid, SIGCONT);
        [self _invalidateForegroundAssertions];
        [self _updateForegroundAssertionsForExpanded:(_currentState == HyperFloatingStateExpanded)];
    }

    // 2. 检查当前 FBScene 是否仍有效，若失效则重新查找自然 Scene
    FBScene *scene = self.hostedFBScene;
    if (!scene || ([scene respondsToSelector:@selector(isValid)] && ![scene isValid])) {
        scene = [self findExistingSceneForBundleID:bundleID application:nil];
        if (scene) {
            self.hostedFBScene = scene;
            self.sceneID = scene.identifier;
        }
    }
    if (!scene) return;

    // 3. 强制将 FBScene 推回前台活跃状态并重新拉取最新的 LayerHostView
    [self ensureSceneActive:scene];
    NSArray<UIView *> *kbdViews = nil;
    BOOL hasKbd = NO;
    UIView *freshHost = [self fetchHostViewFromScene:scene keyboardHostViews:&kbdViews hasKeyboardLayer:&hasKbd];
    if (freshHost && freshHost.subviews.count > 0) {
        [self injectHostView:freshHost keyboardHostViews:kbdViews hasKeyboardLayer:hasKbd isPresenter:NO];
    } else {
        [self syncSceneFrame];
        [self _updateFullscreenKeyboardVisibility];
    }
}

- (void)restoreAfterUnlock {
    if (!self.hiddenForLockScreen || _currentState == HyperFloatingStateHidden) return;
    self.hiddenForLockScreen = NO;

    HyperFloatingWindow *win = (HyperFloatingWindow *)self.view.window;
    [win ensureBoundToMainScene];

    // 先唤醒并刷新 FBScene；缓冲 0.25s 期间保持窗口完全隐藏（屏幕绝不留小点），再从零透明度柔和弹大
    [self _refreshHostedSceneAfterUnlock];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.hiddenForLockScreen || strongSelf.currentState == HyperFloatingStateHidden) {
            return;
        }
        HyperFloatingWindow *w = (HyperFloatingWindow *)strongSelf.view.window;
        strongSelf.windowWrapperView.alpha = 0.0;
        strongSelf.windowWrapperView.transform = CGAffineTransformMakeScale(0.18, 0.18);
        strongSelf.bottomLeftArcView.alpha = 0.0;
        strongSelf.bottomRightArcView.alpha = 0.0;

        w.hidden = NO;
        w.alpha = 1.0;
        w.userInteractionEnabled = YES;

        BOOL isExpanded = (strongSelf.currentState == HyperFloatingStateExpanded);
        [UIView animateWithDuration:0.42
                              delay:0.0
             usingSpringWithDamping:0.82
              initialSpringVelocity:0.2
                            options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                         animations:^{
            strongSelf.windowWrapperView.alpha = 1.0;
            strongSelf.windowWrapperView.transform = CGAffineTransformIdentity;
        } completion:^(BOOL finished) {
            if (isExpanded && !strongSelf.hiddenForLockScreen && strongSelf.currentState == HyperFloatingStateExpanded) {
                [strongSelf wakeCornerArcs];
            }
        }];
    });

    // 解锁过渡约 0.45s 后再做一次轻量兜底刷新，确保刚唤醒的 App 图层完全恢复渲染
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf _refreshHostedSceneAfterUnlock];
    });
}

- (void)refreshHostedSceneIfVisible {
    if (self.hiddenForLockScreen || _currentState == HyperFloatingStateHidden) return;
    HyperFloatingWindow *win = (HyperFloatingWindow *)self.view.window;
    if (!win || win.isHidden) return;
    [win ensureBoundToMainScene];
    [self _refreshHostedSceneAfterUnlock];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.hiddenForLockScreen || strongSelf.currentState == HyperFloatingStateHidden) return;
        HyperFloatingWindow *w = (HyperFloatingWindow *)strongSelf.view.window;
        if (!w || w.isHidden) return;
        [strongSelf _refreshHostedSceneAfterUnlock];
    });
}

- (void)_autoHideShellOutline {
    [UIView animateWithDuration:0.42
                          delay:0.0
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        self.shellOutlineView.alpha = 0.0;
    } completion:nil];
}

- (void)_snapToHangUpMiniIsLeft:(BOOL)isLeft keepNearestY:(BOOL)keepNearestY {
    CGRect vp = [self hyperPhysicalScreenBounds];
    CGFloat screenW = vp.size.width;
    CGFloat screenH = vp.size.height;
    BOOL isViewportLandscape = (screenW > screenH);
    CGFloat topSafe = isViewportLandscape ? 12.0 : 54.0;
    CGFloat bottomSafe = isViewportLandscape ? 12.0 : 45.0;

    // 把视觉上的 transform 折叠回真实的 frame，并立刻同步内部 hostedView 缩放与中心，防止弹簧过渡首帧内部画面突然放大再缩小
    __block CGRect currentVisualFrame = CGRectZero;
    [UIView performWithoutAnimation:^{
        currentVisualFrame = self.windowWrapperView.frame;
        self.windowWrapperView.transform = CGAffineTransformIdentity;
        self.windowWrapperView.frame = currentVisualFrame;
        self.windowWrapperView.alpha = 1.0;
        self.headerHandleBar.frame = CGRectMake((currentVisualFrame.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0);
        self.bottomHandleBar.center = CGPointMake(currentVisualFrame.size.width * 0.5, currentVisualFrame.size.height - 7.0);
        [self.windowWrapperView layoutIfNeeded];
        [self.containerBlurView layoutIfNeeded];
        [self syncSceneFrame];
    }];

    CGRect mini = self.miniFrame;
    mini.origin.x = isLeft ? 12.0 : (screenW - mini.size.width - 12.0);
    if (keepNearestY) {
        CGFloat targetY = currentVisualFrame.origin.y;
        mini.origin.y = MAX(topSafe, MIN(targetY, screenH - mini.size.height - bottomSafe));
    } else {
        mini.origin.y = isViewportLandscape ? 20.0 : 70.0;
    }
    self.miniFrame = mini;

    _currentState = HyperFloatingStateMini;
    [self _updateFullscreenKeyboardVisibility];
    [self _updateForegroundAssertionsForExpanded:NO];
    [self _cancelCornerArcsTimer];
    [self _hidePillImmediately];

    self.contentView.userInteractionEnabled = NO;
    self.touchBlockerView.hidden = NO;
    [self _applyOpaqueHitStyleToBlockerView:self.touchBlockerView];
    self.shellOutlineView.alpha = 1.0;

    [UIView animateWithDuration:0.50
                          delay:0.0
         usingSpringWithDamping:0.88
          initialSpringVelocity:0.4
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        self.windowWrapperView.frame = mini;
        [self _setWindowCornerRadius:20.0];
        self.headerHandleBar.frame = CGRectMake((mini.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0);
        // 挂起迷你小窗直接隐藏顶部横条
        self.headerHandleBar.alpha = 0.0;
        self.bottomHandleBar.transform = CGAffineTransformMakeScale(0.35, 1.0);
        [self _layoutBottomChromeForFrame:mini expanded:NO];
        [self _updateTouchZonesForSize:mini.size expanded:NO];
        [self.view layoutIfNeeded];
        [self.windowWrapperView layoutIfNeeded];
        [self.containerBlurView layoutIfNeeded];
        [self syncSceneFrame];
    } completion:nil];

    [self _scheduleShellOutlineAutoHide];
}

- (void)_updateAdaptiveChromeAppearance {
    BOOL isDark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);

    // 1. 顶部胶囊菜单：毛玻璃材质 + 对比描边 + 高对比图标（无论白底黑底均清晰分离）
    _pillBlurView.effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
    _pillBlurView.layer.borderColor = isDark
        ? [UIColor colorWithWhite:1.0 alpha:0.22].CGColor
        : [UIColor colorWithWhite:0.0 alpha:0.14].CGColor;
    _pillContainer.layer.shadowOpacity = isDark ? 0.40f : 0.20f;

    UIColor *tint = isDark
        ? [UIColor colorWithWhite:0.96 alpha:0.95]
        : [UIColor colorWithWhite:0.12 alpha:0.95];

    for (UIView *sub in _pillStackView.arrangedSubviews) {
        if ([sub isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sub;
            btn.tintColor = tint;
            [btn setTitleColor:tint forState:UIControlStateNormal];
        }
    }

    // 2. 顶部与底部居中横条：纯中性灰胶囊（无白边），在纯黑与纯白背景下都自然清晰
    UIColor *handleFill = [UIColor colorWithWhite:0.52 alpha:0.80];
    _headerHandleBar.backgroundColor = handleFill;
    _headerHandleBar.layer.borderWidth = 0.0;
    _bottomHandleBar.backgroundColor = handleFill;
    _bottomHandleBar.layer.borderWidth = 0.0;

    // 3. 底部左右圆弧缩放手柄：亮白色弧线 + 柔和深色阴影，浅色/深色壁纸及 App 上都清晰可见
    CGColorRef arcColor = isDark
        ? [UIColor colorWithWhite:0.92 alpha:0.90].CGColor
        : [UIColor colorWithWhite:1.0 alpha:0.95].CGColor;
    _bottomLeftArcLayer.strokeColor = arcColor;
    _bottomRightArcLayer.strokeColor = arcColor;
    _bottomLeftArcLayer.shadowOpacity = isDark ? 0.55f : 0.42f;
    _bottomRightArcLayer.shadowOpacity = isDark ? 0.55f : 0.42f;

    self.containerBlurView.layer.borderColor = [self adaptiveBorderColor].CGColor;
}

- (void)_updatePillAppearance {
    [self _updateAdaptiveChromeAppearance];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (self.traitCollection.userInterfaceStyle != previousTraitCollection.userInterfaceStyle) {
        [self _updateAdaptiveChromeAppearance];
    }
}

#pragma mark - 贴边单图标纯数学反推展开坐标（不缓存旧位置）

/**
 * 根据当前贴边单图标的实时位置与所在侧边，纯函数反推还原形态的展开位置：
 * - 迷你小窗（贴边时采用中心对齐）：反推 y = dockMidY - miniH / 2，x 就近贴当前侧边；
 * - 大窗（贴边时采用顶部对齐）：反推 y = dockY，x 就近贴当前侧边；
 * 若小图标未移动则精准回到进入前的位置；若小图标被上下/左右移动过，则自然呈现对应的相对位移。
 */
- (CGRect)_computeRestoreFrameForDockRect:(CGRect)dockRect isLeft:(BOOL)isLeft targetState:(HyperFloatingState)targetState {
    CGRect vp = [self hyperPhysicalScreenBounds];
    CGFloat screenW = vp.size.width;
    CGFloat screenH = vp.size.height;
    BOOL isViewportLandscape = (screenW > screenH);
    CGFloat topSafe = isViewportLandscape ? 12.0 : 54.0;
    CGFloat bottomSafe = isViewportLandscape ? 12.0 : 45.0;

    if (targetState == HyperFloatingStateMini) {
        CGSize miniSize = self.miniFrame.size;
        CGFloat x = isLeft ? 12.0 : (screenW - miniSize.width - 12.0);
        CGFloat dockMidY = CGRectGetMidY(dockRect);
        CGFloat y = MAX(topSafe, MIN(dockMidY - miniSize.height * 0.5, screenH - miniSize.height - bottomSafe));
        return CGRectMake(x, y, miniSize.width, miniSize.height);
    }

    CGSize expSize = self.expandedFrame.size;
    CGFloat x = isLeft ? 12.0 : (screenW - expSize.width - 12.0);
    CGFloat y = MAX(topSafe, MIN(dockRect.origin.y, screenH - expSize.height - bottomSafe));
    return CGRectMake(x, y, expSize.width, expSize.height);
}

/**
 * 纯数学全屏相对位置映射：根据迷你小窗在屏幕安全可移动范围内的归一化比例 (rx, ry)，
 * 映射到大窗的全屏安全可移动范围（不缓存旧坐标，拖到哪儿就在对应全屏相对位置展开）。
 */
- (CGRect)_computeExpandedFrameFromMiniRect:(CGRect)miniRect {
    CGRect vp = [self hyperPhysicalScreenBounds];
    CGFloat screenW = vp.size.width;
    CGFloat screenH = vp.size.height;
    BOOL isViewportLandscape = (screenW > screenH);
    CGFloat topSafe = isViewportLandscape ? 12.0 : 54.0;
    CGFloat bottomSafe = isViewportLandscape ? 12.0 : 45.0;
    CGSize expSize = self.expandedFrame.size;

    CGFloat miniMaxX = MAX(1.0, screenW - miniRect.size.width - 24.0);
    CGFloat miniMaxY = MAX(1.0, screenH - miniRect.size.height - topSafe - bottomSafe);
    CGFloat rx = MAX(0.0, MIN((miniRect.origin.x - 12.0) / miniMaxX, 1.0));
    CGFloat ry = MAX(0.0, MIN((miniRect.origin.y - topSafe) / miniMaxY, 1.0));

    CGFloat expMaxX = MAX(0.0, screenW - expSize.width - 24.0);
    CGFloat expMaxY = MAX(0.0, screenH - expSize.height - topSafe - bottomSafe);
    CGFloat targetX = 12.0 + rx * expMaxX;
    CGFloat targetY = topSafe + ry * expMaxY;
    return CGRectMake(targetX, targetY, expSize.width, expSize.height);
}

#pragma mark - 胶囊按钮事件

- (void)_pillDockTapped:(id)sender {
    [self _hidePillImmediately];
    if (!g_sideDockingEnabled) return;
    CGRect vp = [self hyperPhysicalScreenBounds];
    CGFloat screenW = vp.size.width;
    CGFloat screenH = vp.size.height;
    BOOL isViewportLandscape = (screenW > screenH);
    CGFloat topSafe = isViewportLandscape ? 12.0 : 54.0;
    CGFloat bottomSafe = isViewportLandscape ? 12.0 : 45.0;
    _stateBeforeDock = HyperFloatingStateExpanded;
    CGFloat proposedCenterY = self.windowWrapperView.center.y;
    CGFloat resolvedCenterY = [[HyperWindowManager sharedManager] resolveDockedYForWindow:(HyperFloatingWindow *)self.view.window proposedCenterY:proposedCenterY];
    CGRect mini = self.miniFrame;
    mini.origin.y = MAX(topSafe, MIN(resolvedCenterY - 24.0, screenH - 48.0 - bottomSafe));
    self.miniFrame = mini;
    HyperFloatingState dockState = (self.windowWrapperView.center.x < screenW * 0.5)
        ? HyperFloatingStateDockedLeft
        : HyperFloatingStateDockedRight;
    [self switchToState:dockState animated:YES];
}

- (void)_pillMiniTapped:(id)sender {
    [self _hidePillImmediately];
    CGFloat screenW = [self hyperPhysicalScreenBounds].size.width;
    BOOL isLeft = (self.windowWrapperView.center.x < screenW * 0.5);
    [self _snapToHangUpMiniIsLeft:isLeft keepNearestY:YES];
}

- (void)_pillCloseOnlyTapped:(id)sender {
    [self _hidePillImmediately];
    [self switchToState:HyperFloatingStateHidden animated:YES];
}

static void HFRemoveAllLayerAnimationsRecursively(UIView *view) {
    if (!view) return;
    [view.layer removeAllAnimations];
    for (UIView *sub in view.subviews) {
        HFRemoveAllLayerAnimationsRecursively(sub);
    }
}

static CGFloat HFExpandRotationAngleForOrientation(UIInterfaceOrientation orientation) {
    switch (orientation) {
        case UIInterfaceOrientationLandscapeRight:
            return (CGFloat)M_PI_2;
        case UIInterfaceOrientationLandscapeLeft:
            return (CGFloat)(-M_PI_2);
        case UIInterfaceOrientationPortraitUpsideDown:
            return (CGFloat)M_PI;
        case UIInterfaceOrientationPortrait:
        default:
            return 0.0;
    }
}

- (void)_finishAndRemoveFullscreenExpandWindow {
    if (_fullscreenHandoffFinished) return;
    _fullscreenHandoffFinished = YES;
    HFClearSuppressLaunchAnimation();

    // 真实全屏 App 已在底层像素级就位，立即无痕撤掉浮窗与暗化垫层，避免淡出时露出暗色背景产生“重新加载/闪暗”错觉
    [_fullscreenExpandSnapshotView removeFromSuperview];
    _fullscreenExpandSnapshotView = nil;
    [_fullscreenExpandBackdropView removeFromSuperview];
    _fullscreenExpandBackdropView = nil;

    _skipBackgroundSceneOnRelease = YES;
    [self hostApplication:nil];

    self.isExpandingToFullscreen = NO;
    self.expandingFullscreenBundleID = nil;
    _fullscreenVisualReady = NO;
    _fullscreenAppFrontReady = NO;
    _fullscreenWaitingTxIdle = NO;
    _currentState = HyperFloatingStateHidden;

    UIWindow *win = self.view.window;
    if ([win isKindOfClass:[HyperFloatingWindow class]]) {
        [[HyperWindowManager sharedManager] removeWindow:(HyperFloatingWindow *)win];
    } else {
        win.hidden = YES;
    }
}

- (void)_tryCompleteFullscreenHandoffIfReady {
    if (!self.isExpandingToFullscreen || _fullscreenHandoffFinished) return;
    if (_fullscreenVisualReady && _fullscreenAppFrontReady) {
        if (!HFIsMainWorkspaceTransactionBusy()) {
            [self _finishAndRemoveFullscreenExpandWindow];
            return;
        }
        if (_fullscreenWaitingTxIdle) return;
        _fullscreenWaitingTxIdle = YES;
        __weak typeof(self) weakSelf = self;
        HFWaitForMainWorkspaceIdleThen(0.50, ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf->_fullscreenWaitingTxIdle = NO;
            [strongSelf _finishAndRemoveFullscreenExpandWindow];
        });
    }
}

- (void)notifyFullscreenHandoffDidReachFront {
    if (!self.isExpandingToFullscreen || _fullscreenHandoffFinished) return;
    _fullscreenAppFrontReady = YES;
    // 给底层真实 App 1~2 帧合成缓冲，若视觉展开也已到位则瞬间无痕交接
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.03 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf _tryCompleteFullscreenHandoffIfReady];
    });
}

- (void)_executeSilentFullscreenLaunchForBundleID:(NSString *)bundleID {
    if (!self.isExpandingToFullscreen || _fullscreenHandoffFinished || !bundleID.length) return;

    // 极少数自定义 Scene 需先释放以便目标 App 回到主 Scene；绝大多数自然 Scene 保持 _UIContextLayerHostView 实时显示直至真实全屏 App 就位
    if (self.isCustomScene) {
        _skipBackgroundSceneOnRelease = YES;
        [self hostApplication:nil];
    }

    HFLaunchAppFullscreenWithoutAnimation(bundleID);

    // 若该 App 原本就已是前台最顶层，frontDisplayDidChange: 不会再次触发，主动校验一次
    UIApplication *sbApp = [UIApplication sharedApplication];
    if ([sbApp respondsToSelector:@selector(_accessibilityFrontMostApplication)]) {
        id frontApp = [sbApp _accessibilityFrontMostApplication];
        NSString *frontBid = (frontApp && [frontApp respondsToSelector:@selector(bundleIdentifier)])
            ? [frontApp bundleIdentifier] : nil;
        if ([frontBid isEqualToString:bundleID]) {
            _fullscreenAppFrontReady = YES;
            [self _tryCompleteFullscreenHandoffIfReady];
        }
    }
}

- (void)_triggerSilentFullscreenLaunchForBundleID:(NSString *)bundleID {
    if (!self.isExpandingToFullscreen || _fullscreenHandoffFinished || !bundleID.length) return;
    CFTimeInterval sinceCorner = CACurrentMediaTime() - HFLastCornerGestureReleaseTimestamp();
    BOOL wsBusy = HFIsMainWorkspaceTransactionBusy();

    // 已知限制 / TODO（交由后续优化）：
    // 上滑挂起迷你小窗松手后，系统 SBDeckSwitcherPanGestureWorkspaceTransaction / SBFluidSwitcher
    // 的回桌面图标动画约持续 0.65~0.75s。若在不到 0.78s 内极速双击全屏并立刻切前台，会硬打断
    // 回图标过渡动画，触发 SBFluidSwitcher 残留卡片裁切/半透明错乱。
    // 当前采用安全保守的 0.78s 最小避让窗口（仅在极速连招时补足约 0.15~0.25s 延迟，正常使用 0 延迟）；
    // 代价是极速连招刚进入全屏的约 0.2s 内无法立刻上拉多任务，如需根除需安全介入并收尾
    // SBDeckSwitcherPanGestureWorkspaceTransaction 状态机（跨 iOS 版本风险较高，暂不强行介入）。
    static const CFTimeInterval kMinCornerSettleInterval = 0.78;
    if (wsBusy && sinceCorner >= 0.0 && sinceCorner < kMinCornerSettleInterval) {
        NSTimeInterval remaining = kMinCornerSettleInterval - sinceCorner;
        HFLog(@"[FullscreenExpand] Delaying silent launch by %.3fs to clear corner home-gesture animation", remaining);
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(remaining * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            [strongSelf _executeSilentFullscreenLaunchForBundleID:bundleID];
        });
        return;
    }

    [self _executeSilentFullscreenLaunchForBundleID:bundleID];
}

- (void)_expandToFullscreen {
    if (self.isExpandingToFullscreen) return;
    [self _hidePillImmediately];
    [self _cancelMiniDoubleTapOverlay];
    NSString *bundleID = [self.hostedBundleID copy];
    HFLog(@"_expandToFullscreen: returning to fullscreen for %@ (customAnim=%d)", bundleID, g_fullscreenExpandAnim);

    if (!g_fullscreenExpandAnim || !bundleID.length) {
        // 旧版逻辑：先关闭小窗，再由系统默认动画打开全屏应用
        _skipBackgroundSceneOnRelease = YES;
        [self hostApplication:nil];
        [self switchToState:HyperFloatingStateHidden animated:YES];

        if (bundleID.length > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.28 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIApplication *app = [UIApplication sharedApplication];
                if ([app respondsToSelector:@selector(launchApplicationWithIdentifier:suspended:)]) {
                    [app launchApplicationWithIdentifier:bundleID suspended:NO];
                }
            });
        }
        return;
    }

    self.isExpandingToFullscreen = YES;
    self.expandingFullscreenBundleID = bundleID;
    _fullscreenHandoffFinished = NO;
    _fullscreenVisualReady = NO;
    _fullscreenAppFrontReady = NO;
    _fullscreenWaitingTxIdle = NO;

    [self _cancelCornerArcsTimer];
    [self _cancelShellOutlineTimer];
    [self _clearFullscreenKeyboardViews];
    [self setWindowFocusedForAssertions:NO];
    _panGesture.enabled = NO;
    _tapGesture.enabled = NO;
    _longPressGesture.enabled = NO;
    self.view.userInteractionEnabled = NO;

    // 动画期间窗口降级至系统状态栏（StatusBar=1000）、其他小窗（StatusBar+500）与侧边栏（StatusBar+900）之下，
    // 让原生系统状态栏全程保持在最上方立即可见，绝不遮挡其他小窗，也不出现状态栏延迟淡入
    if (self.view.window) {
        self.view.window.windowLevel = UIWindowLevelNormal + 500.0;
    }

    // 仅当存在非恒等缩放/位移 transform（如底部横条下拉形变）时才先归一化；
    // 迷你小窗双击中途打断时保留 UIKit 叠加弹簧动画的实时速度向量，实现真正的一镜到底无缝接力！
    BOOL hasNonIdentityTransform = !CGAffineTransformIsIdentity(self.windowWrapperView.transform);
    if (hasNonIdentityTransform) {
        CALayer *presLayer = self.windowWrapperView.layer.presentationLayer;
        CGRect startVisualFrame = presLayer ? presLayer.frame : self.windowWrapperView.frame;
        if (CGRectIsEmpty(startVisualFrame) || startVisualFrame.size.width < 10.0 || startVisualFrame.size.height < 10.0) {
            startVisualFrame = self.windowWrapperView.frame;
        }
        CALayer *blurPres = self.containerBlurView.layer.presentationLayer;
        CGFloat startCornerRadius = blurPres ? blurPres.cornerRadius : self.containerBlurView.layer.cornerRadius;

        HFRemoveAllLayerAnimationsRecursively(self.windowWrapperView);

        [UIView performWithoutAnimation:^{
            self.windowWrapperView.transform = CGAffineTransformIdentity;
            self.windowWrapperView.bounds = CGRectMake(0.0, 0.0, startVisualFrame.size.width, startVisualFrame.size.height);
            self.windowWrapperView.center = CGPointMake(CGRectGetMidX(startVisualFrame), CGRectGetMidY(startVisualFrame));
            self.windowWrapperView.alpha = 1.0;
            self.containerBlurView.frame = self.windowWrapperView.bounds;
            self.containerBlurView.contentView.frame = self.containerBlurView.bounds;
            self.contentView.frame = self.containerBlurView.contentView.bounds;
            self.containerBlurView.layer.cornerRadius = startCornerRadius;
            if (@available(iOS 13.0, *)) {
                self.containerBlurView.layer.cornerCurve = kCACornerCurveContinuous;
            }
            self.headerHandleBar.bounds = CGRectMake(0.0, 0.0, 40.0, 5.0);
            self.headerHandleBar.center = CGPointMake(startVisualFrame.size.width * 0.5, 12.5);
            CGFloat startBottomW = MIN(64.0, MAX(44.0, startVisualFrame.size.width * 0.22));
            self.bottomHandleBar.transform = CGAffineTransformIdentity;
            self.bottomHandleBar.bounds = CGRectMake(0.0, 0.0, startBottomW, 4.5);
            self.bottomHandleBar.center = CGPointMake(startVisualFrame.size.width * 0.5, startVisualFrame.size.height - 7.0);
            [self.windowWrapperView setNeedsLayout];
            [self.windowWrapperView layoutIfNeeded];
            [self.containerBlurView setNeedsLayout];
            [self.containerBlurView layoutIfNeeded];
            [self syncSceneFrame];
        }];
    } else if (@available(iOS 13.0, *)) {
        self.containerBlurView.layer.cornerCurve = kCACornerCurveContinuous;
    }

    // 底层轻微暗化遮罩（同处 StatusBar+100 窗口内，绝不覆盖其他小窗与侧边栏）
    [_fullscreenExpandBackdropView removeFromSuperview];
    UIView *backdrop = [[UIView alloc] initWithFrame:self.view.bounds];
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    backdrop.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.22];
    backdrop.alpha = 0.0;
    backdrop.userInteractionEnabled = NO;
    [self.view insertSubview:backdrop belowSubview:self.windowWrapperView];
    _fullscreenExpandBackdropView = backdrop;

    CGRect vpBounds = self.view.bounds;
    if (CGRectIsEmpty(vpBounds) || vpBounds.size.width < 10.0 || vpBounds.size.height < 10.0) {
        vpBounds = [self hyperPhysicalScreenBounds];
    }
    CGPoint targetCenter = CGPointMake(vpBounds.size.width * 0.5, vpBounds.size.height * 0.5);

    CGRect logicalBounds = [self hyperLogicalScreenBounds];
    CGFloat shortSide = MAX(1.0, logicalBounds.size.width);
    CGFloat longSide  = MAX(1.0, logicalBounds.size.height);
    UIInterfaceOrientation sceneOri = [self hostedSceneInterfaceOrientation];
    BOOL isSceneLandscape = UIInterfaceOrientationIsLandscape(sceneOri);
    BOOL isViewportLandscape = (vpBounds.size.width > vpBounds.size.height);
    BOOL orientationMismatch = (isViewportLandscape != isSceneLandscape);

    CGRect targetBounds;
    CGFloat targetRotation = 0.0;
    if (orientationMismatch) {
        CGFloat visW = isSceneLandscape ? longSide : shortSide;
        CGFloat visH = isSceneLandscape ? shortSide : longSide;
        targetBounds = CGRectMake(0.0, 0.0, visW, visH);
        targetRotation = HFExpandRotationAngleForOrientation(sceneOri) - HFExpandRotationAngleForOrientation(self.hyperInterfaceOrientation);
        while (targetRotation > M_PI) targetRotation -= 2.0 * M_PI;
        while (targetRotation < -M_PI) targetRotation += 2.0 * M_PI;
    } else {
        targetBounds = CGRectMake(0.0, 0.0, vpBounds.size.width, vpBounds.size.height);
        targetRotation = 0.0;
    }

    CGFloat targetCornerRadius = HFDeviceDisplayCornerRadius();
    CGFloat targetBottomW = MIN(64.0, MAX(44.0, targetBounds.size.width * 0.22));

    __weak typeof(self) weakSelf = self;

    // 1. 浮窗装饰元素（顶部横条、底部横条、外框、底角弧线）快速柔和淡出，同时几何位置严格居中跟随
    [UIView animateWithDuration:0.14
                          delay:0.0
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.shellOutlineView.alpha = 0.0;
        strongSelf.headerHandleBar.alpha = 0.0;
        strongSelf.bottomHandleBar.alpha = 0.0;
        strongSelf.bottomLeftArcView.alpha = 0.0;
        strongSelf.bottomRightArcView.alpha = 0.0;
    } completion:nil];

    // 2. 主体采用 UIKit 叠加临界阻尼弹簧（BeginFromCurrentState 自动继承双击迷你小窗在途动量，一镜到底无停顿）
    [UIView animateWithDuration:0.38
                          delay:0.0
         usingSpringWithDamping:0.96
          initialSpringVelocity:0.0
                        options:(UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction)
                     animations:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.windowWrapperView.bounds = targetBounds;
        strongSelf.windowWrapperView.center = targetCenter;
        strongSelf.windowWrapperView.transform = (fabs(targetRotation) > 0.001)
            ? CGAffineTransformMakeRotation(targetRotation)
            : CGAffineTransformIdentity;
        strongSelf.windowWrapperView.alpha = 1.0;
        strongSelf.windowWrapperView.layer.shadowOpacity = 0.0;

        strongSelf.containerBlurView.frame = targetBounds;
        strongSelf.containerBlurView.contentView.frame = targetBounds;
        strongSelf.containerBlurView.layer.cornerRadius = targetCornerRadius;
        strongSelf.containerBlurView.layer.shadowOpacity = 0.0;
        strongSelf.containerBlurView.layer.borderWidth = 0.0;
        strongSelf.contentView.frame = targetBounds;

        // 顶部小药丸与底部横条在淡出期间严格居中跟随窗口边缘，绝不偏移或乱飞
        strongSelf.headerHandleBar.bounds = CGRectMake(0.0, 0.0, 40.0, 5.0);
        strongSelf.headerHandleBar.center = CGPointMake(targetBounds.size.width * 0.5, 12.5);
        strongSelf.bottomHandleBar.bounds = CGRectMake(0.0, 0.0, targetBottomW, 4.5);
        strongSelf.bottomHandleBar.center = CGPointMake(targetBounds.size.width * 0.5, targetBounds.size.height - 9.0);
        strongSelf.bottomHandleBar.transform = CGAffineTransformIdentity;

        [strongSelf.windowWrapperView layoutIfNeeded];
        [strongSelf.containerBlurView layoutIfNeeded];

        if (strongSelf.hostedView && strongSelf.hostedView.superview == strongSelf.contentView) {
            strongSelf.hostedView.center = CGPointMake(targetBounds.size.width * 0.5, targetBounds.size.height * 0.5);
            strongSelf.hostedView.transform = CGAffineTransformIdentity;
        }
        if (strongSelf.appIconView && strongSelf.appIconView.alpha > 0.01) {
            CGFloat iconSz = 76.0;
            strongSelf.appIconView.frame = CGRectMake((targetBounds.size.width - iconSz) * 0.5,
                                                      (targetBounds.size.height - iconSz) * 0.5,
                                                      iconSz, iconSz);
            strongSelf.appIconView.layer.cornerRadius = iconSz * 0.22;
        }

        backdrop.alpha = 1.0;
    } completion:nil];

    // 3. 并行静默拉起与无痕接管（不等 CASpringAnimation 尾部 0.7s+ 数学收敛才切前台）：
    //    - t=0.22s：窗口已覆盖绝大部分屏幕时，在底层静默无动画拉起真实全屏 App（同时实时 hostedView 保持显示不黑屏）
    //    - t=0.33s：视觉已完全撑满全屏，若真实 App 已就位则瞬间 0 延迟交接（可立即上滑退出、无二次加载/闪暗）
    //    - t=0.58s：兜底安全释放
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.22 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf _triggerSilentFullscreenLaunchForBundleID:bundleID];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.33 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_fullscreenHandoffFinished) return;
        strongSelf->_fullscreenVisualReady = YES;
        [strongSelf _tryCompleteFullscreenHandoffIfReady];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.95 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf _finishAndRemoveFullscreenExpandWindow];
    });
}

- (void)_pillCloseTapped:(id)sender {
    [self _expandToFullscreen];
}

#pragma mark - 点击与拖动交互

- (void)_cancelMiniDoubleTapOverlay {
    if (_miniDoubleTapExpireBlock) {
        dispatch_block_cancel(_miniDoubleTapExpireBlock);
        _miniDoubleTapExpireBlock = nil;
    }
    if (_miniDoubleTapOverlay) {
        _miniDoubleTapOverlay.hidden = YES;
        _miniDoubleTapOverlay.userInteractionEnabled = NO;
        HFSetLayerHitTestsAsOpaque(_miniDoubleTapOverlay.layer, NO);
    }
}

- (void)_armMiniDoubleTapOverlayWithFrame:(CGRect)fixedFrame {
    [self _cancelMiniDoubleTapOverlay];
    if (!g_doubleTapMiniFullscreen || !self.view || CGRectIsEmpty(fixedFrame)) return;

    BOOL useOpaqueHit = HFUseOpaqueHitTouchZones();
    if (!_miniDoubleTapOverlay) {
        _miniDoubleTapOverlay = [[UIControl alloc] initWithFrame:fixedFrame];
        _miniDoubleTapOverlay.autoresizingMask = UIViewAutoresizingNone;
        _miniDoubleTapOverlay.backgroundColor = useOpaqueHit
            ? [UIColor clearColor]
            : [UIColor colorWithWhite:0.0 alpha:0.01];
        _miniDoubleTapOverlay.exclusiveTouch = YES;
        [_miniDoubleTapOverlay addTarget:self action:@selector(_handleMiniDoubleTapOverlayTapped:) forControlEvents:UIControlEventTouchDown];
        [self.view addSubview:_miniDoubleTapOverlay];
    } else if (_miniDoubleTapOverlay.superview != self.view) {
        [self.view addSubview:_miniDoubleTapOverlay];
    }

    _miniDoubleTapOverlay.frame = fixedFrame;
    _miniDoubleTapOverlay.backgroundColor = g_showTouchZoneOverlay
        ? [UIColor colorWithRed:1.0 green:0.15 blue:0.15 alpha:0.32]
        : (useOpaqueHit ? [UIColor clearColor] : [UIColor colorWithWhite:0.0 alpha:0.01]);
    _miniDoubleTapOverlay.layer.borderWidth = g_showTouchZoneOverlay ? 1.5 : 0.0;
    _miniDoubleTapOverlay.layer.borderColor = g_showTouchZoneOverlay
        ? [UIColor colorWithRed:1.0 green:0.0 blue:0.0 alpha:0.9].CGColor
        : nil;
    _miniDoubleTapOverlay.userInteractionEnabled = YES;
    _miniDoubleTapOverlay.hidden = NO;
    HFSetLayerHitTestsAsOpaque(_miniDoubleTapOverlay.layer, useOpaqueHit);
    [self.view bringSubviewToFront:_miniDoubleTapOverlay];

    __weak typeof(self) weakSelf = self;
    dispatch_block_t expireBlock = dispatch_block_create(0, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_miniDoubleTapExpireBlock = nil;
        [strongSelf _cancelMiniDoubleTapOverlay];
    });
    _miniDoubleTapExpireBlock = expireBlock;
    NSTimeInterval interval = MAX(0.05, MIN(0.50, g_doubleTapMiniInterval));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval * NSEC_PER_SEC)), dispatch_get_main_queue(), expireBlock);
}

- (void)_handleMiniDoubleTapOverlayTapped:(id)sender {
    (void)sender;
    [self _cancelMiniDoubleTapOverlay];
    if (_currentState == HyperFloatingStateHidden || !self.hostedBundleID.length) return;
    HFLog(@"Double-tap mini overlay tapped -> expanding to fullscreen");
    [self _expandToFullscreen];
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if (_currentState == HyperFloatingStateDockedLeft || _currentState == HyperFloatingStateDockedRight) {
        // 恢复进入贴边单图标之前的形态（大窗或迷你小窗），位置由当前图标坐标通过纯函数就近反推
        HyperFloatingState targetState = (_stateBeforeDock == HyperFloatingStateMini)
            ? HyperFloatingStateMini
            : HyperFloatingStateExpanded;
        BOOL isLeft = (_currentState == HyperFloatingStateDockedLeft);
        CGRect restoredFrame = [self _computeRestoreFrameForDockRect:self.windowWrapperView.frame
                                                              isLeft:isLeft
                                                         targetState:targetState];
        if (targetState == HyperFloatingStateMini) {
            self.miniFrame = restoredFrame;
        } else {
            self.expandedFrame = restoredFrame;
        }
        [self switchToState:targetState animated:YES];
        return;
    }

    if (_currentState == HyperFloatingStateMini) {
        // 若本次是由“底部上滑”进入迷你小窗，首次点击放大使用标准比例（横屏 App 自动横向展开）
        if (self.useFixedExpandScaleFromBottomGesture) {
            self.useFixedExpandScaleFromBottomGesture = NO;
            CGRect vp = [self hyperPhysicalScreenBounds];
            CGFloat screenW = vp.size.width;
            CGFloat screenH = vp.size.height;
            BOOL isViewportLandscape = (screenW > screenH);
            CGFloat topSafe = isViewportLandscape ? 12.0 : 54.0;
            CGFloat bottomSafe = isViewportLandscape ? 12.0 : 45.0;
            CGRect logical = [self hyperLogicalScreenBounds];
            CGFloat portraitAspect = (logical.size.width > 0.0) ? (logical.size.height / logical.size.width) : 2.16;

            CGFloat fixedW, fixedH;
            if ([self isHostedSceneLandscape]) {
                fixedW = isViewportLandscape ? MIN(screenW * 0.52, 420.0) : (screenW * 0.86);
                fixedH = MIN(fixedW / portraitAspect, screenH - topSafe - bottomSafe);
            } else if (isViewportLandscape) {
                fixedH = MIN(screenH - topSafe - bottomSafe, 320.0);
                fixedW = fixedH / portraitAspect;
            } else {
                fixedW = screenW * 0.70;
                fixedH = MIN(fixedW * portraitAspect, screenH - topSafe - bottomSafe);
            }
            CGRect exp = self.expandedFrame;
            exp.size = CGSizeMake(fixedW, fixedH);
            self.expandedFrame = exp;
        }
        // 按迷你小窗当前的全屏相对比例位置直接展开回大窗（不缓存旧坐标）
        CGRect initialMiniFrame = self.windowWrapperView.frame;
        self.expandedFrame = [self _computeExpandedFrameFromMiniRect:initialMiniFrame];
        [self switchToState:HyperFloatingStateExpanded animated:YES];
        if (g_doubleTapMiniFullscreen) {
            [self _armMiniDoubleTapOverlayWithFrame:initialMiniFrame];
        }
        return;
    }

    if (_currentState == HyperFloatingStateExpanded) {
        CGPoint pt = [gesture locationInView:self.windowWrapperView];
        if (_isPillVisible) {
            if (!CGRectContainsPoint(_pillContainer.frame, pt)) {
                [self _hidePill];
            }
            return;
        }

        if (!_topTouchOverlay.hidden && CGRectContainsPoint(_topTouchOverlay.frame, pt)) {
            [self _showPill];
        } else if (g_tapTopBarSideMini && !_topLeftDragOverlay.hidden && CGRectContainsPoint(_topLeftDragOverlay.frame, pt)) {
            [self _snapToHangUpMiniIsLeft:YES keepNearestY:YES];
        } else if (g_tapTopBarSideMini && !_topRightDragOverlay.hidden && CGRectContainsPoint(_topRightDragOverlay.frame, pt)) {
            [self _snapToHangUpMiniIsLeft:NO keepNearestY:YES];
        }
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)gesture {
    CGPoint translation = [gesture translationInView:self.view];
    CGPoint velocity = [gesture velocityInView:self.view];
    CGRect vp = [self hyperPhysicalScreenBounds];
    CGFloat screenW = vp.size.width;
    CGFloat screenH = vp.size.height;
    UIEdgeInsets safe = [self _safeMarginsForViewportSize:vp.size];
    CGFloat leftSafe = safe.left;
    CGFloat rightSafe = safe.right;
    CGFloat topSafe = safe.top;
    CGFloat bottomSafe = safe.bottom;
    CGRect logical = [self hyperLogicalScreenBounds];
    CGFloat portraitAspect = (logical.size.width > 0.0) ? (logical.size.height / logical.size.width) : 2.16;
    CGFloat aspect = [self isHostedSceneLandscape] ? (1.0 / portraitAspect) : portraitAspect;

    if (gesture.state == UIGestureRecognizerStateBegan) {
        _panStartFrameOrigin = _windowWrapperView.frame.origin;
        _panStartFrame = _windowWrapperView.frame;
        _panMode = _pendingPanMode;
        _bottomBarHapticFired = NO;
        _hangUpArmed = NO;
        _hangUpIsLeft = NO;
        _resizeStartOffsetW = 0.0;

        if (_panMode == HyperPanModeNone) {
            return;
        }

        if (_currentState == HyperFloatingStateExpanded) {
            CGFloat denom = 1.0 + aspect * aspect;
            CGPoint ptInView = _panTouchDownInView;
            if (_panMode == HyperPanModeResizeBottomLeft) {
                [self _cancelCornerArcsTimer];
                self.bottomLeftArcView.alpha = 1.0;
                self.bottomRightArcView.alpha = 1.0;
                _bottomLeftArcLayer.lineWidth = 5.5;
                [_actionHaptic prepare];
                if (!g_freeResizeEnabled) {
                    CGFloat dx0 = CGRectGetMaxX(_panStartFrame) - ptInView.x;
                    CGFloat dy0 = ptInView.y - _panStartFrame.origin.y;
                    CGFloat rawW0 = (dx0 + dy0 * aspect) / denom;
                    _resizeStartOffsetW = rawW0 - _panStartFrame.size.width;
                }
            } else if (_panMode == HyperPanModeResizeBottomRight) {
                [self _cancelCornerArcsTimer];
                self.bottomLeftArcView.alpha = 1.0;
                self.bottomRightArcView.alpha = 1.0;
                _bottomRightArcLayer.lineWidth = 5.5;
                [_actionHaptic prepare];
                if (!g_freeResizeEnabled) {
                    CGFloat dx0 = ptInView.x - _panStartFrame.origin.x;
                    CGFloat dy0 = ptInView.y - _panStartFrame.origin.y;
                    CGFloat rawW0 = (dx0 + dy0 * aspect) / denom;
                    _resizeStartOffsetW = rawW0 - _panStartFrame.size.width;
                }
            } else if (_panMode == HyperPanModeBottomBar) {
                [_actionHaptic prepare];
                [UIView animateWithDuration:0.2
                                      delay:0.0
                     usingSpringWithDamping:0.8
                      initialSpringVelocity:0.0
                                    options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction)
                                 animations:^{
                    self.bottomHandleBar.transform = CGAffineTransformMakeScale(1.18, 1.2);
                } completion:nil];
            }
        }
        return;
    }

    if (_panMode == HyperPanModeNone) {
        return;
    }

    if (gesture.state == UIGestureRecognizerStateChanged) {
        if (_panMode == HyperPanModeResizeBottomLeft || _panMode == HyperPanModeResizeBottomRight) {
            BOOL isLeftCorner = (_panMode == HyperPanModeResizeBottomLeft);
            if (!g_freeResizeEnabled) {
                // 锁定屏幕纵横比 1:1 跟手缩放（同时受当前视口宽高安全区约束，避免横屏下竖屏小窗撑出屏幕或误触发挂起）
                CGPoint ptInView = [gesture locationInView:self.view];
                CGFloat denom = 1.0 + aspect * aspect;
                CGFloat dx = isLeftCorner
                    ? (CGRectGetMaxX(_panStartFrame) - ptInView.x)
                    : (ptInView.x - _panStartFrame.origin.x);
                CGFloat dy = ptInView.y - _panStartFrame.origin.y;
                CGFloat rawW = (dx + dy * aspect) / denom - _resizeStartOffsetW;

                CGFloat availW = MAX(120.0, screenW - leftSafe - rightSafe);
                CGFloat availH = MAX(120.0, screenH - topSafe - bottomSafe);
                CGFloat maxW = MIN(availW * 0.96, availH / aspect);
                CGFloat minW = MIN(maxW * 0.60, MAX(72.0, maxW * 0.28));
                CGFloat newW = MAX(minW, MIN(rawW, maxW));
                CGFloat newH = newW * aspect;

                CGFloat newX = isLeftCorner ? (CGRectGetMaxX(_panStartFrame) - newW) : _panStartFrame.origin.x;
                CGFloat newY = _panStartFrame.origin.y;
                newX = MAX(leftSafe, MIN(newX, screenW - newW - rightSafe));
                newY = MAX(topSafe, MIN(newY, screenH - newH - bottomSafe));

                CGRect f = CGRectMake(newX, newY, newW, newH);
                _windowWrapperView.frame = f;
                _headerHandleBar.frame = CGRectMake((f.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0);
                [self _layoutBottomChromeForFrame:f expanded:YES];
                [self _updateTouchZonesForSize:f.size expanded:YES];
                [self syncSceneFrame];

                CGFloat hangUpEnterW = MIN(maxW * 0.72, MAX(minW + 18.0, maxW * 0.39));
                CGFloat hangUpExitW = MIN(maxW * 0.78, hangUpEnterW + 10.0);
                if (!_hangUpArmed && newW < hangUpEnterW) {
                    _hangUpArmed = YES;
                    _hangUpIsLeft = (CGRectGetMidX(f) < screenW * 0.5);
                    [_actionHaptic impactOccurredWithIntensity:0.85];
                    [self _setShellOutlineVisible:YES animated:YES];
                } else if (_hangUpArmed && newW > hangUpExitW) {
                    _hangUpArmed = NO;
                    [self _setShellOutlineVisible:NO animated:YES];
                } else if (_hangUpArmed) {
                    _hangUpIsLeft = (CGRectGetMidX(f) < screenW * 0.5);
                }
                return;
            }

            // 自由小窗模式：宽、高独立自由缩放（最小 140×100，最大 96%×92%，超界橡皮筋阻尼）
            CGFloat rawW = isLeftCorner
                ? (_panStartFrame.size.width - translation.x)
                : (_panStartFrame.size.width + translation.x);
            CGFloat rawH = _panStartFrame.size.height + translation.y;

            CGFloat minW = 140.0;
            CGFloat minH = 100.0;
            CGFloat maxW = screenW * 0.96;
            CGFloat maxH = screenH * 0.92;
            CGFloat softZone = 48.0;
            CGFloat softFactor = 0.42;
            CGFloat hardFactor = 0.14;

            CGFloat (^rubberBand)(CGFloat, CGFloat, CGFloat) = ^CGFloat(CGFloat v, CGFloat lo, CGFloat hi) {
                if (v < lo) {
                    CGFloat over = lo - v;
                    CGFloat applied = (over < softZone) ? over * softFactor : (softZone * softFactor + (over - softZone) * hardFactor);
                    return MAX(72.0, lo - applied);
                }
                if (v > hi) {
                    CGFloat over = v - hi;
                    CGFloat applied = (over < softZone) ? over * softFactor : (softZone * softFactor + (over - softZone) * hardFactor);
                    return hi + applied;
                }
                return v;
            };

            CGFloat newW = rubberBand(rawW, minW, maxW);
            CGFloat newH = rubberBand(rawH, minH, maxH);

            CGFloat maxAvailW = isLeftCorner ? (CGRectGetMaxX(_panStartFrame) - leftSafe) : (screenW - _panStartFrame.origin.x - rightSafe);
            CGFloat maxAvailH = screenH - _panStartFrame.origin.y - bottomSafe;
            newW = MIN(newW, MAX(minW, maxAvailW));
            newH = MIN(newH, MAX(minH, maxAvailH));

            CGFloat newX = isLeftCorner ? (CGRectGetMaxX(_panStartFrame) - newW) : _panStartFrame.origin.x;
            CGFloat newY = _panStartFrame.origin.y;
            newX = MAX(leftSafe, MIN(newX, screenW - newW - rightSafe));
            newY = MAX(topSafe, MIN(newY, screenH - newH - bottomSafe));

            CGRect f = CGRectMake(newX, newY, newW, newH);
            _windowWrapperView.frame = f;
            _headerHandleBar.frame = CGRectMake((f.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0);
            [self _layoutBottomChromeForFrame:f expanded:YES];
            [self _updateTouchZonesForSize:f.size expanded:YES];
            [self syncSceneFrame];

            // 宽与高同时缩过最小阈值的橡皮筋区 -> 亮起 PP 壳白边准备挂起，拉回即取消（避免正常拉扁/拉窄误触）
            if (!_hangUpArmed && newW < 126.0 && newH < 175.0) {
                _hangUpArmed = YES;
                _hangUpIsLeft = (CGRectGetMidX(f) < screenW * 0.5);
                [_actionHaptic impactOccurredWithIntensity:0.85];
                [self _setShellOutlineVisible:YES animated:YES];
            } else if (_hangUpArmed && (newW > 134.0 || newH > 190.0)) {
                _hangUpArmed = NO;
                [self _setShellOutlineVisible:NO animated:YES];
            } else if (_hangUpArmed) {
                _hangUpIsLeft = (CGRectGetMidX(f) < screenW * 0.5);
            }
            return;
        }

        if (_panMode == HyperPanModeBottomBar) {
            // 底部居中横条：
            // - 向下拉：微放大预览全屏，过阈值震动
            // - 向上拖：渐进阻尼平滑缩小并上移（越过挂起阈值后持续加强阻尼继续缩小，消除硬停顿手感），拉过 55pt 且速度平缓即震动亮起白边，松手就近贴靠左右边缘
            self.bottomLeftArcView.alpha = 0.0;
            self.bottomRightArcView.alpha = 0.0;

            if (translation.y >= 0.0) {
                if (_hangUpArmed) {
                    _hangUpArmed = NO;
                    [self _setShellOutlineVisible:NO animated:YES];
                }
                CGFloat progress = MIN(translation.y / 120.0, 1.0);
                CGFloat scale = 1.0 + progress * 0.08;
                CGFloat shiftY = MIN(translation.y * 0.22, 22.0);
                _windowWrapperView.transform = CGAffineTransformConcat(
                    CGAffineTransformMakeScale(scale, scale),
                    CGAffineTransformMakeTranslation(0.0, shiftY)
                );
                _windowWrapperView.alpha = 1.0;
                _bottomHandleBar.transform = CGAffineTransformMakeScale(1.18 + progress * 0.25, 1.2);

                if (translation.y >= 48.0 && !_bottomBarHapticFired) {
                    [_actionHaptic impactOccurredWithIntensity:0.9];
                    _bottomBarHapticFired = YES;
                } else if (translation.y < 36.0) {
                    _bottomBarHapticFired = NO;
                }
            } else {
                CGFloat upDist = -translation.y;
                CGFloat horizBlend = MIN(upDist / 120.0, 1.0);
                // 渐进橡皮筋阻尼：正常上拉与慢拉挂起均生效（含禁用快速上滑关闭开关开启时），
                // 越过挂起区/亮起 PP 壳后不锁死，而是加强阻尼继续缩小与上移；横向位移按 horizBlend 连续过渡消除 y=0 瞬移
                CGFloat scaleDamp = upDist / (upDist + 240.0);
                CGFloat scale = 1.0 - 0.36 * scaleDamp;
                CGFloat shiftX = translation.x * 0.30 * horizBlend;
                CGFloat shiftY = -150.0 * (upDist / (upDist + 220.0));

                _windowWrapperView.transform = CGAffineTransformConcat(
                    CGAffineTransformMakeScale(scale, scale),
                    CGAffineTransformMakeTranslation(shiftX, shiftY)
                );
                _windowWrapperView.alpha = 1.0;
                _bottomHandleBar.transform = CGAffineTransformMakeScale(1.18 - 0.50 * scaleDamp, 1.1);

                // 慢拖过 55pt 且垂直速度平缓（< 320）-> 未松手即亮起白边并震动，准备就近挂起
                if (!_hangUpArmed && upDist >= 55.0 && fabs(velocity.y) < 320.0) {
                    _hangUpArmed = YES;
                    _hangUpIsLeft = (CGRectGetMidX(_windowWrapperView.frame) < screenW * 0.5);
                    [_actionHaptic impactOccurredWithIntensity:0.85];
                    [self _setShellOutlineVisible:YES animated:YES];
                } else if (_hangUpArmed && upDist < 40.0) {
                    _hangUpArmed = NO;
                    [self _setShellOutlineVisible:NO animated:YES];
                } else if (_hangUpArmed) {
                    _hangUpIsLeft = (CGRectGetMidX(_windowWrapperView.frame) < screenW * 0.5);
                }
            }
            return;
        }

        CGFloat factor = (_currentState == HyperFloatingStateExpanded) ? 0.85 : 1.0;
        CGRect f = _windowWrapperView.frame;
        CGFloat rawX = _panStartFrameOrigin.x + translation.x * factor;
        CGFloat rawY = _panStartFrameOrigin.y + translation.y * factor;

        if (_currentState == HyperFloatingStateExpanded) {
            // 大窗拖过屏幕左右边界时增加阻尼，需要刻意用力推/甩才触发贴边
            CGFloat minX = leftSafe;
            CGFloat maxX = screenW - f.size.width - rightSafe;
            if (rawX < minX) {
                rawX = minX + (rawX - minX) * 0.45;
            } else if (rawX > maxX) {
                rawX = maxX + (rawX - maxX) * 0.45;
            }
        } else if (_currentState == HyperFloatingStateMini) {
            // 迷你小窗左右边缘同样增加 0.45 阻力（与大窗一致），顶部保留 0.32 重阻力防误删
            CGFloat minX = leftSafe;
            CGFloat maxX = screenW - f.size.width - rightSafe;
            if (rawX < minX) {
                rawX = minX + (rawX - minX) * 0.45;
            } else if (rawX > maxX) {
                rawX = maxX + (rawX - maxX) * 0.45;
            }
            if (rawY < topSafe) {
                rawY = topSafe + (rawY - topSafe) * 0.32;
            }
        }

        f.origin.x = rawX;
        f.origin.y = rawY;
        _windowWrapperView.frame = f;
        if (_currentState == HyperFloatingStateExpanded) {
            [self _layoutBottomChromeForFrame:f expanded:YES];
        }
        return;
    }

    if (gesture.state != UIGestureRecognizerStateEnded && gesture.state != UIGestureRecognizerStateCancelled) {
        return;
    }

    // 处理底部左右角自由缩放松手（带惯性滑行 + 回弹约束；若已进入挂起阈值则就近吸附挂起）
    if (_panMode == HyperPanModeResizeBottomLeft || _panMode == HyperPanModeResizeBottomRight) {
        BOOL isLeftCorner = (_panMode == HyperPanModeResizeBottomLeft);
        _bottomLeftArcLayer.lineWidth = 4.0;
        _bottomRightArcLayer.lineWidth = 4.0;
        _panMode = HyperPanModeMove;

        if (_hangUpArmed) {
            BOOL snapLeft = _hangUpIsLeft;
            _hangUpArmed = NO;
            [self _snapToHangUpMiniIsLeft:snapLeft keepNearestY:YES];
            return;
        }

        [self _setShellOutlineVisible:NO animated:YES];
        CGRect finalFrame;
        if (!g_freeResizeEnabled) {
            finalFrame = _windowWrapperView.frame;
            CGFloat availW = MAX(120.0, screenW - leftSafe - rightSafe);
            CGFloat availH = MAX(120.0, screenH - topSafe - bottomSafe);
            CGFloat maxW = MIN(availW * 0.96, availH / aspect);
            CGFloat minW = MIN(maxW * 0.60, MAX(72.0, maxW * 0.28));
            CGFloat minStableW = MIN(maxW * 0.78, MAX(minW + 28.0, maxW * 0.42));
            if (finalFrame.size.width < minStableW) {
                finalFrame.size.width = minStableW;
                finalFrame.size.height = minStableW * aspect;
            } else if (finalFrame.size.width > maxW) {
                finalFrame.size.width = maxW;
                finalFrame.size.height = maxW * aspect;
            }
            finalFrame.origin.x = MAX(leftSafe, MIN(finalFrame.origin.x, screenW - finalFrame.size.width - rightSafe));
            finalFrame.origin.y = MAX(topSafe, MIN(finalFrame.origin.y, screenH - finalFrame.size.height - bottomSafe));
        } else {
            CGRect cur = _windowWrapperView.frame;
            CGFloat minW = 140.0;
            CGFloat minH = 100.0;
            CGFloat maxW = screenW * 0.96;
            CGFloat maxH = screenH * 0.92;
            CGFloat maxAvailW = isLeftCorner ? (CGRectGetMaxX(_panStartFrame) - leftSafe) : (screenW - _panStartFrame.origin.x - rightSafe);
            CGFloat maxAvailH = screenH - _panStartFrame.origin.y - bottomSafe;

            CGFloat inertiaW = cur.size.width + (isLeftCorner ? -velocity.x : velocity.x) * 0.14;
            CGFloat inertiaH = cur.size.height + velocity.y * 0.14;
            CGFloat finalW = MAX(minW, MIN(inertiaW, MIN(maxW, MAX(minW, maxAvailW))));
            CGFloat finalH = MAX(minH, MIN(inertiaH, MIN(maxH, MAX(minH, maxAvailH))));

            CGFloat finalX = isLeftCorner ? (CGRectGetMaxX(_panStartFrame) - finalW) : _panStartFrame.origin.x;
            CGFloat finalY = _panStartFrame.origin.y;
            finalX = MAX(leftSafe, MIN(finalX, screenW - finalW - rightSafe));
            finalY = MAX(topSafe, MIN(finalY, screenH - finalH - bottomSafe));
            finalFrame = CGRectMake(finalX, finalY, finalW, finalH);
        }
        self.expandedFrame = finalFrame;

        [UIView animateWithDuration:0.34
                              delay:0.0
             usingSpringWithDamping:0.88
              initialSpringVelocity:0.0
                            options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction)
                         animations:^{
            self.windowWrapperView.frame = finalFrame;
            self.headerHandleBar.frame = CGRectMake((finalFrame.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0);
            [self _layoutBottomChromeForFrame:finalFrame expanded:YES];
            [self _updateTouchZonesForSize:finalFrame.size expanded:YES];
            [self syncSceneFrame];
        } completion:nil];
        [self wakeCornerArcs];
        return;
    }

    // 处理底部居中横条松手（下拉全屏 / 向上快速甩关闭 / 向上慢拖就近挂起 / 未达阈值回弹）
    if (_panMode == HyperPanModeBottomBar) {
        _panMode = HyperPanModeMove;
        BOOL armedHangUp = _hangUpArmed;
        BOOL snapLeft = _hangUpIsLeft;
        _hangUpArmed = NO;

        if (translation.y >= 48.0 || velocity.y > 500.0) {
            [self _setShellOutlineVisible:NO animated:NO];
            if (!g_fullscreenExpandAnim) {
                _windowWrapperView.transform = CGAffineTransformIdentity;
                _windowWrapperView.alpha = 1.0;
                _bottomHandleBar.transform = CGAffineTransformIdentity;
            }
            [self _expandToFullscreen];
            return;
        }
        // 向上快速甩出 -> 开启“禁用底部横条快速上滑关闭小窗”时改为就近挂起迷你小窗；否则回退 Pre8 正上方带惯性飞出关闭，同时保留震动反馈
        if (velocity.y < -650.0) {
            if (g_disableBottomBarQuickClose) {
                BOOL targetLeft = armedHangUp ? snapLeft : (CGRectGetMidX(self.windowWrapperView.frame) < screenW * 0.5);
                if (!armedHangUp) {
                    [_actionHaptic impactOccurredWithIntensity:0.85];
                }
                [self _snapToHangUpMiniIsLeft:targetLeft keepNearestY:YES];
                return;
            }
            [_actionHaptic impactOccurredWithIntensity:0.95];
            [self _setShellOutlineVisible:NO animated:NO];
            [UIView performWithoutAnimation:^{
                CGRect visualFrame = self.windowWrapperView.frame;
                self.windowWrapperView.transform = CGAffineTransformIdentity;
                self.windowWrapperView.frame = visualFrame;
                self.bottomHandleBar.center = CGPointMake(visualFrame.size.width * 0.5, visualFrame.size.height - 7.0);
                [self.windowWrapperView layoutIfNeeded];
                [self.containerBlurView layoutIfNeeded];
                [self syncSceneFrame];
            }];

            CGPoint startCenter = self.windowWrapperView.center;
            if (g_newSwipeUpCloseAnim) {
                // 新版小窗上滑关闭动画（HyperOS 风格：惯性上移 + 快速缩小至 ~0.46x + 柔和淡出）
                CGFloat flyDist = MAX(130.0, MIN(fabs(velocity.y) * 0.16, 230.0));
                CGPoint endCenter = CGPointMake(startCenter.x + translation.x * 0.12, startCenter.y - flyDist);
                __weak typeof(self) weakSelf = self;
                [UIView animateWithDuration:0.19
                                      delay:0.0
                                    options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState)
                                 animations:^{
                    weakSelf.windowWrapperView.center = endCenter;
                    weakSelf.windowWrapperView.transform = CGAffineTransformMakeScale(0.46, 0.46);
                    weakSelf.windowWrapperView.alpha = 0.0;
                    weakSelf.bottomHandleBar.transform = CGAffineTransformMakeScale(0.35, 1.0);
                    weakSelf.bottomHandleBar.alpha = 0.0;
                    weakSelf.bottomLeftArcView.alpha = 0.0;
                    weakSelf.bottomRightArcView.alpha = 0.0;
                } completion:^(BOOL finished) {
                    (void)finished;
                    [weakSelf switchToState:HyperFloatingStateHidden animated:NO];
                    weakSelf.windowWrapperView.transform = CGAffineTransformIdentity;
                }];
            } else {
                CGFloat flyDist = MAX(320.0, MIN(fabs(velocity.y) * 0.28, 560.0));
                CGPoint endCenter = CGPointMake(startCenter.x, startCenter.y - flyDist);

                __weak typeof(self) weakSelf = self;
                [UIView animateWithDuration:0.26
                                      delay:0.0
                                    options:UIViewAnimationOptionCurveEaseOut
                                 animations:^{
                    weakSelf.windowWrapperView.center = endCenter;
                    weakSelf.windowWrapperView.transform = CGAffineTransformMakeScale(0.58, 0.58);
                    weakSelf.windowWrapperView.alpha = 0.0;
                    weakSelf.bottomHandleBar.transform = CGAffineTransformMakeScale(0.35, 1.0);
                } completion:^(BOOL finished) {
                    (void)finished;
                    [weakSelf switchToState:HyperFloatingStateHidden animated:NO];
                    weakSelf.windowWrapperView.transform = CGAffineTransformIdentity;
                }];
            }
            return;
        }
        // 慢拖挂起 -> 弹性变成迷你小窗并就近贴靠左右边缘（保持就近 Y 高度），白边保留 4 秒
        if (armedHangUp) {
            [self _snapToHangUpMiniIsLeft:snapLeft keepNearestY:YES];
            return;
        }
        // 未达阈值，平滑回弹
        [self _setShellOutlineVisible:NO animated:YES];
        [UIView animateWithDuration:0.38
                              delay:0.0
             usingSpringWithDamping:0.82
              initialSpringVelocity:0.0
                            options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction)
                         animations:^{
            self.windowWrapperView.transform = CGAffineTransformIdentity;
            self.windowWrapperView.alpha = 1.0;
            self.bottomHandleBar.transform = CGAffineTransformIdentity;
            [self _layoutBottomChromeForFrame:self.windowWrapperView.frame expanded:YES];
        } completion:nil];
        [self wakeCornerArcs];
        return;
    }

    CGRect curFrame = _windowWrapperView.frame;
    CGFloat curX = curFrame.origin.x;
    CGFloat curY = curFrame.origin.y;
    CGFloat curW = curFrame.size.width;
    CGFloat curH = curFrame.size.height;

    HyperFloatingState nextState = _currentState;
    CGRect targetFrame = curFrame;

    // 已移除顶部拖动/拖至屏幕上方自动关闭逻辑（关闭仅通过顶部胶囊「关闭」或底部横条快速上甩触发）
    CGFloat projectedX = curX + velocity.x * 0.15;
    CGFloat projectedY = curY + velocity.y * 0.15;

    if (_currentState == HyperFloatingStateExpanded) {
        if (g_flingTopCornerMini) {
            // 用力向上甩时把横向阈值降到极低：轻微偏左/右（|vx| > 30）按方向选边，几乎笔直向上则就近选边
            BOOL strongUpFling = (velocity.y < -600.0 && fabs(translation.y) > 20.0);
            if (strongUpFling) {
                BOOL isLeft = (fabs(velocity.x) > 30.0)
                    ? (velocity.x < 0.0)
                    : (CGRectGetMidX(curFrame) < screenW * 0.5);
                [self _snapToHangUpMiniIsLeft:isLeft keepNearestY:NO];
                return;
            }
            CGFloat speedMag = sqrt(velocity.x * velocity.x + velocity.y * velocity.y);
            BOOL flingToRightTop = (velocity.x > 250.0 && velocity.y < -200.0 &&
                                    speedMag > 350.0 && fabs(translation.x) > 12.0 && fabs(translation.y) > 12.0);
            BOOL flingToLeftTop = (velocity.x < -250.0 && velocity.y < -200.0 &&
                                   speedMag > 350.0 && fabs(translation.x) > 12.0 && fabs(translation.y) > 12.0);
            if (flingToRightTop || flingToLeftTop) {
                [self _snapToHangUpMiniIsLeft:flingToLeftTop keepNearestY:NO];
                return;
            }
        }

        // 大窗变单图标贴边：必须同时满足
        // 1) 窗口已拖到屏幕左/右边缘（< 18pt）；
        // 2) 仍保留足够横向剩余冲力（|velocity.x| > 680）；
        // 3) 明确是横向甩而非向上拖（|vx| > |vy| * 1.4）。
        // 否则平滑平移回屏幕内安全位置，杜绝向上拖时误触贴边
        BOOL isHorizontalFlick = (fabs(velocity.x) > fabs(velocity.y) * 1.4);
        if (g_sideDockingEnabled && curX < 18.0 && velocity.x < -680.0 && isHorizontalFlick) {
            _stateBeforeDock = HyperFloatingStateExpanded;
            CGFloat resolvedY = [[HyperWindowManager sharedManager] resolveDockedYForWindow:(HyperFloatingWindow *)self.view.window proposedCenterY:curY + 26.0];
            CGFloat dockY = MAX(topSafe, MIN(resolvedY - 26.0, screenH - 52.0 - bottomSafe));
            CGRect mini = self.miniFrame;
            mini.origin.y = MAX(topSafe, MIN(dockY, screenH - mini.size.height - bottomSafe));
            self.miniFrame = mini;
            nextState = HyperFloatingStateDockedLeft;
            targetFrame = CGRectMake(-26.0, dockY, 52.0, 52.0);
        } else if (g_sideDockingEnabled && curX > screenW - curW - 18.0 && velocity.x > 680.0 && isHorizontalFlick) {
            _stateBeforeDock = HyperFloatingStateExpanded;
            CGFloat resolvedY = [[HyperWindowManager sharedManager] resolveDockedYForWindow:(HyperFloatingWindow *)self.view.window proposedCenterY:curY + 26.0];
            CGFloat dockY = MAX(topSafe, MIN(resolvedY - 26.0, screenH - 52.0 - bottomSafe));
            CGRect mini = self.miniFrame;
            mini.origin.y = MAX(topSafe, MIN(dockY, screenH - mini.size.height - bottomSafe));
            self.miniFrame = mini;
            nextState = HyperFloatingStateDockedRight;
            targetFrame = CGRectMake(screenW - 26.0, dockY, 52.0, 52.0);
        } else {
            CGFloat clampedX = MAX(leftSafe, MIN(projectedX, screenW - curW - rightSafe));
            CGFloat clampedY = MAX(topSafe, MIN(projectedY, screenH - curH - bottomSafe));
            targetFrame = CGRectMake(clampedX, clampedY, curW, curH);
            self.expandedFrame = targetFrame;
        }
    } else {
        // 迷你小窗向上甩关闭（力度调松至原版 0.5 倍）：触顶（curY <= topSafe + 14pt）
        // 且触顶瞬间仍有足够正上冲力（velocity.y < -1400，|vy| > |vx| * 1.5）即飞出关闭；否则停在顶边
        if (_currentState == HyperFloatingStateMini &&
            curY <= (topSafe + 14.0) &&
            velocity.y < -1400.0 &&
            fabs(velocity.y) > fabs(velocity.x) * 1.5) {
            [_actionHaptic impactOccurredWithIntensity:0.9];
            [self _setShellOutlineVisible:NO animated:NO];
            CGPoint startCenter = self.windowWrapperView.center;
            CGPoint endCenter = CGPointMake(startCenter.x + velocity.x * 0.08,
                                            -curH * 0.55);
            __weak typeof(self) weakSelf = self;
            [UIView animateWithDuration:0.26
                                  delay:0.0
                                options:UIViewAnimationOptionCurveEaseOut
                             animations:^{
                weakSelf.windowWrapperView.center = endCenter;
                weakSelf.windowWrapperView.transform = CGAffineTransformMakeScale(0.35, 0.35);
                weakSelf.windowWrapperView.alpha = 0.0;
            } completion:^(BOOL finished) {
                [weakSelf switchToState:HyperFloatingStateHidden animated:NO];
                weakSelf.windowWrapperView.transform = CGAffineTransformIdentity;
            }];
            return;
        }

        // 迷你小窗贴边成单图标：与普通大窗完全一致——去掉“拖出边缘一部分就缩”，
        // 必须已到边缘（< 18pt）、仍具足够横向甩力（|velocity.x| > 680）且横向为主（|vx| > |vy| * 1.4）才变单图标；
        // 已在贴边态的图标允许平滑左右换边或上下调整
        BOOL isHorizontalFlick = (fabs(velocity.x) > fabs(velocity.y) * 1.4);
        BOOL shouldDockLeft = g_sideDockingEnabled && ((_currentState == HyperFloatingStateMini)
            ? (curX < 18.0 && velocity.x < -680.0 && isHorizontalFlick)
            : (projectedX < 15.0));
        BOOL shouldDockRight = g_sideDockingEnabled && ((_currentState == HyperFloatingStateMini)
            ? (curX > screenW - curW - 18.0 && velocity.x > 680.0 && isHorizontalFlick)
            : (projectedX > screenW - curW - 15.0));

        if (shouldDockLeft) {
            if (_currentState == HyperFloatingStateMini) {
                _stateBeforeDock = HyperFloatingStateMini;
            }
            CGFloat dockSize = (_stateBeforeDock == HyperFloatingStateExpanded) ? 52.0 : 48.0;
            CGFloat rawCenterY = (_currentState == HyperFloatingStateMini)
                ? (projectedY + curH * 0.5)
                : (projectedY + dockSize * 0.5);
            CGFloat resolvedCenterY = [[HyperWindowManager sharedManager] resolveDockedYForWindow:(HyperFloatingWindow *)self.view.window proposedCenterY:rawCenterY];
            CGFloat dockY = MAX(topSafe, MIN(resolvedCenterY - dockSize * 0.5, screenH - dockSize - bottomSafe));
            nextState = HyperFloatingStateDockedLeft;
            targetFrame = CGRectMake(-dockSize * 0.5, dockY, dockSize, dockSize);
        } else if (shouldDockRight) {
            if (_currentState == HyperFloatingStateMini) {
                _stateBeforeDock = HyperFloatingStateMini;
            }
            CGFloat dockSize = (_stateBeforeDock == HyperFloatingStateExpanded) ? 52.0 : 48.0;
            CGFloat rawCenterY = (_currentState == HyperFloatingStateMini)
                ? (projectedY + curH * 0.5)
                : (projectedY + dockSize * 0.5);
            CGFloat resolvedCenterY = [[HyperWindowManager sharedManager] resolveDockedYForWindow:(HyperFloatingWindow *)self.view.window proposedCenterY:rawCenterY];
            CGFloat dockY = MAX(topSafe, MIN(resolvedCenterY - dockSize * 0.5, screenH - dockSize - bottomSafe));
            nextState = HyperFloatingStateDockedRight;
            targetFrame = CGRectMake(screenW - dockSize * 0.5, dockY, dockSize, dockSize);
        } else {
            CGRect mini = self.miniFrame;
            CGFloat clampedX = MAX(leftSafe, MIN(projectedX, screenW - mini.size.width - rightSafe));
            CGFloat clampedY = MAX(topSafe, MIN(projectedY, screenH - mini.size.height - bottomSafe));
            targetFrame = CGRectMake(clampedX, clampedY, mini.size.width, mini.size.height);
            self.miniFrame = targetFrame;
            nextState = HyperFloatingStateMini;
        }
    }

    // 计算初始弹簧速度，使跟手释放动画更自然
    CGFloat dx = targetFrame.origin.x - _windowWrapperView.frame.origin.x;
    CGFloat dy = targetFrame.origin.y - _windowWrapperView.frame.origin.y;
    CGFloat dist = sqrt(dx * dx + dy * dy);
    CGFloat initVel = 0.0;
    if (dist > 0.0) {
        CGFloat speed = sqrt(velocity.x * velocity.x + velocity.y * velocity.y);
        initVel = speed / dist;
    }
    initVel = MAX(0.2, MIN(initVel, 1.5));

    BOOL isEnteringDock = (nextState == HyperFloatingStateDockedLeft || nextState == HyperFloatingStateDockedRight) &&
                          (_currentState != HyperFloatingStateDockedLeft && _currentState != HyperFloatingStateDockedRight);
    if (isEnteringDock && self.appIconView.alpha < 0.05) {
        [UIView performWithoutAnimation:^{
            CGSize curSz = self.containerBlurView.bounds.size;
            CGFloat startIconSize = MIN(targetFrame.size.width, targetFrame.size.height) - 4.0;
            self.appIconView.frame = CGRectMake((curSz.width - startIconSize) * 0.5,
                                                (curSz.height - startIconSize) * 0.5,
                                                startIconSize, startIconSize);
            self.appIconView.layer.cornerRadius = startIconSize * 0.22;
            self.appIconView.alpha = 0.0;
        }];
    }

    _currentState = nextState;
    [self _updateFullscreenKeyboardVisibility];
    [self _updateForegroundAssertionsForExpanded:(nextState == HyperFloatingStateExpanded)];

    [UIView animateWithDuration:0.55
                          delay:0.0
         usingSpringWithDamping:0.95
          initialSpringVelocity:initVel
                        options:(UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        if (self->_isPillVisible) {
            [self _hidePillImmediately];
        }
        self.windowWrapperView.transform = CGAffineTransformIdentity;
        self.windowWrapperView.frame = targetFrame;
        self.headerHandleBar.frame = CGRectMake((targetFrame.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0);
        [self _layoutBottomChromeForFrame:targetFrame expanded:(nextState == HyperFloatingStateExpanded)];

        BOOL isDocked = (nextState == HyperFloatingStateDockedLeft || nextState == HyperFloatingStateDockedRight);
        if (isDocked) {
            [self _setWindowCornerRadius:14.0];
            self.shellOutlineView.alpha = 0.0;
            self.headerHandleBar.alpha = 0.0;
            self.appIconView.alpha = 1.0;
            self.contentView.alpha = 0.0;
            [self _updateTouchZonesForSize:targetFrame.size expanded:NO];

            CGFloat iconSize = MIN(targetFrame.size.width, targetFrame.size.height) - 4.0;
            CGFloat iconX = (targetFrame.size.width - iconSize) * 0.5;
            CGFloat iconY = (targetFrame.size.height - iconSize) * 0.5;
            self.appIconView.frame = CGRectMake(iconX, iconY, iconSize, iconSize);
            self.appIconView.layer.cornerRadius = iconSize * 0.22;

            self.containerBlurView.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
            self.containerBlurView.layer.borderColor = [self adaptiveBorderColor].CGColor;
        } else {
            [self _setWindowCornerRadius:(nextState == HyperFloatingStateMini) ? 20.0 : g_cornerRadius];
            if (nextState != HyperFloatingStateMini) {
                self.shellOutlineView.alpha = 0.0;
            }
            // 仅大窗态显示顶部横条，迷你挂起小窗直接隐藏
            self.headerHandleBar.alpha = (nextState == HyperFloatingStateExpanded) ? 1.0 : 0.0;
            self.appIconView.alpha = 0.0;
            self.contentView.alpha = 1.0;
            self.appIconView.frame = CGRectMake((targetFrame.size.width - 48.0) * 0.5,
                                                (targetFrame.size.height - 48.0) * 0.5,
                                                48.0, 48.0);
            self.appIconView.layer.cornerRadius = 48.0 * 0.22;

            self.containerBlurView.layer.borderWidth = 0.5;
            self.containerBlurView.layer.borderColor = [self adaptiveBorderColor].CGColor;

            [self _updateTouchZonesForSize:targetFrame.size expanded:(nextState == HyperFloatingStateExpanded)];
        }

        [self.view layoutIfNeeded];
        [self.windowWrapperView layoutIfNeeded];
        [self.containerBlurView layoutIfNeeded];
        [self syncSceneFrame];
    } completion:nil];

    BOOL isExp = (nextState == HyperFloatingStateExpanded);
    self.contentView.userInteractionEnabled = isExp;
    self.touchBlockerView.hidden = isExp;
    [self _applyOpaqueHitStyleToBlockerView:self.touchBlockerView];
}

@end
