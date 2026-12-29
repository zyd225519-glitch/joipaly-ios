#define SDL_MAIN_HANDLED 1
#include <SDL.h>

int launcher_main(int argc, char **argv);
int SDL_UIKitRunApp(int argc, char **argv, int (*mainFunction)(int, char **));
void gb_sdl_allow_orientations(void);

int gb_renpy_run(int argc, char **argv) {
    gb_sdl_allow_orientations();
    return SDL_UIKitRunApp(argc, argv, launcher_main);
}
