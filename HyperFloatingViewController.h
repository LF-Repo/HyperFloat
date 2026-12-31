#import <UIKit/UIKit.h>
#import "HyperFloatCommon.h"

@interface HyperFloatingViewController : UIViewController <UIGestureRecognizerDelegate>

@property (nonatomic, assign) HyperFloatingState currentState;
@property (nonatomic, assign) UIInterfaceOrientation hyperInterfaceOrientation;

// Visual container and gesture mask views (windowWrapperView holds the outline and blur views together)
@property (nonatomic, strong) UIView *windowWrapperView;
@property (nonatomic, strong) UIVisualEffectView *containerBlurView;
@property (nonatomic, strong) UIView *headerHandleBar;
@property (nonatomic, strong) UIView *contentView;
@property (nonatomic, strong) UIView *touchBlockerView;
@property (nonatomic, strong) UIImageView *appIconView;

// Scene hosting and rendering state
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
@property (nonatomic, copy) NSString *hostedLayerSignature;
@property (nonatomic, assign) BOOL layerRefreshPending;

// Saved mini / expanded frames
@property (nonatomic, assign) CGRect miniFrame;
@property (nonatomic, assign) CGRect expandedFrame;

// The 4 touch zone views of the expanded window (turn red when the overlay option is on)
@property (nonatomic, strong) UIView *topTouchOverlay;
@property (nonatomic, strong) UIView *bottomTouchOverlay;
@property (nonatomic, strong) UIView *bottomLeftCornerOverlay;
@property (nonatomic, strong) UIView *bottomRightCornerOverlay;
@property (nonatomic, strong) UIView *leftDragEdge;
@property (nonatomic, strong) UIView *rightDragEdge;

// Top pill menu (separate button sets and order for normal and compact windows)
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

// Bottom control bar and corner arc handles (expanded only; arcs hide after 4 seconds idle)
@property (nonatomic, strong) UIView *bottomHandleBar;
@property (nonatomic, strong) UIView *bottomLeftArcView;
@property (nonatomic, strong) UIView *bottomRightArcView;
@property (nonatomic, strong) CAShapeLayer *bottomLeftArcLayer;
@property (nonatomic, strong) CAShapeLayer *bottomRightArcLayer;

// Translucent white outline shown when docking is armed (fades after 4 seconds)
@property (nonatomic, strong) UIView *shellOutlineView;

// Whether this mini window came from the bottom swipe (first expand uses a fixed 0.70 width ratio)
@property (nonatomic, assign) BOOL useFixedExpandScaleFromBottomGesture;

// Hidden-for-lock-screen flag (restored and refreshed after unlock)
@property (nonatomic, assign) BOOL hiddenForLockScreen;

- (CGRect)hyperLogicalScreenBounds;
- (CGRect)hyperPhysicalScreenBounds;
- (UIInterfaceOrientation)hostedSceneInterfaceOrientation;
- (BOOL)isHostedSceneLandscape;
- (void)handleHostedSceneOrientationChanged:(UIInterfaceOrientation)orientation;
- (void)handleOrientationChange;

- (void)hostApplication:(id)app;
- (void)switchToState:(HyperFloatingState)state animated:(BOOL)animated;
- (void)setWindowFocusedForAssertions:(BOOL)focused;
- (void)syncSceneFrame;
- (void)wakeCornerArcs;
- (void)hidePillForBottomInteraction;
- (void)showShellOutlineForAutoHide;
- (void)dismissWithShrinkAnimation;
- (void)hideForLockScreen;
- (void)restoreAfterUnlock;
- (void)refreshHostedSceneIfVisible;

- (void)syncHostedSceneToDeviceOrientation;

@end
