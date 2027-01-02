#import "HyperFloatingWindow.h"
#import "HyperFloatingViewController.h"
#import "HyperWindowManager.h"
#import "HyperFloatCommon.h"
#import <objc/message.h>

@interface HyperFloatingWindow ()
@property (nonatomic, assign) NSUInteger orientationGeneration;
@end

static BOOL HFValidOrientation(UIInterfaceOrientation orientation) {
    return orientation == UIInterfaceOrientationPortrait ||
           orientation == UIInterfaceOrientationPortraitUpsideDown ||
           orientation == UIInterfaceOrientationLandscapeLeft ||
           orientation == UIInterfaceOrientationLandscapeRight;
}

static CGFloat HFRotationAngleForOrientation(UIInterfaceOrientation orientation) {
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

@implementation HyperFloatingWindow

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.windowLevel = UIWindowLevelStatusBar + 500.0;
        self.backgroundColor = [UIColor clearColor];
        self.hidden = YES;
        self.opaque = NO;
        self.hyperInterfaceOrientation = UIInterfaceOrientationPortrait;
        HyperFloatingViewController *vc = [[HyperFloatingViewController alloc] init];
        self.rootViewController = vc;
        self.hyperVC = vc;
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

- (void)_bringToFrontIfNeeded {
    if (g_singleWindowMode) return;
    HyperWindowManager *mgr = [HyperWindowManager sharedManager];
    if (mgr.windows.count > 1 && mgr.windows.lastObject != self) {
        [mgr bringWindowToFront:self];
    }
}

- (BOOL)_isPointOccludedByHigherFloatingWindow:(CGPoint)point {
    HyperWindowManager *mgr = [HyperWindowManager sharedManager];
    NSArray<HyperFloatingWindow *> *windows = mgr.windows;
    NSUInteger myIdx = [windows indexOfObjectIdenticalTo:self];
    if (myIdx == NSNotFound || myIdx + 1 >= windows.count) return NO;

    for (NSUInteger i = myIdx + 1; i < windows.count; i++) {
        HyperFloatingWindow *upper = windows[i];
        if (!upper || upper.isHidden || upper.alpha <= 0.01) continue;
        HyperFloatingViewController *uvc = upper.hyperVC ?: (HyperFloatingViewController *)upper.rootViewController;
        if (!uvc || uvc.currentState == HyperFloatingStateHidden || uvc.isExpandingToFullscreen) continue;

        CGPoint ptInUpper = [upper convertPoint:point fromWindow:self];
        if (CGRectContainsPoint(uvc.windowWrapperView.frame, ptInUpper)) {
            return YES;
        }
        if (uvc.currentState == HyperFloatingStateExpanded) {
            CGPoint ptInUpperWrapper = [uvc.windowWrapperView convertPoint:ptInUpper fromView:upper];
            if (!uvc.bottomLeftCornerOverlay.hidden) {
                CGPoint ptL = [uvc.bottomLeftCornerOverlay convertPoint:ptInUpper fromView:upper];
                if ([uvc.bottomLeftCornerOverlay pointInside:ptL withEvent:nil]) return YES;
            }
            if (!uvc.bottomRightCornerOverlay.hidden) {
                CGPoint ptR = [uvc.bottomRightCornerOverlay convertPoint:ptInUpper fromView:upper];
                if ([uvc.bottomRightCornerOverlay pointInside:ptR withEvent:nil]) return YES;
            }
            if (!uvc.bottomTouchOverlay.hidden && CGRectContainsPoint(uvc.bottomTouchOverlay.frame, ptInUpperWrapper)) return YES;
            if (!uvc.isPillVisible) {
                if (!uvc.topTouchOverlay.hidden && CGRectContainsPoint(uvc.topTouchOverlay.frame, ptInUpperWrapper)) return YES;
                if (!uvc.topLeftDragOverlay.hidden && CGRectContainsPoint(uvc.topLeftDragOverlay.frame, ptInUpperWrapper)) return YES;
                if (!uvc.topRightDragOverlay.hidden && CGRectContainsPoint(uvc.topRightDragOverlay.frame, ptInUpperWrapper)) return YES;
            }
        }
    }
    return NO;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    HyperFloatingViewController *vc = self.hyperVC ?: (HyperFloatingViewController *)self.rootViewController;
    if (!vc || self.isHidden || self.alpha <= 0.01 || vc.isExpandingToFullscreen) {
        return nil;
    }
    if ([self _isPointOccludedByHigherFloatingWindow:point]) {
        return nil;
    }

    UIView *hitView = [super hitTest:point withEvent:event];

    // 双击迷你小窗判定时间内，热区固定在初始迷你小窗位置与大小，优先接管点击
    UIControl *miniDoubleTapOverlay = vc.miniDoubleTapOverlay;
    if (miniDoubleTapOverlay && !miniDoubleTapOverlay.hidden) {
        CGPoint ptInOverlay = [miniDoubleTapOverlay convertPoint:point fromView:self];
        if ([miniDoubleTapOverlay pointInside:ptInOverlay withEvent:event]) {
            [self _bringToFrontIfNeeded];
            return miniDoubleTapOverlay;
        }
    }

    if (vc.currentState == HyperFloatingStateExpanded) {
        // 底部三控（左下角、右下角、底部横条）层级高于顶部小药丸：
        // 即使小药丸处于展开态，触碰它们也会立刻收起药丸并直接接管本次拖动，无需抬手重按
        if (!vc.bottomLeftCornerOverlay.hidden) {
            CGPoint ptLeft = [vc.bottomLeftCornerOverlay convertPoint:point fromView:self];
            if ([vc.bottomLeftCornerOverlay pointInside:ptLeft withEvent:event]) {
                [self _bringToFrontIfNeeded];
                if (vc.isPillVisible) [vc hidePillForBottomInteraction];
                [vc wakeCornerArcs];
                return vc.bottomLeftCornerOverlay;
            }
        }
        if (!vc.bottomRightCornerOverlay.hidden) {
            CGPoint ptRight = [vc.bottomRightCornerOverlay convertPoint:point fromView:self];
            if ([vc.bottomRightCornerOverlay pointInside:ptRight withEvent:event]) {
                [self _bringToFrontIfNeeded];
                if (vc.isPillVisible) [vc hidePillForBottomInteraction];
                [vc wakeCornerArcs];
                return vc.bottomRightCornerOverlay;
            }
        }
        CGPoint ptInWrapper = [vc.windowWrapperView convertPoint:point fromView:self];
        if (!vc.bottomTouchOverlay.hidden && CGRectContainsPoint(vc.bottomTouchOverlay.frame, ptInWrapper)) {
            [self _bringToFrontIfNeeded];
            if (vc.isPillVisible) [vc hidePillForBottomInteraction];
            return vc.bottomTouchOverlay;
        }
        if (!vc.isPillVisible && !vc.topTouchOverlay.hidden && CGRectContainsPoint(vc.topTouchOverlay.frame, ptInWrapper)) {
            [self _bringToFrontIfNeeded];
            return vc.topTouchOverlay;
        }
        if (!vc.isPillVisible && !vc.topLeftDragOverlay.hidden && CGRectContainsPoint(vc.topLeftDragOverlay.frame, ptInWrapper)) {
            [self _bringToFrontIfNeeded];
            return vc.topLeftDragOverlay;
        }
        if (!vc.isPillVisible && !vc.topRightDragOverlay.hidden && CGRectContainsPoint(vc.topRightDragOverlay.frame, ptInWrapper)) {
            [self _bringToFrontIfNeeded];
            return vc.topRightDragOverlay;
        }
    }

    if (CGRectContainsPoint(vc.windowWrapperView.frame, point)) {
        [self _bringToFrontIfNeeded];
        if (!hitView || hitView == self || hitView == self.rootViewController.view) {
            return self.rootViewController.view;
        }
        return hitView;
    }

    // 落在全屏键盘宿主容器上（非透明区域）也应响应并置顶当前窗口
    if (hitView && hitView != self.rootViewController.view && hitView != self) {
        [self _bringToFrontIfNeeded];
        return hitView;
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
    CGFloat shortSide = MIN(CGRectGetWidth(rawBounds), CGRectGetHeight(rawBounds));
    CGFloat longSide = MAX(CGRectGetWidth(rawBounds), CGRectGetHeight(rawBounds));
    return CGSizeMake(shortSide, longSide);
}

- (void)_applyTransformAndBoundsForOrientation:(UIInterfaceOrientation)orientation {
    CGSize portraitSize = [self _portraitScreenSize];
    BOOL isLandscape = UIInterfaceOrientationIsLandscape(orientation);
    CGRect targetBounds = isLandscape
        ? CGRectMake(0.0, 0.0, portraitSize.height, portraitSize.width)
        : CGRectMake(0.0, 0.0, portraitSize.width, portraitSize.height);

    // 关键修复：横屏状态下新建 UIWindow 时，UIKit 底层已将 self.interfaceOrientation (winIntOri) 初始化为横屏方向并自带 ±90° 旋转与横屏坐标系；
    // 必须同时按 winIntOri 决定 center（横屏为 (long/2, short/2)，竖屏为 (short/2, long/2)）
    // 并用「目标角度 - winIntOri 已有角度」计算增量旋转角 deltaAngle，彻底杜绝双重旋转与坐标偏移。
    UIInterfaceOrientation winIntOri = UIInterfaceOrientationPortrait;
    if ([self respondsToSelector:@selector(interfaceOrientation)]) {
        NSInteger raw = ((NSInteger (*)(id, SEL))objc_msgSend)(self, @selector(interfaceOrientation));
        if (HFValidOrientation((UIInterfaceOrientation)raw)) {
            winIntOri = (UIInterfaceOrientation)raw;
        }
    }
    BOOL isWinIntLandscape = UIInterfaceOrientationIsLandscape(winIntOri);
    CGPoint targetCenter = isWinIntLandscape
        ? CGPointMake(portraitSize.height * 0.5, portraitSize.width * 0.5)
        : CGPointMake(portraitSize.width * 0.5, portraitSize.height * 0.5);
    CGFloat deltaAngle = HFRotationAngleForOrientation(orientation) - HFRotationAngleForOrientation(winIntOri);
    CGAffineTransform targetTransform = CGAffineTransformMakeRotation(deltaAngle);

    self.center = targetCenter;
    self.bounds = targetBounds;
    self.transform = targetTransform;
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
            if ([lower containsString:@"springboard"]) {
                best = ws;
                break;
            }
            if ([cls isEqualToString:@"SBWindowScene"] && !best) best = ws;
            if (ws.activationState == UISceneActivationStateForegroundActive && !fallback) {
                fallback = ws;
            }
        }
        UIWindowScene *scene = best ?: fallback;
        if (scene && self.windowScene != scene) {
            self.windowScene = scene;
        }
    }
    [self _applyTransformAndBoundsForOrientation:self.hyperInterfaceOrientation];
}

- (BOOL)applyInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration force:(BOOL)force {
    if (!HFValidOrientation(orientation)) return NO;
    if (self.hyperVC.isExpandingToFullscreen) return NO;
    BOOL changed = (self.hyperInterfaceOrientation != orientation);
    if (!force && !changed) {
        [self _applyTransformAndBoundsForOrientation:orientation];
        [self setNeedsLayout];
        [self.rootViewController.view setNeedsLayout];
        [self.rootViewController.view layoutIfNeeded];
        return YES;
    }

    self.hyperInterfaceOrientation = orientation;
    self.hyperVC.hyperInterfaceOrientation = orientation;
    NSUInteger generation = ++self.orientationGeneration;

    if (@available(iOS 13.0, *)) {
        if (!self.windowScene) {
            [self ensureBoundToMainScene];
        }
    }

    // 使用纯透明的 transform + bounds 动画替代 UIKit 私有 _rotateWindowToOrientation:，
    // 彻底避免系统为顶层旋转窗口自动叠加纯黑旋转遮罩边框，不破坏任何底层 App 的原生横竖屏动画。
    void (^applyRotation)(void) = ^{
        [self _applyTransformAndBoundsForOrientation:orientation];
        [self setNeedsLayout];
        [self.rootViewController.view setNeedsLayout];
        [self.rootViewController.view layoutIfNeeded];
        [self.hyperVC handleOrientationChange];
    };

    NSTimeInterval animDuration = MAX(0.0, duration);
    if (animDuration > 0.01 && !self.isHidden) {
        __weak typeof(self) weakSelf = self;
        [UIView animateWithDuration:animDuration
                              delay:0.0
                            options:(UIViewAnimationOptionCurveEaseInOut |
                                     UIViewAnimationOptionBeginFromCurrentState |
                                     UIViewAnimationOptionAllowUserInteraction)
                         animations:applyRotation
                         completion:^(BOOL finished) {
            (void)finished;
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || generation != strongSelf.orientationGeneration) return;
            [strongSelf _applyTransformAndBoundsForOrientation:orientation];
            [strongSelf.hyperVC handleOrientationChange];
        }];
    } else {
        [UIView performWithoutAnimation:applyRotation];
    }
    return YES;
}

- (void)showWithApp:(id)app isLeft:(BOOL)isLeft {
    CGFloat screenW = (self.bounds.size.width > 0.0) ? self.bounds.size.width : [UIScreen mainScreen].bounds.size.width;
    CGPoint defaultPt = CGPointMake(isLeft ? 67.0 : (screenW - 67.0), 140.0);
    [self showWithApp:app atPoint:defaultPt isLeft:isLeft];
}

- (void)showWithApp:(id)app atPoint:(CGPoint)point isLeft:(BOOL)isLeft {
    HFLog(@"showWithApp: %@ atPoint:(%.1f, %.1f) isLeft:%d",
          [app respondsToSelector:@selector(bundleIdentifier)] ? [app bundleIdentifier] : app,
          point.x, point.y, isLeft);

    [self ensureBoundToMainScene];

    HyperFloatingViewController *vc = self.hyperVC;
    self.hidden = NO;
    self.alpha = 1.0;

    CGRect vpBounds = (self.bounds.size.width > 0.0 && self.bounds.size.height > 0.0) ? self.bounds : [UIScreen mainScreen].bounds;
    CGFloat screenW = vpBounds.size.width;
    CGFloat screenH = vpBounds.size.height;
    BOOL isViewportLandscape = (screenW > screenH);
    CGFloat topSafe = isViewportLandscape ? 12.0 : 54.0;
    CGFloat bottomSafe = isViewportLandscape ? 12.0 : 45.0;

    CGRect logical = [vc hyperLogicalScreenBounds];
    CGFloat portraitAspect = (logical.size.width > 0.0) ? (logical.size.height / logical.size.width) : 2.16;

    NSString *bid = [app respondsToSelector:@selector(bundleIdentifier)] ? [app bundleIdentifier] : nil;
    if (bid.length > 0) {
        g_floatingShowTimestamps[bid] = @(CACurrentMediaTime());
    }

    vc.windowWrapperView.transform = CGAffineTransformIdentity;
    vc.windowWrapperView.frame = CGRectMake(point.x - 16.0, point.y - 16.0, 32.0, 32.0);
    vc.windowWrapperView.alpha = 0.0;

    [vc hostApplication:app];

    BOOL isAppLandscape = [vc isHostedSceneLandscape];
    CGFloat miniW, miniH;
    if (isAppLandscape) {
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
        if (isViewportLandscape) {
            miniW = miniH / portraitAspect;
        }
    }

    CGFloat targetX = point.x - miniW * 0.5;
    CGFloat targetY = point.y - miniH * 0.35;
    CGRect mini = CGRectMake(
        MAX(12.0, MIN(targetX, screenW - miniW - 12.0)),
        MAX(topSafe, MIN(targetY, screenH - miniH - bottomSafe)),
        miniW,
        miniH
    );
    vc.miniFrame = mini;

    vc.useFixedExpandScaleFromBottomGesture = YES;
    [vc switchToState:HyperFloatingStateMini animated:YES];
    [vc showShellOutlineForAutoHide];
}

- (void)showBlankTestWindow {
    [self ensureBoundToMainScene];

    HyperFloatingViewController *vc = self.hyperVC;
    self.hidden = NO;
    self.alpha = 1.0;

    if (vc.currentState == HyperFloatingStateHidden) {
        [vc hostApplication:nil];
        CGFloat screenW = [UIScreen mainScreen].bounds.size.width;
        CGFloat screenH = [UIScreen mainScreen].bounds.size.height;
        vc.windowWrapperView.transform = CGAffineTransformIdentity;
        vc.windowWrapperView.frame = CGRectMake(screenW * 0.5 - 24.0, screenH * 0.5 - 24.0, 48.0, 48.0);
        vc.windowWrapperView.alpha = 0.0;
    }

    [vc switchToState:HyperFloatingStateExpanded animated:YES];
}

@end
