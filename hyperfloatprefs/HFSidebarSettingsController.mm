#import "HFSidebarSettingsController.h"
#import "HFPreferences.h"
#import "../HFSettingsKeys.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <sys/utsname.h>

@interface UIImage (HFSidebarPrefsPrivate)
+ (UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier format:(int)format scale:(CGFloat)scale;
@end

static UIColor *HFSidebarBlue(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        return tc.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.20 green:0.60 blue:1.00 alpha:1.0]
            : [UIColor colorWithRed:0.12 green:0.48 blue:0.95 alpha:1.0];
    }];
}

// ============================================================================
// 工具：枚举全部已安装应用（系统 App + 个人 App）、图标加载与自定义图标存取
// ============================================================================

@interface HFInstalledAppItem : NSObject
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, assign) BOOL isSystemApp;
@end

@implementation HFInstalledAppItem
@end

static NSArray<HFInstalledAppItem *> *HFFetchAllInstalledApps(void) {
    NSMutableArray<HFInstalledAppItem *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!wsClass || ![wsClass respondsToSelector:@selector(defaultWorkspace)]) return result;
    id ws = ((id (*)(id, SEL))objc_msgSend)(wsClass, @selector(defaultWorkspace));
    if (!ws) return result;

    NSArray *proxies = nil;
    SEL allSel = NSSelectorFromString(@"allInstalledApplications");
    if ([ws respondsToSelector:allSel]) {
        proxies = ((NSArray *(*)(id, SEL))objc_msgSend)(ws, allSel);
    }
    if (!proxies.count) {
        SEL allAppSel = NSSelectorFromString(@"allApplications");
        if ([ws respondsToSelector:allAppSel]) {
            proxies = ((NSArray *(*)(id, SEL))objc_msgSend)(ws, allAppSel);
        }
    }

    for (id proxy in proxies) {
        NSString *bid = nil;
        if ([proxy respondsToSelector:@selector(applicationIdentifier)]) {
            bid = ((NSString *(*)(id, SEL))objc_msgSend)(proxy, @selector(applicationIdentifier));
        } else if ([proxy respondsToSelector:@selector(bundleIdentifier)]) {
            bid = ((NSString *(*)(id, SEL))objc_msgSend)(proxy, @selector(bundleIdentifier));
        }
        if (![bid isKindOfClass:[NSString class]] || !bid.length || [seen containsObject:bid]) continue;
        [seen addObject:bid];

        NSString *name = nil;
        if ([proxy respondsToSelector:@selector(localizedName)]) {
            name = ((NSString *(*)(id, SEL))objc_msgSend)(proxy, @selector(localizedName));
        }
        if (![name isKindOfClass:[NSString class]] || !name.length) {
            if ([proxy respondsToSelector:@selector(itemName)]) {
                name = ((NSString *(*)(id, SEL))objc_msgSend)(proxy, @selector(itemName));
            }
        }
        if (![name isKindOfClass:[NSString class]] || !name.length) {
            name = bid;
        }

        NSString *appType = nil;
        if ([proxy respondsToSelector:@selector(applicationType)]) {
            appType = ((NSString *(*)(id, SEL))objc_msgSend)(proxy, @selector(applicationType));
        }
        BOOL isSystem = ![appType isEqualToString:@"User"];

        HFInstalledAppItem *item = [HFInstalledAppItem new];
        item.bundleID = bid;
        item.displayName = name;
        item.isSystemApp = isSystem;
        [result addObject:item];
    }

    [result sortUsingComparator:^NSComparisonResult(HFInstalledAppItem *a, HFInstalledAppItem *b) {
        if (a.isSystemApp != b.isSystemApp) {
            return a.isSystemApp ? NSOrderedDescending : NSOrderedAscending; // 个人应用靠前
        }
        return [a.displayName localizedCaseInsensitiveCompare:b.displayName];
    }];
    return result;
}

static NSString *HFDisplayNameForBundleID(NSString *bundleID) {
    if (!bundleID.length) return @"";
    Class proxyCls = NSClassFromString(@"LSApplicationProxy");
    if (proxyCls && [proxyCls respondsToSelector:@selector(applicationProxyForIdentifier:)]) {
        id proxy = ((id (*)(id, SEL, id))objc_msgSend)(proxyCls, @selector(applicationProxyForIdentifier:), bundleID);
        if (proxy && [proxy respondsToSelector:@selector(localizedName)]) {
            NSString *n = ((NSString *(*)(id, SEL))objc_msgSend)(proxy, @selector(localizedName));
            if ([n isKindOfClass:[NSString class]] && n.length > 0) return n;
        }
    }
    return bundleID;
}

static UIImage *HFPrefsIconForBundleID(NSString *bundleID, NSDictionary *customIcons) {
    if (!bundleID.length) return nil;
    NSString *file = customIcons[bundleID];
    if ([file isKindOfClass:[NSString class]] && file.length > 0) {
        NSString *path = [HFBundleSidebarIconsDirectoryPath() stringByAppendingPathComponent:file];
        UIImage *img = [UIImage imageWithContentsOfFile:path];
        if (img) return img;
    }
    if ([UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) {
        return [UIImage _applicationIconImageForBundleIdentifier:bundleID format:2 scale:[UIScreen mainScreen].scale];
    }
    return nil;
}

static UIImage *HFCropAndResizeSquareIcon(UIImage *src, CGFloat size) {
    if (!src) return nil;
    CGSize srcSz = src.size;
    CGFloat minSide = MIN(srcSz.width, srcSz.height);
    if (minSide <= 0) return src;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        CGFloat scale = size / minSide;
        CGFloat drawW = srcSz.width * scale;
        CGFloat drawH = srcSz.height * scale;
        [src drawInRect:CGRectMake((size - drawW) * 0.5, (size - drawH) * 0.5, drawW, drawH)];
    }];
}

static NSString *HFSafeIconFilenameForBundleID(NSString *bundleID) {
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    NSArray<NSString *> *parts = [bundleID componentsSeparatedByCharactersInSet:[allowed invertedSet]];
    NSString *clean = [parts componentsJoinedByString:@"_"];
    return [NSString stringWithFormat:@"%@.png", clean.length ? clean : @"icon"];
}

// ============================================================================
// 子页面 A：添加应用选择器（支持搜索 + 个人应用 / 系统应用筛选）
// ============================================================================

@interface HFSidebarAppPickerController : UITableViewController <UISearchResultsUpdating>
@property (nonatomic, copy) void (^onAppsChanged)(void);
@end

@implementation HFSidebarAppPickerController {
    NSArray<HFInstalledAppItem *> *_allApps;
    NSArray<HFInstalledAppItem *> *_filteredApps;
    NSMutableOrderedSet<NSString *> *_selectedIDs;
    UISearchController *_searchController;
    UISegmentedControl *_filterSegment;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"添加应用";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

    NSDictionary *p = HFBundleReadPreferences();
    NSArray *saved = [p[HF_KEY_SIDEBAR_APPS] isKindOfClass:[NSArray class]] ? p[HF_KEY_SIDEBAR_APPS] : @[];
    _selectedIDs = [NSMutableOrderedSet orderedSetWithArray:saved];

    _searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    _searchController.searchResultsUpdater = self;
    _searchController.obscuresBackgroundDuringPresentation = NO;
    _searchController.searchBar.placeholder = @"搜索应用名或 Bundle ID";
    self.navigationItem.searchController = _searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;

    _filterSegment = [[UISegmentedControl alloc] initWithItems:@[@"全部", @"个人应用", @"系统应用"]];
    _filterSegment.selectedSegmentIndex = 0;
    _filterSegment.translatesAutoresizingMaskIntoConstraints = NO;
    [_filterSegment addTarget:self action:@selector(_applyFilter) forControlEvents:UIControlEventValueChanged];
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 48)];
    header.backgroundColor = UIColor.clearColor;
    [header addSubview:_filterSegment];
    [NSLayoutConstraint activateConstraints:@[
        [_filterSegment.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16.0],
        [_filterSegment.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16.0],
        [_filterSegment.topAnchor constraintEqualToAnchor:header.topAnchor constant:8.0],
        [_filterSegment.heightAnchor constraintEqualToConstant:32.0],
    ]];
    self.tableView.tableHeaderView = header;

    _allApps = @[];
    _filteredApps = @[];

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<HFInstalledAppItem *> *apps = HFFetchAllInstalledApps();
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            s->_allApps = apps;
            [s _applyFilter];
        });
    });
}

- (void)_applyFilter {
    NSInteger seg = _filterSegment.selectedSegmentIndex;
    NSString *query = [_searchController.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<HFInstalledAppItem *> *out = [NSMutableArray array];
    for (HFInstalledAppItem *item in _allApps) {
        if (seg == 1 && item.isSystemApp) continue;
        if (seg == 2 && !item.isSystemApp) continue;
        if (query.length > 0) {
            BOOL matchName = [item.displayName rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound;
            BOOL matchBid = [item.bundleID rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound;
            if (!matchName && !matchBid) continue;
        }
        [out addObject:item];
    }
    _filteredApps = out;
    [self.tableView reloadData];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    (void)searchController;
    [self _applyFilter];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    (void)tv; (void)section;
    return _filteredApps.count;
}

- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv; (void)ip;
    return 56.0;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"AppPickCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"AppPickCell"];
        cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:11];
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    }
    HFInstalledAppItem *item = _filteredApps[ip.row];
    cell.textLabel.text = item.displayName;
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", item.isSystemApp ? @"系统" : @"个人", item.bundleID];
    UIImage *icon = HFPrefsIconForBundleID(item.bundleID, @{});
    cell.imageView.image = icon ? HFCropAndResizeSquareIcon(icon, 34.0) : nil;
    cell.imageView.layer.cornerRadius = 8.0;
    cell.imageView.clipsToBounds = YES;
    cell.accessoryType = [_selectedIDs containsObject:item.bundleID] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.tintColor = HFSidebarBlue();
    return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    HFInstalledAppItem *item = _filteredApps[ip.row];
    if ([_selectedIDs containsObject:item.bundleID]) {
        [_selectedIDs removeObject:item.bundleID];
    } else {
        [_selectedIDs addObject:item.bundleID];
    }
    HFBundleWritePreference(HF_KEY_SIDEBAR_APPS, [_selectedIDs array]);
    if (self.onAppsChanged) self.onAppsChanged();
    [tv reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
}

@end

// ============================================================================
// 子页面 B：侧边栏显示应用管理（已选应用排序/删除/自定义图标 + 添加应用 + 抓取当前小窗应用）
// ============================================================================

@interface HFSidebarAppManagerController : UITableViewController <UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@end

@implementation HFSidebarAppManagerController {
    NSMutableArray<NSString *> *_apps;
    NSMutableDictionary<NSString *, NSString *> *_customIcons;
    NSString *_pickingIconBundleID;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"侧边栏应用管理";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"排序"
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(_toggleEdit)];
    [self _reloadFromDisk];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self _reloadFromDisk];
}

- (void)_reloadFromDisk {
    NSDictionary *p = HFBundleReadPreferences();
    NSArray *saved = [p[HF_KEY_SIDEBAR_APPS] isKindOfClass:[NSArray class]] ? p[HF_KEY_SIDEBAR_APPS] : @[];
    _apps = [saved mutableCopy];
    NSDictionary *icons = [p[HF_KEY_SIDEBAR_CUSTOM_ICONS] isKindOfClass:[NSDictionary class]] ? p[HF_KEY_SIDEBAR_CUSTOM_ICONS] : @{};
    _customIcons = [icons mutableCopy];
    [self.tableView reloadData];
}

- (void)_toggleEdit {
    BOOL next = !self.tableView.isEditing;
    [self.tableView setEditing:next animated:YES];
    self.navigationItem.rightBarButtonItem.title = next ? @"完成" : @"排序";
}

- (void)_saveApps {
    HFBundleWritePreference(HF_KEY_SIDEBAR_APPS, [_apps copy]);
}

- (void)_saveCustomIcons {
    HFBundleWritePreference(HF_KEY_SIDEBAR_CUSTOM_ICONS, [_customIcons copy]);
}

- (void)_captureActiveFloatingApps {
    NSArray *active = [NSArray arrayWithContentsOfFile:HFBundleActiveWindowsStatePath()];
    if (![active isKindOfClass:[NSArray class]] || active.count == 0) {
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"未检测到小窗应用"
                                                                    message:@"当前没有正在小窗中运行的应用。\n请先将目标应用挂起为小窗，再回来点击抓取。"
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
        return;
    }

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"抓取当前小窗应用"
                                                                   message:@"选择要添加到侧边栏的小窗应用（适用于未在应用列表中显示的 App）"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    for (id obj in active) {
        if (![obj isKindOfClass:[NSDictionary class]]) continue;
        NSString *bid = obj[@"bundleID"];
        NSString *name = obj[@"name"] ?: bid;
        if (![bid isKindOfClass:[NSString class]] || !bid.length) continue;
        BOOL exists = [_apps containsObject:bid];
        NSString *title = exists ? [NSString stringWithFormat:@"%@（已在侧边栏）", name] : [NSString stringWithFormat:@"添加 %@", name];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            (void)a;
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            if (![s->_apps containsObject:bid]) {
                [s->_apps addObject:bid];
                [s _saveApps];
                [s.tableView reloadData];
            }
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"全部添加" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        BOOL changed = NO;
        for (id obj in active) {
            if (![obj isKindOfClass:[NSDictionary class]]) continue;
            NSString *bid = obj[@"bundleID"];
            if ([bid isKindOfClass:[NSString class]] && bid.length && ![s->_apps containsObject:bid]) {
                [s->_apps addObject:bid];
                changed = YES;
            }
        }
        if (changed) {
            [s _saveApps];
            [s.tableView reloadData];
        }
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - Table DataSource & Delegate

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv {
    (void)tv;
    return 2;
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    (void)tv;
    return (section == 0) ? 2 : _apps.count;
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)section {
    (void)tv;
    if (section == 0) return @"添加应用";
    return _apps.count ? [NSString stringWithFormat:@"已添加应用（%lu）· 点击可自定义图标", (unsigned long)_apps.count] : @"已添加应用（留空时自动显示常用系统应用）";
}

- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv;
    return (ip.section == 0) ? 48.0 : 58.0;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.textLabel.font = [UIFont systemFontOfSize:15];
        cell.textLabel.textColor = HFSidebarBlue();
        if (ip.row == 0) {
            cell.textLabel.text = @"搜索并添加系统/个人应用";
            cell.imageView.image = [UIImage systemImageNamed:@"plus.app"];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else {
            cell.textLabel.text = @"抓取当前挂在小窗的应用";
            cell.imageView.image = [UIImage systemImageNamed:@"macwindow.badge.plus"];
        }
        cell.imageView.tintColor = HFSidebarBlue();
        return cell;
    }

    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"AddedAppCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"AddedAppCell"];
        cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:11];
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    }
    NSString *bid = _apps[ip.row];
    BOOL hasCustom = (_customIcons[bid].length > 0);
    cell.textLabel.text = HFDisplayNameForBundleID(bid);
    cell.detailTextLabel.text = hasCustom ? [NSString stringWithFormat:@"已自定义图标 · %@", bid] : bid;
    UIImage *icon = HFPrefsIconForBundleID(bid, _customIcons);
    cell.imageView.image = icon ? HFCropAndResizeSquareIcon(icon, 36.0) : nil;
    cell.imageView.layer.cornerRadius = 8.5;
    cell.imageView.clipsToBounds = YES;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == 0) {
        if (ip.row == 0) {
            HFSidebarAppPickerController *picker = [HFSidebarAppPickerController new];
            __weak typeof(self) weakSelf = self;
            picker.onAppsChanged = ^{
                [weakSelf _reloadFromDisk];
            };
            [self.navigationController pushViewController:picker animated:YES];
        } else {
            [self _captureActiveFloatingApps];
        }
        return;
    }

    NSString *bid = _apps[ip.row];
    NSString *name = HFDisplayNameForBundleID(bid);
    BOOL hasCustom = (_customIcons[bid].length > 0);

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:name
                                                                   message:bid
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"自定义图标（从相册选择）" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s->_pickingIconBundleID = bid;
        UIImagePickerController *picker = [UIImagePickerController new];
        picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
        picker.allowsEditing = YES;
        picker.delegate = s;
        [s presentViewController:picker animated:YES completion:nil];
    }]];

    if (hasCustom) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"恢复默认图标" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            (void)a;
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            NSString *oldFile = s->_customIcons[bid];
            if (oldFile.length) {
                [[NSFileManager defaultManager] removeItemAtPath:[HFBundleSidebarIconsDirectoryPath() stringByAppendingPathComponent:oldFile] error:nil];
            }
            [s->_customIcons removeObjectForKey:bid];
            [s _saveCustomIcons];
            [s.tableView reloadData];
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"从侧边栏移除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        (void)a;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s->_apps removeObject:bid];
        [s _saveApps];
        [s.tableView reloadData];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (BOOL)tableView:(UITableView *)tv canEditRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv;
    return ip.section == 1;
}

- (BOOL)tableView:(UITableView *)tv canMoveRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv;
    return ip.section == 1;
}

- (NSIndexPath *)tableView:(UITableView *)tv targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)src toProposedIndexPath:(NSIndexPath *)dst {
    (void)tv;
    if (dst.section != 1) return src;
    return dst;
}

- (void)tableView:(UITableView *)tv moveRowAtIndexPath:(NSIndexPath *)src toIndexPath:(NSIndexPath *)dst {
    (void)tv;
    if (src.section != 1 || dst.section != 1) return;
    NSString *bid = _apps[src.row];
    [_apps removeObjectAtIndex:src.row];
    [_apps insertObject:bid atIndex:dst.row];
    [self _saveApps];
}

- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip {
    if (style == UITableViewCellEditingStyleDelete && ip.section == 1) {
        [_apps removeObjectAtIndex:ip.row];
        [self _saveApps];
        [tv deleteRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationAutomatic];
    }
}

#pragma mark - UIImagePickerControllerDelegate（保存自定义图标）

- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info {
    UIImage *img = info[UIImagePickerControllerEditedImage] ?: info[UIImagePickerControllerOriginalImage];
    NSString *bid = _pickingIconBundleID;
    _pickingIconBundleID = nil;
    [picker dismissViewControllerAnimated:YES completion:nil];

    if (!img || !bid.length) return;
    UIImage *square = HFCropAndResizeSquareIcon(img, 180.0);
    NSData *png = UIImagePNGRepresentation(square);
    if (!png.length) return;

    NSString *dir = HFBundleSidebarIconsDirectoryPath();
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *fileName = HFSafeIconFilenameForBundleID(bid);
    NSString *fullPath = [dir stringByAppendingPathComponent:fileName];
    if ([png writeToFile:fullPath atomically:YES]) {
        _customIcons[bid] = fileName;
        [self _saveCustomIcons];
        [self.tableView reloadData];
    }
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    _pickingIconBundleID = nil;
    [picker dismissViewControllerAnimated:YES completion:nil];
}

@end

// ============================================================================
// 灵动岛 / 刘海机型预置数据（iPhone X ~ iPhone 15 Pro Max）
// ============================================================================

@interface HFCutoutPresetItem : NSObject
@property (nonatomic, copy) NSString *presetID;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSArray<NSString *> *machineIdentifiers;
@property (nonatomic, assign) NSInteger groupIndex; // 0=灵动岛, 1=窄刘海, 2=宽刘海
@property (nonatomic, assign) CGFloat topOffset;
@property (nonatomic, assign) CGFloat length;
@property (nonatomic, assign) CGFloat width;
@end

@implementation HFCutoutPresetItem
@end

static HFCutoutPresetItem *HFMakeCutoutPreset(NSString *pid, NSString *name, NSArray<NSString *> *machines, NSInteger group, CGFloat topOffset, CGFloat length, CGFloat width) {
    HFCutoutPresetItem *item = [HFCutoutPresetItem new];
    item.presetID = pid;
    item.displayName = name;
    item.machineIdentifiers = machines;
    item.groupIndex = group;
    item.topOffset = topOffset;
    item.length = length;
    item.width = width;
    return item;
}

static NSArray<HFCutoutPresetItem *> *HFAllCutoutPresets(void) {
    static NSArray<HFCutoutPresetItem *> *presets = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        presets = @[
            // 0: 灵动岛机型 (iPhone 14 Pro ~ iPhone 15 Pro Max)
            HFMakeCutoutPreset(@"iPhone15ProMax", @"iPhone 15 Pro Max", @[@"iPhone16,2"], 0, 11.0, 126.0, 37.0),
            HFMakeCutoutPreset(@"iPhone15Pro",    @"iPhone 15 Pro",     @[@"iPhone16,1"], 0, 11.0, 126.0, 37.0),
            HFMakeCutoutPreset(@"iPhone15Plus",   @"iPhone 15 Plus",    @[@"iPhone15,5"], 0, 11.0, 126.0, 37.0),
            HFMakeCutoutPreset(@"iPhone15",       @"iPhone 15",         @[@"iPhone15,4"], 0, 11.0, 126.0, 37.0),
            HFMakeCutoutPreset(@"iPhone14ProMax", @"iPhone 14 Pro Max", @[@"iPhone15,3"], 0, 11.0, 126.0, 37.0),
            HFMakeCutoutPreset(@"iPhone14Pro",    @"iPhone 14 Pro",     @[@"iPhone15,2"], 0, 11.0, 126.0, 37.0),

            // 1: 窄刘海机型 (iPhone 13 ~ iPhone 14 Plus)
            HFMakeCutoutPreset(@"iPhone14Plus",   @"iPhone 14 Plus",    @[@"iPhone14,8"], 1, 0.0, 162.0, 34.0),
            HFMakeCutoutPreset(@"iPhone14",       @"iPhone 14",         @[@"iPhone14,7"], 1, 0.0, 162.0, 34.0),
            HFMakeCutoutPreset(@"iPhone13ProMax", @"iPhone 13 Pro Max", @[@"iPhone14,3"], 1, 0.0, 162.0, 34.0),
            HFMakeCutoutPreset(@"iPhone13Pro",    @"iPhone 13 Pro",     @[@"iPhone14,2"], 1, 0.0, 162.0, 34.0),
            HFMakeCutoutPreset(@"iPhone13",       @"iPhone 13",         @[@"iPhone14,5"], 1, 0.0, 162.0, 34.0),
            HFMakeCutoutPreset(@"iPhone13mini",   @"iPhone 13 mini",    @[@"iPhone14,4"], 1, 0.0, 174.0, 36.0),

            // 2: 宽刘海机型 (iPhone X ~ iPhone 12 Pro Max)
            HFMakeCutoutPreset(@"iPhone12ProMax", @"iPhone 12 Pro Max", @[@"iPhone13,4"], 2, 0.0, 209.0, 32.0),
            HFMakeCutoutPreset(@"iPhone12Pro",    @"iPhone 12 Pro",     @[@"iPhone13,3"], 2, 0.0, 209.0, 32.0),
            HFMakeCutoutPreset(@"iPhone12",       @"iPhone 12",         @[@"iPhone13,2"], 2, 0.0, 209.0, 32.0),
            HFMakeCutoutPreset(@"iPhone12mini",   @"iPhone 12 mini",    @[@"iPhone13,1"], 2, 0.0, 226.0, 34.0),
            HFMakeCutoutPreset(@"iPhone11ProMax", @"iPhone 11 Pro Max", @[@"iPhone12,5"], 2, 0.0, 209.0, 30.0),
            HFMakeCutoutPreset(@"iPhone11Pro",    @"iPhone 11 Pro",     @[@"iPhone12,3"], 2, 0.0, 209.0, 30.0),
            HFMakeCutoutPreset(@"iPhone11",       @"iPhone 11",         @[@"iPhone12,1"], 2, 0.0, 230.0, 33.0),
            HFMakeCutoutPreset(@"iPhoneXSMax",    @"iPhone XS Max",     @[@"iPhone11,4", @"iPhone11,6"], 2, 0.0, 209.0, 30.0),
            HFMakeCutoutPreset(@"iPhoneXS",       @"iPhone XS",         @[@"iPhone11,2"], 2, 0.0, 209.0, 30.0),
            HFMakeCutoutPreset(@"iPhoneXR",       @"iPhone XR",         @[@"iPhone11,8"], 2, 0.0, 230.0, 33.0),
            HFMakeCutoutPreset(@"iPhoneX",        @"iPhone X",          @[@"iPhone10,3", @"iPhone10,6"], 2, 0.0, 209.0, 30.0),
        ];
    });
    return presets;
}

static NSString *HFCurrentHardwareMachine(void) {
    struct utsname sysInfo;
    if (uname(&sysInfo) == 0) {
        return [NSString stringWithUTF8String:sysInfo.machine];
    }
    return @"";
}

static HFCutoutPresetItem *HFDetectedCurrentDeviceCutoutPreset(void) {
    NSString *machine = HFCurrentHardwareMachine();
    if (!machine.length) return nil;
    for (HFCutoutPresetItem *item in HFAllCutoutPresets()) {
        if ([item.machineIdentifiers containsObject:machine]) {
            return item;
        }
    }
    return nil;
}

static HFCutoutPresetItem *HFCutoutPresetForID(NSString *presetID) {
    if (!presetID.length) return nil;
    for (HFCutoutPresetItem *item in HFAllCutoutPresets()) {
        if ([item.presetID isEqualToString:presetID]) return item;
    }
    return nil;
}

// ============================================================================
// 子页面 C：预置机型选择器（iPhone X ~ iPhone 15 Pro Max）
// ============================================================================

@interface HFSidebarCutoutPresetController : UITableViewController
@property (nonatomic, copy) void (^onPresetSelected)(HFCutoutPresetItem *preset);
@end

@implementation HFSidebarCutoutPresetController {
    NSArray<NSArray<HFCutoutPresetItem *> *> *_groups;
    NSString *_selectedPresetID;
    NSString *_detectedPresetID;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"选择机型预置";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

    NSMutableArray *g0 = [NSMutableArray array];
    NSMutableArray *g1 = [NSMutableArray array];
    NSMutableArray *g2 = [NSMutableArray array];
    for (HFCutoutPresetItem *item in HFAllCutoutPresets()) {
        if (item.groupIndex == 0) [g0 addObject:item];
        else if (item.groupIndex == 1) [g1 addObject:item];
        else [g2 addObject:item];
    }
    _groups = @[g0, g1, g2];

    NSDictionary *p = HFBundleReadPreferences();
    _selectedPresetID = [p[HF_KEY_SIDEBAR_CUTOUT_PRESET] isKindOfClass:[NSString class]] ? p[HF_KEY_SIDEBAR_CUTOUT_PRESET] : @"";
    _detectedPresetID = HFDetectedCurrentDeviceCutoutPreset().presetID ?: @"";
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv {
    (void)tv;
    return _groups.count;
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    (void)tv;
    return _groups[section].count;
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)section {
    (void)tv;
    if (section == 0) return @"灵动岛机型（iPhone 14 Pro ~ 15 Pro Max）";
    if (section == 1) return @"窄刘海机型（iPhone 13 ~ 14 Plus）";
    return @"宽刘海机型（iPhone X ~ 12 Pro Max）";
}

- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv; (void)ip;
    return 54.0;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"CutoutPresetCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"CutoutPresetCell"];
        cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        cell.detailTextLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    }
    HFCutoutPresetItem *item = _groups[ip.section][ip.row];
    BOOL isCurrentDevice = (_detectedPresetID.length > 0 && [item.presetID isEqualToString:_detectedPresetID]);
    cell.textLabel.text = isCurrentDevice
        ? [NSString stringWithFormat:@"%@（当前设备）", item.displayName]
        : item.displayName;
    cell.detailTextLabel.text = [NSString stringWithFormat:@"顶距 %.1f pt · 长 %.0f pt · 宽 %.1f pt",
                                 item.topOffset, item.length, item.width];
    cell.accessoryType = [item.presetID isEqualToString:_selectedPresetID]
        ? UITableViewCellAccessoryCheckmark
        : UITableViewCellAccessoryNone;
    cell.tintColor = HFSidebarBlue();
    return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    HFCutoutPresetItem *item = _groups[ip.section][ip.row];
    _selectedPresetID = item.presetID;
    HFBundleWritePreferences(@{
        HF_KEY_SIDEBAR_CUTOUT_PRESET:     item.presetID,
        HF_KEY_SIDEBAR_CUTOUT_TOP_OFFSET: @(item.topOffset),
        HF_KEY_SIDEBAR_CUTOUT_LENGTH:     @(item.length),
        HF_KEY_SIDEBAR_CUTOUT_WIDTH:      @(item.width),
    });
    if (self.onPresetSelected) {
        self.onPresetSelected(item);
    }
    [self.navigationController popViewControllerAnimated:YES];
}

@end

// ============================================================================
// 子页面 D：灵动岛 / 刘海适配二级菜单
// ============================================================================

@interface HFSidebarCutoutSettingsController : UITableViewController
@end

@implementation HFSidebarCutoutSettingsController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"灵动岛 / 刘海适配";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv {
    (void)tv;
    return 4;
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    (void)tv;
    if (section == 0) return 1; // 在屏幕上展示适配框
    if (section == 1) return 2; // 1. 横屏侧边条自动避开  2. 横屏侧边栏展开自动避开
    if (section == 2) return 2; // 选择预置机型、一键适配当前机型
    return 3;                   // 距屏幕顶部距离、适配框长度、适配框宽度
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)section {
    (void)tv;
    if (section == 0) return @"适配框实时预览";
    if (section == 1) return @"横屏自动避让（仅刘海 / 灵动岛一侧）";
    if (section == 2) return @"机型预置（iPhone X ~ iPhone 15 Pro Max）";
    return @"手动微调（拖动滑条或点击右侧数值输入）";
}

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)section {
    (void)tv;
    if (section == 0) return @"开启后将在屏幕上实时绘制半透明适配框，方便核对刘海或灵动岛位置（纯视觉参考，不拦截触控）。";
    if (section == 1) return @"仅在横屏且侧边栏处于刘海/灵动岛所在边缘时生效：侧边条将沿边缘就近挤出至刘海上方或下方（空间不足时向屏内避让）；展开面板将自动避开适配框展开至就近位置。";
    if (section == 2) return @"内置 iPhone X 至 iPhone 15 Pro Max 全系刘海与灵动岛位置参数；选完后若仍不满意，可在下方继续微调。";
    return @"以竖屏正放手机为基准（单位 pt）：距屏幕顶部距离为距物理顶边距离，长度为沿顶边跨度，宽度为向屏内凸出深度；横屏时自动映射到对应侧边。";
}

- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv;
    if (ip.section == 3) return 78.0;
    return 50.0;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv;
    NSDictionary *p = HFBundleReadPreferences();
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.textLabel.font = [UIFont systemFontOfSize:15];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:14];

    if (ip.section == 0) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"在屏幕上展示适配框";
        UISwitch *sw = [UISwitch new];
        sw.onTintColor = HFSidebarBlue();
        sw.on = [p[HF_KEY_SIDEBAR_CUTOUT_SHOW_OVERLAY] boolValue];
        objc_setAssociatedObject(sw, "hfKey", HF_KEY_SIDEBAR_CUTOUT_SHOW_OVERLAY, OBJC_ASSOCIATION_COPY_NONATOMIC);
        [sw addTarget:self action:@selector(_cutoutSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        return cell;
    }

    if (ip.section == 1) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UISwitch *sw = [UISwitch new];
        sw.onTintColor = HFSidebarBlue();
        if (ip.row == 0) {
            cell.textLabel.text = @"横屏侧边条自动避开灵动岛/刘海";
            sw.on = [p[HF_KEY_SIDEBAR_CUTOUT_AVOID_BAR] boolValue];
            objc_setAssociatedObject(sw, "hfKey", HF_KEY_SIDEBAR_CUTOUT_AVOID_BAR, OBJC_ASSOCIATION_COPY_NONATOMIC);
        } else {
            cell.textLabel.text = @"横屏侧边栏展开自动避开灵动岛/刘海";
            sw.on = [p[HF_KEY_SIDEBAR_CUTOUT_AVOID_PANEL] boolValue];
            objc_setAssociatedObject(sw, "hfKey", HF_KEY_SIDEBAR_CUTOUT_AVOID_PANEL, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        [sw addTarget:self action:@selector(_cutoutSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        return cell;
    }

    if (ip.section == 2) {
        if (ip.row == 0) {
            NSString *presetID = [p[HF_KEY_SIDEBAR_CUTOUT_PRESET] isKindOfClass:[NSString class]] ? p[HF_KEY_SIDEBAR_CUTOUT_PRESET] : @"";
            HFCutoutPresetItem *preset = HFCutoutPresetForID(presetID);
            cell.textLabel.text = @"选择预置机型";
            cell.detailTextLabel.text = preset ? preset.displayName : @"自定义";
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else {
            HFCutoutPresetItem *detected = HFDetectedCurrentDeviceCutoutPreset();
            cell.textLabel.text = detected
                ? [NSString stringWithFormat:@"一键适配当前机型（%@）", detected.displayName]
                : @"一键适配当前机型";
            cell.textLabel.textColor = HFSidebarBlue();
        }
        return cell;
    }

    // Section 3: 三个微调滑条（支持点击右侧数值按钮手动输入）
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    NSString *titleText = @"";
    NSString *valueText = @"";
    float minV = 0.0f, maxV = 120.0f, curV = 0.0f;
    NSInteger tag = ip.row + 1;

    if (ip.row == 0) {
        CGFloat val = [p[HF_KEY_SIDEBAR_CUTOUT_TOP_OFFSET] doubleValue];
        val = MAX(0.0, MIN(val, 120.0));
        titleText = @"距屏幕顶部距离";
        valueText = [NSString stringWithFormat:@"%.1f pt", val];
        minV = 0.0f; maxV = 120.0f; curV = (float)val;
    } else if (ip.row == 1) {
        CGFloat val = [p[HF_KEY_SIDEBAR_CUTOUT_LENGTH] doubleValue];
        if (val < 40.0) val = 126.0;
        val = MAX(40.0, MIN(val, 320.0));
        titleText = @"适配框长度";
        valueText = [NSString stringWithFormat:@"%.1f pt", val];
        minV = 40.0f; maxV = 320.0f; curV = (float)val;
    } else {
        CGFloat val = [p[HF_KEY_SIDEBAR_CUTOUT_WIDTH] doubleValue];
        if (val < 10.0) val = 37.0;
        val = MAX(10.0, MIN(val, 120.0));
        titleText = @"适配框宽度";
        valueText = [NSString stringWithFormat:@"%.1f pt", val];
        minV = 10.0f; maxV = 120.0f; curV = (float)val;
    }

    UILabel *titleLbl = [UILabel new];
    titleLbl.translatesAutoresizingMaskIntoConstraints = NO;
    titleLbl.font = [UIFont systemFontOfSize:15];
    titleLbl.textColor = UIColor.labelColor;
    titleLbl.text = titleText;

    UIButton *valBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    valBtn.translatesAutoresizingMaskIntoConstraints = NO;
    valBtn.tag = tag;
    valBtn.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightSemibold];
    [valBtn setTitleColor:HFSidebarBlue() forState:UIControlStateNormal];
    [valBtn setTitle:valueText forState:UIControlStateNormal];
    valBtn.backgroundColor = [HFSidebarBlue() colorWithAlphaComponent:0.12];
    valBtn.layer.cornerRadius = 6.0;
    valBtn.contentEdgeInsets = UIEdgeInsetsMake(3.0, 8.0, 3.0, 8.0);
    [valBtn addTarget:self action:@selector(_tapNumericValueButton:) forControlEvents:UIControlEventTouchUpInside];

    UISlider *slider = [UISlider new];
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    slider.minimumTrackTintColor = HFSidebarBlue();
    slider.minimumValue = minV;
    slider.maximumValue = maxV;
    slider.value = curV;
    slider.tag = tag;
    objc_setAssociatedObject(slider, "hfValBtn", valBtn, OBJC_ASSOCIATION_ASSIGN);
    [slider addTarget:self action:@selector(_cutoutSliderChanged:) forControlEvents:UIControlEventValueChanged];

    [cell.contentView addSubview:titleLbl];
    [cell.contentView addSubview:valBtn];
    [cell.contentView addSubview:slider];

    [NSLayoutConstraint activateConstraints:@[
        [titleLbl.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
        [titleLbl.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:11.0],

        [valBtn.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
        [valBtn.centerYAnchor constraintEqualToAnchor:titleLbl.centerYAnchor],
        [valBtn.leadingAnchor constraintGreaterThanOrEqualToAnchor:titleLbl.trailingAnchor constant:8.0],

        [slider.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
        [slider.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
        [slider.topAnchor constraintEqualToAnchor:titleLbl.bottomAnchor constant:8.0],
        [slider.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8.0],
    ]];
    return cell;
}

- (void)_cutoutSwitchChanged:(UISwitch *)sw {
    NSString *key = objc_getAssociatedObject(sw, "hfKey");
    if (key.length) {
        HFBundleWritePreference(key, @(sw.on));
    }
}

- (void)_cutoutSliderChanged:(UISlider *)slider {
    UIButton *valBtn = objc_getAssociatedObject(slider, "hfValBtn");
    CGFloat stepped = 0.0;
    NSString *key = nil;
    if (slider.tag == 1) {
        stepped = round(slider.value * 2.0) / 2.0;
        key = HF_KEY_SIDEBAR_CUTOUT_TOP_OFFSET;
    } else if (slider.tag == 2) {
        stepped = round(slider.value);
        key = HF_KEY_SIDEBAR_CUTOUT_LENGTH;
    } else if (slider.tag == 3) {
        stepped = round(slider.value * 2.0) / 2.0;
        key = HF_KEY_SIDEBAR_CUTOUT_WIDTH;
    }
    if (!key) return;
    slider.value = (float)stepped;
    [valBtn setTitle:[NSString stringWithFormat:@"%.1f pt", stepped] forState:UIControlStateNormal];
    HFBundleWritePreferences(@{
        key: @(stepped),
        HF_KEY_SIDEBAR_CUTOUT_PRESET: @"custom",
    });
    // 更新第 2 节第 0 行的“自定义”文字，不打断当前滑条拖动
    UITableViewCell *presetCell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:2]];
    if (presetCell) {
        presetCell.detailTextLabel.text = @"自定义";
    }
}

- (void)_tapNumericValueButton:(UIButton *)btn {
    NSInteger tag = btn.tag;
    NSString *title = @"";
    NSString *key = nil;
    CGFloat minV = 0.0, maxV = 120.0, curV = 0.0;
    NSDictionary *p = HFBundleReadPreferences();

    if (tag == 1) {
        title = @"距屏幕顶部距离 (pt)";
        key = HF_KEY_SIDEBAR_CUTOUT_TOP_OFFSET;
        minV = 0.0; maxV = 120.0;
        curV = [p[key] doubleValue];
    } else if (tag == 2) {
        title = @"适配框长度 (pt)";
        key = HF_KEY_SIDEBAR_CUTOUT_LENGTH;
        minV = 40.0; maxV = 320.0;
        curV = [p[key] doubleValue];
    } else if (tag == 3) {
        title = @"适配框宽度 (pt)";
        key = HF_KEY_SIDEBAR_CUTOUT_WIDTH;
        minV = 10.0; maxV = 120.0;
        curV = [p[key] doubleValue];
    } else {
        return;
    }

    NSString *msg = [NSString stringWithFormat:@"请输入 %.0f ~ %.0f 之间的数值（支持小数）", minV, maxV];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeDecimalPad;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.text = [NSString stringWithFormat:@"%.1f", curV];
    }];
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        NSString *raw = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!raw.length) return;
        // 兼容中文小数点或逗号输入
        raw = [raw stringByReplacingOccurrencesOfString:@"," withString:@"."];
        raw = [raw stringByReplacingOccurrencesOfString:@"。" withString:@"."];
        NSScanner *scanner = [NSScanner scannerWithString:raw];
        double parsed = 0.0;
        if (![scanner scanDouble:&parsed] || !scanner.isAtEnd) return;
        CGFloat clamped = MAX(minV, MIN((CGFloat)parsed, maxV));
        clamped = round(clamped * 10.0) / 10.0;
        HFBundleWritePreferences(@{
            key: @(clamped),
            HF_KEY_SIDEBAR_CUTOUT_PRESET: @"custom",
        });
        [s.tableView reloadData];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == 2 && ip.row == 0) {
        HFSidebarCutoutPresetController *vc = [HFSidebarCutoutPresetController new];
        __weak typeof(self) weakSelf = self;
        vc.onPresetSelected = ^(HFCutoutPresetItem *preset) {
            (void)preset;
            [weakSelf.tableView reloadData];
        };
        [self.navigationController pushViewController:vc animated:YES];
    } else if (ip.section == 2 && ip.row == 1) {
        HFCutoutPresetItem *detected = HFDetectedCurrentDeviceCutoutPreset();
        if (detected) {
            HFBundleWritePreferences(@{
                HF_KEY_SIDEBAR_CUTOUT_PRESET:     detected.presetID,
                HF_KEY_SIDEBAR_CUTOUT_TOP_OFFSET: @(detected.topOffset),
                HF_KEY_SIDEBAR_CUTOUT_LENGTH:     @(detected.length),
                HF_KEY_SIDEBAR_CUTOUT_WIDTH:      @(detected.width),
            });
            [self.tableView reloadData];
        } else {
            NSString *machine = HFCurrentHardwareMachine();
            UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"未匹配到预置机型"
                                                                        message:[NSString stringWithFormat:@"当前设备标识（%@）不在 iPhone X ~ iPhone 15 Pro Max 预置列表中，请手动选择相近机型或拖动下方滑条微调。", machine.length ? machine : @"未知"]
                                                                 preferredStyle:UIAlertControllerStyleAlert];
            [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:ac animated:YES completion:nil];
        }
    }
}

@end

// ============================================================================
// 主页面：侧边栏设置（开关、锁定位置、长度、透明度、显示应用数[支持小数]、灵动岛/刘海适配、应用管理）
// ============================================================================

@interface HFSidebarSettingsController () <UITableViewDelegate, UITableViewDataSource>
@property (nonatomic, strong) UITableView *tableView;
@end

@implementation HFSidebarSettingsController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"侧边栏设置";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

    self.tableView = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    self.tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tableView.delegate = self;
    self.tableView.dataSource = self;
    [self.view addSubview:self.tableView];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv {
    (void)tv;
    return 4;
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    (void)tv;
    if (section == 0) return 2; // 启用开关、锁定位置
    if (section == 1) return 4; // 侧边条长度、侧边条透明度、离屏幕边缘距离、展开显示应用数
    if (section == 2) return 1; // 灵动岛/刘海适配
    return 1;                   // 侧边栏显示应用管理
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)section {
    (void)tv;
    if (section == 0) return @"基础开关";
    if (section == 1) return @"外观与尺寸";
    if (section == 2) return @"横屏刘海 / 灵动岛适配";
    return @"应用列表";
}

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)section {
    (void)tv;
    if (section == 0) return @"未锁定位置时，长按屏幕边缘触发条可上下拖动调节高度，拖过屏幕中线可切换左右贴边。";
    if (section == 1) return @"展开显示应用数支持小数或整数（例如设为 6.5 可让最下方应用露出一半）。";
    if (section == 2) return @"仅在横屏且侧边栏位于刘海/灵动岛一侧时生效，内置 iPhone X 至 iPhone 15 Pro Max 预置并支持实时适配框微调。";
    return @"支持搜索添加系统应用与个人应用、自定义图标，以及直接抓取当前挂在小窗中的应用。";
}

- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv;
    if (ip.section == 1) return 76.0;
    return 50.0;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    (void)tv;
    NSDictionary *p = HFBundleReadPreferences();
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.textLabel.font = [UIFont systemFontOfSize:15];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:14];

    if (ip.section == 0) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UISwitch *sw = [UISwitch new];
        sw.onTintColor = HFSidebarBlue();
        if (ip.row == 0) {
            cell.textLabel.text = @"启用侧边栏";
            sw.on = [p[HF_KEY_SIDEBAR_ENABLED] boolValue];
            objc_setAssociatedObject(sw, "hfKey", HF_KEY_SIDEBAR_ENABLED, OBJC_ASSOCIATION_COPY_NONATOMIC);
        } else {
            cell.textLabel.text = @"锁定侧边栏位置";
            sw.on = [p[HF_KEY_SIDEBAR_LOCK_POSITION] boolValue];
            objc_setAssociatedObject(sw, "hfKey", HF_KEY_SIDEBAR_LOCK_POSITION, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        [sw addTarget:self action:@selector(_switchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        return cell;
    }

    if (ip.section == 1) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        NSString *titleText = @"";
        NSString *defaultText = @"";
        NSString *valueText = @"";
        float minV = 0.0f, maxV = 1.0f, curV = 0.0f;
        NSInteger tag = ip.row + 1;

        if (ip.row == 0) {
            CGFloat val = [p[HF_KEY_SIDEBAR_BAR_LENGTH] doubleValue];
            if (val < 40.0) val = 96.0;
            titleText = @"侧边条长度";
            defaultText = @"默认 96 pt";
            valueText = [NSString stringWithFormat:@"%.0f pt", val];
            minV = 40.0f; maxV = 320.0f; curV = (float)val;
        } else if (ip.row == 1) {
            id rawAlpha = p[HF_KEY_SIDEBAR_BAR_ALPHA];
            CGFloat val = rawAlpha ? [rawAlpha doubleValue] : 0.22;
            val = MAX(0.0, MIN(val, 1.0));
            titleText = @"侧边条透明度";
            defaultText = @"默认 22%";
            valueText = [NSString stringWithFormat:@"%.0f%%", val * 100.0];
            minV = 0.0f; maxV = 1.00f; curV = (float)val;
        } else if (ip.row == 2) {
            id rawInset = p[HF_KEY_SIDEBAR_EDGE_INSET];
            CGFloat val = rawInset ? [rawInset doubleValue] : 2.0;
            val = MAX(0.0, MIN(round(val * 2.0) / 2.0, 16.0));
            titleText = @"侧边条离屏幕边缘距离";
            defaultText = @"默认 2.0 pt";
            valueText = [NSString stringWithFormat:@"%.1f pt", val];
            minV = 0.0f; maxV = 16.0f; curV = (float)val;
        } else {
            CGFloat val = [p[HF_KEY_SIDEBAR_VISIBLE_COUNT] doubleValue];
            if (val < 2.0) val = 6.5;
            val = round(val * 2.0) / 2.0;
            titleText = @"侧边栏展开显示应用数";
            defaultText = @"默认 6.5 个";
            valueText = (fabs(val - round(val)) < 0.01)
                ? [NSString stringWithFormat:@"%.0f 个", val]
                : [NSString stringWithFormat:@"%.1f 个", val];
            minV = 2.0f; maxV = 12.0f; curV = (float)val;
        }

        UILabel *titleLbl = [UILabel new];
        titleLbl.translatesAutoresizingMaskIntoConstraints = NO;
        titleLbl.font = [UIFont systemFontOfSize:15];
        titleLbl.textColor = UIColor.labelColor;
        titleLbl.text = titleText;

        UILabel *defLbl = [UILabel new];
        defLbl.translatesAutoresizingMaskIntoConstraints = NO;
        defLbl.font = [UIFont systemFontOfSize:11];
        defLbl.textColor = UIColor.tertiaryLabelColor;
        defLbl.text = defaultText;

        UILabel *valLbl = [UILabel new];
        valLbl.translatesAutoresizingMaskIntoConstraints = NO;
        valLbl.textAlignment = NSTextAlignmentRight;
        valLbl.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightSemibold];
        valLbl.textColor = HFSidebarBlue();
        valLbl.text = valueText;

        UISlider *slider = [UISlider new];
        slider.translatesAutoresizingMaskIntoConstraints = NO;
        slider.minimumTrackTintColor = HFSidebarBlue();
        slider.minimumValue = minV;
        slider.maximumValue = maxV;
        slider.value = curV;
        slider.tag = tag;
        objc_setAssociatedObject(slider, "hfValLbl", valLbl, OBJC_ASSOCIATION_ASSIGN);
        [slider addTarget:self action:@selector(_sliderChanged:) forControlEvents:UIControlEventValueChanged];

        [cell.contentView addSubview:titleLbl];
        [cell.contentView addSubview:defLbl];
        [cell.contentView addSubview:valLbl];
        [cell.contentView addSubview:slider];

        [NSLayoutConstraint activateConstraints:@[
            [titleLbl.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
            [titleLbl.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10.0],

            [defLbl.leadingAnchor constraintEqualToAnchor:titleLbl.trailingAnchor constant:6.0],
            [defLbl.centerYAnchor constraintEqualToAnchor:titleLbl.centerYAnchor],

            [valLbl.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
            [valLbl.centerYAnchor constraintEqualToAnchor:titleLbl.centerYAnchor],
            [valLbl.leadingAnchor constraintGreaterThanOrEqualToAnchor:defLbl.trailingAnchor constant:8.0],

            [slider.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
            [slider.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
            [slider.topAnchor constraintEqualToAnchor:titleLbl.bottomAnchor constant:6.0],
            [slider.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8.0],
        ]];
        return cell;
    }

    if (ip.section == 2) {
        BOOL avoidBar = [p[HF_KEY_SIDEBAR_CUTOUT_AVOID_BAR] boolValue];
        BOOL avoidPanel = [p[HF_KEY_SIDEBAR_CUTOUT_AVOID_PANEL] boolValue];
        BOOL showBox = [p[HF_KEY_SIDEBAR_CUTOUT_SHOW_OVERLAY] boolValue];
        cell.textLabel.text = @"灵动岛 / 刘海适配";
        if (avoidBar || avoidPanel) {
            cell.detailTextLabel.text = showBox ? @"已开启 · 展示适配框" : @"已开启";
        } else if (showBox) {
            cell.detailTextLabel.text = @"展示适配框";
        } else {
            cell.detailTextLabel.text = @"未开启";
        }
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }

    NSArray *apps = [p[HF_KEY_SIDEBAR_APPS] isKindOfClass:[NSArray class]] ? p[HF_KEY_SIDEBAR_APPS] : @[];
    cell.textLabel.text = @"侧边栏显示应用管理";
    cell.detailTextLabel.text = apps.count ? [NSString stringWithFormat:@"%lu 个", (unsigned long)apps.count] : @"默认";
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)_switchChanged:(UISwitch *)sw {
    NSString *key = objc_getAssociatedObject(sw, "hfKey");
    if (key.length) {
        HFBundleWritePreference(key, @(sw.on));
    }
}

- (void)_sliderChanged:(UISlider *)slider {
    UILabel *valLbl = objc_getAssociatedObject(slider, "hfValLbl");
    if (slider.tag == 1) {
        CGFloat v = round(slider.value);
        valLbl.text = [NSString stringWithFormat:@"%.0f pt", v];
        HFBundleWritePreference(HF_KEY_SIDEBAR_BAR_LENGTH, @(v));
    } else if (slider.tag == 2) {
        CGFloat v = round(slider.value * 100.0) / 100.0;
        valLbl.text = [NSString stringWithFormat:@"%.0f%%", v * 100.0];
        HFBundleWritePreference(HF_KEY_SIDEBAR_BAR_ALPHA, @(v));
    } else if (slider.tag == 3) {
        CGFloat stepped = round(slider.value * 2.0) / 2.0;
        slider.value = (float)stepped;
        valLbl.text = [NSString stringWithFormat:@"%.1f pt", stepped];
        HFBundleWritePreference(HF_KEY_SIDEBAR_EDGE_INSET, @(stepped));
    } else if (slider.tag == 4) {
        CGFloat stepped = round(slider.value * 2.0) / 2.0;
        slider.value = (float)stepped;
        valLbl.text = (fabs(stepped - round(stepped)) < 0.01)
            ? [NSString stringWithFormat:@"%.0f 个", stepped]
            : [NSString stringWithFormat:@"%.1f 个", stepped];
        HFBundleWritePreference(HF_KEY_SIDEBAR_VISIBLE_COUNT, @(stepped));
    }
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == 2 && ip.row == 0) {
        HFSidebarCutoutSettingsController *vc = [HFSidebarCutoutSettingsController new];
        [self.navigationController pushViewController:vc animated:YES];
    } else if (ip.section == 3 && ip.row == 0) {
        HFSidebarAppManagerController *vc = [HFSidebarAppManagerController new];
        [self.navigationController pushViewController:vc animated:YES];
    }
}

@end
