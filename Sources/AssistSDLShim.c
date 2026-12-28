#define SDL_MAIN_HANDLED 1
#include <SDL.h>
#include <string.h>

void gb_sdl_allow_orientations(void) {
    SDL_SetHintWithPriority(SDL_HINT_ORIENTATIONS,
                            "Portrait LandscapeLeft LandscapeRight", SDL_HINT_OVERRIDE);
}

static Uint32 gb_sdl_window_id(void) {
    SDL_Window *window = SDL_GetKeyboardFocus();
    if (!window) {
        window = SDL_GetWindowFromID(1);
    }
    return window ? SDL_GetWindowID(window) : 0;
}

static SDL_Keycode gb_sdl_keycode_from_js(int code) {
    if (code >= 65 && code <= 90) {
        return (SDL_Keycode)(code - 65 + 'a');
    }
    if (code >= 48 && code <= 57) {
        return (SDL_Keycode)code;
    }
    if (code >= 112 && code <= 123) {
        return (SDL_Keycode)(SDLK_F1 + (code - 112));
    }

    switch (code) {
        case 8: return SDLK_BACKSPACE;
        case 9: return SDLK_TAB;
        case 13: return SDLK_RETURN;
        case 16: return SDLK_LSHIFT;
        case 17: return SDLK_LCTRL;
        case 18: return SDLK_LALT;
        case 20: return SDLK_CAPSLOCK;
        case 27: return SDLK_ESCAPE;
        case 32: return SDLK_SPACE;
        case 33: return SDLK_PAGEUP;
        case 34: return SDLK_PAGEDOWN;
        case 35: return SDLK_END;
        case 36: return SDLK_HOME;
        case 37: return SDLK_LEFT;
        case 38: return SDLK_UP;
        case 39: return SDLK_RIGHT;
        case 40: return SDLK_DOWN;
        case 45: return SDLK_INSERT;
        case 46: return SDLK_DELETE;
        case 59: return SDLK_SEMICOLON;
        case 187: return SDLK_EQUALS;
        case 188: return SDLK_COMMA;
        case 189: return SDLK_MINUS;
        case 190: return SDLK_PERIOD;
        case 191: return SDLK_SLASH;
        case 192: return SDLK_BACKQUOTE;
        case 219: return SDLK_LEFTBRACKET;
        case 220: return SDLK_BACKSLASH;
        case 221: return SDLK_RIGHTBRACKET;
        case 222: return SDLK_QUOTE;
        default: return 0;
    }
}

void gb_sdl_emit_key(int down, int code, int shift, int ctrl, int alt) {
    SDL_Keycode key = gb_sdl_keycode_from_js(code);
    if (!key) {
        return;
    }

    Uint16 mod = 0;
    if (shift) mod |= KMOD_LSHIFT;
    if (ctrl) mod |= KMOD_LCTRL;
    if (alt) mod |= KMOD_LALT;

    SDL_Event event;
    SDL_zero(event);
    event.type = down ? SDL_KEYDOWN : SDL_KEYUP;
    event.key.type = event.type;
    event.key.timestamp = SDL_GetTicks();
    event.key.windowID = gb_sdl_window_id();
    event.key.state = down ? SDL_PRESSED : SDL_RELEASED;
    event.key.repeat = 0;
    event.key.keysym.scancode = SDL_GetScancodeFromKey(key);
    event.key.keysym.sym = key;
    event.key.keysym.mod = mod;
    SDL_PushEvent(&event);
}

void gb_sdl_emit_text(const char *text) {
    if (!text || !text[0]) {
        return;
    }

    SDL_Event event;
    SDL_zero(event);
    event.type = SDL_TEXTINPUT;
    event.text.type = SDL_TEXTINPUT;
    event.text.timestamp = SDL_GetTicks();
    event.text.windowID = gb_sdl_window_id();
    strncpy(event.text.text, text, sizeof(event.text.text) - 1);
    SDL_PushEvent(&event);
}
