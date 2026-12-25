package main

import "../core/ui"
import "core:fmt"
import "core:math"

// The right panel: what is in the picture (measured in picture.odin), and how the playback
// pipeline is doing (measured in pipeline.odin).

scopes_draw :: proc(c: ^ui.Context, p: ^Player, panel: ui.Rect) {
	view := ui.rect_inset(panel, {0, 6})
	area := ui.begin_scroll(c, view, PanelPadding, &p.scopes_panel.scroll)

	section_title(c, &area, "Waveform", "luma")
	waveform_draw(c, p, ui.cut_top(&area, 96))

	section_title(c, &area, "Histogram", "RGB")
	histogram_draw(c, p, ui.cut_top(&area, 66))

	newest: Pipeline_Sample
	if p.history.count > 0 {
		newest = pipeline_history_get(&p.history, 0)
	}
	section_title(c, &area, "Queues")
	// Running empty is what makes playback stutter, unless the file is simply over.
	empty_is_bad := p.status.running && !p.status.all_read
	queue_row(c, &area, "Video packets", p.status.video_packets, VideoPacketCapacity, empty_is_bad)
	if p.clip.has_sound {
		queue_row(c, &area, "Audio packets", p.status.audio_packets, AudioPacketCapacity, empty_is_bad)
	}
	queue_row(c, &area, "Pictures", p.status.pictures, PictureCapacity, empty_is_bad)

	counters := p.status.counters
	section_title(c, &area, "Problems", "since it opened")
	silence_ms := f64(counters.silent_frames) * 1000 / SoundRate
	inspector_row(c, p, &area, "Dropped pictures", fmt.tprintf("%d", counters.dropped))
	inspector_row(c, p, &area, "Late sound", fmt.tprintf("%.0f ms", silence_ms))
	inspector_row(c, p, &area, "Damaged packets", fmt.tprintf("%d", counters.errors))
	if counters.errors > 0 {
		ui.draw_text(c, ui.cut_top(&area, 16), .Caption, c.theme.text_faint, error_text(&p.status.error))
	}

	drift_text := fmt.tprintf("%+.1f ms", newest.drift_ms) if newest.playing else "paused"
	section_title(c, &area, "A/V drift" if p.clip.has_sound else "Drift from the clock", drift_text)
	drift_draw(c, &p.history, ui.cut_top(&area, 70))

	section_title(c, &area, "Decode time", fmt.tprintf("%.1f of %.1f ms", newest.decode_ms, 1000 / p.clip.fps))
	decode_time_draw(c, &p.history, ui.cut_top(&area, 56))
	ui.end_scroll(c, view, &p.scopes_panel.scroll, area)
}

graph_background :: proc(c: ^ui.Context, r: ui.Rect) {
	ui.draw_rect(c, r, GraphColor, 5)
	ui.draw_border(c, r, c.theme.separator, 5)
}

waveform_draw :: proc(c: ^ui.Context, p: ^Player, r: ui.Rect) {
	graph_background(c, r)
	plot := ui.rect_inset(r, {4, 4})
	height := ui.rect_size(plot).y
	for percent in ([?]f32{25, 50, 75}) {
		y := math.round(plot.max.y - height * percent / 100)
		ui.draw_rect(c, {{plot.min.x, y}, {plot.max.x, y + 1}}, ui.with_alpha(c.theme.separator, 0.7))
	}
	if p.picture == nil {
		return
	}
	ui.draw_image(c, plot, ui.Texture(p.waveform_texture.texture))
}

histogram_draw :: proc(c: ^ui.Context, p: ^Player, r: ui.Rect) {
	graph_background(c, r)
	if p.picture == nil {
		return
	}
	plot := ui.rect_inset(r, {4, 4})
	size := ui.rect_size(plot)
	bin_width := size.x / HistogramBins
	channel_colors := [3]ui.Color{{255, 82, 82, 120}, {76, 217, 100, 120}, {72, 138, 255, 130}}
	for channel, i in p.picture.scopes.histogram {
		for value, bin in channel {
			// Square root, so one flat area of sky doesn't push everything else to zero.
			x := plot.min.x + bin_width * f32(bin)
			top := plot.max.y - size.y * math.sqrt(value)
			ui.draw_rect(c, {{x, top}, {x + bin_width, plot.max.y}}, channel_colors[i])
		}
	}
}

queue_row :: proc(c: ^ui.Context, area: ^ui.Rect, label: string, value, capacity: int, empty_is_bad: bool) {
	row := ui.cut_top(area, RowHeight)
	ui.draw_text(c, ui.cut_left(&row, 92), .Body, c.theme.text_dim, label)
	ui.draw_text(c, ui.cut_right(&row, 42), .Caption, c.theme.text, fmt.tprintf("%d / %d", value, capacity), .Right)
	ui.cut_right(&row, 6)

	track := ui.rect_centered(row, {ui.rect_size(row).x, 6})
	ui.draw_rect(c, track, c.theme.control, 3)
	fullness := ui.animate(c, ui.id(label), min(f32(value) / f32(capacity), 1))
	color := c.theme.accent
	if value == 0 && empty_is_bad {
		color = {255, 69, 58, 255}
	}
	fill := track
	fill.max.x = track.min.x + max(ui.rect_size(track).x * fullness, 6)
	ui.draw_rect(c, fill, color, 3)
}

// Newest sample on the right, one step per shown frame.
drift_draw :: proc(c: ^ui.Context, history: ^Pipeline_History, r: ui.Rect) {
	// People start to notice sound and picture coming apart at about 40 ms.
	NoticeableMs :: 40
	RangeMs :: 60
	graph_background(c, r)
	plot := ui.rect_inset(r, {4, 4})
	size := ui.rect_size(plot)
	center_y := ui.rect_center(plot).y
	pixels_per_ms := size.y / (2 * RangeMs)

	band := ui.Rect {
		{plot.min.x, center_y - NoticeableMs * pixels_per_ms},
		{plot.max.x, center_y + NoticeableMs * pixels_per_ms},
	}
	ui.draw_rect(c, band, {48, 209, 88, 20})
	ui.draw_rect(c, {{plot.min.x, center_y - 0.5}, {plot.max.x, center_y + 0.5}}, c.theme.separator)
	label_area := ui.rect_inset(band, {4, 0})
	ui.draw_text(c, ui.cut_top(&label_area, 12), .Caption, c.theme.text_faint, "+40 ms")
	ui.draw_text(c, ui.cut_bottom(&label_area, 12), .Caption, c.theme.text_faint, "−40 ms")

	step := size.x / (PipelineHistoryLength - 1)
	previous: ui.Vec2
	connected := false
	for age in 0 ..< history.count {
		sample := pipeline_history_get(history, age)
		if !sample.playing {
			connected = false
			continue
		}
		drift := clamp(sample.drift_ms, -RangeMs, RangeMs)
		point := ui.Vec2{plot.max.x - step * f32(age), center_y - drift * pixels_per_ms}
		if connected {
			ui.draw_line(c, previous, point, {48, 209, 88, 255}, 1.5)
		}
		previous = point
		connected = true
	}
}

decode_time_draw :: proc(c: ^ui.Context, history: ^Pipeline_History, r: ui.Rect) {
	Bars :: 80
	// The slowest one fills the graph, but a graph full of quick ones should look quick.
	range_ms: f32 = 8
	for age in 0 ..< min(history.count, Bars) {
		range_ms = max(range_ms, pipeline_history_get(history, age).decode_ms)
	}
	graph_background(c, r)
	plot := ui.rect_inset(r, {4, 4})
	size := ui.rect_size(plot)
	step := size.x / Bars
	for age in 0 ..< min(history.count, Bars) {
		sample := pipeline_history_get(history, age)
		right := plot.max.x - step * f32(age)
		top := plot.max.y - size.y * min(sample.decode_ms / range_ms, 1)
		ui.draw_rect(c, {{right - step + 1, top}, {right, plot.max.y}}, kind_colors[sample.kind], 1)
	}
}
