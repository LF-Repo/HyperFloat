#import <UIKit/UIKit.h>

@interface CCUIToggleModule : NSObject
- (BOOL)isSelected;
- (void)setSelected:(BOOL)selected;
- (UIImage *)iconGlyph;
- (UIColor *)selectedColor;
- (void)refreshState;
@end

@interface StageCC : CCUIToggleModule
@end

static CFStringRef const StageDomain = CFSTR("com.stageproto.prefs");

@implementation StageCC
- (UIImage *)iconGlyph {
    return [UIImage systemImageNamed:@"macwindow"];
}
- (UIColor *)selectedColor {
    return [UIColor systemBlueColor];
}
- (BOOL)isSelected {
    CFPreferencesAppSynchronize(StageDomain);
    id value = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("openInWindow"), StageDomain));
    return [value boolValue];
}
- (void)setSelected:(BOOL)selected {
    CFPreferencesSetAppValue(CFSTR("openInWindow"), (__bridge CFPropertyListRef)@(selected), StageDomain);
    CFPreferencesAppSynchronize(StageDomain);
    [self refreshState];
}
@end
