#import "WindowsUnityMemoryConfig.h"
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <errno.h>

static NSString *const GBJournalName = @".gamebox-unity-memory-config.plist";
static const NSUInteger GBMaxConfigSize = 1024 * 1024;

static BOOL GBConfigError(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"GameBoxUnityMemoryConfig" code:1
                                        userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}

static NSString *GBChildNamed(NSString *directory, NSString *name, NSError **error) {
    NSArray<NSString *> *children = [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:error];
    if (!children) return nil;
    NSString *match = nil;
    for (NSString *child in children) {
        if ([child caseInsensitiveCompare:name] != NSOrderedSame) continue;
        if (match) {
            GBConfigError(error, @"Unity 配置路径存在多个大小写不同的同名文件。");
            return nil;
        }
        match = child;
    }
    return [directory stringByAppendingPathComponent:match ?: name];
}

static BOOL GBConfigPathValid(NSString *root, NSString *path) {
    if (![path hasPrefix:[root stringByAppendingString:@"/"]] ||
        ![path.stringByStandardizingPath.stringByResolvingSymlinksInPath isEqualToString:path] ||
        [path.lastPathComponent caseInsensitiveCompare:@"boot.config"] != NSOrderedSame) return NO;
    NSArray<NSString *> *parts = [[path substringFromIndex:root.length + 1] pathComponents];
    return parts.count >= 6 && [parts[2] isEqualToString:@"drive_c"] && [parts[3] isEqualToString:@"GameBoxGame"] &&
        (([parts[0] isEqualToString:@"Games"] && [[NSUUID alloc] initWithUUIDString:parts[1]]) ||
         ([parts[0] isEqualToString:@"WindowsDiagnostics"] && [parts[1] isEqualToString:@"unity"]));
}

static NSData *GBReadConfig(NSString *path, BOOL *exists, NSError **error) {
    *exists = NO;
    struct stat info;
    if (lstat(path.fileSystemRepresentation, &info) != 0) {
        if (errno == ENOENT) return [NSData data];
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return nil;
    }
    if (!S_ISREG(info.st_mode) || info.st_size < 0 || (unsigned long long)info.st_size > GBMaxConfigSize) {
        GBConfigError(error, @"Unity 启动配置不是受支持的小型普通文件。");
        return nil;
    }
    *exists = YES;
    return [NSData dataWithContentsOfFile:path options:0 error:error];
}

BOOL gb_windows_restore_unity_memory_config(NSString *documents, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = documents.stringByStandardizingPath.stringByResolvingSymlinksInPath;
    NSString *journal = [root stringByAppendingPathComponent:GBJournalName];
    if (![fm fileExistsAtPath:journal]) return YES;
    NSData *record = [NSData dataWithContentsOfFile:journal options:0 error:error];
    if (!record) return NO;
    id object = [NSPropertyListSerialization propertyListWithData:record options:NSPropertyListImmutable format:NULL error:error];
    if (![object isKindOfClass:NSDictionary.class]) return GBConfigError(error, @"Unity 内存配置恢复记录无效。");
    NSDictionary *state = object;
    NSString *relative = state[@"path"];
    NSData *original = state[@"original"], *applied = state[@"applied"];
    NSNumber *existed = state[@"existed"];
    if (![relative isKindOfClass:NSString.class] || ![original isKindOfClass:NSData.class] ||
        ![applied isKindOfClass:NSData.class] || ![existed isKindOfClass:NSNumber.class] ||
        [relative hasPrefix:@"/"] || [relative.pathComponents containsObject:@".."]) {
        return GBConfigError(error, @"Unity 内存配置恢复记录不完整。");
    }
    NSString *target = [root stringByAppendingPathComponent:relative];
    if (!GBConfigPathValid(root, target)) return GBConfigError(error, @"Unity 内存配置恢复路径无效。");
    BOOL currentExists = NO;
    NSData *current = GBReadConfig(target, &currentExists, error);
    if (!current) return NO;
    BOOL originalPresent = currentExists == existed.boolValue && [current isEqualToData:original];
    if (!originalPresent) {
        if (currentExists && [current isEqualToData:applied]) {
            if (existed.boolValue) {
                if (![original writeToFile:target options:NSDataWritingAtomic error:error]) return NO;
            } else if (![fm removeItemAtPath:target error:error]) return NO;
        } else {
            // An external edit or removal wins. Keep both recorded versions
            // in a conflict copy so recovery can never erase a user change.
            NSString *conflict = [root stringByAppendingPathComponent:
                [NSString stringWithFormat:@".gamebox-unity-memory-config-conflict-%@.plist", NSUUID.UUID.UUIDString]];
            if (![fm moveItemAtPath:journal toPath:conflict error:error]) return NO;
            fprintf(stderr, "GameBox Windows: Unity boot.config changed outside the session; original backup retained\n");
            return YES;
        }
    }
    if (![fm removeItemAtPath:journal error:error]) return NO;
    fprintf(stderr, "GameBox Windows: original Unity boot.config restored\n");
    return YES;
}

BOOL gb_windows_apply_unity_memory_config(NSString *documents, NSString *executable, BOOL *profileApplied, NSError **error) {
    if (profileApplied) *profileApplied = NO;
    if (!gb_windows_restore_unity_memory_config(documents, error)) return NO;
    NSString *root = documents.stringByStandardizingPath.stringByResolvingSymlinksInPath;
    NSString *game = executable.stringByDeletingLastPathComponent;
    NSString *stem = executable.lastPathComponent.stringByDeletingPathExtension;
    NSString *dataDirectory = GBChildNamed(game, [stem stringByAppendingString:@"_Data"], error);
    NSString *player = GBChildNamed(game, @"UnityPlayer.dll", error);
    if (!dataDirectory || !player) return NO;
    BOOL isDirectory = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:dataDirectory isDirectory:&isDirectory] || !isDirectory) {
        return GBConfigError(error, @"Unity 游戏的数据目录不存在。");
    }
    NSString *target = GBChildNamed(dataDirectory, @"boot.config", error);
    if (!target || !GBConfigPathValid(root, target) ||
        ![player.stringByStandardizingPath.stringByResolvingSymlinksInPath isEqualToString:player]) {
        return GBConfigError(error, @"Unity 内存配置路径无效。");
    }

    // Older Players can ignore unknown options. Match the complete profile
    // against the actual Player's option names before changing its boot file.
    NSArray<NSArray<NSString *> *> *settings = @[
        @[@"memorysetup-cache-allocator-block-size", @"0"],
        @[@"memorysetup-typetree-allocator-block-size", @"0"],
        @[@"memorysetup-bucket-allocator-block-size", @"0"],
        @[@"memorysetup-bucket-allocator-block-count", @"0"],
        @[@"memorysetup-job-temp-allocator-block-size", @"0"],
        @[@"memorysetup-job-temp-allocator-block-size-background", @"0"],
        @[@"job-worker-count", @"2"],
        @[@"background-job-worker-count", @"2"],
        @[@"gc-helper-count", @"1"],
        @[@"gfx-enable-gfx-jobs", @"0"],
        @[@"gfx-threading-mode", @"0"],
        @[@"gfx-disable-mt-rendering", @"1"],
        @[@"force-gfx-direct", @"1"]
    ];
    // Include the terminating NUL so a prefix of another option cannot match.
    @autoreleasepool {
        NSData *library = [NSData dataWithContentsOfFile:player options:NSDataReadingMappedIfSafe error:error];
        if (!library) return NO;
        for (NSArray<NSString *> *setting in settings) {
            const char *key = setting[0].UTF8String;
            NSData *needle = [NSData dataWithBytes:key length:strlen(key) + 1];
            if ([library rangeOfData:needle options:0 range:NSMakeRange(0, library.length)].location == NSNotFound) {
                fprintf(stderr, "GameBox Windows: Player lacks Unity memory option %s; using original configuration\n", key);
                return YES;
            }
        }
    }
    BOOL existed = NO;
    NSData *original = GBReadConfig(target, &existed, error);
    if (!original) return NO;
    NSString *text = [[NSString alloc] initWithData:original encoding:NSUTF8StringEncoding];
    if (!text) return GBConfigError(error, @"Unity 启动配置不是 UTF-8 文本。");
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    for (NSArray<NSString *> *setting in settings) [keys addObject:setting[0]];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSRange equals = [line rangeOfString:@"="];
        NSString *key = equals.location == NSNotFound ? @"" :
            [[line substringToIndex:equals.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (![keys containsObject:key]) [lines addObject:line];
    }
    for (NSArray<NSString *> *setting in settings) [lines addObject:[setting componentsJoinedByString:@"="]];
    [lines addObject:@""];
    NSData *applied = [[lines componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    if ([applied isEqualToData:original]) {
        if (profileApplied) *profileApplied = YES;
        return YES;
    }

    NSString *relative = [target substringFromIndex:root.length + 1];
    NSDictionary *state = @{@"path":relative, @"original":original, @"applied":applied, @"existed":@(existed)};
    NSData *record = [NSPropertyListSerialization dataWithPropertyList:state format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    if (!record) return NO;
    NSString *journal = [root stringByAppendingPathComponent:GBJournalName];
    if (![record writeToFile:journal options:NSDataWritingAtomic error:error]) return NO;
    if (![applied writeToFile:target options:NSDataWritingAtomic error:error]) return NO;
    if (profileApplied) *profileApplied = YES;
    fprintf(stderr, "GameBox Windows: Unity merged allocator profile applied (cache/type tree/bucket/job pools, direct graphics, workers 2/2/1)\n");
    return YES;
}
