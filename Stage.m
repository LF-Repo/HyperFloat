#import <UIKit/UIKit.h>

// Private SpringBoard / FrontBoard / RunningBoard interfaces used here
@interface HSMSettings : NSObject
- (CGRect)frame;
- (void)setFrame:(CGRect)frame;
- (NSInteger)interfaceOrientation;
- (void)setInterfaceOrientation:(NSInteger)orientation;
- (void)setForeground:(BOOL)foreground;
@end
@interface HSMPresenter : NSObject
- (UIView *)presentationView;
- (void)activate;
- (void)invalidate;
@end
@interface HSMPresentationManager : NSObject
- (HSMPresenter *)createPresenterWithIdentifier:(NSString *)identifier;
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

// Touches outside our views fall through to SpringBoard
@interface HSMWindow : UIWindow
@end
@implementation HSMWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self || hit == self.rootViewController.view) ? nil : hit;
}
@end

@interface HSMController : NSObject
@property (nonatomic, strong) HSMWindow *window;
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UIView *content;
@property (nonatomic, strong) UIView *handle;
@property (nonatomic, strong) FBScene *scene;
@property (nonatomic, strong) HSMPresenter *presenter;
@property (nonatomic, strong) RBSAssertion *assertion;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, assign) CGRect originalFrame;
@property (nonatomic, assign) NSInteger originalOrientation;
@property (nonatomic, assign) BOOL swapAxes;
@property (nonatomic, assign) CGRect startFrame;
@end

@implementation HSMController

+ (instancetype)shared {
    static HSMController *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [HSMController new]; });
    return shared;
}

- (void)install {
    CGSize s = [UIScreen mainScreen].fixedCoordinateSpace.bounds.size;
    self.window = [[HSMWindow alloc] initWithFrame:CGRectMake(0, 0, s.width, s.height)];
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] && ((UIWindowScene *)scene).screen == [UIScreen mainScreen]) {
            self.window.windowScene = (UIWindowScene *)scene;
            break;
        }
    }
    self.window.windowLevel = UIWindowLevelStatusBar + 400.0;
    self.window.rootViewController = [UIViewController new];
    self.window.hidden = NO;

    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.frame = CGRectMake(8, 40, 44, 44);
    button.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.6];
    button.layer.cornerRadius = 22;
    button.tintColor = [UIColor whiteColor];
    [button setTitle:@"\u25A3" forState:UIControlStateNormal];
    [button addTarget:self action:@selector(openFrontApp) forControlEvents:UIControlEventTouchUpInside];
    [self.window.rootViewController.view addSubview:button];
    [self orient];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(orient)
                                                 name:UIDeviceOrientationDidChangeNotification object:nil];
    [[UIDevice currentDevice] beginGeneratingDeviceOrientationNotifications];
}

// The layout is always landscape; only the direction follows the device
- (void)orient {
    CGSize s = [UIScreen mainScreen].fixedCoordinateSpace.bounds.size;
    CGFloat shortSide = MIN(s.width, s.height), longSide = MAX(s.width, s.height);
    NSInteger o = [[UIApplication sharedApplication] activeInterfaceOrientation];
    self.window.transform = CGAffineTransformIdentity;
    self.window.bounds = CGRectMake(0, 0, longSide, shortSide);
    self.window.center = CGPointMake(shortSide / 2.0, longSide / 2.0);
    CGFloat angle = (o == UIInterfaceOrientationLandscapeLeft) ? -M_PI_2 : M_PI_2;
    self.window.transform = CGAffineTransformMakeRotation(angle);
    self.window.rootViewController.view.frame = self.window.bounds;
}

- (void)openFrontApp {
    if (self.card) return;
    SBApplication *app = [[UIApplication sharedApplication] _accessibilityFrontMostApplication];
    NSString *bundleID = [app bundleIdentifier];
    if (!bundleID) { HSMLog(@"no front app"); return; }

    __block FBScene *found = nil;
    NSString *wanted = [bundleID stringByAppendingString:@"-"];
    [[NSClassFromString(@"FBSceneManager") sharedInstance] enumerateScenesWithBlock:^(FBScene *scene) {
        if (!found && [[scene identifier] containsString:wanted]) found = scene;
    }];
    if (!found) { HSMLog(@"no scene"); return; }

    self.scene = found;
    self.bundleID = bundleID;
    self.originalFrame = [[found settings] frame];
    self.originalOrientation = [[found settings] interfaceOrientation];
    self.swapAxes = UIInterfaceOrientationIsLandscape((UIInterfaceOrientation)self.originalOrientation)
                    && self.originalFrame.size.width < self.originalFrame.size.height;
    HSMLog([NSString stringWithFormat:@"open %@ frame=%@ orientation=%ld swap=%d", bundleID,
            NSStringFromCGRect(self.originalFrame), (long)self.originalOrientation, self.swapAxes]);

    int pid = [[app processState] pid];
    if (pid > 0) {
        id target = [NSClassFromString(@"RBSTarget") targetWithPid:pid];
        id attribute = [NSClassFromString(@"RBSDomainAttribute") attributeWithDomain:@"com.apple.frontboard"
                                                                               name:@"Workspace-ForegroundFocal"];
        if (target && attribute) {
            self.assertion = [[NSClassFromString(@"RBSAssertion") alloc] initWithExplanation:@"StageProto"
                                                                                     target:target
                                                                                 attributes:@[attribute]];
            NSError *error = nil;
            if (![self.assertion acquireWithError:&error]) HSMLog([error description] ?: @"assertion failed");
        }
    }

    if ([[UIApplication sharedApplication] respondsToSelector:@selector(_simulateHomeButtonPress)]) {
        [[UIApplication sharedApplication] _simulateHomeButtonPress];
    }
    [self orient];
    [self buildCard];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self attach];
    });
}

- (void)buildCard {
    self.card = [[UIView alloc] initWithFrame:CGRectMake(192, 80, 640, 512 + HSMBar)];
    self.card.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    self.card.layer.cornerRadius = 12;
    self.card.clipsToBounds = YES;

    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 640, HSMBar)];
    bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [bar addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(move:)]];
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(0, 0, 44, HSMBar);
    [close setTitle:@"\u2715" forState:UIControlStateNormal];
    [close addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [bar addSubview:close];
    [self.card addSubview:bar];

    self.content = [[UIView alloc] initWithFrame:CGRectMake(0, HSMBar, 640, 512)];
    self.content.clipsToBounds = YES;
    [self.card addSubview:self.content];

    self.handle = [[UIView alloc] initWithFrame:CGRectMake(640 - 36, 512 + HSMBar - 36, 36, 36)];
    self.handle.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    self.handle.layer.cornerRadius = 10;
    [self.handle addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(resize:)]];
    [self.card addSubview:self.handle];

    [self.window.rootViewController.view addSubview:self.card];
}

// Gives the app a new real size, so that it lays itself out again
- (void)applySize {
    CGSize size = self.content.bounds.size;
    CGRect frame = CGRectMake(0, 0, self.swapAxes ? size.height : size.width, self.swapAxes ? size.width : size.height);
    [self.scene updateSettingsWithBlock:^(HSMSettings *settings) {
        [settings setForeground:YES];
        [settings setFrame:frame];
    }];
    UIView *view = [self.presenter presentationView];
    view.transform = CGAffineTransformIdentity;
    view.frame = self.content.bounds;
    HSMLog([NSString stringWithFormat:@"size %@ scene=%@ view=%@", NSStringFromCGSize(size),
            NSStringFromCGRect(frame), NSStringFromCGRect(view.bounds)]);
}

- (void)attach {
    if (!self.card) return;
    self.presenter = [[self.scene uiPresentationManager] createPresenterWithIdentifier:@"stageproto"];
    [self.presenter activate];
    UIView *view = [self.presenter presentationView];
    if (!view) { HSMLog(@"no presentation view"); [self close:YES]; return; }
    [self.content addSubview:view];
    [self applySize];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(checkFront) userInfo:nil repeats:YES];
}

// The user opened the same app full screen: give it back
- (void)checkFront {
    SBApplication *app = [[UIApplication sharedApplication] _accessibilityFrontMostApplication];
    if ([[app bundleIdentifier] isEqualToString:self.bundleID]) [self close:NO];
}

- (void)move:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) self.startFrame = self.card.frame;
    CGPoint t = [pan translationInView:self.card.superview];
    CGRect f = CGRectOffset(self.startFrame, t.x, t.y);
    CGSize limit = self.card.superview.bounds.size;
    f.origin.x = MAX(0, MIN(f.origin.x, limit.width - f.size.width));
    f.origin.y = MAX(0, MIN(f.origin.y, limit.height - f.size.height));
    self.card.frame = f;
}

// Stretch while dragging, re-layout on release
- (void)resize:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) self.startFrame = self.card.frame;
    CGPoint t = [pan translationInView:self.card.superview];
    CGRect f = self.startFrame;
    CGSize limit = self.card.superview.bounds.size;
    f.size.width = MAX(320, MIN(f.size.width + t.x, limit.width - f.origin.x));
    f.size.height = MAX(240, MIN(f.size.height + t.y, limit.height - f.origin.y));
    self.card.frame = f;
    self.content.frame = CGRectMake(0, HSMBar, f.size.width, f.size.height - HSMBar);
    self.handle.frame = CGRectMake(f.size.width - 36, f.size.height - 36, 36, 36);

    UIView *view = [self.presenter presentationView];
    CGSize old = view.bounds.size;
    if (old.width > 0 && old.height > 0) {
        view.center = CGPointMake(self.content.bounds.size.width / 2.0, self.content.bounds.size.height / 2.0);
        view.transform = CGAffineTransformMakeScale(self.content.bounds.size.width / old.width,
                                                    self.content.bounds.size.height / old.height);
    }
    if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) [self applySize];
}

- (void)closeTapped {
    [self close:YES];
}

// Always restores the app's own size; sends it to the background unless it is now full screen
- (void)close:(BOOL)background {
    [self.timer invalidate];
    self.timer = nil;
    CGRect frame = self.originalFrame;
    [self.scene updateSettingsWithBlock:^(HSMSettings *settings) {
        [settings setFrame:frame];
        if (background) [settings setForeground:NO];
    }];
    [self.presenter invalidate];
    self.presenter = nil;
    [self.assertion invalidate];
    self.assertion = nil;
    [self.card removeFromSuperview];
    self.card = nil;
    self.scene = nil;
    self.bundleID = nil;
    HSMLog(@"closed");
}

@end

__attribute__((constructor)) static void HSMStart(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[HSMController shared] install];
    });
}
