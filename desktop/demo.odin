package main

import "../core/ui"
import "core:fmt"

// Everything core/ui can do, on one screen. To try something else, write a screen like this
// one and call it from app_update_and_render instead.

Demo :: struct {
	list_width: f32,
	list:       ui.Scroll,
	selected:   int, // row of the list
	clicks:     int,
	on:         bool,
	amount:     f64,
}

SectionGap :: 24
RowHeight :: 28

demo_init :: proc(d: ^Demo) {
	d.list_width = 220
	d.on = true
	d.amount = 0.6
}

demo_screen :: proc(c: ^ui.Context, d: ^Demo) {
	screen := ui.Rect{{0, 0}, c.size}
	ui.draw_rect(c, screen, c.theme.background)

	// The splitter goes first: its grab area reaches over what is on both sides.
	list := ui.cut_left(&screen, d.list_width)
	edge := ui.cut_left(&screen, 1)
	ui.splitter(c, ui.id("list_edge"), edge, .Left, &d.list_width, 140, 400)
	demo_list(c, d, list)

	area := ui.rect_inset(screen, {SectionGap, SectionGap})
	left := ui.cut_left(&area, (ui.rect_size(area).x - SectionGap) / 2)
	ui.cut_left(&area, SectionGap)
	right := area

	demo_text(c, &left)
	demo_colors(c, &left)
	demo_components(c, d, &right)
	demo_shapes(c, &right)
}

// A scrolling list. The rows are not a component: a widget of your own is interact, animate
// and a few draw calls.
demo_list :: proc(c: ^ui.Context, d: ^Demo, area: ui.Rect) {
	ui.draw_rect(c, area, c.theme.panel)
	content := ui.begin_scroll(c, area, 8, &d.list)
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
	ui.end_scroll(c, area, &d.list, content)
}

demo_title :: proc(c: ^ui.Context, area: ^ui.Rect, title: string) {
	ui.draw_text(c, ui.cut_top(area, RowHeight), .Title, c.theme.text, title)
}

demo_text :: proc(c: ^ui.Context, area: ^ui.Rect) {
	demo_title(c, area, "Text styles")
	for style in ui.Text_Style {
		row := ui.cut_top(area, RowHeight)
		ui.draw_text(c, ui.cut_left(&row, 90), .Body, c.theme.text_dim, fmt.tprint(style))
		ui.draw_text(c, row, style, c.theme.text, "Sphinx of black quartz 0123456789")
	}
	row := ui.cut_top(area, RowHeight)
	ui.draw_text(c, ui.cut_left(&row, 90), .Body, c.theme.text_dim, "Symbols")
	ui.draw_text(c, row, .Icon, c.theme.text, "· × ± µ – — − … → ▶ ◀ ◆")
	ui.cut_top(area, SectionGap)
}

demo_colors :: proc(c: ^ui.Context, area: ^ui.Rect) {
	demo_title(c, area, "Theme")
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
		{"shadow", c.theme.shadow},
		{"text", c.theme.text},
		{"text_dim", c.theme.text_dim},
		{"text_faint", c.theme.text_faint},
		{"accent", c.theme.accent},
	}
	for entry in colors {
		row := ui.cut_top(area, 24)
		swatch := ui.rect_inset(ui.cut_left(&row, 48), {0, 3})
		ui.draw_rect(c, swatch, entry.color, 4)
		ui.draw_border(c, swatch, c.theme.separator, 4)
		ui.cut_left(&row, 10)
		ui.draw_text(c, row, .Body, c.theme.text_dim, entry.name)
	}
}

demo_components :: proc(c: ^ui.Context, d: ^Demo, area: ^ui.Rect) {
	demo_title(c, area, "Components")

	row := demo_component_row(c, area, "button")
	if ui.button(c, ui.id("button"), ui.cut_left(&row, 90), "Click me") {
		d.clicks += 1
	}
	ui.cut_left(&row, 12)
	ui.draw_text(c, row, .Body, c.theme.text, fmt.tprintf("%d clicks", d.clicks))

	row = demo_component_row(c, area, "toggle")
	ui.toggle(c, ui.id("toggle"), ui.rect_centered(ui.cut_left(&row, 36), {36, 20}), &d.on)
	ui.cut_left(&row, 12)
	ui.draw_text(c, row, .Body, c.theme.text, "On" if d.on else "Off")

	row = demo_component_row(c, area, "slider")
	ui.slider(c, ui.id("slider"), ui.cut_left(&row, 160), &d.amount, 0, 1)
	ui.cut_left(&row, 12)
	ui.draw_text(c, row, .Body, c.theme.text, fmt.tprintf("%.2f", d.amount))

	row = demo_component_row(c, area, "splitter")
	ui.draw_text(c, row, .Body, c.theme.text, "Drag the right edge of the list")

	row = demo_component_row(c, area, "begin_scroll")
	ui.draw_text(c, row, .Body, c.theme.text, "Scroll the list")

	row = demo_component_row(c, area, "interact")
	ui.draw_text(c, row, .Body, c.theme.text, fmt.tprintf("Row %d is selected", d.selected + 1))
	ui.cut_top(area, SectionGap)
}

// Draws the name and returns where the component goes.
demo_component_row :: proc(c: ^ui.Context, area: ^ui.Rect, name: string) -> ui.Rect {
	row := ui.cut_top(area, RowHeight)
	ui.cut_top(area, 8)
	ui.draw_text(c, ui.cut_left(&row, 90), .Body, c.theme.text_dim, name)
	return row
}

demo_shapes :: proc(c: ^ui.Context, area: ^ui.Rect) {
	demo_title(c, area, "Shapes")
	shapes := ui.cut_top(area, 48)
	captions := ui.cut_top(area, 24)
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
