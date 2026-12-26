package index

import "core:strings"

// Going through code without knowing what it means: past brackets, names, types and values,
// forward and back. The scanner's own version of this is in scan.odin.

// Past a string, a comment, or a bracket with everything in it. Returns false, and stays, when
// there is none of those here.
@(private)
skip_one :: proc(c: ^Cursor) -> bool {
	if c.at == len(c.text) {
		return false
	}
	switch c.text[c.at] {
	case '"', '\'', '`', '/':
		return skip_string_or_comment(c)
	case '(', '[', '{':
		depth := 0
		for c.at < len(c.text) {
			switch c.text[c.at] {
			case '(', '[', '{':
				depth += 1
			case ')', ']', '}':
				depth -= 1
				if depth == 0 {
					c.at += 1
					return true
				}
			case '"', '\'', '`', '/':
				if skip_string_or_comment(c) {
					continue
				}
			}
			c.at += 1
		}
		return true
	}
	return false
}

// To the comma after this item, or to the bracket that closes the list. Or also to a colon or the
// end of the line.
@(private)
skip_item :: proc(c: ^Cursor, stops_at_colon: bool) {
	for c.at < len(c.text) {
		switch c.text[c.at] {
		case ',', ')', ']', '}':
			return
		case ':', '\n', ';':
			if stops_at_colon {
				return
			}
		}
		if !skip_one(c) {
			c.at += 1
		}
	}
}

// Past a type.
@(private)
skip_type :: proc(c: ^Cursor) {
	for c.at < len(c.text) {
		skip_spaces(c)
		if c.at == len(c.text) {
			return
		}
		switch c.text[c.at] {
		case '^', '$':
			c.at += 1
			continue
		case '[':
			skip_one(c)
			continue
		case '(':
			skip_one(c)
			return
		case '.':
			c.at = min(c.at + len(".."), len(c.text))
			continue
		case '!':
			c.at += 1
			return
		case '#':
			c.at += 1
			next_word(c)
			continue
		}
		switch next_word(c) {
		case "":
			return
		case "distinct":
			continue
		case "map", "matrix":
			skip_one(c)
			continue
		case "bit_set":
			skip_one(c)
			return
		case "struct", "enum", "union", "bit_field":
			for c.at < len(c.text) && c.text[c.at] != '{' {
				if !skip_one(c) {
					c.at += 1
				}
			}
			skip_one(c)
			return
		case "proc":
			at := c.at - len("proc")
			inputs, results := brackets_of_procedure(c.text, at)
			c.at = max(inputs, results, c.at)
			if results < 0 {
				skip_blank(c)
				skip_one(c)
				return
			}
			continue // the results are a type too
		case:
			if c.at < len(c.text) && c.text[c.at] == '.' {
				c.at += 1
				next_word(c)
			}
			if c.at < len(c.text) && c.text[c.at] == '(' {
				skip_one(c)
			}
			return
		}
	}
}

// After a procedure type: to the end of the procedure, when it has a body or a --- in place of one.
@(private)
skip_to_body :: proc(c: ^Cursor) -> bool {
	look := c^
	skip_blank(&look)
	for look.at < len(look.text) && look.text[look.at] == '#' {
		look.at += 1
		next_word(&look)
		skip_blank(&look)
	}
	after := look
	if next_word(&after) == "where" {
		for look.at < len(look.text) && look.text[look.at] != '{' {
			look.at += 1
		}
	}
	rest := look.text[look.at:]
	if strings.has_prefix(rest, "---") {
		look.at += len("---")
	} else if !c.no_literals && strings.has_prefix(rest, "{") {
		skip_one(&look)
	} else {
		return false
	}
	c^ = look
	return true
}

@(private)
has_colon :: proc(text: string) -> bool {
	c := cursor_at(text, 0)
	skip_item(&c, true)
	return c.at < len(text) && text[c.at] == ':'
}

// Back over spaces and new lines. It knows no comments.
@(private)
skip_back :: proc(text: string, at: int) -> int {
	end := at
	for end > 0 && strings.index_byte(" \t\r\n", text[end - 1]) >= 0 {
		end -= 1
	}
	return end
}

@(private)
cursor_at :: proc(text: string, at: int) -> Cursor {
	return {text = text, at = at}
}

@(private)
skip_blank_at :: proc(text: string, at: int) -> int {
	c := cursor_at(text, at)
	skip_blank(&c)
	return c.at
}

@(private)
name_start :: proc(text: string, end: int) -> int {
	start := end
	for start > 0 && is_name_byte[text[start - 1]] {
		start -= 1
	}
	return start
}

@(private)
word_at :: proc(text: string, at: int) -> string {
	c := cursor_at(text, at)
	return next_word(&c)
}

@(private)
word_before :: proc(text: string, at: int) -> string {
	end := skip_back(text, at)
	return text[name_start(text, end):end]
}

@(private)
is_word_at :: proc(type: Thing, word: string) -> bool {
	return type.source != nil && word_at(type.source.text, type.at) == word
}

@(private)
is_end_of_value :: proc(b: u8) -> bool {
	return is_name_byte[b] || strings.index_byte(")]}^?", b) >= 0
}

// Back over everything that is one value: a.b(c)[d]^
@(private)
operand_start :: proc(text: string, end: int) -> int {
	at := end
	for at > 0 {
		b := text[at - 1]
		if b == '^' {
			at -= 1
			continue
		}
		if b == '?' && at > 1 && text[at - 2] == '.' {
			at -= 2
			continue
		}
		if b == ')' || b == ']' || b == '}' {
			at = opening_before(text, at)
			if at > 0 && text[at - 1] == '.' {
				at -= 1 // a.(Type)
			}
			if at == 0 || !is_end_of_value(text[at - 1]) {
				return at
			}
			continue
		}
		start := name_start(text, at)
		if start == at {
			return at
		}
		at = start
		if at > 1 && text[at - 1] == '.' && is_end_of_value(text[at - 2]) {
			at -= 1
			continue
		}
		return at
	}
	return at
}

// Back over a type, which can have more in front than a value: []^Name
@(private)
type_start :: proc(text: string, end: int) -> int {
	at := operand_start(text, end)
	for at > 0 {
		switch text[at - 1] {
		case '^':
			at -= 1
		case ']':
			at = opening_before(text, at)
			start := name_start(text, at)
			word := text[start:at]
			at = start if word == "map" || word == "matrix" else at
		case:
			return at
		}
	}
	return at
}

// Back from after a closing bracket to the one that opens it. It knows strings on one line, but
// no comments.
@(private)
opening_before :: proc(text: string, end: int) -> int {
	depth := 0
	at := end
	for at > 0 {
		at -= 1
		switch text[at] {
		case ')', ']', '}':
			depth += 1
		case '(', '[', '{':
			depth -= 1
			if depth == 0 {
				return at
			}
		case '"', '\'', '`':
			quote := text[at]
			for at > 0 && text[at - 1] != '\n' {
				at -= 1
				if text[at] == quote && !(at > 0 && text[at - 1] == '\\') {
					break
				}
			}
		}
	}
	return at
}
