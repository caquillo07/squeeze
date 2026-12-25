package main

import "../core/ui"
import "core:fmt"
import "core:math"

// The right panel: what is in the picture (measured in picture.odin), and how the playback
// pipeline is doing (samples from clip.odin).

scopes_draw :: proc(c: ^ui.Context, p: ^Player, panel: ui.Rect) {
	view := ui.rect_inset(panel, {0, 6})
	area := ui.begin_scroll(c, view, PanelPadding, &p.scopes_panel.scroll)

	section_title(c, &area, "Waveform", "luma")
	waveform_draw(c, p, ui.cut_top(&area, 96))

	section_title(c, &area, "Histogram", "RGB")
	histogram_draw(c, &p.scopes, ui.cut_top(&area, 66))

	newest: Pipeline_Sample
	if p.history.count > 0 {
		newest = pipeline_history_get(&p.history, 0)
	}
	section_title(c, &area, "Queues")
	queue_row(c, &area, "Video packets", newest.video_packets, VideoPacketCapacity)
	queue_row(c, &area, "Audio packets", newest.audio_packets, AudioPacketCapacity)
	queue_row(c, &area, "Pictures", newest.pictures, PictureCapacity)

	section_title(c, &area, "A/V drift", fmt.tprintf("%+.1f ms", newest.drift_ms))
	drift_draw(c, &p.history, ui.cut_top(&area, 70))

	section_title(c, &area, "Decode time", fmt.tprintf("%.1f ms", newest.decode_ms))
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
	ui.draw_image(c, plot, ui.Texture(p.waveform.texture))
}

histogram_draw :: proc(c: ^ui.Context, scopes: ^Scopes, r: ui.Rect) {
	graph_background(c, r)
	plot := ui.rect_inset(r, {4, 4})
	size := ui.rect_size(plot)
	bin_width := size.x / HistogramBins
	channel_colors := [3]ui.Color{{255, 82, 82, 120}, {76, 217, 100, 120}, {72, 138, 255, 130}}
	for channel, i in scopes.histogram {
		for value, bin in channel {
			// Square root, so one flat area of sky doesn't push everything else to zero.
			x := plot.min.x + bin_width * f32(bin)
			top := plot.max.y - size.y * math.sqrt(value)
			ui.draw_rect(c, {{x, top}, {x + bin_width, plot.max.y}}, channel_colors[i])
		}
	}
}

queue_row :: proc(c: ^ui.Context, area: ^ui.Rect, label: string, value: f32, capacity: int) {
	row := ui.cut_top(area, RowHeight)
	ui.draw_text(c, ui.cut_left(&row, 92), .Body, c.theme.text_dim, label)
	ui.draw_text(
		c,
		ui.cut_right(&row, 42),
		.Caption,
		c.theme.text,
		fmt.tprintf("%d / %d", int(value), capacity),
		.Right,
	)
	ui.cut_right(&row, 6)

	track := ui.rect_centered(row, {ui.rect_size(row).x, 6})
	ui.draw_rect(c, track, c.theme.control, 3)
	fullness := ui.animate(c, ui.id(label), value / f32(capacity))
	color := c.theme.accent
	if value == 0 {
		// An empty queue is what makes playback stutter.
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
	for age in 0 ..< history.count {
		drift := clamp(pipeline_history_get(history, age).drift_ms, -RangeMs, RangeMs)
		point := ui.Vec2{plot.max.x - step * f32(age), center_y - drift * pixels_per_ms}
		if age > 0 {
			ui.draw_line(c, previous, point, {48, 209, 88, 255}, 1.5)
		}
		previous = point
	}
}

decode_time_draw :: proc(c: ^ui.Context, history: ^Pipeline_History, r: ui.Rect) {
	RangeMs :: 14
	Bars :: 80
	graph_background(c, r)
	plot := ui.rect_inset(r, {4, 4})
	size := ui.rect_size(plot)
	step := size.x / Bars
	for age in 0 ..< min(history.count, Bars) {
		sample := pipeline_history_get(history, age)
		right := plot.max.x - step * f32(age)
		top := plot.max.y - size.y * min(sample.decode_ms / RangeMs, 1)
		ui.draw_rect(c, {{right - step + 1, top}, {right, plot.max.y}}, kind_colors[sample.kind], 1)
	}
}
