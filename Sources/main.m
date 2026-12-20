#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

int launcher_main(int argc, char **argv);
int SDL_UIKitRunApp(int argc, char **argv, int (*mainFunction)(int, char **));

int main(int argc, char *argv[]) {
    @autoreleasepool {
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *marker = [docs stringByAppendingPathComponent:@"renpy_mode"];

        if ([[NSFileManager defaultManager] fileExistsAtPath:marker]) {
            // Consume the flag so a force-quit + reopen returns to GameBox.
            [[NSFileManager defaultManager] removeItemAtPath:marker error:nil];
            return SDL_UIKitRunApp(argc, argv, launcher_main);
        }

        return UIApplicationMain(argc, argv, nil, @"GBAppDelegate");
    }
}
