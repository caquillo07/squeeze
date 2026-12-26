package main

import "core:strings"

// Splits a line of Odin into pieces that each get one color. It looks at one line at a time
// and doesn't parse, so it guesses from the characters around a name: "name(" is a call and
// ".name" is a field. Wrong guesses only cost a color.

// What a line starts in the middle of.
Inside :: struct {
	comments:   u8, // /* nests in Odin
	raw_string: bool, // between backticks
}

Token_Kind :: enum {
	Plain,
	Comment,
	String,
	Number,
	Name, // ask name_kind for one of the kinds below
	Keyword,
	Type,
	Call,
	Constant,
	Field,
	Directive,
	Bracket,
}

// Works out what the lines after an edit are inside of. first to last are the lines that
// changed. It stops at the first line after them that comes out the same as before.
syntax_update :: proc(d: ^Document, first, last: int) {
	for line := first; line + 1 < len(d.lines); line += 1 {
		inside := d.lines[line].inside
		text := document_line_text(d, line)
		for at := 0; at < len(text); {
			at, _ = next_token(text, at, &inside)
		}
		next := &d.lines[line + 1]
		if line >= last && next.inside == inside {
			break
		}
		next.inside = inside
	}
}

// Returns where the token that starts at `at` ends. inside is brought up to date.
next_token :: proc(line: string, at: int, inside: ^Inside) -> (end: int, kind: Token_Kind) {
	if inside.comments > 0 {
		return comment_end(line, at, inside), .Comment
	}
	if inside.raw_string {
		return raw_string_end(line, at, inside), .String
	}

	rest := line[at:]
	switch rest[0] {
	case ' ', '\t':
		end = at + 1
		for end < len(line) && (line[end] == ' ' || line[end] == '\t') {
			end += 1
		}
		return end, .Plain
	case '/':
		if len(rest) > 1 && rest[1] == '/' {
			return len(line), .Comment
		}
		if len(rest) > 1 && rest[1] == '*' {
			inside.comments = 1
			return comment_end(line, at + 2, inside), .Comment
		}
		return at + 1, .Plain
	case '"', '\'':
		end = at + 1
		for end < len(line) && line[end] != rest[0] {
			end += 2 if line[end] == '\\' else 1
		}
		return min(end + 1, len(line)), .String
	case '`':
		inside.raw_string = true
		return raw_string_end(line, at + 1, inside), .String
	case '0' ..= '9':
		end = at + 1
		for end < len(line) && (is_name_byte(line[end]) || line[end] == '.') {
			if line[end] == '.' && end + 1 < len(line) && line[end + 1] == '.' {
				break // 0..<10 is a range
			}
			end += 1
		}
		return end, .Number
	case '#', '@':
		end = at + 1
		for end < len(line) && is_name_byte(line[end]) {
			end += 1
		}
		return end, .Directive if rest[0] == '#' else .Bracket
	case '(', ')', '[', ']':
		return at + 1, .Bracket
	}
	if is_name_byte(rest[0]) {
		end = at + 1
		for end < len(line) && is_name_byte(line[end]) {
			end += 1
		}
		return end, .Name
	}
	return at + 1, .Plain
}

@(private = "file")
comment_end :: proc(line: string, from: int, inside: ^Inside) -> int {
	at := from
	for at < len(line) && inside.comments > 0 {
		pair := line[at:min(at + 2, len(line))]
		if pair == "*/" {
			inside.comments -= 1
			at += 2
		} else if pair == "/*" && inside.comments < max(u8) {
			inside.comments += 1
			at += 2
		} else {
			at += 1
		}
	}
	return at
}

@(private = "file")
raw_string_end :: proc(line: string, from: int, inside: ^Inside) -> int {
	at := from
	for at < len(line) {
		at += 1
		if line[at - 1] == '`' {
			inside.raw_string = false
			break
		}
	}
	return at
}

// Letters outside ASCII are bytes from 128 up.
@(private = "file")
is_name_byte :: proc(b: u8) -> bool {
	return b == '_' || b >= 128 || (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9')
}

// What kind of name line[start:end] is. Separate from next_token because only lines on
// screen need it.
name_kind :: proc(line: string, start, end: int) -> Token_Kind {
	name := line[start:end]
	switch name {
	case "asm", "auto_cast", "bit_field", "bit_set", "break", "case", "cast", "continue", "defer", "distinct", "do":
		return .Keyword
	case "dynamic", "else", "enum", "fallthrough", "for", "foreign", "if", "import", "in", "map", "matrix", "not_in":
		return .Keyword
	case "or_break", "or_continue", "or_else", "or_return", "package", "proc", "return", "struct", "switch":
		return .Keyword
	case "transmute", "typeid", "union", "using", "when", "where":
		return .Keyword
	case "any", "bool", "byte", "cstring", "f16", "f32", "f64", "i8", "i16", "i32", "i64", "i128", "int":
		return .Type
	case "rawptr", "rune", "string", "u8", "u16", "u32", "u64", "u128", "uint", "uintptr":
		return .Type
	case "context", "false", "nil", "true":
		return .Constant
	}

	rest := strings.trim_left_space(line[end:])
	if strings.has_prefix(rest, "(") {
		return .Call
	}
	if start > 0 && line[start - 1] == '.' && (start == 1 || line[start - 2] != '.') {
		is_type := name[0] >= 'A' && name[0] <= 'Z' && start > 1 && is_name_byte(line[start - 2])
		return .Type if is_type else .Field // os.File, not .Write
	}
	if strings.has_prefix(rest, "::") {
		value := strings.trim_left_space(rest[2:])
		if strings.has_prefix(value, "proc") {
			return .Call
		}
	}

	has_lower, has_upper := false, false
	for i in 0 ..< len(name) {
		has_lower ||= name[i] >= 'a' && name[i] <= 'z'
		has_upper ||= name[i] >= 'A' && name[i] <= 'Z'
	}
	if has_upper && !has_lower && len(name) > 1 {
		return .Constant
	}
	if name[0] >= 'A' && name[0] <= 'Z' {
		return .Type
	}
	return .Plain
}
