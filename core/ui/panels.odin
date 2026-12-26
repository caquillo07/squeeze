package ui

import "core:math"

// Panels at the sides of a window that the user can resize, open and close.

Panel :: struct {
	size:   f32, // width or height when open
	open:   bool,
	scroll: Scroll, // for content that uses begin_scroll
}

// Cuts a resizable panel and its splitter off one side of the screen. While it opens or
// closes, the panel slides: its content keeps the full size and is clipped. Draw nothing in
// it when it isn't visible. Call this before the widgets in the panels next to it, because
// the splitter has to win the mouse.
cut_panel :: proc(
	c: ^Context,
	screen: ^Rect,
	name: string,
	panel: ^Panel,
	side: Side,
	low, high: f32,
) -> (
	content: Rect,
	visible: bool,
) {
	openness := animate(c, id(name), 1 if panel.open else 0)
	if openness == 0 {
		return {}, false
	}
	shown := math.round(panel.size * openness)
	strip, edge: Rect
	switch side {
	case .Left:
		strip = cut_left(screen, shown)
		edge = cut_left(screen, 1)
		content = strip
		content.min.x = content.max.x - panel.size
	case .Right:
		strip = cut_right(screen, shown)
		edge = cut_right(screen, 1)
		content = strip
		content.max.x = content.min.x + panel.size
	case .Bottom:
		strip = cut_bottom(screen, shown)
		edge = cut_bottom(screen, 1)
		content = strip
		content.max.y = content.min.y + panel.size
	}
	splitter(c, id(name, 1), edge, side, &panel.size, low, high)
	draw_rect(c, strip, c.theme.panel)
	return content, true
}

// Opens and closes a panel: a small picture of the window with that side filled in.
panel_button :: proc(c: ^Context, id: Id, r: Rect, side: Side, open: ^bool) {
	button_rect := rect_centered(r, {26, 24})
	s := interact(c, id, button_rect)
	if s.clicked {
		open^ = !open^
	}
	hover := animate(c, id, 1 if s.hovered else 0)
	draw_rect(c, button_rect, with_alpha(c.theme.control, hover), 5)

	color := c.theme.accent if open^ else c.theme.text_dim
	icon := rect_centered(button_rect, {16, 12})
	draw_border(c, icon, color, 2.5)
	inside := rect_inset(icon, {2, 2})
	pane: Rect
	switch side {
	case .Left:
		pane = cut_left(&inside, 4)
	case .Right:
		pane = cut_right(&inside, 4)
	case .Bottom:
		pane = cut_bottom(&inside, 3)
	}
	draw_rect(c, pane, color, 0.5)
}
