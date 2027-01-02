#import <UIKit/UIKit.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <mach/mach.h>
#include <roothide.h>
#import "HFSettingsKeys.h"

// ============================================================================
// 偏好设置与可开关调试日志（默认关闭，不写文件）
// 日志保存于越狱环境的 /var/mobile/Library/Logs/HyperFloat/hyperfloat.log
// ============================================================================
extern BOOL g_singleWindowMode;
extern NSInteger g_maxWindows;
extern BOOL g_doubleTapMiniFullscreen;
extern CGFloat g_doubleTapMiniInterval;
extern BOOL g_switcherLongPressEnabled;
extern BOOL g_iconMenuEnabled;

typedef NS_ENUM(NSInteger, HFNotifHoldMode) {
    HFNotifHoldModeOff               = 0, // 关闭
    HFNotifHoldModeLongPressOnly     = 1, // 仅长按
    HFNotifHoldModeHoldPullRelease   = 2, // 长按并下拉松手打开
    HFNotifHoldModeHoldPullImmediate = 3, // 长按并下拉直接打开
    HFNotifHoldModeSwipeDownDirect   = 4, // 下滑直接打开（仅横幅通知）
};

extern BOOL g_notifMiniWindow;
extern BOOL g_notifBannerTapEnabled;
extern NSInteger g_notifBannerHoldMode;
extern BOOL g_notifNCTapEnabled;
extern NSInteger g_notifNCHoldMode;

extern CGFloat g_cornerRadius;
extern CGFloat g_miniWindowWidth;
extern CGFloat g_switcherIconScale;
extern BOOL g_blurBackgroundEnabled;
extern BOOL g_keepWindowInNC;
extern BOOL g_keepWindowInCC;
extern BOOL g_freeResizeEnabled;
extern BOOL g_keyboardInWindowEnabled;
extern BOOL g_keyboardForceStretchEnabled;
extern BOOL g_newSwipeUpCloseAnim;
extern BOOL g_fullscreenExpandAnim;
extern NSInteger g_sidebarAppearanceMode;    // 0=自动, 1=浅色, 2=深色
extern NSInteger g_windowMaskAppearanceMode; // 0=自动, 1=浅色, 2=深色

extern BOOL g_sidebarEnabled;
extern BOOL g_sidebarLockPosition;
extern CGFloat g_sidebarBarLength;
extern CGFloat g_sidebarBarAlpha;
extern CGFloat g_sidebarEdgeInset;
extern CGFloat g_sidebarVisibleCount;
extern BOOL g_sidebarIsRight;
extern CGFloat g_sidebarYRatio;
extern NSArray<NSString *> *g_sidebarApps;
extern NSDictionary<NSString *, NSString *> *g_sidebarCustomIcons;
extern BOOL g_sidebarCutoutShowOverlay;
extern BOOL g_sidebarCutoutAvoidBar;
extern BOOL g_sidebarCutoutAvoidPanel;
extern CGFloat g_sidebarCutoutTopOffset;
extern CGFloat g_sidebarCutoutLength;
extern CGFloat g_sidebarCutoutWidth;

extern BOOL g_sideDockingEnabled;
extern BOOL g_disableBottomBarQuickClose;
extern BOOL g_tapTopBarSideMini;
extern BOOL g_flingTopCornerMini;
extern BOOL g_longPressMenuEnabled;
extern BOOL g_gestureEnabled;
extern NSArray<NSString *> *g_pillButtonsNormal;
extern NSArray<NSString *> *g_pillButtonsCompact;

extern BOOL g_cameraBackgroundEnabled;
extern BOOL g_forceForegroundEnabled;
extern BOOL g_customSceneEnabled;

typedef NS_ENUM(NSInteger, HFTouchZoneMode) {
    HFTouchZoneModeLegacyAlpha = 0, // 旧版：微透明 alpha=0.01 防透传
    HFTouchZoneModeOpaqueHit   = 1, // 新版：无色差 hitTestsAsOpaque 防透传
};

extern BOOL g_debugLogEnabled;
extern NSInteger g_touchZoneMode;
extern BOOL g_showTouchZoneOverlay;
extern CGFloat g_topBarInnerHeight;
extern CGFloat g_topBarOuterHeight;
extern CGFloat g_topBarWidth;
extern CGFloat g_topDragBarInnerHeight;
extern CGFloat g_topDragBarOuterHeight;
extern CGFloat g_cornerInnerSize;
extern CGFloat g_cornerOuterSize;
extern CGFloat g_bottomBarInnerHeight;
extern CGFloat g_bottomBarOuterHeight;
extern CGFloat g_bottomBarWidth;

static NSString *const kHFPrefsReloadedNotification = @"HFPreferencesDidReloadNotification";
static NSString *const kHFOpenTestWindowNotification = HF_OPEN_TEST_WIN_NOTIFICATION;

static inline NSString *HFPreferencesPath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/com.lf.hyperfloat.plist");
}

static inline NSString *HFActiveWindowsStatePath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/com.lf.hyperfloat.active_windows.plist");
}

static inline NSString *HFSidebarCustomIconsDirectoryPath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/HyperFloatSidebarIcons");
}

// 统一的浮窗/拖拽过渡半透明毛玻璃材质（支持 自动 / 浅色 / 深色）
static inline UIBlurEffect *HFAdaptiveFloatingBlurEffect(void) {
    if (g_windowMaskAppearanceMode == 1) {
        return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialLight];
    }
    if (g_windowMaskAppearanceMode == 2) {
        return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark];
    }
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial];
}

static inline NSString *HFLogDirectoryPath(void) {
    return jbroot(@"/var/mobile/Library/Logs/HyperFloat");
}

static inline NSString *HFLogFilePath(void) {
    return [HFLogDirectoryPath() stringByAppendingPathComponent:@"hyperfloat.log"];
}

static inline BOOL HFPrefBool(NSDictionary *prefs, NSString *key, BOOL defaultVal) {
    id val = prefs[key];
    if (!val || ![val respondsToSelector:@selector(boolValue)]) return defaultVal;
    return [val boolValue];
}

static inline NSInteger HFPrefInt(NSDictionary *prefs, NSString *key, NSInteger defaultVal, NSInteger minVal, NSInteger maxVal) {
    id val = prefs[key];
    if (!val || ![val respondsToSelector:@selector(integerValue)]) return defaultVal;
    NSInteger v = [val integerValue];
    return MAX(minVal, MIN(v, maxVal));
}

static inline CGFloat HFPrefFloat(NSDictionary *prefs, NSString *key, CGFloat defaultVal, CGFloat minVal, CGFloat maxVal) {
    id val = prefs[key];
    if (!val || ![val respondsToSelector:@selector(doubleValue)]) return defaultVal;
    CGFloat f = (CGFloat)[val doubleValue];
    return MAX(minVal, MIN(f, maxVal));
}

static inline NSArray<NSString *> *HFPrefStringArray(NSDictionary *prefs, NSString *key, NSArray<NSString *> *defaultVal) {
    id val = prefs[key];
    if (![val isKindOfClass:[NSArray class]]) return defaultVal;
    NSMutableArray<NSString *> *filtered = [NSMutableArray array];
    for (id item in (NSArray *)val) {
        if ([item isKindOfClass:[NSString class]] && [(NSString *)item length] > 0) {
            [filtered addObject:item];
        }
    }
    return filtered;
}

static inline void HFReloadPreferences(void) {
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:HFPreferencesPath()];

    g_singleWindowMode          = HFPrefBool(prefs,  HF_KEY_SINGLE_WINDOW_MODE,  NO);
    g_maxWindows                = HFPrefInt(prefs,   HF_KEY_MAX_WINDOWS,         4,    1,    8);
    g_doubleTapMiniFullscreen   = HFPrefBool(prefs,  HF_KEY_DOUBLE_TAP_MINI_FULLSCREEN, YES);
    g_doubleTapMiniInterval     = HFPrefFloat(prefs, HF_KEY_DOUBLE_TAP_MINI_INTERVAL_MS, 200.0, 50.0, 500.0) / 1000.0;
    g_switcherLongPressEnabled  = HFPrefBool(prefs,  HF_KEY_SWITCHER_LONGPRESS,  YES);
    g_iconMenuEnabled           = HFPrefBool(prefs,  HF_KEY_ICON_MENU_ENABLED,   YES);

    g_notifMiniWindow           = HFPrefBool(prefs,  HF_KEY_NOTIF_MINI_WINDOW,      NO);
    g_notifBannerTapEnabled     = HFPrefBool(prefs,  HF_KEY_NOTIF_BANNER_TAP,       NO);
    g_notifBannerHoldMode       = HFPrefInt(prefs,   HF_KEY_NOTIF_BANNER_HOLD_MODE, HFNotifHoldModeHoldPullRelease, 0, 4);
    g_notifNCTapEnabled         = HFPrefBool(prefs,  HF_KEY_NOTIF_NC_TAP,           NO);
    g_notifNCHoldMode           = HFPrefInt(prefs,   HF_KEY_NOTIF_NC_HOLD_MODE,     HFNotifHoldModeHoldPullRelease, 0, 3);

    g_cornerRadius              = HFPrefFloat(prefs, HF_KEY_CORNER_RADIUS,       28.0, 0.0,  40.0);
    g_miniWindowWidth           = HFPrefFloat(prefs, HF_KEY_MINI_WINDOW_WIDTH,   110.0, 60.0, 200.0);
    g_switcherIconScale         = HFPrefFloat(prefs, HF_KEY_SWITCHER_ICON_SCALE, 100.0, 25.0, 200.0);
    g_blurBackgroundEnabled     = HFPrefBool(prefs,  HF_KEY_BLUR_BACKGROUND,     YES);
    g_keepWindowInNC            = HFPrefBool(prefs,  HF_KEY_KEEP_IN_NC,          YES);
    g_keepWindowInCC            = HFPrefBool(prefs,  HF_KEY_KEEP_IN_CC,          YES);
    g_freeResizeEnabled         = HFPrefBool(prefs,  HF_KEY_FREE_RESIZE,         YES);
    g_keyboardInWindowEnabled   = HFPrefBool(prefs,  HF_KEY_KEYBOARD_IN_WINDOW,  NO);
    g_keyboardForceStretchEnabled = g_keyboardInWindowEnabled ? NO : HFPrefBool(prefs, HF_KEY_KEYBOARD_FORCE_STRETCH, NO);
    g_newSwipeUpCloseAnim       = HFPrefBool(prefs,  HF_KEY_NEW_SWIPE_UP_CLOSE_ANIM, YES);
    g_fullscreenExpandAnim      = HFPrefBool(prefs,  HF_KEY_FULLSCREEN_EXPAND_ANIM,  YES);
    g_sidebarAppearanceMode     = HFPrefInt(prefs,   HF_KEY_SIDEBAR_APPEARANCE_MODE, 0, 0, 2);
    g_windowMaskAppearanceMode  = HFPrefInt(prefs,   HF_KEY_WINDOW_MASK_APPEARANCE_MODE, 0, 0, 2);

    g_sidebarEnabled            = HFPrefBool(prefs,  HF_KEY_SIDEBAR_ENABLED,       YES);
    g_sidebarLockPosition       = HFPrefBool(prefs,  HF_KEY_SIDEBAR_LOCK_POSITION, NO);
    g_sidebarBarLength          = HFPrefFloat(prefs, HF_KEY_SIDEBAR_BAR_LENGTH,    96.0, 40.0, 320.0);
    g_sidebarBarAlpha           = HFPrefFloat(prefs, HF_KEY_SIDEBAR_BAR_ALPHA,     0.22, 0.0,  1.0);
    g_sidebarEdgeInset          = HFPrefFloat(prefs, HF_KEY_SIDEBAR_EDGE_INSET,    2.0,  0.0,  16.0);
    g_sidebarVisibleCount       = HFPrefFloat(prefs, HF_KEY_SIDEBAR_VISIBLE_COUNT, 6.5,  2.0,  12.0);
    g_sidebarIsRight            = HFPrefBool(prefs,  HF_KEY_SIDEBAR_IS_RIGHT,      NO);
    g_sidebarYRatio             = HFPrefFloat(prefs, HF_KEY_SIDEBAR_Y_RATIO,       0.26, 0.10, 0.85);
    g_sidebarApps               = HFPrefStringArray(prefs, HF_KEY_SIDEBAR_APPS, @[]);
    id customIconsRaw           = prefs[HF_KEY_SIDEBAR_CUSTOM_ICONS];
    g_sidebarCustomIcons        = [customIconsRaw isKindOfClass:[NSDictionary class]] ? (NSDictionary *)customIconsRaw : @{};
    g_sidebarCutoutShowOverlay  = HFPrefBool(prefs,  HF_KEY_SIDEBAR_CUTOUT_SHOW_OVERLAY, NO);
    g_sidebarCutoutAvoidBar     = HFPrefBool(prefs,  HF_KEY_SIDEBAR_CUTOUT_AVOID_BAR,    NO);
    g_sidebarCutoutAvoidPanel   = HFPrefBool(prefs,  HF_KEY_SIDEBAR_CUTOUT_AVOID_PANEL,  NO);
    g_sidebarCutoutTopOffset    = HFPrefFloat(prefs, HF_KEY_SIDEBAR_CUTOUT_TOP_OFFSET,   11.0,  0.0,  120.0);
    g_sidebarCutoutLength       = HFPrefFloat(prefs, HF_KEY_SIDEBAR_CUTOUT_LENGTH,       126.0, 40.0, 320.0);
    g_sidebarCutoutWidth        = HFPrefFloat(prefs, HF_KEY_SIDEBAR_CUTOUT_WIDTH,        37.0,  10.0, 120.0);

    g_sideDockingEnabled        = HFPrefBool(prefs,  HF_KEY_SIDE_DOCKING,        YES);
    g_disableBottomBarQuickClose = HFPrefBool(prefs, HF_KEY_DISABLE_BOTTOM_BAR_QUICK_CLOSE, NO);
    g_tapTopBarSideMini         = HFPrefBool(prefs,  HF_KEY_TAP_TOP_BAR_SIDE_MINI,  NO);
    g_flingTopCornerMini        = HFPrefBool(prefs,  HF_KEY_FLING_TOP_CORNER_MINI,  NO);
    g_longPressMenuEnabled      = HFPrefBool(prefs,  HF_KEY_LONG_PRESS_MENU,     YES);
    g_gestureEnabled            = HFPrefBool(prefs,  HF_KEY_GESTURE_ENABLED,     YES);
    g_pillButtonsNormal         = HFPrefStringArray(prefs, HF_KEY_PILL_BUTTONS_NORMAL,  @[@"dock", @"mini", @"dismiss", @"close", @"fullscreen"]);
    g_pillButtonsCompact        = HFPrefStringArray(prefs, HF_KEY_PILL_BUTTONS_COMPACT, @[@"dock", @"mini", @"close"]);

    g_cameraBackgroundEnabled   = HFPrefBool(prefs,  HF_KEY_CAMERA_BACKGROUND,   YES);
    g_forceForegroundEnabled    = HFPrefBool(prefs,  HF_KEY_FORCE_FOREGROUND,    YES);
    g_customSceneEnabled        = HFPrefBool(prefs,  HF_KEY_CUSTOM_SCENE,        YES);

    g_debugLogEnabled           = HFPrefBool(prefs,  HF_KEY_DEBUG_LOG_ENABLED,   NO);
    g_touchZoneMode             = HFPrefInt(prefs,   HF_KEY_TOUCH_ZONE_MODE,     HFTouchZoneModeOpaqueHit, 0, 1);
    g_showTouchZoneOverlay      = HFPrefBool(prefs,  HF_KEY_SHOW_TOUCH_OVERLAY,  NO);
    g_topBarInnerHeight         = HFPrefFloat(prefs, HF_KEY_TOP_BAR_INNER,       24.0, 0.0,  48.0);
    g_topBarOuterHeight         = HFPrefFloat(prefs, HF_KEY_TOP_BAR_OUTER,       14.0, 0.0,  40.0);
    g_topBarWidth               = HFPrefFloat(prefs, HF_KEY_TOP_BAR_WIDTH,       88.0, 44.0, 180.0);
    g_topDragBarInnerHeight     = HFPrefFloat(prefs, HF_KEY_TOP_DRAG_INNER,      24.0, 0.0,  48.0);
    g_topDragBarOuterHeight     = HFPrefFloat(prefs, HF_KEY_TOP_DRAG_OUTER,      14.0, 0.0,  40.0);
    g_cornerInnerSize           = HFPrefFloat(prefs, HF_KEY_CORNER_INNER,        16.0, 0.0,  48.0);
    g_cornerOuterSize           = HFPrefFloat(prefs, HF_KEY_CORNER_OUTER,        24.0, 0.0,  44.0);
    g_bottomBarInnerHeight      = HFPrefFloat(prefs, HF_KEY_BOTTOM_BAR_INNER,    20.0, 0.0,  48.0);
    g_bottomBarOuterHeight      = HFPrefFloat(prefs, HF_KEY_BOTTOM_BAR_OUTER,    18.0, 0.0,  40.0);
    g_bottomBarWidth            = HFPrefFloat(prefs, HF_KEY_BOTTOM_BAR_WIDTH,    96.0, 56.0, 160.0);
}

static inline void HFLogImpl(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static inline void HFLogImpl(NSString *format, ...) {
    if (!g_debugLogEnabled) return;
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[HyperFloat] %@", msg);
    @try {
        @synchronized(@"HFLogLock") {
            static NSDateFormatter *fmt = nil;
            static dispatch_once_t onceToken;
            dispatch_once(&onceToken, ^{
                fmt = [[NSDateFormatter alloc] init];
                fmt.dateFormat = @"HH:mm:ss.SSS";
            });
            NSString *dir = HFLogDirectoryPath();
            NSFileManager *fm = [NSFileManager defaultManager];
            if (![fm fileExistsAtPath:dir]) {
                [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
            }
            NSString *line = [NSString stringWithFormat:@"%@ [HyperFloat] %@\n", [fmt stringFromDate:[NSDate date]], msg];
            NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
            NSString *logPath = HFLogFilePath();
            if ([fm fileExistsAtPath:logPath]) {
                NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:logPath];
                [fh seekToEndOfFile];
                [fh writeData:data];
                [fh closeFile];
            } else {
                [data writeToFile:logPath atomically:NO];
            }
        }
    } @catch (__unused NSException *e) {
    }
}
#define HFLog(fmt, ...) do { if (g_debugLogEnabled) { HFLogImpl((fmt), ##__VA_ARGS__); } } while (0)

// ============================================================================
// 悬浮窗状态机
// ============================================================================
typedef NS_ENUM(NSInteger, HyperFloatingState) {
    HyperFloatingStateHidden      = 0, // 隐藏/关闭状态
    HyperFloatingStateMini        = 1, // 小窗预览态（默认 110pt 宽，点击放大，拖动移动/贴边）
    HyperFloatingStateDockedLeft  = 2, // 左侧贴边图标态
    HyperFloatingStateDockedRight = 3, // 右侧贴边图标态
    HyperFloatingStateExpanded    = 4, // 大窗交互态（可正常操作 App 与输入法）
};

// ============================================================================
// 全局多窗共享状态（SpringBoard Hooks 与多窗口管理器之间同步所有托管 App）
// ============================================================================
extern NSMutableSet<NSString *> *g_hostedBundleIDs;
extern NSMutableDictionary<NSString *, NSNumber *> *g_hostedPids;
extern NSMutableDictionary<NSString *, id> *g_wakeAssertions;
extern NSMutableDictionary<NSString *, NSNumber *> *g_floatingShowTimestamps;
extern UIInterfaceOrientation g_hfActiveOrientation;

#ifdef __cplusplus
extern "C" {
#endif
void HFArmSuppressLaunchAnimationForBundleID(NSString *bundleID, NSTimeInterval duration);
void HFClearSuppressLaunchAnimation(void);
BOOL HFHasPendingFullscreenExpandHandoff(void);
void HFLaunchAppFullscreenWithoutAnimation(NSString *bundleID);
void HFGoHomeWithoutAnimation(void);
BOOL HFIsMainWorkspaceTransactionBusy(void);
void HFWaitForMainWorkspaceIdleThen(NSTimeInterval maxWait, dispatch_block_t block);
CFTimeInterval HFLastCornerGestureReleaseTimestamp(void);
#ifdef __cplusplus
}
#endif

static inline BOOL HFIsBundleIDHosted(NSString *bundleID) {
    if (!g_forceForegroundEnabled || !bundleID.length || !g_hostedBundleIDs.count) return NO;
    return [g_hostedBundleIDs containsObject:bundleID];
}

static inline BOOL HFIsSceneIdentifierHosted(NSString *identifier) {
    if (!g_forceForegroundEnabled || !identifier.length || !g_hostedBundleIDs.count) return NO;
    for (NSString *bid in [g_hostedBundleIDs copy]) {
        if ([identifier containsString:bid]) return YES;
    }
    return NO;
}

static inline BOOL HFIsPidHosted(pid_t pid) {
    if (!g_forceForegroundEnabled || pid <= 0 || !g_hostedPids.count) return NO;
    NSNumber *target = @(pid);
    for (NSNumber *p in [g_hostedPids.allValues copy]) {
        if ([p isEqualToNumber:target]) return YES;
    }
    return NO;
}

static inline CGFloat HFDeviceDisplayCornerRadius(void) {
    static CGFloat cached = -1.0;
    if (cached >= 0.0) return cached;
    CGFloat radius = 0.0;
    @try {
        id val = [[UIScreen mainScreen] valueForKey:@"_displayCornerRadius"];
        if ([val respondsToSelector:@selector(doubleValue)]) {
            CGFloat r = (CGFloat)[val doubleValue];
            if (r > 0.0 && r < 100.0) {
                radius = r;
            }
        }
    } @catch (__unused NSException *e) {}
    cached = radius;
    return cached;
}

static inline BOOL HFIsBundleIDFrontmostFullscreen(NSString *bundleID) {
    if (!bundleID.length) return NO;
    UIApplication *sharedApp = [UIApplication sharedApplication];
    SEL frontSel = NSSelectorFromString(@"_accessibilityFrontMostApplication");
    if (![sharedApp respondsToSelector:frontSel]) return NO;
    id frontApp = ((id (*)(id, SEL))objc_msgSend)(sharedApp, frontSel);
    SEL bidSel = NSSelectorFromString(@"bundleIdentifier");
    if (!frontApp || ![frontApp respondsToSelector:bidSel]) return NO;
    NSString *frontBid = ((NSString *(*)(id, SEL))objc_msgSend)(frontApp, bidSel);
    return ([frontBid isKindOfClass:[NSString class]] && [frontBid isEqualToString:bundleID]);
}

// ============================================================================
// 私有 API 声明（SpringBoard / FrontBoard / RunningBoard / UIKit）
// ============================================================================

@interface UIImage (HyperFloatPrivate)
+ (UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier format:(int)format scale:(CGFloat)scale;
@end

@interface UIApplication (HyperFloatPrivate)
- (id)_accessibilityFrontMostApplication;
- (BOOL)launchApplicationWithIdentifier:(NSString *)identifier suspended:(BOOL)suspended;
@end

@interface NSObject (HyperFloatLockPrivate)
- (BOOL)isUILocked;
- (BOOL)isPresented;
@end

@interface UIScreen (HyperFloatPrivate)
- (id)displayConfiguration;
@end

@interface UIScene (HyperFloatPrivate)
- (id)_FBSScene;
- (void)_prepareForResume;
- (void)_readySceneForConnection;
- (void)_setBackgrounded:(BOOL)backgrounded;
- (void)_setSuspended:(BOOL)suspended;
@end

@interface UIWindowScene (HyperFloatPrivate)
+ (UIWindowScene *)_hypercc_hyperSceneIfExists;
- (void)_hypercc_hijackWindowIfNeeded;
@end

@interface UIWindow (HyperFloatPrivate)
- (void)_hypercc_tryAttachToHyperScene;
@end

@interface FBSOrientationUpdate : NSObject
@property (nonatomic, readonly) NSInteger orientation;
@property (nonatomic, readonly) double duration;
@end

@interface FBSOrientationObserver : NSObject
- (NSInteger)activeInterfaceOrientation;
- (void)setHandler:(void (^)(FBSOrientationUpdate *update))handler;
- (void)invalidate;
@end

@interface UIMutableApplicationSceneSettings : NSObject
@property (nonatomic, assign) BOOL canShowAlerts;
@property (nonatomic, assign) CGRect frame;
@property (nonatomic, assign) UIInterfaceOrientation interfaceOrientation;
@property (nonatomic, assign) CGFloat level;
@property (nonatomic, assign) BOOL statusBarDisabled;
@property (nonatomic, assign) BOOL foreground;
@property (nonatomic, assign) BOOL backgrounded;
@property (nonatomic, assign) BOOL suspended;
@property (nonatomic, assign) BOOL occluded;
@property (nonatomic, assign) NSUInteger deactivationReasons;
- (id)displayConfiguration;
- (void)setDisplayConfiguration:(id)config;
- (void)setCornerRadiusConfiguration:(id)config;
@end

@interface FBDisplayManager : NSObject
+ (id)mainConfiguration;
@end

// 判断 FBSSettings / FBSSceneSettings 实例是否可安全写入：
// iOS 17 重构了 FrontBoardServices 的 FBSSettings，不可变实例也会响应 setForeground: 等 setter，
// 直接调用会在 -[FBSSettings _setValue:forSetting:] 内触发 SIGTRAP 导致 SpringBoard 进入安全模式。
static inline BOOL HFIsMutableSceneSettings(id settings) {
    if (!settings) return NO;
    if ([settings respondsToSelector:@selector(_isMutable)]) {
        return ((BOOL (*)(id, SEL))objc_msgSend)(settings, @selector(_isMutable));
    }
    Class mutSceneCls = NSClassFromString(@"FBSMutableSceneSettings");
    if (mutSceneCls && [settings isKindOfClass:mutSceneCls]) return YES;
    Class mutBaseCls = NSClassFromString(@"FBSMutableSettings");
    if (mutBaseCls && [settings isKindOfClass:mutBaseCls]) return YES;
    Class uiMutCls = NSClassFromString(@"UIMutableApplicationSceneSettings");
    if (uiMutCls && [settings isKindOfClass:uiMutCls]) return YES;
    return NO;
}

// 冷启动自然 FBScene 首帧兜底补全：
// 当 App 通过 suspended 启动 + _createSceneIfNeeded 创建自然 Scene（未经过 SBMainWorkspace 全屏布局事务）时，
// 其初始 UIMutableApplicationSceneSettings 可能存在 frame=CGRectZero、interfaceOrientation=0 或缺少 displayConfiguration，
// 在强行 foreground=YES 唤醒首帧时会触发老旧 App（如 CocoaTop）布局计算下溢闪退。
// 仅在字段缺失/非法时补齐合法默认值，绝不覆盖已有合法几何与横屏方向。
static inline void HFSanitizeHostedSceneSettings(id rawSettings, NSString *sceneIdent) {
    if (!rawSettings || !HFIsMutableSceneSettings(rawSettings)) return;
    UIMutableApplicationSceneSettings *settings = (UIMutableApplicationSceneSettings *)rawSettings;
    BOOL patched = NO;

    if ([settings respondsToSelector:@selector(displayConfiguration)] &&
        [settings respondsToSelector:@selector(setDisplayConfiguration:)]) {
        id curDisplay = [settings displayConfiguration];
        if (!curDisplay) {
            id mainConfig = nil;
            Class dmCls = NSClassFromString(@"FBDisplayManager");
            if (dmCls && [dmCls respondsToSelector:@selector(mainConfiguration)]) {
                mainConfig = [dmCls mainConfiguration];
            }
            if (!mainConfig && [[UIScreen mainScreen] respondsToSelector:@selector(displayConfiguration)]) {
                mainConfig = [[UIScreen mainScreen] displayConfiguration];
            }
            if (mainConfig) {
                [settings setDisplayConfiguration:mainConfig];
                patched = YES;
                HFLog(@"[SceneSanitize] %@ patched nil displayConfiguration", sceneIdent ?: @"unknown");
            }
        }
    }

    if ([settings respondsToSelector:@selector(frame)] &&
        [settings respondsToSelector:@selector(setFrame:)]) {
        CGRect curFrame = settings.frame;
        BOOL invalidFrame = CGRectIsNull(curFrame) || CGRectIsInfinite(curFrame) || CGRectIsEmpty(curFrame) ||
                            curFrame.size.width < 100.0 || curFrame.size.height < 100.0;
        if (invalidFrame) {
            CGRect screenBounds = [UIScreen mainScreen].bounds;
            CGFloat shortSide = MIN(CGRectGetWidth(screenBounds), CGRectGetHeight(screenBounds));
            CGFloat longSide  = MAX(CGRectGetWidth(screenBounds), CGRectGetHeight(screenBounds));
            if (shortSide > 100.0 && longSide > 100.0) {
                CGRect validFrame = CGRectMake(0.0, 0.0, shortSide, longSide);
                settings.frame = validFrame;
                patched = YES;
                HFLog(@"[SceneSanitize] %@ patched invalid frame %@ -> %@",
                      sceneIdent ?: @"unknown", NSStringFromCGRect(curFrame), NSStringFromCGRect(validFrame));
            }
        }
    }

    if ([settings respondsToSelector:@selector(interfaceOrientation)] &&
        [settings respondsToSelector:@selector(setInterfaceOrientation:)]) {
        UIInterfaceOrientation curOri = settings.interfaceOrientation;
        if (curOri < UIInterfaceOrientationPortrait || curOri > UIInterfaceOrientationLandscapeLeft) {
            settings.interfaceOrientation = UIInterfaceOrientationPortrait;
            patched = YES;
            HFLog(@"[SceneSanitize] %@ patched invalid interfaceOrientation %ld -> 1",
                  sceneIdent ?: @"unknown", (long)curOri);
        }
    }

    if (patched && [settings respondsToSelector:@selector(level)] && [settings respondsToSelector:@selector(setLevel:)]) {
        if (settings.level <= 0.0) {
            settings.level = 1.0;
        }
    }
}

static inline void HFApplyHostedMutableSceneSettings(id mutableSettings, NSString *sceneIdent) {
    if (!mutableSettings || !HFIsMutableSceneSettings(mutableSettings)) return;
    HFSanitizeHostedSceneSettings(mutableSettings, sceneIdent);
    UIMutableApplicationSceneSettings *settings = (UIMutableApplicationSceneSettings *)mutableSettings;
    if ([settings respondsToSelector:@selector(setBackgrounded:)]) settings.backgrounded = NO;
    if ([settings respondsToSelector:@selector(setSuspended:)]) settings.suspended = NO;
    if ([settings respondsToSelector:@selector(setForeground:)]) settings.foreground = YES;
    if ([settings respondsToSelector:@selector(setOccluded:)]) settings.occluded = NO;
    if ([settings respondsToSelector:@selector(setDeactivationReasons:)]) settings.deactivationReasons = 0;
}

static inline id HFPrepareHostedSceneSettingsForUpdate(id settings, NSString *sceneIdent) {
    if (!settings) return nil;
    if (HFIsMutableSceneSettings(settings)) {
        HFApplyHostedMutableSceneSettings(settings, sceneIdent);
        return settings;
    }
    if ([settings respondsToSelector:@selector(mutableCopy)]) {
        id mutableSettings = [settings mutableCopy];
        if (mutableSettings && HFIsMutableSceneSettings(mutableSettings)) {
            HFApplyHostedMutableSceneSettings(mutableSettings, sceneIdent);
            return [mutableSettings respondsToSelector:@selector(copy)] ? [mutableSettings copy] : mutableSettings;
        }
    }
    return settings;
}

@interface UIMutableApplicationSceneClientSettings : NSObject
@property (nonatomic, assign) UIInterfaceOrientation interfaceOrientation;
@property (nonatomic, assign) UIInterfaceOrientationMask supportedInterfaceOrientations;
@property (nonatomic, assign) UIStatusBarStyle statusBarStyle;
@property (nonatomic, assign) BOOL backgrounded;
@property (nonatomic, assign) BOOL suspended;
@end

@interface BSCornerRadiusConfiguration : NSObject
- (instancetype)initWithTopLeft:(CGFloat)tl bottomLeft:(CGFloat)bl bottomRight:(CGFloat)br topRight:(CGFloat)tr;
@end

@interface FBSSceneIdentity : NSObject
+ (instancetype)identityForIdentifier:(NSString *)identifier;
@end

@interface FBSSceneClientIdentity : NSObject
+ (instancetype)identityForProcessIdentity:(id)processIdentity;
@end

@interface UIApplicationSceneSpecification : NSObject
+ (instancetype)specification;
@end

@interface FBSMutableSceneDefinition : NSObject
+ (instancetype)definition;
@property (nonatomic, strong) id identity;
@property (nonatomic, strong) id clientIdentity;
@property (nonatomic, strong) id specification;
@end

@interface FBSMutableSceneParameters : NSObject
+ (instancetype)parametersForSpecification:(id)specification;
@property (nonatomic, strong) id settings;
@property (nonatomic, strong) id clientSettings;
@end

@interface FBScene : NSObject
@property (nonatomic, readonly, copy) NSString *identifier;
- (id)settings;
- (id)clientSettings;
- (BOOL)isValid;
- (BOOL)isActive;
- (BOOL)isForeground;
- (BOOL)isBackgrounded;
- (BOOL)isSuspended;
- (id)uiPresentationManager;
- (void)updateSettingsWithBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block;
- (void)updateSettings:(id)settings withTransitionContext:(id)context completion:(id)completion;
@end

@interface FBSceneManager : NSObject
+ (instancetype)sharedInstance;
- (void)enumerateScenesWithBlock:(void (^)(FBScene *scene))block;
- (FBScene *)createSceneWithDefinition:(id)definition initialParameters:(id)parameters;
- (void)destroyScene:(NSString *)sceneID withTransitionContext:(id)context;
@end

@interface FBProcessManager : NSObject
+ (instancetype)sharedInstance;
- (id)registerProcessForAuditToken:(audit_token_t)auditToken;
@end

@interface FBProcess : NSObject
- (NSString *)bundleIdentifier;
- (BOOL)isForeground;
- (BOOL)isRunning;
@end

@interface FBProcessState : NSObject
- (int)taskState;
- (pid_t)pid;
@end

@interface SBHomeGesturePanGestureRecognizer : UIPanGestureRecognizer
@end

@interface SBIconView : UIView
- (NSString *)applicationBundleIdentifier;
- (NSString *)applicationBundleIdentifierForShortcuts;
@end

@interface SBApplication : NSObject
- (NSString *)bundleIdentifier;
- (pid_t)pid;
- (id)processState;
- (id)mainSceneHandle;
- (FBScene *)mainScene;
- (BOOL)isForeground;
- (BOOL)_isForeground;
@end

@interface SBApplicationSceneHandle : NSObject
- (SBApplication *)application;
- (FBScene *)scene;
- (BOOL)isEffectivelyForeground;
- (BOOL)isVisible;
- (BOOL)isForeground;
@end

@interface _UIScenePresenter : NSObject
@property (nonatomic, readonly) UIView *presentationView;
- (void)modifyPresentationContext:(void (^)(id context))block;
- (void)activate;
- (void)deactivate;
- (void)invalidate;
@end

@interface _UIScenePresentationManager : NSObject
- (_UIScenePresenter *)createPresenterWithIdentifier:(NSString *)identifier;
@end

@interface RBSProcessIdentity : NSObject
+ (instancetype)identityForEmbeddedApplicationIdentifier:(NSString *)bundleID;
@end

@interface RBSProcessPredicate : NSObject
+ (instancetype)predicateMatchingIdentity:(id)identity;
+ (instancetype)predicateMatchingExtensionPoint:(NSString *)extensionPoint;
@end

@interface RBSProcessStateDescriptor : NSObject
+ (instancetype)descriptor;
@end

@interface RBSProcessState : NSObject
+ (NSArray *)statesForPredicate:(id)predicate withDescriptor:(id)descriptor error:(NSError **)error;
- (id)process;
- (unsigned char)taskState;
@end

@interface RBSProcessHandle : NSObject
+ (instancetype)handleForPredicate:(id)predicate error:(NSError **)error;
- (pid_t)pid;
- (audit_token_t)auditToken;
@end

@interface RBSTarget : NSObject
+ (instancetype)targetWithPid:(pid_t)pid;
@end

@interface RBSLegacyAttribute : NSObject
+ (instancetype)attributeWithReason:(NSUInteger)reason flags:(NSUInteger)flags;
@end

@interface RBSDomainAttribute : NSObject
+ (instancetype)attributeWithDomain:(NSString *)domain name:(NSString *)name;
@end

@interface RBSAssertion : NSObject
- (instancetype)initWithExplanation:(NSString *)explanation target:(id)target attributes:(NSArray *)attributes;
- (BOOL)acquireWithError:(NSError **)error;
- (void)invalidate;
@end
