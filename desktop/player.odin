package main

import "../core/ui"

// The player: what is loaded, where playback is, and what the screen has open. Input
// and time change it here; player_screen.odin draws it.

Player :: struct {
	clip:            Clip,
	playing:         bool,
	position:        f64, // seconds
	frame:           int, // the frame on screen; follows position in player_update
	selected:        int, // frame pinned in the inspector, -1 for none

	// The decoded picture. picture_changed asks the renderer to upload it and the waveform.
	pixels:          []u32,
	picture_stale:   bool,
	picture_changed: bool,
	picture:         Stream_Texture,
	waveform:        Stream_Texture,
	scopes:          Scopes,
	overlays:        Overlays,
	fake_pipeline:   Fake_Pipeline,
	history:         Pipeline_History,

	// Screen
	inspector:       Panel,
	scopes_panel:    Panel,
	timeline:        Panel,
	view_start:      f64, // seconds at the left edge of the timeline
	view_seconds:    f64, // seconds the timeline shows
	view_position:   f64, // the position the timeline last made room for
	now:             f64, // App_Input.time of this frame
	copied:          ui.Id, // inspector row that was just copied
	copied_until:    f64, // App_Input.time at which the row stops saying so
}

Panel :: struct {
	size:   f32, // width or height when open
	open:   bool,
	scroll: ui.Scroll,
}

player_init :: proc(p: ^Player) {
	p.clip = fake_clip_make()
	p.pixels = make([]u32, PictureWidth * PictureHeight)
	p.scopes.waveform = make([]u32, WaveformWidth * WaveformHeight)
	p.picture = stream_texture_create(PictureWidth, PictureHeight)
	p.waveform = stream_texture_create(WaveformWidth, WaveformHeight)
	p.picture_stale = true
	p.selected = -1
	p.overlays.hud = true
	p.playing = true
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
	p.view_seconds = 5
}

player_deinit :: proc(p: ^Player) {
	stream_texture_destroy(p.picture)
	stream_texture_destroy(p.waveform)
}

player_update :: proc(p: ^Player, input: ^App_Input, dt: f64) {
	p.now = input.time
	if is_key_pressed(input, .ActionA) {
		player_toggle_playing(p)
	}
	if is_key_pressed(input, .StepBackward) {
		player_step(p, -1)
	}
	if is_key_pressed(input, .StepForward) {
		player_step(p, 1)
	}
	if is_key_pressed(input, .Cancel) {
		p.selected = -1
	}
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

	last_time := clip_frame_time(&p.clip, len(p.clip.frames) - 1)
	if p.playing {
		p.position += dt
		if p.position >= last_time {
			p.position = last_time
			p.playing = false
		}
	}

	frame := clip_frame_at(&p.clip, p.position)
	if frame != p.frame {
		seeked := frame != p.frame + 1
		p.frame = frame
		p.picture_stale = true
		pipeline_history_push(&p.history, fake_pipeline_step(&p.fake_pipeline, &p.clip, frame, seeked))
	}
	if p.picture_stale {
		trace_scope("picture")
		fake_picture_draw(p.pixels, clip_frame_time(&p.clip, p.frame))
		scopes_measure(&p.scopes, p.pixels, PictureWidth, PictureHeight)
		overlays_apply(p.overlays, p.pixels, PictureWidth, p.frame)
		p.picture_stale = false
		p.picture_changed = true
	}
}

player_toggle_playing :: proc(p: ^Player) {
	at_end := p.frame == len(p.clip.frames) - 1
	if !p.playing && at_end {
		p.position = 0
	}
	p.playing = !p.playing
}

// Stepping always leaves the player paused on a whole frame.
player_step :: proc(p: ^Player, frames: int) {
	p.playing = false
	player_seek_frame(p, p.frame + frames)
}

player_seek_frame :: proc(p: ^Player, frame: int) {
	p.position = clip_frame_time(&p.clip, clamp(frame, 0, len(p.clip.frames) - 1))
}
