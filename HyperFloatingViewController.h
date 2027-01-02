#import <UIKit/UIKit.h>
#import "HyperFloatCommon.h"

@interface HyperFloatingViewController : UIViewController <UIGestureRecognizerDelegate>

@property (nonatomic, assign) HyperFloatingState currentState;
@property (nonatomic, assign) UIInterfaceOrientation hyperInterfaceOrientation;

// 视觉容器与手势遮罩视图（windowWrapperView 同时包裹 shellOutlineView 与 containerBlurView，确保 PP 壳永不错位残留）
@property (nonatomic, strong) UIView *windowWrapperView;
@property (nonatomic, strong) UIVisualEffectView *containerBlurView;
@property (nonatomic, strong) UIView *headerHandleBar;
@property (nonatomic, strong) UIView *contentView;
@property (nonatomic, strong) UIView *touchBlockerView;
@property (nonatomic, strong) UIImageView *appIconView;

// Scene 托管与渲染状态
@property (nonatomic, copy) NSString *hostedBundleID;
@property (nonatomic, strong) FBScene *hostedFBScene;
@property (nonatomic, assign) BOOL isCustomScene;
@property (nonatomic, copy) NSString *sceneID;
@property (nonatomic, assign) pid_t hostedPid;
@property (nonatomic, strong) UIView *hostedView;
@property (nonatomic, strong) UIView *fullscreenKeyboardContainer;
@property (nonatomic, strong) NSMutableArray *foregroundAssertions;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSMutableArray *> *keyboardExtensionAssertions;
@property (nonatomic, assign) BOOL hasActiveKeyboardLayer;
@property (nonatomic, assign) NSInteger retryCount;
@property (nonatomic, assign) NSInteger presenterRetryCount;
@property (nonatomic, strong) _UIScenePresenter *scenePresenter;
@property (nonatomic, assign) BOOL isPresenterFallback;
@property (nonatomic, strong) id observedLayerManager;

// 小窗 / 大窗尺寸记录
@property (nonatomic, assign) CGRect miniFrame;
@property (nonatomic, assign) CGRect expandedFrame;

// 大窗 4 个真实触控热区视图（挂载于 windowWrapperView 上，开启红框时直接将它们自身染红，100% 所见即所得）
@property (nonatomic, strong) UIView *topTouchOverlay;
@property (nonatomic, strong) UIView *topLeftDragOverlay;
@property (nonatomic, strong) UIView *topRightDragOverlay;
@property (nonatomic, strong) UIView *bottomTouchOverlay;
@property (nonatomic, strong) UIView *bottomLeftCornerOverlay;
@property (nonatomic, strong) UIView *bottomRightCornerOverlay;
@property (nonatomic, strong) UIView *leftDragEdge;
@property (nonatomic, strong) UIView *rightDragEdge;
@property (nonatomic, readonly) UIControl *miniDoubleTapOverlay;

// 顶部小胶囊菜单（支持默认/较小窗口两档自定义按钮与顺序）
@property (nonatomic, strong) UIView *pillDismissOverlay;
@property (nonatomic, strong) UIView *pillContainer;
@property (nonatomic, strong) UIVisualEffectView *pillBlurView;
@property (nonatomic, strong) UIStackView *pillStackView;
@property (nonatomic, strong) UIButton *pillDockBtn;
@property (nonatomic, strong) UIButton *pillMiniBtn;
@property (nonatomic, strong) UIButton *pillDismissBtn;
@property (nonatomic, strong) UIButton *pillCloseOnlyBtn;
@property (nonatomic, strong) UIButton *pillFullscreenBtn;
@property (nonatomic, assign) BOOL isPillVisible;

// 底部小米风格控制条与左右圆弧缩放手柄（仅大窗态显示，底角白线 4 秒无操作自动隐藏）
@property (nonatomic, strong) UIView *bottomHandleBar;
@property (nonatomic, strong) UIView *bottomLeftArcView;
@property (nonatomic, strong) UIView *bottomRightArcView;
@property (nonatomic, strong) CAShapeLayer *bottomLeftArcLayer;
@property (nonatomic, strong) CAShapeLayer *bottomRightArcLayer;

// 挂起触发时的外圈半透明白边轮廓（类半透明 PP 手机壳质感，挂起后延长显示 4 秒渐隐）
@property (nonatomic, strong) UIView *shellOutlineView;

// 标记本次是否由“底部上滑”进入迷你小窗（首次点开放大时使用固定 0.70 屏宽比例）
@property (nonatomic, assign) BOOL useFixedExpandScaleFromBottomGesture;

// 锁屏自动隐藏标记（息屏/锁屏隐藏，解锁后自动恢复显示并刷新 Scene）
@property (nonatomic, assign) BOOL hiddenForLockScreen;
// 通知中心自动隐藏标记（下拉通知中心渐变隐藏，收起后渐变恢复）
@property (nonatomic, assign) BOOL hiddenForNotificationCenter;
// 控制中心自动隐藏标记（下拉控制中心渐变隐藏，收起后渐变恢复）
@property (nonatomic, assign) BOOL hiddenForControlCenter;
// 正在执行小窗展开全屏自定义动画与无痕接管
@property (nonatomic, assign) BOOL isExpandingToFullscreen;
@property (nonatomic, copy) NSString *expandingFullscreenBundleID;
// 正在执行全屏收缩至小窗自定义动画（期间降级至状态栏与侧边栏之下）
@property (nonatomic, assign) BOOL isShrinkingFromFullscreen;

- (CGRect)hyperLogicalScreenBounds;
- (CGRect)hyperPhysicalScreenBounds;
- (UIInterfaceOrientation)hostedSceneInterfaceOrientation;
- (BOOL)isHostedSceneLandscape;
- (void)handleHostedSceneOrientationChanged:(UIInterfaceOrientation)orientation;
- (void)handleOrientationChange;

- (void)hostApplication:(id)app;
- (BOOL)fetchHostViewImmediatelyIfReady;
- (void)switchToState:(HyperFloatingState)state animated:(BOOL)animated;
- (void)setWindowFocusedForAssertions:(BOOL)focused;
- (void)syncSceneFrame;
- (void)wakeCornerArcs;
- (void)hidePillForBottomInteraction;
- (void)showShellOutlineForAutoHide;
- (void)dismissWithShrinkAnimation;
- (void)hideForLockScreen;
- (void)restoreAfterUnlock;
- (void)hideForNotificationCenterAnimated:(BOOL)animated;
- (void)restoreAfterNotificationCenterAnimated:(BOOL)animated;
- (void)hideForControlCenterAnimated:(BOOL)animated;
- (void)restoreAfterControlCenterAnimated:(BOOL)animated;
- (void)refreshHostedSceneIfVisible;
- (void)notifyFullscreenHandoffDidReachFront;

@end
