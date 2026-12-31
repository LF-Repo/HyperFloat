#import "HyperFloatingViewController.h"
#import "HyperFloatingWindow.h"
#import "HyperWindowManager.h"
#import "POCameraGrantState.h"
#import <objc/message.h>
#import <signal.h>

// ============================================================================
// Curved corner touch view (one thick arc path drives both hit testing and the red debug overlay)
// ============================================================================
@interface HFCornerArcTouchView : UIView {
    CGPathRef _strokedHitPath;
    CAShapeLayer *_shapeLayer;
}
- (void)configureForIsLeft:(BOOL)isLeft
              windowSize:(CGSize)windowSize
            cornerRadius:(CGFloat)cornerRadius
          innerThickness:(CGFloat)innerThickness
          outerThickness:(CGFloat)outerThickness
            showDebugRed:(BOOL)showDebugRed;
@end

@implementation HFCornerArcTouchView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = YES;
        self.hidden = YES;
        _shapeLayer = [CAShapeLayer layer];
        // Must start as 0.01 alpha (not default black, clearColor or hidden):
        // avoids a black flash on first expand and keeps the top window hittable when the white arcs are hidden
        _shapeLayer.fillColor = [UIColor colorWithWhite:0.0 alpha:0.01].CGColor;
        _shapeLayer.strokeColor = [UIColor clearColor].CGColor;
        _shapeLayer.lineWidth = 0.0;
        _shapeLayer.hidden = NO;
        [self.layer addSublayer:_shapeLayer];
    }
    return self;
}

- (void)dealloc {
    if (_strokedHitPath) {
        CGPathRelease(_strokedHitPath);
        _strokedHitPath = NULL;
    }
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

    // The view is centred on the corner radius centre and large enough to hold the thick arc and its caps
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
    [CATransaction commit];
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || !_strokedHitPath) return NO;
    return CGPathContainsPoint(_strokedHitPath, NULL, point, false);
}

@end

// ============================================================================
// Full-screen keyboard host (hit testing passes through;
// key touches are routed by BackBoardd through CALayerHost to the keyboard process)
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
    UIImpactFeedbackGenerator *_actionHaptic;
    UIPanGestureRecognizer *_panGesture;
    UITapGestureRecognizer *_tapGesture;
    UILongPressGestureRecognizer *_longPressGesture;
}
@end

@implementation HyperFloatingViewController

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self _cancelCornerArcsTimer];
    [self _cancelShellOutlineTimer];
    [self _invalidateForegroundAssertions];
    [self _invalidateKeyboardExtensionAssertions];
    [self stopObservingLayerManager];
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
        if (!self.containerBlurView.effect) {
            self.containerBlurView.effect = [UIBlurEffect effectWithStyle:(UIBlurEffectStyle)18];
        }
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
    BOOL landscape = vpSize.width > vpSize.height;
    return UIEdgeInsetsMake(HFTopSafe(landscape), 12.0, HFBottomSafe(landscape), 12.0);
}

// Map a rect between viewports by its relative position in the safe area, so rotating back is reversible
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
    CGFloat topSafe = HFTopSafe(isViewportLandscape);
    CGFloat bottomSafe = HFBottomSafe(isViewportLandscape);
    CGRect logical = [self hyperLogicalScreenBounds];
    CGFloat portraitAspect = (logical.size.width > 0.0) ? (logical.size.height / logical.size.width) : 2.16;

    // Update mini and expanded sizes to the new orientation's proportions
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
        expW = isViewportLandscape ? MIN(screenW * 0.52, MAX(420.0, screenH * 0.65)) : (screenW * 0.86);
        expH = MIN(expW / portraitAspect, screenH - topSafe - bottomSafe);
    } else if (isViewportLandscape) {
        expH = MIN(screenH - topSafe - bottomSafe, MAX(320.0, screenH * 0.75));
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

// The window is rotated manually; letting UIKit autorotate it too would turn it twice.
- (BOOL)shouldAutorotate { return NO; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAll; }

- (void)handleOrientationChange {
    if (!self.isViewLoaded) return;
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

    // Mini window: map the position by relative (rx, ry)
    CGRect srcMini = (_currentState == HyperFloatingStateMini) ? self.windowWrapperView.frame : self.miniFrame;
    CGRect mappedMini = viewportChanged
        ? [self _mapRect:srcMini fromViewport:oldSize toViewport:newSize newRectSize:targetMiniSize]
        : CGRectMake(MAX(leftSafe, MIN(srcMini.origin.x, screenW - miniW - rightSafe)),
                     MAX(topSafe, MIN(srcMini.origin.y, screenH - miniH - bottomSafe)),
                     miniW, miniH);
    self.miniFrame = mappedMini;

    // Expanded window: fit the size into the new safe area, then map the position by (rx, ry)
    CGRect srcExp = (_currentState == HyperFloatingStateExpanded) ? self.windowWrapperView.frame : self.expandedFrame;
    CGSize targetExpSize = srcExp.size;
    CGFloat maxExpW = screenW - leftSafe - rightSafe;
    CGFloat maxExpH = screenH - topSafe - bottomSafe;
    if (targetExpSize.width <= 1.0 || targetExpSize.height <= 1.0 ||
        targetExpSize.width > maxExpW || targetExpSize.height > maxExpH) {
        CGFloat expW, expH;
        if (isAppLandscape) {
            expW = isViewportLandscape ? MIN(screenW * 0.52, MAX(420.0, screenH * 0.65)) : (screenW * 0.86);
            expH = MIN(expW / portraitAspect, maxExpH);
        } else if (isViewportLandscape) {
            expH = MIN(maxExpH, MAX(320.0, screenH * 0.75));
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

// iPad only: make the hosted app (and therefore its keyboard) follow the device.
- (void)syncHostedSceneToDeviceOrientation {
    if ([UIDevice currentDevice].userInterfaceIdiom != UIUserInterfaceIdiomPad) return;
    if (_currentState != HyperFloatingStateExpanded && _currentState != HyperFloatingStateMini) return;
    FBScene *scene = self.hostedFBScene;
    UIInterfaceOrientation target = self.hyperInterfaceOrientation;
    if (!scene || (NSInteger)target < 1 || (NSInteger)target > 4) return;
    if ([scene respondsToSelector:@selector(isValid)] && ![scene isValid]) return;
    if ([self hostedSceneInterfaceOrientation] == target) return;
    @try {
        id cs = [scene clientSettings];
        if ([cs respondsToSelector:@selector(supportedInterfaceOrientations)]) {
            UIInterfaceOrientationMask mask = [cs supportedInterfaceOrientations];
            if (mask != 0 && !(mask & (1UL << target))) return;
        }
        [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            if ([settings respondsToSelector:@selector(setInterfaceOrientation:)]) {
                settings.interfaceOrientation = target;
            }
        }];
    } @catch (NSException *e) {
        HFLog(@"syncHostedSceneToDeviceOrientation exception: %@", e);
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.hostedFBScene != scene) return;
        [s handleHostedSceneOrientationChanged:[s hostedSceneInterfaceOrientation]];
    });
}

// Keyboard stays outside the floating window. Its layer is already rotated for the device,
// inside a portrait-sized screen buffer, so the window's own rotation has to be cancelled.
- (void)_layoutFullscreenKeyboard {
    UIView *container = self.fullscreenKeyboardContainer;
    if (!container || container.hidden) return;
    container.frame = self.view.bounds;
    CGSize screen = [self hyperLogicalScreenBounds].size; // short x long
    CGFloat angle = 0.0;
    switch ([self hostedSceneInterfaceOrientation]) {
        case UIInterfaceOrientationLandscapeRight:     angle = -M_PI_2; break;
        case UIInterfaceOrientationLandscapeLeft:      angle = M_PI_2;  break;
        case UIInterfaceOrientationPortraitUpsideDown: angle = M_PI;    break;
        default: break;
    }
    CGPoint middle = CGPointMake(CGRectGetMidX(container.bounds), CGRectGetMidY(container.bounds));
    for (UIView *kbd in container.subviews) {
        kbd.autoresizingMask = UIViewAutoresizingNone;
        kbd.transform = CGAffineTransformIdentity;
        kbd.bounds = CGRectMake(0.0, 0.0, screen.width, screen.height);
        kbd.center = middle;
        kbd.transform = CGAffineTransformMakeRotation(angle);
        for (UIView *inner in kbd.subviews) inner.frame = kbd.bounds;
    }
}

- (void)_clearFullscreenKeyboardViews {
    for (UIView *sub in self.fullscreenKeyboardContainer.subviews) {
        [sub removeFromSuperview];
    }
    self.fullscreenKeyboardContainer.hidden = YES;
}

- (void)_updateFullscreenKeyboardVisibility {
    BOOL shouldShow = (!g_keyboardInWindowEnabled &&
                       _currentState == HyperFloatingStateExpanded &&
                       self.fullscreenKeyboardContainer.subviews.count > 0);
    self.fullscreenKeyboardContainer.hidden = !shouldShow;
    if (shouldShow) {
        self.fullscreenKeyboardContainer.frame = self.view.bounds;
        [self.view bringSubviewToFront:self.fullscreenKeyboardContainer];
        [self _layoutFullscreenKeyboard];
    }
}

// #pragma mark - RunningBoard foreground and focus assertions (restores keyboard haptics in the window)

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

    // 1. Declare visibility so runningboardd / mediaserverd treat the process as visible
    tryOne(@"Visibility", @"Visibility");
    // 2. Give a foreground focus role (UserInteractiveFocal) so CoreHaptics allows haptic feedback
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

- (UIView *)_makeRealTouchZoneView {
    UIView *v = [[UIView alloc] initWithFrame:CGRectZero];
    v.userInteractionEnabled = YES;
    v.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.01];
    v.layer.cornerRadius = 6.0;
    v.hidden = YES;
    return v;
}

- (void)_styleTouchZoneView:(UIView *)v {
    if (g_showTouchZoneOverlay) {
        v.backgroundColor = [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:0.34];
        v.layer.borderWidth = 1.2;
        v.layer.borderColor = [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:0.88].CGColor;
    } else {
        v.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.01];
        v.layer.borderWidth = 0.0;
        v.layer.borderColor = nil;
    }
}

/**
 * Update the 4 touch zone views (they both receive the gestures and show the red overlay)
 */
- (void)_updateTouchZonesForSize:(CGSize)sz expanded:(BOOL)expanded {
    BOOL expandedActive = (expanded && sz.width > 10.0 && sz.height > 10.0);
    // The top zone is active only while the pill is closed; the bottom three always stay on top
    _topTouchOverlay.hidden = (!expandedActive || _isPillVisible);
    _bottomTouchOverlay.hidden = !expandedActive;
    _bottomLeftCornerOverlay.hidden = !expandedActive;
    _bottomRightCornerOverlay.hidden = !expandedActive;
    _leftDragEdge.frame = CGRectZero;
    _rightDragEdge.frame = CGRectZero;

    if (!expandedActive) return;

    [_windowWrapperView bringSubviewToFront:_topTouchOverlay];
    [_windowWrapperView bringSubviewToFront:_bottomTouchOverlay];
    [_windowWrapperView bringSubviewToFront:_bottomLeftCornerOverlay];
    [_windowWrapperView bringSubviewToFront:_bottomRightCornerOverlay];

    CGFloat topInH    = g_topBarInnerHeight;
    CGFloat topOutH   = g_topBarOuterHeight;
    CGFloat cornerIn  = g_cornerInnerSize;
    CGFloat cornerOut = g_cornerOuterSize;
    CGFloat barW      = g_bottomBarWidth;
    CGFloat barInH    = g_bottomBarInnerHeight;
    CGFloat barOutH   = g_bottomBarOuterHeight;

    _topTouchOverlay.frame = CGRectMake((sz.width - 88.0) * 0.5, -topOutH, 88.0, topInH + topOutH);
    _bottomTouchOverlay.frame = CGRectMake((sz.width - barW) * 0.5, sz.height - barInH, barW, barInH + barOutH);
    [self _styleTouchZoneView:_topTouchOverlay];
    [self _styleTouchZoneView:_bottomTouchOverlay];

    // Corners use the same thick arc shape as the visible arcs, for both touch and debug overlay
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
}

- (void)_setWindowCornerRadius:(CGFloat)radius {
    self.containerBlurView.layer.cornerRadius = radius;
    self.shellOutlineView.layer.cornerRadius = radius + 3.5;
}

// #pragma mark - Lifecycle and view setup

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    CGFloat screenW = [UIScreen mainScreen].bounds.size.width;
    CGFloat screenH = [UIScreen mainScreen].bounds.size.height;
    CGSize portrait = [self hyperLogicalScreenBounds].size;
    CGFloat aspect = (portrait.width > 0) ? (portrait.height / portrait.width) : 2.16;

    // Initial mini size: width from settings, height from screen aspect, placed top right
    CGFloat miniW = g_miniWindowWidth;
    CGFloat miniH = MIN(miniW * aspect, screenH - 90.0);
    self.miniFrame = CGRectMake(screenW - miniW - 12.0, 70.0, miniW, miniH);

    // Initial expanded size: 70% of screen width, centred
    CGFloat expW = screenW * 0.70;
    CGFloat expH = expW * aspect;
    self.expandedFrame = CGRectMake((screenW - expW) * 0.5, (screenH - expH) * 0.5, expW, expH);

    // Wrapper view: holds the outline and the blurred body so they always move together
    _windowWrapperView = [[UIView alloc] initWithFrame:self.miniFrame];
    _windowWrapperView.backgroundColor = [UIColor clearColor];
    _windowWrapperView.clipsToBounds = NO;
    [self.view addSubview:_windowWrapperView];

    // Translucent white outline for the docking state (3.5pt larger, resizes with the parent)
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

    // Blurred floating container (UIBlurEffectStyleSystemUltraThinMaterial = 18)
    UIBlurEffect *blur = g_blurBackgroundEnabled ? [UIBlurEffect effectWithStyle:(UIBlurEffectStyle)18] : nil;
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

    // View that hosts the app scene
    _contentView = [[UIView alloc] initWithFrame:_containerBlurView.bounds];
    _contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _contentView.clipsToBounds = YES;
    [_containerBlurView.contentView addSubview:_contentView];

    // Nearly transparent layer that blocks touches in mini / docked states
    UIColor *touchHitColor = [UIColor colorWithWhite:0.0 alpha:0.01];
    _touchBlockerView = [[UIView alloc] initWithFrame:_containerBlurView.bounds];
    _touchBlockerView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _touchBlockerView.backgroundColor = touchHitColor;
    [_containerBlurView.contentView addSubview:_touchBlockerView];

    // The 4 touch zones of the expanded window (curved corners, narrow top and bottom bars)
    _topTouchOverlay = [self _makeRealTouchZoneView];
    _bottomTouchOverlay = [self _makeRealTouchZoneView];
    _bottomLeftCornerOverlay = [[HFCornerArcTouchView alloc] initWithFrame:CGRectZero];
    _bottomRightCornerOverlay = [[HFCornerArcTouchView alloc] initWithFrame:CGRectZero];
    [_windowWrapperView addSubview:_topTouchOverlay];
    [_windowWrapperView addSubview:_bottomTouchOverlay];
    [_windowWrapperView addSubview:_bottomLeftCornerOverlay];
    [_windowWrapperView addSubview:_bottomRightCornerOverlay];

    // Top centre handle (neutral grey, readable on light and dark)
    _headerHandleBar = [[UIView alloc] initWithFrame:CGRectMake((self.expandedFrame.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0)];
    _headerHandleBar.layer.cornerRadius = 2.5;
    [_containerBlurView.contentView addSubview:_headerHandleBar];

    // Bottom centre handle (pull down for full screen, slow drag to dock, fast flick to close)
    _bottomHandleBar = [[UIView alloc] initWithFrame:CGRectMake((self.expandedFrame.size.width - 56.0) * 0.5, self.expandedFrame.size.height - 9.0, 56.0, 4.5)];
    _bottomHandleBar.layer.cornerRadius = 2.25;
    _bottomHandleBar.alpha = 0.0;
    _bottomHandleBar.transform = CGAffineTransformMakeScale(0.35, 1.0);
    [_containerBlurView.contentView addSubview:_bottomHandleBar];

    // Bottom corner resize arcs (expanded only)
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
    // Bottom left arc (centre at (36, 8), radius 31, from 105 to 165 degrees)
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
    // Bottom right arc (centre at (8, 8), radius 31, from 15 to 75 degrees)
    UIBezierPath *rightArcPath = [UIBezierPath bezierPathWithArcCenter:CGPointMake(8.0, 8.0)
                                                                radius:31.0
                                                            startAngle:(15.0 * M_PI / 180.0)
                                                              endAngle:(75.0 * M_PI / 180.0)
                                                             clockwise:YES];
    _bottomRightArcLayer.path = rightArcPath.CGPath;
    [_bottomRightArcView.layer addSublayer:_bottomRightArcLayer];
    [self.view addSubview:_bottomRightArcView];

    // Full-screen keyboard host (used when "keyboard inside window" is off, which is the default)
    _fullscreenKeyboardContainer = [[HFFullscreenKeyboardContainerView alloc] initWithFrame:self.view.bounds];
    _fullscreenKeyboardContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _fullscreenKeyboardContainer.backgroundColor = [UIColor clearColor];
    _fullscreenKeyboardContainer.clipsToBounds = NO;
    _fullscreenKeyboardContainer.hidden = YES;
    [self.view addSubview:_fullscreenKeyboardContainer];

    _actionHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];

    // App icon view (launch cover and docked icon)
    _appIconView = [[UIImageView alloc] initWithFrame:CGRectMake(0.0, 0.0, 48.0, 48.0)];
    _appIconView.contentMode = UIViewContentModeScaleAspectFit;
    _appIconView.clipsToBounds = YES;
    _appIconView.alpha = 0.0;
    [_containerBlurView.contentView addSubview:_appIconView];

    // Long press scale feedback
    _longPressGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
    _longPressGesture.minimumPressDuration = 0.15;
    _longPressGesture.delegate = self;
    [self.view addGestureRecognizer:_longPressGesture];

    // Tap (mini / docked: enlarge; expanded: show or hide the pill at the top)
    _tapGesture = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    _tapGesture.delegate = self;
    _tapGesture.cancelsTouchesInView = YES;
    [self.view addGestureRecognizer:_tapGesture];

    // Pan (move, shrink, dock to the side, flick up to close)
    _panGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    _panGesture.delegate = self;
    _panGesture.cancelsTouchesInView = YES;
    [self.view addGestureRecognizer:_panGesture];

    // 16pt drag zones on both sides of the expanded window
    _leftDragEdge = [[UIView alloc] init];
    _leftDragEdge.backgroundColor = touchHitColor;
    [_containerBlurView.contentView addSubview:_leftDragEdge];

    _rightDragEdge = [[UIView alloc] init];
    _rightDragEdge.backgroundColor = touchHitColor;
    [_containerBlurView.contentView addSubview:_rightDragEdge];

    // Overlay that closes the pill on any tap inside the window without touching the app
    _pillDismissOverlay = [[UIView alloc] initWithFrame:_containerBlurView.bounds];
    _pillDismissOverlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _pillDismissOverlay.backgroundColor = touchHitColor;
    _pillDismissOverlay.hidden = YES;
    [_containerBlurView.contentView addSubview:_pillDismissOverlay];

    // Top pill action bar (blur, thin border and shadow so it reads on any background)
    _pillContainer = [[UIView alloc] initWithFrame:CGRectZero];
    _pillContainer.layer.cornerRadius = 18.0;
    _pillContainer.layer.masksToBounds = NO;
    _pillContainer.layer.shadowColor = [UIColor blackColor].CGColor;
    _pillContainer.layer.shadowOpacity = 0.22f;
    _pillContainer.layer.shadowRadius = 10.0;
    _pillContainer.layer.shadowOffset = CGSizeMake(0.0, 4.0);
    _pillDismissOverlay.hidden = YES;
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

    _pillDockBtn       = [self _makePillButtonWithSymbol:@"arrow.left.and.right" action:@selector(_pillDockTapped:)      label:@"Dock"];
    _pillMiniBtn       = [self _makePillButtonWithSymbol:@"arrow.down"           action:@selector(_pillMiniTapped:)      label:@"Mini"];
    _pillDismissBtn    = [self _makePillButtonWithSymbol:@"chevron.up"           action:@selector(_pillDismissTapped:)   label:@"Hide"];
    _pillCloseOnlyBtn  = [self _makePillButtonWithSymbol:@"xmark"                action:@selector(_pillCloseOnlyTapped:) label:@"Close"];
    _pillFullscreenBtn = [self _makePillButtonWithSymbol:@"arrow.up.left.and.arrow.down.right" action:@selector(_pillCloseTapped:) label:@"Full screen"];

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

// #pragma mark - Gesture delegate (limit expanded-window zones so app taps are not intercepted)

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    CGPoint ptInSelf = [touch locationInView:self.view];

    // In mini / docked states the whole container takes tap, long press and drag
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
        // When expanded, only the top zone opens the pill
        return (v == _topTouchOverlay);
    }

    if (gestureRecognizer == _panGesture) {
        // The bottom controls win over the pill: touching them closes it and starts the drag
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
        if (v == _topTouchOverlay) {
            _pendingPanMode = HyperPanModeMove;
            return YES;
        }
        _pendingPanMode = HyperPanModeNone;
        return NO;
    }

    if (gestureRecognizer == _longPressGesture) {
        if (_isPillVisible) return NO;
        return (v == _topTouchOverlay);
    }

    return NO;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

// #pragma mark - Light / dark border colour

- (UIColor *)adaptiveBorderColor {
    BOOL isDark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    return [UIColor colorWithWhite:(isDark ? 0.0 : 1.0) alpha:0.45];
}

// #pragma mark - LayerManager KVO (rebuild layer hosts when the keyboard or layers change)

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
        // Coalesce bursts of notifications into one refresh
        if (self.layerRefreshPending) return;
        self.layerRefreshPending = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf _refreshHostViewForLayerChange];
        });
    }
}

// Re-fetch the layer hosts only when the layers really changed (keyboard shown or hidden, external layers)
- (void)_refreshHostViewForLayerChange {
    self.layerRefreshPending = NO;
    if (!self.hostedFBScene || !self.hostedView || self.isPresenterFallback) return;

    NSString *signature = [self _signatureForLayers:[self _layersForScene:self.hostedFBScene]];
    if ([signature isEqualToString:self.hostedLayerSignature]) return;

    NSArray<UIView *> *kbdViews = nil;
    BOOL hasKbd = NO;
    UIView *newHostView = [self fetchHostViewFromScene:self.hostedFBScene keyboardHostViews:&kbdViews hasKeyboardLayer:&hasKbd];
    if (newHostView && newHostView.subviews.count > 0) {
        [self injectHostView:newHostView keyboardHostViews:kbdViews hasKeyboardLayer:hasKbd isPresenter:NO];
    }
}

// #pragma mark - Activate the natural FBScene and extract layers (core of hosting and keyboard)

- (void)ensureSceneActive:(FBScene *)scene {
    if (!scene) return;
    @try {
        if ([scene respondsToSelector:@selector(updateSettingsWithBlock:)]) {
            [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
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

// Reads the current layer list of a scene
- (NSArray *)_layersForScene:(FBScene *)scene {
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

    return layers;
}

// Describes what the layers show, ignoring object addresses (FrontBoard recreates the objects)
- (NSString *)_signatureForLayers:(NSArray *)layers {
    NSMutableString *signature = [NSMutableString string];
    for (id layer in layers) {
        NSString *desc = [layer description] ?: @"";
        desc = [desc stringByReplacingOccurrencesOfString:@"FBSceneLayer: 0x[0-9a-fA-F]+"
                                               withString:@"FBSceneLayer"
                                                  options:NSRegularExpressionSearch
                                                    range:NSMakeRange(0, desc.length)];
        double level = 0.0;
        id external = nil;
        @try {
            level = [[layer valueForKey:@"level"] doubleValue];
            external = [layer valueForKey:@"externalSceneID"];
        } @catch (__unused NSException *e) {}
        [signature appendFormat:@"%@|%.0f|%@\n", desc, level, external];
    }
    return signature;
}

/**
 * Extract all render layers from the natural FBScene and build the hosting views:
 * - Keyboard layers (isKeyboardLayer / isKeyboardProxyLayer / Keyboard externalSceneID):
 *   - with "keyboard inside window" on, they go in the window container and scale with it;
 *   - off (default), they are returned in outKeyboardViews and shown full screen;
 * - External scene layers (externalSceneID != nil): _UIExternalSceneLayerHostView;
 * - Normal context layers: _UIContextLayerHostView.
 */
- (UIView *)fetchHostViewFromScene:(FBScene *)scene keyboardHostViews:(NSArray<UIView *> **)outKeyboardViews hasKeyboardLayer:(BOOL *)outHasKeyboardLayer {
    if (outKeyboardViews) {
        *outKeyboardViews = nil;
    }
    if (outHasKeyboardLayer) {
        *outHasKeyboardLayer = NO;
    }
    if (!scene) return nil;

    NSArray *layers = [self _layersForScene:scene];

    if (!layers || layers.count == 0) {
        return nil;
    }

    UIView *container = [[UIView alloc] initWithFrame:self.contentView.bounds];
    container.backgroundColor = [UIColor clearColor];
    container.clipsToBounds = YES;
    // No autoresizingMask: syncSceneFrame drives hostedView via bounds / center / transform,
    // and flexible resizing would corrupt the geometry once a transform is applied
    container.autoresizingMask = UIViewAutoresizingNone;

    NSMutableArray<UIView *> *kbdViews = [NSMutableArray array];
    BOOL foundAnyKeyboardLayer = NO;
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
            // iPadOS 15 does not always flag the keyboard, so also check the other signs:
            // separate (external) scene, keyboard class/description, or a keyboard-high window level.
            double level = 0.0;
            @try { level = [[layer valueForKey:@"level"] doubleValue]; } @catch (__unused NSException *e) {}
            NSString *info = [NSString stringWithFormat:@"%@ %@", NSStringFromClass([layer class]), [layer description]];
            BOOL looksLikeKbd = ([info rangeOfString:@"keyboard" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                                 [info rangeOfString:@"inputwindow" options:NSCaseInsensitiveSearch].location != NSNotFound);
            BOOL isAnyKeyboardLayer = (isKbd || isKbdProxy || isKbdExternal || externalSceneID != nil ||
                                       looksLikeKbd || level >= 10000.0);
            HFLog(@"layer level=%.0f keyboard=%d external=%@ %@", level, isAnyKeyboardLayer, externalSceneID, info);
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
                if (isAnyKeyboardLayer && !g_keyboardInWindowEnabled) {
                    layerHost.frame = screenBounds;
                    layerHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                    layerHost.clipsToBounds = NO;
                    [kbdViews addObject:layerHost];
                } else {
                    layerHost.frame = container.bounds;
                    layerHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                    layerHost.clipsToBounds = YES;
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

    if (container.subviews.count == 0) return nil;
    self.hostedLayerSignature = [self _signatureForLayers:layers];
    return container;
}

- (void)retryFetchHostView:(FBScene *)scene maxAttempts:(NSInteger)maxAttempts delay:(NSTimeInterval)delay {
    if (!scene || self.retryCount >= maxAttempts) {
        if (self.isCustomScene) {
            // Custom scene produced no layers after retries: destroy it and fall back to the natural scene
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

    // While using a custom scene, switch to the natural scene as soon as it is ready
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

    if (!isPresenter && !g_keyboardInWindowEnabled && keyboardViews.count > 0) {
        self.fullscreenKeyboardContainer.frame = self.view.bounds;
        for (UIView *kbdView in keyboardViews) {
            kbdView.frame = self.fullscreenKeyboardContainer.bounds;
            kbdView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [self.fullscreenKeyboardContainer addSubview:kbdView];
        }
    }

    self.hostedView = hostView;
    self.isPresenterFallback = isPresenter;
    self.hasActiveKeyboardLayer = (!isPresenter && hasKeyboardLayer);
    [self syncSceneFrame];
    [self _updateFullscreenKeyboardVisibility];
    [self _updateKeyboardExtensionAssertionsForActive:self.hasActiveKeyboardLayer allowRetry:YES];

    // Never fade the icon or show content while docked (stops layer refreshes replacing the docked icon)
    BOOL isDocked = (_currentState == HyperFloatingStateDockedLeft || _currentState == HyperFloatingStateDockedRight);
    if (isDocked) {
        self.appIconView.alpha = 1.0;
        self.contentView.alpha = 0.0;
        [_containerBlurView.contentView bringSubviewToFront:_appIconView];
    } else if (self.appIconView.alpha > 0.01) {
        // Fade out the launch icon only when not docked
        [UIView animateWithDuration:0.18 delay:0.0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            self.appIconView.alpha = 0.0;
            self.contentView.alpha = 1.0;
        } completion:nil];
    }

    // When not using the presenter fallback, observe the LayerManager again for keyboard layers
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

// #pragma mark - Presenter fallback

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

// #pragma mark - Find the natural scene or create a custom one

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

            // Prefer the main scene with the "bundleID-" prefix, weighted by valid / active / foreground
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

    // Fallback: get the main scene from SBApplication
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

- (void)setupHostedScene:(FBScene *)scene isCustom:(BOOL)isCustom maxAttempts:(NSInteger)maxAttempts {
    if (!scene) return;
    self.sceneID = scene.identifier;
    self.hostedFBScene = scene;
    self.isCustomScene = isCustom;
    HFLog(@"setupHostedScene: %@ (isCustom=%d, maxAttempts=%ld)", self.sceneID, isCustom, (long)maxAttempts);

    [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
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

    // Start fetching layer hosts after 0.1s
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.hostedFBScene != scene) return;
        [self retryFetchHostView:scene maxAttempts:maxAttempts delay:0.15];
    });
    // A window opened while the iPad is already in landscape should start in landscape too.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.hostedFBScene == scene) [self syncHostedSceneToDeviceOrientation];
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

// #pragma mark - Hosting entry point and cleanup

- (void)hostApplication:(id)app {
    // Closing paths call this twice; skip when everything is already released
    if (!app && !self.hostedBundleID && !self.hostedFBScene && !self.hostedView && !self.scenePresenter && self.hostedPid <= 0) return;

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

    if (self.hostedFBScene) {
        if (self.isCustomScene) {
            Class smCls = NSClassFromString(@"FBSceneManager");
            id sm = smCls ? [smCls sharedInstance] : nil;
            if (sm && self.sceneID && [sm respondsToSelector:@selector(destroyScene:withTransitionContext:)]) {
                [sm destroyScene:self.sceneID withTransitionContext:nil];
            }
        }
        self.hostedFBScene = nil;
    }

    // Release this window's RunningBoard assertions and global registrations
    if (self.hostedBundleID.length > 0) {
        NSString *oldBid = self.hostedBundleID;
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

    // Load the app icon in the background so cold starts do not block animation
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

    // Get the target process PID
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

    // Wake the app and keep it from being suspended (RunningBoard assertion + SIGCONT)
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
        kill(pid, SIGCONT);
    }

    // Prefer the natural FBScene (this is what makes most apps display)
    FBScene *existing = [self findExistingSceneForBundleID:bundleID application:app];
    if (existing) {
        [self setupHostedScene:existing isCustom:NO maxAttempts:10];
        return;
    }

    // Cold start: ask for the main scene and poll for it, instead of creating a custom scene too early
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
        return;
    }

    // Poll up to 3 seconds for the process and scene, showing the icon meanwhile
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
        // Record the newly launched PID and add the keep-alive assertion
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
        // Nudge main scene activation periodically (most effective in the first second)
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

// #pragma mark - Scale the hosted content

- (void)syncSceneFrame {
    if (!self.hostedFBScene) return;

    // UIVisualEffectView resizes its children late; force it so we never scale to a stale size.
    [self.containerBlurView layoutIfNeeded];
    self.contentView.frame = self.containerBlurView.bounds;

    CGSize contentSize = self.contentView.bounds.size;
    if (contentSize.width <= 0.0 || contentSize.height <= 0.0) return;

    if (!self.hostedView || self.hostedView.superview != self.contentView) return;

    // The layer host already renders upright for the app's own orientation,
    // so no extra rotation is applied: set bounds to the app size and scale uniformly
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
    for (UIView *sub in self.hostedView.subviews) {
        if (!CGRectEqualToRect(sub.frame, bufferBounds)) {
            sub.frame = bufferBounds;
        }
    }
    CGPoint centerPt = CGPointMake(contentSize.width * 0.5, contentSize.height * 0.5);
    if (!CGPointEqualToPoint(self.hostedView.center, centerPt)) {
        self.hostedView.center = centerPt;
    }

    // Uniform "fit": the whole app is always visible, never cropped or distorted.
    CGFloat scale = MIN(contentSize.width / visW, contentSize.height / visH);
    if (!isfinite(scale) || scale <= 0.0) return;
    CGAffineTransform targetTransform = CGAffineTransformMakeScale(scale, scale);
    if (!CGAffineTransformEqualToTransform(self.hostedView.transform, targetTransform)) {
        self.hostedView.transform = targetTransform;
    }

    if (self.isPresenterFallback) {
        [self.hostedView setNeedsDisplay];
        [self.hostedView.layer setNeedsDisplay];
    }

    [self _layoutFullscreenKeyboard];
}

- (void)_performActionsForUIScene:(id)uiScene withUpdatedFBSScene:(id)fbsScene settingsDiff:(id)diff fromSettings:(id)oldSettings transitionContext:(id)ctx lifecycleActionType:(unsigned int)type {
    if (self.hostedFBScene && diff) {
        [self syncSceneFrame];
    }
}

// #pragma mark - State transitions

- (void)switchToState:(HyperFloatingState)state animated:(BOOL)animated {
    _currentState = state;
    if (state != HyperFloatingStateHidden) {
        CGRect curVp = [self hyperPhysicalScreenBounds];
        if (curVp.size.width > 1.0 && curVp.size.height > 1.0) {
            _lastViewportSize = curVp.size;
        }
    }

    // Keep masks, icon, handles and pill above the hosted content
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
            // Show the app icon as a cover until real content is injected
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
            // The expanded window also shows the icon cover until content is ready
            showIconMask = (self.hostedView == nil);
            break;
    }

    [self _hidePillImmediately];

    // Before docking, centre the icon without animation so it does not slide in from (0,0)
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
        [self _setWindowCornerRadius:targetRadius];

        self.headerHandleBar.frame = CGRectMake((targetFrame.size.width - 40.0) * 0.5, 10.0, 40.0, 5.0);
        [self _layoutBottomChromeForFrame:targetFrame expanded:(state == HyperFloatingStateExpanded)];
        [UIView performWithoutAnimation:^{
            [self _updateTouchZonesForSize:targetFrame.size expanded:(state == HyperFloatingStateExpanded)];
        }];
        if (state != HyperFloatingStateMini) {
            self.shellOutlineView.alpha = 0.0;
        }

        // The top handle only shows in the expanded state
        self.headerHandleBar.alpha = (state == HyperFloatingStateExpanded) ? 1.0 : 0.0;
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
            // When enlarging from a docked icon, fade the icon out at the centre
            self.appIconView.frame = CGRectMake((targetFrame.size.width - 48.0) * 0.5,
                                                (targetFrame.size.height - 48.0) * 0.5,
                                                48.0, 48.0);
            self.appIconView.layer.cornerRadius = 48.0 * 0.22;
            self.appIconView.alpha = 0.0;

            self.containerBlurView.layer.borderWidth = 0.5;
            self.containerBlurView.layer.borderColor = [self adaptiveBorderColor].CGColor;
        }

        [self.view layoutIfNeeded];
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
        [self wakeCornerArcs];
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

// #pragma mark - Long press scale feedback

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

// #pragma mark - Top pill menu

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
        // Hide only if still collapsed (fixes an invisible pill after fast toggling)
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

    // Corner arcs sit 5pt outside the rounded corners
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

    // Arcs fade after about 4 seconds without touches and return on the next touch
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

// #pragma mark - Translucent docking outline (attached to the wrapper, so it never drifts)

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
    // Keep it 4 seconds after docking mode, then fade
    [self performSelector:@selector(_autoHideShellOutline) withObject:nil afterDelay:4.0];
}

- (void)showShellOutlineForAutoHide {
    self.shellOutlineView.alpha = 1.0;
    [self _scheduleShellOutlineAutoHide];
}

/**
 * Exit animation when the same app is opened full screen:
 * detach hosting immediately (no live snapshot, which would slow the launch),
 * and shrink and fade the cached app icon instead.
 */
- (void)dismissWithShrinkAnimation {
    if (_currentState == HyperFloatingStateHidden) return;

    [self _cancelCornerArcsTimer];
    [self _cancelShellOutlineTimer];
    [self _hidePillImmediately];
    [self _updateTouchZonesForSize:self.windowWrapperView.bounds.size expanded:NO];

    // Detach the FBScene and assertions first so the full screen app takes over at once
    [self hostApplication:nil];

    // Show the cached app icon during the animation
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

// #pragma mark - Hide on lock screen, restore after unlock

- (void)hideForLockScreen {
    if (_currentState == HyperFloatingStateHidden) return;
    self.hiddenForLockScreen = YES;
    [self _invalidateForegroundAssertions];
    [self _invalidateKeyboardExtensionAssertions];
    [self _hidePillImmediately];
    self.view.window.hidden = YES;
}

- (void)_refreshHostedSceneAfterUnlock {
    if (_currentState == HyperFloatingStateHidden || self.hiddenForLockScreen) return;
    NSString *bundleID = self.hostedBundleID;
    if (bundleID.length == 0) return;

    // 1. Re-acquire the keep-alive assertion and SIGCONT the process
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

    // 2. Check the FBScene is still valid, otherwise find the natural scene again
    FBScene *scene = self.hostedFBScene;
    if (!scene || ([scene respondsToSelector:@selector(isValid)] && ![scene isValid])) {
        scene = [self findExistingSceneForBundleID:bundleID application:nil];
        if (scene) {
            self.hostedFBScene = scene;
            self.sceneID = scene.identifier;
        }
    }
    if (!scene) return;

    // 3. Bring the FBScene back to the foreground and re-fetch its layer host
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

    // Wake the scene first, stay hidden for 0.25s, then fade and scale in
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

    // Refresh once more after about 0.45s to make sure rendering has resumed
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
    CGFloat topSafe = HFTopSafe(isViewportLandscape);
    CGFloat bottomSafe = HFBottomSafe(isViewportLandscape);

    // Fold the visual transform into the real frame to avoid a jump in the spring animation
    CGRect currentVisualFrame = self.windowWrapperView.frame;
    self.windowWrapperView.transform = CGAffineTransformIdentity;
    self.windowWrapperView.frame = currentVisualFrame;
    self.windowWrapperView.alpha = 1.0;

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
        // Docked mini window hides the top handle
        self.headerHandleBar.alpha = 0.0;
        self.bottomHandleBar.transform = CGAffineTransformMakeScale(0.35, 1.0);
        [self _layoutBottomChromeForFrame:mini expanded:NO];
        [self _updateTouchZonesForSize:mini.size expanded:NO];
        [self.view layoutIfNeeded];
        [self syncSceneFrame];
    } completion:nil];

    [self _scheduleShellOutlineAutoHide];
}

- (void)_updateAdaptiveChromeAppearance {
    BOOL isDark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);

    // 1. Top pill: blur, contrasting border and icons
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

    // 2. Top and bottom handles: neutral grey
    UIColor *handleFill = [UIColor colorWithWhite:0.52 alpha:0.80];
    _headerHandleBar.backgroundColor = handleFill;
    _headerHandleBar.layer.borderWidth = 0.0;
    _bottomHandleBar.backgroundColor = handleFill;
    _bottomHandleBar.layer.borderWidth = 0.0;

    // 3. Corner arcs: bright white with a soft shadow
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

// #pragma mark - Compute the restore frame from a docked icon (no cached position)

/**
 * Derive the restored frame from the docked icon's position and side:
 * - mini window (centre aligned): y = dockMidY - miniH / 2, against the same side;
 * - expanded window (top aligned): y = dockY, against the same side;
 * so an icon that was moved restores at the matching relative position.
 */
- (CGRect)_computeRestoreFrameForDockRect:(CGRect)dockRect isLeft:(BOOL)isLeft targetState:(HyperFloatingState)targetState {
    CGRect vp = [self hyperPhysicalScreenBounds];
    CGFloat screenW = vp.size.width;
    CGFloat screenH = vp.size.height;
    BOOL isViewportLandscape = (screenW > screenH);
    CGFloat topSafe = HFTopSafe(isViewportLandscape);
    CGFloat bottomSafe = HFBottomSafe(isViewportLandscape);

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
 * Map the mini window's relative position (rx, ry) in the safe area
 * onto the expanded window's safe area (no cached coordinates).
 */
- (CGRect)_computeExpandedFrameFromMiniRect:(CGRect)miniRect {
    CGRect vp = [self hyperPhysicalScreenBounds];
    CGFloat screenW = vp.size.width;
    CGFloat screenH = vp.size.height;
    BOOL isViewportLandscape = (screenW > screenH);
    CGFloat topSafe = HFTopSafe(isViewportLandscape);
    CGFloat bottomSafe = HFBottomSafe(isViewportLandscape);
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

// #pragma mark - Pill button actions

- (void)_pillDockTapped:(id)sender {
    [self _hidePillImmediately];
    if (!g_sideDockingEnabled) return;
    CGRect vp = [self hyperPhysicalScreenBounds];
    CGFloat screenW = vp.size.width;
    CGFloat screenH = vp.size.height;
    BOOL isViewportLandscape = (screenW > screenH);
    CGFloat topSafe = HFTopSafe(isViewportLandscape);
    CGFloat bottomSafe = HFBottomSafe(isViewportLandscape);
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

- (void)_expandToFullscreen {
    [self _hidePillImmediately];
    NSString *bundleID = [self.hostedBundleID copy];
    HFLog(@"_expandToFullscreen: returning to fullscreen for %@", bundleID);

    // Detach hosting and global state first to avoid a black screen or replayed animation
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
}

- (void)_pillCloseTapped:(id)sender {
    [self _expandToFullscreen];
}

// #pragma mark - Tap and drag

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if (_currentState == HyperFloatingStateDockedLeft || _currentState == HyperFloatingStateDockedRight) {
        // Restore the previous form (expanded or mini), positioned from the icon's current location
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
        // If the mini window came from the bottom swipe, use the standard ratio on first expand
        if (self.useFixedExpandScaleFromBottomGesture) {
            self.useFixedExpandScaleFromBottomGesture = NO;
            CGRect vp = [self hyperPhysicalScreenBounds];
            CGFloat screenW = vp.size.width;
            CGFloat screenH = vp.size.height;
            BOOL isViewportLandscape = (screenW > screenH);
            CGFloat topSafe = HFTopSafe(isViewportLandscape);
            CGFloat bottomSafe = HFBottomSafe(isViewportLandscape);
            CGRect logical = [self hyperLogicalScreenBounds];
            CGFloat portraitAspect = (logical.size.width > 0.0) ? (logical.size.height / logical.size.width) : 2.16;

            CGFloat fixedW, fixedH;
            if ([self isHostedSceneLandscape]) {
                fixedW = isViewportLandscape ? MIN(screenW * 0.52, MAX(420.0, screenH * 0.65)) : (screenW * 0.86);
                fixedH = MIN(fixedW / portraitAspect, screenH - topSafe - bottomSafe);
            } else if (isViewportLandscape) {
                fixedH = MIN(screenH - topSafe - bottomSafe, MAX(320.0, screenH * 0.75));
                fixedW = fixedH / portraitAspect;
            } else {
                fixedW = screenW * 0.70;
                fixedH = MIN(fixedW * portraitAspect, screenH - topSafe - bottomSafe);
            }
            CGRect exp = self.expandedFrame;
            exp.size = CGSizeMake(fixedW, fixedH);
            self.expandedFrame = exp;
        }
        // Expand according to the mini window's current relative position
        self.expandedFrame = [self _computeExpandedFrameFromMiniRect:self.windowWrapperView.frame];
        [self switchToState:HyperFloatingStateExpanded animated:YES];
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

        if (pt.y >= -g_topBarOuterHeight && pt.y <= g_topBarInnerHeight) {
            [self _showPill];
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
                // Locked aspect ratio resize, limited to the current safe area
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

            // Free resize: width and height independent (min 140x100, max 96% x 92%, rubber band beyond)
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

            // Both sizes below the minimum arms docking; pulling back cancels (avoids accidents when flattening)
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
            // Bottom centre bar:
            // - pull down: slight enlarge to preview full screen, haptic past the threshold
            // - slow drag up: shrink to about 0.88x; past 55pt at low speed arms docking, release to dock nearby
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
                CGFloat progress = MIN(upDist / 120.0, 1.0);
                // Slow drag: shrink smoothly and shift sideways by progress, without jumping when crossing y=0
                CGFloat scale = 1.0 - progress * 0.12;
                CGFloat shiftX = translation.x * 0.30 * progress;
                CGFloat shiftY = -MIN(upDist * 0.45, 72.0);

                _windowWrapperView.transform = CGAffineTransformConcat(
                    CGAffineTransformMakeScale(scale, scale),
                    CGAffineTransformMakeTranslation(shiftX, shiftY)
                );
                _windowWrapperView.alpha = 1.0;
                _bottomHandleBar.transform = CGAffineTransformMakeScale(MAX(0.80, 1.18 - progress * 0.30), 1.1);

                // Past 55pt with low vertical speed (< 320): arm docking before release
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
            // Resist dragging the expanded window past the side edges
            CGFloat minX = leftSafe;
            CGFloat maxX = screenW - f.size.width - rightSafe;
            if (rawX < minX) {
                rawX = minX + (rawX - minX) * 0.45;
            } else if (rawX > maxX) {
                rawX = maxX + (rawX - maxX) * 0.45;
            }
        } else if (_currentState == HyperFloatingStateMini) {
            // Same 0.45 resistance on the mini window's sides, and 0.32 at the top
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

    // Release after corner resize (inertia and spring back; dock if armed)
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

    // Release of the bottom bar (full screen / flick to close / dock / spring back)
    if (_panMode == HyperPanModeBottomBar) {
        _panMode = HyperPanModeMove;
        BOOL armedHangUp = _hangUpArmed;
        BOOL snapLeft = _hangUpIsLeft;
        _hangUpArmed = NO;

        if (translation.y >= 48.0 || velocity.y > 500.0) {
            [self _setShellOutlineVisible:NO animated:NO];
            _windowWrapperView.transform = CGAffineTransformIdentity;
            _windowWrapperView.alpha = 1.0;
            _bottomHandleBar.transform = CGAffineTransformIdentity;
            [self _expandToFullscreen];
            return;
        }
        // Fast flick up: fly out and close, with haptic
        if (velocity.y < -650.0) {
            [_actionHaptic impactOccurredWithIntensity:0.95];
            [self _setShellOutlineVisible:NO animated:NO];
            CGRect visualFrame = self.windowWrapperView.frame;
            self.windowWrapperView.transform = CGAffineTransformIdentity;
            self.windowWrapperView.frame = visualFrame;

            CGPoint startCenter = self.windowWrapperView.center;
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
                [weakSelf switchToState:HyperFloatingStateHidden animated:NO];
                weakSelf.windowWrapperView.transform = CGAffineTransformIdentity;
            }];
            return;
        }
        // Slow drag armed: turn into a mini window against the nearest edge
        if (armedHangUp) {
            [self _snapToHangUpMiniIsLeft:snapLeft keepNearestY:YES];
            return;
        }
        // Below threshold: spring back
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

    // Drag-to-top closing was removed (close with the pill or a fast flick of the bottom bar)
    CGFloat projectedX = curX + velocity.x * 0.15;
    CGFloat projectedY = curY + velocity.y * 0.15;

    if (_currentState == HyperFloatingStateExpanded) {
        // Docking the expanded window requires all of:
        // 1) the window is at a side edge (< 18pt);
        // 2) enough horizontal speed remains (|velocity.x| > 680);
        // 3) the flick is clearly horizontal (|vx| > |vy| * 1.4).
        // Otherwise slide back into the safe area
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
        // Flick the mini window up to close: it must be at the top (curY <= topSafe + 14pt)
        // with enough upward speed (velocity.y < -1400, |vy| > |vx| * 1.5); otherwise stop at the top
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

        // The mini window docks under the same rules as the expanded one:
        // at the edge (< 18pt), fast enough (|velocity.x| > 680) and mostly horizontal (|vx| > |vy| * 1.4);
        // an already docked icon can move freely between sides or up and down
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

    // Initial spring velocity for a natural release animation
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
            // Top handle only in the expanded state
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
        [self syncSceneFrame];
    } completion:nil];

    BOOL isExp = (nextState == HyperFloatingStateExpanded);
    self.contentView.userInteractionEnabled = isExp;
    self.touchBlockerView.hidden = isExp;
}

@end
