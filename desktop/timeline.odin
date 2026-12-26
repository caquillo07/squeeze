package main

import "../core/ui"
import "base:intrinsics"
import "core:fmt"
import "core:math"

// The timeline: every lane shares one time axis, so what lines up on screen happened at
// the same time. Drag to scrub, click a packet to pin it, scroll to zoom around the
// pointer, scroll sideways to pan.

TimelineGutter :: 84 // lane names
MinViewSeconds :: 0.5

// Where the visible part of the clip sits on screen. Rebuilt every frame.
Time_Axis :: struct {
	left, right:            f32,
	start:                  f64, // seconds at left
	pixels_per_second:      f64,
	pixels_per_frame:       f32,
	first_frame, frame_end: int, // frames at least partly visible
}

time_to_x :: proc(axis: Time_Axis, seconds: f64) -> f32 {
	return axis.left + f32((seconds - axis.start) * axis.pixels_per_second)
}

x_to_time :: proc(axis: Time_Axis, x: f32) -> f64 {
	return axis.start + f64(x - axis.left) / axis.pixels_per_second
}

timeline_draw :: proc(c: ^ui.Context, p: ^Player, panel: ui.Rect) {
	ui.push_clip(c, panel)
	defer ui.pop_clip(c)
	area := ui.rect_inset(panel, {PanelPadding, 6})
	header := ui.cut_top(&area, SectionHeight)
	ruler := ui.cut_top(&area, 20)
	gutter := ui.cut_left(&area, TimelineGutter)
	ui.cut_left(&ruler, TimelineGutter)

	// The three lanes share whatever height the user gives the panel.
	lanes := area
	height := ui.rect_size(area).y - 2 * 6
	packets := ui.cut_top(&area, math.round(height * 0.42))
	ui.cut_top(&area, 6)
	reorder := ui.cut_top(&area, math.round(height * 0.28))
	ui.cut_top(&area, 6)
	audio := area
	for lane in ([?]ui.Rect{packets, reorder, audio}) {
		ui.draw_rect(c, lane, GraphColor, 4)
	}

	timeline_input(c, p, ui.Rect{ruler.min, lanes.max}, packets)
	axis := timeline_axis(p, lanes)

	lane_label(c, gutter, packets, "Packets", "size, by type")
	lane_label(c, gutter, reorder, "Order", "DTS to PTS")
	lane_label(c, gutter, audio, "Audio", "peak level")

	ui.push_clip(c, {ruler.min, lanes.max})
	ruler_draw(c, p.clip, axis, ruler, lanes)
	packets_draw(c, p, axis, packets)
	reorder_draw(c, p.clip, axis, reorder)
	audio_draw(c, p.clip, axis, audio)
	playhead_draw(c, p, axis, ruler, lanes)
	ui.pop_clip(c)

	timeline_header_draw(c, p, axis, header, lanes)
}

timeline_axis :: proc(p: ^Player, lanes: ui.Rect) -> Time_Axis {
	axis := Time_Axis {
		left  = lanes.min.x,
		right = lanes.max.x,
		start = p.view_start,
	}
	axis.pixels_per_second = f64(max(axis.right - axis.left, 1)) / p.view_seconds
	axis.pixels_per_frame = f32(axis.pixels_per_second / p.clip.fps) // average
	axis.first_frame = clip_frame_at(p.clip, p.view_start)
	axis.frame_end = clip_frame_at(p.clip, p.view_start + p.view_seconds) + 1
	return axis
}

timeline_input :: proc(c: ^ui.Context, p: ^Player, area, packets: ui.Rect) {
	axis := timeline_axis(p, area)

	mouse_time := x_to_time(axis, c.input.mouse.x)
	packets_signal := ui.interact(c, ui.id("packets"), packets)
	area_signal := ui.interact(c, ui.id("timeline_scrub"), area)
	if packets_signal.held || area_signal.held {
		player_scrub(p, mouse_time)
	}
	if packets_signal.held {
		p.selected = clip_frame_at(p.clip, mouse_time)
	}

	// Scrolling sideways pans; scrolling up zooms in around the pointer.
	duration := clip_duration(p.clip)
	scroll := c.input.scroll
	if ui.rect_contains(area, c.input.mouse) && scroll != {0, 0} {
		if abs(scroll.x) > abs(scroll.y) {
			p.view_start += f64(scroll.x) * 0.03 * p.view_seconds
		} else {
			zoomed := clamp(p.view_seconds * math.pow(0.9, f64(scroll.y)), min(MinViewSeconds, duration), duration)
			// Keep the time under the pointer where it is.
			fraction := f64((c.input.mouse.x - axis.left) / max(axis.right - axis.left, 1))
			p.view_start = mouse_time - fraction * zoomed
			p.view_seconds = zoomed
		}
	} else if p.position != p.view_position && !packets_signal.held && !area_signal.held {
		// Follow playback, steps and the seek bar: hold the playhead at three quarters once
		// it gets there, and jump to it if it is off screen.
		playhead := (p.position - p.view_start) / p.view_seconds
		if playhead < 0 || playhead > 1 {
			p.view_start = p.position - 0.25 * p.view_seconds
		} else if playhead > 0.75 {
			p.view_start = p.position - 0.75 * p.view_seconds
		}
	}
	p.view_position = p.position
	p.view_start = clamp(p.view_start, 0, max(duration - p.view_seconds, 0))
}

timeline_header_draw :: proc(c: ^ui.Context, p: ^Player, axis: Time_Axis, header, lanes: ui.Rect) {
	bar := header
	if ui.button(c, ui.id("zoom_fit"), ui.rect_centered(ui.cut_right(&bar, 44), {44, 20}), "Fit") {
		p.view_start = 0
		p.view_seconds = clip_duration(p.clip)
	}
	ui.cut_right(&bar, 8)
	if ui.button(c, ui.id("zoom_gop"), ui.rect_centered(ui.cut_right(&bar, 44), {44, 20}), "GOP") {
		// The GOP under the playhead with a little room on both sides.
		gop := int(p.clip.frames[p.frame].gop)
		start := clip_frame_time(p.clip, p.clip.keyframes[gop])
		seconds := clip_frame_end_time(p.clip, clip_gop_end(p.clip, gop) - 1) - start
		p.view_start = start - seconds * 0.05
		p.view_seconds = seconds * 1.1
	}
	ui.draw_text(c, ui.cut_left(&bar, TimelineGutter), .Strong, c.theme.text, "Timeline")

	// What the pointer is on, or how to use the timeline when it is elsewhere.
	if !ui.rect_contains(lanes, c.input.mouse) {
		hint := "Drag to scrub · click a packet to pin it · scroll to zoom"
		ui.draw_text(c, bar, .Caption, c.theme.text_faint, hint)
		return
	}
	frame := clip_frame_at(p.clip, x_to_time(axis, c.input.mouse.x))
	info := p.clip.frames[frame]
	pts := ticks_to_seconds(p.clip, info.pts)
	dts := ticks_to_seconds(p.clip, info.dts)
	kind_badge(c, ui.rect_centered(ui.cut_left(&bar, 16), {16, 16}), info.kind)
	ui.cut_left(&bar, 8)
	text := fmt.tprintf("Frame %d · PTS %.3f · DTS %.3f · %s", frame, pts, dts, format_size(info.size))
	ui.draw_text(c, bar, .Body, c.theme.text, text)
}

lane_label :: proc(c: ^ui.Context, gutter, lane: ui.Rect, name, detail: string) {
	area := ui.Rect{{gutter.min.x, lane.min.y}, {gutter.max.x, lane.max.y}}
	area = ui.rect_centered(area, {ui.rect_size(area).x, 28})
	ui.draw_text(c, ui.cut_top(&area, 15), .Body, c.theme.text_dim, name)
	ui.draw_text(c, area, .Caption, c.theme.text_faint, detail)
}

// Time labels, and a line through every lane where a GOP starts.
ruler_draw :: proc(c: ^ui.Context, clip: ^Clip, axis: Time_Axis, ruler, lanes: ui.Rect) {
	// The smallest round step that leaves room for a label.
	steps := [?]f64{0.1, 0.25, 0.5, 1, 2, 5, 10, 30, 60, 300, 600, 1800, 3600}
	step := steps[len(steps) - 1]
	for candidate in steps {
		if candidate * axis.pixels_per_second >= 70 {
			step = candidate
			break
		}
	}
	for tick := math.floor(axis.start / step);; tick += 1 {
		x := math.round(time_to_x(axis, tick * step))
		if x > axis.right {
			break
		}
		ui.draw_rect(c, {{x, ruler.max.y - 5}, {x + 1, ruler.max.y}}, c.theme.text_faint)
		label := ui.Rect{{x + 4, ruler.min.y}, {x + 60, ruler.max.y}}
		ui.draw_text(
			c,
			label,
			.Caption,
			c.theme.text_faint,
			fmt.tprintf("%.2f s" if step < 1 else "%.0f s", tick * step),
		)
	}
	previous_x := axis.left - 100
	for key in clip.keyframes {
		if key < axis.first_frame || key >= axis.frame_end {
			continue
		}
		x := math.round(time_to_x(axis, clip_frame_time(clip, key)))
		if x < previous_x + 3 {
			continue // zoomed out, they would run into one block
		}
		previous_x = x
		ui.draw_rect(c, {{x, lanes.min.y}, {x + 1, lanes.max.y}}, ui.with_alpha(kind_colors[.I], 0.25))
	}
}

packets_draw :: proc(c: ^ui.Context, p: ^Player, axis: Time_Axis, lane: ui.Rect) {
	largest := max(p.clip.largest_frame, 1)
	lane_height := ui.rect_size(lane).y - 6

	// Zoomed out, several frames share a bar and the largest one stands for all of them:
	// spikes are what anyone looks for from this far away.
	MinBarWidth :: 2
	frames_per_bar := max(int(math.ceil(MinBarWidth / axis.pixels_per_frame)), 1)
	gap: f32 = 1 if axis.pixels_per_frame * f32(frames_per_bar) >= 4 else 0
	first := axis.first_frame - axis.first_frame % frames_per_bar
	for start := first; start < axis.frame_end; start += frames_per_bar {
		end := min(start + frames_per_bar, len(p.clip.frames))
		shown := start
		for i in start ..< end {
			if p.clip.frames[i].size > p.clip.frames[shown].size {
				shown = i
			}
		}
		info := p.clip.frames[shown]
		// Square root, or the B frames would be invisible next to an I frame.
		bar_height := max(lane_height * math.sqrt(f32(info.size) / f32(largest)), 2)
		left := time_to_x(axis, clip_frame_time(p.clip, start))
		right := time_to_x(axis, clip_frame_end_time(p.clip, end - 1)) - gap
		bar := ui.Rect{{left, lane.max.y - bar_height}, {right, lane.max.y}}

		color := kind_colors[info.kind]
		if p.frame < start || p.frame >= end {
			color = ui.with_alpha(color, 0.72)
		}
		ui.draw_rect(c, bar, color, 1.5)
		if p.selected >= start && p.selected < end {
			ui.draw_border(c, {{left - 2, lane.min.y + 1}, {right + 2, lane.max.y}}, ui.White, 3, 1.5)
		}
	}
}

// One line per frame, from when it is decoded (top) to when it is shown (bottom).
// Lines that cross are frames decoded out of order.
reorder_draw :: proc(c: ^ui.Context, clip: ^Clip, axis: Time_Axis, lane: ui.Rect) {
	MinPixelsPerFrame :: 5
	if axis.pixels_per_frame < MinPixelsPerFrame {
		ui.draw_text(c, lane, .Caption, c.theme.text_faint, "Zoom in to see the decode order", .Center)
		return
	}
	// A frame just off screen can have one end of its line on screen.
	first := max(axis.first_frame - 3, 0)
	end := min(axis.frame_end + 3, len(clip.frames))
	half_frame := axis.pixels_per_frame / 2
	for frame in clip.frames[first:end] {
		decoded := ui.Vec2{time_to_x(axis, clip_time(clip, frame.dts)) + half_frame, lane.min.y + 7}
		shown := ui.Vec2{time_to_x(axis, clip_time(clip, frame.pts)) + half_frame, lane.max.y - 7}
		color := kind_colors[frame.kind]
		ui.draw_line(c, decoded, shown, ui.with_alpha(color, 0.8), 1.5)
		ui.draw_rect(c, {decoded - 2, decoded + 2}, color, 2)
		ui.draw_rect(c, {shown - 2, shown + 2}, color, 2)
	}
}

audio_draw :: proc(c: ^ui.Context, clip: ^Clip, axis: Time_Axis, lane: ui.Rect) {
	if !clip.has_sound {
		ui.draw_text(
			c,
			lane,
			.Caption,
			c.theme.text_faint,
			clip.sound_problem if clip.sound_problem != "" else "No sound",
			.Center,
		)
		return
	}
	BarWidth :: 2
	BarStep :: 3
	// The loader is still measuring the rest.
	peaks := clip.audio_peaks[:intrinsics.atomic_load(&clip.audio_peaks_ready)]
	center := ui.rect_center(lane).y
	half_height := ui.rect_size(lane).y / 2 - 3
	peaks_per_bar := BarStep / axis.pixels_per_second * clip.audio_peaks_per_s

	// Bars belong to the clip, not the screen, so they move with it instead of flickering
	// while it scrolls.
	first_bar := int(axis.start * clip.audio_peaks_per_s / peaks_per_bar)
	for bar := first_bar;; bar += 1 {
		first_peak := int(f64(bar) * peaks_per_bar)
		x := time_to_x(axis, f64(bar) * peaks_per_bar / clip.audio_peaks_per_s)
		if x > axis.right || first_peak >= len(peaks) {
			break
		}
		peak_end := clamp(int(f64(bar + 1) * peaks_per_bar), first_peak + 1, len(peaks))
		loudest: f32
		for peak in peaks[first_peak:peak_end] {
			loudest = max(loudest, peak)
		}
		height := max(half_height * loudest, 0.5)
		ui.draw_rect(c, {{x, center - height}, {x + BarWidth, center + height}}, {90, 200, 190, 210}, 1)
	}
}

playhead_draw :: proc(c: ^ui.Context, p: ^Player, axis: Time_Axis, ruler, lanes: ui.Rect) {
	x := time_to_x(axis, p.position)
	ui.draw_rect(c, {{x - 0.75, ruler.max.y - 4}, {x + 0.75, lanes.max.y}}, ui.White)

	text := format_time(p.position)
	width := ui.text_width(c, .Caption, text) + 12
	left := clamp(x - width / 2, axis.left, axis.right - width)
	handle := ui.Rect{{left, ruler.min.y}, {left + width, ruler.max.y - 3}}
	ui.draw_rect(c, handle, ui.White, 5)
	ui.draw_text(c, handle, .Caption, {20, 20, 24, 255}, text, .Center)
}
