package main

import "../core/ui"
import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"

// The editor without its window: keys in, text out.

@(private = "file")
document_with :: proc(text: string, name := "test.odin") -> ^Document {
	d := document_new(strings.concatenate({"/tmp/", name}, context.temp_allocator))
	document_load(d, transmute([]u8)text)
	return d
}

@(private = "file")
press :: proc(d: ^Document, key: ui.Key, modifiers: bit_set[ui.Key_Modifier] = {}, times := 1) {
	for _ in 0 ..< times {
		document_key(d, {key = key, modifiers = modifiers}, 10)
	}
}

@(private = "file")
type :: proc(d: ^Document, text: string) {
	for character in text {
		document_key(d, {character = character}, 10)
	}
}

// The line starts and what each line is inside of have to be the same as when the text is
// loaded from scratch.
@(private = "file")
expect_lines_are_right :: proc(t: ^testing.T, d: ^Document, loc := #caller_location) -> bool {
	fresh := document_with(string(d.text[:]))
	defer document_close(fresh)
	if !testing.expect_value(t, len(d.lines), len(fresh.lines), loc = loc) {
		return false
	}
	for line, i in d.lines {
		if !testing.expect_value(t, line, fresh.lines[i], loc = loc) {
			return false
		}
	}
	return true
}

@(test)
typing_undo_and_redo :: proc(t: ^testing.T) {
	d := document_with("")
	defer document_close(d)
	type(d, "one two")
	press(d, .Enter)
	type(d, "three")
	testing.expect_value(t, string(d.text[:]), "one two\nthree")
	testing.expect(t, d.is_changed)

	// A word at a time.
	press(d, .Z, {.Shortcut})
	testing.expect_value(t, string(d.text[:]), "one two\n")
	press(d, .Z, {.Shortcut})
	testing.expect_value(t, string(d.text[:]), "one ")
	press(d, .Z, {.Shortcut}, 5)
	testing.expect_value(t, string(d.text[:]), "")
	testing.expect(t, !d.is_changed)

	press(d, .Z, {.Shortcut, .Shift}, 9)
	testing.expect_value(t, string(d.text[:]), "one two\nthree")
	testing.expect_value(t, d.caret, len(d.text))

	// Something new after an undo: the old future is gone.
	press(d, .Z, {.Shortcut})
	type(d, "3")
	press(d, .Z, {.Shortcut, .Shift})
	testing.expect_value(t, string(d.text[:]), "one two\n3")
}

@(test)
selection_is_replaced_and_comes_back :: proc(t: ^testing.T) {
	d := document_with("hello world")
	defer document_close(d)
	press(d, .Right, {.Word, .Shift})
	testing.expect_value(t, document_selected_text(d), "hello")
	type(d, "bye")
	testing.expect_value(t, string(d.text[:]), "bye world")
	press(d, .Z, {.Shortcut})
	testing.expect_value(t, document_selected_text(d), "hello")

	// Without Shift the caret goes to the end that the arrow points to.
	press(d, .Left)
	testing.expect_value(t, d.caret, 0)
	testing.expect_value(t, document_selected_text(d), "")
}

@(test)
moving_past_the_ends_and_through_an_empty_file :: proc(t: ^testing.T) {
	for text in ([?]string{"", "\n", "a", "é\n\n漢字", "\xff\xfe broken"}) {
		d := document_with(text)
		defer document_close(d)
		for key in ui.Key {
			for modifiers in ([?]bit_set[ui.Key_Modifier]{{}, {.Word}, {.Shortcut}, {.Shift}}) {
				press(d, key, modifiers, 4)
			}
		}
		press(d, .Z, {.Shortcut}, 200)
		testing.expect_value(t, string(d.text[:]), text)
	}
}

@(test)
columns_with_tabs_and_wide_bytes :: proc(t: ^testing.T) {
	d := document_with("\ta\té!\nlonger line here\nab")
	defer document_close(d)
	// é is two bytes and one column. The second tab goes from column 5 to 8.
	testing.expect_value(t, document_column_at(d, strings.index(string(d.text[:]), "!")), 9)
	testing.expect_value(t, document_at_column(d, 0, 1.9), 0) // the near half of the tab
	testing.expect_value(t, document_at_column(d, 0, 2.1), 1)
	testing.expect_value(t, document_at_column(d, 0, 99), document_line_end(d, 0))

	// Down through a short line and back up lands where it started.
	document_move(d, d.lines[1].start + 11, false)
	press(d, .Down)
	testing.expect_value(t, d.caret, len(d.text))
	press(d, .Up)
	testing.expect_value(t, d.caret, d.lines[1].start + 11)
}

@(test)
words_and_lines_by_clicking :: proc(t: ^testing.T) {
	d := document_with("foo_bar(x)\n\nend")
	defer document_close(d)
	document_select_word(d, 3)
	testing.expect_value(t, document_selected_text(d), "foo_bar")
	document_select_word(d, 10) // the end of the line
	testing.expect_value(t, document_selected_text(d), ")")
	document_select_word(d, 11) // an empty line
	testing.expect_value(t, document_selected_text(d), "")
	document_select_line(d, 2)
	testing.expect_value(t, document_selected_text(d), "foo_bar(x)\n")
	document_select_line(d, 13)
	testing.expect_value(t, document_selected_text(d), "end")
}

@(test)
new_lines_and_tabs_indent :: proc(t: ^testing.T) {
	d := document_with("\tif x {")
	defer document_close(d)
	press(d, .End)
	press(d, .Enter)
	press(d, .Tab)
	type(d, "y()")
	testing.expect_value(t, string(d.text[:]), "\tif x {\n\t\ty()")

	press(d, .A, {.Shortcut})
	press(d, .Tab)
	testing.expect_value(t, string(d.text[:]), "\t\tif x {\n\t\t\ty()")
	press(d, .Tab, {.Shift}, 2)
	testing.expect_value(t, string(d.text[:]), "if x {\n\ty()")
	press(d, .Z, {.Shortcut}, 3)
	testing.expect_value(t, string(d.text[:]), "\tif x {\n\t\ty()")
}

@(test)
files_that_are_not_plain_text :: proc(t: ^testing.T) {
	crlf := document_with("a\r\nb\r\n")
	defer document_close(crlf)
	testing.expect(t, crlf.disk.is_crlf)
	testing.expect_value(t, string(crlf.text[:]), "a\nb\n")
	testing.expect_value(t, len(crlf.lines), 3)
	testing.expect(t, !crlf.is_changed)

	binary := document_with("\x7fELF\x00\x01")
	defer document_close(binary)
	testing.expect(t, binary.problem != "")

	missing := document_open("/no/such/file")
	defer document_close(missing)
	testing.expect(t, missing.problem != "")
	folder := document_open("/tmp")
	defer document_close(folder)
	testing.expect(t, folder.problem != "")
}

@(test)
random_edits_keep_the_lines_right :: proc(t: ^testing.T) {
	Start :: "package main\n\n/* a\n/* b */ */\nx := `raw\nstring` + \"text\"\n// end"
	pieces := [?]string{"\n", "/*", "*/", "`", "\"", "é", "\t", "word", "//", "a\nb\nc"}
	d := document_with(Start)
	defer document_close(d)
	for _ in 0 ..< 3000 {
		low, high := rand.int_max(len(d.text) + 1), rand.int_max(len(d.text) + 1)
		if low > high {
			low, high = high, low
		}
		switch rand.int_max(10) {
		case 0:
			document_undo(d)
		case 1:
			document_redo(d)
		case 2:
			document_replace(d, low, min(high, low + 30), "", .Other)
		case:
			document_replace(d, low, min(high, low + 3), rand.choice(pieces[:]), .Other)
		}
		if !expect_lines_are_right(t, d) {
			return
		}
	}
	for d.edits_done < len(d.edits) {
		document_redo(d)
	}
	last := strings.clone(string(d.text[:]), context.temp_allocator)
	for d.is_changed {
		document_undo(d)
	}
	testing.expect_value(t, string(d.text[:]), Start)
	for d.edits_done < len(d.edits) {
		document_redo(d)
	}
	testing.expect_value(t, string(d.text[:]), last)
	expect_lines_are_right(t, d)
}

@(test)
odin_gets_the_right_colors :: proc(t: ^testing.T) {
	expect_kind :: proc(t: ^testing.T, line, token: string, expected: Token_Kind, loc := #caller_location) {
		wanted := strings.index(line, token)
		inside: Inside
		for at := 0; at < len(line); {
			end, kind := next_token(line, at, &inside)
			if at == wanted {
				testing.expect_value(t, line[at:end], token, loc = loc)
				testing.expect_value(t, name_kind(line, at, end) if kind == .Name else kind, expected, loc = loc)
				return
			}
			at = end
		}
		testing.expectf(t, false, "%q is not a token", token, loc = loc)
	}
	expect_kind(t, "main :: proc() {", "main", .Call)
	expect_kind(t, "main :: proc() {", "proc", .Keyword)
	expect_kind(t, "MAX_TEXT :: 64 * 1024", "MAX_TEXT", .Constant)
	expect_kind(t, "Size :: 64", "64", .Number)
	expect_kind(t, "for i in 0..<10 {", "0", .Number)
	expect_kind(t, "for i in 0..<10 {", "10", .Number)
	expect_kind(t, "file: ^os.File", "File", .Type)
	expect_kind(t, "os.open(path, {.Write})", "open", .Call)
	expect_kind(t, "os.open(path, {.Write})", "Write", .Field)
	expect_kind(t, "x := \"a \\\" b\" // c", "\"a \\\" b\"", .String)
	expect_kind(t, "x := \"a \\\" b\" // c", "// c", .Comment)
	expect_kind(t, "a /* b */ c", "/* b */", .Comment)
	expect_kind(t, "\"never closed\\", "\"never closed\\", .String)
	expect_kind(t, "len(#directory)", "#directory", .Directive)
}

@(test)
outside_changes_leave_the_caret_and_undo_alone :: proc(t: ^testing.T) {
	d := document_with("one\ntwo\nthree\n")
	defer document_close(d)

	// Typed in the middle of a word, with lines coming and going around it.
	document_move(d, 5, false)
	type(d, "XY")
	document_take_changes(d, {{0, 0, "zero\n"}, {10, 16, ""}})
	testing.expect_value(t, string(d.text[:]), "zero\none\ntXYwo\n")
	testing.expect_value(t, d.caret, 12)
	type(d, "Z") // still the same word
	document_undo(d)
	testing.expect_value(t, string(d.text[:]), "zero\none\ntwo\n")
	testing.expect_value(t, d.caret, 10)

	// What can be redone moves along too.
	document_take_changes(d, {{0, 5, ""}})
	document_redo(d)
	testing.expect_value(t, string(d.text[:]), "one\ntXYZwo\n")
	document_undo(d)

	// Over something that was typed: undo goes back one change at a time.
	type(d, "XY")
	document_take_changes(d, {{4, 9, "written over"}})
	testing.expect_value(t, string(d.text[:]), "one\nwritten over\n")
	document_undo(d)
	testing.expect_value(t, string(d.text[:]), "one\ntXYwo\n")
	document_undo(d)
	testing.expect_value(t, string(d.text[:]), "one\ntwo\n")
	document_redo(d)
	document_redo(d)
	testing.expect_value(t, string(d.text[:]), "one\nwritten over\n")
}

@(test)
outside_changes_at_random :: proc(t: ^testing.T) {
	for _ in 0 ..< 200 {
		d := document_with("one\ntwo\nthree\nfour\nfive\nsix\n")
		defer document_close(d)
		count := 0
		// Every letter that somebody writes is a new one.
		written: [dynamic]rune // by the other program, which deletes nothing
		written.allocator = context.temp_allocator
		for _ in 0 ..< 40 {
			low := rand.int_max(len(d.text) + 1)
			high := min(low + rand.int_max(6), len(d.text))
			for at in ([?]^int{&low, &high}) {
				for at^ < len(d.text) && d.text[at^] & 0xC0 == 0x80 {
					at^ -= 1 // to the start of a letter
				}
			}
			count += 1
			switch rand.int_max(6) {
			case 0, 1:
				document_move(d, low, false)
				type(d, fmt.tprintf("%r", 'А' + rune(count)))
			case 2:
				document_replace(d, low, high, "", .Other)
			case 3:
				document_undo(d)
			case 4:
				document_redo(d)
			case 5:
				letter := '一' + rune(count)
				document_take_changes(d, {{low, low, fmt.tprintf("%r", letter)}, {high, high, "\n"}})
				append(&written, letter)
			}
			if !expect_lines_are_right(t, d) {
				return
			}
			testing.expect(t, d.caret <= len(d.text) && d.anchor <= len(d.text))
		}

		for d.edits_done < len(d.edits) {
			document_redo(d)
		}
		last := strings.clone(string(d.text[:]), context.temp_allocator)
		has_outside := false
		for edit in d.edits {
			has_outside ||= edit.outside
		}
		for d.edits_done > 0 {
			document_undo(d)
		}
		first := string(d.text[:])
		for count in 0 ..= 40 {
			testing.expectf(t, !strings.contains_rune(first, 'А' + rune(count)), "%q", first)
		}
		if !has_outside {
			// All that the user did is gone, and nothing that the other program did.
			for letter in written {
				testing.expectf(t, strings.contains_rune(first, letter), "%r is gone from %q", letter, first)
			}
		}
		for d.edits_done < len(d.edits) {
			document_redo(d)
		}
		testing.expect_value(t, string(d.text[:]), last)
		expect_lines_are_right(t, d)
	}
}
