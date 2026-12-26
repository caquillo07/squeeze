package main

import "../core/ui"
import "core:fmt"
import vmem "core:mem/virtual"
import "core:strings"

// A code editor screen, to see how far the UI library gets. The file tree
// (editor_tree.odin), the text (editor_view.odin) and saving it (editor_files.odin) are real.
// Everything around them is made up, except for names and the numbers in the status bar that
// come from the open file.

Editor :: struct {
	tree:          Tree,
	tree_open:     bool,
	tree_width:    f32,
	document:      ^Document, // on screen; nil before the first file
	documents:     [dynamic]^Document, // that one, and those that were left without saving
	symbols:       Symbols, // see editor_symbols.odin
	vim:           Vim, // see editor_vim.odin
	watch:         ^File_Watch, // of the documents
	was_focused:   bool, // the window

	// Said in the status bar.
	message:       string,
	message_arena: vmem.Arena,
	message_until: f64, // Input.time

	// Until then, asking once more to quit or to close a document drops what is not saved.
	quit_until:    f64,
	close_until:   f64,
}

EditorTheme :: ui.Theme {
	background     = {38, 40, 44, 255},
	panel          = {25, 26, 28, 255},
	control        = {58, 60, 64, 255},
	control_hot    = {68, 70, 75, 255},
	control_held   = {50, 52, 56, 255},
	knob           = {240, 240, 243, 255},
	separator      = {255, 255, 255, 20},
	scroll_bar     = {255, 255, 255, 40},
	scroll_bar_hot = {255, 255, 255, 90},
	scroll_track   = {255, 255, 255, 12},
	shadow         = {0, 0, 0, 110},
	text           = {209, 211, 217, 255},
	text_dim       = {137, 139, 144, 255},
	text_faint     = {112, 114, 118, 255},
	accent         = {74, 102, 147, 255},
}

ToolbarHeight :: 43
StatusHeight :: 32
SideWidth :: 41 // the strips with icons
PanelGap :: 6
PanelRadius :: 10
PanelHeader :: 40

editor_init :: proc(e: ^Editor, folder: string) {
	tree_init(&e.tree, folder)
	e.tree_open = true
	e.tree_width = 344
	symbols_init(&e.symbols, folder)
	e.watch = file_watch_start(wake_app)
}

editor_open_file :: proc(e: ^Editor, path: string) {
	if e.document != nil {
		if e.document.path == path {
			return
		}
		vim_reset(&e.vim, e.document)
		if document_is_unsaved(e.document) {
			symbols_index_document(&e.symbols, e.document)
		} else {
			editor_close_document(e, e.document)
		}
	}
	for d in e.documents {
		if d.path == path {
			e.document = d
			return
		}
	}
	e.document = document_open(path)
	append(&e.documents, e.document)
	symbols_index_document(&e.symbols, e.document)
}

editor_close_document :: proc(e: ^Editor, d: ^Document) {
	for other, i in e.documents {
		if other == d {
			ordered_remove(&e.documents, i)
			break
		}
	}
	if e.document == d {
		vim_reset(&e.vim, d)
		e.document = nil
	}
	editor_forget_document(e, d)
}

editor_screen :: proc(c: ^ui.Context, e: ^Editor) {
	if c.next_focus == 0 {
		ui.take_focus(c, ui.id(TreeId))
	}

	editor_update_files(c, e)
	symbols_update(c, e)

	// While the panel for symbols is open, the mouse is only there for the panel.
	input := c.input
	if e.symbols.panel != .Closed {
		c.input.mouse = {-1000, -1000}
		c.input.mouse_pressed = false
		c.input.scroll = {}
	}

	screen := ui.Rect{{0, 0}, c.size}
	ui.draw_rect(c, screen, c.theme.background)
	draw_tint(c)
	editor_toolbar(c, e, ui.cut_top(&screen, ToolbarHeight))
	editor_status(c, e, ui.cut_bottom(&screen, StatusHeight))
	editor_left_icons(c, e, ui.cut_left(&screen, SideWidth))
	editor_right_icons(c, ui.cut_right(&screen, SideWidth))

	openness := ui.animate(c, ui.id("tree_open"), 1 if e.tree_open else 0)
	if openness > 0 {
		area := ui.cut_left(&screen, e.tree_width * openness)
		gap := ui.cut_left(&screen, PanelGap * openness)
		// The splitter draws its line, but here the gap is all there should be to see.
		middle := ui.rect_center(gap).x
		edge := ui.Rect{{middle, gap.min.y}, {middle, gap.max.y}}
		ui.splitter(c, ui.id("tree_splitter"), edge, .Left, &e.tree_width, 160, 700)

		// While it opens or closes, it slides.
		ui.push_clip(c, area)
		area.min.x = area.max.x - e.tree_width
		if file := editor_tree_panel(c, e, area); file != "" {
			editor_open_file(e, file)
			ui.take_focus(c, ui.id(EditorText))
			ui.request_frame(c)
		}
		ui.pop_clip(c)
	}
	editor_text_panel(c, e, screen)

	c.input = input
	if e.symbols.panel != .Closed {
		symbols_panel(c, e, {{0, 0}, c.size})
	}
}

// ── Real ────────────────────────────────────

@(private = "file")
editor_tree_panel :: proc(c: ^ui.Context, e: ^Editor, area: ui.Rect) -> (clicked_file: string) {
	ui.draw_rect(c, area, c.theme.panel, PanelRadius)
	rest := area
	header := ui.cut_top(&rest, PanelHeader)
	ui.draw_rect(c, ui.cut_top(&rest, 1), c.theme.background)
	ui.cut_left(&header, 12)
	ui.draw_text(c, header, .Strong, c.theme.text, "Project")
	arrow := ui.Vec2{header.min.x + ui.text_width(c, .Strong, "Project") + 11, ui.rect_center(header).y}
	draw_icon(c, .Chevron_Down, arrow, c.theme.text)
	return tree_view(c, &e.tree, rest, e.documents[:])
}

@(private = "file")
editor_text_panel :: proc(c: ^ui.Context, e: ^Editor, area: ui.Rect) {
	// Rects have one radius for all corners. So the part under the header is a rounded rect
	// that starts too high, and the header covers its top.
	ui.draw_rect(c, area, c.theme.panel, PanelRadius)
	rest := area
	header := ui.cut_top(&rest, PanelHeader)
	ui.draw_rect(c, {{rest.min.x, rest.min.y - PanelRadius}, rest.max}, editor_colors.background, PanelRadius)
	ui.draw_rect(c, {{header.min.x, header.max.y - PanelRadius}, header.max}, c.theme.panel)
	draw_icon(c, .More_Down, {header.max.x - 18, ui.rect_center(header).y}, c.theme.text)

	d := e.document
	if d == nil {
		ui.draw_text(c, rest, .Body, c.theme.text_faint, "Pick a file in the tree", .Center)
		return
	}
	if editor_tab(c, d, header) {
		if document_is_unsaved(d) && c.input.time >= e.close_until {
			e.close_until = c.input.time + ConfirmSeconds
			editor_say(e, c.input.time, fmt.tprintf("%s is not saved. Close it again to lose the changes", d.name))
			ui.request_frame(c)
			return
		}
		e.close_until = 0
		editor_close_document(e, d)
		ui.take_focus(c, ui.id(TreeId))
		ui.request_frame(c)
		return
	}
	if d.problem != "" {
		ui.draw_text(c, rest, .Body, c.theme.text_dim, d.problem, .Center)
		return
	}
	// Short of the bottom, so a full row of color doesn't cover the round corners.
	ui.cut_bottom(&rest, 4)
	if document_view(c, d, &e.vim, rest) {
		editor_go_to_definition(c, e)
	}
	if e.vim.wants_save {
		e.vim.wants_save = false
		d.disk.wants_save = true
		ui.request_frame(c)
	}
	draw_icon(c, .Check, {rest.max.x - 13, rest.min.y + 14}, {89, 158, 94, 255})
}

// Of the dot in the tab, and of the name in the tree.
UnsavedColor :: ui.Color{116, 173, 233, 255}

// Returns true when it was closed.
@(private = "file")
editor_tab :: proc(c: ^ui.Context, d: ^Document, header: ui.Rect) -> bool {
	TabBorder :: ui.Color{65, 67, 73, 255}
	left := header.min.x + 6
	middle := ui.rect_center(header).y
	name_width := ui.text_width(c, .Body, d.name)
	tab := ui.Rect{{left, middle - 14}, {left + 28 + name_width + 24, middle + 14}}
	ui.draw_rect(c, tab, c.theme.background, 6)
	ui.draw_border(c, tab, TabBorder, 6)
	draw_file_icon(c, d.name, {left + 16, middle})
	ui.draw_text(c, {{left + 28, tab.min.y}, tab.max}, .Body, ui.White, d.name)

	button := ui.rect_centered({{tab.max.x - 22, tab.min.y}, {tab.max.x - 2, tab.max.y}}, {18, 18})
	s := ui.interact(c, ui.id("close_tab"), button)
	if s.hovered {
		ui.draw_rect(c, button, c.theme.control_hot, 4)
	}
	center := ui.rect_center(button)
	if document_is_unsaved(d) && !s.hovered {
		ui.draw_rect(c, {center - 3.5, center + 3.5}, UnsavedColor, 3.5)
	} else {
		draw_icon(c, .Close, center, c.theme.text_dim)
	}
	return s.clicked
}

// ── Made up ─────────────────────────────────

// The toolbar's color comes in from the left and fades out to the right and down.
@(private = "file")
draw_tint :: proc(c: ^ui.Context) {
	Edge :: ui.Color{43, 52, 57, 255}
	Peak :: ui.Color{48, 62, 69, 255}
	Low :: ui.Color{43, 50, 55, 255}
	base := c.theme.background
	left := ui.draw_rect(c, {{0, 0}, {120, ToolbarHeight}}, Edge)
	left.colors = {Edge, Peak, Low, Peak}
	right := ui.draw_rect(c, {{120, 0}, {720, ToolbarHeight}}, Peak)
	right.colors = {Peak, base, Peak, base}
	ui.draw_gradient_down(c, {{0, ToolbarHeight}, {SideWidth, 180}}, Low, base)
}

@(private = "file")
editor_toolbar :: proc(c: ^ui.Context, e: ^Editor, area: ui.Rect) {
	Text :: ui.Color{152, 156, 162, 255}
	Faint :: ui.Color{77, 80, 85, 255}
	project := e.tree.entries[0].name
	middle := ui.rect_center(area).y

	bar := area
	ui.cut_left(&bar, 13)
	badge := ui.rect_centered(ui.cut_left(&bar, 20), {20, 20})
	ui.draw_gradient_down(c, badge, {74, 110, 150, 255}, {72, 90, 145, 255}, 4)
	ui.draw_text(
		c,
		badge,
		.Strong,
		{200, 212, 230, 255},
		strings.to_upper(project[:1], context.temp_allocator),
		.Center,
	)
	ui.cut_left(&bar, 6)
	toolbar_menu(c, &bar, project, Text)
	ui.cut_left(&bar, 28)
	draw_icon(c, .Branch, {bar.min.x + 8, middle}, Text)
	ui.cut_left(&bar, 22)
	toolbar_menu(c, &bar, "editor_screen", Text)

	// From the right edge to the left.
	icon_button(c, "settings", .Settings, ui.cut_right(&bar, SideWidth))
	if icon_button(c, "search", .Search, ui.cut_right(&bar, 38)) {
		symbols_open_search(c, e) // this one works
	}
	draw_icon(c, .Chevron_Down, {ui.cut_right(&bar, 24).min.x + 12, middle}, Text)
	ui.cut_right(&bar, 10)
	label := ui.cut_right(&bar, ui.text_width(c, .Body, "New session"))
	ui.draw_text(c, label, .Body, Text, "New session")
	draw_icon(c, .Spark, {ui.cut_right(&bar, 24).min.x + 10, middle}, Text)
	ui.cut_right(&bar, 60)
	icon_button(c, "more", .More_Down, ui.cut_right(&bar, 34))
	draw_icon(c, .Bug, ui.rect_center(ui.cut_right(&bar, 34)), Faint)
	draw_icon(c, .Play, ui.rect_center(ui.cut_right(&bar, 34)), Faint)
	ui.cut_right(&bar, 10)
	draw_icon(c, .Chevron_Down, {ui.cut_right(&bar, 16).min.x + 8, middle}, Text)
	label = ui.cut_right(&bar, ui.text_width(c, .Body, "Add configuration") + 6)
	ui.draw_text(c, label, .Body, Text, "Add configuration")
	ui.cut_right(&bar, 30)
	draw_icon(c, .Chevron_Down, {ui.cut_right(&bar, 16).min.x + 8, middle}, Text)
	draw_icon(c, .Gauge, ui.rect_center(ui.cut_right(&bar, 28)), Text)
}

@(private = "file")
toolbar_menu :: proc(c: ^ui.Context, bar: ^ui.Rect, label: string, color: ui.Color) {
	width := ui.text_width(c, .Body, label)
	ui.draw_text(c, ui.cut_left(bar, width), .Body, color, label)
	arrow := ui.cut_left(bar, 20)
	draw_icon(c, .Chevron_Down, ui.rect_center(arrow), color)
}

// Returns true when it was clicked.
@(private = "file")
icon_button :: proc(c: ^ui.Context, name: string, icon: Icon, area: ui.Rect, on := false) -> bool {
	r := ui.rect_centered(area, {30, 30})
	s := ui.interact(c, ui.id(name), r)
	if on || s.hovered {
		ui.draw_rect(c, r, c.theme.control, 6)
	}
	draw_icon(c, icon, ui.rect_center(r), {200, 202, 208, 255} if on else IconColor)
	return s.clicked
}

@(private = "file")
editor_left_icons :: proc(c: ^ui.Context, e: ^Editor, area: ui.Rect) {
	RowHeight :: 40
	strip := area
	strip.min.y -= 2
	if icon_button(c, "show_tree", .Folder, ui.cut_top(&strip, RowHeight), on = e.tree_open) {
		e.tree_open = !e.tree_open // this one works
	}
	icon_button(c, "modules", .Modules, ui.cut_top(&strip, RowHeight))
	icon_button(c, "commits", .Commits, ui.cut_top(&strip, RowHeight))
	icon_button(c, "pull_requests", .Pull_Request, ui.cut_top(&strip, RowHeight))
	icon_button(c, "layers", .Layers, ui.cut_top(&strip, RowHeight))
	divider := ui.rect_centered(ui.cut_top(&strip, 11), {24, 1})
	ui.draw_rect(c, divider, c.theme.control)
	icon_button(c, "structure", .Structure, ui.cut_top(&strip, RowHeight))
	icon_button(c, "more_left", .More, ui.cut_top(&strip, RowHeight))

	ui.cut_bottom(&strip, -4)
	icon_button(c, "branches", .Branch, ui.cut_bottom(&strip, RowHeight))
	icon_button(c, "problems", .Problems, ui.cut_bottom(&strip, RowHeight))
	icon_button(c, "terminal", .Terminal, ui.cut_bottom(&strip, RowHeight))
	icon_button(c, "services", .Services, ui.cut_bottom(&strip, RowHeight))
}

@(private = "file")
editor_right_icons :: proc(c: ^ui.Context, area: ui.Rect) {
	RowHeight :: 40
	strip := area
	strip.min.y -= 2
	bell := ui.cut_top(&strip, RowHeight)
	icon_button(c, "notifications", .Bell, bell)
	dot := ui.rect_center(bell) + {6.5, -6.5}
	ui.draw_rect(c, {dot - 3.5, dot + 3.5}, {74, 110, 180, 255}, 3.5)
	icon_button(c, "database", .Database, ui.cut_top(&strip, RowHeight))
	icon_button(c, "tasks", .Checklist, ui.cut_top(&strip, RowHeight))
}

// The breadcrumbs, the caret position, the line ending, what Tab inserts and Vim's mode are real.
// So is what comes in place of the blame: Vim's half-typed command, or that a definition isn't
// found.
@(private = "file")
editor_status :: proc(c: ^ui.Context, e: ^Editor, area: ui.Rect) {
	color := c.theme.text_faint
	bar := area
	middle := ui.rect_center(area).y
	ui.cut_left(&bar, 13)

	mode := ui.cut_right(&bar, 86)
	mode.max.x -= 12
	editor_vim_mode(c, e, mode)
	ui.cut_right(&bar, 14)
	draw_icon(c, .Unlocked, {ui.cut_right(&bar, 14).min.x + 7, middle}, color)

	items: [dynamic; 8]string
	if d := e.document; d != nil && d.problem == "" {
		line := document_line_at(d, d.caret) + 1
		low, high := document_selection(d)
		if low < high {
			append(&items, fmt.tprintf("%d selected", high - low))
		}
		append(&items, fmt.tprintf("%d:%d", line, document_column_at(d, d.caret) + 1))
		append(&items, "CRLF" if d.disk.is_crlf else "LF", "UTF-8", "Tab")
	}
	#reverse for item in items {
		ui.cut_right(&bar, 16)
		ui.draw_text(c, ui.cut_right(&bar, ui.text_width(c, .Body, item)), .Body, color, item)
	}
	ui.cut_right(&bar, 16)
	blame := "Blame: you, 2 hours ago"
	blame_color := color
	if left := e.message_until - c.input.time; left > 0 {
		blame, blame_color = e.message, c.theme.text
		ui.request_frame(c, left)
	}
	blame_width := ui.text_width(c, .Body, blame)
	if message := vim_message(&e.vim); message != "" {
		// Not narrower than what it covers, or the whole bar would jump with every key.
		blame_width = max(blame_width, ui.text_width(c, .Body, message))
		blame, blame_color = message, c.theme.text
	}
	ui.draw_text(c, ui.cut_right(&bar, blame_width), .Body, blame_color, blame, .Right)
	ui.cut_right(&bar, 16)
	ui.draw_text(c, ui.cut_right(&bar, ui.text_width(c, .Body, "up-to-date")), .Body, color, "up-to-date")
	ui.cut_right(&bar, 24)
	meters := ui.cut_right(&bar, 146)
	for full, i in ([?]f32{0.16, 0.24}) {
		track := ui.Rect{{meters.min.x, middle - 5 + f32(i) * 8}, {meters.max.x, middle - 1 + f32(i) * 8}}
		ui.draw_rect(c, track, {51, 53, 58, 255}, 2)
		track.max.x = track.min.x + 146 * full
		ui.draw_rect(c, track, c.theme.accent, 2)
	}
	ui.cut_right(&bar, 20)

	// The folders down to the open file.
	ui.push_clip(c, bar)
	folder := e.tree.entries[0]
	inside := strings.trim_prefix(e.document.path, folder.path) if e.document != nil else ""
	is_outside := e.document != nil && len(inside) == len(e.document.path) // a definition can be
	if !is_outside {
		box := ui.Vec2{bar.min.x + 5, middle}
		ui.draw_border(c, {box - 4, box + 4}, c.theme.accent, 1.5, 1)
		ui.cut_left(&bar, 13)
		ui.draw_text(c, ui.cut_left(&bar, ui.text_width(c, .Body, folder.name)), .Body, color, folder.name)
	}
	if e.document != nil {
		inside = strings.trim_prefix(inside, "/")
		for part in strings.split_iterator(&inside, "/") {
			draw_icon(c, .Chevron_Right, ui.rect_center(ui.cut_left(&bar, 26)), color)
			if inside == "" {
				draw_file_icon(c, part, {bar.min.x + 7, middle})
				ui.cut_left(&bar, 19)
			}
			ui.draw_text(c, ui.cut_left(&bar, ui.text_width(c, .Body, part)), .Body, color, part)
		}
	}
	ui.pop_clip(c)
}

// Shows Vim's mode. A click turns Vim on or off.
@(private = "file")
editor_vim_mode :: proc(c: ^ui.Context, e: ^Editor, area: ui.Rect) {
	v := &e.vim
	s := ui.interact(c, ui.id("vim_mode"), area)
	if s.clicked {
		if v.is_on && e.document != nil {
			vim_reset(v, e.document)
		}
		v.is_on = !v.is_on
	}
	background, color := c.theme.control, c.theme.text_dim
	if v.is_on {
		background, color = {74, 102, 147, 255}, {214, 222, 236, 255}
		if v.is_inserting {
			background, color = {101, 113, 74, 255}, {225, 230, 216, 255}
		} else if e.document != nil && e.document.selecting != .Between {
			background, color = {122, 84, 140, 255}, {232, 218, 238, 255}
		}
	}
	if s.hovered {
		color = ui.White
	}
	ui.draw_rect(c, area, background)
	ui.draw_text(c, area, .Body, color, vim_mode_name(v, e.document), .Center)
}
