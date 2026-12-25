package main

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import vmem "core:mem/virtual"
import "core:os"
import filepath "core:path/filepath"
import "core:strings"
import sdl "ext:odin-sdl3"
import tracy "ext:odin-tracy"

// Fills a Clip from a file, on its own thread. It reads every video packet once, which is
// how the timeline knows all frames before the first one plays. That costs about as much
// as copying the file. Then, with the clip already playing, it decodes all the sound for
// the waveform.

Clip_Loader :: struct {
	path:      string,
	thread:    ^sdl.Thread,
	file:      ^os.File,
	source:    VD_Source,
	cancelled: bool, // atomic; makes every read of the file fail from then on
	progress:  int, // atomic; percent of the packets read
	state:     Loader_State, // atomic; the fields below may be read once it is not Loading

	// Ready
	clip:      Clip,
	media:     ^VD_Media, // for playback; the player takes it over
	// Failed
	error:     VD_Error,

	// Holds everything about the file. Only the loader's thread allocates from it while
	// Loading, and only the main thread after that.
	arena:     vmem.Arena,
}

Loader_State :: enum {
	Loading,
	Ready,
	Failed,
}

// The loader must stay where it is in memory until clip_loader_stop.
clip_loader_start :: proc(loader: ^Clip_Loader, path: string) {
	loader^ = {}
	if vmem.arena_init_growing(&loader.arena, 1024 * 1024) != nil {
		panic("Failed to init the clip arena")
	}
	loader.path = strings.clone(path, vmem.arena_allocator(&loader.arena))
	loader.thread = sdl.CreateThread(clip_loader_thread, "clip loader", loader)
	if loader.thread == nil {
		log_sdl_fatal("Failed to start the clip loader")
	}
}

// Waits for the thread and frees everything, the clip included. Nothing may be reading
// the file or the clip any more.
clip_loader_stop :: proc(loader: ^Clip_Loader) {
	intrinsics.atomic_store(&loader.cancelled, true)
	sdl.WaitThread(loader.thread, nil)
	vd_media_close(loader.media)
	if loader.file != nil {
		_ = os.close(loader.file)
	}
	vmem.arena_destroy(&loader.arena)
	loader^ = {}
}

clip_loader_state :: proc(loader: ^Clip_Loader) -> Loader_State {
	return intrinsics.atomic_load(&loader.state)
}

clip_loader_thread :: proc "c" (data: rawptr) -> i32 {
	context = runtime.default_context()
	tracy.SetThreadName("clip loader")
	loader := cast(^Clip_Loader)data
	context.allocator = vmem.arena_allocator(&loader.arena)
	defer runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)

	loaded := clip_load(loader)
	intrinsics.atomic_store(&loader.state, Loader_State.Ready if loaded else Loader_State.Failed)
	wake_main_loop()
	if loaded && loader.clip.has_sound {
		clip_measure_sound(loader)
	}
	return 0
}

// On failure loader.error says why.
clip_load :: proc(loader: ^Clip_Loader) -> bool {
	trace_scope("clip_load")
	file, open_error := os.open(loader.path)
	if open_error != nil {
		error_set(&loader.error, "Could not open %s: %v", loader.path, open_error)
		return false
	}
	loader.file = file
	size, size_error := os.file_size(file)
	if size_error != nil {
		error_set(&loader.error, "Could not read %s: %v", loader.path, size_error)
		return false
	}
	loader.source = {
		user = loader,
		read = file_source_read,
		size = size,
	}
	if vd_media_open(&loader.source, &loader.media, &loader.error) != .Ok {
		return false
	}

	video: VD_Video_Info
	audio: VD_Audio_Info
	vd_media_video_info(loader.media, &video)
	vd_media_audio_info(loader.media, &audio)
	clip := &loader.clip
	clip.name = filepath.base(loader.path)
	clip.video_codec = fmt.aprint(cstring(raw_data(video.codec[:])))
	clip.audio_codec = fmt.aprint(cstring(raw_data(audio.codec[:])))
	clip.pixel_format = fmt.aprint(cstring(raw_data(video.pixel_format[:])))
	clip.color = fmt.aprint(cstring(raw_data(video.color[:])))
	clip.width = int(video.width)
	clip.height = int(video.height)
	clip.rotation = int(video.rotation)
	clip.aspect = f32(f64(video.width) * video.pixel_aspect / f64(video.height))
	clip.ticks_per_second = video.ticks_per_second
	clip.has_sound = audio.decodable
	clip.sound_track = int(audio.track)
	clip.sound_tracks = int(audio.track_count)
	if audio.present && !audio.decodable {
		clip.sound_problem = fmt.aprintf("This build has no decoder for %s sound", clip.audio_codec)
	}

	if !clip_read_frames(loader, int(video.packet_count)) {
		return false
	}
	clip.fps = video.frames_per_second
	if clip.fps <= 0 {
		clip.fps = f64(len(clip.frames)) / max(clip_duration(clip), 0.001)
	}

	// A hundred slices a second is as fine as the timeline ever zooms. A long clip gets by
	// with fewer: it draws all of them at once when it is zoomed out.
	MaxPeaks :: 100_000
	clip.audio_peaks_per_s = min(100, MaxPeaks / clip_duration(clip))
	if clip.has_sound {
		clip.audio_peaks = make([]f32, int(clip_duration(clip) * clip.audio_peaks_per_s) + 1)
	}
	return true
}

// Reads all video packets and puts them in the order they are shown.
clip_read_frames :: proc(loader: ^Clip_Loader, expected: int) -> bool {
	clip := &loader.clip
	vd_media_select(loader.media, true, false)
	frames := make([dynamic]Frame_Info, 0, max(expected, 1024))
	clip.end = min(i64)
	last_percent := 0
	for {
		packet: VD_Packet
		status := vd_media_read(loader.media, &packet, &loader.error)
		if status == .End {
			break
		}
		if status == .Error {
			return false
		}
		vd_packet_release(&packet)
		if packet.hidden {
			clip.hidden_frames += 1
			continue
		}
		frame := Frame_Info {
			pts      = packet.pts,
			dts      = packet.dts,
			size     = u32(packet.size),
			kind     = packet.kind,
			keyframe = packet.keyframe,
		}
		clip.bytes += int(packet.size)
		clip.largest_frame = max(clip.largest_frame, frame.size)
		clip.end = max(clip.end, packet.pts + packet.duration)

		// Packets come in decode order, which is a few places off at most, so sliding each
		// one back to its place is all the sorting there is to do.
		append(&frames, frame)
		i := len(frames) - 1
		for i > 0 && frames[i - 1].pts > frame.pts {
			frames[i] = frames[i - 1]
			i -= 1
		}
		frames[i] = frame

		percent := min(len(frames) * 100 / max(expected, 1), 100)
		if percent != last_percent {
			last_percent = percent
			intrinsics.atomic_store(&loader.progress, percent)
			wake_main_loop()
		}
	}
	if len(frames) == 0 {
		error_set(&loader.error, "The video has no frames")
		return false
	}

	keyframes := make([dynamic]int, 0, 1024)
	for &frame, i in frames {
		if frame.keyframe || i == 0 {
			append(&keyframes, i)
		}
		frame.gop = u32(len(keyframes) - 1)
	}
	clip.frames = frames[:]
	clip.keyframes = keyframes[:]
	clip.start = clip.frames[0].pts
	// Without durations the last frame would end when it starts.
	clip.end = max(clip.end, clip.frames[len(clip.frames) - 1].pts + 1)
	return true
}

// Decodes all the sound, faster than it plays, and keeps the loudest sample of each slice.
// A failure here only ends the waveform early; playback reports its own errors.
clip_measure_sound :: proc(loader: ^Clip_Loader) {
	trace_scope("clip_measure_sound")
	clip := &loader.clip
	media: ^VD_Media
	decoder: ^VD_Decoder
	error: VD_Error
	defer vd_media_close(media)
	defer vd_decoder_close(decoder)
	if vd_media_open(&loader.source, &media, &error) != .Ok ||
	   vd_decoder_open(media, .Audio, &decoder, &error) != .Ok {
		return
	}
	vd_media_select(media, false, true)
	audio: VD_Audio_Info
	vd_media_audio_info(media, &audio)

	samples := make([]Sound_Frame, SoundChunkCapacity)
	slices_per_sample := clip.audio_peaks_per_s / SoundRate
	last_shown := 0
	for !intrinsics.atomic_load(&loader.cancelled) {
		sound: VD_Frame
		status := vd_decoder_receive_sound(decoder, raw_data(samples), i32(len(samples)), &sound, &error)
		if status == .End {
			break
		}
		if status == .Needs_Packet {
			packet: VD_Packet
			if vd_media_read(media, &packet, &error) == .Ok {
				_ = vd_decoder_send(decoder, &packet, &error)
				vd_packet_release(&packet)
			} else {
				_ = vd_decoder_send(decoder, nil, &error)
			}
			continue
		}
		if status == .Error {
			continue // a damaged packet; the next one may be fine
		}

		first := sound_position(clip, audio.ticks_per_second, sound.pts)
		slice := 0
		for sample, i in samples[:sound.samples] {
			position := first + i64(i)
			if position < 0 {
				continue
			}
			slice = int(f64(position) * slices_per_sample)
			if slice >= len(clip.audio_peaks) {
				break
			}
			peak := max(abs(sample[0]), abs(sample[1]))
			clip.audio_peaks[slice] = max(clip.audio_peaks[slice], min(peak, 1))
		}
		// The slice being filled can still grow, so it isn't ready yet.
		intrinsics.atomic_store(&clip.audio_peaks_ready, min(slice, len(clip.audio_peaks)))
		if slice - last_shown > len(clip.audio_peaks) / 50 {
			last_shown = slice
			wake_main_loop()
		}
	}
	intrinsics.atomic_store(&clip.audio_peaks_ready, len(clip.audio_peaks))
	wake_main_loop()
}

// Where a sound pts falls on the clip's time, in samples at SoundRate.
sound_position :: proc(clip: ^Clip, audio_ticks_per_second, pts: i64) -> i64 {
	seconds := f64(pts) / f64(audio_ticks_per_second) - f64(clip.start) / f64(clip.ticks_per_second)
	return i64(seconds * SoundRate + (0.5 if seconds >= 0 else -0.5))
}

// Reads a local file for VD. Any thread may call it: every read names its own offset.
file_source_read :: proc "c" (user: rawptr, offset: i64, buffer: rawptr, length: i64) -> i64 {
	context = runtime.default_context()
	loader := cast(^Clip_Loader)user
	if intrinsics.atomic_load(&loader.cancelled) {
		return -1
	}
	count, error := os.read_at(loader.file, (cast([^]u8)buffer)[:length], offset)
	if error != nil && error != .EOF {
		return -1
	}
	return i64(count)
}

error_set :: proc(error: ^VD_Error, format: string, args: ..any) {
	// Leaves room for the NUL.
	_ = fmt.bprintf(error.message[:len(error.message) - 1], format, ..args)
}

error_text :: proc(error: ^VD_Error) -> string {
	return string(cstring(raw_data(error.message[:])))
}
