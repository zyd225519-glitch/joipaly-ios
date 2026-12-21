#ifndef GameBox_Bridging_Header_h
#define GameBox_Bridging_Header_h

#include <stdint.h>

void gb_sdl_emit_key(int down, int code, int shift, int ctrl, int alt);
void gb_sdl_emit_text(const char *text);

#endif
