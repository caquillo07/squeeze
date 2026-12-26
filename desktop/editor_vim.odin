package main

import "../core/ui"
import "core:fmt"
import vmem "core:mem/virtual"
import "core:strings"
import "core:time"
import "core:unicode"
import "core:unicode/utf8"

// Vim's keys for the editor. This is a layer that gets every key first, and changes the
// document through the same procs as the plain keys do. While it's off, it does nothing.
//
// Vim is a small language: 2d3w is a count, an operator, a count and a motion. So the keys are
// collected until they are a whole command (vim_parse), and then it runs (vim_run). A motion
// only says where to go (editor_vim_motions.odin), and an operator does something to the text on
// the way there. Every motion works with every operator without anybody writing the pair down.
//
// Every key is one character, as in Vim: Escape is \e and Control+R is \x12. That makes the keys
// of a command, of an insert and of a macro plain text. A macro is played by feeding its text
// back in.
//
// Visual mode is not a mode here. It is a document that is selecting characters or lines.
//
// Not here: visual block, commands after : except for :w, patterns in a search, marks, settings. In a file that
// ends with \n, the empty line that the editor shows after it is out of reach, as in Vim.

Vim :: struct {
	is_on:            bool,
	is_inserting:     bool,
	keys:             [dynamic; MaxVimKeys]u8, // of the command so far
	page:             int, // lines
	insert_caret:     int, // where the last key left it. Elsewhere means that the mouse moved it
	indent_only:      bool, // the line was just opened, with nothing on it but its indentation
	change:           Vim_Change, // for the dot
	is_repeating:     bool, // keys come from the dot, not from the user
	find:             Vim_Find, // for ; and ,
	search:           Vim_Search, // for n and N
	search_text:      Vim_Text, // owns its text
	problem:          Vim_Problem, // said in the status bar until the next key
	registers:        [VimRegisters]Vim_Register,
	last_register:    int, // what p uses without a name
	recording:        rune, // the register a macro goes to; 0 when there is none
	last_macro:       rune, // for @@
	macro_depth:      int,
	macro_started:    time.Tick,
	macro_undo:       int, // len(Document.edit_text) then

	// gd and :w, for the editor.
	wants_definition: bool,
	wants_save:       bool,
	wants_tab:        int, // that many to the right, or to the left when it's negative
}

MaxVimKeys :: 256
MaxVimCount :: 1_000_000
MaxVimRepeats :: 1_000 // of an insert or a search
MaxVimShift :: 100 // tabs
MaxVimCopies :: 1024 * 1024 // bytes that a count can paste
MaxVimMacroDepth :: 200 // a macro can play itself
VimMacroSeconds :: 5 // a macro can also go on forever, or fill the memory
MaxVimMacroUndo :: 4 * MaxFileBytes

Vim_Problem :: enum {
	None,
	Not_Found,
	No_Colon,
}

// a to z, what was yanked last, and what was deleted last.
VimRegisters :: 28
VimYanked :: 26
VimDeleted :: 27

Vim_Register :: struct {
	text:  Vim_Text,
	lines: bool, // it goes on lines of its own
}

// Text that changes as a whole. Its memory is used again for the next one, and a big one goes
// back to the system.
Vim_Text :: struct {
	bytes: [dynamic]u8,
	arena: vmem.Arena,
}

// The last command that changed something.
Vim_Change :: struct {
	command:    Vim_Command,
	typed:      Vim_Text, // the keys in insert mode after it
	// How much was selected, when that is what it worked on.
	selecting:  Selecting,
	lines:      int, // after the first one
	characters: int, // on the last line
}

// "a2d3w: register a, count 6, operator d, key w.
Vim_Command :: struct {
	register: rune, // 0 when none was named
	count:    int, // 0 when none was given
	operator: rune, // d c y < > u U ~ or 0
	prefix:   rune, // the g of gg, the i of iw
	key:      rune, // 0 for an operator on the selection
	argument: rune, // the character after f, F, t, T, r, q and @
	text:     string, // what was typed after /, ? and :
}

VimEscape :: '\e'

// Keys that are not a character, with the numbers that macOS gives them.
VimUp :: rune(0xF700)
VimDown :: rune(0xF701)
VimLeft :: rune(0xF702)
VimRight :: rune(0xF703)
VimDelete :: rune(0xF728)
VimHome :: rune(0xF729)
VimEnd :: rune(0xF72B)
VimPageUp :: rune(0xF72C)
VimPageDown :: rune(0xF72D)

// ── Keys in ─────────────────────────────────

// Returns false for a key that isn't Vim's, like Command+C. The document gets it as always.
vim_key :: proc(v: ^Vim, d: ^Document, press: ui.Key_Press, page: int) -> bool {
	if !v.is_on {
		return false
	}
	key := vim_key_character(press)
	if key == 0 {
		if .Shortcut in press.modifiers || .Word in press.modifiers {
			clear(&v.keys)
		}
		return false
	}
	v.page = page
	vim_settle(v, d)
	if v.recording != 0 {
		if key == 'q' && len(v.keys) == 0 && !v.is_inserting {
			v.recording = 0
			return true
		}
		vim_text_append_key(&v.registers[vim_register_index(v.recording)].text, key)
	}
	vim_feed(v, d, key)
	vim_settle(v, d)
	return true
}

// Returns 0 for the others. A letter with Control only counts when the editor has no shortcut
// there, which matters on Linux.
@(private = "file")
vim_key_character :: proc(press: ui.Key_Press) -> rune {
	if press.key == .Character {
		return press.character
	}
	if .Control in press.modifiers && .Shift not_in press.modifiers {
		#partial switch press.key {
		case .D:
			return '\x04'
		case .F:
			return '\x06'
		case .R:
			return '\x12'
		case .U:
			return '\x15'
		case .W:
			return '\x17'
		case .Left_Bracket:
			return VimEscape
		}
		if .Shortcut not_in press.modifiers {
			#partial switch press.key {
			case .B:
				return '\x02'
			case .C:
				return VimEscape
			}
		}
	}
	#partial switch press.key {
	case .Escape:
		return VimEscape
	case .Enter:
		return '\n'
	case .Backspace:
		if press.modifiers == {} || press.modifiers == {.Shift} {
			return '\b'
		}
		return '\x17' if .Word in press.modifiers else 0
	}
	if press.modifiers != {} {
		return 0
	}
	#partial switch press.key {
	case .Tab:
		return '\t'
	case .Up:
		return VimUp
	case .Down:
		return VimDown
	case .Left:
		return VimLeft
	case .Right:
		return VimRight
	case .Home:
		return VimHome
	case .End:
		return VimEnd
	case .Page_Up:
		return VimPageUp
	case .Page_Down:
		return VimPageDown
	case .Delete:
		return VimDelete
	}
	return 0
}

// The way back, for typing in insert mode.
@(private = "file")
vim_key_press :: proc(key: rune) -> (press: ui.Key_Press, ok: bool) {
	switch key {
	case '\n':
		return {key = .Enter}, true
	case '\t':
		return {key = .Tab}, true
	case '\b':
		return {key = .Backspace}, true
	case '\x17':
		return {key = .Backspace, modifiers = {.Word}}, true
	case '\x15':
		return {key = .Backspace, modifiers = {.Shortcut}}, true
	case VimDelete:
		return {key = .Delete}, true
	case VimUp:
		return {key = .Up}, true
	case VimDown:
		return {key = .Down}, true
	case VimLeft:
		return {key = .Left}, true
	case VimRight:
		return {key = .Right}, true
	case VimHome:
		return {key = .Home}, true
	case VimEnd:
		return {key = .End}, true
	case VimPageUp:
		return {key = .Page_Up}, true
	case VimPageDown:
		return {key = .Page_Down}, true
	}
	return {character = key}, !unicode.is_control(key)
}

// One key, from the keyboard, the dot or a macro. Returns false when the command it finished
// could not be done, which is where a macro stops.
@(private = "file")
vim_feed :: proc(v: ^Vim, d: ^Document, key: rune) -> bool {
	v.problem = .None
	if v.is_inserting {
		vim_insert_key(v, d, key)
		return true
	}

	if key == VimEscape {
		if len(v.keys) == 0 && d.selecting == .Between {
			return false
		}
		clear(&v.keys)
		document_move(d, d.caret, false)
		return true
	}
	is_text := strings.contains_any(string(v.keys[:]), "/?:")
	if key == '\b' && is_text {
		_, size := utf8.decode_last_rune(v.keys[:])
		resize(&v.keys, len(v.keys) - size)
		return true
	}
	encoded, size := utf8.encode_rune(key)
	if len(v.keys) + size > MaxVimKeys {
		clear(&v.keys)
		return false
	}
	append(&v.keys, ..encoded[:size])

	command, state := vim_parse(string(v.keys[:]), d.selecting != .Between)
	if state == .Incomplete {
		return true
	}
	// The text of a search is still in there.
	defer clear(&v.keys)
	return state == .Complete && vim_run(v, d, command)
}

// Brings the caret and the mode in line with each other. The mouse, Command+Z and a jump to a
// definition put the caret in places where normal mode doesn't have it, and dragging selects.
vim_settle :: proc(v: ^Vim, d: ^Document) {
	if !v.is_on || v.is_inserting {
		return
	}
	end := vim_end(d)
	if d.selecting == .Between && d.caret != d.anchor {
		// What is selected stays the same: now the last character is one that the caret is on.
		d.selecting = .Characters
		if d.caret > d.anchor {
			d.caret = document_before(d, d.caret)
		} else {
			d.anchor = document_before(d, d.anchor)
		}
	}
	d.caret = min(d.caret, end)
	d.anchor = min(d.anchor, end)
	if d.selecting == .Between {
		line := document_line_at(d, d.caret)
		d.caret = min(d.caret, vim_last_character(d, line))
		d.anchor = d.caret
	}
}

// Back to normal mode with nothing pending, for when the document goes away or Vim is turned
// off.
vim_reset :: proc(v: ^Vim, d: ^Document) {
	if v.is_inserting {
		vim_insert_key(v, d, VimEscape)
	}
	if d.selecting != .Between {
		document_move(d, d.caret, false)
	}
	clear(&v.keys)
	v.recording = 0
}

// For the status bar.
vim_mode_name :: proc(v: ^Vim, d: ^Document) -> string {
	switch {
	case !v.is_on:
		return "VIM OFF"
	case v.is_inserting:
		return "INSERT"
	case d == nil:
		return "NORMAL"
	case d.selecting == .Lines:
		return "V-LINE"
	case d.selecting == .Characters || d.caret != d.anchor:
		return "VISUAL"
	}
	return "NORMAL"
}

// What is typed of a command, or what came of it.
vim_message :: proc(v: ^Vim) -> string {
	switch v.problem {
	case .None:
	case .Not_Found:
		return fmt.tprintf("%s not found", v.search.text)
	case .No_Colon:
		return ":w is the only command yet"
	}
	if v.recording != 0 {
		return fmt.tprintf("recording @%c  %s", v.recording, string(v.keys[:]))
	}
	return string(v.keys[:])
}

// ── Commands ────────────────────────────────

Vim_Parse_State :: enum {
	Complete,
	Incomplete, // more keys have to come
	Unknown,
}

// Splits the keys into a command. Knows nothing about the document except whether something is
// selected, because then an operator needs no motion.
vim_parse :: proc(keys: string, is_visual: bool) -> (command: Vim_Command, state: Vim_Parse_State) {
	next_key :: proc(rest: ^string) -> (rune, Vim_Parse_State) {
		if rest^ == "" {
			return 0, .Incomplete
		}
		character, size := utf8.decode_rune(rest^)
		rest^ = rest[size:]
		return character, .Complete
	}

	rest := keys
	for {
		// A register and counts, in any order. The counts before and after an operator multiply.
		key: rune
		count := 0
		for {
			key = next_key(&rest) or_return
			if key == '"' && command.operator == 0 {
				command.register = next_key(&rest) or_return
				if vim_register_index(command.register) < 0 && !strings.contains_rune("_+*\"", command.register) {
					return command, .Unknown
				}
			} else if key >= '1' && key <= '9' || key == '0' && count > 0 {
				count = min(count * 10 + int(key - '0'), MaxVimCount)
			} else {
				break
			}
		}
		if count > 0 {
			command.count = min(max(command.count, 1) * count, MaxVimCount)
		}

		// The arrows and so on.
		switch key {
		case VimLeft:
			key = 'h'
		case VimDown:
			key = 'j'
		case VimUp:
			key = 'k'
		case VimRight:
			key = 'l'
		case VimHome:
			key = '0'
		case VimEnd:
			key = '$'
		case VimPageUp:
			key = '\x02'
		case VimPageDown:
			key = '\x06'
		case VimDelete:
			key = 'x'
		}

		if command.operator != 0 {
			// dd is d with the motion "this line".
			if key == command.operator {
				command.key = '_'
				return command, .Complete
			}
		} else if is_visual {
			switch key {
			case 'd', 'c', 'y', '<', '>', 'u', 'U', '~':
				command.operator = key
				return command, .Complete
			case 'x':
				command.operator = 'd'
				return command, .Complete
			case 's':
				command.operator = 'c'
				return command, .Complete
			}
		} else {
			switch key {
			case 'd', 'c', 'y', '<', '>':
				command.operator = key
				continue
			// These are short for an operator with a motion.
			case 'x':
				command.operator, command.key = 'd', 'l'
				return command, .Complete
			case 'X':
				command.operator, command.key = 'd', 'h'
				return command, .Complete
			case 'D':
				command.operator, command.key = 'd', '$'
				return command, .Complete
			case 'C':
				command.operator, command.key = 'c', '$'
				return command, .Complete
			case 's':
				command.operator, command.key = 'c', 'l'
				return command, .Complete
			case 'S':
				command.operator, command.key = 'c', '_'
				return command, .Complete
			case 'Y':
				command.operator, command.key = 'y', '_'
				return command, .Complete
			}
		}

		command.key = key
		switch key {
		case 'g', 'z':
			command.prefix = key
			command.key = next_key(&rest) or_return
			is_case := command.key == 'u' || command.key == 'U' || command.key == '~'
			if key == 'g' && is_case && command.operator == 0 {
				command.operator = command.key
				command.prefix, command.key = 0, 0
				if is_visual {
					return command, .Complete
				}
				continue
			}
		case 'i', 'a':
			if is_visual || command.operator != 0 {
				command.prefix = key
				command.key = next_key(&rest) or_return
			}
		case 'f', 'F', 't', 'T', 'r', 'q', '@':
			command.argument = next_key(&rest) or_return
		case '/', '?', ':':
			if !strings.has_suffix(rest, "\n") {
				return command, .Incomplete
			}
			command.text = rest[:len(rest) - 1]
		}
		return command, .Complete
	}
}

// Returns false when it can't be done. The document hasn't changed then.
@(private = "file")
vim_run :: proc(v: ^Vim, d: ^Document, typed_command: Vim_Command) -> bool {
	command := typed_command
	if command.key == ':' {
		if command.text == "w" {
			v.wants_save = true
			return true
		}
		// Collected anyway, or what comes after it would run as commands.
		v.problem = .No_Colon
		return false
	}
	if command.key == '/' || command.key == '?' {
		// Without text it is the last one again. From here on it is an n, also for the dot.
		if command.text != "" {
			vim_search_for(v, command.text, false)
		}
		v.search.is_forward = command.key == '/'
		command.key = 'n'
		command.text = ""
	}
	if command.operator != 0 {
		return vim_run_operator(v, d, command)
	}

	count := max(command.count, 1)
	line := document_line_at(d, d.caret)
	is_visual := d.selecting != .Between

	if command.prefix == 'z' {
		view := &d.view
		middle := f32(line * LineHeight) - f32(v.page * LineHeight) / 2
		switch command.key {
		case 'z':
			view.scroll.offset = middle
		case 't':
			view.scroll.offset = f32(line * LineHeight)
		case 'b':
			view.scroll.offset = f32((line - v.page) * LineHeight)
		case:
			return false
		}
		return true
	}
	if command.prefix == 'g' && command.key == 'd' {
		v.wants_definition = true
		return true
	}
	if command.prefix == 'g' && command.key == 't' && command.count == 0 {
		v.wants_tab = 1
		return true
	}
	if command.prefix == 'g' && command.key == 'T' {
		v.wants_tab = -count
		return true
	}
	if command.prefix == 'i' || command.prefix == 'a' { 	// in visual mode
		low, high := min(d.caret, d.anchor), document_after(d, max(d.caret, d.anchor))
		range := vim_text_object(d, command, low, high) or_return
		is_lines := command.key == 'p'
		if range.low == range.high {
			return false
		}
		document_move(d, range.low, false)
		last := document_before(d, range.high)
		document_move(d, d.lines[document_line_at(d, last)].start if is_lines else last, true)
		d.selecting = .Lines if is_lines else .Characters
		return true
	}

	if command.prefix == 0 {
		switch command.key {
		case 'i', 'a', 'I', 'A', 'o', 'O':
			if is_visual && command.key == 'o' {
				d.caret, d.anchor = d.anchor, d.caret
				return true
			}
			if is_visual {
				return false
			}
			vim_remember(v, d, command)
			vim_start_change(v, d)
			vim_start_insert(v, d, command.key)
			return true
		case 'v', 'V':
			wanted := Selecting.Characters if command.key == 'v' else .Lines
			// The same key again goes back to normal mode.
			if d.selecting == wanted {
				document_move(d, d.caret, false)
			} else {
				d.selecting = wanted
			}
			return true
		case 'p', 'P':
			return vim_paste(v, d, command)
		case 'r':
			return vim_replace_characters(v, d, command)
		case 'J':
			return vim_join_lines(v, d, command)
		case '~':
			low := d.caret
			high := low
			for _ in 0 ..< count {
				high = min(document_after(d, high), document_line_end(d, line))
			}
			if low == high {
				return false
			}
			vim_remember(v, d, command)
			vim_start_change(v, d)
			vim_change_case(d, low, high, '~')
			document_move(d, high, false)
			vim_end_change(v, d)
			return true
		case '.':
			return vim_repeat(v, d, command.count)
		case 'u', '\x12':
			if is_visual {
				return false
			}
			return vim_undo(d, command.key, count)
		case 'q':
			return vim_record(v, command.argument)
		case '@':
			return vim_play(v, d, command.argument, count)
		case '*', '#':
			low, high, is_word := vim_word_at(d, d.caret)
			if low == high {
				return false
			}
			vim_search_for(v, string(d.text[low:high]), is_word)
			v.search.is_forward = command.key == '*'
			d.caret = low
			command.key = 'n'
		case '\x04', '\x15', '\x06', '\x02':
			return vim_scroll(v, d, command)
		}
	}

	motion, ok := vim_run_motion(v, d, command)
	if ok || motion.to != motion.from {
		document_move(d, motion.to, is_visual)
		d.goal_column = motion.column
	}
	return ok
}

@(private = "file")
vim_run_motion :: proc(v: ^Vim, d: ^Document, command: Vim_Command) -> (motion: Vim_Motion, ok: bool) {
	motion, ok = vim_motion(d, command, v.find, v.search)
	if command.argument != 0 {
		v.find = {command.key, command.argument} // for ; and ,
	}
	if !ok && (command.key == 'n' || command.key == 'N') {
		v.problem = .Not_Found
	}
	return motion, ok
}

@(private = "file")
vim_scroll :: proc(v: ^Vim, d: ^Document, command: Vim_Command) -> bool {
	lines := v.page if command.key == '\x06' || command.key == '\x02' else (v.page + 1) / 2
	if command.key == '\x15' || command.key == '\x02' {
		lines = -lines
	}
	line := document_line_at(d, d.caret)
	to_line := clamp(line + lines, 0, vim_last_line(d))
	if to_line == line {
		return false
	}
	document_move(d, vim_indent_end(d, to_line), d.selecting != .Between)
	// The view goes along, so the caret stays where it is on the screen.
	d.view.scroll.offset += f32(lines * LineHeight)
	return true
}

// The next edits are undone together, until vim_end_change. For a macro that is all of it.
@(private = "file")
vim_start_change :: proc(v: ^Vim, d: ^Document) {
	if v.macro_depth == 0 {
		d.undo_from = d.edits_done
	}
}

@(private = "file")
vim_end_change :: proc(v: ^Vim, d: ^Document) {
	if v.macro_depth == 0 {
		d.undo_from = -1
		d.last_edit = .None
	}
}

@(private = "file")
vim_undo :: proc(d: ^Document, key: rune, count: int) -> bool {
	for i in 0 ..< count {
		if key == 'u' {
			if d.edits_done == 0 {
				return i > 0
			}
			document_undo(d)
			document_move(d, d.caret, false)
		} else {
			if d.edits_done == len(d.edits) {
				return i > 0
			}
			// Back to where the caret was before, when that is where the change starts. For o and p
			// that is the line above.
			first := d.edits[d.edits_done]
			line := document_line_at(d, first.at)
			caret_line := document_line_at(d, first.caret)
			column := first.caret - d.lines[caret_line].start
			document_redo(d)
			line = min(line, vim_last_line(d))
			to := vim_indent_end(d, line)
			if caret_line == line || caret_line == line - 1 {
				to = min(d.lines[caret_line].start + column, document_line_end(d, caret_line))
			}
			document_move(d, to, false)
		}
	}
	return true
}

// ── Operators ───────────────────────────────

@(private = "file")
vim_run_operator :: proc(v: ^Vim, d: ^Document, command: Vim_Command) -> bool {
	is_visual := d.selecting != .Between
	caret := d.caret
	range: Vim_Range
	if is_visual {
		range.low, range.high = document_selection(d)
		range.lines = d.selecting == .Lines
		if !range.lines {
			range.high = min(range.high, max(vim_end(d), range.low))
		}
		if !range.lines || document_line_at(d, d.caret) >= document_line_at(d, d.anchor) {
			caret = range.low
		}
	} else if command.prefix == 'i' || command.prefix == 'a' {
		range = vim_text_object(d, command, d.caret, d.caret) or_return
		caret = range.low
	} else {
		motion := vim_run_motion(v, d, command) or_return
		range = vim_motion_range(d, motion)
		// yy leaves the caret where it is, while yk and yG take it along.
		if command.operator != 'y' || command.key != '_' {
			caret = min(motion.from, motion.to)
		}
	}
	if command.operator == 'd' && !is_visual {
		range = vim_whole_lines(d, range)
	}
	low, high := range.low, range.high
	first, last := document_line_at(d, low), document_line_at(d, max(high - 1, low))
	if command.operator != 'y' {
		vim_remember(v, d, command)
	}
	document_move(d, caret, false)
	needs_text := !strings.contains_rune("c<>", command.operator)
	if low == high && needs_text && !range.lines {
		return true // x on an empty line
	}

	vim_start_change(v, d)
	switch command.operator {
	case 'y':
		vim_store(v, command.register, string(d.text[low:high]), range.lines, VimYanked)

	case 'd':
		vim_store(v, command.register, string(d.text[low:high]), range.lines, VimDeleted)
		if range.lines {
			// The last line has no \n of its own when the file doesn't end with one.
			if low > 0 && high == len(d.text) && d.text[high - 1] != '\n' {
				low -= 1
			}
			document_replace(d, low, high, "", .Other)
			document_move(d, vim_indent_end(d, min(first, vim_last_line(d))), false)
		} else {
			document_replace(d, low, high, "", .Other)
		}

	case 'c':
		if low < high {
			vim_store(v, command.register, string(d.text[low:high]), range.lines, VimDeleted)
		}
		if range.lines {
			// One line stays, with its indentation.
			low, high = vim_indent_end(d, first), document_line_end(d, last)
		}
		document_replace(d, low, high, "", .Other)
		document_move(d, low, false)
		vim_start_insert(v, d, 'i')
		v.indent_only = range.lines
		return true // the change goes on until Escape

	case '<', '>':
		times := clamp(command.count, 1, MaxVimShift) if is_visual else 1
		for _ in 0 ..< times {
			document_indent(d, first, last, outdent = command.operator == '<')
		}
		document_move(d, vim_indent_end(d, first), false)

	case 'u', 'U', '~':
		vim_change_case(d, low, high, command.operator)
		document_move(d, caret, false)
	}
	vim_end_change(v, d)
	return true
}

// key is u for small letters, U for capitals and ~ for the other one of the two.
@(private = "file")
vim_change_case :: proc(d: ^Document, low, high: int, key: rune) {
	builder := strings.builder_make(context.temp_allocator)
	text := string(d.text[low:high])
	for character, at in text {
		if character == utf8.RUNE_ERROR && text[at] >= 0x80 && !strings.has_prefix(text[at:], "\ufffd") {
			strings.write_byte(&builder, text[at]) // not UTF-8, so it stays what it is
			continue
		}
		to_upper := key == 'U' || key == '~' && unicode.is_lower(character)
		strings.write_rune(&builder, unicode.to_upper(character) if to_upper else unicode.to_lower(character))
	}
	document_replace(d, low, high, strings.to_string(builder), .Other)
}

@(private = "file")
vim_paste :: proc(v: ^Vim, d: ^Document, command: Vim_Command) -> bool {
	text, lines := vim_fetch(v, command.register)
	count := max(command.count, 1)
	is_visual := d.selecting != .Between
	if text == "" && !is_visual {
		return false
	}
	after := command.key == 'p'
	at := d.caret
	line := document_line_at(d, at)
	replaces_lines := d.selecting == .Lines
	if replaces_lines && !lines {
		text = strings.concatenate({text, "\n"}, context.temp_allocator)
		lines = true
	}
	too_many_lines := len(d.lines) + strings.count(text, "\n") * count > MaxFileLines
	if len(d.text) + len(text) * count > MaxFileBytes || too_many_lines {
		return false
	}
	if count > 1 {
		if len(text) * count > MaxVimCopies {
			return false
		}
		text = strings.repeat(text, count, context.temp_allocator)
	}
	vim_remember(v, d, command)
	vim_start_change(v, d)
	if is_visual {
		// Takes the place of what was selected, and that is what the next p puts somewhere.
		low, high := document_selection(d)
		high = min(high, max(vim_end(d), low)) if !replaces_lines else high
		old := strings.clone(string(d.text[low:high]), context.temp_allocator)
		if lines && !replaces_lines {
			text = strings.concatenate({"\n", text}, context.temp_allocator)
		} else if replaces_lines && !strings.has_suffix(old, "\n") {
			text = strings.trim_suffix(text, "\n") // the last line, without one
		}
		document_move(d, low, false)
		document_replace(d, low, high, text, .Other)
		if after && old != "" {
			vim_store(v, 0, old, replaces_lines, VimDeleted) // text was still in there
		}
		at = low
		if lines && !replaces_lines {
			at += 1
		}
	} else if lines {
		if after {
			at = document_next_line_start(d, line)
			is_after_new_line := at > 0 && d.text[at - 1] == '\n'
			if !is_after_new_line {
				text = strings.concatenate({"\n", strings.trim_suffix(text, "\n")}, context.temp_allocator)
				document_replace(d, at, at, text, .Other)
				at += 1
			} else {
				document_replace(d, at, at, text, .Other)
			}
		} else {
			at = d.lines[line].start
			document_replace(d, at, at, text, .Other)
		}
	} else {
		if after && at < document_line_end(d, line) {
			at = document_after(d, at)
		}
		document_replace(d, at, at, text, .Other)
	}

	if lines {
		at = vim_indent_end(d, document_line_at(d, at))
	} else if !strings.contains_rune(text, '\n') {
		at = document_before(d, at + len(text))
	}
	document_move(d, at, false)
	vim_end_change(v, d)
	return true
}

@(private = "file")
vim_replace_characters :: proc(v: ^Vim, d: ^Document, command: Vim_Command) -> bool {
	character := command.argument
	is_new_line := character == '\n'
	if unicode.is_control(character) && !is_new_line && character != '\t' {
		return false
	}
	low, high := d.caret, d.caret
	if d.selecting != .Between {
		low, high = document_selection(d)
		high = min(high, max(vim_end(d), low))
	} else {
		end := document_line_end(d, document_line_at(d, low))
		for _ in 0 ..< max(command.count, 1) {
			if high >= end {
				return false // unlike x, it's all of them or nothing
			}
			high = document_after(d, high)
		}
	}
	vim_remember(v, d, command)

	is_visual := d.selecting != .Between
	document_move(d, low, false)
	vim_start_change(v, d)
	if is_new_line && !is_visual {
		document_replace(d, low, high, "", .Other)
		document_key(d, {key = .Enter}, v.page)
	} else {
		builder := strings.builder_make(context.temp_allocator)
		for old in string(d.text[low:high]) {
			strings.write_rune(&builder, '\n' if old == '\n' else character)
		}
		text := strings.to_string(builder)
		document_replace(d, low, high, text, .Other)
		document_move(d, low if is_visual else document_before(d, low + len(text)), false)
	}
	vim_end_change(v, d)
	return true
}

// Puts lines behind each other, with one space where they meet.
@(private = "file")
vim_join_lines :: proc(v: ^Vim, d: ^Document, command: Vim_Command) -> bool {
	first := document_line_at(d, d.caret)
	joins := max(command.count - 1, 1)
	if d.selecting != .Between {
		low, high := min(d.caret, d.anchor), max(d.caret, d.anchor)
		first = document_line_at(d, low)
		joins = max(document_line_at(d, high) - first, 1)
	}
	joins = min(joins, vim_last_line(d) - first)
	if joins == 0 {
		return false
	}
	vim_remember(v, d, command)

	low, high := document_line_end(d, first), document_line_end(d, first + joins)
	ends_with_space := low == d.lines[first].start || is_space(d.text[low - 1])
	builder := strings.builder_make(context.temp_allocator)
	joined_at := 0 // the last place, for the caret
	for line in first + 1 ..= first + joins {
		text := string(d.text[vim_indent_end(d, line):document_line_end(d, line)])
		joined_at = strings.builder_len(builder)
		if text == "" {
			continue
		}
		if !ends_with_space && text[0] != ')' {
			strings.write_byte(&builder, ' ')
		}
		strings.write_string(&builder, text)
		ends_with_space = is_space(text[len(text) - 1])
	}
	vim_start_change(v, d)
	document_replace(d, low, high, strings.to_string(builder), .Other)
	document_move(d, low + joined_at, false)
	vim_end_change(v, d)
	return true
}

// ── Insert mode ─────────────────────────────

// key is the command that starts it, which says where.
@(private = "file")
vim_start_insert :: proc(v: ^Vim, d: ^Document, key: rune) {
	line := document_line_at(d, d.caret)
	v.is_inserting = true
	v.indent_only = false
	switch key {
	case 'a':
		document_move(d, min(document_after(d, d.caret), document_line_end(d, line)), false)
	case 'I':
		document_move(d, vim_indent_end(d, line), false)
	case 'A':
		document_move(d, document_line_end(d, line), false)
	case 'o', 'O':
		// The new line gets the indentation of this one.
		start, end := d.lines[line].start, document_line_end(d, line)
		indent := string(d.text[start:vim_indent_end(d, line)])
		if key == 'o' {
			text := strings.concatenate({"\n", indent}, context.temp_allocator)
			document_replace(d, end, end, text, .Other)
		} else {
			text := strings.concatenate({indent, "\n"}, context.temp_allocator)
			document_replace(d, start, start, text, .Other)
			document_move(d, start + len(text) - 1, false)
		}
		v.indent_only = true
	}
	v.insert_caret = d.caret
}

@(private = "file")
vim_insert_key :: proc(v: ^Vim, d: ^Document, key: rune) {
	if key == VimEscape {
		vim_end_insert(v, d)
		return
	}
	if d.caret != v.insert_caret && !v.is_repeating {
		vim_restart_insert(v, d)
	}
	press, ok := vim_key_press(key)
	if !ok {
		return
	}
	if key == '\n' && v.indent_only {
		// The indentation moves along to the new line, instead of staying behind on an empty one.
		start := d.lines[document_line_at(d, d.caret)].start
		caret := d.caret
		document_replace(d, start, start, "\n", .Typing)
		document_move(d, caret + 1, false)
	} else {
		document_key(d, press, v.page)
	}
	v.indent_only = key == '\n'
	v.insert_caret = d.caret
	if key >= VimUp && key <= VimPageDown && key != VimDelete {
		vim_restart_insert(v, d)
	} else if !v.is_repeating {
		vim_text_append_key(&v.change.typed, key)
	}
}

// After the caret went somewhere else, what is typed there is a change of its own.
@(private = "file")
vim_restart_insert :: proc(v: ^Vim, d: ^Document) {
	vim_end_change(v, d)
	vim_start_change(v, d)
	v.insert_caret = d.caret
	v.indent_only = false
	if !v.is_repeating {
		vim_remember(v, d, {key = 'i'})
	}
}

@(private = "file")
vim_end_insert :: proc(v: ^Vim, d: ^Document) {
	command := v.change.command
	typed := string(v.change.typed.bytes[:])
	// 3ihello: two more times. For the others the count was for the motion.
	if command.operator == 0 && command.count > 1 && d.caret == v.insert_caret {
		was_repeating := v.is_repeating
		v.is_repeating = true
		for _ in 1 ..< min(command.count, MaxVimRepeats) {
			if command.key == 'o' || command.key == 'O' {
				vim_remove_only_indent(v, d)
				vim_start_insert(v, d, 'o')
			}
			for key in typed {
				vim_insert_key(v, d, key)
			}
		}
		v.is_repeating = was_repeating
	}
	vim_remove_only_indent(v, d)
	v.is_inserting = false
	line := document_line_at(d, d.caret)
	document_move(d, max(document_before(d, d.caret), d.lines[line].start), false)
	vim_end_change(v, d)
}

// Nobody wants the spaces and tabs of a line that nothing was typed on.
@(private = "file")
vim_remove_only_indent :: proc(v: ^Vim, d: ^Document) {
	line := document_line_at(d, d.caret)
	start := d.lines[line].start
	if v.indent_only && vim_is_blank_line(d, line) && d.caret == document_line_end(d, line) {
		document_replace(d, start, d.caret, "", .Other)
	}
	v.indent_only = false
}

// ── The dot and macros ──────────────────────

// Call it before the change, while the selection is still there.
@(private = "file")
vim_remember :: proc(v: ^Vim, d: ^Document, command: Vim_Command) {
	if v.is_repeating {
		return
	}
	change := &v.change
	vim_text_clear(&change.typed)
	change.command = command
	change.selecting = d.selecting
	if d.selecting == .Between {
		return
	}
	low, high := min(d.caret, d.anchor), max(d.caret, d.anchor)
	low_line, high_line := document_line_at(d, low), document_line_at(d, high)
	change.lines = high_line - low_line
	from := low if change.lines == 0 else d.lines[high_line].start
	change.characters = utf8.rune_count(d.text[from:high])
}

@(private = "file")
vim_repeat :: proc(v: ^Vim, d: ^Document, count: int) -> bool {
	change := &v.change
	if change.command.key == 0 && change.command.operator == 0 || v.is_repeating {
		return false
	}
	if count > 0 && change.selecting == .Between {
		change.command.count = count
	}
	if change.selecting != .Between {
		// As much as was selected then, from here.
		line := document_line_at(d, d.caret)
		last := min(line + change.lines, vim_last_line(d))
		to := d.caret if change.lines == 0 else d.lines[last].start
		for _ in 0 ..< change.characters {
			if to < document_line_end(d, last) {
				to = document_after(d, to)
			}
		}
		document_move(d, to, true)
		d.selecting = change.selecting
	}

	v.is_repeating = true
	ok := vim_run(v, d, change.command)
	if v.is_inserting {
		for key in string(change.typed.bytes[:]) {
			vim_insert_key(v, d, key)
		}
		vim_end_insert(v, d)
	}
	v.is_repeating = false
	return ok
}

@(private = "file")
vim_record :: proc(v: ^Vim, name: rune) -> bool {
	index := vim_register_index(name)
	if index < 0 {
		return false
	}
	v.recording = name
	vim_text_clear(&v.registers[index].text)
	v.registers[index].lines = false
	return true
}

@(private = "file")
vim_play :: proc(v: ^Vim, d: ^Document, name: rune, count: int) -> bool {
	macro := v.last_macro if name == '@' else name
	index := vim_register_index(macro)
	if index < 0 || v.macro_depth == MaxVimMacroDepth {
		return false
	}
	v.last_macro = macro
	keys := strings.clone(string(v.registers[index].text.bytes[:]), context.temp_allocator)
	clear(&v.keys)
	vim_start_change(v, d)
	if v.macro_depth == 0 {
		v.macro_started = time.tick_now()
		v.macro_undo = len(d.edit_text)
	}
	v.macro_depth += 1
	defer {
		v.macro_depth -= 1
		if !v.is_inserting {
			vim_end_change(v, d)
		}
	}
	for _ in 0 ..< count {
		for key in keys {
			took := time.duration_seconds(time.tick_since(v.macro_started))
			if took > VimMacroSeconds || len(d.edit_text) - v.macro_undo > MaxVimMacroUndo {
				return false
			}
			if !vim_feed(v, d, key) {
				return false
			}
			vim_settle(v, d)
		}
	}
	return true
}

// ── Registers ───────────────────────────────

// Returns -1 when there is no such register here.
@(private = "file")
vim_register_index :: proc(name: rune) -> int {
	switch name {
	case 'a' ..= 'z':
		return int(name - 'a')
	case 'A' ..= 'Z':
		return int(name - 'A')
	case '0':
		return VimYanked
	}
	return -1
}

// without_name is where it goes when the command didn't name a register.
@(private = "file")
vim_store :: proc(v: ^Vim, name: rune, text: string, lines: bool, without_name: int) {
	switch name {
	case '_':
		return
	case '+', '*':
		system_set_clipboard(text)
		return
	}
	index := vim_register_index(name)
	if index < 0 {
		index = without_name
	}
	register := &v.registers[index]
	is_appending := name >= 'A' && name <= 'Z'
	if !is_appending {
		vim_text_clear(&register.text)
		register.lines = lines
	} else if lines && !register.lines {
		vim_text_append(&register.text, "\n")
		register.lines = true
	}
	vim_text_append(&register.text, text)
	if register.lines && !strings.has_suffix(string(register.text.bytes[:]), "\n") {
		vim_text_append(&register.text, "\n")
	}
	v.last_register = index
}

@(private = "file")
vim_fetch :: proc(v: ^Vim, name: rune) -> (text: string, lines: bool) {
	if name == '+' || name == '*' {
		text = without_carriage_returns(system_clipboard())
		return text, strings.has_suffix(text, "\n")
	}
	index := vim_register_index(name)
	if index < 0 {
		index = v.last_register
	}
	register := &v.registers[index]
	return string(register.text.bytes[:]), register.lines
}

vim_text_clear :: proc(t: ^Vim_Text) {
	vmem.arena_free_all(&t.arena)
	t.bytes = make([dynamic]u8, vmem.arena_allocator(&t.arena))
}

vim_text_append :: proc(t: ^Vim_Text, text: string) {
	if t.bytes == nil {
		vim_text_clear(t)
	}
	append(&t.bytes, text)
}

vim_text_append_key :: proc(t: ^Vim_Text, key: rune) {
	encoded, size := utf8.encode_rune(key)
	vim_text_append(t, string(encoded[:size]))
}

@(private = "file")
vim_search_for :: proc(v: ^Vim, text: string, whole_word: bool) {
	vim_text_clear(&v.search_text)
	vim_text_append(&v.search_text, text)
	v.search.text = string(v.search_text.bytes[:])
	v.search.whole_word = whole_word
}
