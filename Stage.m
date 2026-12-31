#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Private SpringBoard / FrontBoard / RunningBoard interfaces used here
@interface HSMSettings : NSObject
- (CGRect)frame;
- (void)setFrame:(CGRect)frame;
- (NSInteger)interfaceOrientation;
- (void)setInterfaceOrientation:(NSInteger)orientation;
- (void)setForeground:(BOOL)foreground;
- (BOOL)isForeground;
@end
@interface HSMPresenter : NSObject
- (UIView *)presentationView;
- (void)activate;
- (void)invalidate;
@end
@interface HSMPresentationManager : NSObject
- (HSMPresenter *)createPresenterWithIdentifier:(NSString *)identifier;
@end
@interface HSMLayerHost : UIView
- (instancetype)initWithSceneLayer:(id)layer;
- (instancetype)initWithKeyboardLayer:(id)layer owningScene:(id)scene;
@end
@interface FBScene : NSObject
- (NSString *)identifier;
- (HSMSettings *)settings;
- (void)updateSettingsWithBlock:(void (^)(HSMSettings *settings))block;
- (HSMPresentationManager *)uiPresentationManager;
@end
@interface FBSceneManager : NSObject
+ (instancetype)sharedInstance;
- (void)enumerateScenesWithBlock:(void (^)(FBScene *scene))block;
@end
@interface HSMProcessState : NSObject
- (int)pid;
@end
@interface SBApplication : NSObject
- (NSString *)bundleIdentifier;
- (HSMProcessState *)processState;
- (NSString *)displayName;
- (id)mainSceneHandle;
@end
@interface UIApplication (HSM)
- (SBApplication *)_accessibilityFrontMostApplication;
- (NSInteger)activeInterfaceOrientation;
- (void)_simulateHomeButtonPress;
- (BOOL)launchApplicationWithIdentifier:(NSString *)identifier suspended:(BOOL)suspended;
@end
@interface SBApplicationController : NSObject
+ (instancetype)sharedInstance;
- (SBApplication *)applicationWithBundleIdentifier:(NSString *)identifier;
@end
@interface RBSTarget : NSObject
+ (instancetype)targetWithPid:(int)pid;
@end
@interface RBSDomainAttribute : NSObject
+ (instancetype)attributeWithDomain:(NSString *)domain name:(NSString *)name;
@end
@interface RBSAssertion : NSObject
- (instancetype)initWithExplanation:(NSString *)explanation target:(RBSTarget *)target attributes:(NSArray *)attributes;
- (BOOL)acquireWithError:(NSError **)error;
- (void)invalidate;
@end

static void HSMLog(NSString *text) {
    NSString *path = @"/var/mobile/Documents/stage.log";
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], text];
    NSFileHandle *file = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!file) {
        [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    [file seekToEndOfFile];
    [file writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [file closeFile];
}

static const CGFloat HSMBar = 32.0;
static CFStringRef const HSMDomain = CFSTR("com.stageproto.prefs");

// Settings page and Control Centre toggle write these
static double HSMPref(NSString *key, double fallback) {
    CFPreferencesAppSynchronize(HSMDomain);
    id value = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, HSMDomain));
    return [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : fallback;
}

// Same transition as the Home gesture
static void HSMGoHome(void) {
    Class workspaceClass = NSClassFromString(@"SBMainWorkspace");
    Class homeClass = NSClassFromString(@"SBHomeScreenEntity");
    id workspace = [workspaceClass respondsToSelector:@selector(sharedInstance)]
        ? ((id (*)(id, SEL))objc_msgSend)(workspaceClass, @selector(sharedInstance)) : nil;
    SEL request = NSSelectorFromString(@"requestTransitionWithOptions:builder:validator:");
    BOOL done = NO;
    if (homeClass && [workspace respondsToSelector:request]) {
        id home = [homeClass new];
        void (^builder)(id) = ^(id transition) {
            SEL modify = NSSelectorFromString(@"modifyApplicationContext:");
            if (![transition respondsToSelector:modify]) return;
            void (^change)(id) = ^(id context) {
                SEL activate = NSSelectorFromString(@"setActivatingEntity:");
                if ([context respondsToSelector:activate]) ((void (*)(id, SEL, id))objc_msgSend)(context, activate, home);
            };
            ((void (*)(id, SEL, id))objc_msgSend)(transition, modify, change);
        };
        BOOL (^validator)(id) = ^BOOL(id transition) { return YES; };
        done = ((BOOL (*)(id, SEL, NSUInteger, id, id))objc_msgSend)(workspace, request, 0, builder, validator);
    }
    HSMLog([NSString stringWithFormat:@"home transition ok=%d", done]);
    if (!done && [[UIApplication sharedApplication] respondsToSelector:@selector(_simulateHomeButtonPress)]) {
        [[UIApplication sharedApplication] _simulateHomeButtonPress];
    }
}

// Touches outside our views fall through to SpringBoard
@interface HSMWindow : UIWindow
@end
@implementation HSMWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self || hit == self.rootViewController.view) ? nil : hit;
}
@end

// Full-screen keyboard holder: only the lower part takes touches, so windows above it stay usable
@interface HSMKeyboardView : UIView
@end
@implementation HSMKeyboardView
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return self.subviews.count > 0 && point.y > self.bounds.size.height * 0.45;
}
@end

static NSArray *HSMLayers(FBScene *scene, id *manager) {
    id layerManager = nil;
    id raw = nil;
    @try {
        layerManager = [(NSObject *)scene valueForKey:@"layerManager"];
        raw = [layerManager valueForKey:@"layers"];
    } @catch (NSException *e) { HSMLog(e.reason ?: @"layer error"); }
    if (manager) *manager = layerManager;
    if ([raw isKindOfClass:[NSArray class]]) return raw;
    if ([raw isKindOfClass:[NSSet class]]) return [(NSSet *)raw allObjects];
    if ([raw isKindOfClass:[NSOrderedSet class]]) return [(NSOrderedSet *)raw array];
    return @[];
}

static NSString *HSMSignature(NSArray *layers) {
    NSMutableString *out = [NSMutableString string];
    for (id layer in layers) {
        NSString *d = [layer description];
        [out appendString:[d stringByReplacingOccurrencesOfString:@"FBSceneLayer: 0x[0-9a-fA-F]+" withString:@"L"
                                                          options:NSRegularExpressionSearch
                                                            range:NSMakeRange(0, d.length)]];
    }
    return out;
}

// The one spring used for every movement
static void HSMAnimate(void (^changes)(void), void (^done)(BOOL finished)) {
    [UIView animateWithDuration:0.38 delay:0 usingSpringWithDamping:0.86 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:changes completion:done];
}

// One windowed app
@interface HSMApp : NSObject
@property (nonatomic, strong) FBScene *scene;
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UIView *content;
@property (nonatomic, strong) UIView *handle;
@property (nonatomic, strong) UIView *cover;
@property (nonatomic, strong) HSMKeyboardView *keyboard;
@property (nonatomic, strong) RBSAssertion *assertion;
@property (nonatomic, strong) id layerManager;
@property (nonatomic, copy) NSString *signature;
@property (nonatomic, assign) CGRect originalFrame;
@property (nonatomic, assign) CGRect sceneFrame;
@property (nonatomic, assign) CGRect startFrame;
@property (nonatomic, assign) CGRect restoreFrame;
@property (nonatomic, assign) BOOL swapAxes;
@property (nonatomic, assign) BOOL minimized;
@property (nonatomic, assign) BOOL refreshPending;
@property (nonatomic, assign) BOOL closed;
@property (nonatomic, assign) BOOL ready;
@property (nonatomic, assign) NSInteger orientation;
@property (nonatomic, copy) NSString *name;
@end

@implementation HSMApp

// The keyboard layer is drawn in the panel's portrait coordinates, so turn it to match the screen
- (void)placeKeyboard:(UIView *)host {
    id<UICoordinateSpace> panel = [UIScreen mainScreen].fixedCoordinateSpace;
    CGPoint a = [self.keyboard convertPoint:CGPointZero fromCoordinateSpace:panel];
    CGPoint b = [self.keyboard convertPoint:CGPointMake(100, 0) fromCoordinateSpace:panel];
    CGFloat angle = atan2(b.y - a.y, b.x - a.x);
    if (fabs(angle) < 0.1) {
        NSInteger o = [[UIApplication sharedApplication] activeInterfaceOrientation];
        angle = (o == UIInterfaceOrientationLandscapeLeft) ? M_PI_2 : -M_PI_2;
    }
    if (HSMPref(@"flipKeyboard", 0) > 0) angle += M_PI;
    CGRect fixed = panel.bounds;
    host.bounds = CGRectMake(0, 0, MIN(fixed.size.width, fixed.size.height), MAX(fixed.size.width, fixed.size.height));
    host.center = CGPointMake(CGRectGetMidX(self.keyboard.bounds), CGRectGetMidY(self.keyboard.bounds));
    host.transform = CGAffineTransformMakeRotation(angle);
    HSMLog([NSString stringWithFormat:@"keyboard angle %.2f", angle]);
}

// Window layers go into the card, keyboard layers go onto the full screen
- (void)rebuild {
    if (self.closed) return;
    id manager = nil;
    NSArray *layers = HSMLayers(self.scene, &manager);
    if (manager && !self.layerManager) {
        self.layerManager = manager;
        [manager addObserver:self forKeyPath:@"layers" options:0 context:NULL];
    }
    NSString *signature = HSMSignature(layers);
    if ([signature isEqualToString:self.signature]) return;
    self.signature = signature;

    NSArray *stale = [self.content.subviews arrayByAddingObjectsFromArray:self.keyboard.subviews];
    for (id layer in layers) {
        BOOL isKeyboard = [[layer description] containsString:@"type: keyboard"];
        Class cls = NSClassFromString(isKeyboard ? @"_UIKeyboardLayerHostView" : @"_UIContextLayerHostView");
        HSMLayerHost *host = nil;
        @try {
            if (isKeyboard && [cls instancesRespondToSelector:@selector(initWithKeyboardLayer:owningScene:)]) {
                host = [[cls alloc] initWithKeyboardLayer:layer owningScene:self.scene];
            } else if ([cls instancesRespondToSelector:@selector(initWithSceneLayer:)]) {
                host = [[cls alloc] initWithSceneLayer:layer];
            }
        } @catch (NSException *e) { HSMLog(e.reason ?: @"host error"); }
        HSMLog([NSString stringWithFormat:@"layer %@ host=%@", [layer description], NSStringFromClass([host class])]);
        if (!host) continue;
        UIView *parent = isKeyboard ? (UIView *)self.keyboard : self.content;
        [parent addSubview:host];
        if (isKeyboard) {
            [self placeKeyboard:host];
        } else {
            host.frame = parent.bounds;
            host.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        }
    }
    [stale makeObjectsPerformSelector:@selector(removeFromSuperview)];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.refreshPending) return;
        self.refreshPending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            self.refreshPending = NO;
            [self rebuild];
        });
    });
}

- (void)pushSettings {
    CGRect frame = self.sceneFrame;
    NSInteger orientation = self.orientation;
    [self.scene updateSettingsWithBlock:^(HSMSettings *settings) {
        [settings setInterfaceOrientation:orientation];
        [settings setForeground:YES];
        [settings setFrame:frame];
    }];
}

// Gives the app a new real size, so that it lays itself out again
- (void)applySize {
    CGSize size = self.content.bounds.size;
    self.sceneFrame = CGRectMake(0, 0, self.swapAxes ? size.height : size.width, self.swapAxes ? size.width : size.height);
    [self pushSettings];
    for (UIView *view in self.content.subviews) {
        view.transform = CGAffineTransformIdentity;
        view.frame = self.content.bounds;
    }
}

- (void)closeInBackground:(BOOL)background {
    self.closed = YES;
    [self.layerManager removeObserver:self forKeyPath:@"layers"];
    self.layerManager = nil;
    FBScene *scene = self.scene;
    RBSAssertion *assertion = self.assertion;
    UIView *card = self.card;
    CGRect frame = self.originalFrame;
    card.userInteractionEnabled = NO;
    [self.keyboard removeFromSuperview];
    HSMAnimate(^{
        card.alpha = 0;
        card.transform = CGAffineTransformScale(card.transform, 0.85, 0.85);
    }, ^(BOOL finished) {
        [scene updateSettingsWithBlock:^(HSMSettings *settings) {
            [settings setFrame:frame];
            if (background) [settings setForeground:NO];
        }];
        [assertion invalidate];
        [card removeFromSuperview];
    });
}

@end

@interface HSMController : NSObject <UIScrollViewDelegate>
@property (nonatomic, strong) HSMWindow *window;
@property (nonatomic, strong) NSMutableArray<HSMApp *> *apps;
@property (nonatomic, strong) UIButton *button;
@property (nonatomic, strong) UIView *tab;
@property (nonatomic, strong) UIView *edge;
@property (nonatomic, strong) UIScrollView *strip;
@property (nonatomic, assign) BOOL thumbnailsHidden;
@property (nonatomic, copy) NSString *lastFront;
@property (nonatomic, copy) NSString *pendingFront;
@property (nonatomic, assign) CFAbsoluteTime busyUntil;
@property (nonatomic, weak) HSMApp *active;
@property (nonatomic, copy) NSString *launching;
@property (nonatomic, strong) UIView *corner;
@property (nonatomic, strong) UIView *outline;
@property (nonatomic, strong) UIView *topStrip;
@property (nonatomic, strong) UIView *menu;
@property (nonatomic, strong) UIView *tiles;
- (BOOL)interceptLaunch:(NSString *)bundleID;
@end

@implementation HSMController

+ (instancetype)shared {
    static HSMController *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [HSMController new]; });
    return shared;
}

- (void)install {
    self.apps = [NSMutableArray array];
    self.window = [[HSMWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] && ((UIWindowScene *)scene).screen == [UIScreen mainScreen]) {
            self.window.windowScene = (UIWindowScene *)scene;
            break;
        }
    }
    self.window.windowLevel = UIWindowLevelStatusBar + 400.0;
    self.window.rootViewController = [UIViewController new];
    self.window.hidden = NO;

    UIView *root = self.window.rootViewController.view;
    CGRect screen = [UIScreen mainScreen].bounds;
    CGFloat width = MAX(screen.size.width, screen.size.height), height = MIN(screen.size.width, screen.size.height);

    self.button = [UIButton buttonWithType:UIButtonTypeSystem];
    self.button.frame = CGRectMake(width - 72, height / 2.0 - 22, 44, 44);
    self.button.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.75];
    self.button.layer.cornerRadius = 22;
    self.button.tintColor = [UIColor whiteColor];
    self.button.hidden = YES;
    [self.button setTitle:@"\u25A3" forState:UIControlStateNormal];
    [self.button addTarget:self action:@selector(openFrontApp) forControlEvents:UIControlEventTouchUpInside];

    self.tab = [[UIView alloc] initWithFrame:CGRectMake(width - 18, height / 2.0 - 40, 18, 80)];
    UIView *pill = [[UIView alloc] initWithFrame:CGRectMake(9, 16, 5, 48)];
    pill.backgroundColor = [UIColor colorWithWhite:0.6 alpha:0.8];
    pill.layer.cornerRadius = 2.5;
    [self.tab addSubview:pill];
    [self.tab addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showButton)]];

    self.edge = [[UIView alloc] initWithFrame:CGRectMake(0, 60, 14, height - 120)];
    self.edge.hidden = YES;
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(edgeHeld:)];
    hold.minimumPressDuration = 0.3;
    hold.allowableMovement = 2000;
    [self.edge addGestureRecognizer:hold];

    [root addSubview:self.tab];
    [root addSubview:self.button];
    [root addSubview:self.edge];

    self.strip = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 24, 116, height - 24)];
    self.strip.delegate = self;
    self.strip.clipsToBounds = NO;
    self.strip.showsVerticalScrollIndicator = YES;
    self.strip.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    self.strip.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.strip.hidden = YES;
    [root addSubview:self.strip];

    self.corner = [[UIView alloc] initWithFrame:CGRectMake(width - 34, height - 34, 34, 34)];
    UILabel *grip = [[UILabel alloc] initWithFrame:self.corner.bounds];
    grip.text = @"\u25E2";
    grip.font = [UIFont systemFontOfSize:26];
    grip.textAlignment = NSTextAlignmentCenter;
    grip.textColor = [UIColor colorWithWhite:0.5 alpha:0.9];
    [self.corner addSubview:grip];
    [self.corner addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(cornerDrag:)]];
    self.corner.hidden = YES;
    [root addSubview:self.corner];

    self.topStrip = [[UIView alloc] initWithFrame:CGRectMake(width / 2.0 - 150, 0, 300, 16)];
    UILongPressGestureRecognizer *top = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(topHeld:)];
    top.minimumPressDuration = 0.3;
    top.allowableMovement = 2000;
    [self.topStrip addGestureRecognizer:top];
    [root addSubview:self.topStrip];
    [UIDevice currentDevice].batteryMonitoringEnabled = YES;
    [self orient];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(rotated)
                                                 name:UIDeviceOrientationDidChangeNotification object:nil];
    [[UIDevice currentDevice] beginGeneratingDeviceOrientationNotifications];
    [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(tick) userInfo:nil repeats:YES];
}

- (void)rotated {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self orient];
    });
}

// SpringBoard already rotates its windows; only turn ours if the screen is still portrait
- (void)orient {
    CGRect b = [UIScreen mainScreen].bounds;
    BOOL portrait = b.size.width < b.size.height;
    self.window.transform = CGAffineTransformIdentity;
    self.window.bounds = CGRectMake(0, 0, MAX(b.size.width, b.size.height), MIN(b.size.width, b.size.height));
    self.window.center = CGPointMake(b.size.width / 2.0, b.size.height / 2.0);
    if (portrait) self.window.transform = CGAffineTransformMakeRotation(M_PI_2);
    self.window.rootViewController.view.frame = self.window.bounds;
    HSMLog([NSString stringWithFormat:@"screen %@", NSStringFromCGRect(b)]);
}

- (void)showButton {
    if (self.button.hidden) {
        self.button.alpha = 0;
        self.button.transform = CGAffineTransformMakeTranslation(50, 0);
    }
    self.button.hidden = NO;
    HSMAnimate(^{
        self.button.alpha = 1;
        self.button.transform = CGAffineTransformIdentity;
    }, nil);
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideButton) object:nil];
    [self performSelector:@selector(hideButton) withObject:nil afterDelay:HSMPref(@"hideDelay", 4)];
}

- (void)hideButton {
    HSMAnimate(^{
        self.button.alpha = 0;
        self.button.transform = CGAffineTransformMakeTranslation(50, 0);
    }, ^(BOOL finished) {
        if (self.button.alpha == 0) self.button.hidden = YES;
    });
}

- (void)openFrontApp {
    [self hideButton];
    NSString *bundleID = [[[UIApplication sharedApplication] _accessibilityFrontMostApplication] bundleIdentifier];
    if (bundleID) [self openBundle:bundleID goHome:YES frame:CGRectZero];
}

- (SBApplication *)application:(NSString *)bundleID {
    id controller = [NSClassFromString(@"SBApplicationController") sharedInstance];
    return [controller applicationWithBundleIdentifier:bundleID];
}

- (HSMApp *)itemFor:(NSString *)bundleID {
    for (HSMApp *item in self.apps) if ([item.bundleID isEqualToString:bundleID]) return item;
    return nil;
}

- (FBScene *)sceneFor:(NSString *)bundleID {
    __block FBScene *found = nil;
    NSString *wanted = [bundleID stringByAppendingString:@"-"];
    id manager = [NSClassFromString(@"FBSceneManager") sharedInstance];
    [manager enumerateScenesWithBlock:^(FBScene *scene) {
        if (!found && [[scene identifier] containsString:wanted]) found = scene;
    }];
    return found;
}

- (void)openBundle:(NSString *)bundleID goHome:(BOOL)goHome frame:(CGRect)frame {
    HSMApp *existing = [self itemFor:bundleID];
    if (existing) {
        [self restoreItem:existing];
        [self raise:existing];
        return;
    }
    if (self.launching) return;
    self.launching = bundleID;
    self.busyUntil = CFAbsoluteTimeGetCurrent() + 6.0;
    if (goHome) HSMGoHome();
    if (![[[self application:bundleID] processState] pid]) {
        [[UIApplication sharedApplication] launchApplicationWithIdentifier:bundleID suspended:YES];
    }
    [self waitFor:bundleID frame:frame attempt:0];
}

// A cold app needs a moment before it has a process and a scene
- (void)waitFor:(NSString *)bundleID frame:(CGRect)frame attempt:(int)attempt {
    SBApplication *app = [self application:bundleID];
    int pid = [[app processState] pid];
    FBScene *scene = [self sceneFor:bundleID];
    if (scene && pid > 0 && attempt >= 3) {
        [self attach:bundleID scene:scene pid:pid frame:frame];
        return;
    }
    if (attempt >= 30) {
        HSMLog([NSString stringWithFormat:@"launch timed out %@", bundleID]);
        self.launching = nil;
        self.busyUntil = CFAbsoluteTimeGetCurrent() + 1.0;
        self.lastFront = bundleID;
        [[UIApplication sharedApplication] launchApplicationWithIdentifier:bundleID suspended:NO];
        return;
    }
    if (attempt == 3 || attempt == 10) {
        id handle = [app respondsToSelector:@selector(mainSceneHandle)] ? [app mainSceneHandle] : nil;
        for (NSString *name in @[@"_createSceneIfNeeded", @"_activateSceneIfNeeded"]) {
            SEL sel = NSSelectorFromString(name);
            if ([handle respondsToSelector:sel]) ((void (*)(id, SEL))objc_msgSend)(handle, sel);
        }
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self waitFor:bundleID frame:frame attempt:attempt + 1];
    });
}

- (void)attach:(NSString *)bundleID scene:(FBScene *)scene pid:(int)pid frame:(CGRect)frame {
    HSMApp *item = [HSMApp new];
    item.scene = scene;
    item.bundleID = bundleID;
    item.name = [[self application:bundleID] displayName] ?: bundleID;
    item.originalFrame = [[scene settings] frame];
    if (CGRectIsEmpty(item.originalFrame)) item.originalFrame = [UIScreen mainScreen].fixedCoordinateSpace.bounds;
    NSInteger now = [[UIApplication sharedApplication] activeInterfaceOrientation];
    item.orientation = UIInterfaceOrientationIsLandscape((UIInterfaceOrientation)now) ? now : UIInterfaceOrientationLandscapeRight;
    item.swapAxes = item.originalFrame.size.width < item.originalFrame.size.height;
    HSMLog([NSString stringWithFormat:@"open %@ frame=%@", bundleID, NSStringFromCGRect(item.originalFrame)]);

    id target = [NSClassFromString(@"RBSTarget") targetWithPid:pid];
    id attribute = [NSClassFromString(@"RBSDomainAttribute") attributeWithDomain:@"com.apple.frontboard"
                                                                            name:@"Workspace-ForegroundFocal"];
    if (target && attribute) {
        item.assertion = [[NSClassFromString(@"RBSAssertion") alloc] initWithExplanation:@"StageProto"
                                                                                 target:target
                                                                             attributes:@[attribute]];
        NSError *error = nil;
        if (![item.assertion acquireWithError:&error]) HSMLog([error description] ?: @"assertion failed");
    }

    [self buildCard:item];
    item.card.alpha = 0;
    [self.apps addObject:item];
    if (!CGRectIsEmpty(frame)) [self layout:item frame:frame];
    else if (HSMPref(@"mode", 0) > 1) [self layout:item frame:[self tileFrame:7]];
    [self raise:item];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.launching = nil;
        self.busyUntil = CFAbsoluteTimeGetCurrent() + 0.5;
        if (item.closed) return;
        [item applySize];
        [item rebuild];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (item.closed) return;
            item.ready = YES;
            [UIView animateWithDuration:0.2 animations:^{ item.card.alpha = 1; }];
        });
    });
}

// Returns YES when the tap was turned into a window
- (BOOL)interceptLaunch:(NSString *)bundleID {
    if (HSMPref(@"mode", 0) < 1 || !bundleID) return NO;
    NSString *front = [[[UIApplication sharedApplication] _accessibilityFrontMostApplication] bundleIdentifier];
    if ([front isEqualToString:bundleID]) return NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self openBundle:bundleID goHome:(front != nil) frame:CGRectZero];
    });
    return YES;
}

// Tiles: 0 left, 1 right, 2 top left, 3 top right, 4 bottom left, 5 bottom right, 6 full, 7 centre
- (CGRect)tileFrame:(NSInteger)tile {
    CGSize s = self.window.bounds.size;
    CGFloat top = 24, w = s.width / 2.0, h = s.height - top, half = h / 2.0;
    switch (tile) {
        case 0: return CGRectMake(0, top, w, h);
        case 1: return CGRectMake(w, top, w, h);
        case 2: return CGRectMake(0, top, w, half);
        case 3: return CGRectMake(w, top, w, half);
        case 4: return CGRectMake(0, top + half, w, half);
        case 5: return CGRectMake(w, top + half, w, half);
        case 6: return CGRectMake(0, top, s.width, h);
        default: return CGRectMake((s.width - 760) / 2.0, (s.height - 560) / 2.0, 760, 560);
    }
}

// Places a card and its contents; applySize afterwards makes the app lay out again
- (void)layout:(HSMApp *)item frame:(CGRect)f {
    item.card.frame = f;
    item.content.frame = CGRectMake(0, HSMBar, f.size.width, f.size.height - HSMBar);
    item.handle.frame = CGRectMake(f.size.width - 36, f.size.height - 36, 36, 36);
}

// Drag the corner of a full screen app to turn it into a window
- (void)cornerDrag:(UIPanGestureRecognizer *)pan {
    UIView *root = self.window.rootViewController.view;
    CGPoint p = [pan locationInView:root];
    CGSize s = root.bounds.size;
    CGFloat w = MAX(320, MIN(p.x, s.width - 40)), h = MAX(240, MIN(p.y, s.height - 40));
    CGRect f = CGRectMake((s.width - w) / 2.0, (s.height - h) / 2.0, w, h);
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.outline = [[UIView alloc] initWithFrame:f];
        self.outline.layer.borderWidth = 3;
        self.outline.layer.borderColor = [UIColor systemBlueColor].CGColor;
        self.outline.layer.cornerRadius = 12;
        [root addSubview:self.outline];
    }
    self.outline.frame = f;
    if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        [self.outline removeFromSuperview];
        NSString *bundleID = [[[UIApplication sharedApplication] _accessibilityFrontMostApplication] bundleIdentifier];
        if (pan.state == UIGestureRecognizerStateEnded && bundleID) [self openBundle:bundleID goHome:YES frame:f];
    }
}

// Menu bar: app name, tile button, battery
- (void)topHeld:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan) return;
    [self hideMenu];
    UIView *root = self.window.rootViewController.view;
    CGFloat x = root.bounds.size.width / 2.0 - 210;
    self.menu = [[UIView alloc] initWithFrame:CGRectMake(x, 6, 420, 40)];
    self.menu.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.92];
    self.menu.layer.cornerRadius = 20;

    UILabel *name = [[UILabel alloc] initWithFrame:CGRectMake(18, 0, 180, 40)];
    SBApplication *front = [[UIApplication sharedApplication] _accessibilityFrontMostApplication];
    name.text = [front displayName] ?: (self.active.name ?: @"Home");
    name.textColor = [UIColor whiteColor];
    name.font = [UIFont boldSystemFontOfSize:15];
    [self.menu addSubview:name];

    UIButton *tile = [UIButton buttonWithType:UIButtonTypeSystem];
    tile.frame = CGRectMake(200, 0, 80, 40);
    tile.tintColor = [UIColor whiteColor];
    [tile setTitle:@"\u25A6 Tile" forState:UIControlStateNormal];
    [tile addTarget:self action:@selector(toggleTiles) forControlEvents:UIControlEventTouchUpInside];
    [self.menu addSubview:tile];

    UILabel *battery = [[UILabel alloc] initWithFrame:CGRectMake(300, 0, 102, 40)];
    float level = [UIDevice currentDevice].batteryLevel;
    BOOL charging = [UIDevice currentDevice].batteryState == UIDeviceBatteryStateCharging;
    battery.text = level < 0 ? @"--" : [NSString stringWithFormat:@"%@%.0f%% \U0001F50B", charging ? @"\u26A1 " : @"", level * 100];
    battery.textColor = [UIColor whiteColor];
    battery.textAlignment = NSTextAlignmentRight;
    battery.font = [UIFont systemFontOfSize:14];
    [self.menu addSubview:battery];

    [root addSubview:self.menu];
    [self appear:self.menu];
    [self performSelector:@selector(hideMenu) withObject:nil afterDelay:HSMPref(@"hideDelay", 4)];
}

- (void)appear:(UIView *)view {
    view.alpha = 0;
    view.transform = CGAffineTransformMakeTranslation(0, -20);
    HSMAnimate(^{
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    }, nil);
}

- (void)vanish:(UIView *)view {
    if (!view) return;
    view.userInteractionEnabled = NO;
    HSMAnimate(^{
        view.alpha = 0;
        view.transform = CGAffineTransformMakeTranslation(0, -20);
    }, ^(BOOL finished) {
        [view removeFromSuperview];
    });
}

- (void)toggleTiles {
    if (self.tiles) {
        [self vanish:self.tiles];
        self.tiles = nil;
        return;
    }
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideMenu) object:nil];
    [self performSelector:@selector(hideMenu) withObject:nil afterDelay:8];
    self.tiles = [[UIView alloc] initWithFrame:CGRectMake(CGRectGetMinX(self.menu.frame), 52, 420, 96)];
    self.tiles.backgroundColor = self.menu.backgroundColor;
    self.tiles.layer.cornerRadius = 16;
    NSArray *titles = @[@"Left", @"Right", @"Top L", @"Top R", @"Bottom L", @"Bottom R", @"Fill", @"Centre"];
    for (NSInteger i = 0; i < 8; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.frame = CGRectMake(10 + (i % 4) * 100, 6 + (i / 4) * 44, 100, 40);
        button.tintColor = [UIColor whiteColor];
        button.tag = i;
        [button setTitle:titles[i] forState:UIControlStateNormal];
        [button addTarget:self action:@selector(tileTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.tiles addSubview:button];
    }
    [self.window.rootViewController.view addSubview:self.tiles];
    [self appear:self.tiles];
}

- (void)hideMenu {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideMenu) object:nil];
    [self vanish:self.menu];
    [self vanish:self.tiles];
    self.menu = nil;
    self.tiles = nil;
}

- (void)tileTapped:(UIButton *)sender {
    CGRect f = [self tileFrame:sender.tag];
    [self hideMenu];
    NSString *front = [[[UIApplication sharedApplication] _accessibilityFrontMostApplication] bundleIdentifier];
    HSMApp *item = self.active;
    if (front) {
        [self openBundle:front goHome:YES frame:f];
    } else if (item) {
        [self restoreItem:item];
        [self raise:item];
        [self animate:item to:f];
    }
}

- (UIButton *)barButton:(NSString *)title x:(CGFloat)x action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.frame = CGRectMake(x, 0, 44, HSMBar);
    button.tintColor = [UIColor whiteColor];
    [button setTitle:title forState:UIControlStateNormal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)buildCard:(HSMApp *)item {
    CGFloat step = self.apps.count * 48.0;
    item.card = [[UIView alloc] initWithFrame:CGRectMake(190 + step, 60 + step, HSMPref(@"windowWidth", 600), 440 + HSMBar)];
    item.card.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    item.card.layer.cornerRadius = 12;
    item.card.clipsToBounds = YES;

    CGFloat w = item.card.bounds.size.width;
    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, HSMBar)];
    bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [bar addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(move:)]];
    [bar addSubview:[self barButton:@"\u2715" x:0 action:@selector(closeTapped:)]];
    [bar addSubview:[self barButton:@"\u2212" x:44 action:@selector(minimizeTapped:)]];
    [bar addSubview:[self barButton:@"\u2922" x:88 action:@selector(fullScreenTapped:)]];
    UITapGestureRecognizer *twice = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(barDoubleTapped:)];
    twice.numberOfTapsRequired = 2;
    twice.cancelsTouchesInView = NO;
    [bar addGestureRecognizer:twice];
    [item.card addSubview:bar];

    item.content = [[UIView alloc] initWithFrame:CGRectMake(0, HSMBar, w, 440)];
    item.content.clipsToBounds = YES;
    [item.card addSubview:item.content];

    item.handle = [[UIView alloc] initWithFrame:CGRectMake(w - 36, 440 + HSMBar - 36, 36, 36)];
    item.handle.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.5];
    item.handle.layer.cornerRadius = 10;
    [item.handle addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(resize:)]];
    [item.card addSubview:item.handle];

    UIView *root = self.window.rootViewController.view;
    item.keyboard = [[HSMKeyboardView alloc] initWithFrame:root.bounds];
    [root addSubview:item.card];
    [root addSubview:item.keyboard];
    [self raiseStrip];
}

- (HSMApp *)appForView:(UIView *)view {
    for (HSMApp *item in self.apps) if ([view isDescendantOfView:item.card]) return item;
    return nil;
}

- (void)raise:(HSMApp *)item {
    UIView *root = self.window.rootViewController.view;
    self.active = item;
    if (HSMPref(@"mode", 0) > 1) {
        for (HSMApp *other in self.apps) if (other != item) [self minimize:other];
    }
    [root bringSubviewToFront:item.card];
    for (HSMApp *other in self.apps) [root bringSubviewToFront:other.keyboard];
    [self raiseStrip];
}

// Thumbnails are the same live views, scaled down and stacked on the left
- (void)layoutThumbnails {
    CGFloat y = 12, wide = HSMPref(@"thumbWidth", 100);
    NSInteger count = 0;
    for (HSMApp *item in self.apps) {
        if (!item.minimized) continue;
        count++;
        CGFloat scale = wide / item.card.bounds.size.width;
        CGFloat height = item.card.bounds.size.height * scale;
        item.card.transform = CGAffineTransformMakeScale(scale, scale);
        item.card.center = CGPointMake(8 + wide / 2.0, y + height / 2.0);
        y += height + 10;
    }
    CGRect frame = self.strip.frame;
    frame.size.width = wide + 16;
    frame.origin.x = self.thumbnailsHidden ? -(wide + 16) : 0;
    self.strip.frame = frame;
    self.strip.contentSize = CGSizeMake(wide + 16, y);
    self.strip.hidden = count == 0;
    self.edge.hidden = !(count > 0 && self.thumbnailsHidden);
    [self raiseStrip];
}

// Above the keyboard holders, which would otherwise take the taps
- (void)raiseStrip {
    UIView *root = self.window.rootViewController.view;
    [root bringSubviewToFront:self.strip];
    [root bringSubviewToFront:self.edge];
}

// Do not hide the strip while it is being scrolled
- (void)scrollViewWillBeginDragging:(UIScrollView *)scroll {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideThumbnails) object:nil];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scroll willDecelerate:(BOOL)decelerate {
    [self performSelector:@selector(hideThumbnails) withObject:nil afterDelay:HSMPref(@"hideDelay", 4)];
}

- (void)showThumbnails {
    self.thumbnailsHidden = NO;
    HSMAnimate(^{ [self layoutThumbnails]; }, nil);
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideThumbnails) object:nil];
    [self performSelector:@selector(hideThumbnails) withObject:nil afterDelay:HSMPref(@"hideDelay", 4)];
}

- (void)hideThumbnails {
    self.thumbnailsHidden = YES;
    HSMAnimate(^{ [self layoutThumbnails]; }, nil);
}

- (void)edgeHeld:(UILongPressGestureRecognizer *)hold {
    if (hold.state == UIGestureRecognizerStateBegan) [self showThumbnails];
}

- (void)minimizeTapped:(UIButton *)sender {
    [self minimize:[self appForView:sender]];
}

- (void)minimize:(HSMApp *)item {
    if (!item || item.minimized) return;
    item.startFrame = item.card.frame;
    item.minimized = YES;
    item.keyboard.hidden = YES;
    item.cover = [[UIView alloc] initWithFrame:item.card.bounds];
    item.cover.backgroundColor = [UIColor colorWithWhite:0 alpha:0.02];
    item.content.userInteractionEnabled = NO;
    CGPoint center = [item.card.superview convertPoint:item.card.center toView:self.strip];
    [self.strip addSubview:item.card];
    item.card.center = center;
    [item.cover addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(restore:)]];
    [item.card addSubview:item.cover];
    [self showThumbnails];
}

- (void)restore:(UITapGestureRecognizer *)tap {
    HSMApp *item = [self appForView:tap.view];
    [self restoreItem:item];
    if (item) [self raise:item];
}

- (void)restoreItem:(HSMApp *)item {
    if (!item.minimized) return;
    item.minimized = NO;
    item.keyboard.hidden = NO;
    [item.cover removeFromSuperview];
    item.cover = nil;
    item.content.userInteractionEnabled = YES;
    UIView *root = self.window.rootViewController.view;
    CGPoint center = [self.strip convertPoint:item.card.center toView:root];
    [root addSubview:item.card];
    item.card.center = center;
    [self raiseStrip];
    HSMAnimate(^{
        item.card.transform = CGAffineTransformIdentity;
        item.card.frame = item.startFrame;
        [self layoutThumbnails];
    }, nil);
}

- (void)move:(UIPanGestureRecognizer *)pan {
    HSMApp *item = [self appForView:pan.view];
    if (!item) return;
    if (pan.state == UIGestureRecognizerStateBegan) {
        item.startFrame = item.card.frame;
        [self raise:item];
    }
    CGPoint t = [pan translationInView:item.card.superview];
    CGRect f = CGRectOffset(item.startFrame, t.x, t.y);
    CGSize limit = item.card.superview.bounds.size;
    f.origin.x = MAX(150 - f.size.width, MIN(f.origin.x, limit.width - 60));
    f.origin.y = MAX(0, MIN(f.origin.y, limit.height - HSMBar));
    item.card.frame = f;
    if (pan.state == UIGestureRecognizerStateEnded) {
        CGPoint p = [pan locationInView:item.card.superview];
        BOOL left = p.x < 12, right = p.x > limit.width - 12, up = p.y < 90, down = p.y > limit.height - 90;
        NSInteger tile = -1;
        if (left) tile = up ? 2 : (down ? 4 : 0);
        else if (right) tile = up ? 3 : (down ? 5 : 1);
        if (tile >= 0) {
            item.restoreFrame = item.startFrame;
            [self animate:item to:[self tileFrame:tile]];
        }
    }
}

// Stretch while dragging, re-layout on release
- (void)resize:(UIPanGestureRecognizer *)pan {
    HSMApp *item = [self appForView:pan.view];
    if (!item) return;
    if (pan.state == UIGestureRecognizerStateBegan) {
        item.startFrame = item.card.frame;
        [self raise:item];
    }
    CGPoint t = [pan translationInView:item.card.superview];
    CGRect f = item.startFrame;
    CGSize limit = item.card.superview.bounds.size;
    f.size.width = MAX(320, MIN(f.size.width + t.x, limit.width));
    f.size.height = MAX(240, MIN(f.size.height + t.y, limit.height));
    [self layout:item frame:f];
    CGSize now = item.content.bounds.size;
    for (UIView *view in item.content.subviews) {
        CGSize old = view.bounds.size;
        if (old.width <= 0 || old.height <= 0) continue;
        view.center = CGPointMake(now.width / 2.0, now.height / 2.0);
        view.transform = CGAffineTransformMakeScale(now.width / old.width, now.height / old.height);
    }
    if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) [item applySize];
}

// Moves a window smoothly, then lets the app lay out at its new size
- (void)animate:(HSMApp *)item to:(CGRect)f {
    HSMAnimate(^{
        [self layout:item frame:f];
        CGSize now = item.content.bounds.size;
        for (UIView *view in item.content.subviews) {
            CGSize old = view.bounds.size;
            if (old.width <= 0 || old.height <= 0) continue;
            view.center = CGPointMake(now.width / 2.0, now.height / 2.0);
            view.transform = CGAffineTransformMakeScale(now.width / old.width, now.height / old.height);
        }
    }, ^(BOOL finished) {
        if (!item.closed) [item applySize];
    });
}

// Fill the screen, or go back to the earlier size
- (void)barDoubleTapped:(UITapGestureRecognizer *)tap {
    HSMApp *item = [self appForView:tap.view];
    if (!item || item.minimized || [tap locationInView:tap.view].x < 132) return;
    [self raise:item];
    CGRect full = [self tileFrame:6];
    if (CGRectEqualToRect(item.card.frame, full) && !CGRectIsEmpty(item.restoreFrame)) {
        [self animate:item to:item.restoreFrame];
    } else {
        item.restoreFrame = item.card.frame;
        [self animate:item to:full];
    }
}

// Grow to the whole screen, then hand the app back to iPadOS
- (void)fullScreenTapped:(UIButton *)sender {
    HSMApp *item = [self appForView:sender];
    if (!item) return;
    NSString *bundleID = item.bundleID;
    [self raise:item];
    item.ready = NO;  // stops the watcher from shrinking the app again
    item.card.userInteractionEnabled = NO;
    CGRect original = item.originalFrame;
    [item.scene updateSettingsWithBlock:^(HSMSettings *settings) { [settings setFrame:original]; }];
    self.busyUntil = CFAbsoluteTimeGetCurrent() + 2.5;
    self.lastFront = bundleID;
    self.pendingFront = nil;
    HSMAnimate(^{
        item.card.frame = self.window.bounds;
        item.card.layer.cornerRadius = 0;
    }, ^(BOOL finished) {
        [[UIApplication sharedApplication] launchApplicationWithIdentifier:bundleID suspended:NO];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self close:item background:NO];
        });
    });
}

- (void)closeTapped:(UIButton *)sender {
    [self close:[self appForView:sender] background:YES];
}

- (void)close:(HSMApp *)item background:(BOOL)background {
    if (!item) return;
    [item closeInBackground:background];
    [self.apps removeObject:item];
    [self layoutThumbnails];
}

// Window mode, giving apps back, and re-applying settings that iPadOS has reset
- (void)tick {
    NSString *front = [[[UIApplication sharedApplication] _accessibilityFrontMostApplication] bundleIdentifier];
    self.corner.hidden = !(HSMPref(@"mode", 0) > 0 && front && ![self itemFor:front]);
    for (HSMApp *item in self.apps) {
        if (!item.ready) continue;
        if ([[[self application:item.bundleID] processState] pid] <= 0) {
            [self close:item background:NO];
            return;
        }
        if (![[item.scene settings] isForeground]
            || !CGSizeEqualToSize([[item.scene settings] frame].size, item.sceneFrame.size)) [item pushSettings];
    }
    if (CFAbsoluteTimeGetCurrent() < self.busyUntil) return;
    if (!front) {
        self.lastFront = nil;
        self.pendingFront = nil;
        return;
    }
    BOOL windowMode = HSMPref(@"mode", 0) > 0;
    for (HSMApp *item in [self.apps copy]) {
        if (!item.ready || ![item.bundleID isEqualToString:front]) continue;
        if (windowMode) {
            self.busyUntil = CFAbsoluteTimeGetCurrent() + 1.5;
            HSMGoHome();
            [self restoreItem:item];
            [self raise:item];
        } else {
            [self close:item background:NO];
        }
        return;
    }
    // Only an app opened from the Home Screen or Dock, once it has settled
    if (windowMode && !self.lastFront) {
        if ([front isEqualToString:self.pendingFront]) {
            self.lastFront = front;
            self.pendingFront = nil;
            [self openBundle:front goHome:YES frame:CGRectZero];
        } else {
            self.pendingFront = front;
        }
        return;
    }
    self.lastFront = front;
}

@end

static void (*HSMOriginalActivate)(id, SEL, void *, void *, void *, void *, void *);

static void HSMActivate(id self, SEL _cmd, void *app, void *icon, void *location, void *settings, void *actions) {
    id application = (__bridge id)app;
    NSString *bundleID = [application respondsToSelector:@selector(bundleIdentifier)] ? [application bundleIdentifier] : nil;
    HSMLog([NSString stringWithFormat:@"icon tap %@", bundleID]);
    if ([[HSMController shared] interceptLaunch:bundleID]) return;
    HSMOriginalActivate(self, _cmd, app, icon, location, settings, actions);
}

static void HSMHookIconTap(void) {
    SEL sel = NSSelectorFromString(@"activateApplication:fromIcon:location:activationSettings:actions:");
    Method method = class_getInstanceMethod(NSClassFromString(@"SBUIController"), sel);
    if (!method || method_getNumberOfArguments(method) != 7) {
        HSMLog(@"icon tap hook unavailable");
        return;
    }
    HSMOriginalActivate = (void (*)(id, SEL, void *, void *, void *, void *, void *))method_getImplementation(method);
    method_setImplementation(method, (IMP)HSMActivate);
    HSMLog(@"icon tap hook installed");
}

__attribute__((constructor)) static void HSMStart(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[HSMController shared] install];
        HSMHookIconTap();
    });
}
