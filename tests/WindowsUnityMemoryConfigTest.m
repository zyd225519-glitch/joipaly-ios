#import <Foundation/Foundation.h>
#import "WindowsUnityMemoryConfig.h"
#include <assert.h>
#include <string.h>
#include <stdio.h>

int main(void) {
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *temporary = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSError *error = nil;
        assert([fm createDirectoryAtPath:temporary withIntermediateDirectories:YES attributes:nil error:&error]);
        NSString *root = temporary.stringByStandardizingPath.stringByResolvingSymlinksInPath;
        NSString *game = [root stringByAppendingPathComponent:@"WindowsDiagnostics/unity/drive_c/GameBoxGame"];
        NSString *dataDir = [game stringByAppendingPathComponent:@"Puzzle_Data"];
        NSString *exe = [game stringByAppendingPathComponent:@"Puzzle.exe"];
        NSString *player = [game stringByAppendingPathComponent:@"UnityPlayer.dll"];
        NSString *boot = [dataDir stringByAppendingPathComponent:@"boot.config"];
        NSString *journal = [root stringByAppendingPathComponent:@".gamebox-unity-memory-config.plist"];
        assert([fm createDirectoryAtPath:dataDir withIntermediateDirectories:YES attributes:nil error:&error]);
        // A test Player advertises the same NUL-terminated option names as the
        // pinned Unity sample. No actual engine binary is needed for this test.
        const char options[] = "memorysetup-cache-allocator-block-size\0"
            "memorysetup-typetree-allocator-block-size\0memorysetup-bucket-allocator-block-size\0"
            "memorysetup-bucket-allocator-block-count\0memorysetup-job-temp-allocator-block-size\0"
            "memorysetup-job-temp-allocator-block-size-background\0job-worker-count\0background-job-worker-count\0"
            "gc-helper-count\0gfx-enable-gfx-jobs\0gfx-threading-mode\0gfx-disable-mt-rendering\0force-gfx-direct\0";
        NSData *supported = [NSData dataWithBytes:options length:sizeof(options)];
        assert([supported writeToFile:player atomically:YES]);
        assert([[NSData data] writeToFile:exe atomically:YES]);
        NSData *original = [@"gfx-enable-gfx-jobs=1\r\njob-worker-count=4\r\njob-worker-count=8\r\nother-game-setting=keep\r\n"
                            dataUsingEncoding:NSUTF8StringEncoding];
        assert([original writeToFile:boot atomically:YES]);
        BOOL applied = NO;
        assert(gb_windows_apply_unity_memory_config(root, exe, &applied, &error) && applied);
        assert([fm fileExistsAtPath:journal]);
        NSString *modified = [NSString stringWithContentsOfFile:boot encoding:NSUTF8StringEncoding error:&error];
        assert([modified containsString:@"other-game-setting=keep"]);
        assert([modified containsString:@"force-gfx-direct=1"]);
        assert([modified containsString:@"memorysetup-cache-allocator-block-size=0"]);
        assert([modified containsString:@"memorysetup-typetree-allocator-block-size=0"]);
        assert([modified containsString:@"memorysetup-job-temp-allocator-block-size-background=0"]);
        assert(![modified containsString:@"job-worker-count=4"] && ![modified containsString:@"job-worker-count=8"]);
        assert(gb_windows_restore_unity_memory_config(root, &error));
        assert([[NSData dataWithContentsOfFile:boot] isEqual:original]);
        assert(![fm fileExistsAtPath:journal]);
        assert(gb_windows_restore_unity_memory_config(root, &error));

        // Retry after an interrupted launch: restore before reapplying.
        assert(gb_windows_apply_unity_memory_config(root, exe, &applied, &error) && applied);
        assert(gb_windows_apply_unity_memory_config(root, exe, &applied, &error) && applied);
        assert(gb_windows_restore_unity_memory_config(root, &error));
        assert([[NSData dataWithContentsOfFile:boot] isEqual:original]);
        assert([fm removeItemAtPath:boot error:&error]);
        assert(gb_windows_apply_unity_memory_config(root, exe, &applied, &error) && applied);
        assert([fm fileExistsAtPath:boot]);
        assert(gb_windows_restore_unity_memory_config(root, &error));
        assert(![fm fileExistsAtPath:boot]);
        assert([original writeToFile:boot atomically:YES]);

        // Preserve an externally edited configuration and the saved original.
        assert(gb_windows_apply_unity_memory_config(root, exe, &applied, &error) && applied);
        NSData *edited = [@"other-game-setting=changed\n" dataUsingEncoding:NSUTF8StringEncoding];
        assert([edited writeToFile:boot atomically:YES]);
        assert(gb_windows_restore_unity_memory_config(root, &error));
        assert([[NSData dataWithContentsOfFile:boot] isEqual:edited]);
        assert(![fm fileExistsAtPath:journal]);
        NSArray *files = [fm contentsOfDirectoryAtPath:root error:&error];
        NSPredicate *conflict = [NSPredicate predicateWithFormat:@"SELF BEGINSWITH %@", @".gamebox-unity-memory-config-conflict-"];
        assert([files filteredArrayUsingPredicate:conflict].count == 1);

        assert([[NSData data] writeToFile:player atomically:YES]);
        assert(gb_windows_apply_unity_memory_config(root, exe, &applied, &error) && !applied);
        assert([[NSData dataWithContentsOfFile:boot] isEqual:edited]);
        assert(![fm fileExistsAtPath:journal]);
        assert([fm removeItemAtPath:root error:&error]);
        puts("Unity memory profile: apply, restore, crash recovery, missing file, external edit and unsupported Player OK");
    }
    return 0;
}
