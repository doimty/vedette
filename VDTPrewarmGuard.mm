//  VDTPrewarmGuard.mm
//  Vedette
//
//  Blocks background prewarm of third-party apps on iOS 15-17.
//  Merged from DasX 0.0.5 (crctdd), which follows Hello3Q 2.5's recovered
//  11 dasd methods + 1 SpringBoard method. Hooks are installed once in dasd
//  and SpringBoard; every hook checks a cached switch first and calls the
//  original when the guard is off, so toggling needs no respring or dasd
//  restart. Switch: settings key "prewarmBlockEnabled" (default YES), and the
//  global "enabled" switch also turns it off. An unreadable settings file
//  keeps the default (on).
//
//  This file is subject to the terms and conditions defined in
//  file 'LICENSE', which is part of this source code package.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <substrate.h>
#include <errno.h>
#include <notify.h>
#include <string.h>
#include <roothide.h>

#define VDT_PREWARM_KEY @"prewarmBlockEnabled"
#define VDTPG_PREFS_CHANGED "com.udevs.vedette.prefschanged"
#define VDTPG_PREFS_SIZE_LIMIT (2u * 1024u * 1024u)

typedef void (^VDTPGLaunchCompletion)(BOOL success, NSError *error);

static volatile BOOL vdtpgActive = YES;

static BOOL vdtpgBool(id value, BOOL fallback) {
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : fallback;
}

static void vdtpgReload(void) {
    @autoreleasepool {
        BOOL active = YES;
        NSString *path = jbroot(@"/var/mobile/Library/Preferences/com.doimty.vedette/settings.plist");
        NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
        if ([attributes[NSFileType] isEqual:NSFileTypeRegular] &&
            [attributes[NSFileSize] unsignedLongLongValue] <= VDTPG_PREFS_SIZE_LIMIT) {
            NSData *data = [NSData dataWithContentsOfFile:path];
            id prefs = data ? [NSPropertyListSerialization propertyListWithData:data
                options:NSPropertyListImmutable format:NULL error:nil] : nil;
            if ([prefs isKindOfClass:NSDictionary.class]) {
                active = vdtpgBool(prefs[@"enabled"], YES) && vdtpgBool(prefs[VDT_PREWARM_KEY], YES);
            }
        }
        vdtpgActive = active;
    }
}

// ---- originals ----
static IMP o_launch, o_jetsam, o_isPrewarmAllowed, o_timeline, o_prelaunch, o_swapPrewarm,
           o_postEvent, o_signpost, o_resumePredictions, o_logPrewarm, o_analytics, o_open;

static NSError *vdtpgCancelled(void) {
    return [NSError errorWithDomain:NSPOSIXErrorDomain code:ECANCELED userInfo:nil];
}

// Same string rule as Hello3Q/DasX: a "com.apple" prefix, not a signature check.
static BOOL vdtpgIsApple(id application) {
    return [application isKindOfClass:NSString.class] && [application hasPrefix:@"com.apple"];
}

// ---- dasd ----
static void h_launch(id self_, SEL _cmd, id application, id url, id options, VDTPGLaunchCompletion completion) {
    if (vdtpgActive && [application isKindOfClass:NSString.class] && !vdtpgIsApple(application)) {
        if (completion) completion(NO, vdtpgCancelled());
        return;
    }
    ((void (*)(id, SEL, id, id, id, VDTPGLaunchCompletion))o_launch)(self_, _cmd, application, url, options, completion);
}

static void h_jetsam(id self_, SEL _cmd) {
    if (vdtpgActive) return;
    ((void (*)(id, SEL))o_jetsam)(self_, _cmd);
}

static BOOL h_isPrewarmAllowed(id self_, SEL _cmd) {
    if (vdtpgActive) return NO;
    return ((BOOL (*)(id, SEL))o_isPrewarmAllowed)(self_, _cmd);
}

static id h_timeline(id self_, SEL _cmd) {
    if (vdtpgActive) return nil;
    return ((id (*)(id, SEL))o_timeline)(self_, _cmd);
}

static id h_prelaunch(id self_, SEL _cmd, id application, BOOL isClosure) {
    if (vdtpgActive) return vdtpgCancelled();
    return ((id (*)(id, SEL, id, BOOL))o_prelaunch)(self_, _cmd, application, isClosure);
}

static id h_swapPrewarm(id self_, SEL _cmd, id application) {
    if (vdtpgActive) return vdtpgCancelled();
    return ((id (*)(id, SEL, id))o_swapPrewarm)(self_, _cmd, application);
}

static void h_postEvent(id self_, SEL _cmd, id event) {
    if (vdtpgActive) return;
    ((void (*)(id, SEL, id))o_postEvent)(self_, _cmd, event);
}

static void h_signpost(id self_, SEL _cmd, id from, id to) {
    if (vdtpgActive) return;
    ((void (*)(id, SEL, id, id))o_signpost)(self_, _cmd, from, to);
}

static void h_resumePredictions(id self_, SEL _cmd, id predictions, BOOL check) {
    if (vdtpgActive) return;
    ((void (*)(id, SEL, id, BOOL))o_resumePredictions)(self_, _cmd, predictions, check);
}

static void h_logPrewarm(id self_, SEL _cmd, id application, int pid) {
    if (vdtpgActive) return;
    ((void (*)(id, SEL, id, int))o_logPrewarm)(self_, _cmd, application, pid);
}

static void h_analytics(id self_, SEL _cmd, id fields, id event) {
    if (vdtpgActive) return;
    ((void (*)(id, SEL, id, id))o_analytics)(self_, _cmd, fields, event);
}

// ---- SpringBoard ----
@protocol VDTPGProcessHandle
- (id)name;
@end

static BOOL vdtpgRejectOpen(id application, id originator) {
    if (![application isKindOfClass:NSString.class] || vdtpgIsApple(application)) return NO;
    Class handle = objc_getClass("BSProcessHandle");
    if (!handle || ![originator isKindOfClass:handle] || ![originator respondsToSelector:@selector(name)]) return NO;
    id name = [(id<VDTPGProcessHandle>)originator name];
    if (![name isKindOfClass:NSString.class]) return NO;
    static NSSet<NSString *> *services;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        services = [NSSet setWithObjects:@"nsurlsessiond", @"liveactivitiesd", @"configd", @"linkd", @"dasd", nil];
    });
    return [services containsObject:name];
}

static void h_open(id self_, SEL _cmd, id application, id options, id originator, id requestID, id completion) {
    // Like Hello3Q/DasX: a rejected open ends here without calling the original
    // or the completion (its block signature is unknown).
    if (vdtpgActive && vdtpgRejectOpen(application, originator)) return;
    ((void (*)(id, SEL, id, id, id, id, id))o_open)(self_, _cmd, application, options, originator, requestID, completion);
}

// ---- install ----
// '?' means a block (@?); other characters must match exactly; void accepts oneway.
static BOOL vdtpgHook(Class target, const char *name, IMP replacement,
                      const char *returnType, const char *arguments, IMP *original) {
    if (!target) return NO;
    SEL selector = sel_registerName(name);
    Method method = class_getInstanceMethod(target, selector);
    size_t count = strlen(arguments);
    if (!method || method_getNumberOfArguments(method) != count + 2) return NO;
    char type[32] = {0};
    method_getReturnType(method, type, sizeof(type));
    const char *actualReturn = (type[0] == 'V' && strcmp(returnType, "v") == 0) ? type + 1 : type;
    if (strcmp(actualReturn, returnType) != 0) return NO;
    for (size_t i = 0; i < count; ++i) {
        method_getArgumentType(method, (unsigned int)i + 2, type, sizeof(type));
        if (arguments[i] == '?') {
            if (strcmp(type, "@?") != 0) return NO;
        } else if (type[0] != arguments[i] || type[1] != '\0') return NO;
    }
    IMP saved = NULL;
    MSHookMessageEx(target, selector, replacement, &saved);
    if (!saved) return NO;
    *original = saved;
    return YES;
}

static unsigned int vdtpgInstallDASD(void) {
    const char b = @encode(BOOL)[0];
    const char objBool[] = {'@', b, '\0'};
    const char boolRet[] = {b, '\0'};
    unsigned int n = 0;
    n += vdtpgHook(objc_getClass("_DASDaemon"), "launchApplication:applicationURL:additionalOptions:completion:",
                   (IMP)h_launch, "v", "@@@?", &o_launch);
    n += vdtpgHook(objc_getClass("_APRSRecommendationEngine"), "evaluateJetsamDemotionRecommendations",
                   (IMP)h_jetsam, "v", "", &o_jetsam);
    n += vdtpgHook(object_getClass(objc_getClass("_APRSPrewarmRecommendation")), "isPrewarmAllowed",
                   (IMP)h_isPrewarmAllowed, boolRet, "", &o_isPrewarmAllowed);
    n += vdtpgHook(objc_getClass("_APRSPrewarmRecommendation"), "appPredictionTimeline",
                   (IMP)h_timeline, "@", "", &o_timeline);
    n += vdtpgHook(objc_getClass("_APRSPrewarmInterface"), "prelaunchAppFromBundleID:isClosure:",
                   (IMP)h_prelaunch, "@", objBool, &o_prelaunch);
    n += vdtpgHook(objc_getClass("_DASSwapModelApplicationUsage"), "prewarmLaunchAppFromBundleID:",
                   (IMP)h_swapPrewarm, "@", "@", &o_swapPrewarm);
    n += vdtpgHook(object_getClass(objc_getClass("_APRSBiomeBase")), "postEvent:",
                   (IMP)h_postEvent, "v", "@", &o_postEvent);
    n += vdtpgHook(objc_getClass("_APRSSignpostReader"), "logAppResumeAndLaunchesFrom:endDate:",
                   (IMP)h_signpost, "v", "@@", &o_signpost);
    n += vdtpgHook(objc_getClass("_APRSPLLogger"), "logAppResumePredictions:durationCheck:",
                   (IMP)h_resumePredictions, "v", objBool, &o_resumePredictions);
    n += vdtpgHook(objc_getClass("_APRSPLLogger"), "logPrewarm:pid:",
                   (IMP)h_logPrewarm, "v", "@i", &o_logPrewarm);
    // "Feilds" is Apple's own spelling.
    n += vdtpgHook(objc_getClass("_APRSMetricRecorder"), "sendAnalyticsLazyWithCommonFeilds:forEvent:",
                   (IMP)h_analytics, "v", "@@", &o_analytics);
    return n;
}

static unsigned int vdtpgInstallSpringBoard(void) {
    return vdtpgHook(objc_getClass("FBSystemService"),
                     "openApplication:withOptions:originator:requestID:completion:",
                     (IMP)h_open, "v", "@@@@?", &o_open);
}

// 1.2.8: the constructor does exactly what DasX does (install hooks, nothing
// else). 1.2.6/1.2.7 also resolved jbroot, read settings.plist and registered
// a notification inside the dasd/SpringBoard constructor at boot, the only
// load-time difference from DasX, and both black-screened an iOS 15 device
// after a userspace reboot. Settings are now read after launch on a utility
// queue; until then the guard stays on (its default).
static void vdtpgStartSettings(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        vdtpgReload();
        int token = 0;
        notify_register_dispatch(VDTPG_PREFS_CHANGED, &token,
                                 dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(int t) { vdtpgReload(); });
    });
}

__attribute__((constructor))
static void VDTPrewarmGuardInit(void) {
    const char *process = getprogname();
    if (!process) return;
    BOOL isDASD = strcmp(process, "dasd") == 0;
    if (!isDASD && strcmp(process, "SpringBoard") != 0) return;
    @autoreleasepool {
        NSInteger major = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
        if (major < 15 || major > 17) return;
        unsigned int expected = isDASD ? 11 : 1;
        unsigned int installed = isDASD ? vdtpgInstallDASD() : vdtpgInstallSpringBoard();
        if (installed != expected) {
            os_log_error(OS_LOG_DEFAULT, "Vedette prewarm guard: %{public}s matched %u/%u hook signatures",
                         process, installed, expected);
        }
    }
    vdtpgStartSettings();
}
