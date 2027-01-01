#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>

void gb_install_assist_overlay(void);
static void *runtime;
static BOOL rgssMode;
static void (*rgssTerminate)(void);
static void (*rgssKey)(int, int);
static void (*rgssText)(const char *);
static void (*renpyKey)(int, int, int, int, int);
static void (*renpyText)(const char *);
static void (*renpyOrient)(void);
static int (*rgssRun)(int, char **);
static void (*dismissError)(void);
static void (*dismissInfo)(void);

static void presentEngineMessage(const char *message, BOOL error) {
    NSString *text = message ? [NSString stringWithUTF8String:message] : nil;
    fprintf(stderr, "GameBox RGSS %s: %s\n", error ? "error" : "message", message ?: "");
    dispatch_async(dispatch_get_main_queue(), ^{
        void (*dismiss)(void) = error ? dismissError : dismissInfo;
        UIViewController *root = UIApplication.sharedApplication.keyWindow.rootViewController;
        if (!root) {
            if (dismiss) dismiss();
            return;
        }
        while (root.presentedViewController) root = root.presentedViewController;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:error ? @"RPG Maker 运行错误" : @"游戏提示"
            message:text ?: @"" preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            if (dismiss) dismiss();
        }]];
        [root presentViewController:alert animated:YES completion:nil];
    });
}
static void engineError(const char *message, void *unused) { presentEngineMessage(message, YES); }
static void engineInfo(const char *message, void *unused) { presentEngineMessage(message, NO); }

static void *loadCore(NSString *name) {
    NSString *path = [[NSBundle.mainBundle.privateFrameworksPath
        stringByAppendingPathComponent:[name stringByAppendingString:@".framework"]]
        stringByAppendingPathComponent:name];
    void *handle = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
    if (!handle) fprintf(stderr, "GameBox runtime load failed: %s\n", dlerror());
    return handle;
}

static void redirectLog(NSString *docs, NSString *name) {
    NSString *path = [docs stringByAppendingPathComponent:name];
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (fd < 0) return;
    struct stat info;
    if (fstat(fd, &info) == 0 && info.st_size > 8 * 1024 * 1024) ftruncate(fd, 0);
    dup2(fd, STDOUT_FILENO);
    dup2(fd, STDERR_FILENO);
    if (fd > STDERR_FILENO) close(fd);
    setvbuf(stdout, NULL, _IOLBF, 0);
    setvbuf(stderr, NULL, _IONBF, 0);
}

// SDL scancodes are independent of the two SDL builds.
static int scancode(int code) {
    if (code >= 65 && code <= 90) return code - 65 + 4;
    if (code >= 49 && code <= 57) return code - 49 + 30;
    if (code == 48) return 39;
    if (code >= 112 && code <= 123) return code - 112 + 58;
    switch (code) {
        case 8: return 42; case 9: return 43; case 13: return 40;
        case 16: return 225; case 17: return 224; case 18: return 226;
        case 20: return 57; case 27: return 41; case 32: return 44;
        case 33: return 75; case 34: return 78; case 35: return 77; case 36: return 74;
        case 37: return 80; case 38: return 82; case 39: return 79; case 40: return 81;
        case 45: return 73; case 46: return 76; case 59: return 51;
        case 187: return 46; case 188: return 54; case 189: return 45;
        case 190: return 55; case 191: return 56; case 192: return 53;
        case 219: return 47; case 220: return 49; case 221: return 48; case 222: return 52;
        default: return 0;
    }
}
void gb_sdl_emit_key(int down, int code, int shift, int ctrl, int alt) {
    if (rgssMode && rgssKey) {
        int key = scancode(code);
        if (key) rgssKey(key, down);
    } else if (renpyKey) renpyKey(down, code, shift, ctrl, alt);
}
void gb_sdl_emit_text(const char *text) {
    if (rgssMode && rgssText) rgssText(text);
    else if (renpyText) renpyText(text);
}
void gb_sdl_allow_orientations(void) {
    if (renpyOrient) renpyOrient();
}
int gb_is_rgss_mode(void) { return rgssMode; }
void gb_native_exit(void) {
    if (rgssMode && rgssTerminate) rgssTerminate();
    else exit(0);
}

static int runRGSS(NSString *docs, int argc, char **argv) {
    NSData *data = [NSData dataWithContentsOfFile:[docs stringByAppendingPathComponent:@"rgss_target.json"]];
    NSDictionary *target = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![target isKindOfClass:NSDictionary.class]) return -1;
    NSString *relative = target[@"directory"], *ini = target[@"ini"];
    NSNumber *version = target[@"version"];
    if (![relative isKindOfClass:NSString.class] || ![ini isKindOfClass:NSString.class] ||
        ![version isKindOfClass:NSNumber.class] || version.intValue < 1 || version.intValue > 3 ||
        [relative hasPrefix:@"/"] || [relative.pathComponents containsObject:@".."] ||
        ![ini isEqualToString:ini.lastPathComponent]) return -1;
    NSString *game = [[docs stringByAppendingPathComponent:relative] stringByStandardizingPath];
    if (![game hasPrefix:[docs stringByAppendingString:@"/"]] ||
        ![NSFileManager.defaultManager fileExistsAtPath:[game stringByAppendingPathComponent:ini]]) return -1;
    runtime = loadCore(@"MkxpCore");
    if (!runtime) return -1;
    int (*run)(int, char **, int (*)(int, char **)) = dlsym(runtime, "SDL_UIKitRunApp");
    rgssRun = dlsym(runtime, "SDL_main");
    void (*setPath)(const char *) = dlsym(runtime, "mkxp_setGamePath");
    void (*setSetting)(const char *, const char *) = dlsym(runtime, "mkxp_setSetting");
    void (*setConfig)(const char *) = dlsym(runtime, "mkxp_setConfigOverlayJSON");
    void (*setUserData)(const char *) = dlsym(runtime, "mkxp_setUserDataDirectory");
    void (*setIdentity)(const char *, const char *) = dlsym(runtime, "mkxp_setLauncherIdentity");
    void (*setLog)(const char *) = dlsym(runtime, "mkxp_setDebugLogPath");
    rgssKey = dlsym(runtime, "mkxp_injectKeyEvent");
    rgssText = dlsym(runtime, "mkxp_pushTextInput");
    rgssTerminate = dlsym(runtime, "mkxp_requestTerminate");
    void (*setErrorCallback)(void (*)(const char *, void *), void *) = dlsym(runtime, "mkxp_setErrorMessageCallback");
    void (*setInfoCallback)(void (*)(const char *, void *), void *) = dlsym(runtime, "mkxp_setInfoMessageCallback");
    dismissError = dlsym(runtime, "mkxp_signalErrorDismissed");
    dismissInfo = dlsym(runtime, "mkxp_signalInfoDismissed");
    if (!setErrorCallback || !setInfoCallback || !dismissError || !dismissInfo) return -1;
    setErrorCallback(engineError, NULL);
    setInfoCallback(engineInfo, NULL);
    if (!run || !rgssRun || !setPath || !setSetting || !setConfig || !setUserData ||
        !rgssKey || !rgssText || !rgssTerminate) return -1;
    NSString *save = [game stringByAppendingPathComponent:@"UserData"];
    if (![NSFileManager.defaultManager createDirectoryAtPath:save withIntermediateDirectories:YES attributes:nil error:nil]) return -1;
    NSString *rtp = [docs stringByAppendingPathComponent:[NSString stringWithFormat:@"RTP/%@", @[@"", @"XP", @"VX", @"VX Ace"][version.intValue]]];
    // Preserve game config while selecting the matching RGSS interpreter.
    NSMutableDictionary *overlay = [@{@"rgssVersion":version, @"execName":ini.stringByDeletingPathExtension} mutableCopy];
    BOOL isDir = NO;
    if ([NSFileManager.defaultManager fileExistsAtPath:rtp isDirectory:&isDir] && isDir &&
        [NSFileManager.defaultManager contentsOfDirectoryAtPath:rtp error:nil].count > 0) {
        overlay[@"RTP"] = @[rtp];
    }
    NSData *config = [NSJSONSerialization dataWithJSONObject:overlay options:0 error:nil];
    if (!config) return -1;
    setConfig([[[NSString alloc] initWithData:config encoding:NSUTF8StringEncoding] UTF8String]);
    NSData *gameConfig = [NSData dataWithContentsOfFile:[game stringByAppendingPathComponent:@"mkxp.json"]];
    NSDictionary *gameOptions = gameConfig ? [NSJSONSerialization JSONObjectWithData:gameConfig options:NSJSONReadingFragmentsAllowed error:nil] : nil;
    NSString *ruby = version.intValue <= 2 ? @"18" : @"19";
    if ([gameOptions isKindOfClass:NSDictionary.class]) {
        id requested = gameOptions[@"rubyVersion"];
        NSString *value = [requested isKindOfClass:NSNumber.class] ? [requested stringValue] : requested;
        if ([value isKindOfClass:NSString.class] && [@[@"18",@"19",@"30",@"31"] containsObject:value]) ruby = value;
    }
    setSetting("rubyVersion", ruby.UTF8String);
    setUserData(save.fileSystemRepresentation);
    if (setIdentity) setIdentity("GameBox", "0.4.7");
    if (setLog) setLog([[docs stringByAppendingPathComponent:@"rgss-engine.log"] fileSystemRepresentation]);
    setPath(game.fileSystemRepresentation);
    rgssMode = YES;
    gb_install_assist_overlay();
    fprintf(stderr, "GameBox RGSS%d native launch\n", version.intValue);
    return run(argc, argv, rgssRun);
}

#import "WindowsJITResume.h"
#import "WindowsUnityMemoryConfig.h"
extern void gb_prepare_windows_runtime(NSString *docs);

int main(int argc, char *argv[]) {
    @autoreleasepool {
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSError *recoveryError = nil;
        if (!gb_windows_restore_unity_memory_config(docs, &recoveryError)) {
            NSString *logPath = [docs stringByAppendingPathComponent:@"windows-runtime.log"];
            FILE *log = fopen(logPath.fileSystemRepresentation, "a");
            if (log) {
                fprintf(log, "GameBox: Unity boot.config recovery pending: %s\n", recoveryError.localizedDescription.UTF8String ?: "unknown");
                fclose(log);
            }
        }
        NSString *rgssMarker = [docs stringByAppendingPathComponent:@"rgss_mode"];
        NSString *renpyMarker = [docs stringByAppendingPathComponent:@"renpy_mode"];
        NSString *windowsMarker = [docs stringByAppendingPathComponent:@"windows_mode"];
        BOOL newWindowsLaunch = [NSFileManager.defaultManager fileExistsAtPath:windowsMarker];
        BOOL otherNativeLaunch = [NSFileManager.defaultManager fileExistsAtPath:rgssMarker] ||
                                 [NSFileManager.defaultManager fileExistsAtPath:renpyMarker];
        if (otherNativeLaunch && !newWindowsLaunch) gb_windows_clear_jit_handoff(docs);
        BOOL resumeWindows = !otherNativeLaunch && gb_windows_jit_pending_deadline(docs) > 0;
        if (newWindowsLaunch || resumeWindows) {
            if (newWindowsLaunch) gb_windows_clear_jit_handoff(docs);
            [NSFileManager.defaultManager removeItemAtPath:windowsMarker error:nil];
            redirectLog(docs, @"windows-runtime.log");
            fprintf(stderr, "\n--- GameBox Windows Unity runtime launch (%s, pid=%d) ---\n", newWindowsLaunch ? "selected" : "JIT continuation", getpid());
            gb_prepare_windows_runtime(docs);
            return UIApplicationMain(argc, argv, nil, @"GBWindowsAppDelegate");
        } else if ([NSFileManager.defaultManager fileExistsAtPath:rgssMarker]) {
            [NSFileManager.defaultManager removeItemAtPath:rgssMarker error:nil];
            redirectLog(docs, @"rgss-runtime.log");
            if (@available(iOS 17.0, *)) {
                int result = runRGSS(docs, argc, argv);
                if (result != -1) return result;
            }
            fprintf(stderr, "GameBox RGSS launch failed; returning to library\n");
            // Do not load another SDL runtime after a native core has loaded.
            if (runtime) return 1;
        } else if ([NSFileManager.defaultManager fileExistsAtPath:renpyMarker]) {
            [NSFileManager.defaultManager removeItemAtPath:renpyMarker error:nil];
            redirectLog(docs, @"renpy-runtime.log");
            fprintf(stderr, "\n--- GameBox RenPy runtime launch ---\n");
            runtime = loadCore(@"RenpyCore");
            if (runtime) {
                int (*run)(int, char **) = dlsym(runtime, "gb_renpy_run");
                renpyKey = dlsym(runtime, "gb_sdl_emit_key");
                renpyText = dlsym(runtime, "gb_sdl_emit_text");
                renpyOrient = dlsym(runtime, "gb_sdl_allow_orientations");
                if (run && renpyKey && renpyText && renpyOrient) {
                    gb_install_assist_overlay();
                    return run(argc, argv);
                }
                return 1;
            }
        }
        return UIApplicationMain(argc, argv, nil, @"GBAppDelegate");
    }
}
