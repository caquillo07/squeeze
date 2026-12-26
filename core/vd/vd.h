#pragma once

// Public header: keep it valid C11+ and C++, not only the C23 that builds VD.
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

void vd_hello(void);

// Describes the linked decoding backend and its library versions, as queried at
// runtime. Writes a NUL-terminated string into caller-owned storage, truncating if
// needed. Returns the full description length excluding the NUL, like snprintf;
// a result >= capacity means it was truncated.
size_t vd_backend_describe(char *buffer, size_t capacity);

// Whole-run counters for the decoding backend's heap, safe to read at any time.
// Byte counts are allocator usable sizes (>= requested). Mirrored by Heap_Stats in
// desktop/trace.odin.
typedef struct vd_heap_stats {
	uint64_t allocations;
	uint64_t frees;
	uint64_t live_bytes;
	uint64_t peak_live_bytes;
	uint64_t total_bytes;
} vd_heap_stats;

// Fills *out and returns true when the backend measures its heap; returns false
// (and zeroes *out) for backends without one, such as the stub.
bool vd_heap_stats_get(vd_heap_stats *out);

// ── Media ───────────────────────────────────
//
// Reads the packets of one video file and decodes them:
//
//     vd_source ──► vd_media ──► vd_packet ──► vd_decoder ──► picture or sound
//
// Threads: a vd_media or vd_decoder belongs to one thread at a time. Separate handles are
// independent, so one thread can read packets while two others decode them.
//
// Time: pts and dts are in ticks, and each stream has its own ticks_per_second.
//
// Mirrored by desktop/vd.odin; the asserts below keep the two layouts the same.

typedef enum vd_status {
	VD_OK = 0,
	VD_END = 1,          // the stream is over; nothing more will come
	VD_NEEDS_PACKET = 2, // the decoder has nothing ready; send it another packet
	VD_ERROR = 3,
} vd_status;

// Why a call returned VD_ERROR, in words for the user. Always NUL-terminated.
typedef struct vd_error {
	char message[256];
} vd_error;

// Where the bytes of a file come from. The caller owns it, and it must outlive every
// vd_media opened on it. Several vd_media on several threads may read one source at the
// same time, so read must not depend on a shared file position.
typedef struct vd_source {
	void *user;
	// Copies up to length bytes starting at offset into buffer and returns how many it
	// copied. 0 means the end of the file and nothing else; -1 means the read failed.
	// A source that can block for long is cancelled by making its reads return -1.
	int64_t (*read)(void *user, int64_t offset, void *buffer, int64_t length);
	int64_t size; // bytes
} vd_source;

typedef enum vd_stream {
	VD_STREAM_VIDEO = 0,
	VD_STREAM_AUDIO = 1,
} vd_stream;

typedef enum vd_frame_kind {
	VD_FRAME_UNKNOWN = 0,
	VD_FRAME_I = 1, // decodes on its own
	VD_FRAME_P = 2, // needs earlier frames
	VD_FRAME_B = 3, // needs two references
} vd_frame_kind;

typedef struct vd_video_info {
	int64_t ticks_per_second;
	int64_t packet_count;     // from the file's index; 0 when it has none
	double frames_per_second; // average
	double pixel_aspect;      // width of one pixel divided by its height
	int32_t width;            // of a decoded picture, after rotation
	int32_t height;
	int32_t rotation;         // clockwise degrees the decoder turns pictures to stand upright
	char codec[60];           // "H.264 High L4.0"
	char pixel_format[32];    // "yuv420p, 8 bit"
	char color[64];           // "bt709, limited range"
} vd_video_info;

typedef struct vd_audio_info {
	int64_t ticks_per_second;
	int32_t track;       // of the file's sound tracks, counting from 1; 0 without sound
	int32_t track_count;
	bool present;        // the file has sound
	bool decodable;      // and this build can decode it
	char codec[62];      // "AAC LC, 48 kHz, stereo"; only the name when not decodable
} vd_audio_info;

typedef struct vd_packet {
	int64_t pts;
	int64_t dts;
	int64_t duration;
	void *data;         // the backend's; vd_packet_release frees it
	int32_t size;       // bytes
	vd_stream stream;
	vd_frame_kind kind; // video only
	bool keyframe;      // decoding can start here
	bool hidden;        // the file says to decode it but never show it
} vd_packet;

// A decoded picture or piece of sound.
typedef struct vd_frame {
	int64_t pts;
	vd_frame_kind kind; // video only
	int32_t samples;    // audio only: sample frames written
} vd_frame;

typedef struct vd_media vd_media;
typedef struct vd_decoder vd_decoder;

// Opens a file and picks its best video stream. For sound it picks the first track this
// build can decode, preferring those the file marks as default. Fails when there is no video
// this build can decode, but not for sound. The caller closes *out. The error is required.
vd_status vd_media_open(const vd_source *source, vd_media **out, vd_error *error);
void vd_media_close(vd_media *media); // NULL is fine

void vd_media_video_info(const vd_media *media, vd_video_info *out);
void vd_media_audio_info(const vd_media *media, vd_audio_info *out);

// Which streams vd_media_read returns. Both at first.
void vd_media_select(vd_media *media, bool video, bool audio);

// Reads the next packet, in the order the file stores them. The caller releases it.
vd_status vd_media_read(vd_media *media, vd_packet *out, vd_error *error);
void vd_packet_release(vd_packet *packet); // releasing twice is fine

// Continues reading at the last keyframe shown at or before pts (video ticks), in both
// streams. Flush the decoders before sending them what comes next.
vd_status vd_media_seek(vd_media *media, int64_t pts, vd_error *error);

// Goes back to the first packet of every stream. Use it instead of a seek to the first
// keyframe, which skips the sound packets from before it. Codecs like AAC need those to
// get going: without them the first 20 ms or so of sound are missing.
vd_status vd_media_rewind(vd_media *media, vd_error *error);

// The decoder keeps nothing of media, which may be used or closed on another thread as
// soon as this returns. The caller closes *out.
vd_status vd_decoder_open(const vd_media *media, vd_stream stream, vd_decoder **out, vd_error *error);
void vd_decoder_close(vd_decoder *decoder); // NULL is fine

// Forgets everything sent so far. Call it after a seek, and to decode again after VD_END.
void vd_decoder_flush(vd_decoder *decoder);

// Sends one packet; NULL says that was the last one. Receive until VD_NEEDS_PACKET first.
// VD_ERROR means the packet is damaged: decoding can go on with the next one.
vd_status vd_decoder_send(vd_decoder *decoder, const vd_packet *packet, vd_error *error);

// Decodes the next picture and keeps it inside the decoder until the next receive.
vd_status vd_decoder_receive_picture(vd_decoder *decoder, vd_frame *out, vd_error *error);

// Converts the received picture to RGBA, upright, vd_video_info.width × height pixels with
// no padding between rows. Separate from receiving it, so a picture nobody will see costs
// no conversion. capacity is in pixels.
vd_status vd_decoder_copy_picture(vd_decoder *decoder, uint32_t *pixels, size_t capacity, vd_error *error);

// Sound always comes out as interleaved stereo floats at this rate.
#define VD_SOUND_RATE 48000
#define VD_SOUND_CHANNELS 2

// Decodes the next piece of sound into samples. capacity is in sample frames. A packet that
// decodes to more comes out in several pieces, each with its own pts.
vd_status vd_decoder_receive_sound(
	vd_decoder *decoder, float *samples, int32_t capacity, vd_frame *out, vd_error *error
);

#ifdef __cplusplus
#define VD_ASSERT_SIZE(type, size) static_assert(sizeof(type) == size, #type " layout is shared with Odin")
#else
#define VD_ASSERT_SIZE(type, size) _Static_assert(sizeof(type) == size, #type " layout is shared with Odin")
#endif
VD_ASSERT_SIZE(vd_heap_stats, 40);
VD_ASSERT_SIZE(vd_source, 24);
VD_ASSERT_SIZE(vd_video_info, 200);
VD_ASSERT_SIZE(vd_audio_info, 80);
VD_ASSERT_SIZE(vd_packet, 48);
VD_ASSERT_SIZE(vd_frame, 16);
#undef VD_ASSERT_SIZE

#ifdef __cplusplus
}
#endif
