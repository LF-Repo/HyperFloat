#import <UIKit/UIKit.h>

@interface HyperFloatingWindow : UIWindow

+ (instancetype)sharedInstance;
- (void)showWithApp:(id)app isLeft:(BOOL)isLeft;
- (void)showWithApp:(id)app atPoint:(CGPoint)point isLeft:(BOOL)isLeft;
- (void)showBlankTestWindow;

@end
