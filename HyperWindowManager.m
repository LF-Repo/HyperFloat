#import "HyperWindowManager.h"
#import "HyperFloatingWindow.h"
#import "HyperFloatingViewController.h"
#import "HyperFloatCommon.h"
#import "POCameraGrantState.h"

@implementation HyperWindowManager {
    NSMutableArray<HyperFloatingWindow *> *_windows;
    BOOL _didPrewarmBlur;
    UIInterfaceOrientation _currentOrientation;
    BOOL _sidebarStaggerToggle;
}

+ (instancetype)sharedManager {
    static HyperWindowManager *manager = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        manager = [[HyperWindowManager alloc] init];
    });
    return manager;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _windows = [NSMutableArray array];
        _currentOrientation = UIInterfaceOrientationPortrait;
        if (!g_hostedBundleIDs) g_hostedBundleIDs = [NSMutableSet set];
        if (!g_hostedPids) g_hostedPids = [NSMutableDictionary dictionary];
        if (!g_wakeAssertions) g_wakeAssertions = [NSMutableDictionary dictionary];
        if (!g_floatingShowTimestamps) g_floatingShowTimestamps = [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSArray<HyperFloatingWindow *> *)windows {
    return [_windows copy];
}

- (BOOL)hasVisibleWindows {
    for (HyperFloatingWindow *w in _windows) {
        if (!w.isHidden && w.hyperVC.currentState != HyperFloatingStateHidden) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)isHostingBundleID:(NSString *)bundleID {
    if (!bundleID.length) return NO;
    return [self windowForBundleID:bundleID] != nil;
}

- (HyperFloatingWindow *)windowForBundleID:(NSString *)bundleID {
    if (!bundleID.length) return nil;
    for (HyperFloatingWindow *w in _windows) {
        if ([w.hyperVC.hostedBundleID isEqualToString:bundleID]) {
            return w;
        }
    }
    return nil;
}

- (void)_persistActiveWindowsState {
    NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
    for (HyperFloatingWindow *w in _windows) {
        if (!w || w.isHidden || w.hyperVC.currentState == HyperFloatingStateHidden) continue;
        NSString *bid = w.hyperVC.hostedBundleID;
        if (!bid.length) continue;
        NSString *name = bid;
        Class appCtrlCls = NSClassFromString(@"SBApplicationController");
        if (appCtrlCls && [appCtrlCls respondsToSelector:@selector(sharedInstance)]) {
            id ctrl = [appCtrlCls performSelector:@selector(sharedInstance)];
            if (ctrl && [ctrl respondsToSelector:@selector(applicationWithBundleIdentifier:)]) {
                id app = [ctrl performSelector:@selector(applicationWithBundleIdentifier:) withObject:bid];
                if (app && [app respondsToSelector:@selector(displayName)]) {
                    NSString *dn = [app performSelector:@selector(displayName)];
                    if ([dn isKindOfClass:[NSString class]] && dn.length > 0) name = dn;
                }
            }
        }
        [items addObject:@{@"bundleID": bid, @"name": name}];
    }
    NSString *path = HFActiveWindowsStatePath();
    if (path.length) {
        NSString *dir = [path stringByDeletingLastPathComponent];
        if (dir.length) {
            [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        }
        [items writeToFile:path atomically:YES];
    }
}

- (void)_evictOldestIfNeededAnimated:(BOOL)animated {
    NSInteger limit = g_singleWindowMode ? 1 : MAX(1, g_maxWindows);
    while ((NSInteger)_windows.count >= limit) {
        HyperFloatingWindow *oldest = _windows.firstObject;
        if (!oldest) break;
        if (animated && !oldest.isHidden && oldest.hyperVC.currentState != HyperFloatingStateHidden) {
            [_windows removeObject:oldest];
            [self _refreshWindowLevels];
            [oldest.hyperVC dismissWithShrinkAnimation];
        } else {
            [self removeWindow:oldest];
        }
    }
}

- (void)_evictOldestIfNeeded {
    [self _evictOldestIfNeededAnimated:NO];
}

- (HyperFloatingWindow *)_createNewWindowEvictAnimated:(BOOL)evictAnimated {
    [self _evictOldestIfNeededAnimated:evictAnimated];
    HyperFloatingWindow *window = [[HyperFloatingWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    [_windows addObject:window];
    [self _refreshWindowLevels];
    return window;
}

- (HyperFloatingWindow *)_createNewWindow {
    return [self _createNewWindowEvictAnimated:NO];
}

- (void)_refreshWindowLevels {
    CGFloat baseLevel = UIWindowLevelStatusBar + 500.0;
    NSInteger normalIdx = 0;
    for (NSInteger i = 0; i < (NSInteger)_windows.count; i++) {
        HyperFloatingWindow *w = _windows[i];
        if (w.hyperVC.isExpandingToFullscreen || w.hyperVC.isShrinkingFromFullscreen) {
            w.windowLevel = UIWindowLevelNormal + 500.0;
        } else {
            w.windowLevel = baseLevel + normalIdx * 1.0;
            normalIdx++;
        }
    }
}

- (void)_syncActiveCameraGrant {
    if (!g_cameraBackgroundEnabled) {
        POSetCameraForegroundGrantBundleIdentifier(nil);
        return;
    }
    NSString *topBid = nil;
    for (HyperFloatingWindow *w in [_windows reverseObjectEnumerator]) {
        if (!w.isHidden && w.hyperVC.hostedBundleID.length > 0 && w.hyperVC.currentState != HyperFloatingStateHidden) {
            topBid = w.hyperVC.hostedBundleID;
            break;
        }
    }
    POSetCameraForegroundGrantBundleIdentifier(topBid);
}

- (HyperFloatingWindow *)showWindowForApp:(id)app atPoint:(CGPoint)point isLeft:(BOOL)isLeft {
    NSString *bid = [app respondsToSelector:@selector(bundleIdentifier)] ? [app bundleIdentifier] : nil;
    if (!bid.length) return nil;

    HyperFloatingWindow *existing = [self windowForBundleID:bid];
    if (existing) {
        if (g_hfActiveOrientation != UIInterfaceOrientationPortrait) {
            [existing applyInterfaceOrientation:g_hfActiveOrientation duration:0.0 force:YES];
        }
        [existing showWithApp:app atPoint:point isLeft:isLeft];
        [self bringWindowToFront:existing];
        return existing;
    }

    HyperFloatingWindow *window = [self _createNewWindow];
    if (g_hfActiveOrientation != UIInterfaceOrientationPortrait) {
        [window applyInterfaceOrientation:g_hfActiveOrientation duration:0.0 force:YES];
    }
    [window showWithApp:app atPoint:point isLeft:isLeft];
    [self bringWindowToFront:window];
    return window;
}

- (HyperFloatingWindow *)showMiniWindowForApp:(id)app {
    NSString *bid = [app respondsToSelector:@selector(bundleIdentifier)] ? [app bundleIdentifier] : nil;
    if (!bid.length) return nil;

    HyperFloatingWindow *existing = [self windowForBundleID:bid];
    if (existing) {
        [existing ensureBoundToMainScene];
        existing.hidden = NO;
        existing.alpha = 1.0;
        [existing.hyperVC switchToState:HyperFloatingStateMini animated:YES];
        [self bringWindowToFront:existing];
        return existing;
    }

    CGFloat screenW = [UIScreen mainScreen].bounds.size.width;
    CGPoint pt = CGPointMake(screenW - g_miniWindowWidth * 0.5 - 12.0, 140.0);
    return [self showWindowForApp:app atPoint:pt isLeft:NO];
}

- (HyperFloatingWindow *)showMaxWindowForApp:(id)app {
    NSString *bid = [app respondsToSelector:@selector(bundleIdentifier)] ? [app bundleIdentifier] : nil;
    if (!bid.length) return nil;

    HyperFloatingWindow *existing = [self windowForBundleID:bid];
    if (existing) {
        [existing ensureBoundToMainScene];
        existing.hidden = NO;
        existing.alpha = 1.0;
        [existing.hyperVC switchToState:HyperFloatingStateExpanded animated:YES];
        [self bringWindowToFront:existing];
        return existing;
    }

    HyperFloatingWindow *window = [self _createNewWindow];
    if (g_hfActiveOrientation != UIInterfaceOrientationPortrait) {
        [window applyInterfaceOrientation:g_hfActiveOrientation duration:0.0 force:YES];
    }
    [window ensureBoundToMainScene];
    window.hidden = NO;
    window.alpha = 1.0;

    g_floatingShowTimestamps[bid] = @(CACurrentMediaTime());

    HyperFloatingViewController *vc = window.hyperVC;
    [vc hostApplication:app];

    // 直接以大窗形态打开，并采用与小窗一致的弹性放大动画（自适应横竖屏与横屏 App）
    CGRect bounds = (window.bounds.size.width > 0.0 && window.bounds.size.height > 0.0) ? window.bounds : [UIScreen mainScreen].bounds;
    CGFloat screenW = bounds.size.width;
    CGFloat screenH = bounds.size.height;
    BOOL isViewportLandscape = (screenW > screenH);
    CGFloat topSafe = isViewportLandscape ? 12.0 : 54.0;
    CGFloat bottomSafe = isViewportLandscape ? 12.0 : 45.0;
    CGRect logical = [vc hyperLogicalScreenBounds];
    CGFloat portraitAspect = (logical.size.width > 0.0) ? (logical.size.height / logical.size.width) : 2.16;

    CGFloat expW, expH;
    if ([vc isHostedSceneLandscape]) {
        expW = isViewportLandscape ? MIN(screenW * 0.52, 420.0) : (screenW * 0.86);
        expH = MIN(expW / portraitAspect, screenH - topSafe - bottomSafe);
    } else if (isViewportLandscape) {
        expH = MIN(screenH - topSafe - bottomSafe, 320.0);
        expW = expH / portraitAspect;
    } else {
        expW = screenW * 0.70;
        expH = MIN(expW * portraitAspect, screenH - topSafe - bottomSafe);
    }
    CGRect expFrame = CGRectMake((screenW - expW) * 0.5, MAX(topSafe, (screenH - expH) * 0.5), expW, expH);
    vc.expandedFrame = expFrame;

    vc.windowWrapperView.transform = CGAffineTransformIdentity;
    vc.windowWrapperView.frame = CGRectMake(CGRectGetMidX(expFrame) - 24.0, CGRectGetMidY(expFrame) - 24.0, 48.0, 48.0);
    vc.windowWrapperView.alpha = 0.0;
    [vc switchToState:HyperFloatingStateExpanded animated:YES];

    [self bringWindowToFront:window];
    return window;
}

- (HyperFloatingWindow *)showWindowForApp:(id)app maxWindow:(BOOL)maxWindow fromRect:(CGRect)fromRect {
    if (CGRectIsEmpty(fromRect) || fromRect.size.width < 40.0 || fromRect.size.height < 24.0) {
        return maxWindow ? [self showMaxWindowForApp:app] : [self showMiniWindowForApp:app];
    }

    NSString *bid = [app respondsToSelector:@selector(bundleIdentifier)] ? [app bundleIdentifier] : nil;
    if (!bid.length) return nil;

    HyperFloatingWindow *existing = [self windowForBundleID:bid];
    HyperFloatingWindow *window = existing ?: [self _createNewWindow];
    if (g_hfActiveOrientation != UIInterfaceOrientationPortrait) {
        [window applyInterfaceOrientation:g_hfActiveOrientation duration:0.0 force:YES];
    }
    [window ensureBoundToMainScene];
    window.hidden = NO;
    window.alpha = 1.0;

    g_floatingShowTimestamps[bid] = @(CACurrentMediaTime());

    HyperFloatingViewController *vc = window.hyperVC;
    if (!existing) {
        [vc hostApplication:app];
    }

    CGRect bounds = (window.bounds.size.width > 0.0 && window.bounds.size.height > 0.0) ? window.bounds : [UIScreen mainScreen].bounds;
    CGFloat screenW = bounds.size.width;
    CGFloat screenH = bounds.size.height;
    BOOL isViewportLandscape = (screenW > screenH);
    CGFloat topSafe = isViewportLandscape ? 12.0 : 54.0;
    CGFloat bottomSafe = isViewportLandscape ? 12.0 : 45.0;
    CGRect logical = [vc hyperLogicalScreenBounds];
    CGFloat portraitAspect = (logical.size.width > 0.0) ? (logical.size.height / logical.size.width) : 2.16;

    if (maxWindow) {
        CGFloat expW, expH;
        if ([vc isHostedSceneLandscape]) {
            expW = isViewportLandscape ? MIN(screenW * 0.52, 420.0) : (screenW * 0.86);
            expH = MIN(expW / portraitAspect, screenH - topSafe - bottomSafe);
        } else if (isViewportLandscape) {
            expH = MIN(screenH - topSafe - bottomSafe, 320.0);
            expW = expH / portraitAspect;
        } else {
            expW = screenW * 0.70;
            expH = MIN(expW * portraitAspect, screenH - topSafe - bottomSafe);
        }
        vc.expandedFrame = CGRectMake((screenW - expW) * 0.5, MAX(topSafe, (screenH - expH) * 0.5), expW, expH);
    } else {
        CGFloat miniW = g_miniWindowWidth;
        CGFloat miniH = ([vc isHostedSceneLandscape]) ? (miniW / portraitAspect) : (miniW * portraitAspect);
        vc.miniFrame = CGRectMake(screenW - miniW - 12.0, MAX(topSafe, 96.0), miniW, miniH);
    }

    // 修正起点矩形到当前窗口坐标系边界内（支持横幅顶部与通知中心任意高度卡片原位形变；
    // 横屏下横幅原始宽度高达 556pt，收敛为居中比例协调的横向圆角矩形避免超大毛玻璃闪烁遮挡）
    CGRect startRect = fromRect;
    if (isViewportLandscape && startRect.size.width > 300.0) {
        CGFloat midX = CGRectGetMidX(startRect);
        CGFloat clampedW = 280.0;
        CGFloat clampedH = MIN(MAX(startRect.size.height, 56.0), 72.0);
        startRect = CGRectMake(midX - clampedW * 0.5, startRect.origin.y, clampedW, clampedH);
    }
    if (startRect.size.width > screenW - 16.0) {
        startRect.size.width = screenW - 24.0;
        startRect.origin.x = 12.0;
    }
    if (startRect.origin.x < 8.0) startRect.origin.x = 8.0;
    if (CGRectGetMaxX(startRect) > screenW - 8.0) {
        startRect.origin.x = MAX(8.0, screenW - 8.0 - startRect.size.width);
    }
    if (startRect.origin.y < 12.0) startRect.origin.y = topSafe;
    CGFloat maxStartY = MAX(topSafe, screenH - startRect.size.height - 16.0);
    if (startRect.origin.y > maxStartY) startRect.origin.y = maxStartY;

    [UIView performWithoutAnimation:^{
        vc.windowWrapperView.transform = CGAffineTransformIdentity;
        vc.windowWrapperView.frame = startRect;
        vc.windowWrapperView.alpha = 0.88;
        vc.containerBlurView.layer.cornerRadius = 24.0;
        vc.shellOutlineView.layer.cornerRadius = 24.0;

        CGFloat startIcon = MIN(44.0, startRect.size.height - 16.0);
        if (startIcon > 16.0) {
            vc.appIconView.frame = CGRectMake((startRect.size.width - startIcon) * 0.5,
                                              (startRect.size.height - startIcon) * 0.5,
                                              startIcon, startIcon);
            vc.appIconView.layer.cornerRadius = startIcon * 0.22;
        }
        [vc.windowWrapperView layoutIfNeeded];
    }];

    [vc switchToState:(maxWindow ? HyperFloatingStateExpanded : HyperFloatingStateMini) animated:YES];
    [self bringWindowToFront:window];
    return window;
}

- (HyperFloatingWindow *)showSidebarWindowForApp:(id)app
                                    fromIconRect:(CGRect)iconRect
                                      customIcon:(UIImage *)customIcon
                                      dropCenter:(CGPoint)dropCenter
                                   useDropCenter:(BOOL)useDropCenter {
    NSString *bid = [app respondsToSelector:@selector(bundleIdentifier)] ? [app bundleIdentifier] : nil;
    if (!bid.length) return nil;

    // 重复点击已开启的小窗 App：不重复创建，直接置顶聚焦（若处于迷你/贴边态则展开）
    HyperFloatingWindow *existing = [self windowForBundleID:bid];
    if (existing) {
        [existing ensureBoundToMainScene];
        existing.hidden = NO;
        existing.alpha = 1.0;
        if (existing.hyperVC.currentState != HyperFloatingStateExpanded) {
            [existing.hyperVC switchToState:HyperFloatingStateExpanded animated:YES];
        }
        [self bringWindowToFront:existing];
        [self _persistActiveWindowsState];
        return existing;
    }

    BOOL isFrontmostFullscreen = HFIsBundleIDFrontmostFullscreen(bid);

    // 达到最大小窗上限时，同步以缩小淡出动画优雅关闭最旧小窗
    NSInteger activeBefore = 0;
    for (HyperFloatingWindow *w in _windows) {
        if (!w.isHidden && w.hyperVC.currentState != HyperFloatingStateHidden) activeBefore++;
    }
    NSInteger limit = g_singleWindowMode ? 1 : MAX(1, g_maxWindows);
    NSInteger remainingAfterEvict = MIN(activeBefore, MAX(0, limit - 1));

    HyperFloatingWindow *window = [self _createNewWindowEvictAnimated:YES];
    if (g_hfActiveOrientation != UIInterfaceOrientationPortrait) {
        [window applyInterfaceOrientation:g_hfActiveOrientation duration:0.0 force:YES];
    }
    [window ensureBoundToMainScene];
    window.hidden = NO;
    window.alpha = 1.0;

    g_floatingShowTimestamps[bid] = @(CACurrentMediaTime());

    HyperFloatingViewController *vc = window.hyperVC;
    [vc hostApplication:app];

    CGRect bounds = (window.bounds.size.width > 0.0 && window.bounds.size.height > 0.0) ? window.bounds : [UIScreen mainScreen].bounds;
    CGFloat screenW = bounds.size.width;
    CGFloat screenH = bounds.size.height;
    BOOL isViewportLandscape = (screenW > screenH);
    CGFloat topSafe = isViewportLandscape ? 12.0 : 54.0;
    CGFloat bottomSafe = isViewportLandscape ? 12.0 : 45.0;
    CGRect logical = [vc hyperLogicalScreenBounds];
    CGFloat portraitAspect = (logical.size.width > 0.0) ? (logical.size.height / logical.size.width) : 2.16;

    CGFloat expW, expH;
    if ([vc isHostedSceneLandscape]) {
        expW = isViewportLandscape ? MIN(screenW * 0.52, 420.0) : (screenW * 0.86);
        expH = MIN(expW / portraitAspect, screenH - topSafe - bottomSafe);
    } else if (isViewportLandscape) {
        expH = MIN(screenH - topSafe - bottomSafe, 320.0);
        expW = expH / portraitAspect;
    } else {
        expW = screenW * 0.70;
        expH = MIN(expW * portraitAspect, screenH - topSafe - bottomSafe);
    }

    CGFloat targetX, targetY;
    if (useDropCenter) {
        targetX = dropCenter.x - expW * 0.5;
        targetY = dropCenter.y - expH * 0.5;
    } else {
        CGFloat centerX = (screenW - expW) * 0.5;
        CGFloat baseY = MAX(topSafe + 10.0, topSafe + (screenH - topSafe - bottomSafe - expH) * 0.24);
        if (remainingAfterEvict <= 0) {
            targetX = centerX;
            targetY = baseY;
            _sidebarStaggerToggle = YES; // 下一个错开到右上
        } else {
            CGFloat offsetX = MIN(34.0, MAX(16.0, (screenW - expW) * 0.30));
            CGFloat offsetY = 24.0;
            if (_sidebarStaggerToggle) {
                targetX = centerX + offsetX;
                targetY = baseY - offsetY;
            } else {
                targetX = centerX - offsetX;
                targetY = baseY + offsetY;
            }
            _sidebarStaggerToggle = !_sidebarStaggerToggle;
        }
    }
    targetX = MAX(10.0, MIN(targetX, screenW - expW - 10.0));
    targetY = MAX(topSafe + 4.0, MIN(targetY, screenH - expH - bottomSafe - 4.0));
    CGRect expFrame = CGRectMake(targetX, targetY, expW, expH);
    vc.expandedFrame = expFrame;

    // 若目标应用当前正处于全屏前台：
    // 1. 先用实时 hostedView 以全屏尺寸无痕接管画面（降级至状态栏与侧边栏之下，避免遮挡状态栏或闪烁）；
    // 2. 静默将底层全屏应用退回主屏（不触发系统回桌面图标动画，杜绝应用同时出现两次）；
    // 3. 随后从全屏尺寸丝滑收缩为目标小窗。
    if (isFrontmostFullscreen) {
        HFLog(@"[FullscreenShrink] Sidebar launched current frontmost fullscreen app %@ -> shrinking into floating window", bid);
        vc.isShrinkingFromFullscreen = YES;
        window.windowLevel = UIWindowLevelNormal + 500.0;

        if (customIcon) {
            vc.appIconView.image = customIcon;
        }

        CGFloat displayCornerRadius = HFDeviceDisplayCornerRadius();
        [UIView performWithoutAnimation:^{
            vc.windowWrapperView.transform = CGAffineTransformIdentity;
            vc.windowWrapperView.frame = bounds;
            vc.windowWrapperView.alpha = 1.0;
            vc.containerBlurView.frame = vc.windowWrapperView.bounds;
            vc.containerBlurView.contentView.frame = vc.containerBlurView.bounds;
            vc.contentView.frame = vc.containerBlurView.contentView.bounds;
            vc.containerBlurView.layer.cornerRadius = displayCornerRadius;
            vc.shellOutlineView.layer.cornerRadius = displayCornerRadius;
            vc.containerBlurView.layer.borderWidth = 0.0;
            vc.containerBlurView.layer.shadowOpacity = 0.0f;
            vc.headerHandleBar.alpha = 0.0;
            vc.bottomHandleBar.alpha = 0.0;
            vc.bottomLeftArcView.alpha = 0.0;
            vc.bottomRightArcView.alpha = 0.0;

            // 全屏前台应用 Scene 与图层已就绪：同步立即拉取实时 hostedView，避免出现全屏毛玻璃+图标闪屏和中途错位
            [vc fetchHostViewImmediatelyIfReady];

            vc.contentView.alpha = (vc.hostedView != nil) ? 1.0 : 0.0;
            if (vc.hostedView == nil) {
                CGFloat iconSize = 76.0;
                vc.appIconView.frame = CGRectMake((bounds.size.width - iconSize) * 0.5,
                                                  (bounds.size.height - iconSize) * 0.5,
                                                  iconSize, iconSize);
                vc.appIconView.layer.cornerRadius = iconSize * 0.22;
                vc.appIconView.alpha = 1.0;
            } else {
                vc.appIconView.alpha = 0.0;
            }
            [vc.windowWrapperView layoutIfNeeded];
            [vc.containerBlurView layoutIfNeeded];
            [vc syncSceneFrame];
        }];

        HFGoHomeWithoutAnimation();

        __weak typeof(self) weakSelf = self;
        __weak HyperFloatingWindow *weakWin = window;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            __strong HyperFloatingWindow *strongWin = weakWin;
            if (!strongSelf || !strongWin || strongWin.isHidden || strongWin.hyperVC.isExpandingToFullscreen) return;
            [strongWin.hyperVC switchToState:HyperFloatingStateExpanded animated:YES];
            [strongSelf _persistActiveWindowsState];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.38 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) innerSelf = weakSelf;
                __strong HyperFloatingWindow *innerWin = weakWin;
                if (!innerSelf || !innerWin) return;
                innerWin.hyperVC.isShrinkingFromFullscreen = NO;
                [innerSelf _refreshWindowLevels];
                if (!innerWin.isHidden && !innerWin.hyperVC.isExpandingToFullscreen) {
                    [innerSelf bringWindowToFront:innerWin];
                }
            });
        });

        [self _persistActiveWindowsState];
        return window;
    }

    // 统一复用深浅色自适应「半透明背景 + 居中图标」过渡：
    // - 仅点击侧边栏图标时（!useDropCenter）从图标精确位置飞出展开；
    // - 长按拖拽松手时（useDropCenter）直接原地承接预览卡片，不触发飞出动画、不二次跳变
    if (customIcon) {
        vc.appIconView.image = customIcon;
    }
    [UIView performWithoutAnimation:^{
        vc.windowWrapperView.transform = CGAffineTransformIdentity;
        if (useDropCenter && !CGRectIsEmpty(iconRect)) {
            vc.windowWrapperView.frame = iconRect;
            vc.windowWrapperView.alpha = 1.0;
            vc.containerBlurView.layer.cornerRadius = g_cornerRadius;
            vc.shellOutlineView.layer.cornerRadius = g_cornerRadius;
            CGFloat iconSize = 68.0;
            vc.appIconView.frame = CGRectMake((iconRect.size.width - iconSize) * 0.5,
                                              (iconRect.size.height - iconSize) * 0.5,
                                              iconSize, iconSize);
            vc.appIconView.layer.cornerRadius = iconSize * 0.22;
            vc.appIconView.alpha = (vc.hostedView == nil) ? 1.0 : 0.0;
        } else if (!CGRectIsEmpty(iconRect)) {
            CGFloat startW = MAX(68.0, iconRect.size.width * 1.55);
            CGFloat startH = startW * 1.28;
            CGRect startRect = CGRectMake(CGRectGetMidX(iconRect) - startW * 0.5,
                                          CGRectGetMidY(iconRect) - startH * 0.5,
                                          startW, startH);
            vc.windowWrapperView.frame = startRect;
            vc.windowWrapperView.alpha = 0.96;
            vc.containerBlurView.layer.cornerRadius = 22.0;
            vc.shellOutlineView.layer.cornerRadius = 22.0;
            CGFloat startIcon = MIN(48.0, startW - 16.0);
            vc.appIconView.frame = CGRectMake((startW - startIcon) * 0.5,
                                              (startH - startIcon) * 0.5,
                                              startIcon, startIcon);
            vc.appIconView.layer.cornerRadius = startIcon * 0.22;
            vc.appIconView.alpha = (vc.hostedView == nil) ? 1.0 : 0.0;
        } else {
            vc.windowWrapperView.frame = CGRectMake(CGRectGetMidX(expFrame) - 24.0,
                                                    CGRectGetMidY(expFrame) - 24.0,
                                                    48.0, 48.0);
            vc.windowWrapperView.alpha = 0.0;
            vc.appIconView.frame = CGRectMake(4.0, 4.0, 40.0, 40.0);
            vc.appIconView.layer.cornerRadius = 40.0 * 0.22;
            vc.appIconView.alpha = (vc.hostedView == nil) ? 1.0 : 0.0;
        }
        [vc.windowWrapperView layoutIfNeeded];
    }];

    [vc switchToState:HyperFloatingStateExpanded animated:YES];
    [self bringWindowToFront:window];
    [self _persistActiveWindowsState];
    return window;
}

- (HyperFloatingWindow *)showBlankTestWindow {
    // 若已有空白测试窗则直接复用
    for (HyperFloatingWindow *w in _windows) {
        if (!w.hyperVC.hostedBundleID.length) {
            [w showBlankTestWindow];
            [self bringWindowToFront:w];
            return w;
        }
    }
    HyperFloatingWindow *window = [self _createNewWindow];
    [window showBlankTestWindow];
    [self bringWindowToFront:window];
    return window;
}

- (void)removeWindow:(HyperFloatingWindow *)window {
    if (!window) return;
    if (![_windows containsObject:window]) {
        window.hidden = YES;
        return;
    }
    NSString *bid = window.hyperVC.hostedBundleID;
    if (bid.length > 0) {
        [g_floatingShowTimestamps removeObjectForKey:bid];
    }
    [window.hyperVC hostApplication:nil];
    window.hidden = YES;
    [window removeFromSuperview];
    [_windows removeObject:window];
    [self _refreshWindowLevels];
    [self _syncActiveCameraGrant];
    [self _persistActiveWindowsState];
}

- (void)bringWindowToFront:(HyperFloatingWindow *)window {
    if (!window || !_windows.count) return;
    if (window.hyperVC.isExpandingToFullscreen) return;
    if (_windows.lastObject != window) {
        [_windows removeObject:window];
        [_windows addObject:window];
        [self _refreshWindowLevels];
    }
    // 仅让最顶层的大窗持有键盘焦点断言，避免多窗互抢焦点
    for (HyperFloatingWindow *w in _windows) {
        BOOL isTopExpanded = (w == window && w.hyperVC.currentState == HyperFloatingStateExpanded && !w.isHidden);
        [w.hyperVC setWindowFocusedForAssertions:isTopExpanded];
    }
    [self _syncActiveCameraGrant];
    [self _persistActiveWindowsState];
}

- (CGFloat)resolveDockedYForWindow:(HyperFloatingWindow *)targetWindow proposedCenterY:(CGFloat)proposedY {
    CGFloat spacing = 58.0;
    CGFloat screenH = (targetWindow.bounds.size.height > 0.0) ? targetWindow.bounds.size.height : [UIScreen mainScreen].bounds.size.height;
    CGFloat screenW = (targetWindow.bounds.size.width > 0.0) ? targetWindow.bounds.size.width : [UIScreen mainScreen].bounds.size.width;
    BOOL isLandscape = (screenW > screenH);
    CGFloat minY = (isLandscape ? 12.0 : 54.0) + 26.0;
    CGFloat maxY = screenH - (isLandscape ? 12.0 : 45.0) - 26.0;

    NSMutableArray<NSNumber *> *occupiedY = [NSMutableArray array];
    for (HyperFloatingWindow *w in _windows) {
        if (w == targetWindow) continue;
        HyperFloatingState st = w.hyperVC.currentState;
        if (st == HyperFloatingStateDockedLeft || st == HyperFloatingStateDockedRight) {
            [occupiedY addObject:@(w.hyperVC.windowWrapperView.center.y)];
        }
    }

    CGFloat bestY = MAX(minY, MIN(proposedY, maxY));
    for (int iter = 0; iter < 10; iter++) {
        BOOL moved = NO;
        for (NSNumber *ny in occupiedY) {
            CGFloat oy = [ny doubleValue];
            CGFloat diff = bestY - oy;
            if (fabs(diff) < spacing) {
                bestY = (diff >= 0.0) ? (oy + spacing) : (oy - spacing);
                bestY = MAX(minY, MIN(bestY, maxY));
                moved = YES;
            }
        }
        if (!moved) break;
    }
    return bestY;
}

- (void)applyInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration force:(BOOL)force {
    _currentOrientation = orientation;
    for (HyperFloatingWindow *w in [_windows copy]) {
        if (!w || w.isHidden || w.hyperVC.isExpandingToFullscreen) continue;
        [w applyInterfaceOrientation:orientation duration:duration force:force];
    }
}

- (void)handleHostedScene:(id)scene didChangeOrientation:(UIInterfaceOrientation)orientation {
    if (!scene) return;
    for (HyperFloatingWindow *w in [_windows copy]) {
        if (!w || w.isHidden) continue;
        if (w.hyperVC.hostedFBScene == scene) {
            [w.hyperVC handleHostedSceneOrientationChanged:orientation];
            break;
        }
    }
}

- (void)handleHostedSceneDidInvalidate:(id)scene {
    if (!scene) return;
    for (HyperFloatingWindow *w in [_windows copy]) {
        if (!w || w.hyperVC.currentState == HyperFloatingStateHidden) continue;
        if (w.hyperVC.hostedFBScene == scene) {
            HFLog(@"Hosted scene %@ invalidated (app=%@) -> closing its floating window", scene, w.hyperVC.hostedBundleID);
            [w.hyperVC dismissWithShrinkAnimation];
            break;
        }
    }
}

- (void)hideAllForLockScreen {
    for (HyperFloatingWindow *w in [_windows copy]) {
        if ((!w.isHidden || w.hyperVC.hiddenForNotificationCenter || w.hyperVC.hiddenForControlCenter) && w.hyperVC.currentState != HyperFloatingStateHidden) {
            [w.hyperVC hideForLockScreen];
        }
    }
}

- (void)restoreAllAfterUnlock {
    for (HyperFloatingWindow *w in [_windows copy]) {
        if (w.hyperVC.hiddenForLockScreen && w.hyperVC.currentState != HyperFloatingStateHidden) {
            [w.hyperVC restoreAfterUnlock];
        }
    }
    [self _syncActiveCameraGrant];
}

- (void)hideAllForNotificationCenterAnimated:(BOOL)animated {
    for (HyperFloatingWindow *w in [_windows copy]) {
        if (!w.hyperVC.hiddenForLockScreen && !w.hyperVC.hiddenForNotificationCenter && w.hyperVC.currentState != HyperFloatingStateHidden) {
            [w.hyperVC hideForNotificationCenterAnimated:animated];
        }
    }
}

- (void)restoreAllAfterNotificationCenterAnimated:(BOOL)animated {
    for (HyperFloatingWindow *w in [_windows copy]) {
        if (w.hyperVC.hiddenForNotificationCenter && !w.hyperVC.hiddenForLockScreen && w.hyperVC.currentState != HyperFloatingStateHidden) {
            [w.hyperVC restoreAfterNotificationCenterAnimated:animated];
        }
    }
}

- (void)hideAllForControlCenterAnimated:(BOOL)animated {
    for (HyperFloatingWindow *w in [_windows copy]) {
        if (!w.hyperVC.hiddenForLockScreen && !w.hyperVC.hiddenForControlCenter && w.hyperVC.currentState != HyperFloatingStateHidden) {
            [w.hyperVC hideForControlCenterAnimated:animated];
        }
    }
}

- (void)restoreAllAfterControlCenterAnimated:(BOOL)animated {
    for (HyperFloatingWindow *w in [_windows copy]) {
        if (w.hyperVC.hiddenForControlCenter && !w.hyperVC.hiddenForLockScreen && w.hyperVC.currentState != HyperFloatingStateHidden) {
            [w.hyperVC restoreAfterControlCenterAnimated:animated];
        }
    }
}

- (void)refreshVisibleScenesAfterCoverSheetDismiss {
    for (HyperFloatingWindow *w in [_windows copy]) {
        if (!w.isHidden && !w.hyperVC.hiddenForLockScreen && w.hyperVC.currentState != HyperFloatingStateHidden) {
            [w.hyperVC refreshHostedSceneIfVisible];
        }
    }
}

- (void)handleFrontDisplayDidChangeToBundleID:(NSString *)bundleID {
    if (!bundleID.length) return;

    // 优先通知正在执行全屏展开无痕接管的窗口（其 hostedBundleID 在释放 Scene 后已清空）
    for (HyperFloatingWindow *w in [_windows copy]) {
        if (w.hyperVC.isExpandingToFullscreen &&
            [w.hyperVC.expandingFullscreenBundleID isEqualToString:bundleID]) {
            HFLog(@"[FullscreenExpand] frontDisplayDidChange confirmed %@ -> finishing handoff", bundleID);
            [w.hyperVC notifyFullscreenHandoffDidReachFront];
            return;
        }
    }

    HyperFloatingWindow *win = [self windowForBundleID:bundleID];
    if (!win || win.isHidden || win.hyperVC.isExpandingToFullscreen) return;

    NSNumber *ts = g_floatingShowTimestamps[bundleID];
    if (ts && (CACurrentMediaTime() - ts.doubleValue < 0.8)) {
        return;
    }

    HFLog(@"Hosted app %@ manually opened fullscreen -> closing its floating window", bundleID);
    [win.hyperVC dismissWithShrinkAnimation];
}

@end
