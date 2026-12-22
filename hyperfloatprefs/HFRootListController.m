#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#include <roothide.h>

static NSString *const kHFPrefsChangedNotification = @"com.lf.hyperfloat/prefsChanged";
static NSString *const kHFOpenTestWindowNotification = @"com.lf.hyperfloat/openTestWindow";

static inline NSString *HFPrefsPlistPath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/com.lf.hyperfloat.plist");
}

static inline NSString *HFPrefsLogDirPath(void) {
    return jbroot(@"/var/mobile/Library/Logs/HyperFloat");
}

static inline NSString *HFPrefsLogFilePath(void) {
    return [HFPrefsLogDirPath() stringByAppendingPathComponent:@"hyperfloat.log"];
}

@interface HFRootListController : PSListController
@end

@implementation HFRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)_postDarwinNotification:(NSString *)name {
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)name,
        NULL, NULL, YES
    );
}

- (void)_writePrefsDict:(NSMutableDictionary *)prefs {
    NSString *path = HFPrefsPlistPath();
    NSString *dir = [path stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [prefs writeToFile:path atomically:YES];
    [self _postDarwinNotification:kHFPrefsChangedNotification];
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = specifier.properties[@"key"];
    if (!key) return specifier.properties[@"default"];
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:HFPrefsPlistPath()];
    if (prefs && prefs[key] != nil) {
        return prefs[key];
    }
    return specifier.properties[@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = specifier.properties[@"key"];
    if (!key) return;

    NSMutableDictionary *prefs = [NSMutableDictionary dictionaryWithContentsOfFile:HFPrefsPlistPath()] ?: [NSMutableDictionary dictionary];
    if (value) {
        prefs[key] = value;
    } else {
        [prefs removeObjectForKey:key];
    }
    [self _writePrefsDict:prefs];
}

- (void)openBlankTestWindow {
    // 拉起空白测试小窗时自动打开红框显示，方便直接观察与交互测试
    NSMutableDictionary *prefs = [NSMutableDictionary dictionaryWithContentsOfFile:HFPrefsPlistPath()] ?: [NSMutableDictionary dictionary];
    prefs[@"showTouchZoneOverlay"] = @YES;
    [self _writePrefsDict:prefs];
    [self reloadSpecifiers];
    [self _postDarwinNotification:kHFOpenTestWindowNotification];
}

- (void)resetTouchZones {
    NSMutableDictionary *prefs = [NSMutableDictionary dictionaryWithContentsOfFile:HFPrefsPlistPath()] ?: [NSMutableDictionary dictionary];
    prefs[@"topBarInnerHeight"]    = @(24.0);
    prefs[@"topBarOuterHeight"]    = @(14.0);
    prefs[@"cornerInnerSize"]      = @(16.0);
    prefs[@"cornerOuterSize"]      = @(24.0);
    prefs[@"bottomBarInnerHeight"] = @(20.0);
    prefs[@"bottomBarOuterHeight"] = @(18.0);
    prefs[@"bottomBarWidth"]       = @(96.0);
    [self _writePrefsDict:prefs];
    [self reloadSpecifiers];
}

#pragma mark - 日志管理

- (void)_showAlertTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)copyLogDirectory {
    NSString *dir = HFPrefsLogDirPath();
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [UIPasteboard generalPasteboard].string = dir;
    [self _showAlertTitle:@"已复制日志目录" message:dir];
}

- (void)copyLogContents {
    NSString *filePath = HFPrefsLogFilePath();
    NSError *err = nil;
    NSString *content = [NSString stringWithContentsOfFile:filePath encoding:NSUTF8StringEncoding error:&err];
    if (content.length == 0) {
        [self _showAlertTitle:@"暂无日志" message:@"当前日志文件为空或尚未生成。如需记录，请先开启上方“启用调试日志”。"];
        return;
    }
    [UIPasteboard generalPasteboard].string = content;
    NSUInteger lineCount = [content componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]].count;
    [self _showAlertTitle:@"已复制日志内容" message:[NSString stringWithFormat:@"共复制 %lu 行（%lu 字符）到剪贴板。", (unsigned long)lineCount, (unsigned long)content.length]];
}

- (void)clearLogFile {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *filePath = HFPrefsLogFilePath();
    BOOL removedAny = NO;
    if ([fm fileExistsAtPath:filePath]) {
        removedAny = [fm removeItemAtPath:filePath error:nil];
    }
    [self _showAlertTitle:@"清理完成" message:removedAny ? @"已删除日志文件。" : @"当前没有需要清理的日志文件。"];
}

@end
