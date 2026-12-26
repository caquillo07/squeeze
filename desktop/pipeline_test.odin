package main

import "core:hash"
import vmem "core:mem/virtual"
import "core:slice"
import "core:testing"
import "core:time"
import sdl "ext:odin-sdl3"

// Runs the loader and the playback threads on a real file, without a window or an audio
// device: the test takes the pictures and asks for the sound itself. Try another file with
//
//	just test-player ~/Movies/clip.mp4

TEST_MEDIA :: #config(SQUEEZE_TEST_MEDIA, "core/vd/tests/media/bars_bframes_aac.mp4")
TEST_MEDIA_NO_B_FRAMES :: "core/vd/tests/media/red_aac_48k.mp4"

Test_Player :: struct {
	loader:    Clip_Loader,
	pipeline:  ^Pipeline,
	clip:      ^Clip,
	on_screen: ^Picture,
}

test_player_open :: proc(t: ^testing.T, p: ^Test_Player, path := TEST_MEDIA) -> bool {
	platform.clock_freq = f64(sdl.GetPerformanceFrequency())
	clip_loader_start(&p.loader, path)
	for clip_loader_state(&p.loader) == .Loading {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, error_text(&p.loader.error), "")
	if clip_loader_state(&p.loader) != .Ready {
		return false
	}
	context.allocator = vmem.arena_allocator(&p.loader.arena)
	p.clip = &p.loader.clip
	p.pipeline = new(Pipeline)
	media := p.loader.media
	p.loader.media = nil
	return testing.expect(t, pipeline_start(p.pipeline, p.clip, media, &p.loader.error))
}

test_player_close :: proc(p: ^Test_Player) {
	if p.pipeline != nil {
		pipeline_stop(p.pipeline)
	}
	clip_loader_stop(&p.loader)
}

// Waits for the picture that is due at a frame. Fails after two seconds.
test_player_wait :: proc(p: ^Test_Player, frame: int) -> bool {
	ticks := p.clip.frames[frame].pts
	for _ in 0 ..< 2000 {
		picture := pipeline_take_picture(p.pipeline, p.on_screen, ticks)
		if picture != nil {
			p.on_screen = picture
			return true
		}
		time.sleep(time.Millisecond)
	}
	return false
}

test_picture_hash :: proc(picture: ^Picture) -> u64 {
	return hash.fnv64a(slice.to_bytes(picture.pixels))
}

@(test)
test_clip_timeline :: proc(t: ^testing.T) {
	p := new(Test_Player)
	defer free(p)
	defer test_player_close(p)
	if !test_player_open(t, p) {
		return
	}
	clip := p.clip
	for frame, i in clip.frames {
		testing.expect(t, i == 0 || frame.pts >= clip.frames[i - 1].pts, "frames are in the order they are shown")
		testing.expect_value(t, clip_frame_at(clip, clip_frame_time(clip, i)), i)
		key := clip.keyframes[frame.gop]
		testing.expect(t, key <= i && i < clip_gop_end(clip, int(frame.gop)), "frames are inside their GOP")
	}
	testing.expect_value(t, clip_frame_at(clip, -1), 0)
	testing.expect_value(t, clip_frame_at(clip, 1e6), len(clip.frames) - 1)
}

// Steps through the clip once, then seeks to frames all over it: every one has to show
// exactly the same picture as before.
@(test)
test_seek_is_exact :: proc(t: ^testing.T) {
	p := new(Test_Player)
	defer free(p)
	defer test_player_close(p)
	if !test_player_open(t, p) {
		return
	}
	count := min(len(p.clip.frames), 300)
	hashes := make([]u64, count)
	defer delete(hashes)
	for &picture_hash, i in hashes {
		if !testing.expectf(t, test_player_wait(p, i), "stepping reached frame %d", i) {
			return
		}
		testing.expect_value(t, p.on_screen.pts, p.clip.frames[i].pts)
		testing.expect_value(t, p.on_screen.kind, p.clip.frames[i].kind)
		picture_hash = test_picture_hash(p.on_screen)
	}

	for i in 0 ..< 60 {
		// Visits frames in a scattered order, the same every time.
		frame := (i * 7919 + 13) % count
		pipeline_seek(p.pipeline, frame, clip_frame_time(p.clip, frame))
		if i % 5 == 0 {
			continue // the next seek interrupts this one
		}
		if !testing.expectf(t, test_player_wait(p, frame), "the seek to frame %d finished", frame) {
			return
		}
		testing.expect_value(t, p.on_screen.pts, p.clip.frames[frame].pts)
		testing.expectf(t, test_picture_hash(p.on_screen) == hashes[frame], "frame %d looks the same", frame)
	}
	testing.expect_value(t, pipeline_status(p.pipeline).counters.errors, 0)
}

// Plays two seconds with the test in the place of the screen and the audio device.
@(test)
test_playback_stays_in_sync :: proc(t: ^testing.T) {
	p := new(Test_Player)
	defer free(p)
	defer test_player_close(p)
	if !test_player_open(t, p) || !testing.expect(t, test_player_wait(p, 0)) {
		return
	}
	// Starts the clock without opening a device.
	has_sound := p.clip.has_sound
	p.clip.has_sound = false
	pipeline_set_gain(p.pipeline, 1)
	pipeline_play(p.pipeline, 0)
	p.clip.has_sound = has_sound

	seconds := min(2, clip_duration(p.clip))
	started_at := time_now()
	played: i64
	loud: f32
	for elapsed(started_at) < seconds {
		if has_sound && f64(played) / SoundRate < elapsed(started_at) {
			buffer: [512]Sound_Frame
			pipeline_fill_sound(p.pipeline, buffer[:], 0)
			played += len(buffer)
			for sample in buffer {
				loud = max(loud, abs(sample[0]))
			}
		}
		position := pipeline_status(p.pipeline).position
		wanted := p.clip.frames[clip_frame_at(p.clip, position)].pts
		picture := pipeline_take_picture(p.pipeline, p.on_screen, wanted)
		if picture != nil {
			p.on_screen = picture
			_ = pipeline_drift_ms(p.pipeline, picture)
		}
		time.sleep(time.Millisecond)
	}
	status := pipeline_status(p.pipeline)
	testing.expect(t, abs(status.position - seconds) < 0.03, "the clock keeps real time")
	testing.expect(t, abs(status.counters.max_drift_ms) < 50, "pictures are shown with their sound")
	due := clip_frame_at(p.clip, status.position) + 1
	testing.expect(
		t,
		abs(status.counters.shown + status.counters.dropped - due) <= 1,
		"every picture is accounted for",
	)
	if has_sound {
		testing.expect(t, status.counters.silent_frames < SoundRate / 20, "the sound has no gaps")
		testing.expect(t, loud > 0.01, "there is sound")
	}

	// The window is hidden: nobody takes pictures, yet playback moves on.
	time.sleep(500 * time.Millisecond)
	later := pipeline_status(p.pipeline)
	if p.clip.end - p.clip.start > 3 * p.clip.ticks_per_second {
		testing.expect(t, later.counters.dropped > status.counters.dropped, "a hidden window doesn't stop decoding")
	}
}

// What a plain read from the start of the file decodes to.
test_first_sound :: proc(t: ^testing.T, p: ^Test_Player, out: []Sound_Frame) {
	media: ^VD_Media
	decoder: ^VD_Decoder
	error: VD_Error
	defer vd_media_close(media)
	defer vd_decoder_close(decoder)
	testing.expect_value(t, vd_media_open(&p.loader.source, &media, &error), VD_Status.Ok)
	testing.expect_value(t, vd_decoder_open(media, .Audio, &decoder, &error), VD_Status.Ok)
	vd_media_select(media, false, true)

	samples: [SoundChunkCapacity]Sound_Frame
	filled := 0
	for filled < len(out) {
		sound: VD_Frame
		status := vd_decoder_receive_sound(decoder, raw_data(samples[:]), len(samples), &sound, &error)
		if status == .Ok {
			filled += copy(out[filled:], samples[:sound.samples])
			continue
		}
		packet: VD_Packet
		if status != .Needs_Packet || vd_media_read(media, &packet, &error) != .Ok {
			testing.expect(t, false, "the test clip has enough sound")
			return
		}
		_ = vd_decoder_send(decoder, &packet, &error)
		vd_packet_release(&packet)
	}
}

// The first sound of the file plays from its first sample, at first and after coming back.
@(test)
test_start_has_all_its_sound :: proc(t: ^testing.T) {
	for path in ([?]string{TEST_MEDIA_NO_B_FRAMES, "core/vd/tests/media/bars_bframes_aac.mp4"}) {
		p := new(Test_Player)
		defer free(p)
		defer test_player_close(p)
		if !test_player_open(t, p, path) {
			return
		}
		expected: [4096]Sound_Frame
		test_first_sound(t, p, expected[:])

		for frame in ([?]int{0, 30, 0}) {
			pipeline_seek(p.pipeline, frame, clip_frame_time(p.clip, frame))
			if !testing.expect(t, test_player_wait(p, frame)) {
				return
			}
			if frame != 0 {
				continue
			}
			pipeline_set_gain(p.pipeline, 1)
			has_sound := p.clip.has_sound
			p.clip.has_sound = false // so that no device opens
			pipeline_play(p.pipeline, 0)
			p.clip.has_sound = has_sound
			p.pipeline.gain = 1 // no fade in
			time.sleep(50 * time.Millisecond) // for the sound to be decoded

			played: [len(expected)]Sound_Frame
			pipeline_fill_sound(p.pipeline, played[:], 0)
			difference: f32
			for sample, i in played {
				difference = max(difference, abs(sample[0] - expected[i][0]))
			}
			testing.expectf(t, difference < 0.001, "%s: the sound differs by %f", path, difference)
		}
	}
}

// Changing the volume must not click, and must not move the clock.
@(test)
test_volume_ramps :: proc(t: ^testing.T) {
	platform.clock_freq = f64(sdl.GetPerformanceFrequency())
	p := new(Pipeline)
	defer free(p)
	p.sound_count = 2
	for &chunk, i in p.sound[:2] {
		chunk.start = i64(480 + i * SoundChunkCapacity) // 10 ms of silence first
		chunk.count = SoundChunkCapacity
		slice.fill(chunk.samples[:], Sound_Frame{1, 1})
	}
	clip: Clip // no sound, so that no device opens
	p.clip = &clip

	pipeline_set_gain(p, 1)
	pipeline_play(p, 0)
	last: f32 // playback fades in
	buffer: [480]Sound_Frame
	for gain in ([?]f32{1, 0, 0.25, 1}) {
		pipeline_set_gain(p, gain)
		for _ in 0 ..< 3 { 	// 30 ms
			pipeline_fill_sound(p, buffer[:], 0)
			for frame in buffer {
				testing.expect(t, abs(frame[0] - last) < 0.0011, "the volume moves in small steps")
				last = frame[0]
			}
		}
		testing.expect(t, abs(last - gain) < 0.0001, "the volume gets there")
	}
	testing.expect_value(t, p.sound_next, 12 * len(buffer))
	testing.expect_value(t, p.counters.silent_frames, 0)
}

@(test)
test_open_errors :: proc(t: ^testing.T) {
	loader := new(Clip_Loader)
	defer free(loader)
	clip_loader_start(loader, "core/vd/vd.h")
	defer clip_loader_stop(loader)
	for clip_loader_state(loader) == .Loading {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, clip_loader_state(loader), Loader_State.Failed)
	testing.expect(t, error_text(&loader.error) != "", "the user is told why")
}
