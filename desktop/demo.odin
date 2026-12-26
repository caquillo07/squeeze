package main

import "../core/ui"
import "core:fmt"
import "core:math"

// Everything core/ui can do, on one screen. To try something else, write a screen like this
// one and call it from app_update_and_render instead.

Demo :: struct {
	list:               ui.Panel,
	colors:             ui.Panel,
	shapes:             ui.Panel,
	selected:           int, // row of the list
	clicks:             int,
	on:                 bool,
	amount:             f64,
	scroll_bars_always: bool, // even if the system says otherwise
}

SectionGap :: 24
RowHeight :: 28

demo_init :: proc(d: ^Demo) {
	d.list = {
		size = 220,
		open = true,
	}
	d.colors = {
		size = 200,
		open = true,
	}
	d.shapes = {
		size = 130,
		open = true,
	}
	d.on = true
	d.amount = 0.6
}

demo_screen :: proc(c: ^ui.Context, d: ^Demo) {
	screen := ui.Rect{{0, 0}, c.size}
	ui.draw_rect(c, screen, c.theme.background)

	demo_toolbar(c, d, ui.cut_top(&screen, 38))
	ui.draw_rect(c, ui.cut_top(&screen, 1), c.theme.separator)
	if shapes, visible := ui.cut_panel(c, &screen, "shapes", &d.shapes, .Bottom, 60, 300); visible {
		demo_shapes(c, shapes)
	}
	if list, visible := ui.cut_panel(c, &screen, "list", &d.list, .Left, 140, 400); visible {
		demo_list(c, d, list)
	}
	if colors, visible := ui.cut_panel(c, &screen, "colors", &d.colors, .Right, 140, 400); visible {
		demo_colors(c, d, colors)
	}

	area := ui.rect_inset(screen, {SectionGap, 8})
	right := ui.cut_top(&area, 300)
	left := ui.cut_left(&right, (ui.rect_size(right).x - SectionGap) / 2)
	ui.cut_left(&right, SectionGap)
	demo_text(c, left)
	demo_components(c, d, right)

	demo_title(c, &area, "Drawing a graph")
	graphs := ui.cut_top(&area, 180)
	width := (ui.rect_size(graphs).x - 2 * SectionGap) / 3
	demo_line_graph(c, ui.cut_left(&graphs, width))
	ui.cut_left(&graphs, SectionGap)
	demo_bar_graph(c, ui.cut_left(&graphs, width))
	ui.cut_left(&graphs, SectionGap)
	demo_pointer_graph(c, graphs)
}

demo_toolbar :: proc(c: ^ui.Context, d: ^Demo, area: ui.Rect) {
	ui.draw_rect(c, area, c.theme.panel)
	bar := ui.rect_inset(area, {12, 0})
	// In the same order as the panels.
	ui.panel_button(c, ui.id("show_colors"), ui.cut_right(&bar, 28), .Right, &d.colors.open)
	ui.panel_button(c, ui.id("show_shapes"), ui.cut_right(&bar, 28), .Bottom, &d.shapes.open)
	ui.panel_button(c, ui.id("show_list"), ui.cut_right(&bar, 28), .Left, &d.list.open)
	ui.draw_text(c, bar, .Title, c.theme.text, "UI library demo")
}

// A scrolling list. The rows are not a component: a widget of your own is interact, animate
// and a few draw calls.
demo_list :: proc(c: ^ui.Context, d: ^Demo, area: ui.Rect) {
	content := ui.begin_scroll(c, area, 8, &d.list.scroll)
	ui.cut_top(&content, 8)
	for i in 0 ..< 40 {
		row := ui.cut_top(&content, RowHeight)
		id := ui.id("row", i)
		s := ui.interact(c, id, row)
		if s.clicked {
			d.selected = i
		}
		hover := ui.animate(c, id, 1 if s.hovered else 0)
		color := c.theme.accent if d.selected == i else ui.with_alpha(c.theme.control, hover)
		ui.draw_rect(c, row, color, ui.ControlRadius)
		ui.draw_text(c, ui.rect_inset(row, {8, 0}), .Body, c.theme.text, fmt.tprintf("Row %d", i + 1))
	}
	ui.cut_top(&content, 8)
	ui.end_scroll(c, area, &d.list.scroll, content)
}

demo_title :: proc(c: ^ui.Context, area: ^ui.Rect, title: string) {
	ui.draw_text(c, ui.cut_top(area, RowHeight), .Title, c.theme.text, title)
}

demo_text :: proc(c: ^ui.Context, r: ui.Rect) {
	area := r
	demo_title(c, &area, "Text styles")
	for style in ui.Text_Style {
		row := ui.cut_top(&area, RowHeight)
		ui.draw_text(c, ui.cut_left(&row, 90), .Body, c.theme.text_dim, fmt.tprint(style))
		ui.draw_text(c, row, style, c.theme.text, "Sphinx of black quartz 0123456789")
	}
	row := ui.cut_top(&area, RowHeight)
	ui.draw_text(c, ui.cut_left(&row, 90), .Body, c.theme.text_dim, "Symbols")
	ui.draw_text(c, row, .Icon, c.theme.text, "· × ± µ – — − … → ▶ ◀ ◆")
}

demo_colors :: proc(c: ^ui.Context, d: ^Demo, panel: ui.Rect) {
	area := ui.begin_scroll(c, panel, 12, &d.colors.scroll)
	demo_title(c, &area, "Theme")
	colors := [?]struct {
		name:  string,
		color: ui.Color,
	} {
		{"background", c.theme.background},
		{"panel", c.theme.panel},
		{"control", c.theme.control},
		{"control_hot", c.theme.control_hot},
		{"control_held", c.theme.control_held},
		{"knob", c.theme.knob},
		{"separator", c.theme.separator},
		{"scroll_bar", c.theme.scroll_bar},
		{"scroll_bar_hot", c.theme.scroll_bar_hot},
		{"scroll_track", c.theme.scroll_track},
		{"shadow", c.theme.shadow},
		{"text", c.theme.text},
		{"text_dim", c.theme.text_dim},
		{"text_faint", c.theme.text_faint},
		{"accent", c.theme.accent},
	}
	for entry in colors {
		row := ui.cut_top(&area, 24)
		swatch := ui.rect_inset(ui.cut_left(&row, 48), {0, 3})
		ui.draw_rect(c, swatch, entry.color, 4)
		ui.draw_border(c, swatch, c.theme.separator, 4)
		ui.cut_left(&row, 10)
		ui.draw_text(c, row, .Body, c.theme.text_dim, entry.name)
	}
	ui.end_scroll(c, panel, &d.colors.scroll, area)
}

demo_components :: proc(c: ^ui.Context, d: ^Demo, r: ui.Rect) {
	area := r
	demo_title(c, &area, "Components")

	row := demo_component_row(c, &area, "button")
	if ui.button(c, ui.id("button"), ui.cut_left(&row, 90), "Click me") {
		d.clicks += 1
	}
	ui.cut_left(&row, 12)
	ui.draw_text(c, row, .Body, c.theme.text, fmt.tprintf("%d clicks", d.clicks))

	row = demo_component_row(c, &area, "toggle")
	ui.toggle(c, ui.id("toggle"), ui.rect_centered(ui.cut_left(&row, 36), {36, 20}), &d.on)
	ui.cut_left(&row, 12)
	ui.draw_text(c, row, .Body, c.theme.text, "On" if d.on else "Off")

	row = demo_component_row(c, &area, "slider")
	ui.slider(c, ui.id("slider"), ui.cut_left(&row, 160), &d.amount, 0, 1)
	ui.cut_left(&row, 12)
	ui.draw_text(c, row, .Body, c.theme.text, fmt.tprintf("%.2f", d.amount))

	row = demo_component_row(c, &area, "panel_button")
	ui.draw_text(c, row, .Body, c.theme.text, "At the right end of the toolbar")

	row = demo_component_row(c, &area, "splitter")
	ui.draw_text(c, row, .Body, c.theme.text, "Drag the edge of a panel")

	row = demo_component_row(c, &area, "begin_scroll")
	ui.toggle(c, ui.id("scroll_bars"), ui.rect_centered(ui.cut_left(&row, 36), {36, 20}), &d.scroll_bars_always)
	ui.cut_left(&row, 12)
	ui.draw_text(c, row, .Body, c.theme.text, "Always show scroll bars")

	row = demo_component_row(c, &area, "interact")
	ui.draw_text(c, row, .Body, c.theme.text, fmt.tprintf("Row %d is selected", d.selected + 1))
}

// Draws the name and returns where the component goes.
demo_component_row :: proc(c: ^ui.Context, area: ^ui.Rect, name: string) -> ui.Rect {
	row := ui.cut_top(area, RowHeight)
	ui.cut_top(area, 8)
	ui.draw_text(c, ui.cut_left(&row, 90), .Body, c.theme.text_dim, name)
	return row
}

demo_shapes :: proc(c: ^ui.Context, r: ui.Rect) {
	area := ui.rect_inset(r, {12, 4})
	demo_title(c, &area, "Shapes")
	shapes := ui.cut_top(&area, 48)
	captions := ui.cut_top(&area, 24)
	for name, i in ([?]string{"rect", "border", "gradient", "shadow", "line"}) {
		shape := ui.rect_inset(ui.cut_left(&shapes, 80), {8, 4})
		ui.draw_text(c, ui.cut_left(&captions, 80), .Caption, c.theme.text_dim, name, .Center)
		switch i {
		case 0:
			ui.draw_rect(c, shape, c.theme.accent, 8)
		case 1:
			ui.draw_border(c, shape, c.theme.accent, 8, 2)
		case 2:
			ui.draw_gradient_down(c, shape, c.theme.accent, c.theme.panel, 8)
		case 3:
			ui.draw_shadow(c, shape, c.theme.accent, 8, 10)
		case 4:
			ui.draw_line(c, {shape.min.x, shape.max.y}, {shape.max.x, shape.min.y}, c.theme.accent, 3)
		}
	}
}

// ── Drawing a graph ─────────────────────────
//
// There is no graph component. A graph is a loop that turns each value into a place on the
// screen and draws something there. These are three of them, from simple to less simple.

demo_line_graph :: proc(c: ^ui.Context, r: ui.Rect) {
	Low :: 0
	High :: 10
	values := [?]f32{2, 3, 2.5, 4, 6, 5.5, 7, 6, 8, 9, 7.5, 8}

	ui.draw_rect(c, r, c.theme.panel, 6)
	plot := ui.rect_inset(r, {14, 14})
	size := ui.rect_size(plot)
	previous: ui.Vec2
	for value, i in values {
		// From data to screen. The first value is at the left edge and the last one at the
		// right. y points down on a screen, so go up from the bottom.
		x := plot.min.x + size.x * f32(i) / (len(values) - 1)
		y := plot.max.y - size.y * (value - Low) / (High - Low)
		point := ui.Vec2{x, y}
		if i > 0 {
			ui.draw_line(c, previous, point, c.theme.accent, 2)
		}
		previous = point
	}
}

demo_bar_graph :: proc(c: ^ui.Context, r: ui.Rect) {
	High :: 10
	Gap :: 6
	names := [?]string{"Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"}
	values := [?]f32{4, 6, 5, 8, 9, 3, 2}

	ui.draw_rect(c, r, c.theme.panel, 6)
	plot := ui.rect_inset(r, {14, 14})
	labels := ui.cut_bottom(&plot, 18)
	size := ui.rect_size(plot)
	width := size.x / len(values)
	for value, i in values {
		// Each bar gets the same share of the width, and stands on the bottom.
		left := plot.min.x + width * f32(i)
		top := plot.max.y - size.y * value / High
		ui.draw_rect(c, {{left + Gap / 2, top}, {left + width - Gap / 2, plot.max.y}}, c.theme.accent, 3)
		ui.draw_text(c, ui.cut_left(&labels, width), .Caption, c.theme.text_dim, names[i], .Center)
	}
}

// Shows the value under the pointer, which takes the step from data to screen backwards.
demo_pointer_graph :: proc(c: ^ui.Context, r: ui.Rect) {
	Low :: 0
	High :: 30
	values := [24]f32{11, 10, 10, 9, 9, 10, 12, 14, 17, 19, 21, 23, 24, 25, 25, 24, 23, 21, 19, 17, 15, 14, 13, 12}
	last := f32(len(values) - 1)

	ui.draw_rect(c, r, c.theme.panel, 6)
	plot := ui.rect_inset(r, {14, 14})
	header := ui.cut_top(&plot, 18)
	size := ui.rect_size(plot)

	points: [len(values)]ui.Vec2
	for value, i in values {
		points[i].x = plot.min.x + size.x * f32(i) / last
		points[i].y = plot.max.y - size.y * (value - Low) / (High - Low)
	}
	for i in 1 ..< len(points) {
		ui.draw_line(c, points[i - 1], points[i], c.theme.accent, 2)
	}

	if !ui.interact(c, ui.id("pointer_graph"), r).hovered {
		ui.draw_text(c, header, .Caption, c.theme.text_dim, "Move the pointer over it")
		return
	}
	// From screen to data: how far along the plot the pointer is, as an index.
	along := (c.input.mouse.x - plot.min.x) / size.x
	index := int(math.round(clamp(along, 0, 1) * last))
	point := points[index]
	ui.draw_rect(c, {{point.x - 0.5, plot.min.y}, {point.x + 0.5, plot.max.y}}, c.theme.text_faint)
	ui.draw_rect(c, {point - 4, point + 4}, c.theme.text, 4)
	ui.draw_text(c, header, .Caption, c.theme.text, fmt.tprintf("%02d:00  %.0f degrees", index, values[index]))
}
