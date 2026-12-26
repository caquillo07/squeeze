package main

import "../core/ui"
import "base:intrinsics"
import "core:fmt"
import "core:math"

// The player screen, cut from the window rect from the outside in:
//
//	┌──────────────── toolbar ────────────────┐
//	│ inspector │       video        │ scopes │
//	│           │     transport      │        │
//	├──────────────── timeline ───────────────┤

ToolbarHeight :: 38
TransportHeight :: 46
PanelPadding :: 12
RowHeight :: 21
SectionHeight :: 26

// I frames are rare and matter most, so they are the loudest. B frames are most of the
// timeline, so they stay quiet.
kind_colors := [Frame_Kind]ui.Color {
	.Unknown = {255, 69, 58, 255},
	.I       = {255, 176, 46, 255},
	.P       = {74, 148, 255, 255},
	.B       = {122, 130, 150, 255},
}

ProblemColor :: ui.Color{255, 196, 70, 255}
VideoWellColor :: ui.Color{9, 9, 10, 255}
GraphColor :: ui.Color{15, 15, 17, 255}

player_screen :: proc(c: ^ui.Context, p: ^Player) {
	screen := ui.Rect{{0, 0}, c.size}
	ui.draw_rect(c, screen, c.theme.background)

	toolbar_draw(c, p, ui.cut_top(&screen, ToolbarHeight))
	ui.draw_rect(c, ui.cut_top(&screen, 1), c.theme.separator)
	if p.state != .Ready {
		message_draw(c, p, screen)
		return
	}

	// Splitters go first: their grab area reaches over the panels on both sides.
	if timeline, visible := cut_panel(c, &screen, "timeline", &p.timeline, .Bottom, 150, 420); visible {
		timeline_draw(c, p, timeline)
	}
	if inspector, visible := cut_panel(c, &screen, "inspector", &p.inspector, .Left, 210, 380); visible {
		inspector_draw(c, p, inspector)
	}
	if scopes, visible := cut_panel(c, &screen, "scopes", &p.scopes_panel, .Right, 210, 420); visible {
		scopes_draw(c, p, scopes)
	}

	transport_draw(c, p, ui.cut_bottom(&screen, TransportHeight))
	video_draw(c, p, screen)
}

// Cuts a resizable panel and its splitter off one side of the screen. While it opens or
// closes, the panel slides: its content keeps the full size and is clipped.
cut_panel :: proc(
	c: ^ui.Context,
	screen: ^ui.Rect,
	name: string,
	panel: ^Panel,
	side: ui.Side,
	low, high: f32,
) -> (
	content: ui.Rect,
	visible: bool,
) {
	openness := ui.animate(c, ui.id(name), 1 if panel.open else 0)
	if openness == 0 {
		return {}, false
	}
	shown := math.round(panel.size * openness)
	strip, edge: ui.Rect
	switch side {
	case .Left:
		strip = ui.cut_left(screen, shown)
		edge = ui.cut_left(screen, 1)
		content = strip
		content.min.x = content.max.x - panel.size
	case .Right:
		strip = ui.cut_right(screen, shown)
		edge = ui.cut_right(screen, 1)
		content = strip
		content.max.x = content.min.x + panel.size
	case .Bottom:
		strip = ui.cut_bottom(screen, shown)
		edge = ui.cut_bottom(screen, 1)
		content = strip
		content.max.y = content.min.y + panel.size
	}
	ui.splitter(c, ui.id(name, 1), edge, side, &panel.size, low, high)
	ui.draw_rect(c, strip, c.theme.panel)
	return content, true
}

// ── Toolbar ─────────────────────────────────

toolbar_draw :: proc(c: ^ui.Context, p: ^Player, area: ui.Rect) {
	ui.draw_rect(c, area, c.theme.panel)
	bar := ui.rect_inset(area, {PanelPadding, 0})

	// Panel switches sit on the right, in the same order as the panels.
	toolbar_panel_button(c, "show_scopes", ui.cut_right(&bar, 28), .Right, &p.scopes_panel.open)
	toolbar_panel_button(c, "show_timeline", ui.cut_right(&bar, 28), .Bottom, &p.timeline.open)
	toolbar_panel_button(c, "show_inspector", ui.cut_right(&bar, 28), .Left, &p.inspector.open)
	ui.cut_right(&bar, 12)
	// Stands still when the app sleeps.
	drawn := fmt.tprintf("%d frames drawn", c.frame_index)
	ui.draw_text(c, ui.cut_right(&bar, 130), .Caption, c.theme.text_faint, drawn, .Right)

	if p.state == .Ready {
		name_width := ui.text_width(c, .Title, p.clip.name)
		ui.draw_text(c, ui.cut_left(&bar, name_width + 10), .Title, c.theme.text, p.clip.name)
		problem := p.clip.sound_problem
		if p.pipeline.audio_failed {
			problem = "The audio device didn't open"
		}
		if problem != "" {
			sound_problem_draw(c, bar, problem)
		}
	}
}

// Silence is easy to mistake for a quiet scene, or for a broken player.
sound_problem_draw :: proc(c: ^ui.Context, area: ui.Rect, problem: string) {
	bar := area
	badge := ui.cut_left(&bar, ui.text_width(c, .Caption, problem) + 12)
	badge = ui.rect_centered(badge, {ui.rect_size(badge).x, 16})
	ui.draw_rect(c, badge, ui.with_alpha(ProblemColor, 0.16), 4)
	ui.draw_text(c, badge, .Caption, ProblemColor, problem, .Center)
}

// The screen without a clip.
message_draw :: proc(c: ^ui.Context, p: ^Player, area: ui.Rect) {
	ui.draw_rect(c, area, VideoWellColor)
	title, detail: string
	switch p.state {
	case .Empty:
		title = "Drop a video here"
		detail = "MP4 or MOV, with H.264 or HEVC video"
	case .Loading:
		title = "Reading the packets"
		detail = fmt.tprintf("%d%%", intrinsics.atomic_load(&p.loader.progress))
	case .Failed:
		title = "Can't play this file"
		detail = p.error
	case .Ready:
	}
	lines := ui.rect_centered(area, {ui.rect_size(area).x, 44})
	ui.draw_text(c, ui.cut_top(&lines, 22), .Title, c.theme.text, title, .Center)
	ui.draw_text(c, lines, .Body, c.theme.text_dim, detail, .Center)
}

// A small picture of the window with one side filled in.
toolbar_panel_button :: proc(c: ^ui.Context, name: string, r: ui.Rect, side: ui.Side, open: ^bool) {
	button_rect := ui.rect_centered(r, {26, 24})
	id := ui.id(name)
	s := ui.interact(c, id, button_rect)
	if s.clicked {
		open^ = !open^
	}
	hover := ui.animate(c, id, 1 if s.hovered else 0)
	ui.draw_rect(c, button_rect, ui.with_alpha(c.theme.control, hover), 5)

	color := c.theme.accent if open^ else c.theme.text_dim
	icon := ui.rect_centered(button_rect, {16, 12})
	ui.draw_border(c, icon, color, 2.5)
	inside := ui.rect_inset(icon, {2, 2})
	pane: ui.Rect
	switch side {
	case .Left:
		pane = ui.cut_left(&inside, 4)
	case .Right:
		pane = ui.cut_right(&inside, 4)
	case .Bottom:
		pane = ui.cut_bottom(&inside, 3)
	}
	ui.draw_rect(c, pane, color, 0.5)
}

// ── Video ───────────────────────────────────

video_draw :: proc(c: ^ui.Context, p: ^Player, area: ui.Rect) {
	ui.draw_rect(c, area, VideoWellColor)
	picture := ui.rect_fit(ui.rect_inset(area, {14, 14}), p.clip.aspect)
	if ui.rect_size(picture).x < 1 || ui.rect_size(picture).y < 1 {
		return
	}
	ui.draw_shadow(c, ui.rect_inset(picture, {0, -3}), {0, 0, 0, 160}, 3, 10)
	if p.picture == nil {
		return // the first one is still being decoded
	}
	ui.draw_image(c, picture, ui.Texture(p.picture_overlaid), 3)

	if ui.interact(c, ui.id("video"), picture).clicked {
		player_toggle_playing(p)
	}
	if p.overlays.hud {
		hud_draw(c, p, picture)
	}
}

hud_draw :: proc(c: ^ui.Context, p: ^Player, picture: ui.Rect) {
	info := p.clip.frames[p.frame]
	area := ui.rect_inset(picture, {12, 12})
	area = ui.cut_top(&area, 50)
	panel := ui.cut_left(&area, 176)
	ui.push_clip(c, picture)
	defer ui.pop_clip(c)

	ui.draw_rect(c, panel, {0, 0, 0, 150}, 7)
	inside := ui.rect_inset(panel, {8, 6})
	kind_badge(c, ui.cut_left(&inside, 26), info.kind)
	ui.cut_left(&inside, 10)

	frame_text := fmt.tprintf("Frame %d", p.frame)
	time_text := fmt.tprintf("PTS %.3f · %s", ticks_to_seconds(p.clip, info.pts), format_size(info.size))
	ui.draw_text(c, ui.cut_top(&inside, 19), .Strong, ui.White, frame_text)
	ui.draw_text(c, inside, .Caption, ui.with_alpha(ui.White, 0.75), time_text)
}

// The letter of a frame's kind in its color.
kind_badge :: proc(c: ^ui.Context, r: ui.Rect, kind: Frame_Kind) {
	size := min(ui.rect_size(r).x, ui.rect_size(r).y)
	badge := ui.rect_centered(r, {size, size})
	ui.draw_rect(c, badge, kind_colors[kind], 5)
	ui.draw_text(c, badge, .Strong, {16, 16, 20, 255}, kind_name(kind), .Center)
}

kind_name :: proc(kind: Frame_Kind) -> string {
	switch kind {
	case .Unknown:
		return "?"
	case .I:
		return "I"
	case .P:
		return "P"
	case .B:
		return "B"
	}
	return ""
}

// ── Transport ───────────────────────────────

transport_draw :: proc(c: ^ui.Context, p: ^Player, area: ui.Rect) {
	ui.draw_rect(c, area, VideoWellColor)
	bar := ui.rect_inset(area, {14, 0})

	if transport_button(c, "step_back", ui.cut_left(&bar, 32), .Step_Back) {
		player_step(p, -1)
	}
	if transport_button(c, "play", ui.cut_left(&bar, 40), .Pause if p.playing else .Play) {
		player_toggle_playing(p)
	}
	if transport_button(c, "step_forward", ui.cut_left(&bar, 32), .Step_Forward) {
		player_step(p, 1)
	}
	ui.cut_left(&bar, 10)

	// Between two open panels there may only be room for the seek bar and the mute button.
	roomy := ui.rect_size(area).x > 520
	volume_draw(c, p, ui.cut_right(&bar, 112 if roomy else 32))
	ui.cut_right(&bar, 10)

	duration := clip_duration(p.clip)
	ui.draw_text(c, ui.cut_left(&bar, 88), .Body, c.theme.text, format_time(clip_frame_time(p.clip, p.frame)))
	if roomy {
		ui.draw_text(c, ui.cut_right(&bar, 88), .Body, c.theme.text_dim, format_time(duration), .Right)
	}

	id := ui.id("seek")
	position := p.position
	ui.slider(c, id, ui.rect_centered(bar, {ui.rect_size(bar).x, 22}), &position, 0, duration)
	if c.active == id {
		player_scrub(p, position)
	}
}

Transport_Icon :: enum {
	Play,
	Pause,
	Step_Back,
	Step_Forward,
	Speaker_Loud,
	Speaker_Quiet,
	Speaker_Off,
}

volume_draw :: proc(c: ^ui.Context, p: ^Player, area: ui.Rect) {
	bar := area
	button := ui.cut_left(&bar, 32)
	if !p.clip.has_sound {
		speaker_draw(c, button, c.theme.text_faint, 0)
		if ui.rect_size(bar).x > 0 {
			ui.draw_text(c, bar, .Caption, c.theme.text_faint, "No sound")
		}
		return
	}

	volume := 0 if p.muted else p.volume
	icon := Transport_Icon.Speaker_Loud
	if volume == 0 {
		icon = .Speaker_Off
	} else if volume < 0.5 {
		icon = .Speaker_Quiet
	}
	if transport_button(c, "mute", button, icon) {
		player_toggle_mute(p)
	}
	if ui.rect_size(bar).x == 0 {
		return
	}
	if ui.slider(c, ui.id("volume"), ui.rect_centered(bar, {ui.rect_size(bar).x, 22}), &volume, 0, 1) {
		player_set_volume(p, volume)
	}
}

// waves is how many come out of it, up to 2. Without any it is crossed out.
speaker_draw :: proc(c: ^ui.Context, r: ui.Rect, color: ui.Color, waves: int) {
	center := ui.rect_center(r) + {-3, 0}
	ui.draw_rect(c, {center + {-5, -2.5}, center + {-1, 2.5}}, color, 1)
	ui.draw_text(c, offset_rect(r, {-3, 0}), .Body, color, "◀", .Center)

	// Each wave is the right side of a ring.
	for i in 0 ..< waves {
		radius := 7 + 3.5 * f32(i)
		ui.push_clip(c, {center + {radius * 0.7, -radius}, center + radius})
		ui.draw_border(c, {center - radius, center + radius}, color, radius, 1.5)
		ui.pop_clip(c)
	}
	if waves == 0 {
		ui.draw_line(c, center + {-5, -7}, center + {9, 7}, color, 1.5)
	}
}

transport_button :: proc(c: ^ui.Context, name: string, r: ui.Rect, icon: Transport_Icon) -> bool {
	button_rect := ui.rect_centered(r, {ui.rect_size(r).x - 4, 28})
	id := ui.id(name)
	s := ui.interact(c, id, button_rect)
	hover := ui.animate(c, id, 1 if s.hovered else 0)
	ui.draw_rect(c, button_rect, ui.with_alpha(c.theme.control, 0.4 + 0.6 * hover), ui.ControlRadius)

	color := c.theme.text
	center := ui.rect_center(button_rect)
	bar := ui.Rect{center + {-1.25, -5.5}, center + {1.25, 5.5}}
	switch icon {
	case .Play:
		// The triangle's weight is left of its box, so nudge it to look centered.
		ui.draw_text(c, offset_rect(button_rect, {1, 0}), .Icon, color, "▶", .Center)
	case .Pause:
		ui.draw_rect(c, offset_rect(bar, {-3, 0}), color, 1)
		ui.draw_rect(c, offset_rect(bar, {3, 0}), color, 1)
	case .Step_Back:
		ui.draw_text(c, offset_rect(button_rect, {2, 0}), .Body, color, "◀", .Center)
		ui.draw_rect(c, offset_rect(bar, {-6, 0}), color, 1)
	case .Step_Forward:
		ui.draw_text(c, offset_rect(button_rect, {-2, 0}), .Body, color, "▶", .Center)
		ui.draw_rect(c, offset_rect(bar, {6, 0}), color, 1)
	case .Speaker_Loud:
		speaker_draw(c, button_rect, color, 2)
	case .Speaker_Quiet:
		speaker_draw(c, button_rect, color, 1)
	case .Speaker_Off:
		speaker_draw(c, button_rect, color, 0)
	}
	return s.clicked
}

// ── Formatting ──────────────────────────────

offset_rect :: proc(r: ui.Rect, offset: ui.Vec2) -> ui.Rect {
	return {r.min + offset, r.max + offset}
}

// Decimal units, like the bitrates they get compared with.
format_size :: proc(bytes: u32) -> string {
	if bytes >= 1_000_000 {
		return fmt.tprintf("%.2f MB", f64(bytes) / 1_000_000)
	}
	return fmt.tprintf("%.1f KB", f64(bytes) / 1000)
}

// Hours, minutes, seconds, milliseconds. Not frames within the second: phones record at an
// uneven rate, where those mean nothing.
format_time :: proc(seconds: f64) -> string {
	milliseconds := int(math.round(seconds * 1000))
	return fmt.tprintf(
		"%02d:%02d:%02d.%03d",
		milliseconds / 3_600_000,
		milliseconds / 60_000 % 60,
		milliseconds / 1000 % 60,
		milliseconds % 1000,
	)
}
