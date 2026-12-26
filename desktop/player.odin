package main

import "../core/ui"
import "core:fmt"
import vmem "core:mem/virtual"
import sdl "ext:odin-sdl3"

// The player: what is loaded, where playback is, and what the screen has open. Input
// and time change it here; player_screen.odin draws it.

Player :: struct {
	state:            Player_State,
	loader:           Clip_Loader, // owns the clip
	error:            string, // Failed: why

	// Ready
	clip:             ^Clip,
	pipeline:         ^Pipeline,
	status:           Pipeline_Status, // as of this frame
	history:          Pipeline_History,
	playing:          bool, // what the user asked for; the clock also stops during a seek
	position:         f64, // seconds
	seek_pending:     bool, // position was set by the user and the pipeline doesn't know yet
	scrubbing:        bool, // the user is holding the timeline or the seek bar
	close_audio_at:   f64, // App_Input.time; see AudioCloseDelay

	// The picture on screen. The renderer uploads it when it changed.
	picture:          ^Picture, // the pipeline's; nil until the first one is decoded
	picture_changed:  bool,
	frame:            int, // its number
	overlays:         Overlays,
	overlays_changed: bool,
	picture_texture:  Stream_Texture,
	picture_overlaid: ^sdl.GPUTexture, // picture_texture with the overlays; what the screen shows
	waveform_texture: Stream_Texture,

	// Kept from one file to the next
	volume:           f64, // 0 to 1, where the slider is
	muted:            bool,

	// Screen
	selected:         int, // frame pinned in the inspector, -1 for none
	inspector:        Panel,
	scopes_panel:     Panel,
	timeline:         Panel,
	view_start:       f64, // seconds at the left edge of the timeline
	view_seconds:     f64, // seconds the timeline shows
	view_position:    f64, // the position the timeline last made room for
	now:              f64, // App_Input.time of this frame
	copied:           ui.Id, // inspector row that was just copied
	copied_until:     f64, // App_Input.time at which the row stops saying so
}

Player_State :: enum {
	Empty,
	Loading,
	Ready,
	Failed,
}

Panel :: struct {
	size:   f32, // width or height when open
	open:   bool,
	scroll: ui.Scroll,
}

// A paused audio device still asks for silence about 50 times a second. Opening one takes
// long enough to notice, though, so only a pause that lasts gives it back.
AudioCloseDelay :: 2.0

VolumeStep :: 0.05 // one press of a volume key

player_init :: proc(p: ^Player) {
	p.selected = -1
	p.overlays.hud = true
	p.volume = 1
	p.inspector = {
		size = 250,
		open = true,
	}
	p.scopes_panel = {
		size = 270,
		open = true,
	}
	p.timeline = {
		size = 236,
		open = true,
	}
}

// Closes what is open and loads a file in the background. It starts playing when it is
// ready. p must stay where it is in memory until player_close.
player_open :: proc(p: ^Player, path: string) {
	player_close(p)
	clip_loader_start(&p.loader, path)
	p.state = .Loading
}

player_close :: proc(p: ^Player) {
	if p.state == .Empty {
		return
	}
	if p.pipeline != nil {
		pipeline_stop(p.pipeline)
	}
	if p.state == .Ready {
		stream_texture_destroy(p.picture_texture)
		stream_texture_destroy(p.waveform_texture)
		texture_destroy(p.picture_overlaid)
	}
	clip_loader_stop(&p.loader)
	// Keep how the user set up the screen.
	p^ = {
		overlays     = p.overlays,
		volume       = p.volume,
		muted        = p.muted,
		inspector    = p.inspector,
		scopes_panel = p.scopes_panel,
		timeline     = p.timeline,
		now          = p.now,
		selected     = -1,
	}
}

player_update :: proc(p: ^Player, input: ^App_Input) {
	p.now = input.time
	if is_key_pressed(input, .ToggleHud) {
		p.overlays.hud = !p.overlays.hud
	}
	if is_key_pressed(input, .ToggleInspector) {
		p.inspector.open = !p.inspector.open
	}
	if is_key_pressed(input, .ToggleScopes) {
		p.scopes_panel.open = !p.scopes_panel.open
	}
	if is_key_pressed(input, .ToggleTimeline) {
		p.timeline.open = !p.timeline.open
	}

	if p.state == .Loading {
		player_finish_loading(p)
	}
	if p.state != .Ready {
		return
	}
	if is_key_pressed(input, .ActionA) {
		player_toggle_playing(p)
	}
	if is_key_pressed(input, .StepBackward) {
		player_step(p, -1)
	}
	if is_key_pressed(input, .StepForward) {
		player_step(p, 1)
	}
	if p.clip.has_sound {
		if is_key_pressed(input, .VolumeUp) {
			player_set_volume(p, p.volume + VolumeStep)
		}
		if is_key_pressed(input, .VolumeDown) {
			player_set_volume(p, p.volume - VolumeStep)
		}
		if is_key_pressed(input, .ToggleMute) {
			player_toggle_mute(p)
		}
	}
	if is_key_pressed(input, .Cancel) {
		p.selected = -1
	}
	player_sync(p)
}

player_finish_loading :: proc(p: ^Player) {
	switch clip_loader_state(&p.loader) {
	case .Loading:
		return
	case .Failed:
		p.state = .Failed
		p.error = error_text(&p.loader.error)
		return
	case .Ready:
	}
	clip := &p.loader.clip
	if clip.width > MaxPictureSize || clip.height > MaxPictureSize {
		p.state = .Failed
		p.error = fmt.aprintf(
			"%d × %d pictures are too large for the GPU",
			clip.width,
			clip.height,
			allocator = vmem.arena_allocator(&p.loader.arena),
		)
		return
	}

	// Everything about the file lives and dies with the loader's arena.
	context.allocator = vmem.arena_allocator(&p.loader.arena)
	media := p.loader.media
	p.loader.media = nil
	p.pipeline = new(Pipeline)
	if !pipeline_start(p.pipeline, clip, media, &p.loader.error) {
		p.state = .Failed
		p.error = error_text(&p.loader.error)
		return
	}
	p.clip = clip
	p.picture_texture = stream_texture_create(u32(clip.width), u32(clip.height))
	p.waveform_texture = stream_texture_create(WaveformWidth, WaveformHeight)
	p.picture_overlaid = picture_target_create(platform.gpu_renderer.device, clip.width, clip.height)
	p.view_seconds = min(5, clip_duration(clip))
	p.playing = true
	p.state = .Ready
}

// Tells the pipeline what the user did, and takes over where it got to.
player_sync :: proc(p: ^Player) {
	p.status = pipeline_status(p.pipeline)
	pipeline_set_gain(p.pipeline, player_gain(p))

	// One seek at a time. While the user drags, positions come in faster than pictures; if
	// each one started over, none would ever finish and the picture would freeze.
	if p.seek_pending && !p.status.seeking {
		p.seek_pending = false
		// The next few pictures are already decoded, so stepping forward needs no seek.
		wanted := clip_frame_at(p.clip, p.position)
		if wanted < p.frame || wanted > p.frame + PictureCapacity {
			pipeline_seek(p.pipeline, wanted, p.position)
			p.status = pipeline_status(p.pipeline)
		}
	}

	if p.status.running {
		// The sound can pull the clock back a little; the picture never goes back.
		p.position = clamp(p.status.position, p.position, clip_duration(p.clip))
		if p.position >= clip_duration(p.clip) {
			p.playing = false
		}
	}
	run := p.playing && !p.scrubbing && !p.seek_pending && !p.status.seeking
	if run && !p.status.running {
		pipeline_play(p.pipeline, p.position)
	} else if !run && p.status.running {
		pipeline_pause(p.pipeline)
	}
	if p.playing {
		p.close_audio_at = p.now + AudioCloseDelay
	} else if p.now >= p.close_audio_at {
		pipeline_close_audio(p.pipeline)
	}
	p.scrubbing = false // the screen sets it again while the button is down

	wanted := clip_frame_at(p.clip, p.position)
	picture := pipeline_take_picture(p.pipeline, p.picture, p.clip.frames[wanted].pts)
	if picture != nil {
		p.picture = picture
		p.picture_changed = true
		p.frame = clip_frame_at_ticks(p.clip, picture.pts)
		sample := Pipeline_Sample {
			kind      = picture.kind,
			decode_ms = picture.decode_ms,
			playing   = run && p.status.running,
		}
		if sample.playing {
			sample.drift_ms = pipeline_drift_ms(p.pipeline, picture)
		}
		pipeline_history_push(&p.history, sample)
	}
}

// Seconds until the player has to run again by itself: 0 for the next display frame, nil
// for never. Pictures the user is waiting for wake the loop when they are done.
player_wake_after :: proc(p: ^Player) -> Maybe(f64) {
	if p.state != .Ready {
		return nil
	}
	if p.playing || p.scrubbing || (p.seek_pending && !p.status.seeking) {
		return 0
	}
	wake_at := max(f64)
	if p.pipeline.audio_stream != nil {
		wake_at = p.close_audio_at
	}
	if p.now < p.copied_until {
		wake_at = min(wake_at, p.copied_until)
	}
	if wake_at == max(f64) {
		return nil
	}
	return max(wake_at - p.now, 0)
}

player_toggle_playing :: proc(p: ^Player) {
	at_end := p.frame == len(p.clip.frames) - 1
	if !p.playing && at_end {
		player_seek(p, 0)
	}
	p.playing = !p.playing
}

// Stepping always leaves the player paused on a whole frame.
player_step :: proc(p: ^Player, frames: int) {
	p.playing = false
	frame := clamp(clip_frame_at(p.clip, p.position) + frames, 0, len(p.clip.frames) - 1)
	player_seek(p, clip_frame_time(p.clip, frame))
}

player_seek :: proc(p: ^Player, seconds: f64) {
	p.position = clamp(seconds, 0, clip_duration(p.clip))
	p.seek_pending = true
}

// A seek that goes on while the button is down. Playback waits until it is released.
player_scrub :: proc(p: ^Player, seconds: f64) {
	player_seek(p, seconds)
	p.scrubbing = true
}

// Changing the volume also unmutes: whoever does it wants to hear the difference.
player_set_volume :: proc(p: ^Player, volume: f64) {
	p.volume = clamp(volume, 0, 1)
	p.muted = false
}

player_toggle_mute :: proc(p: ^Player) {
	if p.volume == 0 {
		// Turned all the way down, so unmuting alone would do nothing.
		player_set_volume(p, 0.5)
		return
	}
	p.muted = !p.muted
}

// Loudness is not linear in the gain. Squared, the middle of the slider sounds about half
// as loud (-12 dB) instead of nearly the same (-6 dB).
player_gain :: proc(p: ^Player) -> f32 {
	if p.muted {
		return 0
	}
	return f32(p.volume * p.volume)
}
