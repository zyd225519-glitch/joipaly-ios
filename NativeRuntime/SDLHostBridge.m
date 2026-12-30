#import <UIKit/UIKit.h>

// Ren'Py's SDL archive keeps its event pump symbol private. Calling it
// inside the same image provides the public host boundary required by mkxp-z.
extern void SDL_iPhoneSetEventPump(int enabled);
extern void SDL_OnApplicationWillResignActive(void);
extern void SDL_OnApplicationDidBecomeActive(void);
extern void SDL_OnApplicationDidEnterBackground(void);
extern void SDL_OnApplicationWillEnterForeground(void);
extern void SDL_OnApplicationDidReceiveMemoryWarning(void);
extern void SDL_OnApplicationWillTerminate(void);
extern void SDL_OnApplicationDidChangeStatusBarOrientation(void);

static NSMutableArray *observerTokens;

void gb_shared_sdl_set_event_pump(int enabled) {
    SDL_iPhoneSetEventPump(enabled);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (enabled && !observerTokens) {
        observerTokens = [NSMutableArray array];
        NSDictionary<NSNotificationName, NSValue *> *callbacks = @{
            UIApplicationWillResignActiveNotification: [NSValue valueWithPointer:SDL_OnApplicationWillResignActive],
            UIApplicationDidBecomeActiveNotification: [NSValue valueWithPointer:SDL_OnApplicationDidBecomeActive],
            UIApplicationDidEnterBackgroundNotification: [NSValue valueWithPointer:SDL_OnApplicationDidEnterBackground],
            UIApplicationWillEnterForegroundNotification: [NSValue valueWithPointer:SDL_OnApplicationWillEnterForeground],
            UIApplicationDidReceiveMemoryWarningNotification: [NSValue valueWithPointer:SDL_OnApplicationDidReceiveMemoryWarning],
            UIApplicationWillTerminateNotification: [NSValue valueWithPointer:SDL_OnApplicationWillTerminate],
            UIApplicationDidChangeStatusBarOrientationNotification: [NSValue valueWithPointer:SDL_OnApplicationDidChangeStatusBarOrientation]
        };
        for (NSNotificationName name in callbacks) {
            void (*callback)(void) = [callbacks[name] pointerValue];
            id token = [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                callback();
            }];
            [observerTokens addObject:token];
        }
    } else if (!enabled && observerTokens) {
        for (id token in observerTokens) [center removeObserver:token];
        observerTokens = nil;
    }
}
