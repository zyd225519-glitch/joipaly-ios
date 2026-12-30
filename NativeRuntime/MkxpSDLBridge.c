extern void gb_shared_sdl_set_event_pump(int enabled);

// mkxp-z calls the standard SDL 2 event-pump symbol. The shared SDL
// image exposes a wrapper because the Ren'Py build has private visibility.
void SDL_iPhoneSetEventPump(int enabled) {
    gb_shared_sdl_set_event_pump(enabled);
}
