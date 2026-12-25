package main

import "../core/ui"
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
	.I = {255, 176, 46, 255},
	.P = {74, 148, 255, 255},
	.B = {122, 130, 150, 255},
}

FakeDataColor :: ui.Color{255, 196, 70, 255}
VideoWellColor :: ui.Color{9, 9, 10, 255}
GraphColor :: ui.Color{15, 15, 17, 255}

player_screen :: proc(c: ^ui.Context, p: ^Player) {
	screen := ui.Rect{{0, 0}, c.size}
	ui.draw_rect(c, screen, c.theme.background)

	toolbar_draw(c, p, ui.cut_top(&screen, ToolbarHeight))
	ui.draw_rect(c, ui.cut_top(&screen, 1), c.theme.separator)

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
	// The one real measurement on this screen. It stands still when the app sleeps.
	drawn := fmt.tprintf("%d frames drawn", c.frame_index)
	ui.draw_text(c, ui.cut_right(&bar, 130), .Caption, c.theme.text_faint, drawn, .Right)

	name_width := ui.text_width(c, .Title, p.clip.name)
	ui.draw_text(c, ui.cut_left(&bar, name_width + 10), .Title, c.theme.text, p.clip.name)

	badge_text := "FAKE DATA"
	badge := ui.cut_left(&bar, ui.text_width(c, .Caption, badge_text) + 12)
	badge = ui.rect_centered(badge, {ui.rect_size(badge).x, 16})
	ui.draw_rect(c, badge, ui.with_alpha(FakeDataColor, 0.16), 4)
	ui.draw_text(c, badge, .Caption, FakeDataColor, badge_text, .Center)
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
	aspect := f32(p.clip.width) / f32(p.clip.height)
	picture := ui.rect_fit(ui.rect_inset(area, {14, 14}), aspect)
	if ui.rect_size(picture).x < 1 || ui.rect_size(picture).y < 1 {
		return
	}
	ui.draw_shadow(c, ui.rect_inset(picture, {0, -3}), {0, 0, 0, 160}, 3, 10)
	ui.draw_image(c, picture, ui.Texture(p.picture.texture), 3)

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
	time_text := fmt.tprintf("PTS %.3f · %s", ticks_to_seconds(&p.clip, info.pts), format_size(info.size))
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
	case .I:
		return "I"
	case .P:
		return "P"
	case .B:
		return "B"
	}
	return "?"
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

	duration := clip_duration(&p.clip)
	ui.draw_text(c, ui.cut_left(&bar, 82), .Body, c.theme.text, format_timecode(&p.clip, p.frame))
	end_text := format_timecode(&p.clip, len(p.clip.frames) - 1)
	ui.draw_text(c, ui.cut_right(&bar, 82), .Body, c.theme.text_dim, end_text, .Right)
	ui.slider(c, ui.id("seek"), ui.rect_centered(bar, {ui.rect_size(bar).x, 22}), &p.position, 0, duration)
}

Transport_Icon :: enum {
	Play,
	Pause,
	Step_Back,
	Step_Forward,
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

// Hours, minutes, seconds, frame within the second.
format_timecode :: proc(clip: ^Clip, frame: int) -> string {
	frames_per_second := int(math.round(clip.fps))
	seconds := frame / frames_per_second
	return fmt.tprintf(
		"%02d:%02d:%02d:%02d",
		seconds / 3600,
		seconds / 60 % 60,
		seconds % 60,
		frame % frames_per_second,
	)
}
