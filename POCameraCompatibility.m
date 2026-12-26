#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdint.h>
#import <stdarg.h>
#include <substrate.h>
#import "POCameraGrantState.h"

typedef BOOL (*POCameraAccessGetterIMP)(id, SEL);

static POCameraAccessGetterIMP POOriginalApplicationStateMonitorHasBackgroundCameraAccess = NULL;
static POCameraAccessGetterIMP POOriginalSessionMonitorClientHasBackgroundCameraAccess = NULL;

static BOOL POApplicationStateMonitorHookInstalled = NO;
static BOOL POSessionMonitorClientHookInstalled = NO;
static NSHashTable *POTrackedCaptureSessions = nil;

static BOOL POIsTargetCameraDaemon(void) {
    NSString *processName = NSProcessInfo.processInfo.processName.lowercaseString;
    NSString *bundleIdentifier = NSBundle.mainBundle.bundleIdentifier.lowercaseString;
    return [processName isEqualToString:@"mediaserverd"] ||
           [processName containsString:@"cameracaptured"] ||
           [bundleIdentifier isEqualToString:@"com.apple.cameracaptured"];
}

static NSString *POCameraClientApplicationIdentifier(id object) {
    SEL selector = @selector(applicationID);
    if (!object || ![object respondsToSelector:selector]) return nil;
    @try {
        id value = ((id (*)(id, SEL))objc_msgSend)(object, selector);
        return [value isKindOfClass:[NSString class]] ? value : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static BOOL POCameraGrantMatchesClient(id object) {
    NSString *grantedBundleIdentifier = POCameraForegroundGrantBundleIdentifier();
    if (grantedBundleIdentifier.length == 0) return NO;
    NSString *applicationIdentifier = POCameraClientApplicationIdentifier(object);
    return applicationIdentifier.length > 0 &&
           [applicationIdentifier isEqualToString:grantedBundleIdentifier];
}

static BOOL POApplicationStateMonitorHasBackgroundCameraAccess(id self, SEL _cmd) {
    BOOL grantMatches = POCameraGrantMatchesClient(self);
    BOOL original = POOriginalApplicationStateMonitorHasBackgroundCameraAccess
        ? POOriginalApplicationStateMonitorHasBackgroundCameraAccess(self, _cmd)
        : NO;
    return grantMatches ? YES : original;
}

static BOOL POSessionMonitorClientHasBackgroundCameraAccess(id self, SEL _cmd) {
    BOOL grantMatches = POCameraGrantMatchesClient(self);
    BOOL original = POOriginalSessionMonitorClientHasBackgroundCameraAccess
        ? POOriginalSessionMonitorClientHasBackgroundCameraAccess(self, _cmd)
        : NO;
    return grantMatches ? YES : original;
}

static BOOL POCanHookCameraMethod(Class targetClass, SEL selector, unsigned int argumentCount) {
    Method method = targetClass ? class_getInstanceMethod(targetClass, selector) : NULL;
    return method && method_getNumberOfArguments(method) == argumentCount;
}

static BOOL POCameraLegacyMonitorFlag(id object, const char *name) {
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    if (!ivar) return NO;
    uint8_t *address = (uint8_t *)(__bridge void *)object + ivar_getOffset(ivar);
    return *(BOOL *)address;
}

static unsigned int POCameraLegacyMonitorUnsignedInt(id object, const char *name) {
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    if (!ivar) return 0;
    uint8_t *address = (uint8_t *)(__bridge void *)object + ivar_getOffset(ivar);
    return *(unsigned int *)address;
}

static int POCameraLegacyMonitorClientType(id object) {
    SEL selector = @selector(clientType);
    if (!object || ![object respondsToSelector:selector]) return 0;
    return ((int (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL POCameraForegroundApplicationState(id object, int *state) {
    Class monitorClass = object_getClass(object);
    SEL selector = NSSelectorFromString(@"_applicationStateForBKSApplicationState:clientType:");
    Method method = monitorClass ? class_getClassMethod(monitorClass, selector) : NULL;
    if (!method || method_getNumberOfArguments(method) != 4) return NO;
    unsigned int bksApplicationState = POCameraLegacyMonitorUnsignedInt(object, "_bksApplicationState");
    int clientType = POCameraLegacyMonitorClientType(object);
    int foregroundState = ((int (*)(id, SEL, unsigned int, int))objc_msgSend)(
        (id)monitorClass, selector, bksApplicationState, clientType);
    if (state) *state = foregroundState;
    return YES;
}

typedef int (*POCameraResolveApplicationStateIMP)(id, SEL);
static POCameraResolveApplicationStateIMP POOriginalSessionMonitorResolveApplicationState = NULL;
static BOOL POSessionMonitorResolveStateHookInstalled = NO;

static int POSessionMonitorResolveApplicationState(id self, SEL _cmd) {
    int resolvedState = POOriginalSessionMonitorResolveApplicationState
        ? POOriginalSessionMonitorResolveApplicationState(self, _cmd) : 0;
    BOOL grantMatches = POCameraGrantMatchesClient(self);
    BOOL canOverride = grantMatches &&
        !POCameraLegacyMonitorFlag(self, "_invalid") &&
        !POCameraLegacyMonitorFlag(self, "_deviceIsLocked");
    int foregroundState = 0;
    BOOL hasForegroundState = canOverride &&
        POCameraForegroundApplicationState(self, &foregroundState);
    return hasForegroundState ? foregroundState : resolvedState;
}

static void POInstallCameraCompatibilityHooks(void) {
    if (!POIsTargetCameraDaemon()) return;

    @synchronized ([NSProcessInfo class]) {
        SEL hasBackgroundCameraAccess = @selector(hasBackgroundCameraAccess);

        if (!POApplicationStateMonitorHookInstalled) {
            Class applicationStateMonitorClient = objc_getClass("FigCaptureClientApplicationStateMonitorClient");
            if (POCanHookCameraMethod(applicationStateMonitorClient, hasBackgroundCameraAccess, 2)) {
                MSHookMessageEx(applicationStateMonitorClient,
                                hasBackgroundCameraAccess,
                                (IMP)POApplicationStateMonitorHasBackgroundCameraAccess,
                                (IMP *)&POOriginalApplicationStateMonitorHasBackgroundCameraAccess);
                POApplicationStateMonitorHookInstalled = YES;
            }
        }

        if (!POSessionMonitorClientHookInstalled) {
            Class sessionMonitorClient = objc_getClass("FigCaptureClientSessionMonitorClient");
            if (POCanHookCameraMethod(sessionMonitorClient, hasBackgroundCameraAccess, 2)) {
                MSHookMessageEx(sessionMonitorClient,
                                hasBackgroundCameraAccess,
                                (IMP)POSessionMonitorClientHasBackgroundCameraAccess,
                                (IMP *)&POOriginalSessionMonitorClientHasBackgroundCameraAccess);
                POSessionMonitorClientHookInstalled = YES;
            }
        }

        if (!POSessionMonitorResolveStateHookInstalled) {
            Class sessionMonitor = objc_getClass("FigCaptureClientSessionMonitor");
            SEL resolveApplicationState = NSSelectorFromString(@"_resolveApplicationState");
            NSOperatingSystemVersion version = NSProcessInfo.processInfo.operatingSystemVersion;
            BOOL usesLegacySessionMonitorStateMachine = (version.majorVersion == 14 || version.majorVersion == 15);
            if (usesLegacySessionMonitorStateMachine &&
                POCanHookCameraMethod(sessionMonitor, resolveApplicationState, 2)) {
                MSHookMessageEx(sessionMonitor,
                                resolveApplicationState,
                                (IMP)POSessionMonitorResolveApplicationState,
                                (IMP *)&POOriginalSessionMonitorResolveApplicationState);
                POSessionMonitorResolveStateHookInstalled = YES;
            }
        }
    }
}

static BOOL POAppCompatIsAppProcess(void);
static void POInstallAppCameraHooks(void);
static void POAppSyncMultitaskingCameraAccess(id session);

static void POTrackCaptureSession(id session) {
    if (!session) return;
    @synchronized ([NSProcessInfo class]) {
        if (!POTrackedCaptureSessions) {
            POTrackedCaptureSessions = [NSHashTable weakObjectsHashTable];
        }
        [POTrackedCaptureSessions addObject:session];
    }
}

static void POApplyGrantToTrackedSessions(void) {
    if (!POAppCompatIsAppProcess()) return;
    NSArray *sessions = nil;
    @synchronized ([NSProcessInfo class]) {
        sessions = POTrackedCaptureSessions ? [POTrackedCaptureSessions allObjects] : nil;
    }
    if (!sessions.count) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        for (id session in sessions) {
            POAppSyncMultitaskingCameraAccess(session);
        }
    });
}

static void POCameraGrantStateDidChange(CFNotificationCenterRef __unused center,
                                        void *__unused observer,
                                        CFStringRef __unused name,
                                        const void *__unused object,
                                        CFDictionaryRef __unused userInfo) {
    POCameraGrantStateInvalidateCaches();
    POApplyGrantToTrackedSessions();
}

static void POCameraRegisterStateObservers(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CFNotificationCenterRef center = CFNotificationCenterGetDarwinNotifyCenter();
        CFNotificationCenterAddObserver(center, NULL, POCameraGrantStateDidChange,
                                        (__bridge CFStringRef)POCameraGrantStateChangedNotification,
                                        NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    });
}

static void POCameraImageDidLoad(const struct mach_header *header, intptr_t slide) {
    (void)header;
    (void)slide;
    if (POAppCompatIsAppProcess()) {
        POInstallAppCameraHooks();
    } else {
        POInstallCameraCompatibilityHooks();
    }
}

static BOOL POAppIsCameraGranted(void) {
    NSString *current = NSBundle.mainBundle.bundleIdentifier;
    NSString *granted = POCameraForegroundGrantBundleIdentifier();
    return current.length > 0 && granted.length > 0 && [current isEqualToString:granted];
}

static id (*POOriginalAVCaptureSessionInit)(id, SEL) = NULL;
static void (*POOriginalAVCaptureSessionBeginConfiguration)(id, SEL) = NULL;
static void (*POOriginalAVCaptureSessionStartRunning)(id, SEL) = NULL;

// 相机使用时全局禁用震动暂无法解决
static void POAppSyncMultitaskingCameraAccess(id session) {
    if (!session || !POAppIsCameraGranted()) return;

    SEL supportedSEL = NSSelectorFromString(@"isMultitaskingCameraAccessSupported");
    SEL enabledSEL = NSSelectorFromString(@"isMultitaskingCameraAccessEnabled");
    SEL setterSEL = NSSelectorFromString(@"setMultitaskingCameraAccessEnabled:");

    if (![session respondsToSelector:supportedSEL] ||
        ![session respondsToSelector:setterSEL]) {
        return;
    }

    @try {
        BOOL supported = ((BOOL (*)(id, SEL))objc_msgSend)(session, supportedSEL);
        if (!supported) return;

        BOOL enabled = NO;
        if ([session respondsToSelector:enabledSEL]) {
            enabled = ((BOOL (*)(id, SEL))objc_msgSend)(session, enabledSEL);
        }
        if (!enabled) {
            SEL beginSEL = NSSelectorFromString(@"beginConfiguration");
            SEL commitSEL = NSSelectorFromString(@"commitConfiguration");
            BOOL hasTxn = [session respondsToSelector:beginSEL] && [session respondsToSelector:commitSEL];
            if (hasTxn && POOriginalAVCaptureSessionBeginConfiguration) {
                POOriginalAVCaptureSessionBeginConfiguration(session, beginSEL);
            }
            ((void (*)(id, SEL, BOOL))objc_msgSend)(session, setterSEL, YES);
            if (hasTxn) {
                ((void (*)(id, SEL))objc_msgSend)(session, commitSEL);
            }
        }
    } @catch (__unused NSException *e) {}
}

static id POAVCaptureSessionInit(id self, SEL _cmd) {
    id session = POOriginalAVCaptureSessionInit ? POOriginalAVCaptureSessionInit(self, _cmd) : nil;
    POTrackCaptureSession(session);
    POAppSyncMultitaskingCameraAccess(session);
    return session;
}

static void POAVCaptureSessionBeginConfiguration(id self, SEL _cmd) {
    POTrackCaptureSession(self);
    POAppSyncMultitaskingCameraAccess(self);
    if (POOriginalAVCaptureSessionBeginConfiguration) {
        POOriginalAVCaptureSessionBeginConfiguration(self, _cmd);
    }
}

static void POAVCaptureSessionStartRunning(id self, SEL _cmd) {
    POTrackCaptureSession(self);
    POAppSyncMultitaskingCameraAccess(self);
    if (POOriginalAVCaptureSessionStartRunning) {
        POOriginalAVCaptureSessionStartRunning(self, _cmd);
    }
}

static BOOL POAppHookInstalled = NO;

static void POInstallAppCameraHooks(void) {
    if (POAppHookInstalled) return;
    Class sessionClass = NSClassFromString(@"AVCaptureSession");
    if (!sessionClass) return;

    @synchronized ([NSProcessInfo class]) {
        if (POAppHookInstalled) return;
        SEL initSEL = @selector(init);
        SEL beginCfgSEL = NSSelectorFromString(@"beginConfiguration");
        SEL startSEL = NSSelectorFromString(@"startRunning");

        if (POCanHookCameraMethod(sessionClass, initSEL, 2)) {
            MSHookMessageEx(sessionClass, initSEL,
                            (IMP)POAVCaptureSessionInit,
                            (IMP *)&POOriginalAVCaptureSessionInit);
        }
        if (POCanHookCameraMethod(sessionClass, beginCfgSEL, 2)) {
            MSHookMessageEx(sessionClass, beginCfgSEL,
                            (IMP)POAVCaptureSessionBeginConfiguration,
                            (IMP *)&POOriginalAVCaptureSessionBeginConfiguration);
        }
        if (POCanHookCameraMethod(sessionClass, startSEL, 2)) {
            MSHookMessageEx(sessionClass, startSEL,
                            (IMP)POAVCaptureSessionStartRunning,
                            (IMP *)&POOriginalAVCaptureSessionStartRunning);
        }
        POAppHookInstalled = YES;
    }
}

static BOOL POAppCompatIsAppProcess(void) {
    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
    if (bundleID.length > 0 && [bundleID isEqualToString:@"com.apple.springboard"]) {
        return NO;
    }
    NSString *bundlePath = NSBundle.mainBundle.bundlePath;
    return bundlePath.length > 0 && [bundlePath.pathExtension isEqualToString:@"app"];
}

static __attribute__((constructor)) void POCameraCompatibilityBootstrap(void) {
    NSOperatingSystemVersion version = NSProcessInfo.processInfo.operatingSystemVersion;
    if (version.majorVersion < 15) {
        return;
    }

    if (POAppCompatIsAppProcess()) {
        POCameraRegisterStateObservers();
        POInstallAppCameraHooks();
        _dyld_register_func_for_add_image(POCameraImageDidLoad);
        return;
    }

    if (!POIsTargetCameraDaemon()) {
        return;
    }

    POCameraRegisterStateObservers();
    _dyld_register_func_for_add_image(POCameraImageDidLoad);
    POInstallCameraCompatibilityHooks();
}
