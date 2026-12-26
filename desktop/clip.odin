package main

// What the player screen knows about a video. clip_loader.odin fills it in from a file.

// Values match vd_frame_kind.
Frame_Kind :: enum i32 {
	Unknown, // the packet is damaged, or of a type we don't know
	I, // decodes on its own
	P, // needs earlier frames
	B, // needs two references, usually an earlier and a later frame
}

// One coded video frame, as the file stores it.
Frame_Info :: struct {
	pts:      i64, // when it is shown, in Clip.ticks_per_second
	dts:      i64, // when it is decoded, same unit
	size:     u32, // bytes
	gop:      u32, // number of the GOP it belongs to
	kind:     Frame_Kind,
	keyframe: bool, // decoding can start here
}

Clip :: struct {
	name:              string,
	video_codec:       string,
	audio_codec:       string,
	pixel_format:      string,
	color:             string,
	width, height:     int, // of a decoded picture, upright
	rotation:          int, // clockwise degrees the picture was turned to get there
	aspect:            f32, // width over height as shown; pixels are not always square
	fps:               f64, // average; phones record at an uneven rate
	ticks_per_second:  i64,
	start, end:        i64, // ticks; the first frame's pts, and when the last one is over
	has_sound:         bool, // and we can decode it
	sound_problem:     string, // why the sound the file has can't be played; empty when it can
	sound_track:       int, // the one that plays, counting from 1
	sound_tracks:      int,
	bytes:             int, // all video packets together
	largest_frame:     u32, // bytes
	hidden_frames:     int, // packets the file says to decode but never show; not in frames
	// In the order they are shown, so the index is the frame number.
	frames:            []Frame_Info,
	// First frame of each GOP.
	keyframes:         []int,
	// Loudest sample of each slice of audio, 0..1. Measured in the background after the
	// clip is already playing: only the first audio_peaks_ready are filled in. Atomic.
	audio_peaks:       []f32,
	audio_peaks_per_s: f64,
	audio_peaks_ready: int,
}

// Seconds.
clip_duration :: proc(clip: ^Clip) -> f64 {
	return clip_time(clip, clip.end)
}

// A pts or dts in seconds, as other tools print it. Files don't have to start at zero.
ticks_to_seconds :: proc(clip: ^Clip, ticks: i64) -> f64 {
	return f64(ticks) / f64(clip.ticks_per_second)
}

// Seconds from the start of the clip to a pts or dts.
clip_time :: proc(clip: ^Clip, ticks: i64) -> f64 {
	return f64(ticks - clip.start) / f64(clip.ticks_per_second)
}

// Seconds from the start of the clip to when the frame is shown.
clip_frame_time :: proc(clip: ^Clip, frame: int) -> f64 {
	return clip_time(clip, clip.frames[frame].pts)
}

// When the frame makes way for the next one.
clip_frame_end_time :: proc(clip: ^Clip, frame: int) -> f64 {
	if frame + 1 < len(clip.frames) {
		return clip_frame_time(clip, frame + 1)
	}
	return clip_duration(clip)
}

// The frame on screen at a time.
clip_frame_at :: proc(clip: ^Clip, seconds: f64) -> int {
	// A frame time that went through floating point must not land on the frame before.
	Epsilon :: 1e-6
	return clip_frame_at_ticks(clip, clip.start + i64((seconds + Epsilon) * f64(clip.ticks_per_second)))
}

// The last frame with a pts at or before ticks; the first frame when there is none.
clip_frame_at_ticks :: proc(clip: ^Clip, ticks: i64) -> int {
	low, high := 0, len(clip.frames)
	for high - low > 1 {
		middle := (low + high) / 2
		if clip.frames[middle].pts <= ticks {
			low = middle
		} else {
			high = middle
		}
	}
	return low
}

clip_gop_end :: proc(clip: ^Clip, gop: int) -> int {
	if gop + 1 < len(clip.keyframes) {
		return clip.keyframes[gop + 1]
	}
	return len(clip.frames)
}

// ── Playback pipeline ───────────────────────

// How far ahead the pipeline tries to read. Packet queues can run over: packets of one
// stream keep coming while the other one still needs more.
VideoPacketCapacity :: 48
AudioPacketCapacity :: 64
PictureCapacity :: 4

// The state of the playback pipeline when a picture was put on screen.
Pipeline_Sample :: struct {
	kind:      Frame_Kind,
	decode_ms: f32, // time spent decoding and converting this picture
	drift_ms:  f32, // when it was shown minus when its sound was heard; positive is late
	playing:   bool, // drift means nothing for a picture the user stepped to
}

PipelineHistoryLength :: 240 // ten seconds at 24 fps

Pipeline_History :: struct {
	samples: [PipelineHistoryLength]Pipeline_Sample, // ring; next is the oldest once full
	next:    int,
	count:   int,
}

pipeline_history_push :: proc(history: ^Pipeline_History, sample: Pipeline_Sample) {
	history.samples[history.next] = sample
	history.next = (history.next + 1) % PipelineHistoryLength
	history.count = min(history.count + 1, PipelineHistoryLength)
}

// Age 0 is the newest sample; age must be below count.
pipeline_history_get :: proc(history: ^Pipeline_History, age: int) -> Pipeline_Sample {
	return history.samples[(history.next - 1 - age + 2 * PipelineHistoryLength) % PipelineHistoryLength]
}
