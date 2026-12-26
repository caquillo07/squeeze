package ui

import "core:math"

// A view of content that may be taller than it, with a scroll bar like the ones on macOS.
//
// The bar comes in two styles, and the system picks: normally it lies over the content, shows
// up while scrolling and fades away. With Input.scroll_bars_always it stays, in a track of its
// own next to the content.

Scroll :: struct {
	offset:         f32, // how far down the view is
	content_height: f32, // measured last frame

	// The bar
	shown_until:    f64, // Input.time
	visible:        bool,
	hot:            bool, // under the mouse, or being dragged
	dragging:       bool,
	grabbed_at:     f32, // where on the bar, from its top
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
	overflow := max(s.content_height - rect_size(view).y, 0)
	if rect_contains(view, c.input.mouse) && c.input.scroll.y != 0 {
		s.offset -= c.input.scroll.y * 24
		s.shown_until = c.input.time + ScrollBarSeconds
	}
	// The bar is on top of the content, so it asks for the mouse first.
	if s.visible && overflow > 0 {
		scroll_bar_input(c, view, s, overflow)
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
	if height != s.content_height {
		s.content_height = height
		request_frame(c)
	}
	if height > rect_size(view).y {
		scroll_bar_draw(c, view, s)
	} else {
		s.visible = false
	}
	pop_clip(c)
}

@(private)
scroll_bar_id :: proc(s: ^Scroll) -> Id {
	return id("scroll_bar", int(uintptr(s)))
}

// Where the bar is, from top to bottom.
@(private)
scroll_bar_span :: proc(view: Rect, s: ^Scroll) -> (top, height: f32) {
	MinHeight :: 24
	view_height := rect_size(view).y
	track_height := max(view_height - 2 * ScrollBarMargin, 0)
	height = clamp(track_height * view_height / s.content_height, min(MinHeight, track_height), track_height)
	overflow := max(s.content_height - view_height, 1)
	top = view.min.y + ScrollBarMargin + (track_height - height) * clamp(s.offset / overflow, 0, 1)
	return top, height
}

@(private)
scroll_bar_input :: proc(c: ^Context, view: Rect, s: ^Scroll, overflow: f32) {
	area := view
	area.min.x = area.max.x - ScrollBarArea
	signal := interact(c, scroll_bar_id(s), area)
	mouse := c.input.mouse.y
	top, height := scroll_bar_span(view, s)
	if signal.pressed {
		s.dragging = mouse >= top && mouse < top + height
		s.grabbed_at = mouse - top
		// Next to the bar, move by a page.
		if mouse < top {
			s.offset -= rect_size(view).y
		} else if mouse >= top + height {
			s.offset += rect_size(view).y
		}
	}
	if signal.held && s.dragging {
		travel := max(rect_size(view).y - 2 * ScrollBarMargin - height, 1)
		s.offset = overflow * (mouse - s.grabbed_at - view.min.y - ScrollBarMargin) / travel
	}
	was_hot := s.hot
	s.hot = signal.hovered || signal.held
	if s.hot || was_hot {
		s.shown_until = c.input.time + ScrollBarSeconds
	}
}

@(private)
scroll_bar_draw :: proc(c: ^Context, view: Rect, s: ^Scroll) {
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
	track := view
	track.min.x = track.max.x - ScrollBarArea
	draw_rect(c, track, with_alpha(c.theme.scroll_track, opacity * (1 if always else hot)))

	top, height := scroll_bar_span(view, s)
	width := math.lerp(f32(Width), f32(Width if always else HotWidth), hot)
	right := view.max.x - ((ScrollBarArea - width) / 2 if always else math.lerp(f32(ScrollBarMargin), 1.5, hot))
	color := color_mix(c.theme.scroll_bar, c.theme.scroll_bar_hot, hot)
	draw_rect(c, {{right - width, top}, {right, top + height}}, with_alpha(color, opacity), width / 2)
}
