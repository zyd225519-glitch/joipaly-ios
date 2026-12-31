#import "WindowsResourceRepair.h"
#include <errno.h>
#include <stdio.h>

// Wine creates absolute system32 links into the installed application bundle.
// iOS changes the bundle container UUID during an upgrade.
static BOOL GBWindowsIsRuntimeLink(NSString *target, NSString *name) {
    NSArray<NSString *> *parts = target.pathComponents;
    if (!target.isAbsolutePath || parts.count < 6 || ![target.lastPathComponent isEqualToString:name]) return NO;
    NSString *arch = parts[parts.count - 2];
    NSString *app = parts[parts.count - 3];
    return [@[@"arm64ec-windows", @"aarch64-windows", @"i386-windows", @"MediaRuntime"] containsObject:arch] &&
        [app.pathExtension isEqualToString:@"app"] &&
        [parts[parts.count - 5] isEqualToString:@"Application"] &&
        [parts[parts.count - 6] isEqualToString:@"Bundle"];
}

BOOL gb_windows_install_media_file(NSString *source, NSString *destination, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL directory = NO;
    if ([fm fileExistsAtPath:destination isDirectory:&directory] && !directory) return YES;

    NSString *target = [fm destinationOfSymbolicLinkAtPath:destination error:nil];
    if (!target) return [fm copyItemAtPath:source toPath:destination error:error];
    if (!GBWindowsIsRuntimeLink(target, destination.lastPathComponent)) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteFileExistsError
            userInfo:@{NSFilePathErrorKey:destination, NSLocalizedDescriptionKey:@"Existing link is not a GameBox Windows runtime link"}];
        return NO;
    }

    // Copy before replacing the stale link. A missing bundle resource or a
    // failed copy leaves the previous link intact and makes retry safe.
    NSString *temporary = [destination.stringByDeletingLastPathComponent stringByAppendingPathComponent:
        [NSString stringWithFormat:@".gb-media-%@", NSUUID.UUID.UUIDString]];
    if (![fm copyItemAtPath:source toPath:temporary error:error]) {
        [fm removeItemAtPath:temporary error:nil];
        return NO;
    }
    if (rename(temporary.fileSystemRepresentation, destination.fileSystemRepresentation) != 0) {
        int status = errno;
        [fm removeItemAtPath:temporary error:nil];
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:status userInfo:@{NSFilePathErrorKey:destination}];
        return NO;
    }
    fprintf(stderr, "GameBox Windows: repaired stale media link %s\n", destination.lastPathComponent.UTF8String);
    return YES;
}
