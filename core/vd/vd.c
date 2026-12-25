#include "vd.h"
#include "vd_trace.h"

#if defined(VD_BACKEND_FFMPEG) && defined(VD_BACKEND_STUB)
#error "Select exactly one VD backend"
#elif defined(VD_BACKEND_FFMPEG)
#include "vd_ffmpeg_memory.c"
#include "vd_ffmpeg.c"
#include "vd_ffmpeg_media.c"
#elif defined(VD_BACKEND_STUB)
#include "vd_stub.c"
#else
#error "Select a VD backend"
#endif
