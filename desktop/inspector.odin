package main

import "../core/ui"
import "core:fmt"

// The left panel: everything known about the frame on screen, and the switches for what is
// drawn over the video.

inspector_draw :: proc(c: ^ui.Context, p: ^Player, panel: ui.Rect) {
	view := ui.rect_inset(panel, {0, 6})
	area := ui.begin_scroll(c, view, PanelPadding, &p.inspector.scroll)
	clip := p.clip

	section_title(c, &area, "Frame")
	inspect_frame(c, p, &area, p.frame, 0)

	if p.selected >= 0 {
		section_title(c, &area, "Pinned frame", "Esc unpins")
		inspect_frame(c, p, &area, p.selected, 1)
	}

	gop := int(clip.frames[p.frame].gop)
	gop_start := clip.keyframes[gop]
	gop_end := clip_gop_end(clip, gop)
	gop_bytes: u32
	for frame in clip.frames[gop_start:gop_end] {
		gop_bytes += frame.size
	}
	section_title(c, &area, "GOP")
	inspector_row(c, p, &area, "Number", fmt.tprintf("%d of %d", gop + 1, len(clip.keyframes)))
	inspector_row(c, p, &area, "Position", fmt.tprintf("%d of %d", p.frame - gop_start + 1, gop_end - gop_start))
	inspector_row(c, p, &area, "Size", format_size(gop_bytes))

	section_title(c, &area, "Stream")
	inspector_row(c, p, &area, "Video", clip.video_codec)
	inspector_row(c, p, &area, "Audio", clip.audio_codec)
	if clip.sound_tracks > 1 {
		inspector_row(c, p, &area, "Audio track", fmt.tprintf("%d of %d", clip.sound_track, clip.sound_tracks))
	}
	inspector_row(c, p, &area, "Size", fmt.tprintf("%d × %d", clip.width, clip.height), 1)
	inspector_row(c, p, &area, "Format", clip.pixel_format)
	inspector_row(c, p, &area, "Color", clip.color)
	inspector_row(c, p, &area, "Rate", fmt.tprintf("%.3f fps average", clip.fps))
	inspector_row(c, p, &area, "Bitrate", fmt.tprintf("%.2f Mb/s", f64(clip.bytes) * 8 / clip_duration(clip) / 1e6))
	if clip.rotation != 0 {
		inspector_row(c, p, &area, "Rotated", fmt.tprintf("%d degrees", clip.rotation))
	}
	if clip.hidden_frames > 0 {
		inspector_row(c, p, &area, "Hidden frames", fmt.tprintf("%d", clip.hidden_frames))
	}

	section_title(c, &area, "Overlays")
	overlay_row(c, p, &area, "Frame info", &p.overlays.hud)
	overlay_row(c, p, &area, "False color", &p.overlays.false_color)
	overlay_row(c, p, &area, "Zebras", &p.overlays.zebras)
	ui.end_scroll(c, view, &p.inspector.scroll, area)
}

// Instance keeps the rows of two frames shown at once apart.
inspect_frame :: proc(c: ^ui.Context, p: ^Player, area: ^ui.Rect, frame, instance: int) {
	info := p.clip.frames[frame]
	pts := ticks_to_seconds(p.clip, info.pts)
	dts := ticks_to_seconds(p.clip, info.dts)

	row := inspector_row(c, p, area, "Type", kind_description(info), instance)
	ui.draw_rect(c, {{row.min.x + 34, row.min.y + 7}, {row.min.x + 41, row.min.y + 14}}, kind_colors[info.kind], 2)
	inspector_row(c, p, area, "Number", fmt.tprintf("%d", frame), 10 + instance)
	inspector_row(c, p, area, "PTS", fmt.tprintf("%.3f s", pts), instance)
	inspector_row(c, p, area, "DTS", fmt.tprintf("%.3f s", dts), instance)
	inspector_row(c, p, area, "PTS − DTS", fmt.tprintf("%.1f ms", (pts - dts) * 1000), instance)
	inspector_row(c, p, area, "Packet", fmt.tprintf("%d bytes", info.size), instance)
}

kind_description :: proc(info: Frame_Info) -> string {
	switch info.kind {
	case .Unknown:
		return "unknown"
	case .I:
		return "I, keyframe" if info.keyframe else "I, not a keyframe"
	case .P:
		return "P, predicted"
	case .B:
		return "B, bidirectional"
	}
	return ""
}

section_title :: proc(c: ^ui.Context, area: ^ui.Rect, title: string, hint := "") {
	row := ui.cut_top(area, SectionHeight)
	ui.draw_text(c, row, .Strong, c.theme.text, title)
	ui.draw_text(c, row, .Caption, c.theme.text_faint, hint, .Right)
}

// A label and a value. Clicking the row copies the value. Returns the row's rect.
inspector_row :: proc(c: ^ui.Context, p: ^Player, area: ^ui.Rect, label, value: string, instance := 0) -> ui.Rect {
	CopiedSeconds :: 0.9
	row := ui.cut_top(area, RowHeight)
	id := ui.id(label, instance)
	s := ui.interact(c, id, row, .Hand)
	if s.hovered {
		ui.draw_rect(c, ui.rect_inset(row, {-6, 0}), ui.with_alpha(c.theme.control, 0.6), 4)
	}
	if s.clicked {
		clipboard_set(value)
		p.copied = id
		p.copied_until = p.now + CopiedSeconds
	}
	ui.draw_text(c, row, .Body, c.theme.text_dim, label)
	if p.copied == id && p.now < p.copied_until {
		ui.draw_text(c, row, .Body, c.theme.accent, "Copied", .Right)
	} else {
		ui.draw_text(c, row, .Body, c.theme.text, value, .Right)
	}
	return row
}

overlay_row :: proc(c: ^ui.Context, p: ^Player, area: ^ui.Rect, label: string, on: ^bool) {
	row := ui.cut_top(area, 26)
	ui.draw_text(c, row, .Body, c.theme.text_dim, label)
	switch_rect := ui.rect_centered(ui.cut_right(&row, 32), {32, 18})
	if ui.toggle(c, ui.id(label), switch_rect, on) {
		p.overlays_changed = true
	}
}
