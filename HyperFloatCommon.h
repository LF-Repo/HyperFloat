#import <UIKit/UIKit.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#include <roothide.h>

// ============================================================================
// 偏好设置与可开关调试日志（默认关闭，不写文件）
// 日志保存于越狱环境的 /var/mobile/Library/Logs/HyperFloat/hyperfloat.log
// 可在系统设置 -> HyperFloat 中随时开关、复制目录、复制内容或清理
// ============================================================================
extern BOOL g_debugLogEnabled;
extern BOOL g_showTouchZoneOverlay;
extern BOOL g_keyboardInWindowEnabled;
extern CGFloat g_topBarInnerHeight;
extern CGFloat g_topBarOuterHeight;
extern CGFloat g_cornerInnerSize;
extern CGFloat g_cornerOuterSize;
extern CGFloat g_bottomBarInnerHeight;
extern CGFloat g_bottomBarOuterHeight;
extern CGFloat g_bottomBarWidth;

static NSString *const kHFPrefsReloadedNotification = @"HFPreferencesDidReloadNotification";
static NSString *const kHFOpenTestWindowNotification = @"com.lf.hyperfloat/openTestWindow";

static inline NSString *HFPreferencesPath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/com.lf.hyperfloat.plist");
}

static inline NSString *HFLogDirectoryPath(void) {
    return jbroot(@"/var/mobile/Library/Logs/HyperFloat");
}

static inline NSString *HFLogFilePath(void) {
    return [HFLogDirectoryPath() stringByAppendingPathComponent:@"hyperfloat.log"];
}

static inline CGFloat HFPrefFloat(NSDictionary *prefs, NSString *key, CGFloat defaultVal, CGFloat minVal, CGFloat maxVal) {
    id val = prefs[key];
    if (!val || ![val respondsToSelector:@selector(doubleValue)]) return defaultVal;
    CGFloat f = (CGFloat)[val doubleValue];
    return MAX(minVal, MIN(f, maxVal));
}

static inline void HFReloadPreferences(void) {
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:HFPreferencesPath()];
    g_debugLogEnabled         = [prefs[@"debugLogEnabled"] boolValue];
    g_showTouchZoneOverlay    = [prefs[@"showTouchZoneOverlay"] boolValue];
    g_keyboardInWindowEnabled = [prefs[@"keyboardInWindowEnabled"] boolValue];
    g_topBarInnerHeight       = HFPrefFloat(prefs, @"topBarInnerHeight",    24.0,  0.0, 48.0);
    g_topBarOuterHeight    = HFPrefFloat(prefs, @"topBarOuterHeight",    14.0,  0.0, 40.0);
    g_cornerInnerSize      = HFPrefFloat(prefs, @"cornerInnerSize",      16.0,  0.0, 48.0);
    g_cornerOuterSize      = HFPrefFloat(prefs, @"cornerOuterSize",      24.0,  0.0, 44.0);
    g_bottomBarInnerHeight = HFPrefFloat(prefs, @"bottomBarInnerHeight", 20.0,  0.0, 48.0);
    g_bottomBarOuterHeight = HFPrefFloat(prefs, @"bottomBarOuterHeight", 18.0,  0.0, 40.0);
    g_bottomBarWidth       = HFPrefFloat(prefs, @"bottomBarWidth",       96.0, 56.0, 160.0);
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
    } @catch (__unused NSException *e) {
    }
}
#define HFLog(fmt, ...) do { if (g_debugLogEnabled) { HFLogImpl((fmt), ##__VA_ARGS__); } } while (0)

// ============================================================================
// 悬浮窗状态机（与原版 HyperFloat 1.0.5 保持 1:1 一致）
// ============================================================================
typedef NS_ENUM(NSInteger, HyperFloatingState) {
    HyperFloatingStateHidden      = 0, // 隐藏/关闭状态
    HyperFloatingStateMini        = 1, // 小窗预览态（110pt 宽，点击放大，拖动移动/贴边）
    HyperFloatingStateDockedLeft  = 2, // 左侧贴边图标态
    HyperFloatingStateDockedRight = 3, // 右侧贴边图标态
    HyperFloatingStateExpanded    = 4, // 大窗交互态（屏幕宽度 82%，可正常操作 App 与输入法）
};

// ============================================================================
// 全局共享状态（在 SpringBoard Hook 与 ViewController 之间同步当前托管的 App）
// ============================================================================
extern NSString *g_hostedBundleID;   // 当前小窗托管的 App BundleID（nil 表示无小窗）
extern pid_t g_hostedPid;            // 当前小窗托管的 App PID
extern id g_wakeAssertion;           // RunningBoard 保活断言（RBSAssertion）
extern CFTimeInterval g_floatingShowTimestamp; // 小窗最近一次拉起的时间戳（用于屏蔽初始 0.8s 过渡期）

// ============================================================================
// 私有 API 声明（SpringBoard / FrontBoard / RunningBoard / UIKit）
// 仅用于编译期类型检查，运行时均通过 NSClassFromString / respondsToSelector: 安全调用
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
- (void)setDisplayConfiguration:(id)config;
- (void)setCornerRadiusConfiguration:(id)config;
@end

@interface UIMutableApplicationSceneClientSettings : NSObject
@property (nonatomic, assign) UIInterfaceOrientation interfaceOrientation;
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
