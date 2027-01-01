#import <UIKit/UIKit.h>
#import "WindowsJITResume.h"
#import "WindowsResourceRepair.h"
#import "WindowsLaunchDiagnostics.h"
#import "WindowsUnityMemoryConfig.h"
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <mach/mach.h>
#import <os/proc.h>
#import <dlfcn.h>
#include <stdbool.h>
#include <stdint.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// The pinned Iridium 0.2.0 MadeiraNative framework is loaded only in this mode.
// The upstream public ABI and initialization sequence are documented in
// https://github.com/intraducine/iridium/tree/b7e24f9fb4dd17f5d940c4763123f2b00d0e121f
static void *gbWindowsCore;
static NSString *gbWindowsError;
static NSString *gbWindowsPrefix;
static NSString *gbWindowsExecutable;
static NSString *gbWindowsHostExecutable;
static NSString *gbWindowsDocuments;
static NSString *gbWindowsProbe;
static NSString *gbProbeGuestLog;
static NSData *gbDXMTCommandLibrary;

// The pinned constructor is patched at packaging time to read the pointer
// and size from its exported writable data slots. Keep the immutable library
// alive for the whole independent Windows process.
static BOOL GBInstallDXMTCommandLibrary(void) {
    NSURL *url = [NSBundle.mainBundle URLForResource:@"GameBoxDXMTCommand" withExtension:@"metallib"];
    NSData *library = url ? [NSData dataWithContentsOfURL:url] : nil;
    void *slot = dlsym(gbWindowsCore, "dxmt_command");
    uint32_t *length = dlsym(gbWindowsCore, "dxmt_command_len");
    if (!library || library.length < 1024 || library.length > UINT32_MAX ||
        memcmp(library.bytes, "MTLB", 4) || !slot || !length ||
        *length != 169522 || memcmp(slot, "MTLB", 4)) {
        fprintf(stderr, "GameBox Windows: DXMT command library resource or ABI validation failed\n");
        return NO;
    }
    gbDXMTCommandLibrary = library;
    const void *bytes = library.bytes;
    memcpy(slot, &bytes, sizeof(bytes));
    *length = (uint32_t)library.length;
    fprintf(stderr, "GameBox Windows: DXMT iOS 18 command library installed bytes=%zu\n",library.length);
    return YES;
}

static BOOL GBValidateDXMTCommandLibrary(void) {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device || !gbDXMTCommandLibrary) return NO;
    dispatch_data_t data = dispatch_data_create(gbDXMTCommandLibrary.bytes,gbDXMTCommandLibrary.length,
        dispatch_get_global_queue(QOS_CLASS_UTILITY,0),DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithData:data error:&error];
    BOOL valid = library &&
        [library.functionNames containsObject:@"clear_texture_2d_uint"] &&
        [library.functionNames containsObject:@"cs_clear_buffer_uint"];
    fprintf(stderr, "GameBox Windows: DXMT Metal 3.1 preflight valid=%d functions=%zu error=%s\n",
        valid, library.functionNames.count, error.localizedDescription.UTF8String ?: "none");
    return valid;
}

static void GBProbeRecord(NSString *message) {
    if (!gbWindowsProbe) return;
    NSString *name = [NSString stringWithFormat:@"windows-probe-%@.log", gbWindowsProbe];
    NSString *path = [gbWindowsDocuments stringByAppendingPathComponent:name];
    FILE *file = fopen(path.fileSystemRepresentation, "a");
    if (file) {
        fprintf(file, "epoch=%.3f pid=%d %s\n", NSDate.date.timeIntervalSince1970, getpid(), message.UTF8String);
        fclose(file);
    }
}

typedef struct {
    bool (*debugged)(void);
    void (*trapHandler)(void);
    void *(*prepareRX)(void *, size_t);
    void (*detach)(void);
    void (*seed)(const char *);
    int (*reserveMemory)(void);
    int (*startServer)(const char *);
    int (*serverRunning)(void);
    void (*stopServer)(void);
    int (*startProcess)(const char *);
    int (*processRunning)(void);
    int (*exitCode)(void);
    int (*requestClose)(void);
    void (*setLayer)(CAMetalLayer *);
    void (*attachCompositor)(UIView *);
    void (*compositorFrame)(double, double, double, double);
    void (*desktopRect)(double, double, double, double, int);
    void (*screenMode)(int, int);
    void (*touchDown)(int, int);
    void (*touchMove)(int, int);
    void (*touchUp)(int, int);
    void (*key)(int, int);
    uint64_t (*presentCount)(void);
    uint64_t (*surfacePresentCount)(void);
    void (*logFile)(const char *);
} GBWindowsFunctions;

static GBWindowsFunctions win;

#define GB_SYMBOL(field, symbol) do { \
    win.field = (__typeof__(win.field))dlsym(gbWindowsCore, symbol); \
    if (!win.field) { gbWindowsError = [NSString stringWithFormat:@"Windows 引擎缺少接口 %s", symbol]; return; } \
} while (0)

void gb_prepare_windows_runtime(NSString *docs) {
    gbWindowsDocuments = docs;
    if (@available(iOS 18.0, *)) {} else {
        gbWindowsError = @"Windows Unity 引擎需要 iOS 18 或更新系统。";
        return;
    }
    NSString *config = [docs stringByAppendingPathComponent:@"windows_target.json"];
    NSData *data = [NSData dataWithContentsOfFile:config];
    NSDictionary *target = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![target isKindOfClass:NSDictionary.class]) { gbWindowsError = @"Windows 启动配置丢失。"; return; }
    NSString *prefix = target[@"prefix"], *entry = target[@"entry"];
    NSString *probe = target[@"probe"];
    NSDictionary *probeExecutables = @{@"entry":@"entry.exe", @"d3d11":@"d3d11.exe", @"unity":@"15 Puzzle.exe"};
    BOOL probeValid = [probe isKindOfClass:NSString.class] && probeExecutables[probe] &&
        [prefix isEqual:[@"WindowsDiagnostics/" stringByAppendingString:probe]] &&
        [entry isEqual:[@"drive_c/GameBoxGame/" stringByAppendingString:probeExecutables[probe]]];
    BOOL gameValid = [prefix isKindOfClass:NSString.class] && prefix.pathComponents.count == 2 &&
        [prefix.pathComponents[0] isEqualToString:@"Games"] && [[NSUUID alloc] initWithUUIDString:prefix.lastPathComponent] && !probe;
    if (![prefix isKindOfClass:NSString.class] || ![entry isKindOfClass:NSString.class] ||
        ![entry hasPrefix:@"drive_c/GameBoxGame/"] || ![entry.pathExtension.lowercaseString isEqualToString:@"exe"] ||
        [prefix hasPrefix:@"/"] || [prefix.pathComponents containsObject:@".."] ||
        [entry.pathComponents containsObject:@".."] || [entry containsString:@"\\"] ||
        !(probeValid || gameValid)) {
        gbWindowsError = @"Windows 游戏路径无效。"; return;
    }
    NSString *resolvedDocs = docs.stringByResolvingSymlinksInPath;
    gbWindowsPrefix = [[resolvedDocs stringByAppendingPathComponent:prefix] stringByResolvingSymlinksInPath];
    NSString *executable = [[gbWindowsPrefix stringByAppendingPathComponent:entry] stringByResolvingSymlinksInPath];
    if (![gbWindowsPrefix hasPrefix:[resolvedDocs stringByAppendingString:@"/"]] ||
        ![executable hasPrefix:[gbWindowsPrefix stringByAppendingString:@"/drive_c/GameBoxGame/"]] ||
        ![NSFileManager.defaultManager fileExistsAtPath:executable]) {
        gbWindowsError = @"Windows 游戏文件不存在。"; return;
    }
    if (probeValid) {
        gbWindowsProbe = probe;
        gbProbeGuestLog = [executable.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"GameBoxProbe.log"];
        GBProbeRecord(@"diagnostic selected");
    }
    gbWindowsExecutable = [@"C:\\" stringByAppendingString:[[entry substringFromIndex:@"drive_c/".length]
                                                           stringByReplacingOccurrencesOfString:@"/" withString:@"\\"]];
    gbWindowsHostExecutable = executable;
    NSString *framework = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"MadeiraNative.framework/MadeiraNative"];
    gbWindowsCore = dlopen(framework.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
    if (!gbWindowsCore) {
        const char *error = dlerror();
        gbWindowsError = [NSString stringWithFormat:@"Windows 运行框架加载失败：%s", error ?: "unknown"];
        return;
    }
    if (!GBInstallDXMTCommandLibrary()) {
        gbWindowsError = @"DXMT 命令库安装失败，请检查运行日志。";
        return;
    }
    GB_SYMBOL(debugged, "jit_check_debugged");
    GB_SYMBOL(trapHandler, "jit_install_trap_handler");
    GB_SYMBOL(prepareRX, "jit26_prepare_region");
    GB_SYMBOL(detach, "jit26_detach");
    GB_SYMBOL(seed, "madeira_seed_prefix_if_needed");
    GB_SYMBOL(reserveMemory, "iridium_reserve_fex_memory");
    GB_SYMBOL(startServer, "wineserver_start");
    GB_SYMBOL(serverRunning, "wineserver_is_running");
    GB_SYMBOL(stopServer, "wineserver_stop");
    GB_SYMBOL(startProcess, "wine_process_start");
    GB_SYMBOL(processRunning, "wine_process_is_running");
    GB_SYMBOL(exitCode, "wine_process_exit_code");
    GB_SYMBOL(requestClose, "madeira_request_guest_close");
    GB_SYMBOL(setLayer, "madeira_display_set_layer");
    GB_SYMBOL(attachCompositor, "winios_compositor_attach");
    GB_SYMBOL(compositorFrame, "winios_set_compositor_frame");
    GB_SYMBOL(desktopRect, "winios_set_desktop_rect");
    GB_SYMBOL(screenMode, "winios_display_mode_changed");
    GB_SYMBOL(touchDown, "winios_post_touch_down");
    GB_SYMBOL(touchMove, "winios_post_touch_move");
    GB_SYMBOL(touchUp, "winios_post_touch_up");
    GB_SYMBOL(key, "winios_post_key");
    GB_SYMBOL(presentCount, "madeira_get_present_count");
    GB_SYMBOL(surfacePresentCount, "winios_surface_present_count");
    win.logFile = (__typeof__(win.logFile))dlsym(gbWindowsCore, "wine_log_set_file");
    if (win.logFile) win.logFile([docs stringByAppendingPathComponent:@"windows-wine.log"].fileSystemRepresentation);
    win.trapHandler();
    fprintf(stderr, "GameBox Windows Unity: MadeiraNative 0.2.0 loaded (POSIX pipe compatibility), system pipe2=%s\n",
            dlsym(RTLD_DEFAULT, "pipe2") ? "available" : "unavailable");
}

// iOS 18 uses debugger-authorized VM protection changes. Newer systems
// require the bundled Madeira breakpoint protocol to prepare executable pages.
static BOOL GBWindowsNeedsJITScript(void) {
    if (@available(iOS 26.0, *)) return YES;
    return NO;
}

// On older iOS devices Wine's guest address ceiling is set by the FEX arena
// base. Unity can exhaust that virtual range long before physical memory is
// exhausted. Prefer 1152 MiB for FEX when the guest still has room for eight
// 512 MiB reserves at 12 GiB plus 256 MiB for high guest images and furniture.
// Keep the 1 GiB fallback for other constrained address maps.
static BOOL GBWindowsReserveFEXArena(void) {
    if (GBWindowsNeedsJITScript() || (gbWindowsProbe && ![gbWindowsProbe isEqualToString:@"unity"])) {
        return win.reserveMemory() != 0;
    }
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    const vm_size_t guestSize = 4ULL << 30;
    const vm_size_t minimumArena = 1ULL << 30;
    const vm_address_t floor = 4ULL << 30;
    const vm_address_t step = 256ULL << 20;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS ||
        info.max_address > (32ULL << 30) || info.max_address < floor + guestSize + minimumArena) {
        return win.reserveMemory() != 0;
    }

    const vm_size_t arenaSizes[] = {1152ULL << 20, minimumArena};
    for (size_t i = 0; i < sizeof(arenaSizes) / sizeof(arenaSizes[0]); ++i) {
        const vm_size_t arenaSize = arenaSizes[i];
        const vm_size_t totalSize = arenaSize + guestSize;
        const vm_address_t candidateFloor = arenaSize > minimumArena ? 0x310000000ULL : floor;
        if (info.max_address < candidateFloor + totalSize) continue;
        vm_address_t candidate = (info.max_address - totalSize) & ~0xffffULL;
        for (;;) {
            vm_address_t probe = candidate;
            if (vm_allocate(mach_task_self(), &probe, totalSize, VM_FLAGS_FIXED) == KERN_SUCCESS) {
                vm_address_t base = probe + guestSize;
                if (probe != candidate || vm_protect(mach_task_self(), base, arenaSize, FALSE, VM_PROT_NONE) != KERN_SUCCESS) {
                    if (vm_deallocate(mach_task_self(), probe, totalSize) != KERN_SUCCESS) return NO;
                } else {
                    if (vm_deallocate(mach_task_self(), probe, guestSize) != KERN_SUCCESS) {
                        vm_deallocate(mach_task_self(), probe, totalSize);
                        return NO;
                    }
                    char baseText[32], sizeText[32];
                    snprintf(baseText, sizeof(baseText), "%llx", (unsigned long long)base);
                    snprintf(sizeText, sizeof(sizeText), "%llx", (unsigned long long)arenaSize);
                    if (setenv("WINE_IOS_FEX_ARENA_BASE", baseText, 1) == 0 &&
                        setenv("WINE_IOS_FEX_ARENA_SIZE", sizeText, 1) == 0) {
                        fprintf(stderr, "[fex-arena] GameBox Unity guest-budgeted base=0x%s size=0x%s kernel-limit=0x%llx guest-headroom=0x%llx\n",
                                baseText, sizeText, (unsigned long long)info.max_address, (unsigned long long)guestSize);
                        GBProbeRecord([NSString stringWithFormat:@"Unity VA budget: %llu MiB FEX, 4 GiB contiguous guest headroom verified",
                                      (unsigned long long)(arenaSize >> 20)]);
                        return YES;
                    }
                    unsetenv("WINE_IOS_FEX_ARENA_BASE");
                    unsetenv("WINE_IOS_FEX_ARENA_SIZE");
                    if (vm_deallocate(mach_task_self(), base, arenaSize) != KERN_SUCCESS) return NO;
                    break;
                }
            }
            if (candidate < candidateFloor + step) break;
            candidate -= step;
        }
    }
    fprintf(stderr, "[fex-arena] GameBox Unity guest-budgeted reservation unavailable; using upstream policy\n");
    GBProbeRecord(@"Unity VA budget unavailable; upstream reservation policy");
    return win.reserveMemory() != 0;
}

static BOOL GBWindowsLimitUnityWorkers(void) {
    if (GBWindowsNeedsJITScript()) return NO;
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS &&
           info.max_address <= (32ULL << 30);
}

static void GBRestoreUnityMemoryConfig(void) {
    NSError *error = nil;
    if (!gb_windows_restore_unity_memory_config(gbWindowsDocuments, &error)) {
        fprintf(stderr, "GameBox Windows: Unity boot.config recovery failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
        GBProbeRecord(@"Unity boot.config restore pending");
    }
}

static BOOL GBWindowsValidRX(vm_address_t address, size_t length) {
    return address >= 0x119000000ULL && address <= UINTPTR_MAX - length &&
        !(address < 0x8000000000ULL && address + length > 0x7000000000ULL);
}

static vm_address_t GBWindowsNativeRX(size_t pool) {
    vm_address_t address = 0;
    kern_return_t kr = vm_allocate(mach_task_self(), &address, pool, VM_FLAGS_ANYWHERE);
    if (kr == KERN_SUCCESS) {
        if (GBWindowsValidRX(address, pool)) return address;
        vm_deallocate(mach_task_self(), address, pool);
    }
    // Fixed allocations never overwrite existing mappings. Stay away from
    // the common Windows executable and DLL preferred base addresses.
    for (vm_address_t hint = 0x200000000ULL; hint < 0x400000000ULL; hint += 0x20000000ULL) {
        address = hint;
        kr = vm_allocate(mach_task_self(), &address, pool, VM_FLAGS_FIXED);
        if (kr == KERN_SUCCESS) return address;
    }
    fprintf(stderr, "GameBox Windows: native JIT reservation failed kr=%d\n", kr);
    return 0;
}

static BOOL GBWindowsAllocatePool(void) {
    const uint64_t MiB = 1024 * 1024;
    uint64_t available = os_proc_available_memory();
    BOOL script = GBWindowsNeedsJITScript();
    fprintf(stderr, "GameBox Windows: JIT pool path=%s availableMiB=%llu\n",
            script ? "Madeira script" : "native iOS 18-25", (unsigned long long)(available / MiB));
    const size_t pools[] = {256 * MiB, 128 * MiB};
    for (size_t i = 0; i < sizeof(pools) / sizeof(pools[0]); i++) {
        size_t pool = pools[i];
        if (available < 2 * pool || (i == 0 && available < 768 * MiB)) continue;
        vm_address_t rx = script ? (vm_address_t)win.prepareRX(NULL, pool) : GBWindowsNativeRX(pool);
        fprintf(stderr, "GameBox Windows: JIT RX candidate=0x%llx sizeMiB=%zu\n",
                (unsigned long long)rx, pool / (size_t)MiB);
        if (!GBWindowsValidRX(rx, pool)) {
            fprintf(stderr, "GameBox Windows: invalid JIT RX address\n");
            if (script) return NO;
            continue;
        }
        vm_address_t rw = 0;
        vm_prot_t current = 0, maximum = 0;
        kern_return_t kr = vm_remap(mach_task_self(), &rw, pool, 0, VM_FLAGS_ANYWHERE,
                                    mach_task_self(), rx, FALSE, &current, &maximum, VM_INHERIT_NONE);
        if (kr == KERN_SUCCESS) {
            kr = vm_protect(mach_task_self(), rw, pool, FALSE, VM_PROT_READ | VM_PROT_WRITE);
            if (kr == KERN_SUCCESS && !script) {
                kr = vm_protect(mach_task_self(), rx, pool, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
            }
            if (kr == KERN_SUCCESS) {
                // Verify that the two views really share a page; the FEX
                // translator writes through RW and executes through RX.
                volatile uint32_t *writable = (volatile uint32_t *)rw;
                volatile const uint32_t *executable = (volatile const uint32_t *)rx;
                *writable = 0x47424a54;
                BOOL shared = *executable == 0x47424a54;
                *writable = 0;
                if (shared) {
                    char value[32];
                    snprintf(value, sizeof(value), "%llx", (unsigned long long)rx); setenv("WINE_IOS_JIT_RX", value, 1);
                    snprintf(value, sizeof(value), "%llx", (unsigned long long)rw); setenv("WINE_IOS_JIT_RW", value, 1);
                    snprintf(value, sizeof(value), "%llx", (unsigned long long)pool); setenv("WINE_IOS_JIT_SIZE", value, 1);
                    fprintf(stderr, "GameBox Windows: JIT pool verified shared RX/RW %zu MiB rx=0x%llx rw=0x%llx\n",
                            pool / (size_t)MiB, (unsigned long long)rx, (unsigned long long)rw);
                    if (script) win.detach();
                    setenv("MADEIRA_DETACHED", "1", 1);
                    return YES;
                }
                fprintf(stderr, "GameBox Windows: JIT alias readback mismatch\n");
            } else {
                fprintf(stderr, "GameBox Windows: JIT protection failed kr=%d\n", kr);
            }
            vm_deallocate(mach_task_self(), rw, pool);
        } else {
            fprintf(stderr, "GameBox Windows: JIT RW alias failed kr=%d\n", kr);
        }
        vm_deallocate(mach_task_self(), rx, pool);
        if (script) return NO;
    }
    return NO;
}

// Read actual PE headers after signing/installing. An archive may have valid
// ZIP entries but a resigner can turn a Unix alias into a small text file.
static BOOL GBWindowsValidateBootModules(void) {
    NSArray<NSString *> *modules = @[
        @"aarch64-windows/ntdll.dll", @"arm64ec-windows/ntdll.dll",
        @"arm64ec-windows/apisetschema.dll", @"arm64ec-windows/kernel32.dll",
        @"arm64ec-windows/kernelbase.dll", @"arm64ec-windows/xtajit64.dll"
    ];
    for (NSString *module in modules) {
        NSString *path = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:module];
        FILE *file = fopen(path.fileSystemRepresentation, "rb");
        unsigned char dos[64] = {0}, pe[6] = {0};
        BOOL valid = NO;
        if (file) {
            if (fread(dos, 1, sizeof(dos), file) == sizeof(dos) && dos[0] == 'M' && dos[1] == 'Z') {
                uint32_t offset = 0;
                memcpy(&offset, dos + 60, sizeof(offset));
                if (offset >= 64 && offset <= 1024 * 1024 && fseek(file, offset, SEEK_SET) == 0 &&
                    fread(pe, 1, sizeof(pe), file) == sizeof(pe) && !memcmp(pe, "PE\0\0", 4)) {
                    uint16_t machine = (uint16_t)pe[4] | ((uint16_t)pe[5] << 8);
                    valid = [module hasSuffix:@"xtajit64.dll"] ? machine == 0x8664 : machine == 0xaa64;
                    fprintf(stderr, "GameBox Windows boot PE %s machine=0x%04x valid=%d\n",
                            module.UTF8String, machine, valid);
                }
            }
            fclose(file);
        }
        if (!valid) {
            fprintf(stderr,"GameBox Windows boot PE invalid or missing: %s\n",path.UTF8String);
            GBProbeRecord([@"boot PE invalid: " stringByAppendingString:module]);
            return NO;
        }
    }
    GBProbeRecord(@"installed boot PE headers OK");
    return YES;
}

// Prepare the Wine prefix's bundled multimedia helpers and registry entries.
// The source game lives in a separate directory inside this prefix.
static BOOL GBWindowsPrepareResources(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *windows = [gbWindowsPrefix stringByAppendingPathComponent:@"drive_c/windows"];
    NSString *system = [windows stringByAppendingPathComponent:@"system32"];
    NSString *fonts = [windows stringByAppendingPathComponent:@"Fonts"];
    NSError *error = nil;
    if (![fm createDirectoryAtPath:system withIntermediateDirectories:YES attributes:nil error:&error] ||
        ![fm createDirectoryAtPath:fonts withIntermediateDirectories:YES attributes:nil error:&error]) {
        fprintf(stderr, "GameBox Windows: media directory preparation failed: %s\n", error.localizedDescription.UTF8String);
        return NO;
    }
    NSString *fontSource = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"fonts"];
    for (NSString *name in [fm contentsOfDirectoryAtPath:fontSource error:nil]) {
        NSString *out = [fonts stringByAppendingPathComponent:name];
        if (![fm fileExistsAtPath:out]) [fm copyItemAtPath:[fontSource stringByAppendingPathComponent:name] toPath:out error:nil];
    }
    NSString *media = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"MediaRuntime"];
    for (NSString *name in @[@"winegstreamer.dll", @"msvproc.dll", @"xaudio2_7.dll", @"d3dx9_42.dll", @"d3dcompiler_42.dll"]) {
        NSString *out = [system stringByAppendingPathComponent:name];
        error = nil;
        if (!gb_windows_install_media_file([media stringByAppendingPathComponent:name], out, &error)) {
            fprintf(stderr, "GameBox Windows: media installation failed for %s: %s\n",
                    name.UTF8String, error.localizedDescription.UTF8String);
            return NO;
        }
    }
    NSString *registry = [gbWindowsPrefix stringByAppendingPathComponent:@"user.reg"];
    NSString *existing = [NSString stringWithContentsOfFile:registry encoding:NSUTF8StringEncoding error:nil];
    if (!existing) { fprintf(stderr, "GameBox Windows: cannot read user.reg\n"); return NO; }
    NSMutableString *updated = [existing mutableCopy];
    for (NSString *name in @[@"video-processor.reg", @"xaudio2.reg"]) {
        NSString *entries = [NSString stringWithContentsOfFile:[media stringByAppendingPathComponent:name]
                                                      encoding:NSUTF8StringEncoding error:nil];
        if (!entries) { fprintf(stderr, "GameBox Windows: cannot read media registry %s\n", name.UTF8String); return NO; }
        for (NSString *block in [entries componentsSeparatedByString:@"\n\n"]) {
            NSString *header = [block componentsSeparatedByString:@"\n"].firstObject;
            if ([header hasPrefix:@"["] && [header hasSuffix:@"]"] &&
                [updated rangeOfString:header options:NSCaseInsensitiveSearch].location == NSNotFound) {
                [updated appendFormat:@"\n%@\n", block];
            }
        }
    }
    if (![updated isEqualToString:existing] && ![updated writeToFile:registry atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        fprintf(stderr, "GameBox Windows: cannot update media registry: %s\n", error.localizedDescription.UTF8String);
        return NO;
    }
    fprintf(stderr, "GameBox Windows: media environment ready\n");
    return YES;
}

@interface GBWindowsSurface : UIView
@property(nonatomic,strong) CAMetalLayer *metal;
@property(nonatomic,assign) BOOL inputEnabled;
@end

@implementation GBWindowsSurface
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.blackColor;
        self.metal = [CAMetalLayer layer];
        self.metal.device = MTLCreateSystemDefaultDevice();
        self.metal.pixelFormat = MTLPixelFormatBGRA8Unorm;
        self.metal.framebufferOnly = YES;
        self.metal.drawableSize = CGSizeMake(1280, 720);
        [self.layer addSublayer:self.metal];
        if (!gbWindowsError) win.setLayer(self.metal);
        self.multipleTouchEnabled = NO;
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    if (gbWindowsError) return;
    CGFloat scale = MIN(self.bounds.size.width / 1280.0, self.bounds.size.height / 720.0);
    CGRect rect = CGRectMake((self.bounds.size.width - 1280 * scale) / 2,
                             (self.bounds.size.height - 720 * scale) / 2, 1280 * scale, 720 * scale);
    self.metal.frame = rect;
    win.attachCompositor(self);
    win.compositorFrame(0, 0, self.bounds.size.width, self.bounds.size.height);
    win.desktopRect(rect.origin.x, rect.origin.y, rect.size.width, rect.size.height, 1);
}
- (void)sendTouch:(UITouch *)touch phase:(NSInteger)phase {
    if (!self.inputEnabled || !touch) return;
    CGPoint p = [touch locationInView:self];
    CGRect rect = self.metal.frame;
    if (CGRectIsEmpty(rect)) return;
    int x = (int)MAX(0, MIN(1279, (p.x - rect.origin.x) * 1280 / rect.size.width));
    int y = (int)MAX(0, MIN(719, (p.y - rect.origin.y) * 720 / rect.size.height));
    if (phase == 0) win.touchDown(x,y);
    else if (phase == 1) win.touchMove(x,y);
    else win.touchUp(x,y);
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self sendTouch:touches.anyObject phase:0]; }
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self sendTouch:touches.anyObject phase:1]; }
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self sendTouch:touches.anyObject phase:2]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self sendTouch:touches.anyObject phase:2]; }
@end

@interface GBWindowsController : UIViewController
@property(nonatomic,strong) UILabel *status;
@property(nonatomic,strong) UIButton *startButton;
@property(nonatomic,strong) UIButton *closeButton;
@property(nonatomic,strong) GBWindowsSurface *surface;
@property(nonatomic,strong) UIStackView *controls;
@property(nonatomic,strong) NSTimer *timer;
@property(nonatomic,assign) BOOL awaitingJIT, started, running, leaving, bootFinished;
@property(nonatomic,assign) NSTimeInterval jitDeadline, jitStart, launchTime, lastProbeHeartbeat;
@property(nonatomic,copy) NSString *lastGuestLog;
@property(nonatomic,assign) BOOL probeExited;
@end

@implementation GBWindowsController {
    dispatch_source_t _launchMonitor;
}
- (void)observeLaunchWithPlayerLog:(NSString *)player {
    NSString *wine = [gbWindowsDocuments stringByAppendingPathComponent:@"madeira-log.txt"];
    NSString *trace = [gbWindowsDocuments stringByAppendingPathComponent:gbWindowsProbe ?
        [NSString stringWithFormat:@"windows-probe-%@-stages.log",gbWindowsProbe] : @"windows-launch.log"];
    NSString *stacks = [gbWindowsDocuments stringByAppendingPathComponent:gbWindowsProbe ?
        [NSString stringWithFormat:@"windows-probe-%@-stacks.txt",gbWindowsProbe] : @"windows-black-screen-stacks.txt"];
    struct stat st;
    __block off_t wineOffset = stat(wine.fileSystemRepresentation, &st) == 0 ? st.st_size : 0;
    __block off_t playerOffset = 0;
    NSMutableData *winePending = [NSMutableData data], *playerPending = [NSMutableData data];
    NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
    uint64_t basePresent = win.presentCount(), baseSurface = win.surfacePresentCount();
    __block BOOL sampled = NO, earlySampled = NO;
    NSMutableSet *seen = [NSMutableSet set];
    dispatch_queue_t queue = dispatch_queue_create("gamebox.windows.launch", DISPATCH_QUEUE_SERIAL);
    _launchMonitor = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(_launchMonitor, DISPATCH_TIME_NOW, NSEC_PER_SEC / 2, NSEC_PER_SEC / 10);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_launchMonitor, ^{
        NSTimeInterval elapsed = NSProcessInfo.processInfo.systemUptime - start;
        void (^mark)(NSString *) = ^(NSString *stage) {
            if ([seen containsObject:stage]) return;
            [seen addObject:stage];
            FILE *f = fopen(trace.fileSystemRepresentation, "a");
            if (f) { fprintf(f,"epoch=%.3f pid=%d +%.2fs %s\n", NSDate.date.timeIntervalSince1970, getpid(), elapsed, stage.UTF8String); fclose(f); }
        };
        mark(@"launch monitor started");
        NSString *w = GBReadLaunchBytes(wine, &wineOffset, winePending);
        NSString *u = GBReadLaunchBytes(player, &playerOffset, playerPending);
        if ([w containsString:@"sending init_first_thread"]) mark(@"Wine first thread requested");
        if ([w containsString:@"[init-peb]"]) mark(@"Windows process environment initialized");
        if ([w containsString:@"wine adopted"]) mark(@"Wine adopted FEX arena");
        if ([w containsString:@"failed to load"] || [w containsString:@"wine exited with code 126"]) {
            mark(@"Wine loader fatal error; inspect madeira-log.txt");
            GBProbeRecord(@"Wine loader fatal error; inspect madeira-log.txt");
        }
        if ([w containsString:@"[copy-verify] unityplayer.dll: ok"]) mark(@"UnityPlayer.dll executable pages verified");
        if ([w containsString:@"[callret-geom]"]) mark(@"FEX call-return stack geometry reported");
        if ([w containsString:@"fexalloc could not allocate"] || [u containsString:@"host map failed"]) {
            mark(@"FEX thread address allocation failed; inspect runtime log");
        }
        if (u.length) mark(@"Unity Player log active");
        if ([u containsString:@"native crash reporting"] || [u containsString:@"crash!!!"]) {
            mark(@"Unity Player reported a native crash before confirmed frame");
        }
        if ([u containsString:@"gfxdevice:"]) mark(@"Unity graphics device initialization");
        if ([u containsString:@"direct3d 11"] || [u containsString:@"direct3d11"]) mark(@"Unity D3D11 reported");
        uint64_t present = win.presentCount(), surface = win.surfacePresentCount();
        if (surface > baseSurface) mark(@"window surface presented");
        if (present > basePresent) mark(@"graphics present counter advanced");
        BOOL nativeGraphicsProbe = [gbWindowsProbe isEqualToString:@"d3d11"];
        if (present > basePresent && (playerOffset > 0 || nativeGraphicsProbe)) {
            mark(nativeGraphicsProbe ? @"D3D11 graphics frame submitted" : @"Unity log active and graphics frame submitted");
            dispatch_async(dispatch_get_main_queue(), ^{
                GBWindowsController *controller = weakSelf;
                if (!controller.running) return;
                controller.status.hidden = YES;
                [controller stopLaunchMonitor];
            });
        } else if (elapsed >= 30 && !sampled) {
            sampled = YES;
            NSString *context = [NSString stringWithFormat:@"present=%llu->%llu surface=%llu->%llu stages=%@",basePresent,present,baseSurface,surface,seen.allObjects];
            BOOL saved = GBWriteWindowsStacks(stacks, context);
            mark(saved ? @"30s without confirmed frame: thread stacks saved" : @"30s without confirmed frame: stack capture failed");
            dispatch_async(dispatch_get_main_queue(), ^{
                GBWindowsController *controller = weakSelf;
                if (!controller || controller.leaving || (controller.bootFinished && !controller.running)) return;
                controller.status.hidden = NO;
                controller.status.text = saved ? @"等待游戏画面超过 30 秒，已保存线程栈。可继续等待或退出。" : @"等待游戏画面超过 30 秒，线程栈保存失败。可继续等待或退出。";
                controller.closeButton.hidden = NO;
            });
        }
        if (!earlySampled && gbWindowsProbe && elapsed >= 5 && present == basePresent) {
            earlySampled = YES;
            NSString *earlyPath = [gbWindowsDocuments stringByAppendingPathComponent:
                [NSString stringWithFormat:@"windows-probe-%@-5s-stacks.txt",gbWindowsProbe]];
            NSString *context = [NSString stringWithFormat:@"5s running=%d server=%d present=%llu surface=%llu stages=%@",
                win.processRunning(),win.serverRunning(),present,surface,seen.allObjects];
            if (GBWriteWindowsStacks(earlyPath,context)) mark(@"5s thread stacks saved");
        }
    });
    dispatch_resume(_launchMonitor);
}
- (void)stopLaunchMonitor {
    if (_launchMonitor) { dispatch_source_cancel(_launchMonitor); _launchMonitor = nil; }
}

- (BOOL)prefersStatusBarHidden { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    self.surface = [[GBWindowsSurface alloc] initWithFrame:self.view.bounds];
    self.surface.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.surface];

    self.status = [[UILabel alloc] init];
    self.status.textColor = UIColor.whiteColor;
    self.status.font = [UIFont systemFontOfSize:14];
    self.status.textAlignment = NSTextAlignmentCenter;
    self.status.numberOfLines = 0;
    self.status.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.7];
    self.status.text = gbWindowsError ?: @"Windows Unity（实验） · 1280×720\n需要 StikDebug 和 JIT。启用后启动游戏。";
    self.startButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.startButton setTitle:@"启用 JIT 并启动" forState:UIControlStateNormal];
    self.startButton.enabled = gbWindowsError == nil;
    [self.startButton addTarget:self action:@selector(beginJIT) forControlEvents:UIControlEventTouchUpInside];
    self.closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.closeButton setTitle:@"退出 Windows 引擎" forState:UIControlStateNormal];
    [self.closeButton addTarget:self action:@selector(closeGame) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[self.status,self.startButton,self.closeButton]];
    if ([gbWindowsProbe isEqualToString:@"unity"] || [gbWindowsProbe isEqualToString:@"d3d11"]) {
        UIButton *scene = [UIButton buttonWithType:UIButtonTypeSystem];
        [scene setTitle:@"画面已显示" forState:UIControlStateNormal];
        [scene addTarget:self action:@selector(confirmProbeScene:) forControlEvents:UIControlEventTouchUpInside];
        [top addArrangedSubview:scene];
        if ([gbWindowsProbe isEqualToString:@"unity"]) {
            UIButton *touch = [UIButton buttonWithType:UIButtonTypeSystem];
            [touch setTitle:@"拼图已响应触控" forState:UIControlStateNormal];
            [touch addTarget:self action:@selector(confirmProbeTouch:) forControlEvents:UIControlEventTouchUpInside];
            [top addArrangedSubview:touch];
        }
    }
    top.axis = UILayoutConstraintAxisVertical; top.spacing = 5;
    top.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:top];
    [NSLayoutConstraint activateConstraints:@[
        [top.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [top.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:5],
        [top.widthAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.widthAnchor multiplier:0.9]
    ]];

    self.controls = [[UIStackView alloc] init];
    self.controls.spacing = 8; self.controls.distribution = UIStackViewDistributionFillEqually;
    NSArray *titles = @[@"◀",@"▲",@"▼",@"▶",@"Space",@"Enter",@"Esc"];
    int codes[] = {0x25,0x26,0x28,0x27,0x20,0x0d,0x1b};
    for (NSUInteger i = 0; i < titles.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        [b setTitle:titles[i] forState:UIControlStateNormal];
        b.tag = codes[i]; b.backgroundColor = [UIColor.darkGrayColor colorWithAlphaComponent:0.65]; b.layer.cornerRadius = 7;
        [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [b addTarget:self action:@selector(keyDown:) forControlEvents:UIControlEventTouchDown];
        [b addTarget:self action:@selector(keyUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [self.controls addArrangedSubview:b];
    }
    self.controls.hidden = YES; self.controls.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.controls];
    [NSLayoutConstraint activateConstraints:@[
        [self.controls.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:10],
        [self.controls.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-10],
        [self.controls.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-5],
        [self.controls.heightAnchor constraintEqualToConstant:37]
    ]];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    if (gbWindowsError) {
        gb_windows_clear_jit_handoff(gbWindowsDocuments);
        return;
    }
    NSTimeInterval deadline = gb_windows_jit_pending_deadline(gbWindowsDocuments);
    BOOL alreadyDebugged = win.debugged();
    if (deadline > 0 || alreadyDebugged) {
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        self.awaitingJIT = YES;
        self.jitStart = now - 2;
        self.jitDeadline = now + (deadline > 0 ? MAX(1, deadline - NSDate.date.timeIntervalSince1970) : 15);
        self.startButton.enabled = !alreadyDebugged;
        [self.startButton setTitle:@"重新启用 JIT" forState:UIControlStateNormal];
        self.status.text = alreadyDebugged ? @"已检测到 JIT，正在恢复游戏启动…" : @"已恢复 Windows 游戏启动，等待 JIT；也可重新启用。";
        fprintf(stderr, "GameBox Windows: resumed JIT handoff pending=%d debugged=%d pid=%d\n",
                deadline > 0, alreadyDebugged, getpid());
    }
}
- (void)confirmProbeScene:(UIButton *)button {
    if (!self.running && !self.probeExited) return;
    GBProbeRecord(@"USER_CONFIRMED_SCENE_VISIBLE");
    [button setTitle:@"已记录画面" forState:UIControlStateNormal];
    button.enabled = NO;
}
- (void)confirmProbeTouch:(UIButton *)button {
    if (!self.running) return;
    GBProbeRecord(@"USER_CONFIRMED_UNITY_TILE_MOVED");
    [button setTitle:@"已记录触控" forState:UIControlStateNormal];
    button.enabled = NO;
}
- (void)keyDown:(UIButton *)button { if (self.running) win.key((int)button.tag, 1); }
- (void)keyUp:(UIButton *)button { if (self.running) win.key((int)button.tag, 0); }

- (void)beginJIT {
    if (self.started || gbWindowsError || (self.awaitingJIT && !self.startButton.enabled)) return;
    if (win.debugged()) {
        fprintf(stderr, "GameBox Windows: JIT already enabled; skipping helper relaunch\n");
        [self startGame];
        return;
    }
    NSURLComponents *components = [[NSURLComponents alloc] init];
    UIApplication *application = UIApplication.sharedApplication;
    components.scheme = [application canOpenURL:[NSURL URLWithString:@"stikdebug://"]] ? @"stikdebug" : @"stikjit";
    components.host = @"enable-jit";
    NSMutableArray<NSURLQueryItem *> *items = [NSMutableArray arrayWithArray:@[
        [NSURLQueryItem queryItemWithName:@"pid" value:[NSString stringWithFormat:@"%d",getpid()]],
        [NSURLQueryItem queryItemWithName:@"bundle-id" value:NSBundle.mainBundle.bundleIdentifier ?: @"com.gb.gamebox"]
    ]];
    BOOL scriptRequired = GBWindowsNeedsJITScript();
    if (scriptRequired) {
        NSURL *scriptURL = [NSBundle.mainBundle URLForResource:@"madeira-jit" withExtension:@"js"];
        NSData *script = scriptURL ? [NSData dataWithContentsOfURL:scriptURL] : nil;
        if (!script.length) { self.status.text = @"JIT 脚本缺失，请重新安装。"; return; }
        [items addObject:[NSURLQueryItem queryItemWithName:@"script-data" value:[script base64EncodedStringWithOptions:0]]];
    }
    components.queryItems = items;
    components.percentEncodedQuery = [components.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
    if (!components.URL) { self.status.text = @"无法生成 JIT 启动请求。"; return; }
    fprintf(stderr, "GameBox Windows: StikDebug request scheme=%s customScript=%d\n",
            components.scheme.UTF8String, scriptRequired);
    if (!gb_windows_record_jit_handoff(gbWindowsDocuments)) {
        self.status.text = @"无法保存 JIT 启动状态，请检查手机可用空间。";
        return;
    }
    fprintf(stderr, "GameBox Windows: JIT handoff requested pid=%d\n", getpid());
    self.awaitingJIT = YES; self.startButton.enabled = NO;
    self.jitStart = NSProcessInfo.processInfo.systemUptime;
    self.jitDeadline = self.jitStart + 180;
    self.status.text = scriptRequired ? @"等待 StikDebug 连接并执行 JIT 脚本…" : @"等待 StikDebug 授予 JIT 权限…";
    [UIApplication.sharedApplication openURL:components.URL options:@{} completionHandler:^(BOOL opened) {
        fprintf(stderr, "GameBox Windows: external JIT helper opened=%d pid=%d\n", opened, getpid());
        if (!opened && !self.started) {
            gb_windows_clear_jit_handoff(gbWindowsDocuments);
            self.awaitingJIT = NO; self.startButton.enabled = YES;
            self.status.text = @"无法打开 StikDebug。请安装并配置 StikDebug 后重试。";
        }
    }];
}
- (void)fail:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        GBRestoreUnityMemoryConfig();
        [self stopLaunchMonitor];
        self.bootFinished = YES;
        self.status.hidden = NO; self.status.text = message;
        GBProbeRecord([@"launch failed: " stringByAppendingString:message]);
        self.surface.inputEnabled = NO; self.controls.hidden = YES;
        fprintf(stderr,"GameBox Windows failure: %s\n",message.UTF8String);
    });
}
- (void)startGame {
    if (self.started || !win.debugged()) return;
    // Consume only after this process has confirmed JIT, before touching Wine.
    gb_windows_clear_jit_handoff(gbWindowsDocuments);
    fprintf(stderr, "GameBox Windows: JIT handoff complete, preparing Wine pid=%d\n", getpid());
    self.started = YES; self.awaitingJIT = NO;
    if (gbWindowsProbe) {
        GBProbeRecord(@"JIT confirmed; starting new diagnostic run");
        if ([NSFileManager.defaultManager fileExistsAtPath:gbProbeGuestLog]) {
            NSError *error = nil;
            if (![NSFileManager.defaultManager removeItemAtPath:gbProbeGuestLog error:&error]) {
                [self fail:@"无法重置诊断标记文件"]; return;
            }
        }
    }
    self.status.text = @"正在初始化独立 Windows 环境…";
    self.startButton.hidden = YES;
    setenv("MADEIRA_EXE", gbWindowsExecutable.UTF8String, 1);
    setenv("MADEIRA_USE_ARM64EC", "1", 1);
    setenv("MADEIRA_SCREEN_W", "1280", 1);
    setenv("MADEIRA_SCREEN_H", "720", 1);
    NSString *playerName = [NSString stringWithFormat:@"GameBox-Unity-%d.log", getpid()];
    NSString *player = [[gbWindowsPrefix stringByAppendingPathComponent:@"drive_c"] stringByAppendingPathComponent:playerName];
    NSString *guestLog = [@"C:\\" stringByAppendingString:playerName];
    BOOL plainProbe = gbWindowsProbe && ![gbWindowsProbe isEqualToString:@"unity"];
    BOOL constrainedUnity = !plainProbe && GBWindowsLimitUnityWorkers();
    NSMutableArray<NSString *> *arguments = [NSMutableArray array];
    if (!plainProbe) {
        [arguments addObjectsFromArray:@[@"-force-d3d11", @"-logFile", guestLog]];
        if (constrainedUnity) {
            [arguments addObjectsFromArray:@[@"-job-worker-count", @"2", @"-background-job-worker-count", @"2",
                                             @"-gc-helper-count", @"1"]];
            setenv("FEX_DISABLEL2CACHE", "1", 1);
            fprintf(stderr, "GameBox Windows: Unity thread budget job=2 background=2 gc-helper=1; FEX L1-only, callret=8 MiB\n");
            GBProbeRecord(@"Unity thread budget job=2 background=2 gc-helper=1");
        }
    }
    NSData *args = [NSJSONSerialization dataWithJSONObject:arguments options:0 error:nil];
    setenv("IRIDIUM_MADEIRA_ARGS_JSON", [[[NSString alloc] initWithData:args encoding:NSUTF8StringEncoding] UTF8String], 1);
    [self observeLaunchWithPlayerLog:player];
    unsetenv("MADEIRA_ARGS");
    win.screenMode(1280,720);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        win.seed(gbWindowsPrefix.fileSystemRepresentation);
        NSString *registry = [gbWindowsPrefix stringByAppendingPathComponent:@"system.reg"];
        if (![NSFileManager.defaultManager fileExistsAtPath:registry]) {
            [self fail:@"Windows 初始环境创建失败。退出后检查日志。"]; return;
        }
        if (!GBWindowsValidateBootModules()) { [self fail:@"Windows 启动 DLL 缺失或损坏，请检查日志。"]; return; }
        if (![gbWindowsProbe isEqualToString:@"entry"]) {
            if (!GBValidateDXMTCommandLibrary()) {
                [self fail:@"DXMT Metal 3.1 着色器验证失败，请检查 windows-runtime.log。"];
                return;
            }
            GBProbeRecord(@"DXMT Metal 3.1 library accepted by device");
        }
        if (!GBWindowsPrepareResources()) { [self fail:@"Windows 媒体环境初始化失败。"]; return; }
        if (!GBWindowsAllocatePool()) {
            [self fail:@"JIT 内存分配或权限验证失败。请退出 Windows 引擎后重新启用 JIT，并检查日志。"]; return;
        }
        if (!GBWindowsReserveFEXArena()) { [self fail:@"无法为 Windows x64 运行时预留地址空间。"]; return; }
        if (constrainedUnity) {
            NSError *configError = nil;
            BOOL profileApplied = NO;
            if (!gb_windows_apply_unity_memory_config(gbWindowsDocuments, gbWindowsHostExecutable, &profileApplied, &configError)) {
                fprintf(stderr, "GameBox Windows: Unity memory configuration failed: %s\n",
                        configError.localizedDescription.UTF8String ?: "unknown");
                NSError *restoreError = nil;
                if (!gb_windows_restore_unity_memory_config(gbWindowsDocuments, &restoreError)) {
                    [self fail:@"Unity 内存配置恢复失败，请检查 windows-runtime.log。"]; return;
                }
                GBProbeRecord(@"Unity memory profile failed; original configuration recovered");
            } else {
                GBProbeRecord(profileApplied ? @"Unity merged allocator profile applied; direct graphics enabled" :
                                                @"Unity Player uses original boot.config (profile unsupported)");
            }
        }
        fprintf(stderr, "GameBox Windows: starting Wine service; detailed log madeira-log.txt\n");
        if (win.startServer(gbWindowsPrefix.fileSystemRepresentation) != 0) {
            [self fail:@"Wine 服务启动失败。"]; return;
        }
        [NSThread sleepForTimeInterval:2.0];
        if (!win.serverRunning() || win.startProcess(gbWindowsPrefix.fileSystemRepresentation) != 0) {
            win.stopServer(); [self fail:@"Windows 游戏启动失败，请检查 windows-runtime.log。"]; return;
        }
        GBProbeRecord(@"wine_process_start returned success");
        dispatch_async(dispatch_get_main_queue(), ^{
            self.bootFinished = YES;
            self.running = YES; self.launchTime = NSProcessInfo.processInfo.systemUptime;
            self.surface.inputEnabled = YES; self.controls.hidden = NO;
            self.status.text = @"游戏进程已启动，正在等待画面…";
        });
    });
}
- (void)tick {
    if (gbWindowsError) return;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.awaitingJIT) {
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
        if (now > self.jitStart + 2 && win.debugged()) {
            fprintf(stderr, "GameBox Windows: foreground JIT confirmed after %.1fs pid=%d\n", now-self.jitStart,getpid());
            [self startGame];
        } else if (now >= self.jitDeadline) {
            gb_windows_clear_jit_handoff(gbWindowsDocuments);
            fprintf(stderr, "GameBox Windows: JIT handoff timed out pid=%d\n", getpid());
            self.awaitingJIT = NO; self.startButton.enabled = YES; self.status.text = @"JIT 等待超时，请重试。";
        }
    }
    if (self.running) {
        if (gbWindowsProbe) {
            NSString *guest = [NSString stringWithContentsOfFile:gbProbeGuestLog encoding:NSUTF8StringEncoding error:nil];
            if (guest.length && ![guest isEqualToString:self.lastGuestLog]) {
                self.lastGuestLog = guest;
                GBProbeRecord([@"guest markers:\n" stringByAppendingString:guest]);
            }
            if (now - self.lastProbeHeartbeat >= 5) {
                self.lastProbeHeartbeat = now;
                GBProbeRecord([NSString stringWithFormat:@"running=%d server=%d present=%llu surface=%llu",
                    win.processRunning(),win.serverRunning(),win.presentCount(),win.surfacePresentCount()]);
            }
        }
        if (!win.processRunning() && now - self.launchTime > 3) {
            int exitCode = win.exitCode();
            GBRestoreUnityMemoryConfig();
            if (gbWindowsProbe) {
                self.probeExited = YES;
                GBProbeRecord([NSString stringWithFormat:@"wine_process_exit_code=%d present=%llu surface=%llu status=0x%08x",exitCode,win.presentCount(),win.surfacePresentCount(),(unsigned int)exitCode]);
                BOOL entryPass = [gbWindowsProbe isEqualToString:@"entry"] && exitCode == 37 &&
                    [self.lastGuestLog containsString:@"ENTRY_OK"];
                BOOL d3dPass = [gbWindowsProbe isEqualToString:@"d3d11"] && exitCode == 38 &&
                    [self.lastGuestLog containsString:@"TOTAL_PRESENT="] &&
                    [self.lastGuestLog containsString:@"GPU_CLEANUP_OK"] &&
                    [self.lastGuestLog containsString:@"PROCESS_TERMINATE_REQUEST=38"];
                if (entryPass || d3dPass) GBProbeRecord(@"GUEST_PROBE_PASS");
                else if (![gbWindowsProbe isEqualToString:@"unity"]) GBProbeRecord(@"GUEST_PROBE_FAILED");
            }
            [self stopLaunchMonitor]; self.running = NO; self.surface.inputEnabled = NO; self.controls.hidden = YES;
            self.status.hidden = NO;
            if ([gbWindowsProbe isEqualToString:@"entry"]) {
                self.status.text = [NSString stringWithFormat:@"入口测试结束，退出码 %d（预期 37）。已记录结果，请退出并重新打开 GameBox。",exitCode];
            } else if ([gbWindowsProbe isEqualToString:@"d3d11"]) {
                self.status.text = [NSString stringWithFormat:@"D3D11 测试结束，退出码 %d（预期 38）。请记录是否看到蓝绿交替画面。",exitCode];
            } else {
                self.status.text = [NSString stringWithFormat:@"游戏进程已退出（%d）。请退出引擎后重新打开 GameBox。",exitCode];
            }
        }
    }
}
- (void)closeGame {
    if (self.leaving) return;
    gb_windows_clear_jit_handoff(gbWindowsDocuments);
    if (self.started && !self.bootFinished) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"启动仍在进行" message:@"强制退出将中断本次启动。" preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [a addAction:[UIAlertAction actionWithTitle:@"退出" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action){ exit(0); }]];
        [self presentViewController:a animated:YES completion:nil]; return;
    }
    if (!self.running) exit(0);
    GBProbeRecord(@"user requested exit");
    self.leaving = YES; self.closeButton.enabled = NO; self.surface.inputEnabled = NO;
    self.status.hidden = NO; self.status.text = @"正在退出游戏…";
    win.requestClose();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        for (int attempt = 0; attempt < 40 && win.processRunning(); attempt++) [NSThread sleepForTimeInterval:0.2];
        if (!win.processRunning()) {
            win.stopServer();
            dispatch_async(dispatch_get_main_queue(), ^{
                GBRestoreUnityMemoryConfig();
                exit(0);
            });
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.leaving = NO; self.closeButton.enabled = YES;
            UIAlertController *a = [UIAlertController alertControllerWithTitle:@"游戏尚未关闭" message:@"请确认已保存进度，再强制退出。" preferredStyle:UIAlertControllerStyleAlert];
            [a addAction:[UIAlertAction actionWithTitle:@"继续等待" style:UIAlertActionStyleCancel handler:nil]];
            [a addAction:[UIAlertAction actionWithTitle:@"强制退出" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action){ exit(0); }]];
            [self presentViewController:a animated:YES completion:nil];
        });
    });
}
@end

@interface GBWindowsAppDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation GBWindowsAppDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [[GBWindowsController alloc] init];
    [self.window makeKeyAndVisible];
    return YES;
}
- (UIInterfaceOrientationMask)application:(UIApplication *)application supportedInterfaceOrientationsForWindow:(UIWindow *)window {
    return UIInterfaceOrientationMaskLandscape;
}
@end
