#import "HFSettingsController.h"
#import <Preferences/PSViewController.h>

@interface HFRootListController : PSViewController
@property (nonatomic, strong) HFSettingsController *settingsController;
@end

@implementation HFRootListController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @""; // 主页导航栏不显示 “HyperFloat” 设置项名称
    self.settingsController = [HFSettingsController new];
    self.settingsController.navigationOwner = self;
    [self addChildViewController:self.settingsController];
    self.settingsController.view.frame = self.view.bounds;
    self.settingsController.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.settingsController.view];
    [self.settingsController didMoveToParentViewController:self];
}
@end
