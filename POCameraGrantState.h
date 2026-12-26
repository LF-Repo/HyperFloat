#ifndef PO_CAMERA_GRANT_STATE_H
#define PO_CAMERA_GRANT_STATE_H

#import <Foundation/Foundation.h>
#include <sys/stat.h>
#include <roothide.h>

static NSString * const POCameraGrantDomain = @"com.lf.hyperfloat.camera";
static NSString * const POCameraGrantBundleIdentifierKey = @"__cameraForegroundGrantBundleId";
static NSString * const POCameraGrantStateChangedNotification = @"com.lf.hyperfloat.camera-state-changed";

static NSString *POCameraCachedGrantBundleIdentifier = nil;
static CFAbsoluteTime POCameraCachedGrantTimestamp = 0;
static BOOL POCameraCachedGrantValid = NO;

NS_INLINE NSString *POCameraGrantFilePath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/com.lf.hyperfloat.camera.plist");
}

NS_INLINE void POCameraGrantStateInvalidateCaches(void) {
    @synchronized (POCameraGrantDomain) {
        POCameraCachedGrantValid = NO;
    }
}

NS_INLINE void POSetCameraForegroundGrantBundleIdentifier(NSString *bundleIdentifier) {
    @synchronized (POCameraGrantDomain) {
        NSString *path = POCameraGrantFilePath();
        NSString *dir = [path stringByDeletingLastPathComponent];
        if (dir.length > 0 && ![[NSFileManager defaultManager] fileExistsAtPath:dir]) {
            [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        }
        NSMutableDictionary *payload = [NSMutableDictionary dictionary];
        if (bundleIdentifier.length > 0) {
            payload[POCameraGrantBundleIdentifierKey] = bundleIdentifier;
        }
        [payload writeToFile:path atomically:NO];
        chmod(path.fileSystemRepresentation, 0644);

        POCameraCachedGrantBundleIdentifier = [bundleIdentifier copy];
        POCameraCachedGrantTimestamp = CFAbsoluteTimeGetCurrent();
        POCameraCachedGrantValid = YES;
    }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                          (__bridge CFStringRef)POCameraGrantStateChangedNotification,
                                          NULL,
                                          NULL,
                                          true);
}

NS_INLINE NSString *POCameraForegroundGrantBundleIdentifier(void) {
    @synchronized (POCameraGrantDomain) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (POCameraCachedGrantValid && (now - POCameraCachedGrantTimestamp) < 0.25) {
            return POCameraCachedGrantBundleIdentifier;
        }

        NSDictionary *payload = [NSDictionary dictionaryWithContentsOfFile:POCameraGrantFilePath()];
        id value = payload[POCameraGrantBundleIdentifierKey];
        if ([value isKindOfClass:[NSString class]] && [(NSString *)value length] > 0) {
            POCameraCachedGrantBundleIdentifier = [value copy];
        } else {
            POCameraCachedGrantBundleIdentifier = nil;
        }
        POCameraCachedGrantTimestamp = now;
        POCameraCachedGrantValid = YES;
        return POCameraCachedGrantBundleIdentifier;
    }
}

#endif
