#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#define SDL_MAIN_HANDLED 1
#include <SDL.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <stdio.h>

int launcher_main(int argc, char **argv);
int SDL_UIKitRunApp(int argc, char **argv, int (*mainFunction)(int, char **));
void gb_install_assist_overlay(void);

int main(int argc, char *argv[]) {
    @autoreleasepool {
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *marker = [docs stringByAppendingPathComponent:@"renpy_mode"];

        if ([[NSFileManager defaultManager] fileExistsAtPath:marker]) {
            // Consume the flag so a force-quit + reopen returns to GameBox.
            [[NSFileManager defaultManager] removeItemAtPath:marker error:nil];
            // Keep native runtime diagnostics accessible over iOS file sharing.
            NSString *runtimeLog = [docs stringByAppendingPathComponent:@"renpy-runtime.log"];
            int fd = open(runtimeLog.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND, 0600);
            if (fd >= 0) {
                struct stat info;
                if (fstat(fd, &info) == 0 && info.st_size > 8 * 1024 * 1024) {
                    ftruncate(fd, 0);
                }
                dup2(fd, STDOUT_FILENO);
                dup2(fd, STDERR_FILENO);
                if (fd > STDERR_FILENO) close(fd);
                setvbuf(stdout, NULL, _IOLBF, 0);
                setvbuf(stderr, NULL, _IONBF, 0);
                fprintf(stderr, "\n--- GameBox RenPy runtime launch ---\n");
            }
            SDL_SetHintWithPriority(SDL_HINT_ORIENTATIONS,
                                    "Portrait LandscapeLeft LandscapeRight", SDL_HINT_OVERRIDE);
            gb_install_assist_overlay();
            return SDL_UIKitRunApp(argc, argv, launcher_main);
        }

        return UIApplicationMain(argc, argv, nil, @"GBAppDelegate");
    }
}
