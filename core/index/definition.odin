package index

import "core:mem/virtual"
import "core:strings"
import "core:sync"

// Where a name in a file is declared. A local name comes first, then an import, then the file's
// package, then what every file can use. For a name that belongs to something, like the field in
// value.field, the type of value is worked out first: see types.odin.
Definition :: struct {
	name:     string, // points into the text
	places:   []Place, // more than one when the name alone can't tell which it is
	is_field: bool, // of something with a type that couldn't be worked out, or an enum value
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

	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	lookup := Lookup {
		index = index,
	}
	split := strings.last_index_byte(path, '/')
	source := add_source(&lookup, path[:split], path[split + 1:], text)
	around := look_around(source, end, found.name)
	is_in_bracket := len(around.brackets) > 1

	spot: Spot
	if start > 0 && text[start - 1] == '.' && !(start > 1 && text[start - 2] == '.') {
		found.is_field = true
		if operand_start(text, start - 1) < start - 1 {
			owner := value_before(&lookup, source, start - 1)
			if owner.kind == .Package {
				found.is_field = false
				found.places = find_in_package_locked(index, owner.folder, found.name, source, allocator)
				return found
			}
			spot, _ = find_member(&lookup, source, owner, found.name)
		} else {
			spot, _ = find_field(&lookup, enum_at(&lookup, source, around.brackets, start - 1, end), found.name)
		}
	} else {
		next := skip_blank_at(text, end)
		item := skip_blank_at(text, around.brackets[len(around.brackets) - 1].item)
		is_label := item == start && next < len(text) && text[next] == '=' && !strings.has_prefix(text[next:], "==")
		if is_in_bracket && is_label {
			spot, _ = find_label(&lookup, source, around.brackets, start)
		}
		if spot.source == nil && around.is_local {
			spot = {source, around.local_at}
		}
		if spot.source == nil &&
		   is_in_bracket &&
		   item == start &&
		   around.brackets[len(around.brackets) - 1].word == "enum" {
			spot = {source, start}
		}
	}
	if spot.source == nil && found.name == "context" {
		spot = value_before(&lookup, source, end).type
	}
	if spot.source != nil {
		name := found.name
		if !strings.has_prefix(spot.source.text[spot.at:], name) {
			// The a of a color is not there by name, only [4]u8 is. So go to what that line declares.
			line := strings.last_index_byte(spot.source.text[:spot.at], '\n') + 1
			name = word_at(spot.source.text, skip_blank_at(spot.source.text, line))
		}
		found.places = make([]Place, 1, allocator)
		found.places[0] = {
			name   = strings.clone(name, allocator),
			folder = strings.clone(spot.source.folder, allocator),
			file   = strings.clone(spot.source.file, allocator),
			line   = strings.count(spot.source.text[:spot.at], "\n"),
			kind   = .Variable,
		}
		return found
	}
	if found.is_field {
		return found
	}

	for item in source.scan.imports {
		if item.name == found.name {
			found.places = make([]Place, 1, allocator)
			found.places[0] = {
				name   = strings.clone(found.name, allocator),
				folder = strings.clone(source.folder, allocator),
				file   = strings.clone(source.file, allocator),
				line   = item.line,
				kind   = .Variable,
			}
			return found
		}
	}
	found.places = find_in_package_locked(index, source.folder, found.name, source, allocator)
	for implied in ([?]string{"base:runtime", "base:builtin"}) {
		if len(found.places) == 0 {
			target := import_folder(index, source.folder, implied)
			found.places = find_in_package_locked(index, target, found.name, source, allocator)
		}
	}
	return found
}

// The enum that .Name is a value of, going by where it is.
@(private = "file")
enum_at :: proc(l: ^Lookup, source: ^Source, brackets: []Bracket, start, end: int) -> Thing {
	// What is behind it says it best: .Name == value, .Name in set
	c := Cursor {
		text = source.text,
		at   = end,
	}
	skip_spaces(&c)
	rest := source.text[c.at:]
	size := 0
	for op in ([?]string{"==", "!=", "in ", "not_in "}) {
		if strings.has_prefix(rest, op) {
			size = len(op)
		}
	}
	if size > 0 {
		c.at += size
		c.no_literals = true
		other := operand(l, source, &c, nil, 0)
		if other.kind == .Value {
			if value, is_set := set_value(l, other); is_set {
				return value
			}
			return other
		}
	}
	if strings.has_prefix(rest, "=") || strings.has_prefix(rest, "..") {
		_, literal := find_index(l, source, brackets)
		if literal.kind != .Unknown {
			return literal
		}
	}
	expected := expected_at(l, source, brackets, start)
	if value, is_set := set_value(l, expected); is_set {
		return value
	}
	return expected
}

@(private)
find_in_package_locked :: proc(
	index: ^Index,
	path, name: string,
	from: ^Source,
	allocator := context.allocator,
) -> []Place {
	sync.guard(&index.lock)
	return find_in_package(index, path, name, from.folder, from.file, allocator)
}

// from_folder and from_file are where the name is used, which decides what can be seen.
@(private)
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
	// this system are what the compiler would take. In a file for another system, those in the
	// same file are.
	is_from_here := true
	for file in folder.files {
		if path == from_folder && file.name == from_file {
			is_from_here = file.builds_here
		}
	}
	for only_here in ([?]bool{true, false}) {
		places := make([dynamic]Place, allocator)
		for file in folder.files {
			is_same_file := path == from_folder && file.name == from_file
			if only_here && !is_same_file && !(is_from_here && file.builds_here) {
				continue
			}
			for declaration, i in file.declarations {
				if declaration_name(file, declaration) != name {
					continue
				}
				seen_from: Visibility = .Public
				if path == from_folder {
					seen_from = .File if is_same_file else .Package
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

// ── What is around a place ──────────────────

// The brackets that are open at a place, and the local name that can be seen there.
@(private)
Around :: struct {
	brackets: []Bracket, // the first one is for the whole declaration, and has no bracket
	is_local: bool,
	local_at: int,
}

@(private)
Bracket :: struct {
	at:        int, // of the bracket, or -1
	statement: int, // where the last one in it starts
	item:      int, // after the last comma, or where the statement starts
	items:     int, // how many commas that statement had
	word:      string, // what these {} belong to: proc, for, enum and so on
	word_at:   int,
	next:      string, // the same, for a { that is still to come
	next_at:   int,
}

@(private = "file")
Local :: struct {
	at:       int,
	depth:    int, // how many brackets it is in
	// Declared in front of a block: a parameter, or in a for, if or switch. It goes away
	// together with the block.
	in_front: bool,
	is_poly:  bool, // $T
	in_type:  bool, // a field, so not something other code can see
	is_ready: bool, // past the statement that declares it: in x := x, the second one is another
}

// Goes through the declaration around `to` from its start, keeping track of the brackets and of
// where name is declared.
@(private)
look_around :: proc(source: ^Source, to: int, name: string) -> (around: Around) {
	text := source.text
	c := Cursor {
		text = text,
	}
	to_line := strings.count(text[:to], "\n")
	first_line := 0
	for declaration in source.scan.declarations {
		if int(declaration.line) <= to_line {
			first_line = int(declaration.line)
		}
	}
	for c.line < first_line {
		c.at += strings.index_byte(text[c.at:], '\n') + 1
		c.line += 1
	}
	brackets: [dynamic]Bracket
	append(&brackets, Bracket{at = -1, statement = c.at, item = c.at})
	// Past the name of the procedure itself: that is not a local.
	skip_spaces(&c)
	next_word(&c)

	locals: [dynamic]Local // the ones with this name
	before: u8 = '.' // the last thing that wasn't a space; a word is 'a'
	word_before := ""
	in_case := false

	for c.at < to {
		b := text[c.at]
		depth := len(brackets) - 1
		bracket := &brackets[depth]
		switch b {
		case ' ', '\t', '\r':
			c.at += 1
			continue
		case '"', '\'', '`', '/':
			if skip_string_or_comment(&c) {
				before = '"' if b != '/' else before
				continue
			}
		case '#', '@':
			// Both go in front of something: #no_bounds_check x := 1, @(static) x := 1
			c.at += 1
			next_word(&c)
			if b == '@' {
				skip_one(&c)
			}
			continue
		case '\n':
			c.line += 1
			goes_on := strings.index_byte(",([{=+-*/%&|~<>!", before) >= 0 || (before == 'a' && word_before == "case")
			if !goes_on {
				in_case = false
				look := c
				skip_blank(&look)
				if word := word_at(text, look.at); word != "where" && !strings.has_prefix(text[look.at:], "{") {
					bracket.next = "" // it had no block
				}
				end_statement(bracket, locals[:], depth, c.at)
			}
		case ';':
			end_statement(bracket, locals[:], depth, c.at)
		case ':':
			if in_case {
				end_statement(bracket, locals[:], depth, c.at)
				b = ';'
			}
			in_case = false
		case ',':
			bracket.item = c.at + 1
			bracket.items += 1
			if bracket.next == "proc" {
				bracket.next = "" // only a type: a: proc(b: int), c: int
				drop_locals(&locals, depth, true)
			}
		case '(', '[', '{':
			inner := Bracket {
				at        = c.at,
				statement = c.at + 1,
				item      = c.at + 1,
			}
			if b == '{' && bracket.next != "" {
				inner.word, inner.word_at = bracket.next, bracket.next_at
				bracket.next = ""
				for &local in locals {
					local.is_ready ||= local.depth == depth
				}
			}
			append(&brackets, inner)
		case ')', ']', '}':
			if depth == 0 {
				break
			}
			pop(&brackets)
			look := c
			look.at += 1
			skip_blank(&look)
			has_else := next_word(&look) == "else"
			drop_locals(&locals, depth - 1, b == '}' && !has_else)
		case:
			if strings.has_prefix(text[c.at:], "---") {
				c.at += len("---")
				before = '"'
				continue
			}
			start := c.at
			word := next_word(&c)
			if word == "" {
				break
			}
			switch word {
			case "for", "if", "switch", "when", "proc", "struct", "enum", "union", "bit_field":
				bracket.next, bracket.next_at = word, start
			case "do":
				bracket.next = ""
				bracket.statement, bracket.item, bracket.items = c.at, c.at, 0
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
						word_before == "using" ||
						word_before == "do"
				}
				if starts && !in_case && (before == '$' || is_declared_at(c, bracket.next)) {
					append(&locals, local_at(brackets[:], start, before == '$'))
				}
			}
			before, word_before = 'a', word
			continue
		}
		before = b
		c.at += 1
	}

	around.brackets = brackets[:]
	#reverse for local in locals {
		is_itself := local.at + len(name) == to
		// A parameter can't be used in the type of the next one. $T can.
		in_signature := local.in_front && local.depth < len(brackets) && brackets[local.depth].next == "proc"
		can_be_seen := local.is_poly || (local.is_ready && !local.in_type && !in_signature)
		if is_itself || can_be_seen {
			around.is_local, around.local_at = true, local.at
			break
		}
	}
	return around
}

@(private = "file")
end_statement :: proc(bracket: ^Bracket, locals: []Local, depth, at: int) {
	bracket.statement, bracket.item, bracket.items = at + 1, at + 1, 0
	for &local in locals {
		local.is_ready ||= local.depth >= depth
	}
}

@(private = "file")
local_at :: proc(brackets: []Bracket, at: int, is_poly: bool) -> Local {
	local := Local {
		at       = at,
		depth    = len(brackets) - 1,
		is_poly  = is_poly,
		is_ready = is_poly,
	}
	#reverse for bracket, depth in brackets {
		if bracket.next != "" {
			local.depth = depth
			local.in_front = true
			local.is_ready ||= bracket.next == "proc"
			break
		}
		if bracket.word != "" {
			break
		}
	}
	for bracket in brackets {
		switch bracket.word {
		case "struct", "enum", "union", "bit_field":
			local.in_type = true
		}
	}
	return local
}

// The ones that go away with a bracket, which leaves `depth` of them.
@(private = "file")
drop_locals :: proc(locals: ^[dynamic]Local, depth: int, block_ends: bool) {
	for len(locals) > 0 {
		last := locals[len(locals) - 1]
		if last.depth < depth || (last.depth == depth && !(block_ends && last.in_front)) {
			break
		}
		pop(locals)
	}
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
