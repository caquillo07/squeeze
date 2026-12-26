package main

import "core:strings"
import "core:unicode/utf8"

// The part of Vim that only looks: from a place in the text and a command to another place, or
// to the piece of text between two. Nothing here changes the document or the caret.
//
// Vim's quirks are kept where fingers rely on them (cw stops at the end of the word, dw doesn't
// join lines). The comments say which lines are there for that.

// Where a motion goes, and what an operator takes with it.
Vim_Motion :: struct {
	from, to: int, // from is the caret, except for text objects. Either can come first
	kind:     Vim_Motion_Kind,
	column:   int, // for the next up and down to stay in; -1 is the one it ends up in
}

Vim_Motion_Kind :: enum {
	Exclusive, // up to the last character, without it
	Inclusive, // with it
	Lines, // whole lines, from the first to the last one
}

// What an operator works on. Lines include the \n of the last one, when there is one.
Vim_Range :: struct {
	low, high: int,
	lines:     bool,
}

Vim_Find :: struct {
	key:       rune, // f, F, t or T
	character: rune,
}

Vim_Search :: struct {
	text:       string,
	is_forward: bool,
	whole_word: bool, // from * and #
}

VimEndColumn :: max(int) / 2 // after $, up and down stay at the end of the line

// ── Lines ───────────────────────────────────

// The editor shows an empty line after the last \n, and Vim doesn't. Here that line can't be
// reached, so this is where the text ends.
vim_end :: proc(d: ^Document) -> int {
	size := len(d.text)
	if size > 0 && d.text[size - 1] == '\n' {
		return size - 1
	}
	return size
}

vim_last_line :: proc(d: ^Document) -> int {
	return document_line_at(d, vim_end(d))
}

// The place of the last character on a line, or the start of an empty one.
vim_last_character :: proc(d: ^Document, line: int) -> int {
	return max(document_before(d, document_line_end(d, line)), d.lines[line].start)
}

// The first character that isn't a space or a tab, or the end of a line with nothing else.
vim_indent_end :: proc(d: ^Document, line: int) -> int {
	at, end := d.lines[line].start, document_line_end(d, line)
	for at < end && is_space(d.text[at]) {
		at += 1
	}
	return at
}

vim_is_blank_line :: proc(d: ^Document, line: int) -> bool {
	return vim_indent_end(d, line) == document_line_end(d, line)
}

@(private = "file")
is_line_start :: proc(d: ^Document, at: int) -> bool {
	return at == 0 || d.text[at - 1] == '\n'
}

@(private = "file")
is_line_end :: proc(d: ^Document, at: int) -> bool {
	return at == len(d.text) || d.text[at] == '\n'
}

@(private = "file")
is_empty_line :: proc(d: ^Document, at: int) -> bool {
	return is_line_start(d, at) && is_line_end(d, at)
}

// The caret covers a whole tab, and Vim counts it as being in the last column of that.
vim_column :: proc(d: ^Document, at: int) -> int {
	column := document_column_at(d, at)
	if at < len(d.text) && d.text[at] == '\t' {
		return next_column(column, '\t') - 1
	}
	return column
}

// The character that covers a column. On a line that is shorter it's the last one, or the \n.
vim_at_column :: proc(d: ^Document, line: int, goal: int, past_end: bool) -> int {
	column := 0
	for character, i in document_line_text(d, line) {
		column = next_column(column, character)
		if goal < column {
			return d.lines[line].start + i
		}
	}
	return document_line_end(d, line) if past_end else vim_last_character(d, line)
}

// ── Motions ─────────────────────────────────

// Returns false when there is nowhere to go. Vim then drops the whole command.
vim_motion :: proc(d: ^Document, command: Vim_Command, find: Vim_Find, search: Vim_Search) -> (Vim_Motion, bool) {
	caret := d.caret
	line := document_line_at(d, caret)
	last_line := vim_last_line(d)
	count := max(command.count, 1)
	has_operator := command.operator != 0
	// In visual mode the caret can go on the \n, and an operator can take the last character.
	past_end := has_operator || d.selecting != .Between
	big := command.key == 'W' || command.key == 'B' || command.key == 'E'

	m := Vim_Motion {
		from   = caret,
		to     = caret,
		column = -1,
	}
	ok := true

	if command.prefix == 'g' {
		switch command.key {
		case 'g':
			m.kind = .Lines
			m.to = vim_indent_end(d, min(count - 1, last_line))
		case '_':
			if count > 1 && line == last_line {
				return m, false
			}
			to_line := min(line + count - 1, last_line)
			m.kind = .Inclusive
			m.to = vim_last_character(d, to_line)
			for m.to > d.lines[to_line].start && is_space(d.text[m.to]) {
				m.to = document_before(d, m.to)
			}
		case 'e', 'E':
			m.kind = .Inclusive
			m.to, ok = word_end_before(d, caret, command.key == 'E', count)
		case:
			return m, false
		}
		return m, ok
	}

	switch command.key {
	case 'h':
		for _ in 0 ..< count {
			if is_line_start(d, m.to) {
				break
			}
			m.to = document_before(d, m.to)
		}
		ok = m.to != caret || has_operator
	case 'l':
		end := document_line_end(d, line) if past_end else vim_last_character(d, line)
		for _ in 0 ..< count {
			if m.to >= end {
				break
			}
			m.to = document_after(d, m.to)
		}
		ok = m.to != caret || has_operator
	case '0':
		m.to = d.lines[line].start
	case '^':
		m.to = min(vim_indent_end(d, line), vim_last_character(d, line))
	case '$':
		if count > 1 && line == last_line {
			return m, false
		}
		m.kind = .Inclusive
		m.to = document_line_end(d, min(line + count - 1, last_line))
		m.column = VimEndColumn

	case 'j', 'k':
		m.kind = .Lines
		to_line := min(line + count, last_line) if command.key == 'j' else max(line - count, 0)
		m.column = d.goal_column if d.goal_column >= 0 else vim_column(d, caret)
		m.to = vim_at_column(d, to_line, m.column, d.selecting != .Between)
		ok = to_line != line
	case '_':
		m.kind = .Lines
		if count > 1 && line == last_line {
			return m, false
		}
		m.to = vim_indent_end(d, min(line + count - 1, last_line))
	case 'G':
		m.kind = .Lines
		m.to = vim_indent_end(d, last_line if command.count == 0 else min(count - 1, last_line))

	case 'w', 'W':
		on_word := class_at(d, caret, big) != .Space
		if command.operator == 'c' && on_word {
			// Vim's exception: cw leaves the space after the word alone.
			m.kind = .Inclusive
			m.to, _ = word_end_after(d, caret, big, count, is_change = true)
		} else {
			m.to, ok = word_after(d, caret, big, count, stop_at_line_end = has_operator)
			ok ||= has_operator
		}
	case 'e', 'E':
		m.kind = .Inclusive
		m.to, ok = word_end_after(d, caret, big, count, is_change = false)
		ok ||= has_operator
	case 'b', 'B':
		m.to, ok = word_before(d, caret, big, count)

	case 'f', 'F', 't', 'T':
		m.to, ok = find_character(d, caret, {command.key, command.argument}, count, false)
		m.kind = .Inclusive if command.key > 'a' else .Exclusive
	case ';', ',':
		if find.key == 0 {
			return m, false
		}
		again := find
		if command.key == ',' {
			// The same letter in the other case goes the other way.
			again.key = again.key + 'a' - 'A' if again.key < 'a' else again.key + 'A' - 'a'
		}
		m.to, ok = find_character(d, caret, again, count, true)
		m.kind = .Inclusive if again.key > 'a' else .Exclusive

	case '{', '}':
		m.to, ok = paragraph_edge(d, line, count, 1 if command.key == '}' else -1)
		if m.to == vim_end(d) && !is_line_start(d, m.to) {
			m.kind = .Inclusive
			m.to = document_before(d, m.to)
		}
	case '%':
		m.kind = .Inclusive
		m.to, ok = matching_bracket(d, caret)

	case 'n', 'N':
		forward := search.is_forward == (command.key == 'n')
		m.to, ok = find_text(d, search, forward, caret, min(count, MaxVimRepeats))
	case:
		return m, false
	}
	return m, ok
}

// Turns a motion into the text that an operator gets.
vim_motion_range :: proc(d: ^Document, m: Vim_Motion) -> Vim_Range {
	low, high := min(m.from, m.to), max(m.from, m.to)
	low_line, high_line := document_line_at(d, low), document_line_at(d, high)
	if m.kind == .Lines {
		return vim_lines_range(d, low_line, high_line)
	}
	if m.kind == .Inclusive && !is_line_end(d, high) {
		high = document_after(d, high)
	}
	if low_line == high_line {
		return {low, high, false}
	}

	// Vim's rule for motions that end at the start of a line, like } and w: that line isn't
	// touched, and when nothing but its indentation is before them, they take whole lines.
	if m.kind == .Exclusive && is_line_start(d, high) {
		if low <= vim_indent_end(d, low_line) {
			return vim_lines_range(d, low_line, high_line - 1)
		}
		high -= 1
	}
	return {low, high, false}
}

// Another rule, only for d: what goes over more than one line, with only spaces before and after
// it, is whole lines.
vim_whole_lines :: proc(d: ^Document, range: Vim_Range) -> Vim_Range {
	first, last := document_line_at(d, range.low), document_line_at(d, range.high)
	if range.lines || first == last || range.low > vim_indent_end(d, first) {
		return range
	}
	for character in d.text[range.high:document_line_end(d, last)] {
		if !is_space(character) {
			return range
		}
	}
	return vim_lines_range(d, first, last)
}

vim_lines_range :: proc(d: ^Document, first, last: int) -> Vim_Range {
	return {d.lines[first].start, document_next_line_start(d, last), true}
}

// ── Words ───────────────────────────────────

// A big word is anything between spaces. The end of the text and \n are spaces.
@(private = "file")
class_at :: proc(d: ^Document, at: int, big: bool) -> Character_Class {
	if at >= len(d.text) {
		return .Space
	}
	class := class_after(d, at)
	if big && class == .Symbol {
		return .Word
	}
	return class
}

// An empty line counts as a word in most of these.

@(private = "file")
word_after :: proc(d: ^Document, from: int, big: bool, count: int, stop_at_line_end: bool) -> (to: int, ok: bool) {
	at, end := from, vim_end(d)
	for i in 0 ..< count {
		if at >= end {
			return end, false
		}
		class := class_at(d, at, big)
		// dw on the last word of a line doesn't go on to the next line.
		stop := stop_at_line_end && i == count - 1
		was_line_end := is_line_end(d, at)
		at = document_after(d, at)
		if at == end && document_line_at(d, from) == vim_last_line(d) {
			return end, false
		}
		if stop && (was_line_end || is_line_end(d, at)) {
			return at, true
		}
		for class != .Space && class_at(d, at, big) == class {
			at = document_after(d, at)
		}
		for class_at(d, at, big) == .Space && !is_empty_line(d, at) {
			if at >= end || stop && is_line_end(d, at) {
				return at, true
			}
			at = document_after(d, at)
		}
	}
	return at, true
}

@(private = "file")
word_end_after :: proc(d: ^Document, from: int, big: bool, count: int, is_change: bool) -> (to: int, ok: bool) {
	at, end := from, vim_end(d)
	for i in 0 ..< count {
		if at >= end {
			return end, false
		}
		class := class_at(d, at, big)
		at = document_after(d, at)
		if class == .Space || class_at(d, at, big) != class {
			// It was already on the last character. e goes to the next word, cw stays.
			if is_change && i == 0 {
				at = document_before(d, at)
				continue
			}
			for class_at(d, at, big) == .Space {
				if at >= end {
					return end, false
				}
				at = document_after(d, at)
			}
			class = class_at(d, at, big)
		}
		for class_at(d, at, big) == class {
			at = document_after(d, at)
		}
		at = document_before(d, at)
	}
	return at, true
}

@(private = "file")
word_before :: proc(d: ^Document, from: int, big: bool, count: int) -> (to: int, ok: bool) {
	at := from
	for _ in 0 ..< count {
		if at == 0 {
			return 0, false
		}
		at = document_before(d, at)
		for class_at(d, at, big) == .Space && !is_empty_line(d, at) {
			if at == 0 {
				return 0, true
			}
			at = document_before(d, at)
		}
		class := class_at(d, at, big)
		for class != .Space && class_at(d, document_before(d, at), big) == class {
			if at == 0 {
				return 0, true
			}
			at = document_before(d, at)
		}
	}
	return at, true
}

@(private = "file")
word_end_before :: proc(d: ^Document, from: int, big: bool, count: int) -> (to: int, ok: bool) {
	at := from
	for _ in 0 ..< count {
		if at == 0 {
			return 0, false
		}
		class := class_at(d, at, big)
		at = document_before(d, at)
		for class != .Space && class_at(d, at, big) == class {
			if at == 0 {
				return 0, true
			}
			at = document_before(d, at)
		}
		for class_at(d, at, big) == .Space && !is_empty_line(d, at) {
			if at == 0 {
				return 0, true
			}
			at = document_before(d, at)
		}
	}
	return at, true
}

// ── Finding ─────────────────────────────────

@(private = "file")
find_character :: proc(d: ^Document, from: int, find: Vim_Find, count: int, is_repeat: bool) -> (to: int, ok: bool) {
	line := document_line_at(d, from)
	start, end := d.lines[line].start, document_line_end(d, line)
	forward := find.key == 'f' || find.key == 't'
	is_before := find.key == 't' || find.key == 'T' // stops one short
	left := count
	// t stops right before the character, so ; has to look past that one or it would stay.
	skip := is_repeat && is_before && count == 1

	at := from
	for {
		if (forward && at >= end) || (!forward && at <= start) {
			return from, false
		}
		at = document_after(d, at) if forward else document_before(d, at)
		if at == end {
			return from, false
		}
		character, _ := utf8.decode_rune(d.text[at:])
		if character == find.character && !skip {
			left -= 1
			if left == 0 {
				break
			}
		}
		skip = false
	}
	if is_before {
		at = document_before(d, at) if forward else document_after(d, at)
	}
	return at, true
}

// Goes on at the other end of the file when there is nothing left. The text is taken as it is:
// no patterns.
@(private = "file")
find_text :: proc(d: ^Document, search: Vim_Search, forward: bool, from, count: int) -> (to: int, ok: bool) {
	if search.text == "" {
		return from, false
	}
	text := string(d.text[:])
	at := from
	for _ in 0 ..< count {
		start := at
		wrapped := false
		for {
			found: int
			if forward {
				next := 0 if wrapped && at == len(text) else document_after(d, at)
				found = strings.index(text[next:], search.text)
				found += next if found >= 0 else 0
			} else {
				// One that starts before the caret can go on past it.
				found = strings.last_index(text[:min(at + len(search.text) - 1, len(text))], search.text)
			}
			if found < 0 {
				if wrapped {
					return from, false
				}
				wrapped = true
				at = len(text)
				continue
			}
			at = found
			if !search.whole_word || is_whole_word(d, at, at + len(search.text)) {
				break
			}
			if wrapped && (at >= start if forward else at <= start) {
				return from, false
			}
		}
	}
	return at, true
}

@(private = "file")
is_whole_word :: proc(d: ^Document, low, high: int) -> bool {
	starts := low == 0 || class_at(d, document_before(d, low), false) != .Word
	return starts && class_at(d, high, false) != .Word
}

// What * and # look for: the word under the caret, or the next one on the line. When there is
// none, the next symbols.
vim_word_at :: proc(d: ^Document, from: int) -> (low, high: int, is_word: bool) {
	for any_symbol in ([2]bool{false, true}) {
		low = from
		for !is_line_end(d, low) && class_at(d, low, any_symbol) != .Word {
			low = document_after(d, low)
		}
		if !is_line_end(d, low) {
			return run_start(d, low, false), run_end(d, low, false), !any_symbol
		}
	}
	return from, from, false
}

// The empty line after this paragraph or before it.
@(private = "file")
paragraph_edge :: proc(d: ^Document, from_line, count, direction: int) -> (to: int, ok: bool) {
	line, last := from_line, vim_last_line(d)
	left := count
	for left > 0 {
		left -= 1
		was_in_text := false
		for {
			is_empty := d.lines[line].start == document_line_end(d, line)
			if is_empty && was_in_text {
				break
			}
			was_in_text ||= !is_empty
			next := line + direction
			if next < 0 || next > last {
				if left > 0 {
					return d.caret, false
				}
				return vim_end(d) if direction > 0 else 0, true
			}
			line = next
		}
	}
	return d.lines[line].start, true
}

// ── Brackets ────────────────────────────────

// Goes from the first bracket at or after the caret on its line to the one it belongs to.
@(private = "file")
matching_bracket :: proc(d: ^Document, from: int) -> (to: int, ok: bool) {
	brackets := "()[]{}"
	at := from
	for !is_line_end(d, at) && strings.index_byte(brackets, d.text[at]) < 0 {
		at += 1
	}
	if is_line_end(d, at) {
		return from, false
	}
	which := strings.index_byte(brackets, d.text[at])
	if which % 2 == 0 {
		to, ok = closing_bracket(d, at + 1, brackets[which], brackets[which + 1])
	} else {
		to, ok = opening_bracket(d, at, brackets[which - 1], brackets[which])
	}
	return to if ok else from, ok
}

// The first closing one from here on that wasn't opened from here on.
@(private = "file")
closing_bracket :: proc(d: ^Document, from: int, open, close: u8) -> (at: int, ok: bool) {
	depth := 0
	for i in from ..< len(d.text) {
		if d.text[i] == open {
			depth += 1
		} else if d.text[i] == close {
			if depth == 0 {
				return i, true
			}
			depth -= 1
		}
	}
	return from, false
}

// The last opening one before here that isn't closed before here.
@(private = "file")
opening_bracket :: proc(d: ^Document, from: int, open, close: u8) -> (at: int, ok: bool) {
	depth := 0
	#reverse for character, i in d.text[:from] {
		if character == close {
			depth += 1
		} else if character == open {
			if depth == 0 {
				return i, true
			}
			depth -= 1
		}
	}
	return from, false
}

// ── Text objects ────────────────────────────

// iw, a", i{ and so on. low and high are what is selected in visual mode, and both the caret
// otherwise.
vim_text_object :: proc(d: ^Document, command: Vim_Command, low, high: int) -> (range: Vim_Range, ok: bool) {
	around := command.prefix == 'a'
	count := max(command.count, 1)
	switch command.key {
	case 'w', 'W':
		return word_object(d, low, high, command.key == 'W', around, count)
	case 'p':
		return paragraph_object(d, d.caret, around, count)
	case '"', '\'', '`':
		return quote_object(d, d.caret, u8(command.key), around)
	case '(', ')', 'b':
		return bracket_object(d, low, high, '(', ')', around, count)
	case '{', '}', 'B':
		return bracket_object(d, low, high, '{', '}', around, count)
	case '[', ']':
		return bracket_object(d, low, high, '[', ']', around, count)
	case '<', '>':
		return bracket_object(d, low, high, '<', '>', around, count)
	}
	return {}, false
}

// Where the word, or the space between two words, ends. Stays on the line.
@(private = "file")
run_end :: proc(d: ^Document, from: int, big: bool) -> int {
	at := from
	class := class_at(d, from, big)
	for !is_line_end(d, at) && class_at(d, at, big) == class {
		at = document_after(d, at)
	}
	return at
}

@(private = "file")
run_start :: proc(d: ^Document, from: int, big: bool) -> int {
	at := from
	class := class_at(d, from, big)
	for !is_line_start(d, at) && class_at(d, document_before(d, at), big) == class {
		at = document_before(d, at)
	}
	return at
}

// A word and the space between two words take turns. "Around" takes a word with the space after it,
// or the space with the word after it when that is where it starts.
@(private = "file")
word_object :: proc(
	d: ^Document,
	selected_low, selected_high: int,
	big, around: bool,
	count: int,
) -> (
	range: Vim_Range,
	ok: bool,
) {
	low, high := selected_low, selected_high
	is_extending := document_after(d, low) < high
	if !is_extending {
		low = run_start(d, low, big)
		high = low
	}
	starts_with_space := class_at(d, high, big) == .Space
	for _ in 0 ..< count {
		if is_line_end(d, high) {
			break
		}
		if !around {
			high = run_end(d, high, big)
			continue
		}
		for wants_space in ([2]bool{starts_with_space, !starts_with_space}) {
			if (class_at(d, high, big) == .Space) == wants_space {
				high = run_end(d, high, big)
			}
		}
	}
	// The last word of a line has no space after it, so take the one before it. But not the
	// indentation.
	ends_with_space := high > low && class_at(d, document_before(d, high), big) == .Space
	if around && !is_extending && !starts_with_space && !ends_with_space && !is_line_start(d, low) {
		before := run_start(d, document_before(d, low), big)
		if class_at(d, before, big) == .Space && !is_line_start(d, before) {
			low = before
		}
	}
	return {low, high, false}, true
}

// Paragraphs and the blank lines between them take turns too.
@(private = "file")
paragraph_object :: proc(d: ^Document, from: int, around: bool, count: int) -> (range: Vim_Range, ok: bool) {
	first, end := document_line_at(d, from), vim_last_line(d)
	starts_blank := vim_is_blank_line(d, first)
	for first > 0 && vim_is_blank_line(d, first - 1) == starts_blank {
		first -= 1
	}
	last := first - 1
	for i in 0 ..< count * (2 if around else 1) {
		if last == end {
			is_only_missing_blanks := around && !starts_blank && i == 2 * count - 1
			if !is_only_missing_blanks {
				return {}, false
			}
			for first > 0 && vim_is_blank_line(d, first - 1) {
				first -= 1
			}
			break
		}
		last += 1
		is_blank := vim_is_blank_line(d, last)
		for last < end && vim_is_blank_line(d, last + 1) == is_blank {
			last += 1
		}
	}
	return vim_lines_range(d, first, last), true
}

// The string that the caret is in, or else the next one on the line. (Vim takes what is between two
// strings for a string too.)
@(private = "file")
quote_object :: proc(d: ^Document, from: int, quote: u8, around: bool) -> (range: Vim_Range, ok: bool) {
	next_quote :: proc(text: []u8, from: int, quote: u8) -> int {
		for i := from; i < len(text); i += 1 {
			if text[i] == '\\' {
				i += 1
			} else if text[i] == quote {
				return i
			}
		}
		return -1
	}
	line := document_line_at(d, from)
	start := d.lines[line].start
	text := d.text[start:document_line_end(d, line)]
	caret := from - start

	open := next_quote(text, 0, quote)
	close := -1
	for open >= 0 {
		close = next_quote(text, open + 1, quote)
		if close < 0 {
			return {}, false
		}
		if caret <= close {
			break
		}
		open = next_quote(text, close + 1, quote)
	}
	if open < 0 {
		return {}, false
	}
	if !around {
		return {start + open + 1, start + close, false}, true
	}
	low, high := open, close + 1
	for high < len(text) && is_space(text[high]) {
		high += 1
	}
	if high == close + 1 {
		for low > 0 && is_space(text[low - 1]) {
			low -= 1
		}
	}
	return {start + low, start + high, false}, true
}

@(private = "file")
bracket_object :: proc(
	d: ^Document,
	selected_low, selected_high: int,
	open, close: u8,
	around: bool,
	count: int,
) -> (
	range: Vim_Range,
	ok: bool,
) {
	is_extending := document_after(d, selected_low) < selected_high
	at := selected_low
	if !is_extending {
		// Not inside of any: then it's the next one.
		is_close := at < len(d.text) && d.text[at] == close
		if _, is_inside := opening_bracket(d, at, open, close); !is_inside && !is_close {
			for at < len(d.text) && d.text[at] != open {
				if d.text[at] == close {
					return {}, false
				}
				at += 1
			}
		}
	}
	is_on_open := !is_extending && at < len(d.text) && d.text[at] == open
	left := count
	for {
		opened := at
		if !is_on_open {
			opened = opening_bracket(d, at, open, close) or_return
		}
		is_on_open = false
		closed := closing_bracket(d, opened + 1, open, close) or_return
		at = opened
		left -= 1
		if left > 0 {
			continue
		}
		if around {
			range = {opened, closed + 1, false}
		} else {
			range = inside_brackets(d, opened, closed)
		}
		// In visual mode, the same thing again takes the brackets around these.
		if !is_extending || range.low < selected_low || range.high > selected_high {
			return range, true
		}
	}
}

// When the brackets are on lines of their own, those lines stay.
@(private = "file")
inside_brackets :: proc(d: ^Document, open, close: int) -> Vim_Range {
	low, high := open + 1, close
	if low < high && d.text[low] == '\n' {
		low += 1
	}
	close_line := document_line_at(d, close)
	if d.lines[close_line].start > low && vim_indent_end(d, close_line) == close {
		high = d.lines[close_line].start
	}
	if low < high && is_line_start(d, low) && is_line_start(d, high) {
		return vim_lines_range(d, document_line_at(d, low), document_line_at(d, high) - 1)
	}
	return {low, max(low, high), false}
}
