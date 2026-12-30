#define SDL_MAIN_HANDLED 1
#include <SDL.h>
#include <SDL_system.h>

int launcher_main(int argc, char **argv);
int SDL_UIKitRunApp(int argc, char **argv, int (*mainFunction)(int, char **));
void gb_sdl_allow_orientations(void);
void gb_shared_sdl_set_event_pump(int enabled);

int gb_renpy_run(int argc, char **argv) {
    gb_sdl_allow_orientations();
    return SDL_UIKitRunApp(argc, argv, launcher_main);
}


// The GameBox UIKit application is already active.
int gb_renpy_run_embedded(int argc, char **argv) {
    gb_sdl_allow_orientations();
    SDL_SetMainReady();
    gb_shared_sdl_set_event_pump(SDL_TRUE);
    int status = launcher_main(argc, argv);
    SDL_Quit();
    gb_shared_sdl_set_event_pump(SDL_FALSE);
    return status;
}

void gb_renpy_request_quit(void) {
    SDL_Event event;
    SDL_zero(event);
    event.type = SDL_QUIT;
    SDL_PushEvent(&event);
}
