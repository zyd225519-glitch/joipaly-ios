#import <Foundation/Foundation.h>
#import <fcntl.h>
#import <unistd.h>
#import <sys/stat.h>

extern BOOL GBWriteWindowsStacks(NSString *, NSString *);

// Read bounded chunks and retain a partial line across polls.
static NSString *GBReadLaunchBytes(NSString *path, off_t *offset, NSMutableData *pending) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return @"";
    struct stat st;
    if (!fstat(fd, &st) && st.st_size < *offset) { *offset = 0; [pending setLength:0]; }
    char buf[32768];
    ssize_t n = pread(fd, buf, sizeof(buf), *offset);
    close(fd);
    if (n <= 0) return @"";
    *offset += n;
    [pending appendBytes:buf length:n];
    const unsigned char *p = pending.bytes;
    NSUInteger end = pending.length;
    while (end && p[end-1] != 10) end--;
    if (!end && pending.length >= sizeof(buf)) end = pending.length;
    if (!end) return @"";
    NSString *lines = [[NSString alloc] initWithBytes:p length:end encoding:NSISOLatin1StringEncoding];
    [pending replaceBytesInRange:NSMakeRange(0,end) withBytes:NULL length:0];
    return lines.lowercaseString;
}
