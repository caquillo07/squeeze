package ui

import "core:math"

// A view of content that may be taller than it, with a scroll bar like the ones on macOS.
//
// The bar comes in two styles, and the system picks: normally it lies over the content, shows
// up while scrolling and fades away. With Input.scroll_bars_always it stays, in a track of its
// own next to the content.
//
// Sideways works the same, with procs of its own. Only the bars are shared: axis is 0 for x and 1
// for y, which is where that is in a Vec2.

Scroll :: struct {
	offset:       f32, // how far down the view is, or how far to the right
	content_size: f32, // its height, measured last frame, or its width

	// The bar
	shown_until:  f64, // Input.time
	visible:      bool,
	hot:          bool, // under the mouse, or being dragged
	dragging:     bool,
	grabbed_at:   f32, // where on the bar, from its start
}

ScrollBarSeconds :: 0.8 // how long the bar stays after the last movement
ScrollBarArea :: 14 // the strip that takes the mouse, and the track when the bar is always there
ScrollBarMargin :: 3 // to the edges of the view

// Shows content that may be taller than view. Cut the content from the returned rect, then
// pass what is left of it to end_scroll, which is how the height gets measured. The
// returned rect is padding narrower on both sides.
//
// s is also what names the bar, so it has to stay where it is in memory.
begin_scroll :: proc(c: ^Context, view: Rect, padding: f32, s: ^Scroll) -> Rect {
	Unbounded :: 1e9 // positions stay exact up to 16 million
	overflow := max(s.content_size - rect_size(view).y, 0)
	if rect_contains(view, c.input.mouse) && c.input.scroll.y != 0 {
		s.offset -= c.input.scroll.y * 24
		s.shown_until = c.input.time + ScrollBarSeconds
	}
	// The bar is on top of the content, so it asks for the mouse first.
	if s.visible && overflow > 0 {
		scroll_bar_input(c, view, s, overflow, 1)
	} else {
		s.hot = false
	}
	s.offset = clamp(s.offset, 0, overflow)

	push_clip(c, view)
	right := padding
	if c.input.scroll_bars_always && overflow > 0 {
		right = max(padding, ScrollBarArea)
	}
	top := view.min.y - math.round(s.offset)
	return {{view.min.x + padding, top}, {view.max.x - right, top + Unbounded}}
}

end_scroll :: proc(c: ^Context, view: Rect, s: ^Scroll, rest: Rect) {
	height := rest.min.y - (view.min.y - math.round(s.offset))
	if height != s.content_size {
		s.content_size = height
		request_frame(c)
	}
	if height > rect_size(view).y {
		scroll_bar_draw(c, view, s, 1)
	} else {
		s.visible = false
	}
	pop_clip(c)
}

// For content that is wider than the view. The width has to be known up front. Move the content to
// the left by s.offset, and call the other proc after drawing it.
//
// When the content is also taller, call these around begin_scroll and end_scroll, with a view that
// leaves out the other bar.
begin_scroll_sideways :: proc(c: ^Context, view: Rect, s: ^Scroll, width: f32) {
	s.content_size = width
	overflow := max(width - rect_size(view).x, 0)
	// Fingers never go straight down, so this takes more to the side than up or down.
	is_sideways := abs(c.input.scroll.x) > abs(c.input.scroll.y)
	if rect_contains(view, c.input.mouse) && is_sideways {
		s.offset += c.input.scroll.x * 24
		s.shown_until = c.input.time + ScrollBarSeconds
	}
	if s.visible && overflow > 0 {
		scroll_bar_input(c, view, s, overflow, 0)
	} else {
		s.hot = false
	}
	s.offset = clamp(s.offset, 0, overflow)
}

end_scroll_sideways :: proc(c: ^Context, view: Rect, s: ^Scroll) {
	if s.content_size > rect_size(view).x {
		scroll_bar_draw(c, view, s, 0)
	} else {
		s.visible = false
	}
}

@(private)
scroll_bar_id :: proc(s: ^Scroll) -> Id {
	return id("scroll_bar", int(uintptr(s)))
}

// Where the bar is, from its start to its end along the axis.
@(private)
scroll_bar_span :: proc(view: Rect, s: ^Scroll, axis: int) -> (start, size: f32) {
	MinSize :: 24
	view_size := rect_size(view)[axis]
	track_size := max(view_size - 2 * ScrollBarMargin, 0)
	size = clamp(track_size * view_size / s.content_size, min(MinSize, track_size), track_size)
	overflow := max(s.content_size - view_size, 1)
	start = view.min[axis] + ScrollBarMargin + (track_size - size) * clamp(s.offset / overflow, 0, 1)
	return start, size
}

// The strip along the edge of the view that the bar is in: on the right, or at the bottom.
@(private)
scroll_bar_track :: proc(view: Rect, axis: int) -> Rect {
	track := view
	track.min[1 - axis] = track.max[1 - axis] - ScrollBarArea
	return track
}

@(private)
scroll_bar_input :: proc(c: ^Context, view: Rect, s: ^Scroll, overflow: f32, axis: int) {
	signal := interact(c, scroll_bar_id(s), scroll_bar_track(view, axis))
	mouse := c.input.mouse[axis]
	start, size := scroll_bar_span(view, s, axis)
	view_size := rect_size(view)[axis]
	if signal.pressed {
		s.dragging = mouse >= start && mouse < start + size
		s.grabbed_at = mouse - start
		// Next to the bar, move by a page.
		if mouse < start {
			s.offset -= view_size
		} else if mouse >= start + size {
			s.offset += view_size
		}
	}
	if signal.held && s.dragging {
		travel := max(view_size - 2 * ScrollBarMargin - size, 1)
		s.offset = overflow * (mouse - s.grabbed_at - view.min[axis] - ScrollBarMargin) / travel
	}
	was_hot := s.hot
	s.hot = signal.hovered || signal.held
	if s.hot || was_hot {
		s.shown_until = c.input.time + ScrollBarSeconds
	}
}

@(private)
scroll_bar_draw :: proc(c: ^Context, view: Rect, s: ^Scroll, axis: int) {
	Width :: 8
	HotWidth :: 11
	bar_id := scroll_bar_id(s)
	always := c.input.scroll_bars_always
	shown := always || s.hot || c.input.time < s.shown_until
	if shown && !always && !s.hot {
		request_frame(c, s.shown_until - c.input.time)
	}
	opacity := animate(c, id("scroll_bar_opacity", int(bar_id)), 1 if shown else 0)
	s.visible = opacity > 0
	hot := animate(c, bar_id, 1 if s.hot else 0)
	if !s.visible {
		return
	}

	// The track is there when there is room for it, or when the mouse is on it.
	track := scroll_bar_track(view, axis)
	draw_rect(c, track, with_alpha(c.theme.scroll_track, opacity * (1 if always else hot)))

	start, size := scroll_bar_span(view, s, axis)
	width := math.lerp(f32(Width), f32(Width if always else HotWidth), hot)
	margin := (ScrollBarArea - width) / 2 if always else math.lerp(f32(ScrollBarMargin), 1.5, hot)
	bar: Rect
	bar.min[axis], bar.max[axis] = start, start + size
	bar.max[1 - axis] = track.max[1 - axis] - margin
	bar.min[1 - axis] = bar.max[1 - axis] - width
	color := color_mix(c.theme.scroll_bar, c.theme.scroll_bar_hot, hot)
	draw_rect(c, bar, with_alpha(color, opacity), width / 2)
}
