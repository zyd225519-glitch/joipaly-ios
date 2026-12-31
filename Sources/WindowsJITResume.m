#import "WindowsJITResume.h"

static NSString *GBWindowsJITMarker(NSString *documents) {
    return [documents stringByAppendingPathComponent:@"windows_jit_pending"];
}

void gb_windows_clear_jit_handoff(NSString *documents) {
    if (documents.length) {
        [NSFileManager.defaultManager removeItemAtPath:GBWindowsJITMarker(documents) error:NULL];
    }
}

NSTimeInterval gb_windows_jit_pending_deadline(NSString *documents) {
    if (!documents.length) return 0;
    NSString *path = GBWindowsJITMarker(documents);
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return 0;
    if (data.length > 128) {
        gb_windows_clear_jit_handoff(documents);
        return 0;
    }
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSScanner *scanner = text ? [NSScanner scannerWithString:text] : nil;
    double deadline = 0;
    const NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (!scanner || ![scanner scanDouble:&deadline] || !scanner.isAtEnd ||
        !(deadline > now && deadline <= now + 181)) {
        gb_windows_clear_jit_handoff(documents);
        return 0;
    }
    return deadline;
}

BOOL gb_windows_record_jit_handoff(NSString *documents) {
    if (!documents.length) return NO;
    NSString *text = [NSString stringWithFormat:@"%.3f", NSDate.date.timeIntervalSince1970 + 180];
    return [text writeToFile:GBWindowsJITMarker(documents) atomically:YES
                    encoding:NSUTF8StringEncoding error:NULL];
}
