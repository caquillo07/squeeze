package ui

import "core:unicode"
import "core:unicode/utf8"

// One line of text to type into. It has a caret, and the only selection there is is all of it. It
// knows nothing about the clipboard: to paste, the app calls text_field_insert.

MaxFieldBytes :: 256 // more is not taken

Text_Field :: struct {
	text:        [dynamic; MaxFieldBytes]u8,
	caret:       int, // byte
	shift:       f32, // how far the text has moved to the left to keep the caret in view
	is_selected: bool, // all of it, so typing starts over
}

// Returns true when the text changed. The other keys, like Enter and Up, are still in
// focused_keys for the app.
text_field :: proc(
	c: ^Context,
	id: Id,
	r: Rect,
	field: ^Text_Field,
	placeholder := "",
	style: Text_Style = .Body,
) -> (
	changed: bool,
) {
	for press in focused_keys(c, id) {
		changed |= text_field_key(field, press)
	}
	s := interact(c, id, r, .Text)
	if s.pressed {
		take_focus(c, id)
		field.is_selected = false
		field.caret = text_field_at(c, field, style, c.input.mouse.x - r.min.x + field.shift)
	}

	CaretWidth :: 2
	text := string(field.text[:])
	caret_x := text_width(c, style, text[:field.caret])
	field.shift = clamp(field.shift, caret_x + CaretWidth - rect_size(r).x, caret_x)
	field.shift = clamp(field.shift, 0, max(text_width(c, style, text) + CaretWidth - rect_size(r).x, 0))

	push_clip(c, r)
	if text == "" {
		draw_text(c, r, style, c.theme.text_faint, placeholder)
	}
	left := r.min.x - field.shift
	if field.is_selected {
		height := style_fonts[style].size * 1.5
		top := rect_center(r).y - height / 2
		draw_rect(c, {{left, top}, {left + text_width(c, style, text), top + height}}, c.theme.accent, 3)
	}
	draw_text(c, {{left, r.min.y}, r.max}, style, c.theme.text, text)
	if c.focus == id && c.input.window_focused {
		// It doesn't blink, so a field nobody types in uses no CPU.
		height := style_fonts[style].size * 1.3
		top := rect_center(r).y - height / 2
		draw_rect(c, {{left + caret_x, top}, {left + caret_x + CaretWidth, top + height}}, c.theme.text)
	}
	pop_clip(c)
	return changed
}

text_field_clear :: proc(field: ^Text_Field) {
	clear(&field.text)
	field.caret = 0
	field.shift = 0
	field.is_selected = false
}

// Puts text at the caret, or in place of what is selected. What doesn't fit is left out, and so are new lines.
text_field_insert :: proc(field: ^Text_Field, text: string) {
	if field.is_selected {
		text_field_clear(field)
	}
	for character in text {
		bytes, size := utf8.encode_rune(character)
		if unicode.is_control(character) || len(field.text) + size > MaxFieldBytes {
			continue
		}
		for b in bytes[:size] {
			inject_at(&field.text, field.caret, b)
			field.caret += 1
		}
	}
}

// Returns true when the text changed.
text_field_key :: proc(field: ^Text_Field, press: Key_Press) -> bool {
	size := len(field.text)
	was_selected := field.is_selected
	#partial switch press.key {
	case .Character:
		buffer, count := utf8.encode_rune(press.character)
		text_field_insert(field, string(buffer[:count]))
		return true
	case .A:
		if .Shortcut in press.modifiers {
			field.is_selected = size > 0
		}
		return false
	case .Left, .Right, .Home, .End, .Backspace, .Delete:
		field.is_selected = false
	}
	if was_selected {
		#partial switch press.key {
		case .Left:
			field.caret = 0
			return false
		case .Right:
			field.caret = size
			return false
		case .Backspace, .Delete:
			text_field_clear(field)
			return true
		}
	}

	#partial switch press.key {
	case .Left:
		field.caret = text_field_before(field, press.modifiers)
	case .Right:
		field.caret = text_field_after(field, press.modifiers)
	case .Home:
		field.caret = 0
	case .End:
		field.caret = size
	case .Backspace:
		start := text_field_before(field, press.modifiers)
		remove_range(&field.text, start, field.caret)
		field.caret = start
	case .Delete:
		remove_range(&field.text, field.caret, text_field_after(field, press.modifiers))
	}
	return len(field.text) != size
}

// Where the caret goes to the left: a character, a word, or all the way.
@(private)
text_field_before :: proc(field: ^Text_Field, modifiers: bit_set[Key_Modifier]) -> int {
	if .Shortcut in modifiers && .Word not_in modifiers {
		return 0
	}
	at := field.caret
	in_word := false
	for at > 0 {
		character, size := utf8.decode_last_rune(field.text[:at])
		if .Word in modifiers && in_word && !is_word_character(character) {
			break
		}
		at -= size
		in_word ||= is_word_character(character)
		if .Word not_in modifiers {
			break
		}
	}
	return at
}

@(private)
text_field_after :: proc(field: ^Text_Field, modifiers: bit_set[Key_Modifier]) -> int {
	if .Shortcut in modifiers && .Word not_in modifiers {
		return len(field.text)
	}
	at := field.caret
	in_word := false
	for at < len(field.text) {
		character, size := utf8.decode_rune(field.text[at:])
		if .Word in modifiers && in_word && !is_word_character(character) {
			break
		}
		at += size
		in_word ||= is_word_character(character)
		if .Word not_in modifiers {
			break
		}
	}
	return at
}

@(private)
is_word_character :: proc(character: rune) -> bool {
	return character == '_' || unicode.is_letter(character) || unicode.is_number(character)
}

// The caret position closest to x, in logical units from where the text starts.
@(private)
text_field_at :: proc(c: ^Context, field: ^Text_Field, style: Text_Style, x: f32) -> int {
	text := string(field.text[:])
	left: f32
	for character, i in text {
		width := find_glyph(c, style, character).advance / c.scale
		if x < left + width / 2 {
			return i
		}
		left += width
	}
	return len(text)
}
