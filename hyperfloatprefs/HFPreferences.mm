#import "HFPreferences.h"
#import "../HFSettingsKeys.h"
#import <CoreFoundation/CoreFoundation.h>
#include <roothide.h>

static NSString *HFPrefsPath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/com.lf.hyperfloat.plist");
}

NSString *HFBundleLogDirectoryPath(void) {
    return jbroot(@"/var/mobile/Library/Logs/HyperFloat");
}

NSString *HFBundleLogFilePath(void) {
    return [HFBundleLogDirectoryPath() stringByAppendingPathComponent:@"hyperfloat.log"];
}

NSString *HFBundleActiveWindowsStatePath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/com.lf.hyperfloat.active_windows.plist");
}

NSString *HFBundleSidebarIconsDirectoryPath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/HyperFloatSidebarIcons");
}

NSDictionary *HFBundleDefaultPreferences(void) {
    return @{
        HF_KEY_SINGLE_WINDOW_MODE:   @NO,
        HF_KEY_MAX_WINDOWS:          @4,
        HF_KEY_DOUBLE_TAP_MINI_FULLSCREEN: @YES,
        HF_KEY_DOUBLE_TAP_MINI_INTERVAL_MS: @200,
        HF_KEY_SWITCHER_LONGPRESS:   @YES,
        HF_KEY_ICON_MENU_ENABLED:    @YES,

        HF_KEY_NOTIF_MINI_WINDOW:      @NO,
        HF_KEY_NOTIF_BANNER_TAP:       @NO,
        HF_KEY_NOTIF_BANNER_HOLD_MODE: @2,
        HF_KEY_NOTIF_NC_TAP:           @NO,
        HF_KEY_NOTIF_NC_HOLD_MODE:     @2,

        HF_KEY_CORNER_RADIUS:        @28,
        HF_KEY_MINI_WINDOW_WIDTH:    @110,
        HF_KEY_SWITCHER_ICON_SCALE:  @100,
        HF_KEY_BLUR_BACKGROUND:      @YES,
        HF_KEY_KEEP_IN_NC:           @YES,
        HF_KEY_KEEP_IN_CC:           @YES,
        HF_KEY_FREE_RESIZE:          @YES,
        HF_KEY_KEYBOARD_IN_WINDOW:   @NO,
        HF_KEY_KEYBOARD_FORCE_STRETCH: @NO,
        HF_KEY_NEW_SWIPE_UP_CLOSE_ANIM: @YES,
        HF_KEY_FULLSCREEN_EXPAND_ANIM:  @YES,
        HF_KEY_SIDEBAR_APPEARANCE_MODE: @0,
        HF_KEY_WINDOW_MASK_APPEARANCE_MODE: @0,

        HF_KEY_SIDEBAR_ENABLED:      @YES,
        HF_KEY_SIDEBAR_LOCK_POSITION: @NO,
        HF_KEY_SIDEBAR_BAR_LENGTH:   @96.0,
        HF_KEY_SIDEBAR_BAR_ALPHA:    @0.22,
        HF_KEY_SIDEBAR_EDGE_INSET:   @2.0,
        HF_KEY_SIDEBAR_VISIBLE_COUNT: @6.5,
        HF_KEY_SIDEBAR_IS_RIGHT:     @NO,
        HF_KEY_SIDEBAR_Y_RATIO:      @0.26,
        HF_KEY_SIDEBAR_APPS:         @[],
        HF_KEY_SIDEBAR_CUSTOM_ICONS: @{},
        HF_KEY_SIDEBAR_CUTOUT_SHOW_OVERLAY: @NO,
        HF_KEY_SIDEBAR_CUTOUT_AVOID_BAR:    @NO,
        HF_KEY_SIDEBAR_CUTOUT_AVOID_PANEL:  @NO,
        HF_KEY_SIDEBAR_CUTOUT_PRESET:       @"iPhone15Pro",
        HF_KEY_SIDEBAR_CUTOUT_TOP_OFFSET:   @11.0,
        HF_KEY_SIDEBAR_CUTOUT_LENGTH:       @126.0,
        HF_KEY_SIDEBAR_CUTOUT_WIDTH:        @37.0,

        HF_KEY_SIDE_DOCKING:         @YES,
        HF_KEY_DISABLE_BOTTOM_BAR_QUICK_CLOSE: @NO,
        HF_KEY_TAP_TOP_BAR_SIDE_MINI: @NO,
        HF_KEY_FLING_TOP_CORNER_MINI: @NO,
        HF_KEY_LONG_PRESS_MENU:      @YES,
        HF_KEY_GESTURE_ENABLED:      @YES,
        HF_KEY_PILL_BUTTONS_NORMAL:  @[@"dock", @"mini", @"dismiss", @"close", @"fullscreen"],
        HF_KEY_PILL_BUTTONS_COMPACT: @[@"dock", @"mini", @"close"],

        HF_KEY_TOUCH_ZONE_MODE:      @1,
        HF_KEY_SHOW_TOUCH_OVERLAY:   @NO,
        HF_KEY_TOP_BAR_INNER:        @24.0,
        HF_KEY_TOP_BAR_OUTER:        @14.0,
        HF_KEY_TOP_BAR_WIDTH:        @88.0,
        HF_KEY_TOP_DRAG_INNER:       @24.0,
        HF_KEY_TOP_DRAG_OUTER:       @14.0,
        HF_KEY_CORNER_INNER:         @16.0,
        HF_KEY_CORNER_OUTER:         @24.0,
        HF_KEY_BOTTOM_BAR_INNER:     @20.0,
        HF_KEY_BOTTOM_BAR_OUTER:     @18.0,
        HF_KEY_BOTTOM_BAR_WIDTH:     @96.0,

        HF_KEY_CAMERA_BACKGROUND:    @YES,
        HF_KEY_FORCE_FOREGROUND:     @YES,
        HF_KEY_CUSTOM_SCENE:         @YES,

        HF_KEY_DEBUG_LOG_ENABLED:    @NO,
    };
}

static void HFEnsurePrefsDirectory(NSString *path) {
    NSString *dir = [path stringByDeletingLastPathComponent];
    if (dir.length > 0) {
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
    }
}

NSDictionary *HFBundleReadPreferences(void) {
    NSMutableDictionary *merged = [HFBundleDefaultPreferences() mutableCopy];
    NSString *path = HFPrefsPath();
    NSDictionary *disk = path ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
    if ([disk isKindOfClass:[NSDictionary class]]) {
        [merged addEntriesFromDictionary:disk];
    }
    return merged;
}

BOOL HFBundleWritePreference(NSString *key, id value) {
    if (!key.length || !value) return NO;
    return HFBundleWritePreferences(@{key: value});
}

BOOL HFBundleWritePreferences(NSDictionary *updates) {
    if (!updates.count) return NO;
    NSString *path = HFPrefsPath();
    if (!path) return NO;
    HFEnsurePrefsDirectory(path);
    NSMutableDictionary *prefs = [HFBundleReadPreferences() mutableCopy];
    [prefs addEntriesFromDictionary:updates];
    BOOL ok = [prefs writeToFile:path atomically:YES];
    if (ok) HFBundlePostSettingsChanged();
    return ok;
}

BOOL HFBundleReplacePreferences(NSDictionary *preferences) {
    NSString *path = HFPrefsPath();
    if (!path) return NO;
    HFEnsurePrefsDirectory(path);
    BOOL ok = [preferences writeToFile:path atomically:YES];
    if (ok) HFBundlePostSettingsChanged();
    return ok;
}

static void HFPostDarwinNotification(NSString *name) {
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)name,
        NULL, NULL, YES
    );
}

void HFBundlePostSettingsChanged(void) {
    HFPostDarwinNotification(HF_PREFS_CHANGED_NOTIFICATION);
}

void HFBundlePostOpenTestWindow(void) {
    HFPostDarwinNotification(HF_OPEN_TEST_WIN_NOTIFICATION);
}

BOOL HFBundleGetBool(NSString *key, BOOL fallback) {
    id v = HFBundleReadPreferences()[key];
    return v ? [v boolValue] : fallback;
}

NSInteger HFBundleGetInteger(NSString *key, NSInteger fallback) {
    id v = HFBundleReadPreferences()[key];
    return v ? [v integerValue] : fallback;
}

CGFloat HFBundleGetFloat(NSString *key, CGFloat fallback) {
    id v = HFBundleReadPreferences()[key];
    return v ? (CGFloat)[v doubleValue] : fallback;
}
