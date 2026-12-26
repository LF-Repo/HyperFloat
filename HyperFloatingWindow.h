#import <UIKit/UIKit.h>

@class HyperFloatingViewController;

@interface HyperFloatingWindow : UIWindow

@property (nonatomic, strong) HyperFloatingViewController *hyperVC;
@property (nonatomic, assign) UIInterfaceOrientation hyperInterfaceOrientation;

- (void)ensureBoundToMainScene;
- (BOOL)applyInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration force:(BOOL)force;
- (void)showWithApp:(id)app isLeft:(BOOL)isLeft;
- (void)showWithApp:(id)app atPoint:(CGPoint)point isLeft:(BOOL)isLeft;
- (void)showBlankTestWindow;

@end
