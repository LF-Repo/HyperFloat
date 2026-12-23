#import "HyperFloatingWindow.h"
#import "HyperFloatingViewController.h"
#import "HyperFloatCommon.h"

@implementation HyperFloatingWindow

+ (instancetype)sharedInstance {
    static HyperFloatingWindow *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[HyperFloatingWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        // 层级高于状态栏 500，保证悬浮窗始终浮在普通 App 之上
        instance.windowLevel = UIWindowLevelStatusBar + 500.0;
        instance.backgroundColor = [UIColor clearColor];
        instance.hidden = YES;
        instance.opaque = NO;
        instance.rootViewController = [[HyperFloatingViewController alloc] init];
        HFLog(@"HyperFloatingWindow sharedInstance created (level=%.1f)", instance.windowLevel);
    });
    return instance;
}

/**
 * 触摸穿透核心逻辑：
 * - 当点击点落在 containerBlurView 区域内时，由悬浮窗接管事件（确保小窗内可操作/拖动）；
 * - 当点击点落在小窗外部的透明背景区域时，返回 nil 将触摸透传给下层 SpringBoard / 底层 App。
 */
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hitView = [super hitTest:point withEvent:event];
    HyperFloatingViewController *vc = (HyperFloatingViewController *)self.rootViewController;

    if (vc && !self.isHidden && self.alpha > 0.01) {
        if (vc.currentState == HyperFloatingStateExpanded && !vc.isPillVisible) {
            // 对 4 个真实触控热区视图做精确命中检测：左右底角使用弧形带 pointInside:（非正方形）
            if (!vc.bottomLeftCornerOverlay.hidden) {
                CGPoint ptLeft = [vc.bottomLeftCornerOverlay convertPoint:point fromView:self];
                if ([vc.bottomLeftCornerOverlay pointInside:ptLeft withEvent:event]) {
                    [vc wakeCornerArcs];
                    return vc.bottomLeftCornerOverlay;
                }
            }
            if (!vc.bottomRightCornerOverlay.hidden) {
                CGPoint ptRight = [vc.bottomRightCornerOverlay convertPoint:point fromView:self];
                if ([vc.bottomRightCornerOverlay pointInside:ptRight withEvent:event]) {
                    [vc wakeCornerArcs];
                    return vc.bottomRightCornerOverlay;
                }
            }
            CGPoint ptInWrapper = [vc.windowWrapperView convertPoint:point fromView:self];
            if (!vc.bottomTouchOverlay.hidden && CGRectContainsPoint(vc.bottomTouchOverlay.frame, ptInWrapper)) {
                return vc.bottomTouchOverlay;
            }
            if (!vc.topTouchOverlay.hidden && CGRectContainsPoint(vc.topTouchOverlay.frame, ptInWrapper)) {
                return vc.topTouchOverlay;
            }
        }

        if (CGRectContainsPoint(vc.windowWrapperView.frame, point)) {
            if (!hitView || hitView == self || hitView == self.rootViewController.view) {
                return self.rootViewController.view;
            }
            return hitView;
        }
    }

    if (hitView == self.rootViewController.view || hitView == self) {
        return nil;
    }
    return hitView;
}

/**
 * 绑定前台激活的 UIWindowScene 并以小窗模式展示指定 App（默认固定在左上角或右上角）
 */
- (void)showWithApp:(id)app isLeft:(BOOL)isLeft {
    CGFloat screenW = [UIScreen mainScreen].bounds.size.width;
    CGPoint defaultPt = CGPointMake(isLeft ? 67.0 : (screenW - 67.0), 140.0);
    [self showWithApp:app atPoint:defaultPt isLeft:isLeft];
}

/**
 * 绑定前台激活的 UIWindowScene 并在指定手指松手位置弹出小窗
 */
- (void)showWithApp:(id)app atPoint:(CGPoint)point isLeft:(BOOL)isLeft {
    HFLog(@"showWithApp: %@ atPoint:(%.1f, %.1f) isLeft:%d",
          [app respondsToSelector:@selector(bundleIdentifier)] ? [app bundleIdentifier] : app,
          point.x, point.y, isLeft);

    // 绑定到当前处于 ForegroundActive 状态的 UIWindowScene（iOS 15+ 必须绑定 scene 才能正常显示窗口）
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] && scene.activationState == UISceneActivationStateForegroundActive) {
            self.windowScene = (UIWindowScene *)scene;
            break;
        }
    }

    HyperFloatingViewController *vc = (HyperFloatingViewController *)self.rootViewController;
    self.hidden = NO;
    self.alpha = 1.0;

    // 以手指松手位置为中心定位小窗，并约束在安全屏幕范围内（避免位置随机偏移或越界）
    CGFloat screenW = [UIScreen mainScreen].bounds.size.width;
    CGFloat screenH = [UIScreen mainScreen].bounds.size.height;
    CGRect mini = vc.miniFrame;
    CGFloat targetX = point.x - mini.size.width * 0.5;
    CGFloat targetY = point.y - mini.size.height * 0.35;
    mini.origin.x = MAX(12.0, MIN(targetX, screenW - mini.size.width - 12.0));
    mini.origin.y = MAX(54.0, MIN(targetY, screenH - mini.size.height - 45.0));
    vc.miniFrame = mini;

    g_floatingShowTimestamp = CACurrentMediaTime();

    // 从手指松手点弹出，视觉上更贴合松手出现的手感
    vc.windowWrapperView.transform = CGAffineTransformIdentity;
    vc.windowWrapperView.frame = CGRectMake(point.x - 16.0, point.y - 16.0, 32.0, 32.0);
    vc.windowWrapperView.alpha = 0.0;

    [vc hostApplication:app];
    // 仅从底部上滑进入迷你小窗时标记：首次点击放大使用固定 0.70 屏宽比例（小米截图实测比例）
    vc.useFixedExpandScaleFromBottomGesture = YES;
    [vc switchToState:HyperFloatingStateMini animated:YES];
    // 底部上滑进入迷你小窗时同步亮起半透明 PP 壳白边，延长显示 4 秒后渐隐
    [vc showShellOutlineForAutoHide];
}

/**
 * 拉起一个真实可交互的空白测试小窗（用于在设置页实时调节并测试 1:1 触控红框热区）
 */
- (void)showBlankTestWindow {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] && scene.activationState == UISceneActivationStateForegroundActive) {
            self.windowScene = (UIWindowScene *)scene;
            break;
        }
    }

    HyperFloatingViewController *vc = (HyperFloatingViewController *)self.rootViewController;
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
