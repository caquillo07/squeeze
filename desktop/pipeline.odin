package main

import "base:runtime"
import "core:c"
import "core:math"
import "core:mem"
import "core:sync"
import "core:time"
import sdl "ext:odin-sdl3"
import tracy "ext:odin-tracy"

// Plays a clip: three threads and the system's audio callback, with a queue between each.
//
//	            ┌─ video packets ─► video thread ─ pictures ─► main thread, on screen
//	demux thread┤
//	            └─ audio packets ─► audio thread ── sound ───► audio callback, speakers
//
// Every queue is bounded, so a thread that gets ahead waits for the one after it, and all
// of them sleep while the player is paused.
//
// One lock guards everything shared, and one condition says that something changed. They
// are held only to move things in and out of the queues: reading, decoding, converting
// and uploading all happen outside.
//
// A seek bumps `generation` and empties the queues. Each thread notices that its own copy
// is old, drops what it was doing and starts over from there.

// Fits what one stream can run ahead of the other in the file: about a second, at up to
// 240 frames per second.
PacketRingSize :: 256

Packet_Queue :: struct {
	packets: [PacketRingSize]VD_Packet, // ring; one without data marks the end of the stream
	first:   int,
	count:   int,
}

Picture :: struct {
	pixels:    []u32, // RGBA, clip.width × clip.height
	scopes:    Scopes,
	pts:       i64,
	kind:      Frame_Kind,
	decode_ms: f32,
	in_use:    bool, // being filled, queued, or on screen
}

SoundRingSize :: 32 // chunks; over half a second
SoundChunkCapacity :: 4096 // sample frames

// What one packet decodes to, usually 1024 sample frames. Longer ones take several chunks.
Sound_Chunk :: struct {
	start:   i64, // position on the clip's time, in samples at SoundRate
	count:   int,
	samples: [SoundChunkCapacity]Sound_Frame,
}

// Where playback is. Runs on the system clock from the last time it was set. While there is
// sound, the audio callback keeps pulling it to what the speakers play.
Clock :: struct {
	running:  bool,
	position: f64, // seconds, at time `at`
	at:       u64, // time_now()
}

clock_read :: proc(clock: Clock, now: u64) -> f64 {
	if !clock.running || now < clock.at {
		return clock.position
	}
	return clock.position + elapsed_from(clock.at, now)
}

Pipeline :: struct {
	clip:              ^Clip,
	media:             ^VD_Media, // the demux thread's
	video_decoder:     ^VD_Decoder, // the video thread's
	audio_decoder:     ^VD_Decoder, // the audio thread's; nil without sound
	audio_ticks_per_s: i64,
	threads:           [3]^sdl.Thread,
	audio_stream:      ^sdl.AudioStream, // the main thread's; nil while the device is closed
	audio_failed:      bool, // the main thread's; the device didn't open last time

	// Shared from here on: hold the lock.
	lock:              sync.Mutex,
	changed:           sync.Cond,
	quitting:          bool,
	generation:        u32, // one more with every seek
	seek_key:          i64, // pts of the keyframe to read from
	seek_target:       i64, // pts of the first picture to show
	seeking:           bool, // the first picture since the seek has not been shown yet
	video_packets:     Packet_Queue,
	audio_packets:     Packet_Queue,
	all_read:          bool, // the demux thread reached the end of the file
	picture_pool:      [PictureCapacity + 2]Picture, // the queue, one being filled, one on screen
	pictures:          [PictureCapacity]^Picture, // decoded, in the order they are shown
	picture_count:     int,
	sound:             [SoundRingSize]Sound_Chunk, // ring
	sound_first:       int,
	sound_count:       int,
	sound_ended:       bool, // the last sound of the clip is in the ring or played
	sound_next:        i64, // position of the next sample to hand to the device
	gain:              f32, // of the last sample handed over; moves to gain_wanted, see VolumeRamp
	gain_wanted:       f32,
	clock:             Clock,
	// What the speakers played last, for the drift. Without sound this never runs.
	heard:             Clock,
	counters:          Pipeline_Counters,
	error:             VD_Error, // the newest one, when counters.errors is not zero
}

// Seconds from silence to full volume. A gain that jumps is heard as a click.
VolumeRamp :: 0.02

// Whole-clip totals.
Pipeline_Counters :: struct {
	shown:         int, // pictures put on screen
	dropped:       int, // pictures decoded too late to be shown
	errors:        int, // damaged packets
	silent_frames: int, // samples of silence played because sound was late
	max_drift_ms:  f32, // furthest apart picture and sound got while playing, either way
}

// Starts paused at the first frame. p must be zeroed and stay where it is in memory until
// pipeline_stop, which is needed even when this fails. Takes over media, and allocates the
// pictures from context.allocator.
pipeline_start :: proc(p: ^Pipeline, clip: ^Clip, media: ^VD_Media, error: ^VD_Error) -> bool {
	p.clip = clip
	p.media = media
	if vd_decoder_open(media, .Video, &p.video_decoder, error) != .Ok {
		return false
	}
	if clip.has_sound {
		audio: VD_Audio_Info
		vd_media_audio_info(media, &audio)
		p.audio_ticks_per_s = audio.ticks_per_second
		if vd_decoder_open(media, .Audio, &p.audio_decoder, error) != .Ok {
			return false
		}
	}
	vd_media_select(media, true, clip.has_sound)
	for &picture in p.picture_pool {
		picture.pixels = make([]u32, clip.width * clip.height)
		picture.scopes.waveform = make([]u32, WaveformWidth * WaveformHeight)
	}
	pipeline_seek(p, 0, 0)

	p.threads[0] = sdl.CreateThread(demux_thread, "demux", p)
	p.threads[1] = sdl.CreateThread(video_thread, "video decode", p)
	if clip.has_sound {
		p.threads[2] = sdl.CreateThread(audio_thread, "audio decode", p)
	}
	if p.threads[0] == nil || p.threads[1] == nil || (clip.has_sound && p.threads[2] == nil) {
		log_sdl_fatal("Failed to start the playback threads")
	}
	return true
}

pipeline_stop :: proc(p: ^Pipeline) {
	pipeline_close_audio(p)
	{
		sync.mutex_guard(&p.lock)
		p.quitting = true
		sync.cond_broadcast(&p.changed)
	}
	for thread in p.threads {
		sdl.WaitThread(thread, nil) // nil is fine
	}
	packets_clear(&p.video_packets)
	packets_clear(&p.audio_packets)
	vd_decoder_close(p.video_decoder)
	vd_decoder_close(p.audio_decoder)
	vd_media_close(p.media)
}

// ── Main thread ─────────────────────────────

// Starts over at a frame, paused. seconds is where the clock goes; it can be anywhere
// within the frame.
pipeline_seek :: proc(p: ^Pipeline, frame: int, seconds: f64) {
	target := p.clip.frames[frame]
	key := p.clip.frames[p.clip.keyframes[target.gop]]

	sync.mutex_guard(&p.lock)
	p.generation += 1
	p.seek_key = key.pts
	p.seek_target = target.pts
	p.seeking = true
	packets_clear(&p.video_packets)
	packets_clear(&p.audio_packets)
	for picture in p.pictures[:p.picture_count] {
		picture.in_use = false
	}
	p.picture_count = 0
	p.all_read = false
	p.sound_count = 0
	p.sound_ended = false
	p.sound_next = i64(seconds * SoundRate)
	p.clock = {
		position = seconds,
	}
	p.heard = {}
	sync.cond_broadcast(&p.changed)
}

// Starts the clock at a position. It has to be close to the picture on screen; anywhere
// else takes a seek first.
pipeline_play :: proc(p: ^Pipeline, seconds: f64) {
	if p.clip.has_sound {
		pipeline_open_audio(p)
	}
	sync.mutex_guard(&p.lock)
	p.clock = {
		running  = true,
		position = seconds,
		at       = time_now(),
	}
	p.sound_next = i64(seconds * SoundRate)
	p.gain = 0 // fade in, since this can start in the middle of a loud sound
	sync.cond_broadcast(&p.changed)
}

// 0 is silence, 1 leaves the sound as it is. A new pipeline is silent until this is called.
pipeline_set_gain :: proc(p: ^Pipeline, gain: f32) {
	sync.mutex_guard(&p.lock)
	p.gain_wanted = gain
}

pipeline_pause :: proc(p: ^Pipeline) {
	sync.mutex_guard(&p.lock)
	p.clock = {
		position = clock_read(p.clock, time_now()),
	}
	p.heard = {}
}

// What the main thread needs to know for one frame, read in one go.
Pipeline_Status :: struct {
	position:      f64, // the clock, seconds
	running:       bool,
	seeking:       bool,
	all_read:      bool,
	video_packets: int,
	audio_packets: int,
	pictures:      int,
	counters:      Pipeline_Counters,
	error:         VD_Error, // the newest one, when counters.errors is not zero
}

pipeline_status :: proc(p: ^Pipeline) -> Pipeline_Status {
	sync.mutex_guard(&p.lock)
	return {
		position = clock_read(p.clock, time_now()),
		running = p.clock.running,
		seeking = p.seeking,
		all_read = p.all_read,
		video_packets = p.video_packets.count,
		audio_packets = p.audio_packets.count,
		pictures = p.picture_count,
		counters = p.counters,
		error = p.error,
	}
}

// Takes the newest picture that is due by ticks and gives back the one on screen, or
// returns nil when nothing newer is due. The first picture after a seek is always due:
// it is the closest one there is.
pipeline_take_picture :: proc(p: ^Pipeline, on_screen: ^Picture, ticks: i64) -> ^Picture {
	sync.mutex_guard(&p.lock)
	taken: ^Picture
	for p.picture_count > 0 && (p.pictures[0].pts <= ticks || p.seeking) {
		if taken != nil {
			taken.in_use = false
			p.counters.dropped += 1 if p.clock.running else 0
		}
		taken = pictures_pop(p)
		p.seeking = false
	}
	if taken != nil {
		if on_screen != nil {
			on_screen.in_use = false
		}
		p.counters.shown += 1
		if !p.clock.running {
			// Stepping while paused: the clock and the sound follow the picture. Sound nobody
			// takes would fill its queue, and then the demux thread could not read on.
			p.clock.position = clip_time(p.clip, taken.pts)
			p.sound_next = i64(p.clock.position * SoundRate)
			for p.sound_count > 0 && sound_end(&p.sound[p.sound_first]) <= p.sound_next {
				sound_pop(p)
			}
		}
		sync.cond_broadcast(&p.changed)
	}
	return taken
}

// How late a picture that is being shown right now is, compared to its sound.
pipeline_drift_ms :: proc(p: ^Pipeline, picture: ^Picture) -> f32 {
	sync.mutex_guard(&p.lock)
	// Without sound the clock is all there is to be late for.
	reference := p.heard if p.heard.running else p.clock
	seconds := clock_read(reference, time_now()) - clip_time(p.clip, picture.pts)
	drift_ms := f32(seconds * 1000)
	if abs(drift_ms) > abs(p.counters.max_drift_ms) {
		p.counters.max_drift_ms = drift_ms
	}
	return drift_ms
}

// ── Demux thread ────────────────────────────

demux_thread :: proc "c" (data: rawptr) -> c.int {
	context = runtime.default_context()
	tracy.SetThreadName("demux")
	p := cast(^Pipeline)data
	generation: u32
	ended := false
	for {
		seek_key: i64
		seek := false
		{
			sync.mutex_guard(&p.lock)
			for !p.quitting && generation == p.generation && (ended || !demux_wants_packets(p)) {
				sync.cond_wait(&p.changed, &p.lock)
			}
			if p.quitting {
				return 0
			}
			if generation != p.generation {
				generation = p.generation
				seek_key = p.seek_key
				seek = true
			}
		}

		packet: VD_Packet
		error: VD_Error
		status := VD_Status.Ok
		if seek {
			if seek_key == p.clip.frames[p.clip.keyframes[0]].pts {
				status = vd_media_rewind(p.media, &error)
			} else {
				status = vd_media_seek(p.media, seek_key, &error)
			}
			ended = false
		}
		if status == .Ok {
			status = vd_media_read(p.media, &packet, &error)
		}

		sync.mutex_guard(&p.lock)
		if generation != p.generation {
			// A new seek came in while reading.
			vd_packet_release(&packet)
			continue
		}
		if status == .Ok {
			packets_push(&p.video_packets if packet.stream == .Video else &p.audio_packets, packet)
		} else {
			// The rest of the file can't be read, so what came before is all there is.
			if status == .Error {
				pipeline_count_error(p, error)
			}
			ended = true
			p.all_read = true
			packets_push(&p.video_packets, {})
			packets_push(&p.audio_packets, {})
		}
		sync.cond_broadcast(&p.changed)
	}
}

// Reads on while either stream is short, so one that is stored far behind the other
// never runs dry waiting for it. Leaves room for the end mark.
demux_wants_packets :: proc(p: ^Pipeline) -> bool {
	if p.video_packets.count >= PacketRingSize - 1 || p.audio_packets.count >= PacketRingSize - 1 {
		return false
	}
	if p.video_packets.count < VideoPacketCapacity {
		return true
	}
	return p.clip.has_sound && p.audio_packets.count < AudioPacketCapacity
}

// ── Video thread ────────────────────────────

video_thread :: proc "c" (data: rawptr) -> c.int {
	context = runtime.default_context()
	tracy.SetThreadName("video decode")
	p := cast(^Pipeline)data
	generation: u32
	seek_target: i64
	decode_ticks: u64 // spent on the next picture so far
	last_kept_at: u64
	for {
		frame: VD_Frame
		error: VD_Error
		started_at := time_now()
		status := vd_decoder_receive_picture(p.video_decoder, &frame, &error)
		decode_ticks += time_now() - started_at

		if status == .Needs_Packet || status == .End {
			packet, wait := pipeline_take_packet(p, &p.video_packets, generation)
			switch wait {
			case .Quit:
				return 0
			case .Seek:
				vd_decoder_flush(p.video_decoder)
				generation, seek_target = pipeline_read_seek(p)
				decode_ticks = 0
			case .Ready:
				started_at = time_now()
				if vd_decoder_send(p.video_decoder, &packet if packet.data != nil else nil, &error) == .Error {
					pipeline_report_error(p, error)
				}
				vd_packet_release(&packet)
				decode_ticks += time_now() - started_at
			}
			continue
		}
		if status == .Error {
			pipeline_report_error(p, error)
			continue
		}
		if frame.pts < seek_target {
			// Between the keyframe and the picture the user asked for.
			decode_ticks = 0
			continue
		}

		// When decoding can't keep up, don't spend time on pictures whose moment has passed.
		// Keep a few every second, or the screen would freeze until it catches up.
		if pipeline_is_late(p, frame.pts) && elapsed(last_kept_at) < 0.1 {
			sync.mutex_guard(&p.lock)
			p.counters.dropped += 1
			decode_ticks = 0
			continue
		}

		picture, wait := pipeline_take_empty_picture(p, generation)
		if wait != .Ready {
			continue // the next wait for a packet sees the same thing and handles it
		}
		started_at = time_now()
		status = vd_decoder_copy_picture(p.video_decoder, raw_data(picture.pixels), len(picture.pixels), &error)
		if status == .Error {
			pipeline_report_error(p, error)
			sync.mutex_guard(&p.lock)
			picture.in_use = false
			continue
		}
		decode_ticks += time_now() - started_at
		picture.pts = frame.pts
		picture.kind = frame.kind
		picture.decode_ms = f32(ticks_to_ms(decode_ticks))
		decode_ticks = 0
		last_kept_at = time_now()
		{
			trace_scope("scopes")
			scopes_measure(&picture.scopes, picture.pixels, p.clip.width, p.clip.height)
		}
		pipeline_push_picture(p, picture, generation)
	}
}

pipeline_is_late :: proc(p: ^Pipeline, pts: i64) -> bool {
	sync.mutex_guard(&p.lock)
	frame := clip_frame_at_ticks(p.clip, pts)
	return p.clock.running && clip_frame_end_time(p.clip, frame) < clock_read(p.clock, time_now())
}

// Waits for room in the queue. It normally comes from the main thread showing a picture.
// But that one sleeps while the window is hidden, and the sound goes on, so a picture the
// clock has passed also makes room.
pipeline_take_empty_picture :: proc(p: ^Pipeline, generation: u32) -> (picture: ^Picture, result: Wait_Result) {
	sync.mutex_guard(&p.lock)
	for {
		if p.quitting {
			return nil, .Quit
		}
		if generation != p.generation {
			return nil, .Seek
		}
		if p.picture_count < PictureCapacity {
			for &candidate in p.picture_pool {
				if !candidate.in_use {
					candidate.in_use = true
					return &candidate, .Ready
				}
			}
			panic("The picture pool is two larger than the queue, so one is always free")
		}
		if !p.clock.running {
			sync.cond_wait(&p.changed, &p.lock)
			continue
		}
		// The first picture is over when the second is due.
		remaining := clip_time(p.clip, p.pictures[1].pts) - clock_read(p.clock, time_now())
		// The main thread gets a head start, so it is the one to show it while it can.
		HeadStart :: 0.05
		if remaining < -HeadStart {
			pictures_pop(p).in_use = false
			p.counters.dropped += 1
			continue
		}
		wait_seconds(p, remaining + HeadStart)
	}
}

pipeline_push_picture :: proc(p: ^Pipeline, picture: ^Picture, generation: u32) {
	sync.mutex_guard(&p.lock)
	if generation != p.generation {
		picture.in_use = false
		return
	}
	p.pictures[p.picture_count] = picture
	p.picture_count += 1
	sync.cond_broadcast(&p.changed)
	if !p.clock.running {
		// The main thread is asleep, or waiting for the first picture after a seek.
		wake_main_loop()
	}
}

// ── Audio thread ────────────────────────────

audio_thread :: proc "c" (data: rawptr) -> c.int {
	context = runtime.default_context()
	tracy.SetThreadName("audio decode")
	p := cast(^Pipeline)data
	generation: u32
	previous_end: Maybe(i64) // where the sound decoded so far ends; nil after a seek
	for {
		chunk, wait := pipeline_take_empty_sound(p, generation)
		sound: VD_Frame
		error: VD_Error
		status := VD_Status.Needs_Packet
		if wait == .Ready {
			status = vd_decoder_receive_sound(
				p.audio_decoder,
				raw_data(chunk.samples[:]),
				SoundChunkCapacity,
				&sound,
				&error,
			)
		}

		if status == .Needs_Packet || status == .End {
			if status == .End {
				sync.mutex_guard(&p.lock)
				p.sound_ended = generation == p.generation
			}
			packet, packet_wait := pipeline_take_packet(p, &p.audio_packets, generation)
			switch packet_wait {
			case .Quit:
				return 0
			case .Seek:
				vd_decoder_flush(p.audio_decoder)
				generation, _ = pipeline_read_seek(p)
				previous_end = nil
			case .Ready:
				if vd_decoder_send(p.audio_decoder, &packet if packet.data != nil else nil, &error) == .Error {
					pipeline_report_error(p, error)
				}
				vd_packet_release(&packet)
			}
			continue
		}
		if status == .Error {
			pipeline_report_error(p, error)
			continue
		}

		// Timestamps are rounded, so following each one would leave tiny gaps that click.
		// Sound that starts about where the last one ended follows it directly.
		Rounding :: SoundRate / 100
		chunk.start = sound_position(p.clip, p.audio_ticks_per_s, sound.pts)
		if end, has_end := previous_end.?; has_end && abs(chunk.start - end) < Rounding {
			chunk.start = end
		}
		chunk.count = int(sound.samples)
		previous_end = sound_end(chunk)

		sync.mutex_guard(&p.lock)
		if generation == p.generation && sound_end(chunk) > p.sound_next {
			p.sound_count += 1
		}
	}
}

// Waits for room in the ring and returns the chunk after the last one, still outside the
// ring. Sound the clock has passed makes room too, or playback would end up without sound
// for good when the device stops asking for a while.
pipeline_take_empty_sound :: proc(p: ^Pipeline, generation: u32) -> (chunk: ^Sound_Chunk, result: Wait_Result) {
	sync.mutex_guard(&p.lock)
	for {
		if p.quitting {
			return nil, .Quit
		}
		if generation != p.generation {
			return nil, .Seek
		}
		if p.sound_count < SoundRingSize {
			return &p.sound[(p.sound_first + p.sound_count) % SoundRingSize], .Ready
		}
		if !p.clock.running {
			sync.cond_wait(&p.changed, &p.lock)
			continue
		}
		over := f64(sound_end(&p.sound[p.sound_first])) / SoundRate
		remaining := over - clock_read(p.clock, time_now())
		// The device asks for sound ahead of the clock. This late, it isn't asking.
		HeadStart :: 0.25
		if remaining < -HeadStart {
			sound_pop(p)
			continue
		}
		wait_seconds(p, remaining + HeadStart)
	}
}

// ── Audio callback ──────────────────────────

pipeline_open_audio :: proc(p: ^Pipeline) {
	if p.audio_stream != nil {
		return
	}
	spec := sdl.AudioSpec {
		format   = .F32,
		channels = len(Sound_Frame),
		freq     = SoundRate,
	}
	p.audio_stream = sdl.OpenAudioDeviceStream(sdl.AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, audio_callback, p)
	p.audio_failed = p.audio_stream == nil
	if p.audio_stream == nil {
		// Plays on without sound; the clock doesn't need the device.
		log_sdl_warn("no sound: failed to open the audio device")
		return
	}
	if !sdl.ResumeAudioStreamDevice(p.audio_stream) {
		p.audio_failed = true
		log_sdl_warn("no sound: failed to start the audio device")
	}
}

// Returns once the callback is no longer running.
pipeline_close_audio :: proc(p: ^Pipeline) {
	if p.audio_stream != nil {
		sdl.DestroyAudioStream(p.audio_stream)
		p.audio_stream = nil
	}
}

// The system asks for sound a few hundredths of a second before it plays. Runs on its
// thread, where being late is heard: no allocating, no logging, no waiting for work. The
// lock is fine, since nobody holds it for longer than a few copies.
audio_callback :: proc "c" (userdata: rawptr, stream: ^sdl.AudioStream, additional, total: c.int) {
	context = runtime.default_context()
	p := cast(^Pipeline)userdata

	// SDL keeps two buffers queued while it asks for the next one, so that is how long
	// what we hand over now takes to be heard. Headphones add a delay it doesn't report.
	device_spec: sdl.AudioSpec
	device_frames: c.int
	latency: f64
	if sdl.GetAudioDeviceFormat(sdl.GetAudioStreamDevice(stream), &device_spec, &device_frames) {
		latency = 2 * f64(device_frames) / f64(device_spec.freq)
	}

	buffer: [1024]Sound_Frame
	remaining := int(additional) / size_of(Sound_Frame)
	for remaining > 0 {
		count := min(remaining, len(buffer))
		pipeline_fill_sound(p, buffer[:count], latency)
		_ = sdl.PutAudioStreamData(stream, &buffer, c.int(count * size_of(Sound_Frame)))
		remaining -= count
		latency += f64(count) / SoundRate
	}
}

// Copies the next sound to play, with silence wherever there is none, and moves the clock
// to what is being heard.
pipeline_fill_sound :: proc(p: ^Pipeline, out: []Sound_Frame, latency: f64) {
	mem.zero_slice(out)
	sync.mutex_guard(&p.lock)
	if !p.clock.running {
		return
	}
	start := p.sound_next
	end := start + i64(len(out))
	filled := start
	for p.sound_count > 0 {
		chunk := &p.sound[p.sound_first]
		chunk_end := sound_end(chunk)
		from := max(chunk.start, start)
		to := min(chunk_end, end)
		if from < to {
			copy(out[from - start:to - start], chunk.samples[from - chunk.start:to - chunk.start])
			filled = to
		}
		if chunk_end > end {
			break
		}
		sound_pop(p)
	}
	if filled < end && p.sound_count == 0 && !p.sound_ended {
		p.counters.silent_frames += int(end - filled)
	}
	p.sound_next = end

	// Done here and not on the queued sound, so a change is heard with the next buffer.
	step := f32(1 / (VolumeRamp * SoundRate))
	for &frame in out {
		if p.gain == 0 && frame == {} {
			continue // the fade in waits for the sound to start
		}
		p.gain += clamp(p.gain_wanted - p.gain, -step, step)
		frame *= p.gain
	}

	// The callback comes at uneven moments, so follow it gently: a jumpy clock makes
	// frames show too long or too short. A real difference is corrected at once, and so is
	// the first one, when the device has only just started.
	Jump :: 0.05
	now := time_now()
	heard := f64(start) / SoundRate - latency
	first := !p.heard.running
	p.heard = {
		running  = true,
		position = heard,
		at       = now,
	}
	position := clock_read(p.clock, now)
	correction := heard - position
	if !first && abs(correction) < Jump {
		correction *= 0.1
	}
	p.clock.position = position + correction
	p.clock.at = now
}

// ── Queues ──────────────────────────────────

Wait_Result :: enum {
	Ready,
	Seek, // the generation changed
	Quit,
}

// Waits for the next packet of a stream. The caller releases it. One without data means
// the stream is over.
pipeline_take_packet :: proc(
	p: ^Pipeline,
	queue: ^Packet_Queue,
	generation: u32,
) -> (
	packet: VD_Packet,
	result: Wait_Result,
) {
	sync.mutex_guard(&p.lock)
	for {
		if p.quitting {
			return {}, .Quit
		}
		if generation != p.generation {
			return {}, .Seek
		}
		if queue.count > 0 {
			packet = queue.packets[queue.first]
			queue.first = (queue.first + 1) % PacketRingSize
			queue.count -= 1
			sync.cond_broadcast(&p.changed)
			return packet, .Ready
		}
		sync.cond_wait(&p.changed, &p.lock)
	}
}

pipeline_read_seek :: proc(p: ^Pipeline) -> (generation: u32, target: i64) {
	sync.mutex_guard(&p.lock)
	return p.generation, p.seek_target
}

pipeline_report_error :: proc(p: ^Pipeline, error: VD_Error) {
	sync.mutex_guard(&p.lock)
	pipeline_count_error(p, error)
}

// The rest expects the caller to hold the lock.

pipeline_count_error :: proc(p: ^Pipeline, error: VD_Error) {
	p.counters.errors += 1
	p.error = error
}

wait_seconds :: proc(p: ^Pipeline, seconds: f64) {
	duration := time.Duration(math.ceil(max(seconds, 0) * f64(time.Second)))
	_ = sync.cond_wait_with_timeout(&p.changed, &p.lock, max(duration, time.Millisecond))
}

packets_push :: proc(queue: ^Packet_Queue, packet: VD_Packet) {
	assert(queue.count < PacketRingSize)
	queue.packets[(queue.first + queue.count) % PacketRingSize] = packet
	queue.count += 1
}

packets_clear :: proc(queue: ^Packet_Queue) {
	for i in 0 ..< queue.count {
		vd_packet_release(&queue.packets[(queue.first + i) % PacketRingSize])
	}
	queue.first = 0
	queue.count = 0
}

pictures_pop :: proc(p: ^Pipeline) -> ^Picture {
	picture := p.pictures[0]
	p.picture_count -= 1
	copy(p.pictures[:p.picture_count], p.pictures[1:])
	return picture
}

sound_end :: proc(chunk: ^Sound_Chunk) -> i64 {
	return chunk.start + i64(chunk.count)
}

sound_pop :: proc(p: ^Pipeline) {
	p.sound_first = (p.sound_first + 1) % SoundRingSize
	p.sound_count -= 1
	sync.cond_broadcast(&p.changed)
}
