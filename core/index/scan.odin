package index

import "core:strings"

// Finds the declarations of one Odin file in a single pass over its bytes. It is not a parser:
// it knows how a declaration starts, and skips everything else by counting brackets. So it
// finds what is declared at the top of a file, and also inside when and foreign blocks, but
// not fields, enum values or locals.
//
// Code that is being typed is broken most of the time. A name at the very start of a line,
// followed by ::, is always taken as a new declaration, so a missing } costs the procedure it
// is in and not the rest of the file.

// 8 bytes, because there are tens of thousands of them.
Declaration :: bit_field u64 {
	line:       u32        | 20, // from 0
	name:       u32        | 24, // where the name starts, in the names it was found with
	name_size:  u32        | 8,
	kind:       Kind       | 2,
	visibility: Visibility | 2,
}

MaxLines :: 1 << 20
MaxNameBytes :: 1 << 24 // of all the names in one file together
MaxNameSize :: 1 << 8

Kind :: enum u8 {
	Procedure,
	Type,
	Constant, // also a type under another name: that takes knowing what the name is
	Variable,
}

Visibility :: enum u8 {
	Public,
	Package,
	File,
}

Import :: struct {
	name: string, // what the file calls it
	path: string, // as written, like core:os
	line: int,
}

// What is in a file. It is reused for the next one, so nothing is allocated once the arrays
// are large enough. The strings of the imports point into the text.
Scan :: struct {
	declarations: [dynamic]Declaration,
	names:        [dynamic]u8,
	imports:      [dynamic]Import,
	builds_here:  bool, // false when a #+build line leaves out this system
}

scan_destroy :: proc(scan: ^Scan) {
	delete(scan.declarations)
	delete(scan.names)
	delete(scan.imports)
	scan^ = {}
}

// Where the scanner is.
@(private)
Cursor :: struct {
	text:        string,
	at:          int,
	line:        int,
	no_literals: bool, // in front of a block: the { after if x == Name doesn't belong to the name
}

scan_file :: proc(scan: ^Scan, text: string) {
	clear(&scan.declarations)
	clear(&scan.names)
	clear(&scan.imports)
	scan.builds_here = true

	c := Cursor {
		text = text,
	}
	file_visibility := Visibility.Public
	// The braces of when and foreign blocks. What is in them counts as if they weren't there.
	MaxBlocks :: 16
	blocks: [dynamic; MaxBlocks]Visibility
	attribute := Visibility.Public // of the statement that comes next

	for {
		skip_blank(&c)
		if c.at == len(text) {
			break
		}
		private := attribute
		if len(blocks) > 0 {
			private = max(private, blocks[len(blocks) - 1])
		}
		// @(private="package") opens up a declaration in a #+private file.
		visibility := private if private != .Public else file_visibility

		switch text[c.at] {
		case '@':
			attribute = max(attribute, skip_attribute(&c))
			continue // it belongs to the next statement

		case '{':
			c.at += 1
			if len(blocks) < MaxBlocks {
				append(&blocks, private)
			}
		case '}':
			c.at += 1
			if len(blocks) > 0 {
				pop(&blocks)
			}

		case '#':
			tag := line_at(c)
			if strings.has_prefix(tag, "#+") {
				if strings.has_prefix(tag, "#+private") {
					who := strings.trim_space(tag[len("#+private"):])
					file_visibility = .File if who == "file" else .Package
				} else if strings.has_prefix(tag, "#+build ") {
					scan.builds_here &&= build_tag_is_for_here(tag[len("#+build "):])
				} else if strings.has_prefix(tag, "#+ignore") {
					scan.builds_here = false
				}
				c.at += len(tag)
			} else {
				skip_statement(&c)
			}

		case:
			word := next_word(&c)
			switch word {
			case "":
				skip_statement(&c)
				if c.at < len(text) && text[c.at] != '\n' && text[c.at] != '}' {
					c.at += 1 // whatever it is, get past it
				}
			case "import":
				scan_import(scan, &c)
			case "foreign":
				skip_spaces(&c)
				if strings.has_prefix(text[c.at:], "import") {
					skip_statement(&c)
				} else {
					skip_to_block(&c)
					continue // to its {, with the attribute
				}
			case "when":
				skip_to_block(&c)
				continue
			case "else":
				continue
			case:
				scan_declaration(scan, &c, word, visibility)
			}
		}
		attribute = .Public
	}
}

// The cursor is after the first name: name :: value, a, b := 1, 2, or name: type.
@(private = "file")
scan_declaration :: proc(scan: ^Scan, c: ^Cursor, first_name: string, visibility: Visibility) {
	first := len(scan.declarations)
	add_declaration(scan, first_name, c.line, visibility)
	skip_spaces(c)
	for c.at < len(c.text) && c.text[c.at] == ',' {
		c.at += 1
		skip_blank(c)
		line := c.line
		add_declaration(scan, next_word(c), line, visibility)
		skip_spaces(c)
	}
	if c.at == len(c.text) || c.text[c.at] != ':' {
		// Not a declaration after all.
		resize(&scan.declarations, first)
		skip_statement(c)
		return
	}
	c.at += 1

	kind := Kind.Variable
	if c.at < len(c.text) && c.text[c.at] == ':' {
		c.at += 1
		skip_spaces(c)
		kind = kind_of_value(c)
		is_array := strings.has_prefix(c.text[c.at:], "[")
		value := skip_statement(c)
		if kind == .Procedure && !value.has_body {
			kind = .Type // only the signature
		} else if is_array && value.has_body {
			kind = .Constant // [3]int{1, 2, 3}
		}
	} else if skip_statement(c).has_colon {
		kind = .Constant // name : type : value
	}
	for &declaration in scan.declarations[first:] {
		declaration.kind = kind
	}
}

@(private = "file")
add_declaration :: proc(scan: ^Scan, name: string, line: int, visibility: Visibility) {
	fits := line < MaxLines && len(scan.names) + len(name) < MaxNameBytes && len(name) < MaxNameSize
	if len(name) == 0 || name == "_" || !fits {
		return
	}
	append(
		&scan.declarations,
		Declaration {
			line = u32(line),
			name = u32(len(scan.names)),
			name_size = u32(len(name)),
			visibility = visibility,
		},
	)
	append(&scan.names, name)
}

// The cursor is after the ::, and stays there.
@(private = "file")
kind_of_value :: proc(c: ^Cursor) -> Kind {
	look := c^
	for look.at < len(look.text) {
		switch look.text[look.at] {
		case '[', '^':
			return .Type
		case '#':
			look.at += 1
			switch next_word(&look) {
			case "type", "soa", "simd", "sparse":
				return .Type
			case "force_inline", "force_no_inline", "no_bounds_check", "bounds_check":
				skip_spaces(&look)
				continue
			}
			return .Constant
		}
		switch next_word(&look) {
		case "proc":
			return .Procedure
		case "struct", "enum", "union", "bit_set", "bit_field", "distinct", "map", "matrix":
			return .Type
		}
		break
	}
	return .Constant
}

// import "core:os", or import name "core:os"
@(private = "file")
scan_import :: proc(scan: ^Scan, c: ^Cursor) {
	line := c.line
	skip_spaces(c)
	name := next_word(c)
	skip_spaces(c)
	rest := line_at(c^)
	if len(rest) > 2 && rest[0] == '"' {
		if size := strings.index_byte(rest[1:], '"'); size > 0 {
			path := rest[1:][:size]
			if name == "" {
				name = path[strings.last_index_any(path, ":/") + 1:]
			}
			append(&scan.imports, Import{name = name, path = path, line = line})
		}
	}
	skip_statement(c)
}

// ── Skipping ────────────────────────────────

// What skip_statement went past.
@(private = "file")
Statement :: struct {
	has_body:  bool, // {} or ---
	has_colon: bool, // outside of all brackets
}

// Goes to the end of the statement: the end of the line, unless brackets are still open or the
// next line goes on with { or where.
@(private = "file")
skip_statement :: proc(c: ^Cursor) -> (seen: Statement) {
	text := c.text
	depth := 0
	for c.at < len(text) {
		b := text[c.at]
		if !is_special[b] {
			c.at += 1
			continue
		}
		switch b {
		case '\n':
			if depth > 0 {
				if declaration_starts_at(text, c.at + 1) {
					return seen // a bracket is missing
				}
			} else {
				look := c^
				skip_blank(&look)
				rest := text[look.at:]
				if next_word(&look) == "where" {
					seen.has_body = true // only a procedure or a type with a body has one
				} else if !strings.has_prefix(rest, "{") {
					return seen
				}
			}
			c.at += 1
			c.line += 1
		case '(', '[', '{':
			seen.has_body ||= b == '{' && depth == 0
			depth += 1
			c.at += 1
		case ')', ']', '}':
			if depth == 0 {
				return seen // of the block around it
			}
			depth -= 1
			c.at += 1
		case ';':
			c.at += 1
			if depth == 0 {
				return seen
			}
		case ':':
			c.at += 1
			seen.has_colon ||= depth == 0
		case '-':
			seen.has_body ||= depth == 0 && strings.has_prefix(text[c.at:], "---")
			c.at += 1
		case '"', '\'', '`', '/':
			if !skip_string_or_comment(c) {
				c.at += 1
			}
		}
	}
	return seen
}

// To the { of a when or foreign block, or to the end of the line when it has none yet.
@(private = "file")
skip_to_block :: proc(c: ^Cursor) {
	depth := 0
	for c.at < len(c.text) {
		switch c.text[c.at] {
		case '{':
			if depth == 0 {
				return
			}
		case '(', '[':
			depth += 1
		case ')', ']':
			depth -= 1
		case '\n':
			if declaration_starts_at(c.text, c.at + 1) {
				return
			}
			c.line += 1
		case '"', '\'', '`', '/':
			if skip_string_or_comment(c) {
				continue
			}
		}
		c.at += 1
	}
}

// @(private="file") or @private. Returns what it says about who can see the declaration.
@(private = "file")
skip_attribute :: proc(c: ^Cursor) -> Visibility {
	c.at += 1
	skip_spaces(c)
	if c.at == len(c.text) || c.text[c.at] != '(' {
		return .Package if next_word(c) == "private" else .Public
	}

	visibility := Visibility.Public
	depth := 0
	for c.at < len(c.text) {
		switch c.text[c.at] {
		case '(', '[', '{':
			depth += 1
		case ')', ']', '}':
			depth -= 1
			if depth == 0 {
				c.at += 1
				return visibility
			}
		case '\n':
			if declaration_starts_at(c.text, c.at + 1) {
				return visibility
			}
			c.line += 1
		case '"', '\'', '`', '/':
			start := c.at
			if skip_string_or_comment(c) {
				if visibility == .Package && c.text[start:c.at] == `"file"` {
					visibility = .File
				}
				continue
			}
		case:
			if word := next_word(c); word != "" {
				if word == "private" {
					visibility = .Package
				}
				continue
			}
		}
		c.at += 1
	}
	return visibility
}

// Spaces, new lines and comments.
@(private)
skip_blank :: proc(c: ^Cursor) {
	for c.at < len(c.text) {
		switch c.text[c.at] {
		case '\n':
			c.line += 1
			c.at += 1
		case ' ', '\t', '\r', ';':
			c.at += 1
		case '/':
			if !skip_string_or_comment(c) {
				return
			}
		case:
			return
		}
	}
}

@(private)
skip_spaces :: proc(c: ^Cursor) {
	for c.at < len(c.text) && (c.text[c.at] == ' ' || c.text[c.at] == '\t') {
		c.at += 1
	}
}

// Returns false, and stays, when the cursor is at a / that is only a division.
@(private)
skip_string_or_comment :: proc(c: ^Cursor) -> bool {
	text := c.text
	quote := text[c.at]
	if quote != '/' {
		// """ and ``` go on over lines until the next one, ` too. " and ' end with the line, even
		// when the closing one is missing.
		size := 1
		if strings.has_prefix(text[c.at:], `"""`) || strings.has_prefix(text[c.at:], "```") {
			size = 3
		}
		closing := text[c.at:][:size]
		is_one_line := size == 1 && quote != '`'
		c.at += size
		for c.at < len(text) {
			b := text[c.at]
			if b == quote && strings.has_prefix(text[c.at:], closing) {
				c.at += size
				return true
			}
			if b == '\n' {
				if is_one_line {
					return true
				}
				c.line += 1
			}
			c.at += 1
			if b == '\\' && quote != '`' && c.at < len(text) && text[c.at] != '\n' {
				c.at += 1
			}
		}
		return true
	}

	if strings.has_prefix(text[c.at:], "//") {
		size := strings.index_byte(text[c.at:], '\n')
		c.at = c.at + size if size >= 0 else len(text)
		return true
	}
	if !strings.has_prefix(text[c.at:], "/*") {
		return false
	}
	depth := 1 // these nest in Odin
	c.at += 2
	for c.at < len(text) && depth > 0 {
		pair := text[c.at:min(c.at + 2, len(text))]
		if pair == "/*" {
			depth += 1
			c.at += 2
		} else if pair == "*/" {
			depth -= 1
			c.at += 2
		} else {
			c.line += 1 if pair[0] == '\n' else 0
			c.at += 1
		}
	}
	return true
}

// Is there a name :: at the start of this line, without any space in front of it?
@(private = "file")
declaration_starts_at :: proc(text: string, at: int) -> bool {
	c := Cursor {
		text = text,
		at   = at,
	}
	if next_word(&c) == "" {
		return false
	}
	skip_spaces(&c)
	return strings.has_prefix(text[c.at:], "::")
}

// Returns "" when there is no name here. Letters outside ASCII are bytes from 128 up.
@(private)
next_word :: proc(c: ^Cursor) -> string {
	start := c.at
	if start < len(c.text) && c.text[start] >= '0' && c.text[start] <= '9' {
		return ""
	}
	for c.at < len(c.text) && is_name_byte[c.text[c.at]] {
		c.at += 1
	}
	return c.text[start:c.at]
}

// What is left of the line.
@(private = "file")
line_at :: proc(c: Cursor) -> string {
	rest := c.text[c.at:]
	if size := strings.index_byte(rest, '\n'); size >= 0 {
		rest = rest[:size]
	}
	return strings.trim_right_space(rest)
}

@(private)
is_name_byte := [256]bool {
	'_' = true,
	'0' ..= '9'    = true,
	'a' ..= 'z'    = true,
	'A' ..= 'Z'    = true,
	128 ..= 255    = true,
}

// The bytes skip_statement has to look at.
@(private = "file")
is_special := [256]bool {
	'\n' = true,
	'('  = true,
	')'  = true,
	'['  = true,
	']'  = true,
	'{'  = true,
	'}'  = true,
	';'  = true,
	':'  = true,
	'-'  = true,
	'"'  = true,
	'\'' = true,
	'`'  = true,
	'/'  = true,
}

// ── Which system a file is for ──────────────

// The part after #+build. Commas separate the systems it is for: "linux, windows amd64" is all
// of Linux, and Windows on amd64 only.
@(private = "file")
build_tag_is_for_here :: proc(tag: string) -> bool {
	groups := tag
	for group in strings.split_iterator(&groups, ",") {
		matches := true
		words := group
		for word in strings.fields_iterator(&words) {
			name := strings.trim_suffix(strings.trim_prefix(word, "!"), ":default")
			is_not := word[0] == '!'
			is_here := name == ODIN_OS_STRING || name == ODIN_ARCH_STRING
			matches &&= is_here != is_not
		}
		if matches {
			return true
		}
	}
	return false
}

// file_linux.odin and file_linux_arm64.odin are only built there.
file_name_is_for_here :: proc(name: string) -> bool {
	rest := strings.trim_suffix(name, ".odin")
	for _ in 0 ..< 2 {
		start := strings.last_index_byte(rest, '_')
		if start < 0 {
			break
		}
		target := rest[start + 1:]
		if target != ODIN_OS_STRING && target != ODIN_ARCH_STRING {
			switch target {
			case "windows",
			     "darwin",
			     "linux",
			     "freebsd",
			     "openbsd",
			     "netbsd",
			     "uefi",
			     "wasi",
			     "js",
			     "orca",
			     "freestanding":
				return false
			case "amd64", "i386", "arm32", "arm64", "wasm32", "wasm64p32", "riscv64":
				return false
			}
			return true
		}
		rest = rest[:start]
	}
	return true
}
