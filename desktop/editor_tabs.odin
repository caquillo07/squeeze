package main

import "../core/ui"
import "core:fmt"
import "core:strings"

// The open files, as tabs above the text. A new one comes right after the one on screen, and
// closing goes back to the one before it. So looking something up and closing it again ends where
// it started.

Tabs :: struct {
	scroll:      ui.Scroll, // sideways, when they don't all fit
	show_open:   bool, // scroll to the one on screen on the next frame
	closing:     ^Document, // only to compare: closing this again until then drops its changes
	close_until: f64, // Input.time
}

// Of the dot in the tab, and of the name in the tree.
UnsavedColor :: ui.Color{116, 173, 233, 255}

// ── Opening and closing ─────────────────────

editor_open_file :: proc(e: ^Editor, path: string) {
	for d in e.documents {
		if d.path == path {
			editor_show_document(e, d)
			return
		}
	}
	d := document_open(path)
	inject_at(&e.documents, editor_tab_index(e) + 1, d)
	symbols_index_document(&e.symbols, d)
	editor_show_document(e, d)
}

// d is one of e.documents, or nil for none.
editor_show_document :: proc(e: ^Editor, d: ^Document) {
	if e.document == d {
		return
	}
	if e.document != nil {
		vim_reset(&e.vim, e.document)
		symbols_index_document(&e.symbols, e.document)
	}
	e.document = d
	e.tabs.show_open = true
}

// Doesn't ask anything.
editor_close_document :: proc(e: ^Editor, d: ^Document) {
	if e.document == d {
		index := editor_tab_index(e)
		neighbor: ^Document
		if index > 0 {
			neighbor = e.documents[index - 1]
		} else if len(e.documents) > 1 {
			neighbor = e.documents[1]
		}
		editor_show_document(e, neighbor)
	}
	for other, i in e.documents {
		if other == d {
			ordered_remove(&e.documents, i)
			break
		}
	}
	editor_forget_document(e, d)
}

// What the user asked for: with changes that are not saved it takes a second time.
@(private = "file")
editor_try_close :: proc(c: ^ui.Context, e: ^Editor, d: ^Document) {
	now := c.input.time
	ui.request_frame(c)
	is_sure := e.tabs.closing == d && now < e.tabs.close_until
	if document_is_unsaved(d) && !is_sure {
		e.tabs.closing = d
		e.tabs.close_until = now + ConfirmSeconds
		editor_say(e, now, fmt.tprintf("%s is not saved. Close it again to lose the changes", d.name))
		return
	}
	if is_sure {
		e.message_until = 0
	}
	e.tabs.closing = nil
	editor_close_document(e, d)
	if e.document == nil {
		ui.take_focus(c, ui.id(TreeId))
	}
}

// Returns -1 when no file is open.
@(private = "file")
editor_tab_index :: proc(e: ^Editor) -> int {
	for d, i in e.documents {
		if d == e.document {
			return i
		}
	}
	return -1
}

// To the right, or with a negative number to the left. After the last one comes the first.
@(private = "file")
editor_step_tab :: proc(c: ^ui.Context, e: ^Editor, step: int) {
	if len(e.documents) == 0 {
		return
	}
	editor_show_document(e, e.documents[(editor_tab_index(e) + step) %% len(e.documents)])
	ui.take_focus(c, ui.id(EditorText))
	ui.request_frame(c)
}

// ── Every frame ─────────────────────────────

// Call it before anything shows a document, because it can close one.
editor_update_tabs :: proc(c: ^ui.Context, e: ^Editor) {
	for press in c.input.keys {
		is_shifted := .Shift in press.modifiers
		// On Linux this is Control+W, and that is Vim's when Vim is on.
		is_vims := e.vim.is_on && .Control in press.modifiers
		#partial switch press.key {
		case .W:
			if .Shortcut in press.modifiers && !is_shifted && !is_vims && e.document != nil {
				editor_try_close(c, e, e.document)
			}
		case .Left_Bracket, .Right_Bracket:
			if .Shortcut in press.modifiers && is_shifted {
				editor_step_tab(c, e, -1 if press.key == .Left_Bracket else 1)
			}
		case .Tab:
			if .Control in press.modifiers {
				editor_step_tab(c, e, -1 if is_shifted else 1)
			}
		}
	}
	if e.vim.wants_tab != 0 {
		step := e.vim.wants_tab
		e.vim.wants_tab = 0
		editor_step_tab(c, e, step)
	}
}

editor_draw_tabs :: proc(c: ^ui.Context, e: ^Editor, area: ui.Rect) {
	Gap :: 4
	IconWidth :: 28
	CloseWidth :: 24
	names := make([]string, len(e.documents), context.temp_allocator)
	widths := make([]f32, len(e.documents), context.temp_allocator)
	total: f32
	open_left, open_right: f32
	for d, i in e.documents {
		names[i] = tab_name(e, d)
		widths[i] = IconWidth + ui.text_width(c, .Body, names[i]) + CloseWidth
		if d == e.document {
			open_left, open_right = total, total + widths[i]
		}
		total += widths[i] + Gap
	}

	// It never gets a bar, because that would lie over the names.
	tabs := &e.tabs
	if tabs.show_open {
		tabs.show_open = false
		tabs.scroll.offset = clamp(tabs.scroll.offset, open_right - ui.rect_size(area).x, open_left)
	}
	ui.begin_scroll_sideways(c, area, &tabs.scroll, total - Gap)
	ui.push_clip(c, area)
	left := area.min.x - tabs.scroll.offset
	middle := ui.rect_center(area).y
	closed: ^Document
	for d, i in e.documents {
		tab := ui.Rect{{left, middle - 14}, {left + widths[i], middle + 14}}
		left = tab.max.x + Gap
		if tab.max.x < area.min.x || tab.min.x > area.max.x {
			continue
		}
		// On top of the tab, so it asks for the mouse first.
		button := ui.rect_centered({{tab.max.x - 22, tab.min.y}, {tab.max.x - 2, tab.max.y}}, {18, 18})
		close := ui.interact(c, ui.id("close_tab", int(uintptr(d))), button)
		s := ui.interact(c, ui.id("tab", int(uintptr(d))), tab)
		if close.clicked {
			closed = d
		}
		if s.pressed {
			editor_show_document(e, d)
			ui.take_focus(c, ui.id(EditorText))
		}

		is_open := d == e.document
		if is_open {
			ui.draw_rect(c, tab, c.theme.background, 6)
			ui.draw_border(c, tab, {65, 67, 73, 255}, 6)
		} else if s.hovered || close.hovered {
			ui.draw_rect(c, tab, c.theme.background, 6)
		}
		draw_file_icon(c, d.name, {tab.min.x + 16, middle})
		color := ui.White if is_open else c.theme.text_dim
		ui.draw_text(c, {{tab.min.x + IconWidth, tab.min.y}, tab.max}, .Body, color, names[i])
		if close.hovered {
			ui.draw_rect(c, button, c.theme.control_hot, 4)
		}
		center := ui.rect_center(button)
		if document_is_unsaved(d) && !close.hovered {
			ui.draw_rect(c, {center - 3.5, center + 3.5}, UnsavedColor, 3.5)
		} else if is_open || s.hovered || close.hovered {
			draw_icon(c, .Close, center, c.theme.text_dim)
		}
	}
	ui.pop_clip(c)
	if closed != nil {
		editor_try_close(c, e, closed)
	}
}

// With its folder when another tab has the same name.
@(private = "file")
tab_name :: proc(e: ^Editor, d: ^Document) -> string {
	for other in e.documents {
		if other != d && other.name == d.name {
			folder := d.path[:max(len(d.path) - len(d.name) - 1, 0)]
			return d.path[strings.last_index_byte(folder, '/') + 1:]
		}
	}
	return d.name
}
