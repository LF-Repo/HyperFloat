#import "HFSettingsController.h"
#import "HFSidebarSettingsController.h"
#import "HFPreferences.h"
#import "../HFSettingsKeys.h"
#import <Preferences/PSViewController.h>
#import <objc/runtime.h>
#include <roothide.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static inline UINavigationItem *HFNavItem(HFSettingsController *vc) {
    return vc.navigationOwner ? vc.navigationOwner.navigationItem : vc.navigationItem;
}
static inline UINavigationController *HFNavCtrl(HFSettingsController *vc) {
    return vc.navigationOwner ? vc.navigationOwner.navigationController : vc.navigationController;
}

// ── 蓝调 (HyperOS 蓝) ──
static UIColor *HFBlue(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        return tc.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.20 green:0.60 blue:1.00 alpha:1.0]
            : [UIColor colorWithRed:0.12 green:0.48 blue:0.95 alpha:1.0];
    }];
}

static NSString *HFTitleForSettings(void) { return @"HyperFloat"; }

// ═══════════════════════════════════════════════════════════════
// HFAboutHeaderView — 列表顶部主标识（透明背景 + 居中大字，HyperCeiler 风格）
// ═══════════════════════════════════════════════════════════════

@interface HFAboutHeaderView : UIView
@end

@implementation HFAboutHeaderView {
    UILabel *_titleLabel;
    UILabel *_subtitleLabel;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return self;
    self.backgroundColor = UIColor.clearColor;

    _titleLabel = [UILabel new];
    _titleLabel.font = [UIFont systemFontOfSize:30 weight:UIFontWeightBold];
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    NSMutableAttributedString *title = [[NSMutableAttributedString alloc]
        initWithString:@"HyperFloat" attributes:@{NSForegroundColorAttributeName: UIColor.labelColor}];
    [title addAttribute:NSForegroundColorAttributeName value:HFBlue()
        range:NSMakeRange(5, 5)];
    _titleLabel.attributedText = title;
    [self addSubview:_titleLabel];

    _subtitleLabel = [UILabel new];
    _subtitleLabel.text = [NSString stringWithFormat:@"v%@", HF_VERSION_STRING];
    _subtitleLabel.font = [UIFont systemFontOfSize:12];
    _subtitleLabel.textColor = UIColor.secondaryLabelColor;
    _subtitleLabel.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_subtitleLabel];

    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat titleH = 36, subH = 18;
    _titleLabel.frame = CGRectMake(0, 44, CGRectGetWidth(self.bounds), titleH);
    _subtitleLabel.frame = CGRectMake(0, CGRectGetMaxY(_titleLabel.frame) + 4,
        CGRectGetWidth(self.bounds), subH);
}
@end

// ═══════════════════════════════════════════════════════════════
// HFSettingsCell（支持图标、开关、右侧数值、箭头、勾选及内联滑块）
// ═══════════════════════════════════════════════════════════════

@implementation HFSettingsCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
    if (!self) return self;
    self.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    self.hfNameLabel = [UILabel new];
    self.hfNameLabel.font = [UIFont systemFontOfSize:14];
    self.hfNameLabel.adjustsFontForContentSizeCategory = NO;
    self.hfSubtitleLabel = [UILabel new];
    self.hfSubtitleLabel.font = [UIFont systemFontOfSize:11];
    self.hfSubtitleLabel.textColor = UIColor.secondaryLabelColor;
    self.hfSubtitleLabel.numberOfLines = 0;
    self.hfValueLabel = [UILabel new];
    self.hfValueLabel.font = [UIFont systemFontOfSize:14];
    self.hfValueLabel.textColor = UIColor.secondaryLabelColor;
    self.hfValueLabel.textAlignment = NSTextAlignmentRight;
    self.hfSymbolView = [UIImageView new];
    self.hfSymbolView.tintColor = HFBlue();
    self.hfSymbolView.contentMode = UIViewContentModeCenter;
    self.hfDisclosureView = [UIImageView new];
    self.hfDisclosureView.contentMode = UIViewContentModeScaleAspectFit;
    self.hfSeparator = [UIView new];
    self.hfSeparator.backgroundColor = UIColor.separatorColor;
    for (UIView *v in @[self.hfSymbolView, self.hfNameLabel, self.hfSubtitleLabel,
                         self.hfValueLabel, self.hfDisclosureView, self.hfSeparator])
        [self.contentView addSubview:v];
    self.selectedBackgroundView = [UIView new];
    self.selectedBackgroundView.backgroundColor = UIColor.tertiarySystemGroupedBackgroundColor;
    return self;
}

- (void)setFrame:(CGRect)frame {
    if (frame.origin.x < 15.5 && frame.size.width > 100) {
        frame.origin.x += 16;
        frame.size.width -= 32;
    }
    [super setFrame:frame];
}

- (void)hf_setName:(NSString *)name subtitle:(NSString *)subtitle symbol:(NSString *)symbol {
    self.hfNameLabel.text = name;
    self.hfSubtitleLabel.text = subtitle;
    self.hfHasSymbol = symbol.length > 0;
    self.hfSymbolView.image = symbol.length
        ? [UIImage systemImageNamed:symbol withConfiguration:
            [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightRegular]]
        : nil;
    self.hfSymbolView.hidden = !self.hfHasSymbol;
    self.hfSubtitleLabel.hidden = subtitle.length == 0;
    self.hfNameLabel.textColor = self.hfActionStyle ? HFBlue() : UIColor.labelColor;
    self.accessibilityLabel = name;
    self.accessibilityHint = subtitle;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.bounds), h = CGRectGetHeight(self.bounds);
    CGFloat lead = self.hfHasSymbol ? 52 : 16;

    if (self.hfHeaderCap) {
        CGFloat iconSize = 16.0;
        CGFloat x = 16.0;
        if (self.hfHasSymbol) {
            self.hfSymbolView.frame = CGRectMake(x, (h - iconSize) / 2.0, iconSize, iconSize);
            x = CGRectGetMaxX(self.hfSymbolView.frame) + 6.0;
        }
        CGFloat titleH = ceil(self.hfNameLabel.font.lineHeight);
        self.hfNameLabel.frame = CGRectMake(x, (h - titleH) / 2.0, MAX(0, w - x - 16.0), titleH);
        self.hfSubtitleLabel.hidden = YES;
        self.hfValueLabel.hidden = YES;
        self.hfDisclosureView.hidden = YES;
    } else if (self.hfSlider) {
        CGFloat titleH = ceil(self.hfNameLabel.font.lineHeight);
        CGFloat valW = 64.0;
        self.hfNameLabel.frame = CGRectMake(lead, 10, MAX(0, w - lead - 16 - valW - 8), titleH);
        self.hfValueLabel.frame = CGRectMake(w - 16 - valW, 10, valW, titleH);
        self.hfSubtitleLabel.hidden = YES;
        self.hfDisclosureView.hidden = YES;
        self.hfSymbolView.frame = CGRectMake(14, 8, 24, 24);
        self.hfSlider.frame = CGRectMake(lead, CGRectGetMaxY(self.hfNameLabel.frame) + 6, w - lead - 16, 30);
    } else {
        CGFloat trail = self.hfShowsDisclosure || self.hfShowsCheckmark ? 36 : 16;
        CGFloat valW = self.hfValueLabel.text.length
            ? ceil([self.hfValueLabel sizeThatFits:CGSizeMake(w, h)].width) : 0;
        if (self.hfToggle) {
            [self.hfToggle sizeToFit];
            self.hfToggle.frame = CGRectMake(w - 16 - CGRectGetWidth(self.hfToggle.bounds),
                (h - CGRectGetHeight(self.hfToggle.bounds)) / 2,
                CGRectGetWidth(self.hfToggle.bounds), CGRectGetHeight(self.hfToggle.bounds));
            trail = 83;
        }
        CGFloat textW = MAX(0, w - lead - trail - (valW > 0 ? valW + 12 : 0));
        CGFloat titleH = ceil(self.hfNameLabel.font.lineHeight);
        CGFloat subH = self.hfSubtitleLabel.text.length
            ? ceil([self.hfSubtitleLabel sizeThatFits:CGSizeMake(textW, CGFLOAT_MAX)].height) : 0;
        CGFloat total = titleH + (subH > 0 ? 2 + subH : 0);
        self.hfNameLabel.frame = CGRectMake(lead, (h - total) / 2, textW, titleH);
        self.hfSubtitleLabel.frame = CGRectMake(lead, CGRectGetMaxY(self.hfNameLabel.frame) + 2,
            textW, subH);
        self.hfSymbolView.frame = CGRectMake(14, (h - 24) / 2, 24, 24);
        self.hfValueLabel.frame = CGRectMake(w - trail - valW, 0, valW, h);
        self.hfDisclosureView.hidden = !self.hfShowsDisclosure && !self.hfShowsCheckmark;
        if (self.hfShowsCheckmark) {
            self.hfDisclosureView.image = [UIImage systemImageNamed:@"checkmark" withConfiguration:
                [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold]];
            self.hfDisclosureView.tintColor = HFBlue();
            self.hfDisclosureView.frame = CGRectMake(w - 34, (h - 22) / 2, 18, 22);
        } else if (self.hfShowsDisclosure) {
            self.hfDisclosureView.image = [UIImage systemImageNamed:@"chevron.right" withConfiguration:
                [UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]];
            self.hfDisclosureView.tintColor = UIColor.tertiaryLabelColor;
            self.hfDisclosureView.frame = CGRectMake(w - 24, (h - 16) / 2, 8, 16);
        }
    }

    CGFloat sepLead = self.hfHeaderCap ? 0 : (self.hfHasSymbol ? 52 : 16);
    self.hfSeparator.frame = CGRectMake(sepLead, h - 1.0 / UIScreen.mainScreen.scale,
        w - sepLead, 1.0 / UIScreen.mainScreen.scale);
    UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:self.bounds
        byRoundingCorners:self.hfCorners cornerRadii:CGSizeMake(10, 10)];
    CAShapeLayer *mask = [CAShapeLayer layer];
    mask.path = path.CGPath;
    self.layer.mask = mask;
}
@end

// ═══════════════════════════════════════════════════════════════
// HFSettingsTableCoordinator
// ═══════════════════════════════════════════════════════════════

@interface HFSettingsTableCoordinator : NSObject <UITableViewDelegate, UITableViewDataSource>
@property (nonatomic, weak) UIViewController *controller;
@property (nonatomic, weak) UITableView *tableView;
@property (nonatomic, strong) NSArray<NSArray<NSDictionary *> *> *sections;
@property (nonatomic, strong) NSArray<NSString *> *headers;
@property (nonatomic, strong) NSArray<NSString *> *footers;
@property (nonatomic, copy) void (^selection)(NSString *identifier);
@property (nonatomic, copy) void (^toggleChanged)(NSString *key, BOOL value);
@property (nonatomic, copy) void (^sliderChanged)(NSString *key, CGFloat value, UILabel *valueLabel);
@end

@implementation HFSettingsTableCoordinator
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { (void)tv; return self.sections.count; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { (void)tv; return self.sections[s].count; }
- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv; return [self.sections[ip.section][ip.row][@"height"] doubleValue];
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv;
    NSDictionary *row = self.sections[ip.section][ip.row];
    HFSettingsCell *cell = [[HFSettingsCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.hfActionStyle = [row[@"action"] boolValue];
    cell.hfShowsDisclosure = [row[@"disclosure"] boolValue];
    cell.hfShowsCheckmark = [row[@"checked"] boolValue];
    [cell hf_setName:row[@"title"] subtitle:row[@"subtitle"] symbol:row[@"symbol"]];
    cell.hfValueLabel.text = row[@"value"];
    cell.hfSeparator.hidden = ip.row == (NSInteger)self.sections[ip.section].count - 1;
    if (ip.row == 0) cell.hfCorners |= UIRectCornerTopLeft | UIRectCornerTopRight;
    if (cell.hfSeparator.hidden) cell.hfCorners |= UIRectCornerBottomLeft | UIRectCornerBottomRight;

    if ([row[@"headerCap"] boolValue]) {
        cell.hfHeaderCap = YES;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
        cell.hfNameLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        cell.hfNameLabel.textColor = UIColor.secondaryLabelColor;
        NSString *sym = row[@"symbol"];
        if (sym.length) {
            cell.hfSymbolView.image = [UIImage systemImageNamed:sym withConfiguration:
                [UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]];
            cell.hfSymbolView.tintColor = UIColor.secondaryLabelColor;
        }
    } else if (row[@"hfToggle"]) {
        BOOL isDisabled = [row[@"hfDisabled"] boolValue];
        cell.hfToggle = [UISwitch new];
        cell.hfToggle.onTintColor = HFBlue();
        cell.hfToggle.on = [row[@"hfToggle"] boolValue];
        cell.hfToggle.enabled = !isDisabled;
        cell.hfToggle.accessibilityLabel = row[@"title"];
        [cell.hfToggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
        objc_setAssociatedObject(cell.hfToggle, "hfPrefKey", row[@"hfPrefKey"], OBJC_ASSOCIATION_COPY_NONATOMIC);
        [cell.contentView addSubview:cell.hfToggle];
        cell.contentView.alpha = isDisabled ? 0.45 : 1.0;
        cell.userInteractionEnabled = !isDisabled;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if (row[@"hfSlider"]) {
        UISlider *slider = [UISlider new];
        slider.minimumValue = [row[@"min"] floatValue];
        slider.maximumValue = [row[@"max"] floatValue];
        slider.value = [row[@"hfSlider"] floatValue];
        slider.continuous = YES;
        slider.minimumTrackTintColor = HFBlue();
        [slider addTarget:self action:@selector(sliderValueChanged:) forControlEvents:UIControlEventValueChanged];
        objc_setAssociatedObject(slider, "hfPrefKey", row[@"hfPrefKey"], OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(slider, "hfValueLabel", cell.hfValueLabel, OBJC_ASSOCIATION_ASSIGN);
        cell.hfSlider = slider;
        [cell.contentView addSubview:slider];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    return cell;
}
- (void)switchChanged:(UISwitch *)sender {
    NSString *key = objc_getAssociatedObject(sender, "hfPrefKey");
    if (self.toggleChanged && key) self.toggleChanged(key, sender.on);
}
- (void)sliderValueChanged:(UISlider *)sender {
    NSString *key = objc_getAssociatedObject(sender, "hfPrefKey");
    UILabel *valLabel = objc_getAssociatedObject(sender, "hfValueLabel");
    CGFloat rounded = round(sender.value);
    if (valLabel) {
        valLabel.text = [NSString stringWithFormat:@"%.0f pt", rounded];
    }
    if (self.sliderChanged && key) self.sliderChanged(key, rounded, valLabel);
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSString *idf = self.sections[ip.section][ip.row][@"identifier"];
    if (self.selection && idf.length) self.selection(idf);
}
- (CGFloat)tableView:(UITableView *)tv heightForHeaderInSection:(NSInteger)s {
    (void)tv;
    return s < (NSInteger)self.headers.count && self.headers[s].length ? 46 : 24;
}
- (CGFloat)tableView:(UITableView *)tv heightForFooterInSection:(NSInteger)s {
    (void)tv;
    NSString *text = s < (NSInteger)self.footers.count ? self.footers[s] : @"";
    return text.length ? UITableViewAutomaticDimension : CGFLOAT_MIN;
}
- (UIView *)labelView:(NSString *)text table:(UITableView *)tv height:(CGFloat)height header:(BOOL)header {
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, CGRectGetWidth(tv.bounds), height)];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(32, header ? height - 8 - 16 : 6,
        CGRectGetWidth(tv.bounds) - 64, header ? 16 : MAX(0, height - 10))];
    l.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    l.text = text;
    l.font = [UIFont systemFontOfSize:12];
    l.textColor = UIColor.secondaryLabelColor;
    l.numberOfLines = 0;
    l.lineBreakMode = header ? NSLineBreakByTruncatingTail : NSLineBreakByCharWrapping;
    [v addSubview:l];
    return v;
}
- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)s {
    NSString *text = s < (NSInteger)self.headers.count ? self.headers[s] : @"";
    return [self labelView:text table:tv height:[self tableView:tv heightForHeaderInSection:s] header:YES];
}
- (UIView *)tableView:(UITableView *)tv viewForFooterInSection:(NSInteger)s {
    (void)tv;
    NSString *text = s < (NSInteger)self.footers.count ? self.footers[s] : @"";
    if (!text.length) return nil;
    UITableViewHeaderFooterView *v = [[UITableViewHeaderFooterView alloc] initWithReuseIdentifier:nil];
    UILabel *l = [UILabel new];
    l.translatesAutoresizingMaskIntoConstraints = NO;
    l.text = text;
    l.font = [UIFont systemFontOfSize:12];
    l.textColor = UIColor.secondaryLabelColor;
    l.numberOfLines = 0;
    l.lineBreakMode = NSLineBreakByCharWrapping;
    [v.contentView addSubview:l];
    [NSLayoutConstraint activateConstraints:@[
        [l.leadingAnchor constraintEqualToAnchor:v.contentView.leadingAnchor constant:16],
        [l.trailingAnchor constraintEqualToAnchor:v.contentView.trailingAnchor constant:-16],
        [l.topAnchor constraintEqualToAnchor:v.contentView.topAnchor constant:6],
        [l.bottomAnchor constraintEqualToAnchor:v.contentView.bottomAnchor constant:-8],
    ]];
    return v;
}
@end

// ── 工具 ──

static UITableView *HFCreateTable(UIViewController *vc, HFSettingsTableCoordinator *coord) {
    UITableView *tv = [[UITableView alloc] initWithFrame:vc.view.bounds style:UITableViewStyleInsetGrouped];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.backgroundColor = UIColor.systemGroupedBackgroundColor;
    tv.separatorStyle = UITableViewCellSeparatorStyleNone;
    tv.estimatedRowHeight = 0;
    tv.estimatedSectionHeaderHeight = 0;
    tv.estimatedSectionFooterHeight = 32;
    tv.delegate = coord;
    tv.dataSource = coord;
    coord.controller = vc;
    coord.tableView = tv;
    vc.view.backgroundColor = tv.backgroundColor;
    [vc.view addSubview:tv];
    return tv;
}

static NSDictionary *HFRow(NSString *idf, NSString *title, NSString *subtitle,
    NSString *symbol, CGFloat h, BOOL action, BOOL disclosure) {
    return @{@"identifier": idf, @"title": title, @"subtitle": subtitle ?: @"",
        @"symbol": symbol ?: @"", @"height": @(h), @"action": @(action), @"disclosure": @(disclosure)};
}

static NSDictionary *HFHeaderCapRow(NSString *title, NSString *symbol) {
    return @{@"identifier": @"", @"title": title ?: @"", @"subtitle": @"",
        @"symbol": symbol ?: @"", @"height": @32, @"action": @NO, @"disclosure": @NO,
        @"headerCap": @YES};
}

static NSDictionary *HFSliderRow(NSString *key, NSString *title, CGFloat value, CGFloat minV, CGFloat maxV) {
    return @{
        @"identifier": key,
        @"title": title,
        @"subtitle": @"",
        @"symbol": @"",
        @"height": @68,
        @"action": @NO,
        @"disclosure": @NO,
        @"hfSlider": @(value),
        @"hfPrefKey": key,
        @"min": @(minV),
        @"max": @(maxV),
        @"value": [NSString stringWithFormat:@"%.0f pt", value],
    };
}

// ═══════════════════════════════════════════════════════════════
// 子页面 1: 数值选择器
// ═══════════════════════════════════════════════════════════════

@interface HFValueSelectController : UIViewController
@property (nonatomic, copy)   NSString *key;
@property (nonatomic, copy)   NSString *titleText;
@property (nonatomic, strong) NSArray<NSNumber *> *values;
@property (nonatomic, strong) NSArray<NSString *> *labels;
@property (nonatomic) NSInteger currentValue;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) HFSettingsTableCoordinator *coord;
@end

@implementation HFValueSelectController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.titleText;
    self.coord = [HFSettingsTableCoordinator new];
    __weak HFValueSelectController *weak = self;
    self.coord.selection = ^(NSString *idf) {
        HFValueSelectController *o = weak;
        if (!o) return;
        if (!HFBundleWritePreference(o.key, @([idf integerValue]))) return;
        [o reloadValues];
    };
    self.table = HFCreateTable(self, self.coord);
    [self reloadValues];
}
- (void)reloadValues {
    NSInteger sel = [HFBundleReadPreferences()[self.key] integerValue];
    if (![self.values containsObject:@(sel)]) sel = self.currentValue;
    self.currentValue = sel;
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger i = 0; i < self.values.count; i++) {
        NSNumber *v = self.values[i];
        NSString *label = i < self.labels.count ? self.labels[i] : v.stringValue;
        NSMutableDictionary *row = [HFRow(v.stringValue, label, nil, nil, 44, NO, NO) mutableCopy];
        row[@"checked"] = @([v integerValue] == sel);
        [rows addObject:row];
    }
    self.coord.sections = @[rows];
    [self.table reloadData];
}
@end

// ═══════════════════════════════════════════════════════════════
// 子页面 2: 触控热区调节（实时生效 + 1:1 触控红框 + 空白测试小窗）
// ═══════════════════════════════════════════════════════════════

@interface HFTouchZoneSettingsController : UIViewController
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) HFSettingsTableCoordinator *coord;
@end

@implementation HFTouchZoneSettingsController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"触控热区调节";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"默认" style:UIBarButtonItemStylePlain
        target:self action:@selector(resetTouchZones)];

    self.coord = [HFSettingsTableCoordinator new];
    __weak HFTouchZoneSettingsController *weak = self;
    self.coord.toggleChanged = ^(NSString *key, BOOL on) {
        HFTouchZoneSettingsController *o = weak;
        if (!o) return;
        HFBundleWritePreference(key, @(on));
        [o reloadValues];
    };
    self.coord.sliderChanged = ^(NSString *key, CGFloat val, UILabel *valLabel) {
        (void)valLabel;
        HFBundleWritePreference(key, @(val));
    };
    self.coord.selection = ^(NSString *idf) {
        HFTouchZoneSettingsController *o = weak;
        if (!o) return;
        if ([idf isEqualToString:@"openTestWindow"]) {
            HFBundleWritePreference(HF_KEY_SHOW_TOUCH_OVERLAY, @YES);
            [o reloadValues];
            HFBundlePostOpenTestWindow();
        } else if ([idf isEqualToString:@"resetTouchZones"]) {
            [o resetTouchZones];
        }
    };
    self.table = HFCreateTable(self, self.coord);
    [self reloadValues];
}

- (void)reloadValues {
    NSDictionary *p = HFBundleReadPreferences();

    NSMutableDictionary *rowOverlay = [HFRow(@"showOverlay", @"在真实小窗上显示触控红框",
        @"1:1 高亮顶部、底部横条与双底角可触控热区", @"rectangle.dashed", 54, NO, NO) mutableCopy];
    rowOverlay[@"hfToggle"] = @([p[HF_KEY_SHOW_TOUCH_OVERLAY] boolValue]);
    rowOverlay[@"hfPrefKey"] = HF_KEY_SHOW_TOUCH_OVERLAY;

    NSDictionary *rowTest = HFRow(@"openTestWindow", @"拉起空白测试小窗（可交互）",
        @"自动开启红框并弹出测试窗口，拖动下方滑块实时预览", @"macwindow.badge.plus", 54, YES, NO);

    NSArray *previewSec = @[rowOverlay, rowTest];

    NSArray *topSec = @[
        HFSliderRow(HF_KEY_TOP_BAR_INNER, @"小药丸内部高度（默认 24pt）", [p[HF_KEY_TOP_BAR_INNER] doubleValue], 0, 48),
        HFSliderRow(HF_KEY_TOP_BAR_OUTER, @"小药丸外部延伸（默认 14pt）", [p[HF_KEY_TOP_BAR_OUTER] doubleValue], 0, 40),
        HFSliderRow(HF_KEY_TOP_BAR_WIDTH, @"小药丸宽度（默认 88pt）", [p[HF_KEY_TOP_BAR_WIDTH] doubleValue], 44, 180),
        HFSliderRow(HF_KEY_TOP_DRAG_INNER, @"顶部拖动条内部高度（默认 24pt）", [p[HF_KEY_TOP_DRAG_INNER] doubleValue], 0, 48),
        HFSliderRow(HF_KEY_TOP_DRAG_OUTER, @"顶部拖动条外部延伸（默认 14pt）", [p[HF_KEY_TOP_DRAG_OUTER] doubleValue], 0, 40),
    ];

    NSArray *cornerSec = @[
        HFSliderRow(HF_KEY_CORNER_INNER, @"底角弧线内侧厚度（默认 16pt）", [p[HF_KEY_CORNER_INNER] doubleValue], 0, 48),
        HFSliderRow(HF_KEY_CORNER_OUTER, @"底角弧线外侧厚度（默认 24pt）", [p[HF_KEY_CORNER_OUTER] doubleValue], 0, 44),
    ];

    NSArray *bottomSec = @[
        HFSliderRow(HF_KEY_BOTTOM_BAR_INNER, @"底部横条内部高度（默认 20pt）", [p[HF_KEY_BOTTOM_BAR_INNER] doubleValue], 0, 48),
        HFSliderRow(HF_KEY_BOTTOM_BAR_OUTER, @"底部横条外部延伸（默认 18pt）", [p[HF_KEY_BOTTOM_BAR_OUTER] doubleValue], 0, 40),
        HFSliderRow(HF_KEY_BOTTOM_BAR_WIDTH, @"底部横条热区宽度（默认 96pt）", [p[HF_KEY_BOTTOM_BAR_WIDTH] doubleValue], 56, 160),
    ];

    NSArray *resetSec = @[
        HFRow(@"resetTouchZones", @"恢复默认热区", nil, @"arrow.counterclockwise", 44, YES, NO)
    ];

    self.coord.sections = @[previewSec, topSec, cornerSec, bottomSec, resetSec];
    self.coord.headers = @[@"实时预览", @"顶部拖动条热区", @"左右底角缩放热区", @"底部控制条热区", @""];
    self.coord.footers = @[
        @"开启红框后，拖动滑块会实时同步到当前悬浮窗；调好后关闭红框即可。",
        @"", @"", @"", @""
    ];
    [self.table reloadData];
}

- (void)resetTouchZones {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"恢复默认热区"
        message:@"确定要将小药丸、顶部拖动条、底角及底部控制条热区恢复为默认值吗？"
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) w = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"恢复默认" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        (void)a;
        HFBundleWritePreferences(@{
            HF_KEY_TOP_BAR_INNER:    @24.0,
            HF_KEY_TOP_BAR_OUTER:    @14.0,
            HF_KEY_TOP_BAR_WIDTH:    @88.0,
            HF_KEY_TOP_DRAG_INNER:   @24.0,
            HF_KEY_TOP_DRAG_OUTER:   @14.0,
            HF_KEY_CORNER_INNER:     @16.0,
            HF_KEY_CORNER_OUTER:     @24.0,
            HF_KEY_BOTTOM_BAR_INNER: @20.0,
            HF_KEY_BOTTOM_BAR_OUTER: @18.0,
            HF_KEY_BOTTOM_BAR_WIDTH: @96.0,
        });
        [w reloadValues];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end

// ═══════════════════════════════════════════════════════════════
// 子页面 3: 顶部小药丸编辑（默认窗口 / 较小窗口 两档独立配置与拖拽排序）
// ═══════════════════════════════════════════════════════════════

@interface HFPillEditorController : UIViewController <UITableViewDelegate, UITableViewDataSource>
@property (nonatomic, strong) UISegmentedControl *tierSegment;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSMutableArray<NSString *> *enabledItems;
@property (nonatomic, strong) NSMutableArray<NSString *> *disabledItems;
@end

@implementation HFPillEditorController

+ (NSArray<NSString *> *)allPillItemIDs {
    return @[@"dock", @"mini", @"dismiss", @"close", @"fullscreen"];
}

+ (NSDictionary<NSString *, NSDictionary *> *)pillItemMeta {
    return @{
        @"dock":       @{@"title": @"靠边收起", @"symbol": @"arrow.left.and.right"},
        @"mini":       @{@"title": @"切换迷你小窗", @"symbol": @"arrow.down"},
        @"dismiss":    @{@"title": @"收起小药丸", @"symbol": @"chevron.up"},
        @"close":      @{@"title": @"关闭浮窗", @"symbol": @"xmark"},
        @"fullscreen": @{@"title": @"切回全屏", @"symbol": @"arrow.up.left.and.arrow.down.right"},
    };
}

- (NSString *)currentPrefKey {
    return (self.tierSegment.selectedSegmentIndex == 0) ? HF_KEY_PILL_BUTTONS_NORMAL : HF_KEY_PILL_BUTTONS_COMPACT;
}

- (NSArray<NSString *> *)defaultItemsForCurrentTier {
    return (self.tierSegment.selectedSegmentIndex == 0)
        ? @[@"dock", @"mini", @"dismiss", @"close", @"fullscreen"]
        : @[@"dock", @"mini", @"close"];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"顶部小药丸编辑";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"默认" style:UIBarButtonItemStylePlain
        target:self action:@selector(resetCurrentTier)];

    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, CGRectGetWidth(self.view.bounds), 56)];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.tierSegment = [[UISegmentedControl alloc] initWithItems:@[@"默认窗口", @"较小窗口"]];
    self.tierSegment.selectedSegmentIndex = 0;
    self.tierSegment.frame = CGRectMake(16, 12, CGRectGetWidth(self.view.bounds) - 32, 32);
    self.tierSegment.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.tierSegment addTarget:self action:@selector(tierChanged:) forControlEvents:UIControlEventValueChanged];
    [header addSubview:self.tierSegment];

    self.tableView = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    self.tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.delegate = self;
    self.tableView.dataSource = self;
    self.tableView.tableHeaderView = header;
    [self.tableView setEditing:YES animated:NO];
    [self.view addSubview:self.tableView];

    [self reloadTierData];
}

- (void)tierChanged:(UISegmentedControl *)sender {
    (void)sender;
    [self reloadTierData];
}

- (void)reloadTierData {
    NSDictionary *prefs = HFBundleReadPreferences();
    NSArray *saved = prefs[[self currentPrefKey]];
    if (![saved isKindOfClass:[NSArray class]] || saved.count == 0) {
        saved = [self defaultItemsForCurrentTier];
    }
    NSArray<NSString *> *allIDs = [HFPillEditorController allPillItemIDs];
    self.enabledItems = [NSMutableArray array];
    for (id item in saved) {
        if ([item isKindOfClass:[NSString class]] && [allIDs containsObject:item] && ![self.enabledItems containsObject:item]) {
            [self.enabledItems addObject:item];
        }
    }
    self.disabledItems = [NSMutableArray array];
    for (NSString *item in allIDs) {
        if (![self.enabledItems containsObject:item]) {
            [self.disabledItems addObject:item];
        }
    }
    [self.tableView reloadData];
}

- (void)saveCurrentTier {
    HFBundleWritePreference([self currentPrefKey], [self.enabledItems copy]);
}

- (void)resetCurrentTier {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"恢复当前档位默认"
        message:@"确定要将当前档位的顶部小药丸按钮及顺序恢复为默认配置吗？"
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) w = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"恢复默认" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        (void)a;
        HFBundleWritePreference([w currentPrefKey], [w defaultItemsForCurrentTier]);
        [w reloadTierData];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { (void)tv; return 2; }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    (void)tv;
    return (section == 0) ? self.enabledItems.count : self.disabledItems.count;
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)section {
    (void)tv;
    return (section == 0) ? @"已显示按钮（按住右侧拖动排序）" : @"可添加按钮";
}

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)section {
    (void)tv;
    if (section == 1) {
        return @"窗口缩小到较窄尺寸时将自动切换为「较小窗口」档位；两档均可自由增删与调整顺序，实时生效。";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"HFPillItemCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"HFPillItemCell"];
    }
    NSString *itemID = (ip.section == 0) ? self.enabledItems[ip.row] : self.disabledItems[ip.row];
    NSDictionary *meta = [HFPillEditorController pillItemMeta][itemID];
    cell.textLabel.text = meta[@"title"] ?: itemID;
    cell.textLabel.font = [UIFont systemFontOfSize:15];
    cell.imageView.image = [UIImage systemImageNamed:meta[@"symbol"] ?: @"circle"];
    cell.imageView.tintColor = HFBlue();
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tv editingStyleForRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv;
    if (ip.section == 0) {
        return (self.enabledItems.count > 1) ? UITableViewCellEditingStyleDelete : UITableViewCellEditingStyleNone;
    }
    return UITableViewCellEditingStyleInsert;
}

- (BOOL)tableView:(UITableView *)tv shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv; (void)ip; return YES;
}

- (BOOL)tableView:(UITableView *)tv canMoveRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv;
    return (ip.section == 0);
}

- (NSIndexPath *)tableView:(UITableView *)tv targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)src toProposedIndexPath:(NSIndexPath *)dst {
    (void)tv; (void)src;
    if (dst.section != 0) {
        return [NSIndexPath indexPathForRow:MAX(0, (NSInteger)self.enabledItems.count - 1) inSection:0];
    }
    return dst;
}

- (void)tableView:(UITableView *)tv moveRowAtIndexPath:(NSIndexPath *)src toIndexPath:(NSIndexPath *)dst {
    (void)tv;
    if (src.section != 0 || dst.section != 0 || src.row == dst.row) return;
    NSString *item = self.enabledItems[src.row];
    [self.enabledItems removeObjectAtIndex:src.row];
    [self.enabledItems insertObject:item atIndex:dst.row];
    [self saveCurrentTier];
}

- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip {
    if (style == UITableViewCellEditingStyleDelete && ip.section == 0 && self.enabledItems.count > 1) {
        NSString *item = self.enabledItems[ip.row];
        [self.enabledItems removeObjectAtIndex:ip.row];
        [self.disabledItems addObject:item];
        [self saveCurrentTier];
        [tv reloadData];
    } else if (style == UITableViewCellEditingStyleInsert && ip.section == 1) {
        NSString *item = self.disabledItems[ip.row];
        [self.disabledItems removeObjectAtIndex:ip.row];
        [self.enabledItems addObject:item];
        [self saveCurrentTier];
        [tv reloadData];
    }
}

@end

// ═══════════════════════════════════════════════════════════════
// 子页面 4: 通知打开小窗（横幅通知 + 通知中心独立配置）
// ═══════════════════════════════════════════════════════════════

static NSString *HFNotifHoldModeLabel(NSInteger mode) {
    switch (mode) {
        case 1: return @"仅长按";
        case 2: return @"长按并下拉松手打开";
        case 3: return @"长按并下拉直接打开";
        case 4: return @"下滑直接打开";
        default: return @"关闭";
    }
}

@interface HFNotificationFloatSettingsController : UIViewController
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) HFSettingsTableCoordinator *coord;
@end

@implementation HFNotificationFloatSettingsController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"通知打开小窗";
    self.coord = [HFSettingsTableCoordinator new];
    __weak HFNotificationFloatSettingsController *weak = self;
    self.coord.toggleChanged = ^(NSString *key, BOOL on) {
        HFNotificationFloatSettingsController *o = weak;
        if (!o) return;
        HFBundleWritePreference(key, @(on));
        [o reloadValues];
    };
    self.coord.selection = ^(NSString *idf) {
        HFNotificationFloatSettingsController *o = weak;
        if (!o) return;
        if ([idf isEqualToString:@"notifWindowStyle"]) {
            HFValueSelectController *vc = [HFValueSelectController new];
            vc.key = HF_KEY_NOTIF_MINI_WINDOW;
            vc.titleText = @"默认浮窗形态";
            vc.values = @[@0, @1];
            vc.labels = @[@"展开浮窗 (默认)", @"迷你小窗"];
            vc.currentValue = 0;
            [o.navigationController pushViewController:vc animated:YES];
        } else if ([idf isEqualToString:@"bannerHoldMode"]) {
            HFValueSelectController *vc = [HFValueSelectController new];
            vc.key = HF_KEY_NOTIF_BANNER_HOLD_MODE;
            vc.titleText = @"横幅手势触发方式";
            vc.values = @[@0, @1, @2, @3, @4];
            vc.labels = @[@"关闭", @"仅长按", @"长按并下拉松手打开 (默认)", @"长按并下拉直接打开", @"下滑直接打开"];
            vc.currentValue = 2;
            [o.navigationController pushViewController:vc animated:YES];
        } else if ([idf isEqualToString:@"ncHoldMode"]) {
            HFValueSelectController *vc = [HFValueSelectController new];
            vc.key = HF_KEY_NOTIF_NC_HOLD_MODE;
            vc.titleText = @"通知中心长按触发方式";
            vc.values = @[@0, @1, @2, @3];
            vc.labels = @[@"关闭", @"仅长按", @"长按并下拉松手打开 (默认)", @"长按并下拉直接打开"];
            vc.currentValue = 2;
            [o.navigationController pushViewController:vc animated:YES];
        }
    };
    self.table = HFCreateTable(self, self.coord);
    [self reloadValues];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadValues];
}

- (void)reloadValues {
    NSDictionary *p = HFBundleReadPreferences();
    BOOL miniMode = [p[HF_KEY_NOTIF_MINI_WINDOW] boolValue];
    BOOL bannerTap = [p[HF_KEY_NOTIF_BANNER_TAP] boolValue];
    NSInteger bannerHold = [p[HF_KEY_NOTIF_BANNER_HOLD_MODE] integerValue];
    BOOL ncTap = [p[HF_KEY_NOTIF_NC_TAP] boolValue];
    NSInteger ncHold = [p[HF_KEY_NOTIF_NC_HOLD_MODE] integerValue];

    NSMutableDictionary *rowStyle = [HFRow(@"notifWindowStyle", @"默认浮窗形态",
        @"从通知拉起时默认使用的浮窗尺寸", @"macwindow", 52, NO, YES) mutableCopy];
    rowStyle[@"value"] = miniMode ? @"迷你小窗" : @"展开浮窗";

    NSMutableDictionary *rowBannerTap = [HFRow(@"bannerTap", @"点击直接以小窗打开",
        @"轻点顶部横幅通知直接以浮窗打开", @"hand.tap", 50, NO, NO) mutableCopy];
    rowBannerTap[@"hfToggle"] = @(bannerTap);
    rowBannerTap[@"hfPrefKey"] = HF_KEY_NOTIF_BANNER_TAP;

    NSMutableDictionary *rowBannerHold = [HFRow(@"bannerHoldMode", @"长按/下滑触发方式",
        @"支持下滑直接打开，上滑收起与长按预览互不冲突", @"hand.point.up.left", 52, NO, YES) mutableCopy];
    rowBannerHold[@"value"] = HFNotifHoldModeLabel(bannerHold);

    NSMutableDictionary *rowNCTap = [HFRow(@"ncTap", @"点击直接以小窗打开",
        @"点击堆叠通知组仍走原生展开，展开后生效", @"hand.tap", 50, NO, NO) mutableCopy];
    rowNCTap[@"hfToggle"] = @(ncTap);
    rowNCTap[@"hfPrefKey"] = HF_KEY_NOTIF_NC_TAP;

    NSMutableDictionary *rowNCHold = [HFRow(@"ncHoldMode", @"长按触发方式",
        @"长按 0.25s 抓取后下拉，不干扰列表正常滚动", @"hand.point.up.left", 52, NO, YES) mutableCopy];
    rowNCHold[@"value"] = HFNotifHoldModeLabel(ncHold);

    self.coord.sections = @[
        @[rowStyle],
        @[rowBannerTap, rowBannerHold],
        @[rowNCTap, rowNCHold],
    ];
    self.coord.headers = @[@"通用设置", @"横幅通知", @"通知中心"];
    self.coord.footers = @[
        @"锁屏状态下不会触发；目标 App 已处于全屏前台时自动跳过拦截。",
        @"横幅通知与通知中心可分别独立配置点击和长按触发方式。",
        @"触发后自动收起横幅或通知中心，并优先尝试直达对应通知页面。",
    ];
    [self.table reloadData];
}

@end

// ═══════════════════════════════════════════════════════════════
// 子页面：深色模式设置（侧边栏 & 窗口遮罩，三段分段控件：自动 / 浅色 / 深色）
// ═══════════════════════════════════════════════════════════════

static NSString *HFAppearanceModeLabel(NSInteger mode) {
    if (mode == 1) return @"浅色";
    if (mode == 2) return @"深色";
    return @"自动";
}

@interface HFAppearanceModeSettingsController : UITableViewController
@end

@implementation HFAppearanceModeSettingsController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"深色模式设置";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv {
    (void)tv;
    return 1;
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    (void)tv; (void)section;
    return 2;
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)section {
    (void)tv; (void)section;
    return @"外观模式";
}

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)section {
    (void)tv; (void)section;
    return @"分别控制侧边栏毛玻璃与小窗半透明过渡遮罩的深浅色外观，实时生效。";
}

- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv; (void)ip;
    return 56.0;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv;
    NSDictionary *p = HFBundleReadPreferences();
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    BOOL isSidebar = (ip.row == 0);
    NSString *key = isSidebar ? HF_KEY_SIDEBAR_APPEARANCE_MODE : HF_KEY_WINDOW_MASK_APPEARANCE_MODE;
    NSInteger mode = [p[key] integerValue];
    if (mode < 0 || mode > 2) mode = 0;

    UILabel *lbl = [UILabel new];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    lbl.font = [UIFont systemFontOfSize:15];
    lbl.textColor = UIColor.labelColor;
    lbl.text = isSidebar ? @"侧边栏" : @"窗口遮罩";

    UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:@[@"自动", @"浅色", @"深色"]];
    seg.translatesAutoresizingMaskIntoConstraints = NO;
    seg.selectedSegmentIndex = mode;
    objc_setAssociatedObject(seg, "hfModeKey", key, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [seg addTarget:self action:@selector(_segmentChanged:) forControlEvents:UIControlEventValueChanged];

    [cell.contentView addSubview:lbl];
    [cell.contentView addSubview:seg];

    [NSLayoutConstraint activateConstraints:@[
        [lbl.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
        [lbl.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],

        [seg.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
        [seg.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
        [seg.widthAnchor constraintEqualToConstant:176.0],
        [seg.leadingAnchor constraintGreaterThanOrEqualToAnchor:lbl.trailingAnchor constant:12.0],
    ]];
    return cell;
}

- (void)_segmentChanged:(UISegmentedControl *)seg {
    NSString *key = objc_getAssociatedObject(seg, "hfModeKey");
    if (key.length) {
        HFBundleWritePreference(key, @(seg.selectedSegmentIndex));
    }
}

@end

// ═══════════════════════════════════════════════════════════════
// 大类子页面（主页入口点击进入，数据由主控制器按分组提供）
// ═══════════════════════════════════════════════════════════════

@interface HFGroupSettingsController : UIViewController
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) HFSettingsTableCoordinator *coord;
@property (nonatomic, copy) NSString *pageTitle;
@property (nonatomic, copy) NSDictionary *(^dataBuilder)(void);
@property (nonatomic, copy) void (^selectionHandler)(NSString *idf);
@end

@implementation HFGroupSettingsController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.pageTitle;
    self.coord = [HFSettingsTableCoordinator new];
    __weak HFGroupSettingsController *weak = self;
    self.coord.selection = ^(NSString *idf) {
        HFGroupSettingsController *o = weak;
        if (o && o.selectionHandler) o.selectionHandler(idf);
    };
    self.coord.toggleChanged = ^(NSString *key, BOOL on) {
        HFBundleWritePreference(key, @(on));
        [weak reloadValues];
    };
    self.coord.sliderChanged = ^(NSString *key, CGFloat value, UILabel *valueLabel) {
        (void)valueLabel;
        HFBundleWritePreference(key, @(value));
    };
    self.table = HFCreateTable(self, self.coord);
    [self reloadValues];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadValues];
}

- (void)reloadValues {
    NSDictionary *data = self.dataBuilder ? self.dataBuilder() : nil;
    self.coord.sections = data[@"sections"] ?: @[];
    self.coord.headers = data[@"headers"] ?: @[];
    self.coord.footers = data[@"footers"] ?: @[];
    [self.table reloadData];
}

@end

// ═══════════════════════════════════════════════════════════════
// HFSettingsController — 主设置页
// ═══════════════════════════════════════════════════════════════

@interface HFSettingsController ()
@property (nonatomic, strong) UITableView *settingsTable;
@property (nonatomic, strong) HFSettingsTableCoordinator *coord;
@property (nonatomic, strong) HFAboutHeaderView *aboutHeader;
@end

@implementation HFSettingsController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = HFTitleForSettings();
    // 主页导航栏不显示 “HyperFloat” 设置项名称（大字标题保留）
    HFNavItem(self).title = @"";
    HFNavItem(self).backBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:self.title style:UIBarButtonItemStylePlain target:nil action:NULL];

    HFNavItem(self).rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithTitle:@"注销" style:UIBarButtonItemStylePlain
            target:self action:@selector(respring)],
        [[UIBarButtonItem alloc] initWithTitle:@"重置" style:UIBarButtonItemStylePlain
            target:self action:@selector(resetAll)]
    ];
    for (UIBarButtonItem *btn in HFNavItem(self).rightBarButtonItems)
        [btn setTitleTextAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:17]} forState:UIControlStateNormal];

    self.coord = [HFSettingsTableCoordinator new];
    __weak HFSettingsController *weak = self;
    self.coord.selection = ^(NSString *idf) { [weak handleSelect:idf]; };
    self.coord.toggleChanged = ^(NSString *key, BOOL on) {
        HFSettingsController *o = weak;
        if (!o) return;
        if (!HFBundleWritePreference(key, @(on))) return;
        [o reloadValues];
    };
    self.settingsTable = HFCreateTable(self, self.coord);
    [self reloadValues];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    HFNavCtrl(self).navigationBar.tintColor = HFBlue();
    [self reloadValues];
}

// 构建全部分组数据（供大类子页面按需取用）
- (NSDictionary *)allSettingsData {
    NSDictionary *p = HFBundleReadPreferences();

    // ── 窗口行为 ──
    NSMutableDictionary *rowSingle = [HFRow(@"singleMode", @"单小窗兼容模式",
        @"仅保留单浮窗，还原1.0.5单窗稳定体验", @"rectangle", 50, NO, NO) mutableCopy];
    rowSingle[@"hfToggle"] = @([p[HF_KEY_SINGLE_WINDOW_MODE] boolValue]);
    rowSingle[@"hfPrefKey"] = HF_KEY_SINGLE_WINDOW_MODE;

    NSInteger maxW = [p[HF_KEY_MAX_WINDOWS] integerValue];
    if (maxW < 1 || maxW > 8) maxW = 4;
    NSMutableDictionary *rowMax = [HFRow(@"maxWindows", @"最大浮窗数",
        [NSString stringWithFormat:@"当前 %ld 个", (long)maxW],
        @"rectangle.stack", 50, NO, YES) mutableCopy];
    rowMax[@"value"] = [@(maxW) stringValue];

    NSMutableDictionary *rowSwitcher = [HFRow(@"switcher", @"多任务长按唤醒",
        @"在后台卡片上长按弹出浮窗菜单", @"hand.point.up.left", 50, NO, NO) mutableCopy];
    rowSwitcher[@"hfToggle"] = @([p[HF_KEY_SWITCHER_LONGPRESS] boolValue]);
    rowSwitcher[@"hfPrefKey"] = HF_KEY_SWITCHER_LONGPRESS;

    NSMutableDictionary *rowIconMenu = [HFRow(@"iconMenu", @"桌面图标长按菜单",
        @"在应用图标快捷菜单中添加 Float 入口", @"app.badge", 50, NO, NO) mutableCopy];
    rowIconMenu[@"hfToggle"] = @([p[HF_KEY_ICON_MENU_ENABLED] boolValue]);
    rowIconMenu[@"hfPrefKey"] = HF_KEY_ICON_MENU_ENABLED;

    // ── 外观显示 ──
    NSInteger cr = [p[HF_KEY_CORNER_RADIUS] integerValue];
    if (cr < 0 || cr > 40) cr = 28;
    NSMutableDictionary *rowCR = [HFRow(@"cornerRadius", @"浮窗圆角",
        [NSString stringWithFormat:@"%ld pt", (long)cr],
        @"circle", 50, NO, YES) mutableCopy];
    rowCR[@"value"] = [@(cr) stringValue];

    NSInteger mw = [p[HF_KEY_MINI_WINDOW_WIDTH] integerValue];
    if (mw < 60 || mw > 200) mw = 110;
    NSMutableDictionary *rowMW = [HFRow(@"miniWidth", @"迷你窗宽度",
        [NSString stringWithFormat:@"%ld pt", (long)mw],
        @"rectangle.compress.vertical", 50, NO, YES) mutableCopy];
    rowMW[@"value"] = [@(mw) stringValue];

    NSInteger swScale = [p[HF_KEY_SWITCHER_ICON_SCALE] integerValue];
    if (swScale < 25 || swScale > 200) swScale = 100;
    NSMutableDictionary *rowSwitcherIconScale = [HFRow(@"switcherIconScale", @"多任务长按图标大小",
        [NSString stringWithFormat:@"%ld%%", (long)swScale],
        @"arrow.up.left.and.arrow.down.right.circle", 50, NO, YES) mutableCopy];
    rowSwitcherIconScale[@"value"] = [NSString stringWithFormat:@"%ld%%", (long)swScale];

    NSMutableDictionary *rowBlur = [HFRow(@"blur", @"模糊背景",
        nil, @"circle.lefthalf.filled", 44, NO, NO) mutableCopy];
    rowBlur[@"hfToggle"] = @([p[HF_KEY_BLUR_BACKGROUND] boolValue]);
    rowBlur[@"hfPrefKey"] = HF_KEY_BLUR_BACKGROUND;

    NSMutableDictionary *rowKeepInNC = [HFRow(@"keepInNC", @"通知中心保留小窗",
        nil, @"bell", 44, NO, NO) mutableCopy];
    rowKeepInNC[@"hfToggle"] = @([p[HF_KEY_KEEP_IN_NC] boolValue]);
    rowKeepInNC[@"hfPrefKey"] = HF_KEY_KEEP_IN_NC;

    NSMutableDictionary *rowKeepInCC = [HFRow(@"keepInCC", @"控制中心保留小窗",
        nil, @"switch.2", 44, NO, NO) mutableCopy];
    rowKeepInCC[@"hfToggle"] = @([p[HF_KEY_KEEP_IN_CC] boolValue]);
    rowKeepInCC[@"hfPrefKey"] = HF_KEY_KEEP_IN_CC;

    NSMutableDictionary *rowFreeResize = [HFRow(@"freeResize", @"自由小窗",
        @"等比居中填充裁切", @"aspectratio", 50, NO, NO) mutableCopy];
    rowFreeResize[@"hfToggle"] = @([p[HF_KEY_FREE_RESIZE] boolValue]);
    rowFreeResize[@"hfPrefKey"] = HF_KEY_FREE_RESIZE;

    BOOL kbdInWindowOn = [p[HF_KEY_KEYBOARD_IN_WINDOW] boolValue];
    NSMutableDictionary *rowKbd = [HFRow(@"kbdInWindow", @"输入法在小窗内显示",
        @"关闭时使用全屏大尺寸键盘，开启后随小窗缩放", @"keyboard", 50, NO, NO) mutableCopy];
    rowKbd[@"hfToggle"] = @(kbdInWindowOn);
    rowKbd[@"hfPrefKey"] = HF_KEY_KEYBOARD_IN_WINDOW;

    NSMutableDictionary *rowKbdForceStretch = [HFRow(@"kbdForceStretch", @"输入法强制拉伸",
        @"关闭时一些情况输入法仍小窗内显示", @"arrow.up.left.and.arrow.down.right", 50, NO, NO) mutableCopy];
    rowKbdForceStretch[@"hfToggle"] = @(kbdInWindowOn ? NO : [p[HF_KEY_KEYBOARD_FORCE_STRETCH] boolValue]);
    rowKbdForceStretch[@"hfPrefKey"] = HF_KEY_KEYBOARD_FORCE_STRETCH;
    rowKbdForceStretch[@"hfDisabled"] = @(kbdInWindowOn);

    NSMutableDictionary *rowNewSwipeUpClose = [HFRow(@"newSwipeUpCloseAnim", @"启用新版小窗上滑关闭动画",
        @"开启后上滑关闭小窗采用惯性缩小渐隐动效", @"arrow.up.circle", 50, NO, NO) mutableCopy];
    rowNewSwipeUpClose[@"hfToggle"] = @([p[HF_KEY_NEW_SWIPE_UP_CLOSE_ANIM] boolValue]);
    rowNewSwipeUpClose[@"hfPrefKey"] = HF_KEY_NEW_SWIPE_UP_CLOSE_ANIM;

    NSMutableDictionary *rowFullscreenExpandAnim = [HFRow(@"fullscreenExpandAnim", @"启用小窗展开全屏动画",
        @"开启后小窗放大全屏采用 iOS 原生展开动效，且不遮挡其他小窗", @"arrow.up.left.and.arrow.down.right.circle", 50, NO, NO) mutableCopy];
    rowFullscreenExpandAnim[@"hfToggle"] = @([p[HF_KEY_FULLSCREEN_EXPAND_ANIM] boolValue]);
    rowFullscreenExpandAnim[@"hfPrefKey"] = HF_KEY_FULLSCREEN_EXPAND_ANIM;

    NSInteger sbMode = [p[HF_KEY_SIDEBAR_APPEARANCE_MODE] integerValue];
    NSInteger maskMode = [p[HF_KEY_WINDOW_MASK_APPEARANCE_MODE] integerValue];
    NSMutableDictionary *rowDarkMode = [HFRow(@"appearanceModeSettings", @"深色模式设置",
        @"独立控制侧边栏与窗口遮罩的自动/浅色/深色外观", @"circle.righthalf.filled", 52, NO, YES) mutableCopy];
    rowDarkMode[@"value"] = [NSString stringWithFormat:@"%@ / %@", HFAppearanceModeLabel(sbMode), HFAppearanceModeLabel(maskMode)];

    // ── 界面定制 ──
    NSInteger tzMode = [p[HF_KEY_TOUCH_ZONE_MODE] integerValue];
    if (tzMode < 0 || tzMode > 1) tzMode = 1;
    NSMutableDictionary *rowTouchZoneMode = [HFRow(@"touchZoneMode", @"触控热区机制",
        @"切换热区防透传方式，实时生效", @"hand.point.up.left", 52, NO, YES) mutableCopy];
    rowTouchZoneMode[@"value"] = (tzMode == 1) ? @"新版 (完全透明)" : @"旧版 (微透明)";

    BOOL overlayOn = [p[HF_KEY_SHOW_TOUCH_OVERLAY] boolValue];
    NSMutableDictionary *rowTouchZones = [HFRow(@"touchZones", @"触控热区调节",
        @"调节顶部/底部/底角热区并支持 1:1 红框测试", @"slider.horizontal.3", 52, NO, YES) mutableCopy];
    rowTouchZones[@"value"] = overlayOn ? @"红框开" : @"";

    NSArray *normalPill = [p[HF_KEY_PILL_BUTTONS_NORMAL] isKindOfClass:[NSArray class]] ? p[HF_KEY_PILL_BUTTONS_NORMAL] : @[@"dock", @"mini", @"dismiss", @"close", @"fullscreen"];
    NSArray *compactPill = [p[HF_KEY_PILL_BUTTONS_COMPACT] isKindOfClass:[NSArray class]] ? p[HF_KEY_PILL_BUTTONS_COMPACT] : @[@"dock", @"mini", @"close"];
    NSMutableDictionary *rowPillEditor = [HFRow(@"pillEditor", @"顶部小药丸编辑",
        @"自定义默认窗口与较小窗口的按钮及顺序", @"capsule.portrait", 52, NO, YES) mutableCopy];
    rowPillEditor[@"value"] = [NSString stringWithFormat:@"%lu / %lu", (unsigned long)normalPill.count, (unsigned long)compactPill.count];

    NSMutableDictionary *rowSide = [HFRow(@"sideDocking", @"侧边吸附",
        nil, @"arrow.left.and.right.square", 44, NO, NO) mutableCopy];
    rowSide[@"hfToggle"] = @([p[HF_KEY_SIDE_DOCKING] boolValue]);
    rowSide[@"hfPrefKey"] = HF_KEY_SIDE_DOCKING;

    NSMutableDictionary *rowDisableBottomQuickClose = [HFRow(@"disableBottomBarQuickClose", @"禁用底部横条快速上滑关闭小窗",
        nil, @"arrow.up.to.line", 44, NO, NO) mutableCopy];
    rowDisableBottomQuickClose[@"hfToggle"] = @([p[HF_KEY_DISABLE_BOTTOM_BAR_QUICK_CLOSE] boolValue]);
    rowDisableBottomQuickClose[@"hfPrefKey"] = HF_KEY_DISABLE_BOTTOM_BAR_QUICK_CLOSE;

    NSMutableDictionary *rowTapTopSideMini = [HFRow(@"tapTopBarSideMini", @"点击小药丸左右空白处缩小窗口",
        nil, @"hand.tap", 44, NO, NO) mutableCopy];
    rowTapTopSideMini[@"hfToggle"] = @([p[HF_KEY_TAP_TOP_BAR_SIDE_MINI] boolValue]);
    rowTapTopSideMini[@"hfPrefKey"] = HF_KEY_TAP_TOP_BAR_SIDE_MINI;

    NSMutableDictionary *rowFlingTopCornerMini = [HFRow(@"flingTopCornerMini", @"小药丸轻拖到左右上角缩小窗口",
        nil, @"arrow.left.and.right", 44, NO, NO) mutableCopy];
    rowFlingTopCornerMini[@"hfToggle"] = @([p[HF_KEY_FLING_TOP_CORNER_MINI] boolValue]);
    rowFlingTopCornerMini[@"hfPrefKey"] = HF_KEY_FLING_TOP_CORNER_MINI;

    NSMutableDictionary *rowDoubleTapMiniFullscreen = [HFRow(@"doubleTapMiniFullscreen", @"双击迷你小窗全屏打开",
        nil, @"arrow.up.left.and.arrow.down.right", 44, NO, NO) mutableCopy];
    rowDoubleTapMiniFullscreen[@"hfToggle"] = @([p[HF_KEY_DOUBLE_TAP_MINI_FULLSCREEN] boolValue]);
    rowDoubleTapMiniFullscreen[@"hfPrefKey"] = HF_KEY_DOUBLE_TAP_MINI_FULLSCREEN;

    NSInteger dtMs = [p[HF_KEY_DOUBLE_TAP_MINI_INTERVAL_MS] integerValue];
    if (dtMs < 50 || dtMs > 500) dtMs = 200;
    NSMutableDictionary *rowDoubleTapMiniInterval = [HFRow(@"doubleTapMiniInterval", @"双击判定时间",
        nil,
        @"timer", 44, NO, YES) mutableCopy];
    rowDoubleTapMiniInterval[@"value"] = [NSString stringWithFormat:@"%.2f s", dtMs / 1000.0];

    NSMutableDictionary *rowGesture = [HFRow(@"gesture", @"底部上滑唤起手势",
        nil, @"hand.draw", 44, NO, NO) mutableCopy];
    rowGesture[@"hfToggle"] = @([p[HF_KEY_GESTURE_ENABLED] boolValue]);
    rowGesture[@"hfPrefKey"] = HF_KEY_GESTURE_ENABLED;

    BOOL notifAnyOn = [p[HF_KEY_NOTIF_BANNER_TAP] boolValue]
                   || [p[HF_KEY_NOTIF_BANNER_HOLD_MODE] integerValue] > 0
                   || [p[HF_KEY_NOTIF_NC_TAP] boolValue]
                   || [p[HF_KEY_NOTIF_NC_HOLD_MODE] integerValue] > 0;
    NSMutableDictionary *rowNotifFloat = [HFRow(@"notifFloat", @"通知打开小窗",
        @"横幅通知与通知中心点击/长按拉起浮窗", @"bell.badge", 52, NO, YES) mutableCopy];
    rowNotifFloat[@"value"] = notifAnyOn ? @"已开启" : @"已关闭";

    BOOL sidebarOn = [p[HF_KEY_SIDEBAR_ENABLED] boolValue];
    NSMutableDictionary *rowSidebar = [HFRow(@"sidebarSettings", @"侧边栏设置",
        @"边缘侧边条呼出小窗、位置锁定、外观与应用管理", @"sidebar.left", 52, NO, YES) mutableCopy];
    rowSidebar[@"value"] = sidebarOn ? @"已开启" : @"已关闭";

    // ── 各分组装配（按新分类整理） ──
    NSArray *windowSec     = @[rowSingle, rowMax, rowFreeResize, rowSide, rowDoubleTapMiniFullscreen, rowDoubleTapMiniInterval, rowDisableBottomQuickClose, rowTapTopSideMini, rowFlingTopCornerMini];
    NSArray *invokeSec     = @[rowSidebar, rowNotifFloat, rowGesture, rowSwitcher, rowIconMenu];
    NSArray *appearanceSec = @[rowDarkMode, rowCR, rowMW, rowSwitcherIconScale, rowBlur, rowKeepInNC, rowKeepInCC, rowKbd, rowKbdForceStretch, rowNewSwipeUpClose, rowFullscreenExpandAnim];
    NSArray *customizeSec  = @[rowTouchZoneMode, rowTouchZones, rowPillEditor];

    // ── 兼容性 ──
    NSMutableDictionary *rowCam = [HFRow(@"cameraBg", @"相机后台兼容",
        @"允许浮窗内 App 在后台继续使用相机", @"camera",
        50, NO, NO) mutableCopy];
    rowCam[@"hfToggle"] = @([p[HF_KEY_CAMERA_BACKGROUND] boolValue]);
    rowCam[@"hfPrefKey"] = HF_KEY_CAMERA_BACKGROUND;

    NSMutableDictionary *rowFG = [HFRow(@"forceFG", @"强制前台保持",
        @"防止系统休眠或切换时回收浮窗", @"bolt",
        50, NO, NO) mutableCopy];
    rowFG[@"hfToggle"] = @([p[HF_KEY_FORCE_FOREGROUND] boolValue]);
    rowFG[@"hfPrefKey"] = HF_KEY_FORCE_FOREGROUND;

    NSMutableDictionary *rowScene = [HFRow(@"customScene", @"自定义 Scene 托管",
        @"主场景不可用时使用独立 Scene 渲染浮窗", @"rectangle.3.group",
        50, NO, NO) mutableCopy];
    rowScene[@"hfToggle"] = @([p[HF_KEY_CUSTOM_SCENE] boolValue]);
    rowScene[@"hfPrefKey"] = HF_KEY_CUSTOM_SCENE;

    NSArray *compat = @[rowCam, rowFG, rowScene];

    // ── 调试与日志 ──
    NSMutableDictionary *rowLog = [HFRow(@"debugLog", @"启用调试日志",
        @"默认关闭，需要排查问题时开启", @"doc.text.magnifyingglass", 50, NO, NO) mutableCopy];
    rowLog[@"hfToggle"] = @([p[HF_KEY_DEBUG_LOG_ENABLED] boolValue]);
    rowLog[@"hfPrefKey"] = HF_KEY_DEBUG_LOG_ENABLED;

    NSArray *debugSec = @[
        rowLog,
        HFRow(@"copyLogDir", @"复制日志目录", nil, @"folder", 44, YES, NO),
        HFRow(@"copyLogContent", @"复制日志内容", nil, @"doc.on.doc", 44, YES, NO),
        HFRow(@"clearLog", @"清理日志", nil, @"trash", 44, YES, NO),
    ];

    // ── 关于 ──
    NSString *deviceName = [UIDevice currentDevice].name ?: @"iPhone";
    NSString *sysVer = [UIDevice currentDevice].systemVersion ?: @"";
    NSDictionary *rowVersion = HFRow(@"ver", @"HyperFloat 版本", HF_VERSION_STRING,
        @"info.circle", 50, NO, NO);
    NSMutableDictionary *rowRepo = [HFRow(@"projectUrl", @"项目地址",
        @"github.com/LF-Repo/HyperFloat", @"link", 52, NO, YES) mutableCopy];
    rowRepo[@"value"] = @"GitHub";

    NSArray *about = @[rowVersion, rowRepo];

    // ── 开发者（矮行帽子 + 两位开发者，直接点击跳转） ──
    NSDictionary *rowDevCap = HFHeaderCapRow(@"开发者", @"person.2.fill");
    NSDictionary *rowLF = HFRow(@"devLF", @"LF", @"初始插件开发",
        @"person.circle", 54, NO, YES);
    NSDictionary *rowGD = HFRow(@"devGD", @"GodDancing", @"二次开发",
        @"person.circle", 54, NO, YES);

    NSArray *developersSec = @[rowDevCap, rowLF, rowGD];

    return @{
        @"sections": @[windowSec, invokeSec, appearanceSec, customizeSec, compat, debugSec, about, developersSec],
        @"headers": @[@"窗口行为", @"唤起方式", @"外观显示", @"界面定制", @"兼容性", @"调试与日志", @"关于", @""],
        @"footers": @[
            @"多窗数量超出上限时自动关闭最早的；侧边吸附与自由小窗实时生效",
            @"选择你习惯的浮窗呼出入口，可多选开启",
            @"圆角设为 0 为直角；所有开关与外观选项实时生效",
            @"细调触控热区与顶部小药丸按钮，支持实时预览",
            @"相机后台兼容变更后建议注销或重启目标 App 生效",
            @"日志保存在越狱环境的 /var/mobile/Library/Logs/HyperFloat/ 目录",
            @"",
            [NSString stringWithFormat:@"点击开发者可打开酷安主页 · HyperFloat v%@ · %@ iOS %@", HF_VERSION_STRING, deviceName, sysVer]
        ],
    };
}

// ── 大类 → 分组映射（主页入口点击进入的子页面数据） ──
- (NSDictionary *)groupDataForKey:(NSString *)key {
    NSDictionary *all = [self allSettingsData];
    NSArray<NSNumber *> *indexes = nil;
    if ([key isEqualToString:@"groupWindow"]) {
        indexes = @[@0, @1];          // 窗口行为 + 唤起方式
    } else if ([key isEqualToString:@"groupAppearance"]) {
        indexes = @[@2, @3];          // 外观显示 + 界面定制
    } else if ([key isEqualToString:@"groupSystem"]) {
        indexes = @[@4, @5];          // 兼容性 + 调试与日志
    } else if ([key isEqualToString:@"groupAbout"]) {
        indexes = @[@6, @7];          // 关于 + 开发者
    }
    if (!indexes) return all;

    NSArray *sections = all[@"sections"];
    NSArray *headers = all[@"headers"];
    NSArray *footers = all[@"footers"];
    NSMutableArray *secOut = [NSMutableArray array];
    NSMutableArray *headOut = [NSMutableArray array];
    NSMutableArray *footOut = [NSMutableArray array];
    for (NSNumber *idx in indexes) {
        NSUInteger i = idx.unsignedIntegerValue;
        if (i < sections.count) {
            [secOut addObject:sections[i]];
            [headOut addObject:(i < headers.count ? headers[i] : @"")];
            [footOut addObject:(i < footers.count ? footers[i] : @"")];
        }
    }
    return @{@"sections": secOut, @"headers": headOut, @"footers": footOut};
}

// ── 主设置页：只显示四个大类入口 ──
- (void)reloadValues {
    if (!self.coord) return;

    NSDictionary *rowWindow = HFRow(@"groupWindow", @"窗口与手势",
        @"窗口行为、多窗数量与浮窗呼出方式", @"hand.draw", 56, NO, YES);
    NSDictionary *rowAppearance = HFRow(@"groupAppearance", @"外观与定制",
        @"圆角、尺寸、模糊与热区、小药丸编辑", @"paintbrush", 56, NO, YES);
    NSDictionary *rowSystem = HFRow(@"groupSystem", @"兼容与调试",
        @"相机兼容、前台保持、Scene 与日志", @"wrench.and.screwdriver", 56, NO, YES);
    NSDictionary *rowAbout = HFRow(@"groupAbout", @"关于",
        [NSString stringWithFormat:@"v%@", HF_VERSION_STRING], @"info.circle", 56, NO, YES);

    self.coord.sections = @[@[rowWindow, rowAppearance, rowSystem], @[rowAbout]];
    self.coord.headers = @[@"设置", @"关于"];
    self.coord.footers = @[@"所有细分选项已按用途归入上方大类", @"HyperFloat 由 LF 初始开发，GodDancing 二次开发"];

    if (!self.aboutHeader) {
        self.aboutHeader = [[HFAboutHeaderView alloc]
            initWithFrame:CGRectMake(0, 0, CGRectGetWidth(self.settingsTable.bounds), 116)];
        self.settingsTable.tableHeaderView = self.aboutHeader;
    }
    [self.settingsTable reloadData];
}

- (void)_showAlertTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)handleSelect:(NSString *)idf {
    if ([idf hasPrefix:@"group"]) {
        [self pushGroupForKey:idf];
    } else if ([idf isEqual:@"maxWindows"]) {
        [self pushValuePicker:HF_KEY_MAX_WINDOWS title:@"最大浮窗数"
            values:@[@1,@2,@3,@4,@5,@6,@7,@8]
            labels:@[@"1 个",@"2 个",@"3 个",@"4 个 (默认)",@"5 个",@"6 个",@"7 个",@"8 个"]
            fallback:4];
    } else if ([idf isEqual:@"cornerRadius"]) {
        [self pushValuePicker:HF_KEY_CORNER_RADIUS title:@"浮窗圆角"
            values:@[@0,@4,@8,@12,@16,@20,@24,@28,@32,@36,@40]
            labels:@[@"0 pt",@"4 pt",@"8 pt",@"12 pt",@"16 pt",@"20 pt",@"24 pt",@"28 pt (默认)",@"32 pt",@"36 pt",@"40 pt"]
            fallback:28];
    } else if ([idf isEqual:@"miniWidth"]) {
        [self pushValuePicker:HF_KEY_MINI_WINDOW_WIDTH title:@"迷你窗宽度"
            values:@[@60,@80,@100,@110,@120,@140,@160,@180,@200]
            labels:@[@"60 pt",@"80 pt",@"100 pt",@"110 pt (默认)",@"120 pt",@"140 pt",@"160 pt",@"180 pt",@"200 pt"]
            fallback:110];
    } else if ([idf isEqual:@"switcherIconScale"]) {
        [self pushValuePicker:HF_KEY_SWITCHER_ICON_SCALE title:@"多任务长按图标大小"
            values:@[@25,@50,@75,@100,@125,@150,@175,@200]
            labels:@[@"25%",@"50%",@"75%",@"100% (默认)",@"125%",@"150%",@"175%",@"200%"]
            fallback:100];
    } else if ([idf isEqual:@"doubleTapMiniInterval"]) {
        [self pushValuePicker:HF_KEY_DOUBLE_TAP_MINI_INTERVAL_MS title:@"双击判定时间"
            values:@[@50,@100,@150,@200,@250,@300,@350,@400,@450,@500]
            labels:@[@"0.05 s",@"0.10 s",@"0.15 s",@"0.20 s (默认)",@"0.25 s",@"0.30 s",@"0.35 s",@"0.40 s",@"0.45 s",@"0.50 s"]
            fallback:200];
    } else if ([idf isEqual:@"touchZoneMode"]) {
        [self pushValuePicker:HF_KEY_TOUCH_ZONE_MODE title:@"触控热区机制"
            values:@[@1, @0]
            labels:@[@"新版 · 完全透明拦截 (推荐，0 色差)", @"旧版 · 微透明遮罩 (alpha=0.01)"]
            fallback:1];
    } else if ([idf isEqual:@"touchZones"]) {
        HFTouchZoneSettingsController *vc = [HFTouchZoneSettingsController new];
        [HFNavCtrl(self) pushViewController:vc animated:YES];
    } else if ([idf isEqual:@"pillEditor"]) {
        HFPillEditorController *vc = [HFPillEditorController new];
        [HFNavCtrl(self) pushViewController:vc animated:YES];
    } else if ([idf isEqual:@"notifFloat"]) {
        HFNotificationFloatSettingsController *vc = [HFNotificationFloatSettingsController new];
        [HFNavCtrl(self) pushViewController:vc animated:YES];
    } else if ([idf isEqual:@"sidebarSettings"]) {
        HFSidebarSettingsController *vc = [HFSidebarSettingsController new];
        [HFNavCtrl(self) pushViewController:vc animated:YES];
    } else if ([idf isEqual:@"appearanceModeSettings"]) {
        HFAppearanceModeSettingsController *vc = [HFAppearanceModeSettingsController new];
        [HFNavCtrl(self) pushViewController:vc animated:YES];
    } else if ([idf isEqual:@"copyLogDir"]) {
        NSString *dir = HFBundleLogDirectoryPath();
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        [UIPasteboard generalPasteboard].string = dir;
        [self _showAlertTitle:@"已复制日志目录" message:dir];
    } else if ([idf isEqual:@"copyLogContent"]) {
        NSString *filePath = HFBundleLogFilePath();
        NSString *content = [NSString stringWithContentsOfFile:filePath encoding:NSUTF8StringEncoding error:nil];
        if (content.length == 0) {
            [self _showAlertTitle:@"暂无日志" message:@"当前日志文件为空或尚未生成。如需记录，请先开启“启用调试日志”。"];
            return;
        }
        [UIPasteboard generalPasteboard].string = content;
        NSUInteger lineCount = [content componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]].count;
        [self _showAlertTitle:@"已复制日志内容" message:[NSString stringWithFormat:@"共复制 %lu 行（%lu 字符）到剪贴板。", (unsigned long)lineCount, (unsigned long)content.length]];
    } else if ([idf isEqual:@"clearLog"]) {
        NSString *filePath = HFBundleLogFilePath();
        BOOL removed = NO;
        if ([[NSFileManager defaultManager] fileExistsAtPath:filePath]) {
            removed = [[NSFileManager defaultManager] removeItemAtPath:filePath error:nil];
        }
        [self _showAlertTitle:@"清理完成" message:removed ? @"已删除日志文件。" : @"当前没有需要清理的日志文件。"];
    } else if ([idf isEqual:@"devLF"]) {
        NSURL *url = [NSURL URLWithString:@"http://www.coolapk.com/u/23347323"];
        if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    } else if ([idf isEqual:@"devGD"]) {
        NSURL *url = [NSURL URLWithString:@"http://www.coolapk.com/u/3092723"];
        if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    } else if ([idf isEqual:@"projectUrl"]) {
        NSURL *url = [NSURL URLWithString:@"https://github.com/LF-Repo/HyperFloat"];
        if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    }
}

- (void)pushGroupForKey:(NSString *)key {
    static NSDictionary<NSString *, NSString *> *titles = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        titles = @{
            @"groupWindow":     @"窗口与手势",
            @"groupAppearance": @"外观与定制",
            @"groupSystem":     @"兼容与调试",
            @"groupAbout":      @"关于",
        };
    });
    __weak HFSettingsController *weak = self;
    HFGroupSettingsController *vc = [HFGroupSettingsController new];
    vc.pageTitle = titles[key] ?: @"设置";
    vc.dataBuilder = ^NSDictionary *{
        HFSettingsController *o = weak;
        return o ? [o groupDataForKey:key] : nil;
    };
    vc.selectionHandler = ^(NSString *idf) {
        HFSettingsController *o = weak;
        if (o) [o handleSelect:idf];
    };
    [HFNavCtrl(self) pushViewController:vc animated:YES];
}

- (void)pushValuePicker:(NSString *)key title:(NSString *)title
    values:(NSArray<NSNumber *> *)values labels:(NSArray<NSString *> *)labels
    fallback:(NSInteger)fallback {
    HFValueSelectController *vc = [HFValueSelectController new];
    vc.key = key;
    vc.titleText = title;
    vc.values = values;
    vc.labels = labels;
    vc.currentValue = fallback;
    [HFNavCtrl(self) pushViewController:vc animated:YES];
}

- (void)resetAll {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"重置全部设置"
        message:@"确定要将 HyperFloat 的所有设置恢复为默认值吗？此操作无法撤销。"
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) w = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"重置" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        (void)a;
        HFBundleReplacePreferences(HFBundleDefaultPreferences());
        [w reloadValues];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)respring {
    HFBundlePostSettingsChanged();
    NSString *sbreloadPath = jbroot(@"/usr/bin/sbreload");
    NSString *killallPath = jbroot(@"/usr/bin/killall");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        pid_t child = 0;
        int status = 0;
        if (access(sbreloadPath.fileSystemRepresentation, X_OK) == 0) {
            const char *exe = sbreloadPath.fileSystemRepresentation;
            char *args[] = {(char *)exe, NULL};
            if (posix_spawn(&child, exe, NULL, NULL, args, environ) == 0) {
                waitpid(child, &status, 0);
            }
        } else if (access(killallPath.fileSystemRepresentation, X_OK) == 0) {
            const char *exe = killallPath.fileSystemRepresentation;
            char *args[] = {(char *)exe, (char *)"-9", (char *)"SpringBoard", NULL};
            if (posix_spawn(&child, exe, NULL, NULL, args, environ) == 0) {
                waitpid(child, &status, 0);
            }
        }
    });
}
@end
