package main

import "core:math"
import "core:slice"

// FAKE DATA. Nothing in this file is measured or decoded. It invents a clip, its
// pictures and the state of a playback pipeline, so the player screen can be designed
// before Squeeze can open a file. Delete it when the decoder fills the structs in clip.odin.
//
// Everything is a pure function of the frame number and a hash, so a run is repeatable.

FakeFps :: 24000.0 / 1001.0
FakeFrames :: 1800 // 75 seconds
FakeMaxGop :: 48 // frames

PictureWidth :: 960
PictureHeight :: 540

// A shot. Cuts start a new GOP, like a real encoder's scene detection.
Fake_Scene :: struct {
	seconds:                       f32,
	detail:                        f32, // scales the packet sizes
	speed:                         f32, // pixels per second the nearest hills move
	sky_top, sky_bottom, sun:      [3]f32,
	hill_far, hill_mid, hill_near: [3]f32,
	sun_position:                  Vec2, // 0..1 of the picture
}

fake_scenes := [?]Fake_Scene {
	{ 	// dawn
		seconds      = 9,
		detail       = 1.0,
		speed        = 60,
		sky_top      = {58, 74, 122},
		sky_bottom   = {247, 178, 137},
		sun          = {255, 226, 178},
		hill_far     = {146, 122, 150},
		hill_mid     = {88, 80, 116},
		hill_near    = {38, 40, 66},
		sun_position = {0.68, 0.50},
	},
	{ 	// midday
		seconds      = 6,
		detail       = 1.6,
		speed        = 190,
		sky_top      = {64, 132, 214},
		sky_bottom   = {196, 226, 240},
		sun          = {255, 252, 232},
		hill_far     = {134, 172, 178},
		hill_mid     = {78, 134, 104},
		hill_near    = {34, 82, 58},
		sun_position = {0.24, 0.22},
	},
	{ 	// dusk
		seconds      = 8,
		detail       = 0.8,
		speed        = 40,
		sky_top      = {38, 28, 74},
		sky_bottom   = {236, 98, 86},
		sun          = {255, 190, 120},
		hill_far     = {128, 62, 98},
		hill_mid     = {74, 38, 78},
		hill_near    = {28, 18, 44},
		sun_position = {0.42, 0.56},
	},
	{ 	// night
		seconds      = 7,
		detail       = 0.45,
		speed        = 25,
		sky_top      = {8, 12, 30},
		sky_bottom   = {44, 66, 104},
		sun          = {226, 234, 255},
		hill_far     = {34, 50, 82},
		hill_mid     = {20, 30, 54},
		hill_near    = {8, 12, 24},
		sun_position = {0.76, 0.24},
	},
}

fake_clip_make :: proc() -> Clip {
	clip := Clip {
		name              = "fake_hills.mp4",
		video_codec       = "H.264 High @ L4.0",
		audio_codec       = "AAC-LC 48 kHz stereo",
		pixel_format      = "yuv420p 8-bit",
		color             = "BT.709 limited",
		width             = 1920,
		height            = 1080,
		fps               = FakeFps,
		ticks_per_second  = 24000,
		audio_peaks_per_s = 100,
	}
	TicksPerFrame :: 1001

	clip.frames = make([]Frame_Info, FakeFrames)
	keyframes := make([dynamic]int, 0, 128)

	// Pick each frame's kind in the order they are shown: I B B P B B P ...
	previous_scene := -1
	for i in 0 ..< FakeFrames {
		scene, _ := fake_scene_at(f64(i) / FakeFps)
		since_key := i - keyframes[len(keyframes) - 1] if len(keyframes) > 0 else 0
		if scene != previous_scene || since_key == FakeMaxGop {
			append(&keyframes, i)
			since_key = 0
			// Nothing after this GOP is available to a B frame, so it has to end on a P.
			if i > 0 && clip.frames[i - 1].kind == .B {
				clip.frames[i - 1].kind = .P
			}
		}
		previous_scene = scene

		kind := Frame_Kind.B
		if since_key == 0 {
			kind = .I
		} else if since_key % 3 == 0 || i == FakeFrames - 1 {
			kind = .P
		}
		clip.frames[i].kind = kind
		clip.frames[i].gop = u32(len(keyframes) - 1)
		clip.frames[i].pts = i64(i) * TicksPerFrame
	}
	clip.keyframes = keyframes[:]

	for &frame, i in clip.frames {
		scene, _ := fake_scene_at(f64(i) / FakeFps)
		bytes: f32
		switch frame.kind {
		case .I:
			bytes = 170_000
		case .P:
			bytes = 46_000
		case .B:
			bytes = 13_000
		}
		frame.size = u32(bytes * fake_scenes[scene].detail * (0.75 + 0.5 * fake_noise(i)))
	}

	// B frames are decoded after the later frame they refer to. Starting the decode clock
	// one frame early keeps every DTS at or before its PTS.
	decode_index := i64(-1)
	for i := 0; i < FakeFrames; {
		anchor := i
		for clip.frames[anchor].kind == .B {
			anchor += 1
		}
		clip.frames[anchor].dts = decode_index * TicksPerFrame
		decode_index += 1
		for b in i ..< anchor {
			clip.frames[b].dts = decode_index * TicksPerFrame
			decode_index += 1
		}
		i = anchor + 1
	}
	for frame in clip.frames {
		assert(frame.dts <= frame.pts, "a frame would be shown before it is decoded")
	}

	// Short bursts over a slow swell, roughly like speech over music.
	clip.audio_peaks = make([]f32, int(clip_duration(&clip) * clip.audio_peaks_per_s))
	for &peak, i in clip.audio_peaks {
		t := f32(i) / f32(clip.audio_peaks_per_s)
		swell := 0.35 + 0.2 * math.sin(t * 0.7)
		syllable := max(math.sin(t * 9 + 2 * math.sin(t * 1.3)), 0)
		speaking: f32 = 1 if fake_noise(int(t * 0.8) + 7000) > 0.3 else 0.15
		peak = clamp((swell * 0.4 + syllable * 0.6 * speaking) * (0.6 + 0.4 * fake_noise(i + 9000)), 0.02, 1)
	}
	return clip
}

// Which scene is on screen, and how long it has been.
fake_scene_at :: proc(seconds: f64) -> (scene: int, seconds_in: f32) {
	cycle: f32
	for s in fake_scenes {
		cycle += s.seconds
	}
	t := f32(math.mod(seconds, f64(cycle)))
	for s, i in fake_scenes {
		if t < s.seconds {
			return i, t
		}
		t -= s.seconds
	}
	return len(fake_scenes) - 1, t
}

// 0..1, always the same for the same n.
fake_noise :: proc(n: int) -> f32 {
	h := u32(n) * 0x9e3779b1
	h = (h ~ (h >> 15)) * 0x85ebca77
	h = (h ~ (h >> 13)) * 0xc2b2ae3d
	h = h ~ (h >> 16)
	return f32(h) / f32(max(u32))
}

// ── Pipeline ────────────────────────────────

// Stands in for the demux thread, the decode thread and the audio clock.
Fake_Pipeline :: struct {
	sample:        Pipeline_Sample,
	demux_running: bool,
}

// Advances by one shown frame. A seek empties the queues, as a real one has to.
fake_pipeline_step :: proc(pipeline: ^Fake_Pipeline, clip: ^Clip, frame: int, seeked: bool) -> Pipeline_Sample {
	info := clip.frames[frame]
	s := &pipeline.sample
	if seeked {
		s.video_packets = 3
		s.audio_packets = 4
		s.pictures = 0
		s.drift_ms = 34
		pipeline.demux_running = true
	}

	// The demuxer reads in bursts: fill up, sleep until the queue is low, fill up again.
	if s.video_packets > VideoPacketCapacity - 4 {
		pipeline.demux_running = false
	} else if s.video_packets < 16 {
		pipeline.demux_running = true
	}
	if pipeline.demux_running {
		s.video_packets += 3 + 2 * fake_noise(frame + 100)
		s.audio_packets += 7 + 2 * fake_noise(frame + 200)
	}
	s.video_packets = math.round(clamp(s.video_packets - 1, 0, VideoPacketCapacity))
	s.audio_packets = math.round(clamp(s.audio_packets - 1.95, 0, AudioPacketCapacity))

	// Big frames take longer, and a slow one eats into the pictures decoded ahead.
	s.kind = info.kind
	s.decode_ms = 1.4 + f32(info.size) / 22_000 + 1.2 * fake_noise(frame + 300)
	if s.decode_ms > 8 {
		s.pictures -= 1
	} else {
		s.pictures += 1
	}
	s.pictures = clamp(s.pictures, 0, PictureCapacity)

	// Sync pulls the drift back toward zero; late pictures push it out.
	s.drift_ms = s.drift_ms * 0.93 + 5 * (fake_noise(frame + 400) - 0.5)
	if s.pictures == 0 {
		s.drift_ms += 5
	}
	return s^
}

// ── Pictures ────────────────────────────────

// Hills rolling past a sun, each layer slower the farther away it is. RGBA, one u32 per pixel.
fake_picture_draw :: proc(pixels: []u32, seconds: f64) {
	assert(len(pixels) == PictureWidth * PictureHeight)
	scene_index, t := fake_scene_at(seconds)
	scene := fake_scenes[scene_index]

	for y in 0 ..< PictureHeight {
		down := f32(y) / (PictureHeight * 0.75)
		color := pack_rgb(math.lerp(scene.sky_top, scene.sky_bottom, clamp(down, 0, 1)))
		slice.fill(pixels[y * PictureWidth:][:PictureWidth], color)
	}
	fake_sun_draw(pixels, scene, t)

	// Far to near, so nearer hills cover the ones behind.
	fake_hills_draw(pixels, scene.hill_far, 0.66, 34, 0.006, scene.speed * 0.15 * t)
	fake_hills_draw(pixels, scene.hill_mid, 0.76, 42, 0.009, scene.speed * 0.4 * t + 400)
	fake_hills_draw(pixels, scene.hill_near, 0.90, 48, 0.013, scene.speed * t + 900)
}

fake_sun_draw :: proc(pixels: []u32, scene: Fake_Scene, t: f32) {
	DiscRadius :: 30
	GlowRadius :: 120
	center := scene.sun_position * {PictureWidth, PictureHeight}
	center.y -= t * 3
	for y in max(int(center.y) - GlowRadius, 0) ..< min(int(center.y) + GlowRadius, PictureHeight) {
		for x in max(int(center.x) - GlowRadius, 0) ..< min(int(center.x) + GlowRadius, PictureWidth) {
			offset := Vec2{f32(x), f32(y)} - center
			distance := math.sqrt(offset.x * offset.x + offset.y * offset.y)
			if distance >= GlowRadius {
				continue
			}
			glow := 1 - distance / GlowRadius
			amount := max(glow * glow * 0.6, clamp(DiscRadius - distance, 0, 1))
			pixel := &pixels[y * PictureWidth + x]
			pixel^ = pack_rgb(math.lerp(unpack_rgb(pixel^), scene.sun, amount))
		}
	}
}

// A ridge line made of a few sines, filled to the bottom of the picture.
fake_hills_draw :: proc(pixels: []u32, color: [3]f32, base, height, frequency, scroll: f32) {
	ridge: [PictureWidth]f32
	top, bottom: f32 = PictureHeight, 0
	for x in 0 ..< PictureWidth {
		u := (f32(x) + scroll) * frequency
		wave := math.sin(u) + 0.5 * math.sin(u * 2.3 + 1) + 0.2 * math.sin(u * 6.1 + 2)
		ridge[x] = clamp(PictureHeight * base - height * wave, 0, PictureHeight)
		top = min(top, ridge[x])
		bottom = max(bottom, ridge[x])
	}
	for y in int(top) ..< PictureHeight {
		// Darker toward the bottom, which reads as haze lifting off the hills.
		shade := 1 - 0.45 * clamp((f32(y) - top) / (PictureHeight - top), 0, 1)
		packed := pack_rgb(color * shade)
		row := pixels[y * PictureWidth:][:PictureWidth]
		if f32(y) >= bottom {
			slice.fill(row, packed)
			continue
		}
		for &pixel, x in row {
			covered := f32(y + 1) - ridge[x]
			if covered >= 1 {
				pixel = packed
			} else if covered > 0 {
				// The ridge crosses this pixel; blend, or the skyline has stairs.
				pixel = pack_rgb(math.lerp(unpack_rgb(pixel), color * shade, covered))
			}
		}
	}
}

pack_rgb :: proc(color: [3]f32) -> u32 {
	return u32(color.r) | u32(color.g) << 8 | u32(color.b) << 16 | 0xff000000
}

unpack_rgb :: proc(pixel: u32) -> [3]f32 {
	return {f32(pixel & 255), f32(pixel >> 8 & 255), f32(pixel >> 16 & 255)}
}
