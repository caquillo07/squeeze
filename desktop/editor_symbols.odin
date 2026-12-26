package main

import "../core/index"
import "../core/ui"
import "core:fmt"
import vmem "core:mem/virtual"
import "core:os"
import "core:strings"

// Going to where something is declared: by typing a part of its name (Shortcut+O), or from the
// name under the caret (Shortcut+B, or a click with Shortcut held). core/index knows where
// things are; this asks it, and shows a list when there is something to pick from.

Symbols :: struct {
	code_index:    index.Index,
	was_focused:   bool, // the window
	panel:         Symbols_Panel,
	query:         ui.Text_Field,
	name:          string, // in Pick: what the places are for
	places:        []index.Place, // in the list, best first
	count:         int, // how many there are when they don't all fit in the list
	arena:         vmem.Arena, // owns name and places
	passes:        int, // of the index, when places was filled
	selected:      int,
	scroll:        ui.Scroll,
	show_selected: bool, // scroll to it on the next frame

	// Said in the status bar, when there is nowhere to go.
	message:       string,
	message_arena: vmem.Arena,
	message_until: f64, // Input.time
}

Symbols_Panel :: enum {
	Closed,
	Search, // by a name that is typed
	Pick, // between a few places with the same name
}

SymbolQuery :: "symbol_query" // the name that has the focus while the panel is open

symbols_init :: proc(s: ^Symbols, folder: string) {
	odin_root := os.get_env("ODIN_ROOT", context.temp_allocator)
	if odin_root == "" {
		odin_root = ODIN_ROOT // of the compiler this was built with
	}
	index.start(&s.code_index, folder, strings.trim_suffix(odin_root, "/"), wake_app)
}

// ── Keeping the index and the editor together ───

// The index has to go by what is in the editor, or it would send the caret to where something
// is on disk.
symbols_index_document :: proc(s: ^Symbols, d: ^Document) {
	if d != nil && d.is_odin && d.problem == "" {
		index.set_text(&s.code_index, d.path, string(d.text[:]))
	}
}

symbols_forget_document :: proc(s: ^Symbols, d: ^Document) {
	if d.is_odin {
		index.forget_text(&s.code_index, d.path)
	}
}

// Call it first thing in a frame: it takes the keys that work everywhere.
symbols_update :: proc(c: ^ui.Context, e: ^Editor) {
	s := &e.symbols
	// Files change on disk while the user is somewhere else. So look when they come back, and
	// never in between.
	if c.input.window_focused && !s.was_focused {
		index.refresh(&s.code_index)
	}
	s.was_focused = c.input.window_focused

	for press in c.input.keys {
		if .Shortcut not_in press.modifiers {
			continue
		}
		if press.key == .O {
			symbols_open_search(c, e)
		} else if press.key == .B {
			editor_go_to_definition(c, e)
		}
	}
}

// ── Going there ─────────────────────────────

symbols_open_search :: proc(c: ^ui.Context, e: ^Editor) {
	s := &e.symbols
	symbols_index_document(s, e.document)
	index.refresh(&s.code_index)
	s.panel = .Search
	ui.text_field_clear(&s.query)
	symbols_search(s)
	ui.take_focus(c, ui.id(SymbolQuery))
	ui.request_frame(c)
}

// Of the name under the caret.
editor_go_to_definition :: proc(c: ^ui.Context, e: ^Editor) {
	s := &e.symbols
	d := e.document
	if d == nil || !d.is_odin || d.problem != "" {
		return
	}
	symbols_index_document(s, d)
	vmem.arena_free_all(&s.arena)
	found := index.find_definition(&s.code_index, d.path, string(d.text[:]), d.caret, vmem.arena_allocator(&s.arena))
	switch len(found.places) {
	case 0:
		if found.is_field {
			symbols_say(c, s, fmt.tprintf("%s is a field or an enum value, and finding those takes types", found.name))
		} else if index.status(&s.code_index).is_working {
			symbols_say(c, s, "Still reading files, try again in a moment")
		} else if found.name != "" {
			symbols_say(c, s, fmt.tprintf("%s is not declared in this package or in Odin itself", found.name))
		}
	case 1:
		editor_go_to(c, e, found.places[0])
	case:
		s.panel = .Pick
		s.name = strings.clone(found.name, vmem.arena_allocator(&s.arena))
		s.places = found.places
		s.count = len(s.places)
		s.selected = 0
		s.scroll = {}
		ui.take_focus(c, ui.id(SymbolQuery))
	}
	ui.request_frame(c)
}

editor_go_to :: proc(c: ^ui.Context, e: ^Editor, place: index.Place) {
	path := strings.concatenate({place.folder, "/", place.file}, context.temp_allocator)
	editor_open_file(e, path)
	e.symbols.message_until = 0
	ui.take_focus(c, ui.id(EditorText))
	ui.request_frame(c)

	d := e.document
	if d.problem != "" {
		return
	}
	// The file can have changed since it was indexed. Now the index has what is on screen.
	line := place.line
	is_here := line < len(d.lines) && strings.contains(document_line_text(d, line), place.name)
	if !is_here {
		line = index.find_line(&e.symbols.code_index, path, place.name, line) or_else min(line, len(d.lines) - 1)
	}
	column := find_word(document_line_text(d, line), place.name)
	document_move(d, d.lines[line].start + max(column, 0), false)
	d.view.show_caret = true
}

// Returns -1 when name is not in text, or only as a part of longer names.
@(private = "file")
find_word :: proc(text, name: string) -> int {
	from := 0
	for {
		found := strings.index(text[from:], name)
		if found < 0 {
			return -1
		}
		start := from + found
		end := start + len(name)
		if (start == 0 || !is_name_byte(text[start - 1])) && (end == len(text) || !is_name_byte(text[end])) {
			return start
		}
		from = end
	}
}

@(private = "file")
symbols_say :: proc(c: ^ui.Context, s: ^Symbols, message: string) {
	MessageSeconds :: 5
	vmem.arena_free_all(&s.message_arena)
	s.message = strings.clone(message, vmem.arena_allocator(&s.message_arena))
	s.message_until = c.input.time + MessageSeconds
}

// ── The panel ───────────────────────────────

@(private = "file")
symbols_search :: proc(s: ^Symbols) {
	s.passes = index.status(&s.code_index).passes
	vmem.arena_free_all(&s.arena)
	s.places, s.count = index.search(&s.code_index, string(s.query.text[:]), vmem.arena_allocator(&s.arena))
	s.selected = 0
	s.scroll = {}
}

@(private = "file")
symbols_close :: proc(c: ^ui.Context, s: ^Symbols) {
	s.panel = .Closed
	ui.take_focus(c, ui.id(EditorText))
	ui.request_frame(c)
}

// Draw it last, because it lies over everything else.
symbols_panel :: proc(c: ^ui.Context, e: ^Editor, area: ui.Rect) {
	Width :: 720
	FieldHeight :: 44
	RowHeight :: 26
	MaxRows :: 14
	FooterHeight :: 28
	s := &e.symbols

	id := ui.id(SymbolQuery)
	chosen := -1
	for press in ui.focused_keys(c, id) {
		#partial switch press.key {
		case .Up:
			s.selected = max(s.selected - 1, 0)
		case .Down:
			s.selected = min(s.selected + 1, max(len(s.places) - 1, 0))
		case .Page_Up:
			s.selected = max(s.selected - MaxRows, 0)
		case .Page_Down:
			s.selected = min(s.selected + MaxRows, max(len(s.places) - 1, 0))
		case .Enter:
			chosen = s.selected
		case .Escape:
			symbols_close(c, s)
			return
		case .V:
			if s.panel == .Search && .Shortcut in press.modifiers {
				ui.text_field_insert(&s.query, system_clipboard())
				symbols_search(s)
			}
			continue
		case:
			continue
		}
		s.show_selected = true
	}

	rows := min(len(s.places), MaxRows)
	height := FieldHeight + f32(rows * RowHeight) + FooterHeight
	left := ui.rect_center(area).x - Width / 2
	top := area.min.y + 64
	panel := ui.Rect{{max(left, area.min.x + 12), top}, {min(left + Width, area.max.x - 12), top + height}}
	if c.input.mouse_pressed && !ui.rect_contains(panel, c.input.mouse) {
		symbols_close(c, s)
		return
	}
	ui.draw_shadow(c, ui.rect_inset(panel, {-4, -4}), c.theme.shadow, PanelRadius, 24)
	ui.draw_rect(c, panel, c.theme.background, PanelRadius)
	ui.draw_border(c, panel, c.theme.control_hot, PanelRadius)

	rest := panel
	field := ui.rect_inset(ui.cut_top(&rest, FieldHeight), {14, 0})
	status := index.status(&s.code_index)
	if s.panel == .Search {
		draw_icon(c, .Search, ui.rect_center(ui.cut_left(&field, 18)), c.theme.text_dim)
		ui.cut_left(&field, 10)
		changed := ui.text_field(c, id, field, &s.query, "Go to a procedure, type, constant or variable")
		is_new_pass := status.passes != s.passes && chosen < 0 // Enter is about the list on screen
		if changed || is_new_pass {
			symbols_search(s)
			// The panel's size was already decided.
			ui.request_frame(c)
			if chosen >= 0 {
				chosen = s.selected // Enter came right after the last letter
			}
		}
	} else {
		ui.draw_text(c, field, .Body, c.theme.text, fmt.tprintf("%s is declared in %d places", s.name, s.count))
	}

	footer := ui.rect_inset(ui.cut_bottom(&rest, FooterHeight), {14, 0})
	draw_symbols_footer(c, s, status, footer)

	if s.show_selected {
		s.show_selected = false
		selected_top := f32(s.selected * RowHeight)
		s.scroll.offset = clamp(s.scroll.offset, selected_top + RowHeight - ui.rect_size(rest).y, selected_top)
	}
	s.scroll.content_height = f32(len(s.places) * RowHeight)
	content := ui.begin_scroll(c, rest, 0, &s.scroll)
	first := int((rest.min.y - content.min.y) / RowHeight)
	last := min(first + rows, len(s.places) - 1)
	for i in first ..= last {
		row_top := content.min.y + f32(i * RowHeight)
		row := ui.Rect{{rest.min.x, row_top}, {rest.max.x, row_top + RowHeight}}
		signal := ui.interact(c, ui.id("symbol", i), row)
		if signal.pressed {
			s.selected = i
		}
		if signal.clicked {
			chosen = i
		}
		draw_symbol_row(c, s, s.places[i], row, i == s.selected, signal.hovered)
	}
	content.min.y += s.scroll.content_height
	ui.end_scroll(c, rest, &s.scroll, content)

	if chosen >= 0 && chosen < len(s.places) {
		symbols_close(c, s)
		editor_go_to(c, e, s.places[chosen])
	}
}

@(private = "file")
draw_symbol_row :: proc(c: ^ui.Context, s: ^Symbols, place: index.Place, row: ui.Rect, selected, hovered: bool) {
	if selected || hovered {
		highlight := ui.rect_inset(row, {6, 0})
		ui.draw_rect(c, highlight, c.theme.accent if selected else c.theme.control, 5)
	}
	letters := [index.Kind]string {
		.Procedure = "p",
		.Type      = "t",
		.Constant  = "c",
		.Variable  = "v",
	}
	kinds := [index.Kind]Token_Kind {
		.Procedure = .Call,
		.Type      = .Type,
		.Constant  = .Constant,
		.Variable  = .Field,
	}
	rest := ui.rect_inset(row, {14, 0})
	ui.draw_text(
		c,
		ui.cut_left(&rest, 18),
		.Code,
		editor_colors.tokens[kinds[place.kind]],
		letters[place.kind],
		.Center,
	)
	ui.cut_left(&rest, 10)

	where_ := fmt.tprintf("%s/%s:%d", short_folder(s, place.folder), place.file, place.line + 1)
	where_ = strings.trim_prefix(where_, "/")
	ui.push_clip(c, rest)
	ui.draw_text(c, rest, .Code, ui.White if selected else c.theme.text, place.name)
	// Over the name, when both don't fit.
	ui.draw_text(c, rest, .Body, c.theme.text if selected else c.theme.text_dim, where_, .Right)
	ui.pop_clip(c)
}

@(private = "file")
draw_symbols_footer :: proc(c: ^ui.Context, s: ^Symbols, status: index.Status, area: ui.Rect) {
	left := ""
	if s.panel == .Search && len(s.query.text) > 0 {
		left = fmt.tprintf("%d found", s.count)
		if s.count > len(s.places) {
			left = fmt.tprintf("%d found, the best %d are here", s.count, len(s.places))
		}
	}
	right := fmt.tprintf("%d names", status.declarations)
	if status.is_working {
		right = fmt.tprintf("%d names, reading files…", status.declarations)
	} else if status.is_cut_off {
		right = fmt.tprintf("%d names, from the first %d folders only", status.declarations, index.MaxFoldersToWalk)
	}
	ui.draw_text(c, area, .Body, c.theme.text_faint, left)
	ui.draw_text(c, area, .Body, c.theme.text_faint, right, .Right)
}

// Without the part that is the same for everything in the project, or in Odin.
@(private = "file")
short_folder :: proc(s: ^Symbols, folder: string) -> string {
	for root in ([?]string{s.code_index.root, s.code_index.odin_root}) {
		if inside := strings.trim_prefix(folder, root); len(inside) < len(folder) {
			return strings.trim_prefix(inside, "/")
		}
	}
	return folder
}
