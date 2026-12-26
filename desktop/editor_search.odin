package main

import "../core/ui"
import "core:fmt"
import "core:strings"
import "core:sync"

// Searching the text of the whole project (Shift+Shortcut+F). text_search.odin does the looking,
// and this shows what it has so far.

Project_Search :: struct {
	text:        Text_Search,
	panel:       List_Panel, // what was typed and the selected row are still there next time
	enter_waits: bool, // Enter came before the row it is for
}

// Call it first thing in a frame: it takes the key that works everywhere.
search_update :: proc(c: ^ui.Context, e: ^Editor) {
	for press in c.input.keys {
		if press.key == .F && press.modifiers >= {.Shortcut, .Shift} {
			search_open(c, e)
		}
	}
}

@(private = "file")
search_open :: proc(c: ^ui.Context, e: ^Editor) {
	s := &e.search
	query := &s.panel.query
	if e.panel != .Search {
		editor_open_panel(c, e, .Search)
		s.enter_waits = false
		s.panel.show_selected = true

		unsaved := make([dynamic]Unsaved_Text, context.temp_allocator)
		for d in e.documents {
			path := strings.trim_prefix(d.path, s.text.root)
			if document_is_unsaved(d) && len(path) < len(d.path) {
				append(&unsaved, Unsaved_Text{path[1:], string(d.text[:])})
			}
		}
		text_search_open(&s.text, unsaved[:])

		// Selected text is what to look for.
		if d := e.document; d != nil {
			low, high := document_selection(d)
			selected := string(d.text[low:high])
			is_short := high - low <= ui.MaxFieldBytes && !strings.contains_rune(selected, '\n')
			if low < high && is_short && selected != string(query.text[:]) {
				ui.text_field_clear(query)
				ui.text_field_insert(query, selected)
				s.panel.selected = 0
				s.panel.scroll = {}
			}
		}
		text_search_for(&s.text, string(query.text[:]))
	}
	query.is_selected = true
	ui.request_frame(c)
}

search_panel :: proc(c: ^ui.Context, e: ^Editor, area: ui.Rect) {
	Width :: 900
	s := &e.search
	p := &s.panel
	sync.lock(&s.text.lock)
	count := len(s.text.matches)
	sync.unlock(&s.text.lock)

	key := panel_keys(c, p, count)
	panel, ok := panel_frame(c, area, Width, PanelRows)
	if key == .Escape || !ok {
		editor_open_panel(c, e, .Closed)
		return
	}

	rest := panel
	field := ui.rect_inset(ui.cut_top(&rest, PanelFieldHeight), {14, 0})
	draw_icon(c, .Search, ui.rect_center(ui.cut_left(&field, 18)), c.theme.text_dim)
	ui.cut_left(&field, 10)
	changed := ui.text_field(c, ui.id(PanelField), field, &p.query, "Find in the project", .Code)
	if key == .Paste {
		ui.text_field_insert(&p.query, system_clipboard())
		changed = true
	}
	if changed {
		p.selected = 0
		p.scroll = {}
		s.enter_waits = false
		text_search_for(&s.text, string(p.query.text[:]))
	}
	if key == .Enter {
		s.enter_waits = true
	}
	footer := ui.rect_inset(ui.cut_bottom(&rest, PanelFooterHeight), {14, 0})

	// From here on nothing may start another search, because that needs the lock too.
	sync.lock(&s.text.lock)
	matches := s.text.matches[:]
	chosen := -1
	if s.text.answer == s.text.request { 	// and is not still about what was there before
		if s.text.is_done {
			p.selected = clamp(p.selected, 0, max(len(matches) - 1, 0))
		}
		if s.enter_waits && p.selected < len(matches) {
			chosen = p.selected
		}
		s.enter_waits &&= !s.text.is_done
	}
	draw_search_footer(c, &s.text, footer, len(p.query.text) > 0)
	content, first, last := begin_panel_rows(c, p, rest, len(matches))
	for i in first ..= last {
		row, is_clicked := panel_row(c, p, rest, content, i)
		if is_clicked {
			chosen = i
		}
		draw_search_row(c, matches[i], row, i == p.selected)
	}
	end_panel_rows(c, p, rest, content)
	path := ""
	line := 0
	if chosen >= 0 {
		path = strings.concatenate({s.text.root, "/", matches[chosen].path}, context.temp_allocator)
		line = matches[chosen].line
	}
	sync.unlock(&s.text.lock)

	if path != "" {
		editor_open_panel(c, e, .Closed)
		editor_go_to_text(c, e, path, line, string(p.query.text[:]))
	}
}

// The file can have changed since it was searched, so this takes the closest line to that one that
// still has the text.
@(private = "file")
editor_go_to_text :: proc(c: ^ui.Context, e: ^Editor, path: string, line: int, text: string) {
	editor_open_file(e, path)
	e.message_until = 0
	d := e.document
	if d.problem != "" {
		return
	}
	needle := needle_make(text)
	at := d.lines[min(line, len(d.lines) - 1)].start
	search: for distance in 0 ..< max(line + 1, len(d.lines)) {
		for close in ([2]int{line - distance, line + distance}) {
			if close < 0 || close >= len(d.lines) {
				continue
			}
			column := needle_find(&needle, transmute([]u8)document_line_text(d, close), 0)
			if column >= 0 {
				at = d.lines[close].start + column
				break search
			}
		}
	}
	document_move(d, at, false)
	d.view.show_caret = true
}

@(private = "file")
draw_search_row :: proc(c: ^ui.Context, match: Text_Match, row: ui.Rect, selected: bool) {
	Found :: ui.Color{186, 144, 60, 110}
	rest := row
	where_ := fmt.tprintf("%s:%d", match.path, match.line + 1)
	width := min(ui.text_width(c, .Body, where_), ui.rect_size(rest).x / 2)
	where_area := ui.cut_right(&rest, width)
	ui.push_clip(c, where_area)
	ui.draw_text(c, where_area, .Body, c.theme.text if selected else c.theme.text_dim, where_, .Right)
	ui.pop_clip(c)
	ui.cut_right(&rest, 16)

	ui.push_clip(c, rest)
	left := rest.min.x + ui.text_width(c, .Code, match.preview[:match.low])
	right := left + ui.text_width(c, .Code, match.preview[match.low:match.high])
	ui.draw_rect(c, {{left, rest.min.y + 4}, {right, rest.max.y - 4}}, Found, 3)
	ui.draw_text(c, rest, .Code, ui.White if selected else c.theme.text, match.preview)
	ui.pop_clip(c)
}

@(private = "file")
draw_search_footer :: proc(c: ^ui.Context, s: ^Text_Search, area: ui.Rect, has_query: bool) {
	if !has_query {
		ui.draw_text(c, area, .Body, c.theme.text_faint, "Small letters also find capitals")
		return
	}
	found := fmt.tprintf("%d lines in %d files", len(s.matches), s.files_hit)
	if s.is_cut {
		found = fmt.tprintf("The first %d lines. There are more", len(s.matches))
	}
	ui.draw_text(c, area, .Body, c.theme.text_faint, found)
	if s.answer != s.request || !s.is_done {
		ui.draw_text(c, area, .Body, c.theme.text_faint, "searching…", .Right)
	}
}
