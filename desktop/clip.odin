package main

// What the player screen knows about a video. These are the shapes a decoder will fill
// in; today fake_video.odin does.

Frame_Kind :: enum u8 {
	I, // decodes on its own; starts a GOP
	P, // needs an earlier frame
	B, // needs an earlier and a later frame
}

// One coded video frame, as the demuxer delivers it.
Frame_Info :: struct {
	pts:  i64, // when it is shown, in Clip.ticks_per_second
	dts:  i64, // when it is decoded, same unit
	size: u32, // bytes
	kind: Frame_Kind,
	gop:  u32, // number of the GOP it belongs to
}

Clip :: struct {
	name:              string,
	video_codec:       string,
	audio_codec:       string,
	pixel_format:      string,
	color:             string,
	width, height:     int,
	fps:               f64,
	ticks_per_second:  i64,
	// In the order they are shown, so the index is the frame number.
	frames:            []Frame_Info,
	// First frame of each GOP.
	keyframes:         []int,
	// Loudest sample of each slice of audio, 0..1.
	audio_peaks:       []f32,
	audio_peaks_per_s: f64,
}

clip_duration :: proc(clip: ^Clip) -> f64 {
	return f64(len(clip.frames)) / clip.fps
}

// Seconds from the start of the clip to when the frame is shown.
clip_frame_time :: proc(clip: ^Clip, frame: int) -> f64 {
	return f64(frame) / clip.fps
}

clip_frame_at :: proc(clip: ^Clip, seconds: f64) -> int {
	// A frame time that went through floating point must not land on the frame before.
	Epsilon :: 1e-6
	return clamp(int(seconds * clip.fps + Epsilon), 0, len(clip.frames) - 1)
}

clip_gop_end :: proc(clip: ^Clip, gop: int) -> int {
	if gop + 1 < len(clip.keyframes) {
		return clip.keyframes[gop + 1]
	}
	return len(clip.frames)
}

ticks_to_seconds :: proc(clip: ^Clip, ticks: i64) -> f64 {
	return f64(ticks) / f64(clip.ticks_per_second)
}

// ── Playback pipeline ───────────────────────

VideoPacketCapacity :: 48
AudioPacketCapacity :: 64
PictureCapacity :: 4

// The state of the playback pipeline when a frame was shown.
Pipeline_Sample :: struct {
	kind:          Frame_Kind,
	video_packets: f32, // waiting to be decoded
	audio_packets: f32,
	pictures:      f32, // decoded, waiting to be shown
	decode_ms:     f32, // time spent decoding this frame
	drift_ms:      f32, // video clock minus audio clock; positive means video is late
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
