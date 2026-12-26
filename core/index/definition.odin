package index

import "base:runtime"
import "core:strings"
import "core:sync"

// Where a name in a file is declared, going by the name alone: the procedure around it, then the
// file's package, then what every file can use. With an import in front of it, like os.open, it
// is the package that import is about.
//
// Without types there is no telling what value.field or .Enum_Value belong to, so those are not
// looked for. is_field says it was one of them.
Definition :: struct {
	name:     string, // points into the text
	places:   []Place, // more than one when the name alone can't tell which it is
	is_field: bool,
}

find_definition :: proc(
	index: ^Index,
	path, text: string,
	at: int, // byte; anywhere in the name, or right after it
	allocator := context.temp_allocator,
) -> (
	found: Definition,
) {
	start, end := at, at
	for start > 0 && is_name_byte[text[start - 1]] {
		start -= 1
	}
	for end < len(text) && is_name_byte[text[end]] {
		end += 1
	}
	if start == end || (text[start] >= '0' && text[start] <= '9') {
		return {}
	}
	found.name = text[start:end]

	context.allocator = runtime.heap_allocator() // for the scan; the caller's can be an arena
	scan: Scan
	defer scan_destroy(&scan)
	scan_file(&scan, text)
	split := strings.last_index_byte(path, '/')
	folder, file := path[:split], path[split + 1:]

	if start > 0 && text[start - 1] == '.' && !(start > 1 && text[start - 2] == '.') {
		owner_start := start - 1
		for owner_start > 0 && is_name_byte[text[owner_start - 1]] {
			owner_start -= 1
		}
		owner := text[owner_start:start - 1]
		is_name := owner != "" && !(owner_start > 0 && text[owner_start - 1] == '.')
		if is_name {
			if _, is_value := find_local(text, scan, owner_start, owner); !is_value {
				for item in scan.imports {
					if item.name == owner {
						sync.guard(&index.lock)
						target := import_folder(index, folder, item.path)
						found.places = find_in_package(index, target, found.name, folder, file, allocator)
						return found
					}
				}
			}
		}
		found.is_field = true
		return found
	}

	line, is_local := find_local(text, scan, end, found.name)
	if !is_local {
		for item in scan.imports {
			if item.name == found.name {
				line, is_local = item.line, true
			}
		}
	}
	if is_local {
		found.places = make([]Place, 1, allocator)
		found.places[0] = {
			name   = strings.clone(found.name, allocator),
			folder = strings.clone(folder, allocator),
			file   = strings.clone(file, allocator),
			line   = line,
			kind   = .Variable,
		}
		return found
	}

	sync.guard(&index.lock)
	found.places = find_in_package(index, folder, found.name, folder, file, allocator)
	for implied in ([?]string{"base:runtime", "base:builtin"}) {
		if len(found.places) == 0 {
			target := import_folder(index, folder, implied)
			found.places = find_in_package(index, target, found.name, folder, file, allocator)
		}
	}
	return found
}

// from_folder and from_file are where the name is used, which decides what can be seen.
@(private = "file")
find_in_package :: proc(
	index: ^Index,
	path, name, from_folder, from_file: string,
	allocator := context.allocator,
) -> []Place {
	folder_index := find_folder(index, path)
	if folder_index < 0 {
		return nil
	}
	folder := index.folders[folder_index]

	// Most of the names that are declared twice are there once for each system. The ones for
	// this system are what the compiler would take.
	for only_here in ([?]bool{true, false}) {
		places := make([dynamic]Place, allocator)
		for file in folder.files {
			if only_here && !file.builds_here {
				continue
			}
			for declaration, i in file.declarations {
				if declaration_name(file, declaration) != name {
					continue
				}
				seen_from: Visibility = .Public
				if path == from_folder {
					seen_from = .File if file.name == from_file else .Package
				}
				if declaration.visibility <= seen_from {
					append(&places, place_of(folder, file, i, allocator))
				}
			}
		}
		if len(places) > 0 {
			return places[:]
		}
	}
	return nil
}

// ── Local names ─────────────────────────────

@(private = "file")
Local :: struct {
	line:     int,
	depth:    int, // how many brackets it is in
	// Declared in front of a block: a parameter, or in a for, if or switch. It goes away
	// together with the block.
	in_front: bool,
}

// The last declaration of name before `to` that can still be seen there, inside the procedure
// around it. Goes through the procedure from its start, keeping track of the brackets.
@(private = "file")
find_local :: proc(text: string, scan: Scan, to: int, name: string) -> (line: int, found: bool) {
	c := Cursor {
		text = text,
	}
	to_line := strings.count(text[:to], "\n")
	first_line := -1
	for declaration in scan.declarations {
		if int(declaration.line) <= to_line {
			first_line = int(declaration.line)
		}
	}
	if first_line < 0 {
		return 0, false
	}
	for c.line < first_line {
		c.at += strings.index_byte(text[c.at:], '\n') + 1
		c.line += 1
	}
	// Past the name of the procedure itself: that is not a local.
	skip_spaces(&c)
	next_word(&c)

	locals: [dynamic; 64]Local // the ones with this name
	depth := 0
	header := -1 // the depth of the for, if, switch or proc whose { is still to come
	header_word := ""
	before: u8 = '.' // the last thing that wasn't a space; a word is 'a'
	word_before := ""
	in_case := false

	for c.at < to {
		b := text[c.at]
		switch b {
		case ' ', '\t', '\r':
			c.at += 1
			continue
		case '"', '\'', '`', '/':
			if skip_string_or_comment(&c) {
				before = '"' if b != '/' else before
				continue
			}
		case '\n':
			c.line += 1
			in_case = false
			if depth == header {
				header = -1 // it had no block
			}
		case '(', '[', '{':
			if b == '{' && depth == header {
				header = -1
			}
			depth += 1
		case ')', ']', '}':
			depth -= 1
			if depth < header {
				header = -1
			}
			look := c
			look.at += 1
			skip_blank(&look)
			has_else := next_word(&look) == "else"
			for len(locals) > 0 {
				last := locals[len(locals) - 1]
				block_ends := b == '}' && last.in_front && last.depth == depth && !has_else
				if last.depth <= depth && !block_ends {
					break
				}
				pop(&locals)
			}
		case ':':
			in_case = false
		case:
			word_line := c.line
			word := next_word(&c)
			if word == "" {
				break
			}
			switch word {
			case "for", "if", "switch", "when", "proc":
				header, header_word = depth, word
			case "do":
				header = -1
			case "case":
				in_case = true
			case name:
				starts := false
				switch before {
				case '\n', '{', '}', ';', '(', ',', '&', '$':
					starts = true
				case 'a':
					starts =
						word_before == "for" ||
						word_before == "if" ||
						word_before == "switch" ||
						word_before == "using"
				}
				if starts && !in_case && (before == '$' || is_declared_at(c, header_word if header >= 0 else "")) {
					in_front := header >= 0
					append(&locals, Local{word_line, header if in_front else depth, in_front})
				}
			}
			before, word_before = 'a', word
			continue
		}
		before = b
		c.at += 1
	}
	if len(locals) == 0 {
		return 0, false
	}
	return locals[len(locals) - 1].line, true
}

// The cursor is after a name. Does it go on like a declaration: "name :", "name, other :=", or
// with a for or switch in front, "name in"?
@(private = "file")
is_declared_at :: proc(c: Cursor, header_word: string) -> bool {
	look := c
	for {
		skip_spaces(&look)
		rest := look.text[look.at:]
		if strings.has_prefix(rest, ":") {
			return true
		}
		if strings.has_prefix(rest, "in ") {
			return header_word == "for" || header_word == "switch"
		}
		if !strings.has_prefix(rest, ",") {
			return false
		}
		look.at += 1
		skip_blank(&look)
		for look.at < len(look.text) && (look.text[look.at] == '&' || look.text[look.at] == '$') {
			look.at += 1
		}
		if next_word(&look) == "" {
			return false
		}
	}
}
