#ifndef GameBox_Bridging_Header_h
#define GameBox_Bridging_Header_h

#include <stdint.h>

void gb_sdl_emit_key(int down, int code, int shift, int ctrl, int alt);
void gb_sdl_emit_text(const char *text);
void gb_sdl_allow_orientations(void);
int gb_is_rgss_mode(void);
void gb_native_exit(void);
int gb_native_can_start(int mode);
int gb_native_take_pending(void);
int gb_native_play(int mode);
int gb_native_is_embedded(void);

int gb_webkit_memory_pressure(int deep);
void gb_webkit_trim_caches(id webView, id processPool, int clearBackForward);
void gb_host_release_memory(void);
uint64_t gb_host_memory_footprint(void);
uint64_t gb_host_available_memory(void);

#endif
