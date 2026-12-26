#import "HFSettingsController.h"
#import <Preferences/PSViewController.h>

@interface HFRootListController : PSViewController
@property (nonatomic, strong) HFSettingsController *settingsController;
@end

@implementation HFRootListController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"HyperFloat";
    self.settingsController = [HFSettingsController new];
    self.settingsController.navigationOwner = self;
    [self addChildViewController:self.settingsController];
    self.settingsController.view.frame = self.view.bounds;
    self.settingsController.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.settingsController.view];
    [self.settingsController didMoveToParentViewController:self];
}
@end
