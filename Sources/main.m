#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#define SDL_MAIN_HANDLED 1
#include <SDL.h>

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
            SDL_SetHintWithPriority(SDL_HINT_ORIENTATIONS,
                                    "Portrait LandscapeLeft LandscapeRight", SDL_HINT_OVERRIDE);
            gb_install_assist_overlay();
            return SDL_UIKitRunApp(argc, argv, launcher_main);
        }

        return UIApplicationMain(argc, argv, nil, @"GBAppDelegate");
    }
}
