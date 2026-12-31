#import <Foundation/Foundation.h>
#import "WindowsJITResume.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    @autoreleasepool {
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSFileManager *fm = NSFileManager.defaultManager;
        assert([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSString *marker = [dir stringByAppendingPathComponent:@"windows_jit_pending"];
        assert(gb_windows_jit_pending_deadline(dir) == 0);
        assert(gb_windows_record_jit_handoff(dir));
        NSTimeInterval deadline = gb_windows_jit_pending_deadline(dir);
        assert(deadline > NSDate.date.timeIntervalSince1970 + 170);
        // Reading the marker from the next process leaves the handoff intact.
        assert(gb_windows_jit_pending_deadline(dir) == deadline);
        gb_windows_clear_jit_handoff(dir);
        assert(gb_windows_jit_pending_deadline(dir) == 0);
        assert([@"1" writeToFile:marker atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        assert(gb_windows_jit_pending_deadline(dir) == 0);
        assert(![fm fileExistsAtPath:marker]);
        assert([@"invalid" writeToFile:marker atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        assert(gb_windows_jit_pending_deadline(dir) == 0);
        assert(![fm fileExistsAtPath:marker]);
        assert([@"999999999999" writeToFile:marker atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        assert(gb_windows_jit_pending_deadline(dir) == 0);
        [fm removeItemAtPath:dir error:NULL];
        puts("Windows JIT handoff persistence, completion and expiry passed");
    }
    return 0;
}

