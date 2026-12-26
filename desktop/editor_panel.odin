package main

import "../core/ui"

// The panel that lies over the editor while there is something to pick from a list: a field to
// type in, rows, and a line at the bottom. What is in them is up to editor_symbols.odin and
// editor_search.odin.

Editor_Panel :: enum {
	Closed,
	Symbols, // by a name that is typed
	Pick, // between a few places that declare the same name
	Search, // text in the project
}

List_Panel :: struct {
	query:         ui.Text_Field,
	selected:      int,
	scroll:        ui.Scroll,
	show_selected: bool, // scroll to it on the next frame
}

PanelField :: "panel_field" // the name that has the focus while a panel is open
PanelFieldHeight :: 44
PanelRowHeight :: 26
PanelRows :: 14
PanelFooterHeight :: 28

editor_open_panel :: proc(c: ^ui.Context, e: ^Editor, panel: Editor_Panel) {
	if e.panel == .Search && panel != .Search {
		text_search_close(&e.search.text)
	}
	e.panel = panel
	ui.take_focus(c, ui.id(EditorText if panel == .Closed else PanelField))
	ui.request_frame(c)
}

// Draw it last, because it lies over everything else.
editor_draw_panel :: proc(c: ^ui.Context, e: ^Editor, area: ui.Rect) {
	switch e.panel {
	case .Closed:
	case .Symbols, .Pick:
		symbols_panel(c, e, area)
	case .Search:
		search_panel(c, e, area)
	}
}

Panel_Key :: enum {
	None,
	Enter,
	Escape,
	Paste,
}

// Moves through count rows. The keys that are left for the panel itself come back, and typing goes
// to the field.
panel_keys :: proc(c: ^ui.Context, p: ^List_Panel, count: int) -> (key: Panel_Key) {
	last := max(count - 1, 0)
	for press in ui.focused_keys(c, ui.id(PanelField)) {
		#partial switch press.key {
		case .Up:
			p.selected = max(p.selected - 1, 0)
		case .Down:
			p.selected = min(p.selected + 1, last)
		case .Page_Up:
			p.selected = max(p.selected - PanelRows, 0)
		case .Page_Down:
			p.selected = min(p.selected + PanelRows, last)
		case .Enter:
			key = .Enter
			continue
		case .Escape:
			return .Escape
		case .V:
			if .Shortcut in press.modifiers {
				key = .Paste
			}
			continue
		case:
			continue
		}
		p.show_selected = true
	}
	return key
}

// Draws the empty panel. Returns false when there was a click next to it, which closes it.
panel_frame :: proc(c: ^ui.Context, area: ui.Rect, width: f32, rows: int) -> (panel: ui.Rect, ok: bool) {
	height := f32(PanelFieldHeight + rows * PanelRowHeight + PanelFooterHeight)
	left := ui.rect_center(area).x - width / 2
	top := area.min.y + 64
	panel = {{max(left, area.min.x + 12), top}, {min(left + width, area.max.x - 12), top + height}}
	if c.input.mouse_pressed && !ui.rect_contains(panel, c.input.mouse) {
		return panel, false
	}
	ui.draw_shadow(c, ui.rect_inset(panel, {-4, -4}), c.theme.shadow, PanelRadius, 24)
	ui.draw_rect(c, panel, c.theme.background, PanelRadius)
	ui.draw_border(c, panel, c.theme.control_hot, PanelRadius)
	return panel, true
}

// The rows are first ..= last, and content goes to panel_row and end_panel_rows.
begin_panel_rows :: proc(
	c: ^ui.Context,
	p: ^List_Panel,
	area: ui.Rect,
	count: int,
) -> (
	content: ui.Rect,
	first, last: int,
) {
	height := ui.rect_size(area).y
	if p.show_selected {
		p.show_selected = false
		top := f32(p.selected * PanelRowHeight)
		p.scroll.offset = clamp(p.scroll.offset, top + PanelRowHeight - height, top)
	}
	p.scroll.content_size = f32(count * PanelRowHeight)
	content = ui.begin_scroll(c, area, 0, &p.scroll)
	first = int((area.min.y - content.min.y) / PanelRowHeight)
	last = min(first + int(height / PanelRowHeight), count - 1)
	return content, first, last
}

// Draws what is behind row i. The mouse selects it, and a click also chooses it.
panel_row :: proc(c: ^ui.Context, p: ^List_Panel, area, content: ui.Rect, i: int) -> (row: ui.Rect, is_clicked: bool) {
	top := content.min.y + f32(i * PanelRowHeight)
	row = {{area.min.x, top}, {area.max.x, top + PanelRowHeight}}
	signal := ui.interact(c, ui.id("panel_row", i), row)
	if signal.pressed {
		p.selected = i
	}
	if i == p.selected || signal.hovered {
		ui.draw_rect(c, ui.rect_inset(row, {6, 0}), c.theme.accent if i == p.selected else c.theme.control, 5)
	}
	return ui.rect_inset(row, {14, 0}), signal.clicked
}

end_panel_rows :: proc(c: ^ui.Context, p: ^List_Panel, area, content: ui.Rect) {
	rest := content
	rest.min.y += p.scroll.content_size
	ui.end_scroll(c, area, &p.scroll, rest)
}
