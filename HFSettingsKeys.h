#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

// ── 版本与通知 ──
// 默认版本号仅作兜底；构建时由根目录 VERSION.txt 文件通过 -DHF_VERSION_RAW 自动注入
#ifndef HF_VERSION_RAW
#define HF_VERSION_RAW "1.0.10"
#endif
#define HF_VERSION_STRING               @HF_VERSION_RAW
#define HF_PREFS_DOMAIN                 @"com.lf.hyperfloat"
#define HF_PREFS_CHANGED_NOTIFICATION   @"com.lf.hyperfloat/prefsChanged"
#define HF_OPEN_TEST_WIN_NOTIFICATION   @"com.lf.hyperfloat/openTestWindow"

// ── 浮窗行为 ──
#define HF_KEY_SINGLE_WINDOW_MODE       @"HFSingleWindowMode"
#define HF_KEY_MAX_WINDOWS              @"HFMaxWindows"
#define HF_KEY_DOUBLE_TAP_MINI_FULLSCREEN @"HFDoubleTapMiniFullscreen"
#define HF_KEY_DOUBLE_TAP_MINI_INTERVAL_MS @"HFDoubleTapMiniIntervalMs"
#define HF_KEY_SWITCHER_LONGPRESS       @"HFSwitcherLongPress"
#define HF_KEY_ICON_MENU_ENABLED        @"HFIconMenuEnabled"

// ── 通知打开小窗 ──
#define HF_KEY_NOTIF_MINI_WINDOW        @"HFNotifMiniWindow"
#define HF_KEY_NOTIF_BANNER_TAP         @"HFNotifBannerTap"
#define HF_KEY_NOTIF_BANNER_HOLD_MODE   @"HFNotifBannerHoldMode"
#define HF_KEY_NOTIF_NC_TAP             @"HFNotifNCTap"
#define HF_KEY_NOTIF_NC_HOLD_MODE       @"HFNotifNCHoldMode"

// ── 外观与输入法 ──
#define HF_KEY_CORNER_RADIUS            @"HFCornerRadius"
#define HF_KEY_MINI_WINDOW_WIDTH        @"HFMiniWindowWidth"
#define HF_KEY_SWITCHER_ICON_SCALE      @"HFSwitcherIconScale"
#define HF_KEY_BLUR_BACKGROUND          @"HFBlurBackground"
#define HF_KEY_KEEP_IN_NC               @"HFKeepWindowInNC"
#define HF_KEY_KEEP_IN_CC               @"HFKeepWindowInCC"
#define HF_KEY_FREE_RESIZE              @"HFFreeResizeEnabled"
#define HF_KEY_KEYBOARD_IN_WINDOW       @"keyboardInWindowEnabled"
#define HF_KEY_KEYBOARD_FORCE_STRETCH   @"keyboardForceStretchEnabled"
#define HF_KEY_NEW_SWIPE_UP_CLOSE_ANIM  @"HFNewSwipeUpCloseAnim"
#define HF_KEY_FULLSCREEN_EXPAND_ANIM   @"HFFullscreenExpandAnim"
#define HF_KEY_SIDEBAR_APPEARANCE_MODE  @"HFSidebarAppearanceMode"
#define HF_KEY_WINDOW_MASK_APPEARANCE_MODE @"HFWindowMaskAppearanceMode"

// ── 侧边栏呼出小窗 ──
#define HF_KEY_SIDEBAR_ENABLED          @"HFSidebarEnabled"
#define HF_KEY_SIDEBAR_LOCK_POSITION    @"HFSidebarLockPosition"
#define HF_KEY_SIDEBAR_BAR_LENGTH       @"HFSidebarBarLength"
#define HF_KEY_SIDEBAR_BAR_ALPHA        @"HFSidebarBarAlpha"
#define HF_KEY_SIDEBAR_EDGE_INSET       @"HFSidebarEdgeInset"
#define HF_KEY_SIDEBAR_VISIBLE_COUNT    @"HFSidebarVisibleCount"
#define HF_KEY_SIDEBAR_IS_RIGHT         @"HFSidebarIsRight"
#define HF_KEY_SIDEBAR_Y_RATIO          @"HFSidebarYRatio"
#define HF_KEY_SIDEBAR_APPS             @"HFSidebarApps"
#define HF_KEY_SIDEBAR_CUSTOM_ICONS     @"HFSidebarCustomIcons"
#define HF_KEY_SIDEBAR_CUTOUT_SHOW_OVERLAY @"HFSidebarCutoutShowOverlay"
#define HF_KEY_SIDEBAR_CUTOUT_AVOID_BAR    @"HFSidebarCutoutAvoidBar"
#define HF_KEY_SIDEBAR_CUTOUT_AVOID_PANEL  @"HFSidebarCutoutAvoidPanel"
#define HF_KEY_SIDEBAR_CUTOUT_PRESET       @"HFSidebarCutoutPreset"
#define HF_KEY_SIDEBAR_CUTOUT_TOP_OFFSET   @"HFSidebarCutoutTopOffset"
#define HF_KEY_SIDEBAR_CUTOUT_LENGTH       @"HFSidebarCutoutLength"
#define HF_KEY_SIDEBAR_CUTOUT_WIDTH        @"HFSidebarCutoutWidth"

// ── 手势与触控热区 ──
#define HF_KEY_SIDE_DOCKING             @"HFSideDocking"
#define HF_KEY_DISABLE_BOTTOM_BAR_QUICK_CLOSE @"HFDisableBottomBarQuickClose"
#define HF_KEY_TAP_TOP_BAR_SIDE_MINI    @"HFTapTopBarSideMini"
#define HF_KEY_FLING_TOP_CORNER_MINI    @"HFFlingTopCornerMini"
#define HF_KEY_LONG_PRESS_MENU          @"HFLongPressMenu"
#define HF_KEY_GESTURE_ENABLED          @"HFGestureEnabled"
#define HF_KEY_PILL_BUTTONS_NORMAL      @"HFPillButtonsNormal"
#define HF_KEY_PILL_BUTTONS_COMPACT     @"HFPillButtonsCompact"

#define HF_KEY_TOUCH_ZONE_MODE          @"HFTouchZoneMode"
#define HF_KEY_SHOW_TOUCH_OVERLAY       @"showTouchZoneOverlay"
#define HF_KEY_TOP_BAR_INNER            @"topBarInnerHeight"
#define HF_KEY_TOP_BAR_OUTER            @"topBarOuterHeight"
#define HF_KEY_TOP_BAR_WIDTH            @"topBarWidth"
#define HF_KEY_TOP_DRAG_INNER           @"topDragBarInnerHeight"
#define HF_KEY_TOP_DRAG_OUTER           @"topDragBarOuterHeight"
#define HF_KEY_CORNER_INNER             @"cornerInnerSize"
#define HF_KEY_CORNER_OUTER             @"cornerOuterSize"
#define HF_KEY_BOTTOM_BAR_INNER         @"bottomBarInnerHeight"
#define HF_KEY_BOTTOM_BAR_OUTER         @"bottomBarOuterHeight"
#define HF_KEY_BOTTOM_BAR_WIDTH         @"bottomBarWidth"

// ── 兼容性 ──
#define HF_KEY_CAMERA_BACKGROUND        @"HFCameraBackground"
#define HF_KEY_FORCE_FOREGROUND         @"HFForceForeground"
#define HF_KEY_CUSTOM_SCENE             @"HFCustomScene"

// ── 调试与日志 ──
#define HF_KEY_DEBUG_LOG_ENABLED        @"debugLogEnabled"
