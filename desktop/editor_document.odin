package main

import "../core/ui"
import "core:bytes"
import "core:fmt"
import vmem "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// The text of one open file, and everything that changes it. Nothing here draws or knows
// about the window, so the tests run without one.
//
// The whole file is one array of bytes, next to an array with where each line starts. An
// edit moves the bytes after it and shifts the line starts after it. That sounds slow, but
// it is one memmove and one loop: about a millisecond at the top of a 10 MB file. In return
// everything else is simple. Any piece of the text is a slice, and line n is an index.
//
// Positions are byte offsets. Columns are what is on screen: a tab goes to the next tab stop
// and any other character takes one.

MaxFileBytes :: 16 * 1024 * 1024
MaxFileLines :: 500_000 // ui.Scroll is exact up to about 700,000
TabColumns :: 4

Document :: struct {
	arena:         vmem.Arena, // owns everything below, and the Document itself
	path:          string,
	name:          string, // the last part of path
	problem:       string, // why there is nothing to show; empty for a file that opened
	is_odin:       bool,
	text:          [dynamic]u8,
	lines:         [dynamic]Line, // never empty
	is_changed:    bool, // text is not disk.text
	has_conflicts: bool, // or had: see document_conflicts
	disk:          Document_Disk, // see editor_files.odin

	// The selection is between the two, and empty when they are equal.
	caret:         int,
	anchor:        int, // the end that stays
	goal_column:   int, // where up and down try to stay; -1 is the caret's own column
	selecting:     Selecting,

	// Undo. Edits before edits_done are in the text, the ones after it can be redone.
	edits:         [dynamic]Edit,
	edits_done:    int,
	edit_text:     [dynamic]u8, // what the edits took out and put in
	last_edit:     Edit_Kind, // None after anything else happened
	undo_from:     int, // edits from here on are undone together; -1 when nothing groups them

	// How it was left on screen. See editor_view.odin.
	view:          Document_View,
}

// What the caret and the anchor select. Only Vim's visual modes use the last two, see
// editor_vim.odin.
Selecting :: enum {
	Between, // what is between them
	Characters, // and also the character that the later one is on
	Lines, // the whole lines they are on
}

Line :: struct {
	start:  int,
	inside: Inside, // what goes on from the line before
}

Edit :: struct {
	at:       int,
	removed:  int, // bytes
	inserted: int, // bytes
	text:     int, // in edit_text: the removed bytes, then the inserted ones
	caret:    int, // before the edit
	anchor:   int,
	joined:   bool, // undone and redone together with the edit before it
	outside:  bool, // made by another program
}

Edit_Kind :: enum {
	None,
	Typing,
	Erasing,
	Other,
}

// ── Opening ─────────────────────────────────

// Always returns a document. When the file can't be shown, its problem says why.
document_open :: proc(path: string) -> ^Document {
	d := document_new(path)
	data, stamp, error := disk_read(path)
	d.disk.stamp = stamp
	#partial switch error {
	case .None:
		document_load(d, data)
	case .Not_Regular:
		d.problem = "This is not a regular file."
	case .Too_Large:
		size := format_bytes(uint(stamp.size))
		allocator := vmem.arena_allocator(&d.arena)
		d.problem = fmt.aprintf("This file is too large to open here: %s.", size, allocator = allocator)
	case:
		d.problem = "This file can't be read."
	}
	return d
}

document_new :: proc(path: string) -> ^Document {
	d, error := vmem.arena_growing_bootstrap_new(Document, "arena")
	if error != nil {
		panic("Failed to allocate a document")
	}
	allocator := vmem.arena_allocator(&d.arena)
	d.path = strings.clone(path, allocator)
	d.name = d.path[strings.last_index_byte(d.path, '/') + 1:]
	d.is_odin = strings.has_suffix(d.name, ".odin")
	d.goal_column = -1
	d.undo_from = -1
	d.text = make([dynamic]u8, allocator)
	d.lines = make([dynamic]Line, allocator)
	d.edits = make([dynamic]Edit, allocator)
	d.edit_text = make([dynamic]u8, allocator)
	d.disk.text = make([dynamic]u8, allocator)
	append(&d.lines, Line{})
	return d
}

document_close :: proc(d: ^Document) {
	arena := d.arena // d is inside it
	vmem.arena_destroy(&arena)
}

document_load :: proc(d: ^Document, data: []u8) {
	text, is_crlf, problem := text_of_file(data)
	if problem != "" {
		d.problem = problem
		return
	}
	d.disk.is_crlf = is_crlf
	SpaceToType :: 64 * 1024 // so the first key doesn't already grow it
	reserve(&d.text, len(text) + SpaceToType)
	document_splice(d, 0, 0, text)
	append(&d.disk.text, text)
}

// Lines end with \n in memory. A file where they all end with \r\n gets those back when it's saved.
// In one that has both, the \r stays in the text: otherwise saving would change lines that nobody
// touched.
text_of_file :: proc(data: []u8) -> (text: string, is_crlf: bool, problem: string) {
	if bytes.index_byte(data, 0) >= 0 {
		return "", false, "This is a binary file."
	}
	lines := bytes.count(data, {'\n'})
	if lines >= MaxFileLines {
		return "", false, "This file has too many lines to open here."
	}
	is_crlf = lines > 0 && bytes.count(data, {'\r', '\n'}) == lines
	return without_carriage_returns(string(data)) if is_crlf else string(data), is_crlf, ""
}

// For text that has to be like the rest in memory, whatever the file or the clipboard has.
without_carriage_returns :: proc(text: string) -> string {
	result, _ := strings.replace_all(text, "\r\n", "\n", context.temp_allocator)
	return result
}

// ── Editing ─────────────────────────────────

// What was typed here goes through document_replace. What another program changed goes through
// document_take_changes. Nothing else changes the text, apart from undoing one of these.

// Every edit of the user goes through here: takes out low to high, puts text there, leaves the caret
// after it, and remembers how to undo that. text must not point into the document.
document_replace :: proc(d: ^Document, low, high: int, text: string, kind: Edit_Kind) {
	if low == high && len(text) == 0 {
		return
	}
	// What was undone can't be redone once something else has changed.
	if d.edits_done < len(d.edits) {
		resize(&d.edit_text, d.edits[d.edits_done].text)
		resize(&d.edits, d.edits_done)
	}

	// Undo takes back a word at a time, not a letter: typing goes on with the edit before it
	// until a new word starts.
	joined := kind == d.last_edit && kind != .Other
	if joined && kind == .Typing {
		after_space := low > 0 && is_space(d.text[low - 1])
		joined = !after_space || is_space(text[0])
	}
	if d.undo_from >= 0 {
		d.undo_from = min(d.undo_from, d.edits_done) // an undo can have gone back past it
		joined = d.edits_done > d.undo_from
	}
	edit := Edit {
		at       = low,
		removed  = high - low,
		inserted = len(text),
		text     = len(d.edit_text),
		caret    = d.caret,
		anchor   = d.anchor,
		joined   = joined,
	}
	append(&d.edit_text, ..d.text[low:high])
	append(&d.edit_text, text)
	append(&d.edits, edit)
	d.edits_done += 1

	document_splice(d, low, high, text)
	document_compare_with_disk(d)
	document_move(d, low + len(text), false)
	d.last_edit = kind
}

document_undo :: proc(d: ^Document) {
	for d.edits_done > 0 {
		d.edits_done -= 1
		edit := d.edits[d.edits_done]
		removed := string(d.edit_text[edit.text:][:edit.removed])
		document_undo_or_redo(d, edit, {edit.at, edit.at + edit.inserted, removed})
		if !edit.outside {
			document_move(d, edit.anchor, false)
			document_move(d, edit.caret, true)
		}
		if !edit.joined {
			break
		}
	}
	document_compare_with_disk(d)
}

document_redo :: proc(d: ^Document) {
	for d.edits_done < len(d.edits) {
		edit := d.edits[d.edits_done]
		d.edits_done += 1
		inserted := string(d.edit_text[edit.text + edit.removed:][:edit.inserted])
		document_undo_or_redo(d, edit, {edit.at, edit.at + edit.removed, inserted})
		if !edit.outside {
			document_move(d, edit.at + edit.inserted, false)
		}
		next_is_joined := d.edits_done < len(d.edits) && d.edits[d.edits_done].joined
		if !next_is_joined {
			break
		}
	}
	document_compare_with_disk(d)
}

@(private = "file")
document_undo_or_redo :: proc(d: ^Document, edit: Edit, change: Change) {
	document_splice(d, change.low, change.high, change.text)
	if edit.outside {
		d.caret, d.anchor = place_after(d.caret, change), place_after(d.anchor, change)
		d.last_edit = .None
	}
}

// Goes by the text and not by the edits, so taking a change back by hand counts too.
document_compare_with_disk :: proc(d: ^Document) {
	d.is_changed = string(d.text[:]) != string(d.disk.text[:])
}

// ── Changes from outside ────────────────────

// Puts in what somebody else changed: another program that wrote to the file, and maybe one day
// an agent that types along. The changes are in order, and their places are in the text as it is
// now. The caret, the selection and what can be undone stay with the text they were at.
//
// Undo is for what the user did. So the history gets rewritten as if a change from outside was
// there before all of it, and undoing everything leads to what they wrote. See history_take_change
// for the one case where that can't be.
document_take_changes :: proc(d: ^Document, changes: []Change) {
	if len(changes) == 0 {
		return
	}
	// From the last to the first, so the places of the ones that are left stay right.
	#reverse for change in changes {
		history_take_change(d, change)
		d.caret, d.anchor = place_after(d.caret, change), place_after(d.anchor, change)
	}

	// All of them at once: each splice moves the whole rest of the file.
	low, high := changes[0].low, changes[len(changes) - 1].high
	builder := strings.builder_make(context.temp_allocator)
	at := low
	for change in changes {
		strings.write_bytes(&builder, d.text[at:change.low])
		strings.write_string(&builder, change.text)
		at = change.high
	}
	document_splice(d, low, high, strings.to_string(builder))
	document_compare_with_disk(d)
}

// Where a place in the text is after a change.
place_after :: proc(place: int, change: Change) -> int {
	if place == change.low && place == change.high && strings.has_prefix(change.text, "\n") {
		return place // new lines after the last one: the end of that one stays where it is
	}
	if place >= change.high {
		return place + len(change.text) - (change.high - change.low)
	}
	if place <= change.low {
		return place
	}
	inside := min(place - change.low, len(change.text))
	for inside > 0 && inside < len(change.text) && change.text[inside] & 0xC0 == 0x80 {
		inside -= 1 // not in the middle of a character
	}
	return change.low + inside
}

// Goes back through the edits from the newest one, and works out where the change would have been
// before each of them. An edit further down in the text moves along with it.
//
// Where an edit and the change are about the same text, there is no before. Then the change goes
// into the history right after that edit, and is undone before it. That is rare: it takes an edit
// that was saved already, and then another program that writes over it.
@(private = "file")
history_take_change :: proc(d: ^Document, change: Change) {
	growth := len(change.text) - (change.high - change.low)

	// What can be redone comes after the change.
	ahead := change
	for i in d.edits_done ..< len(d.edits) {
		edit := &d.edits[i]
		edit.caret, edit.anchor = place_after(edit.caret, ahead), place_after(edit.anchor, ahead)
		if ahead.high <= edit.at {
			edit.at += growth
		} else if ahead.low >= edit.at + edit.removed {
			ahead.low += edit.inserted - edit.removed
			ahead.high += edit.inserted - edit.removed
		} else {
			resize(&d.edit_text, edit.text)
			resize(&d.edits, i)
			break
		}
	}

	before := change
	index := d.edits_done
	for ; index > 0; index -= 1 {
		edit := &d.edits[index - 1]
		if before.low >= edit.at + edit.inserted {
			before.low += edit.removed - edit.inserted
			before.high += edit.removed - edit.inserted
		} else if before.high <= edit.at {
			edit.at += growth
		} else {
			break
		}
		edit.caret, edit.anchor = place_after(edit.caret, before), place_after(edit.anchor, before)
	}
	if index == 0 {
		return
	}

	removed := string(d.text[change.low:change.high])
	outside := Edit {
		at       = before.low,
		removed  = len(removed),
		inserted = len(change.text),
		text     = d.edits[index].text if index < len(d.edits) else len(d.edit_text),
		caret    = before.low,
		anchor   = before.low,
		outside  = true,
	}
	if index < d.edits_done {
		outside.joined = d.edits[index].joined // in the middle of a few that go together
	} else {
		outside.joined = d.undo_from >= 0 && index > d.undo_from
		d.last_edit = .None
	}
	for &edit in d.edits[index:] {
		edit.text += outside.removed + outside.inserted
	}
	inject_at(&d.edit_text, outside.text, removed)
	inject_at(&d.edit_text, outside.text + outside.removed, change.text)
	inject_at(&d.edits, index, outside)
	d.edits_done += 1
	if d.undo_from >= index {
		d.undo_from += 1
	}
}

// ── The bytes ───────────────────────────────

// Changes the bytes, and brings the lines up to date with them.
@(private = "file")
document_splice :: proc(d: ^Document, low, high: int, text: string) {
	first := document_line_at(d, low)
	last := document_line_at(d, high)

	growth := len(text) - (high - low)
	old_size := len(d.text)
	if growth > 0 {
		grow(&d.text, old_size + growth)
	}
	copy(d.text[high + growth:], d.text[high:old_size]) // the two may overlap
	resize(&d.text, old_size + growth)
	copy(d.text[low:], text)

	// The lines that started inside the old text go away, the ones that start inside the new
	// text come in, and the ones after it move along.
	new_lines := strings.count(text, "\n")
	line_growth := new_lines - (last - first)
	old_count := len(d.lines)
	if line_growth > 0 {
		grow(&d.lines, old_count + line_growth)
	}
	copy(d.lines[last + 1 + line_growth:], d.lines[last + 1:old_count])
	resize(&d.lines, old_count + line_growth)
	for &line in d.lines[first + 1 + new_lines:] {
		line.start += growth
	}
	next := first + 1
	for i in 0 ..< len(text) {
		if text[i] == '\n' {
			d.lines[next] = {
				start = low + i + 1,
			}
			next += 1
		}
	}

	if d.is_odin {
		syntax_update(d, first, first + new_lines)
	}
}

// On its own, resize makes room for exactly this many. The next key would need new memory again,
// for the whole file, and the arena keeps the old memory until the document closes.
@(private = "file")
grow :: proc(array: ^[dynamic]$T, size: int) {
	if size > cap(array) {
		reserve(array, size + size / 2)
	}
	resize(array, size)
}

// ── Finding a place ─────────────────────────

document_line_at :: proc(d: ^Document, at: int) -> int {
	low, high := 0, len(d.lines) // the answer is in low ..< high
	for high - low > 1 {
		middle := (low + high) / 2
		if d.lines[middle].start <= at {
			low = middle
		} else {
			high = middle
		}
	}
	return low
}

// Where the line ends, before its \n.
document_line_end :: proc(d: ^Document, line: int) -> int {
	if line + 1 < len(d.lines) {
		return d.lines[line + 1].start - 1
	}
	return len(d.text)
}

// Where the line after it starts, or the end of the text.
document_next_line_start :: proc(d: ^Document, line: int) -> int {
	if line + 1 < len(d.lines) {
		return d.lines[line + 1].start
	}
	return len(d.text)
}

document_line_text :: proc(d: ^Document, line: int) -> string {
	return string(d.text[d.lines[line].start:document_line_end(d, line)])
}

next_column :: proc(column: int, character: rune) -> int {
	if character == '\t' {
		return (column / TabColumns + 1) * TabColumns
	}
	return column + 1
}

document_column_at :: proc(d: ^Document, at: int) -> int {
	line := document_line_at(d, at)
	column := 0
	for character in string(d.text[d.lines[line].start:at]) {
		column = next_column(column, character)
	}
	return column
}

// The place on the line that is closest to a column. A click is rarely on a whole one.
document_at_column :: proc(d: ^Document, line: int, goal: f32) -> int {
	column := 0
	text := document_line_text(d, line)
	for character, i in text {
		next := next_column(column, character)
		if goal < f32(column + next) / 2 {
			return d.lines[line].start + i
		}
		column = next
	}
	return document_line_end(d, line)
}

document_before :: proc(d: ^Document, at: int) -> int {
	_, size := utf8.decode_last_rune(d.text[:at])
	return at - size
}

document_after :: proc(d: ^Document, at: int) -> int {
	_, size := utf8.decode_rune(d.text[at:])
	return at + size
}

is_space :: proc(character: u8) -> bool {
	return character == ' ' || character == '\t' || character == '\n'
}

Character_Class :: enum {
	Space,
	Word,
	Symbol,
}

@(private = "file")
character_class :: proc(character: rune) -> Character_Class {
	if unicode.is_space(character) {
		return .Space
	}
	if character == '_' || unicode.is_letter(character) || unicode.is_number(character) {
		return .Word
	}
	return .Symbol
}

@(private = "file")
class_before :: proc(d: ^Document, at: int) -> Character_Class {
	character, _ := utf8.decode_last_rune(d.text[:at])
	return character_class(character)
}

class_after :: proc(d: ^Document, at: int) -> Character_Class {
	character, _ := utf8.decode_rune(d.text[at:])
	return character_class(character)
}

document_word_before :: proc(d: ^Document, from: int) -> int {
	at := from
	for at > 0 && class_before(d, at) == .Space {
		at = document_before(d, at)
	}
	if at == 0 {
		return 0
	}
	class := class_before(d, at)
	for at > 0 && class_before(d, at) == class {
		at = document_before(d, at)
	}
	return at
}

document_word_after :: proc(d: ^Document, from: int) -> int {
	at := from
	for at < len(d.text) && class_after(d, at) == .Space {
		at = document_after(d, at)
	}
	if at == len(d.text) {
		return at
	}
	class := class_after(d, at)
	for at < len(d.text) && class_after(d, at) == class {
		at = document_after(d, at)
	}
	return at
}

// ── Caret and selection ─────────────────────

document_selection :: proc(d: ^Document) -> (low, high: int) {
	low, high = min(d.caret, d.anchor), max(d.caret, d.anchor)
	switch d.selecting {
	case .Between:
	case .Characters:
		high = document_after(d, high)
	case .Lines:
		low = d.lines[document_line_at(d, low)].start
		high = document_next_line_start(d, document_line_at(d, high))
	}
	return low, high
}

document_selected_text :: proc(d: ^Document) -> string {
	low, high := document_selection(d)
	return string(d.text[low:high])
}

document_move :: proc(d: ^Document, to: int, select: bool) {
	d.caret = to
	if !select {
		d.anchor = to
		d.selecting = .Between
	}
	d.goal_column = -1
	d.last_edit = .None
}

document_move_lines :: proc(d: ^Document, count: int, select: bool) {
	line := document_line_at(d, d.caret) + count
	if line < 0 {
		document_move(d, 0, select)
		return
	}
	if line >= len(d.lines) {
		document_move(d, len(d.text), select)
		return
	}
	goal := d.goal_column
	if goal < 0 {
		goal = document_column_at(d, d.caret)
	}
	document_move(d, document_at_column(d, line, f32(goal)), select)
	d.goal_column = goal
}

document_select_word :: proc(d: ^Document, at: int) {
	line := document_line_at(d, at)
	line_start, line_end := d.lines[line].start, document_line_end(d, line)
	if line_start == line_end {
		document_move(d, at, false)
		return
	}
	// At the end of a line there is only something before it.
	class := class_after(d, at) if at < line_end else class_before(d, at)
	low, high := at, at
	for low > line_start && class_before(d, low) == class {
		low = document_before(d, low)
	}
	for high < line_end && class_after(d, high) == class {
		high = document_after(d, high)
	}
	document_move(d, low, false)
	document_move(d, high, true)
}

document_select_line :: proc(d: ^Document, at: int) {
	line := document_line_at(d, at)
	document_move(d, d.lines[line].start, false)
	document_move(d, document_next_line_start(d, line), true)
}

// ── Keys ────────────────────────────────────

// Puts text in place of the selection.
document_insert :: proc(d: ^Document, text: string, kind: Edit_Kind) {
	low, high := document_selection(d)
	document_replace(d, low, high, text, kind)
}

// Everything a key does, except for the clipboard. Returns false for a key that does nothing
// here. page is how many lines Page Up and Page Down move.
document_key :: proc(d: ^Document, press: ui.Key_Press, page: int) -> bool {
	low, high := document_selection(d)
	select := .Shift in press.modifiers
	word := .Word in press.modifiers
	shortcut := .Shortcut in press.modifiers
	line := document_line_at(d, d.caret)

	#partial switch press.key {
	case .Character:
		buffer, size := utf8.encode_rune(press.character)
		document_insert(d, string(buffer[:size]), .Typing)

	case .Left:
		if word {
			document_move(d, document_word_before(d, d.caret), select)
		} else if shortcut {
			document_move(d, d.lines[line].start, select)
		} else if low < high && !select {
			document_move(d, low, false)
		} else {
			document_move(d, document_before(d, d.caret), select)
		}
	case .Right:
		if word {
			document_move(d, document_word_after(d, d.caret), select)
		} else if shortcut {
			document_move(d, document_line_end(d, line), select)
		} else if low < high && !select {
			document_move(d, high, false)
		} else {
			document_move(d, document_after(d, d.caret), select)
		}
	case .Up:
		if shortcut {
			document_move(d, 0, select)
		} else {
			document_move_lines(d, -1, select)
		}
	case .Down:
		if shortcut {
			document_move(d, len(d.text), select)
		} else {
			document_move_lines(d, 1, select)
		}
	case .Home:
		document_move(d, 0 if shortcut else d.lines[line].start, select)
	case .End:
		document_move(d, len(d.text) if shortcut else document_line_end(d, line), select)
	case .Page_Up:
		document_move_lines(d, -page, select)
	case .Page_Down:
		document_move_lines(d, page, select)

	case .Backspace:
		if low == high {
			if word {
				low = document_word_before(d, low)
			} else if shortcut {
				low = d.lines[line].start
			} else {
				low = document_before(d, low)
			}
		}
		document_replace(d, low, high, "", .Erasing)
	case .Delete:
		if low == high {
			high = document_word_after(d, high) if word else document_after(d, high)
		}
		document_replace(d, low, high, "", .Erasing)
	case .Enter:
		document_new_line(d)
	case .Tab:
		if .Control in press.modifiers {
			return false // goes to another file
		}
		first, last := document_line_at(d, low), document_line_at(d, high)
		if select || first != last {
			if last > first && high == d.lines[last].start {
				last -= 1 // selected up to this line, but nothing on it
			}
			document_indent(d, first, last, outdent = select)
		} else {
			document_insert(d, "\t", .Typing)
		}

	case .A:
		if !shortcut {
			return false
		}
		document_move(d, 0, false)
		document_move(d, len(d.text), true)
	case .Z:
		if !shortcut {
			return false
		}
		if select { 	// with Shift
			document_redo(d)
		} else {
			document_undo(d)
		}
	case .Y:
		if !shortcut {
			return false
		}
		document_redo(d)
	case:
		return false
	}
	return true
}

// The new line starts with the same tabs and spaces as this one.
@(private = "file")
document_new_line :: proc(d: ^Document) {
	low, _ := document_selection(d)
	start := d.lines[document_line_at(d, low)].start
	end := start
	for end < low && (d.text[end] == ' ' || d.text[end] == '\t') {
		end += 1
	}
	text := strings.concatenate({"\n", string(d.text[start:end])}, context.temp_allocator)
	document_insert(d, text, .Typing)
}

// Adds or removes one tab in front of every line, as a single edit, and selects them.
document_indent :: proc(d: ^Document, first, last: int, outdent: bool) {
	start, end := d.lines[first].start, document_line_end(d, last)

	builder := strings.builder_make(context.temp_allocator)
	for line in first ..= last {
		text := document_line_text(d, line)
		if outdent {
			// A tab, or the spaces that look like one.
			spaces := 0
			for spaces < min(len(text), TabColumns) && text[spaces] == ' ' {
				spaces += 1
			}
			text = text[1:] if strings.has_prefix(text, "\t") else text[spaces:]
		} else if len(text) > 0 {
			strings.write_byte(&builder, '\t')
		}
		strings.write_string(&builder, text)
		if line < last {
			strings.write_byte(&builder, '\n')
		}
	}
	text := strings.to_string(builder)
	if text == string(d.text[start:end]) {
		return
	}
	document_replace(d, start, end, text, .Other)
	document_move(d, start, false)
	document_move(d, start + len(text), true)
}
