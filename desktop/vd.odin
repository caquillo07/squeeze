package main

import "core:c"

// core/vd/vd.h in Odin. The rules for threads, time and ownership are in that header.
// Struct sizes are asserted on both sides, so the two can't drift apart unnoticed.

VD_Status :: enum c.int {
	Ok           = 0,
	End          = 1, // the stream is over
	Needs_Packet = 2, // the decoder has nothing ready
	Error        = 3,
}

VD_Error :: struct {
	message: [256]u8,
}

VD_Source :: struct {
	user: rawptr,
	read: proc "c" (user: rawptr, offset: i64, buffer: rawptr, length: i64) -> i64,
	size: i64,
}

VD_Stream :: enum c.int {
	Video = 0,
	Audio = 1,
}

VD_Video_Info :: struct {
	ticks_per_second:  i64,
	packet_count:      i64,
	frames_per_second: f64,
	pixel_aspect:      f64,
	width:             i32,
	height:            i32,
	rotation:          i32,
	codec:             [60]u8,
	pixel_format:      [32]u8,
	color:             [64]u8,
}

VD_Audio_Info :: struct {
	ticks_per_second: i64,
	track:            i32,
	track_count:      i32,
	present:          bool,
	decodable:        bool,
	codec:            [62]u8,
}

VD_Packet :: struct {
	pts:      i64,
	dts:      i64,
	duration: i64,
	data:     rawptr,
	size:     i32,
	stream:   VD_Stream,
	kind:     Frame_Kind,
	keyframe: bool,
	hidden:   bool,
}

VD_Frame :: struct {
	pts:     i64,
	kind:    Frame_Kind,
	samples: i32,
}

// Same sizes as in vd.h.
#assert(size_of(VD_Source) == 24)
#assert(size_of(VD_Video_Info) == 200)
#assert(size_of(VD_Audio_Info) == 80)
#assert(size_of(VD_Packet) == 48)
#assert(size_of(VD_Frame) == 16)

// Backend objects; only ever used through a pointer.
VD_Media :: struct {}
VD_Decoder :: struct {}

SoundRate :: 48000 // VD_SOUND_RATE
Sound_Frame :: [2]f32 // VD_SOUND_CHANNELS

foreign import vd "../build/desktop/libvd.a"

@(default_calling_convention = "c")
foreign vd {
	vd_hello :: proc() ---

	// Writes a NUL-terminated description into caller-owned storage; returns the full
	// length excluding the NUL (>= capacity means truncated).
	vd_backend_describe :: proc(buffer: [^]u8, capacity: c.size_t) -> c.size_t ---
	// Backend heap counters (vd_heap_stats, same layout as Heap_Stats). Returns false
	// for backends without a measured heap.
	vd_heap_stats_get :: proc(out: ^Heap_Stats) -> bool ---

	vd_media_open :: proc(source: ^VD_Source, out: ^^VD_Media, error: ^VD_Error) -> VD_Status ---
	vd_media_close :: proc(media: ^VD_Media) ---
	vd_media_video_info :: proc(media: ^VD_Media, out: ^VD_Video_Info) ---
	vd_media_audio_info :: proc(media: ^VD_Media, out: ^VD_Audio_Info) ---
	vd_media_select :: proc(media: ^VD_Media, video, audio: bool) ---
	vd_media_read :: proc(media: ^VD_Media, out: ^VD_Packet, error: ^VD_Error) -> VD_Status ---
	vd_packet_release :: proc(packet: ^VD_Packet) ---
	vd_media_seek :: proc(media: ^VD_Media, pts: i64, error: ^VD_Error) -> VD_Status ---
	vd_media_rewind :: proc(media: ^VD_Media, error: ^VD_Error) -> VD_Status ---

	vd_decoder_open :: proc(media: ^VD_Media, stream: VD_Stream, out: ^^VD_Decoder, error: ^VD_Error) -> VD_Status ---
	vd_decoder_close :: proc(decoder: ^VD_Decoder) ---
	vd_decoder_flush :: proc(decoder: ^VD_Decoder) ---
	vd_decoder_send :: proc(decoder: ^VD_Decoder, packet: ^VD_Packet, error: ^VD_Error) -> VD_Status ---
	vd_decoder_receive_picture :: proc(decoder: ^VD_Decoder, out: ^VD_Frame, error: ^VD_Error) -> VD_Status ---
	vd_decoder_copy_picture :: proc(decoder: ^VD_Decoder, pixels: [^]u32, capacity: c.size_t, error: ^VD_Error) -> VD_Status ---
	vd_decoder_receive_sound :: proc(decoder: ^VD_Decoder, samples: [^]Sound_Frame, capacity: i32, out: ^VD_Frame, error: ^VD_Error) -> VD_Status ---
}
