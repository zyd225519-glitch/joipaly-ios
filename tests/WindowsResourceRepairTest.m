#import <Foundation/Foundation.h>
#import "WindowsResourceRepair.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert([fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil]);
        NSString *source = [root stringByAppendingPathComponent:@"source.dll"];
        NSString *out = [root stringByAppendingPathComponent:@"winegstreamer.dll"];
        NSString *legacy = @"/private/var/containers/Bundle/Application/00000000-0000-0000-0000-000000000000/App.app/arm64ec-windows/winegstreamer.dll";
        NSData *data = [@"media" dataUsingEncoding:NSUTF8StringEncoding];
        assert([data writeToFile:source atomically:YES]);
        assert([fm createSymbolicLinkAtPath:out withDestinationPath:legacy error:nil]);
        NSError *error = nil;
        assert(!gb_windows_install_media_file(@"/no-such-source", out, &error));
        assert([[fm destinationOfSymbolicLinkAtPath:out error:nil] isEqualToString:legacy]);
        assert(gb_windows_install_media_file(source, out, &error));
        assert([[NSData dataWithContentsOfFile:out] isEqualToData:data]);
        assert(![fm destinationOfSymbolicLinkAtPath:out error:nil]);
        assert(gb_windows_install_media_file(@"/no-such-source", out, &error));
        assert([fm removeItemAtPath:out error:nil]);
        assert([fm createSymbolicLinkAtPath:out withDestinationPath:@"/unrelated/missing.dll" error:nil]);
        assert(!gb_windows_install_media_file(source, out, &error));
        assert([[fm destinationOfSymbolicLinkAtPath:out error:nil] isEqualToString:@"/unrelated/missing.dll"]);
        assert([fm removeItemAtPath:root error:nil]);
        puts("Windows media upgrade link repair tests passed");
    }
    return 0;
}
