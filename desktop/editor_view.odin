package main

import "../core/ui"
import "core:fmt"
import "core:math"
import "core:unicode/utf8"

// Shows a Document and turns the keyboard and the mouse into edits. Only the lines and the
// characters that are on screen cost anything, however long the file is.

LineHeight :: 24
GutterPadding :: 46 // between the line numbers and the line next to them
TextPadding :: 3 // from that line to the text
BlinkSeconds :: 0.5
BlinkFor :: 10.0 // then the caret stays on, so an editor nobody touches uses no CPU

EditorText :: "editor_text" // the name that has the focus

EditorColors :: struct {
	background, current_line, selection:    ui.Color,
	number, current_number, guide, guide_2: ui.Color,
	caret:                                  ui.Color,
	ours, ours_edge, theirs, theirs_edge:   ui.Color, // two versions of the same lines
	tokens:                                 [Token_Kind]ui.Color,
	brackets:                               [3]ui.Color, // by how deep they are nested
}

editor_colors := EditorColors {
	background = {41, 44, 51, 255},
	current_line = {47, 50, 58, 255},
	selection = {62, 70, 88, 255},
	number = {75, 81, 96, 255},
	current_number = {140, 146, 160, 255},
	guide = {60, 64, 71, 255},
	guide_2 = {97, 99, 104, 255},
	caret = {206, 208, 214, 255},
	ours = {43, 53, 73, 255},
	ours_edge = {52, 69, 101, 255},
	theirs = {44, 60, 51, 255},
	theirs_edge = {54, 82, 65, 255},
	tokens = #partial{
		.Plain = {172, 178, 190, 255},
		.Comment = {93, 99, 111, 255},
		.String = {161, 194, 129, 255},
		.Number = {201, 156, 110, 255},
		.Keyword = {187, 124, 215, 255},
		.Type = {223, 193, 132, 255},
		.Call = {116, 173, 233, 255},
		.Constant = {185, 129, 65, 255},
		.Field = {209, 114, 119, 255},
		.Directive = {116, 173, 233, 255},
	},
	brackets = {{225, 188, 81, 255}, {105, 166, 96, 255}, {187, 124, 215, 255}},
}

Document_View :: struct {
	scroll:         ui.Scroll,
	sideways:       ui.Scroll,
	caret_moved_at: f64, // Input.time; the blinking starts over from here
	height:         f32, // of the text on screen last frame, in logical units
	show_caret:     bool, // the caret jumped: put it well inside the view on the next frame
}

// Returns true when a click asked for the definition of the name it put the caret on.
document_view :: proc(c: ^ui.Context, d: ^Document, vim: ^Vim, whole_area: ui.Rect) -> (wants_definition: bool) {
	id := ui.id(EditorText)
	area := whole_area
	if c.input.scroll_bars_always && d.view.sideways.visible {
		ui.cut_bottom(&area, ui.ScrollBarArea) // that bar has a track of its own
	}
	character_width := ui.text_width(c, .Code, "0")
	digits := max(math.count_digits_of_base(len(d.lines), 10), 2)
	gutter_width := math.round(f32(digits) * character_width) + 4 + GutterPadding
	text_area := area
	gutter := ui.cut_left(&text_area, gutter_width)
	text_left := text_area.min.x + TextPadding

	view := &d.view
	view_size := ui.rect_size(text_area)
	view.height = view_size.y
	lines_per_page := max(int(view_size.y / LineHeight) - 1, 1)
	for press in ui.focused_keys(c, id) {
		is_pick := press.key == .Enter && .Shortcut in press.modifiers && document_pick_at_caret(d)
		is_done := is_pick || vim_key(vim, d, press, lines_per_page)
		if is_done || document_clipboard_key(d, press) || document_key(d, press, lines_per_page) {
			view.caret_moved_at = c.input.time
			document_scroll_to_caret(d, view_size, character_width)
		}
		if is_done {
			ui.request_frame(c) // the status bar was drawn before, and Vim's caret doesn't blink
		}
	}
	// Known here, so an edit at the end can scroll to its new line right away.
	height := f32(len(d.lines) * LineHeight)
	view.scroll.content_size = height
	if view.show_caret {
		view.show_caret = false
		view.caret_moved_at = c.input.time
		document_scroll_to_caret(d, view_size, character_width)
		// A third from the top, so what comes after it is there to read.
		view.scroll.offset = f32(document_line_at(d, d.caret) * LineHeight) - math.round(view_size.y / 3)
	}
	// Up to the other scroll bar.
	sideways_area := ui.Rect{text_area.min, whole_area.max - {ui.ScrollBarArea, 0}}
	text_width := TextPadding + f32(document_columns(d) + MarginColumns) * character_width
	ui.begin_scroll_sideways(c, sideways_area, &view.sideways, text_width)
	scroll_x := math.round(view.sideways.offset)
	content := ui.begin_scroll(c, area, 0, &view.scroll)
	// On top of the text, so they ask for the mouse first. They are drawn after it.
	conflicts := document_conflicts(d)
	buttons_at := ui.Vec2{text_left - scroll_x + f32(len(ConflictStart) + 3) * character_width, content.min.y}
	if conflict, pick, clicked := conflict_buttons_input(c, conflicts, buttons_at); clicked {
		document_pick(d, conflict, pick)
		conflicts = document_conflicts(d)
		view.caret_moved_at = c.input.time
	}
	wants_definition = document_mouse(c, d, text_area, content.min.y, text_left, character_width)
	wants_definition ||= vim.wants_definition
	vim.wants_definition = false
	if !c.input.mouse_down {
		vim_settle(vim, d)
	}

	ui.draw_rect(c, area, editor_colors.background)
	first := int((area.min.y - content.min.y) / LineHeight)
	last := min(first + int(math.ceil(ui.rect_size(area).y / LineHeight)), len(d.lines) - 1)
	caret_line := document_line_at(d, d.caret)
	if d.caret == d.anchor {
		top := content.min.y + f32(caret_line * LineHeight)
		ui.draw_rect(c, {{area.min.x, top}, {area.max.x, top + LineHeight}}, editor_colors.current_line)
	}
	for conflict in conflicts {
		draw_conflict(c, conflict, area, content.min.y)
	}
	for line in first ..= last {
		top := content.min.y + f32(line * LineHeight)
		number := ui.Rect{{gutter.min.x, top}, {gutter.max.x - GutterPadding, top + LineHeight}}
		color := editor_colors.current_number if line == caret_line else editor_colors.number
		ui.draw_text(c, number, .Code, color, fmt.tprint(line + 1), .Right)
	}
	ui.draw_rect(c, ui.cut_left(&text_area, 1), editor_colors.guide)

	ui.push_clip(c, text_area)
	left := text_left - scroll_x
	for column in ([?]int{80, 120}) {
		x := math.round(left + f32(column) * character_width)
		color := editor_colors.guide if column == 80 else editor_colors.guide_2
		ui.draw_rect(c, {{x, area.min.y}, {x + 1, area.max.y}}, color)
	}
	for line in first ..= last {
		origin := ui.Vec2{left, content.min.y + f32(line * LineHeight)}
		draw_selection(c, d, line, origin, text_area.max.x, character_width)
		draw_code_line(c, d, line, origin, text_area, character_width)
	}
	if c.focus == id && c.input.window_focused {
		origin := ui.Vec2{left, content.min.y + f32(caret_line * LineHeight)}
		if vim.is_on && !vim.is_inserting {
			draw_block_caret(c, d, origin, character_width)
		} else {
			draw_caret(c, d, origin, character_width)
		}
	}
	draw_conflict_buttons(c, conflicts, buttons_at)
	ui.pop_clip(c)

	content.min.y += height
	ui.end_scroll(c, area, &view.scroll, content)
	ui.end_scroll_sideways(c, sideways_area, &view.sideways)
	return wants_definition
}

// ── Two versions of the same lines ──────────

// Our lines and theirs each have a color, and the lines around them more of it.
@(private = "file")
draw_conflict :: proc(c: ^ui.Context, conflict: Conflict, area: ui.Rect, content_top: f32) {
	draw_lines :: proc(c: ^ui.Context, area: ui.Rect, content_top: f32, first, end: int, color: ui.Color) {
		top, bottom := content_top + f32(first * LineHeight), content_top + f32(end * LineHeight)
		// Far outside of the view, a position is not exact any more.
		r := ui.rect_intersect({{area.min.x, top}, {area.max.x, bottom}}, area)
		if ui.rect_size(r).y > 0 {
			ui.draw_rect(c, r, color)
		}
	}
	draw_lines(c, area, content_top, conflict.start, conflict.start + 1, editor_colors.ours_edge)
	draw_lines(c, area, content_top, conflict.start + 1, conflict.middle, editor_colors.ours)
	draw_lines(c, area, content_top, conflict.middle, conflict.middle + 1, editor_colors.background)
	draw_lines(c, area, content_top, conflict.middle + 1, conflict.end, editor_colors.theirs)
	draw_lines(c, area, content_top, conflict.end, conflict.end + 1, editor_colors.theirs_edge)
}

// at is where the text after the line at the start would go, if that were line 0.
@(private = "file")
conflict_button :: proc(
	at: ui.Vec2,
	conflict: Conflict,
	pick: Conflict_Pick,
) -> (
	id: ui.Id,
	r: ui.Rect,
	label: string,
) {
	line: int
	switch pick {
	case .Ours:
		line, label = conflict.start, "Keep yours"
	case .Both:
		line, label = conflict.middle, "Keep both"
	case .Theirs:
		line, label = conflict.end, "Keep theirs"
	}
	top := at.y + f32(line * LineHeight)
	return ui.id("conflict_button", line), {{at.x, top + 2}, {at.x + 96, top + LineHeight - 2}}, label
}

@(private = "file")
conflict_buttons_input :: proc(
	c: ^ui.Context,
	conflicts: []Conflict,
	at: ui.Vec2,
) -> (
	picked: Conflict,
	picked_side: Conflict_Pick,
	is_picked: bool,
) {
	for conflict in conflicts {
		for pick in Conflict_Pick {
			id, r, _ := conflict_button(at, conflict, pick)
			if ui.interact(c, id, r).clicked {
				picked, picked_side, is_picked = conflict, pick, true
			}
		}
	}
	return picked, picked_side, is_picked
}

@(private = "file")
draw_conflict_buttons :: proc(c: ^ui.Context, conflicts: []Conflict, at: ui.Vec2) {
	for conflict in conflicts {
		for pick in Conflict_Pick {
			id, r, label := conflict_button(at, conflict, pick)
			is_hovered := c.hot == id && (c.active == 0 || c.active == id)
			ui.draw_rect(c, r, c.theme.control_hot if is_hovered else c.theme.control, 5)
			ui.draw_text(c, r, .Body, ui.White if is_hovered else c.theme.text, label, .Center)
		}
	}
}

// ── Keys, the mouse and the text ────────────

// Copy, cut and paste. Returns false for any other key.
@(private = "file")
document_clipboard_key :: proc(d: ^Document, press: ui.Key_Press) -> bool {
	if .Shortcut not_in press.modifiers {
		return false
	}
	#partial switch press.key {
	case .C, .X:
		text := document_selected_text(d)
		if len(text) == 0 {
			return true
		}
		if system_set_clipboard(text) && press.key == .X {
			document_insert(d, "", .Other)
		}
		return true
	case .V:
		document_insert(d, without_carriage_returns(system_clipboard()), .Other)
		return true
	}
	return false
}

MarginColumns :: 4 // to see next to the caret, and after the longest line

// How wide the text is. The line with the most bytes is taken for the longest one, so a line with
// many tabs can be longer and still end up a little outside. Counting the columns of every line
// would be a look at the whole text in every frame.
@(private = "file")
document_columns :: proc(d: ^Document) -> int {
	longest, most := 0, -1
	for line, i in d.lines {
		end := d.lines[i + 1].start if i + 1 < len(d.lines) else len(d.text)
		if end - line.start > most {
			longest, most = i, end - line.start
		}
	}
	if most > 10_000 {
		return most // counting these would take too long as well
	}
	return document_column_at(d, document_line_end(d, longest))
}

// Moves the view as little as possible.
@(private = "file")
document_scroll_to_caret :: proc(d: ^Document, view_size: ui.Vec2, character_width: f32) {
	view := &d.view
	top := f32(document_line_at(d, d.caret) * LineHeight)
	view.scroll.offset = clamp(view.scroll.offset, top + LineHeight - view_size.y, top)

	x := f32(document_column_at(d, d.caret)) * character_width
	margin := MarginColumns * character_width
	width := view_size.x - ui.ScrollBarArea
	view.sideways.offset = max(clamp(view.sideways.offset, x + margin - width, max(x - margin, 0)), 0)
}

// Click puts the caret, with Shift it extends the selection, and dragging selects. A
// double-click selects a word and a triple-click a line. Returns true for a click with Shortcut
// held.
@(private = "file")
document_mouse :: proc(
	c: ^ui.Context,
	d: ^Document,
	area: ui.Rect,
	content_top, text_left, character_width: f32,
) -> (
	wants_definition: bool,
) {
	id := ui.id(EditorText)
	to_definition := d.is_odin && .Shortcut in c.input.modifiers
	s := ui.interact(c, id, area, .Hand if to_definition else .Text)
	if !s.held && !s.pressed {
		return false
	}
	mouse := c.input.mouse
	line := clamp(int(math.floor((mouse.y - content_top) / LineHeight)), 0, len(d.lines) - 1)
	column := (mouse.x - text_left + math.round(d.view.sideways.offset)) / character_width
	at := document_at_column(d, line, column)

	if s.pressed {
		ui.take_focus(c, id)
		d.view.caret_moved_at = c.input.time
		if c.input.mouse_clicks == 2 {
			document_select_word(d, at)
		} else if c.input.mouse_clicks >= 3 {
			document_select_line(d, at)
		} else {
			document_move(d, at, .Shift in c.input.modifiers)
			return to_definition
		}
		return false
	}

	// Past the top or the bottom, keep scrolling: faster the further away.
	past: f32
	if mouse.y < area.min.y {
		past = mouse.y - area.min.y
	} else if mouse.y > area.max.y {
		past = mouse.y - area.max.y
	}
	if past != 0 {
		d.view.scroll.offset += past * 10 * c.dt
		ui.request_frame(c)
	}
	if at != d.caret && (past != 0 || mouse != c.last_mouse) {
		document_move(d, at, true)
		d.view.caret_moved_at = c.input.time
	}
	return false
}

@(private = "file")
draw_selection :: proc(c: ^ui.Context, d: ^Document, line: int, origin: ui.Vec2, right: f32, character_width: f32) {
	low, high := document_selection(d)
	start, end := d.lines[line].start, document_line_end(d, line)
	if low == high || high < start || low > end {
		return
	}
	from := origin.x
	if low > start {
		from += f32(document_column_at(d, low)) * character_width
	}
	to := right // the end of the line is selected too
	if high <= end {
		to = origin.x + f32(document_column_at(d, high)) * character_width
	}
	ui.draw_rect(c, {{from, origin.y}, {to, origin.y + LineHeight}}, editor_colors.selection)
}

@(private = "file")
draw_code_line :: proc(c: ^ui.Context, d: ^Document, line: int, origin: ui.Vec2, view: ui.Rect, character_width: f32) {
	text := document_line_text(d, line)
	inside := d.lines[line].inside
	column, depth := 0, 0
	in_indentation := true
	for at := 0; at < len(text); {
		end, kind := len(text), Token_Kind.Plain
		if d.is_odin {
			end, kind = next_token(text, at, &inside)
		}
		if kind == .Name {
			kind = name_kind(text, at, end)
		}
		color := editor_colors.tokens[kind]
		if kind == .Bracket {
			if text[at] == ')' || text[at] == ']' {
				depth = max(depth - 1, 0)
			}
			color = editor_colors.brackets[depth % len(editor_colors.brackets)]
			if text[at] == '(' || text[at] == '[' {
				depth += 1
			}
		}

		// One character at a time, because each has its own column.
		for character in text[at:end] {
			x := origin.x + f32(column) * character_width
			if x > view.max.x {
				return
			}
			is_blank := character == ' ' || character == '\t'
			in_indentation &&= is_blank
			if in_indentation && column > 0 && column % TabColumns == 0 {
				guide := math.round(x)
				ui.draw_rect(c, {{guide, origin.y}, {guide + 1, origin.y + LineHeight}}, editor_colors.guide)
			}
			if !is_blank && x + character_width > view.min.x {
				cell := ui.Rect{{x, origin.y}, {x + character_width, origin.y + LineHeight}}
				// Not a slice of text: a byte that isn't UTF-8 arrives here as U+FFFD.
				encoded, size := utf8.encode_rune(character)
				ui.draw_text(c, cell, .Code, color, string(encoded[:size]))
			}
			column = next_column(column, character)
		}
		at = end
	}
}

// It covers a character, and doesn't blink.
@(private = "file")
draw_block_caret :: proc(c: ^ui.Context, d: ^Document, line_origin: ui.Vec2, character_width: f32) {
	x := line_origin.x + f32(vim_column(d, d.caret)) * character_width
	cell := ui.Rect{{x, line_origin.y}, {x + character_width, line_origin.y + LineHeight}}
	ui.draw_rect(c, cell, editor_colors.caret)
	if d.caret < len(d.text) && !is_space(d.text[d.caret]) {
		character, _ := utf8.decode_rune(d.text[d.caret:])
		encoded, size := utf8.encode_rune(character)
		ui.draw_text(c, cell, .Code, editor_colors.background, string(encoded[:size]))
	}
}

@(private = "file")
draw_caret :: proc(c: ^ui.Context, d: ^Document, line_origin: ui.Vec2, character_width: f32) {
	elapsed := c.input.time - d.view.caret_moved_at
	if elapsed < BlinkFor {
		// Wake up for the next blink and not before.
		blinks := math.floor(elapsed / BlinkSeconds)
		ui.request_frame(c, (blinks + 1) * BlinkSeconds - elapsed)
		if int(blinks) % 2 == 1 {
			return
		}
	}
	x := math.round(line_origin.x + f32(document_column_at(d, d.caret)) * character_width)
	ui.draw_rect(c, {{x - 1, line_origin.y + 1}, {x + 1, line_origin.y + LineHeight - 1}}, editor_colors.caret)
}
