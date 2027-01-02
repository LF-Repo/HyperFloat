#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NSDictionary *HFBundleDefaultPreferences(void);
NSDictionary *HFBundleReadPreferences(void);
BOOL HFBundleWritePreference(NSString *key, id value);
BOOL HFBundleWritePreferences(NSDictionary *updates);
BOOL HFBundleReplacePreferences(NSDictionary *preferences);
void HFBundlePostSettingsChanged(void);
void HFBundlePostOpenTestWindow(void);

NSString *HFBundleLogDirectoryPath(void);
NSString *HFBundleLogFilePath(void);
NSString *HFBundleActiveWindowsStatePath(void);
NSString *HFBundleSidebarIconsDirectoryPath(void);

BOOL      HFBundleGetBool(NSString *key, BOOL fallback);
NSInteger HFBundleGetInteger(NSString *key, NSInteger fallback);
CGFloat   HFBundleGetFloat(NSString *key, CGFloat fallback);
