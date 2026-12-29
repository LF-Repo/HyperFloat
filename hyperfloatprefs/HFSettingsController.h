#pragma once
#import <UIKit/UIKit.h>

@interface HFSettingsCell : UITableViewCell
@property (nonatomic, strong) UIImageView  *hfSymbolView;
@property (nonatomic, strong) UILabel      *hfNameLabel;
@property (nonatomic, strong) UILabel      *hfSubtitleLabel;
@property (nonatomic, strong) UILabel      *hfValueLabel;
@property (nonatomic, strong) UIImageView  *hfDisclosureView;
@property (nonatomic, strong) UIView       *hfSeparator;
@property (nonatomic, strong) UISwitch     *hfToggle;
@property (nonatomic, strong) UISlider     *hfSlider;
@property (nonatomic) BOOL hfHasSymbol;
@property (nonatomic) BOOL hfShowsDisclosure;
@property (nonatomic) BOOL hfShowsCheckmark;
@property (nonatomic) BOOL hfActionStyle;
@property (nonatomic) BOOL hfHeaderCap;
@property (nonatomic) UIRectCorner hfCorners;
- (void)hf_setName:(NSString *)name subtitle:(NSString *)subtitle symbol:(NSString *)symbol;
@end

@interface HFSettingsController : UIViewController
@property (nonatomic, weak) UIViewController *navigationOwner;
@end
