#import <UIKit/UIKit.h>
#import <objc/message.h>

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
@end
@interface UIApplication (HSM)
- (SBApplication *)_accessibilityFrontMostApplication;
- (NSInteger)activeInterfaceOrientation;
- (void)_simulateHomeButtonPress;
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
@property (nonatomic, assign) BOOL swapAxes;
@property (nonatomic, assign) BOOL minimized;
@property (nonatomic, assign) BOOL refreshPending;
@property (nonatomic, assign) BOOL closed;
@property (nonatomic, assign) BOOL ready;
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
    [self.scene updateSettingsWithBlock:^(HSMSettings *settings) {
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
    CGRect frame = self.originalFrame;
    [self.scene updateSettingsWithBlock:^(HSMSettings *settings) {
        [settings setFrame:frame];
        if (background) [settings setForeground:NO];
    }];
    [self.assertion invalidate];
    [self.card removeFromSuperview];
    [self.keyboard removeFromSuperview];
}

@end

@interface HSMController : NSObject
@property (nonatomic, strong) HSMWindow *window;
@property (nonatomic, strong) NSMutableArray<HSMApp *> *apps;
@property (nonatomic, strong) UIButton *button;
@property (nonatomic, strong) UIView *tab;
@property (nonatomic, strong) UIView *edge;
@property (nonatomic, assign) BOOL thumbnailsHidden;
@property (nonatomic, copy) NSString *lastFront;
@property (nonatomic, copy) NSString *pendingFront;
@property (nonatomic, assign) CFAbsoluteTime busyUntil;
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
    self.button.hidden = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideButton) object:nil];
    [self performSelector:@selector(hideButton) withObject:nil afterDelay:HSMPref(@"hideDelay", 4)];
}

- (void)hideButton {
    self.button.hidden = YES;
}

- (void)openFrontApp {
    [self hideButton];
    SBApplication *app = [[UIApplication sharedApplication] _accessibilityFrontMostApplication];
    NSString *bundleID = [app bundleIdentifier];
    if (!bundleID || self.apps.count >= (NSUInteger)HSMPref(@"maxWindows", 3)) return;
    for (HSMApp *item in self.apps) if ([item.bundleID isEqualToString:bundleID]) return;

    __block FBScene *found = nil;
    NSString *wanted = [bundleID stringByAppendingString:@"-"];
    [[NSClassFromString(@"FBSceneManager") sharedInstance] enumerateScenesWithBlock:^(FBScene *scene) {
        if (!found && [[scene identifier] containsString:wanted]) found = scene;
    }];
    if (!found) { HSMLog(@"no scene"); return; }

    HSMApp *item = [HSMApp new];
    item.scene = found;
    item.bundleID = bundleID;
    item.originalFrame = [[found settings] frame];
    NSInteger orientation = [[found settings] interfaceOrientation];
    item.swapAxes = UIInterfaceOrientationIsLandscape((UIInterfaceOrientation)orientation)
                    && item.originalFrame.size.width < item.originalFrame.size.height;
    HSMLog([NSString stringWithFormat:@"open %@ frame=%@ orientation=%ld", bundleID,
            NSStringFromCGRect(item.originalFrame), (long)orientation]);

    int pid = [[app processState] pid];
    if (pid > 0) {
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
    }

    self.busyUntil = CFAbsoluteTimeGetCurrent() + 2.0;
    HSMGoHome();
    [self buildCard:item];
    item.card.alpha = 0;
    [self.apps addObject:item];
    // Attach after the Home animation, and show the window only once it has content
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.55 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (item.closed) return;
        [item applySize];
        [item rebuild];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (item.closed) return;
            item.ready = YES;
            item.card.transform = CGAffineTransformMakeScale(0.92, 0.92);
            [UIView animateWithDuration:0.2 animations:^{
                item.card.alpha = 1;
                item.card.transform = CGAffineTransformIdentity;
            }];
        });
    });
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
}

- (HSMApp *)appForView:(UIView *)view {
    for (HSMApp *item in self.apps) if ([view isDescendantOfView:item.card]) return item;
    return nil;
}

- (void)raise:(HSMApp *)item {
    UIView *root = self.window.rootViewController.view;
    [root bringSubviewToFront:item.card];
    for (HSMApp *other in self.apps) [root bringSubviewToFront:other.keyboard];
}

// Thumbnails are the same live views, scaled down and stacked on the left
- (void)layoutThumbnails {
    CGFloat y = 96, wide = HSMPref(@"thumbWidth", 100);
    BOOL any = NO;
    for (HSMApp *item in self.apps) {
        if (!item.minimized) continue;
        any = YES;
        CGFloat scale = wide / item.card.bounds.size.width;
        CGFloat height = item.card.bounds.size.height * scale;
        item.card.transform = CGAffineTransformMakeScale(scale, scale);
        item.card.center = CGPointMake(self.thumbnailsHidden ? -wide : 8 + wide / 2.0, y + height / 2.0);
        y += height + 10;
    }
    self.edge.hidden = !(any && self.thumbnailsHidden);
    [self.window.rootViewController.view bringSubviewToFront:self.edge];
}

- (void)showThumbnails {
    self.thumbnailsHidden = NO;
    [UIView animateWithDuration:0.25 animations:^{ [self layoutThumbnails]; }];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideThumbnails) object:nil];
    [self performSelector:@selector(hideThumbnails) withObject:nil afterDelay:HSMPref(@"hideDelay", 4)];
}

- (void)hideThumbnails {
    self.thumbnailsHidden = YES;
    [UIView animateWithDuration:0.25 animations:^{ [self layoutThumbnails]; }];
}

- (void)edgeHeld:(UILongPressGestureRecognizer *)hold {
    if (hold.state == UIGestureRecognizerStateBegan) [self showThumbnails];
}

- (void)minimizeTapped:(UIButton *)sender {
    HSMApp *item = [self appForView:sender];
    if (!item) return;
    item.startFrame = item.card.frame;
    item.minimized = YES;
    item.keyboard.hidden = YES;
    item.cover = [[UIView alloc] initWithFrame:item.card.bounds];
    [item.cover addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(restore:)]];
    [item.card addSubview:item.cover];
    [self showThumbnails];
}

- (void)restore:(UITapGestureRecognizer *)tap {
    [self restoreItem:[self appForView:tap.view]];
}

- (void)restoreItem:(HSMApp *)item {
    if (!item.minimized) return;
    item.minimized = NO;
    item.keyboard.hidden = NO;
    [item.cover removeFromSuperview];
    item.cover = nil;
    [self raise:item];
    [UIView animateWithDuration:0.25 animations:^{
        item.card.transform = CGAffineTransformIdentity;
        item.card.frame = item.startFrame;
        [self layoutThumbnails];
    }];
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
    f.origin.x = MAX(0, MIN(f.origin.x, limit.width - f.size.width));
    f.origin.y = MAX(0, MIN(f.origin.y, limit.height - f.size.height));
    item.card.frame = f;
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
    f.size.width = MAX(320, MIN(f.size.width + t.x, limit.width - f.origin.x));
    f.size.height = MAX(240, MIN(f.size.height + t.y, limit.height - f.origin.y));
    item.card.frame = f;
    item.content.frame = CGRectMake(0, HSMBar, f.size.width, f.size.height - HSMBar);
    item.handle.frame = CGRectMake(f.size.width - 36, f.size.height - 36, 36, 36);
    CGSize now = item.content.bounds.size;
    for (UIView *view in item.content.subviews) {
        CGSize old = view.bounds.size;
        if (old.width <= 0 || old.height <= 0) continue;
        view.center = CGPointMake(now.width / 2.0, now.height / 2.0);
        view.transform = CGAffineTransformMakeScale(now.width / old.width, now.height / old.height);
    }
    if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) [item applySize];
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
    for (HSMApp *item in self.apps) {
        if (!item.ready) continue;
        if (![[item.scene settings] isForeground]
            || !CGSizeEqualToSize([[item.scene settings] frame].size, item.sceneFrame.size)) [item pushSettings];
    }
    if (CFAbsoluteTimeGetCurrent() < self.busyUntil) return;
    if (!front) {
        self.lastFront = nil;
        self.pendingFront = nil;
        return;
    }
    BOOL windowMode = HSMPref(@"openInWindow", 0) > 0;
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
            [self openFrontApp];
        } else {
            self.pendingFront = front;
        }
        return;
    }
    self.lastFront = front;
}

@end

__attribute__((constructor)) static void HSMStart(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[HSMController shared] install];
    });
}
