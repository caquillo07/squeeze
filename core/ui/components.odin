package ui

import "core:math"

// Ready-made controls. Each one is an ordinary procedure over draw_* and interact, with
// nothing private, so a screen that needs something different can copy one and change it.

ControlRadius :: 6

// Returns true on the frame it was clicked.
button :: proc(c: ^Context, id: Id, r: Rect, label: string) -> bool {
	s := interact(c, id, r)
	draw_control(c, id, r, s)
	draw_text(c, r, .Strong, c.theme.text, label, .Center)
	return s.clicked
}

// The background of anything that looks like a button.
draw_control :: proc(c: ^Context, id: Id, r: Rect, s: Signal) {
	hover := animate(c, id, 1 if s.hovered || s.held else 0)
	color := color_mix(c.theme.control, c.theme.control_hot, hover)
	if s.held {
		color = c.theme.control_held
	}
	draw_shadow(c, rect_inset(r, {0, -1}), with_alpha(c.theme.shadow, 0.5), ControlRadius, 2)
	draw_rect(c, r, color, ControlRadius)
	draw_border(c, r, c.theme.separator, ControlRadius)
}

// A switch. Returns true on the frame it changed.
toggle :: proc(c: ^Context, id: Id, r: Rect, on: ^bool) -> bool {
	s := interact(c, id, r)
	if s.clicked {
		on^ = !on^
	}
	t := animate(c, id, 1 if on^ else 0)
	radius := rect_size(r).y / 2
	draw_rect(c, r, color_mix(c.theme.control, c.theme.accent, t), radius)

	knob_size := rect_size(r).y - 4
	travel := rect_size(r).x - 4 - knob_size
	knob_min := r.min + {2 + travel * t, 2}
	knob := Rect{knob_min, knob_min + knob_size}
	draw_shadow(c, rect_inset(knob, {0, -1}), c.theme.shadow, knob_size / 2, 2)
	draw_rect(c, knob, c.theme.knob, knob_size / 2)
	return s.clicked
}

// Drag or click anywhere in r to set value, from low to high. Returns true while it changes.
slider :: proc(c: ^Context, id: Id, r: Rect, value: ^f64, low, high: f64) -> bool {
	KnobSize :: 14
	s := interact(c, id, r)
	left := r.min.x + KnobSize / 2
	width := max(rect_size(r).x - KnobSize, 1)

	changed := false
	if s.held {
		t := clamp((c.input.mouse.x - left) / width, 0, 1)
		new_value := low + (high - low) * f64(t)
		changed = new_value != value^
		value^ = new_value
	}

	t := f32(clamp((value^ - low) / (high - low), 0, 1)) if high > low else 0
	center := rect_center(r)
	knob_x := left + width * t
	track := Rect{{r.min.x, center.y - 2}, {r.max.x, center.y + 2}}
	draw_rect(c, track, c.theme.control, 2)
	draw_rect(c, {track.min, {knob_x, track.max.y}}, c.theme.accent, 2)

	knob := Rect{{knob_x, center.y} - KnobSize / 2, {knob_x, center.y} + KnobSize / 2}
	draw_shadow(c, rect_inset(knob, {0, -1}), c.theme.shadow, KnobSize / 2, 3)
	draw_rect(c, knob, c.theme.knob, KnobSize / 2)
	return changed
}

Side :: enum {
	Left,
	Right,
	Bottom,
}

// An edge the user drags to resize the panel on the given side of it. r is the thin
// line that gets drawn; the area that can be grabbed is wider. Call it before the
// widgets in the panels next to it, so the edge wins where they overlap.
splitter :: proc(c: ^Context, id: Id, r: Rect, side: Side, size: ^f32, low, high: f32) {
	GrabMargin :: 4
	vertical := side != .Bottom
	grab := rect_inset(r, {-GrabMargin, 0} if vertical else {0, -GrabMargin})
	s := interact(c, id, grab, .Resize_X if vertical else .Resize_Y)
	if s.held {
		// Follow the pointer instead of adding up movement, so the edge can't drift away
		// from it after hitting a limit.
		center := rect_center(r)
		switch side {
		case .Left:
			size^ += c.input.mouse.x - center.x
		case .Right:
			size^ -= c.input.mouse.x - center.x
		case .Bottom:
			size^ -= c.input.mouse.y - center.y
		}
		size^ = math.round(clamp(size^, low, high))
	}
	highlight := animate(c, id, 1 if s.hovered || s.held else 0)
	draw_rect(c, r, color_mix(c.theme.separator, c.theme.accent, highlight))
}

Scroll :: struct {
	offset:         f32, // how far down the view is
	content_height: f32, // measured last frame
}

// Shows content that may be taller than view. Cut the content from the returned rect, then
// pass what is left of it to end_scroll, which is how the height gets measured. The
// returned rect is padding narrower on both sides, which leaves room for the scroll bar.
begin_scroll :: proc(c: ^Context, view: Rect, padding: f32, s: ^Scroll) -> Rect {
	Unbounded :: 100_000
	overflow := max(s.content_height - rect_size(view).y, 0)
	if rect_contains(view, c.input.mouse) {
		s.offset -= c.input.scroll.y * 24
	}
	s.offset = clamp(s.offset, 0, overflow)
	push_clip(c, view)
	top := view.min.y - math.round(s.offset)
	return {{view.min.x + padding, top}, {view.max.x - padding, top + Unbounded}}
}

end_scroll :: proc(c: ^Context, view: Rect, s: ^Scroll, rest: Rect) {
	pop_clip(c)
	height := rest.min.y - (view.min.y - math.round(s.offset))
	if height != s.content_height {
		s.content_height = height
		request_frame(c)
	}
	view_height := rect_size(view).y
	if height > view_height {
		// Only a hint of where the view is; it can't be dragged.
		bar_height := view_height * view_height / height
		y := view.min.y + s.offset / height * view_height
		draw_rect(c, {{view.max.x - 6, y}, {view.max.x - 3, y + bar_height}}, c.theme.control, 1.5)
	}
}
