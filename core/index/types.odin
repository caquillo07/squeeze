package index

import "core:os"
import "core:strings"
import "core:sync"

// The type of one expression, worked out when somebody asks for a name that hangs on it: the
// owner of owner.field, or where an .Enum_Value goes.
//
// A type is never turned into anything. It stays what it is in the code: a place in the text of
// some file, where the type is written. Finding a field is then going to that text and reading
// it. Files are read when a type leads there, and forgotten after the click.
//
// It doesn't check anything, so it takes code as it is. When it can't tell, it says Unknown.

// A file that this lookup has read.
@(private)
Source :: struct {
	folder, file, text: string,
	scan:               Scan,
}

// A name that is declared, or a bracket, or anything else at one place in the code.
@(private)
Spot :: struct {
	source: ^Source, // nil when there is no such place
	at:     int,
}

// What an expression turns out to be.
@(private)
Thing :: struct {
	using type: Spot, // where the type is written
	kind:       Thing_Kind,
	pointers:   int, // how many times & was put in front of it
	parameters: ^Parameter, // what $T and the like stand for in the type
	folder:     string, // of a Package
}

@(private)
Thing_Kind :: enum {
	Unknown,
	Value, // of that type
	Type, // the type itself
	Package,
}

// T in Queue(T), with the type it has this time.
@(private)
Parameter :: struct {
	name: string,
	type: Thing,
	next: ^Parameter,
}

// One of the names in the brackets of a struct, an enum or a procedure.
@(private)
Field :: struct {
	name:     string, // "" when there is only a type
	at:       int, // of the name, or of the type when there is only that
	type_at:  int, // of the value when has_type is false
	has_type: bool,
	is_using: bool,
	is_poly:  bool, // $name
}

// Everything for one click. It is all in one arena.
@(private)
Lookup :: struct {
	index:   ^Index,
	sources: [dynamic]^Source,
	depth:   int,
	steps:   int,
}

// Types can be declared by way of each other, and broken code can go around in circles. Nothing
// in Odin's own code comes close to these.
@(private = "file")
MaxDepth :: 64
@(private = "file")
MaxSteps :: 20_000

@(private = "file")
thing_at :: proc(source: ^Source, at: int, kind: Thing_Kind, parameters: ^Parameter) -> Thing {
	return {type = {source, at}, kind = kind, parameters = parameters}
}

// ── Names ───────────────────────────────────

// What a name stands for at one place in the code.
@(private)
find_name :: proc(l: ^Lookup, source: ^Source, at: int, name: string) -> (spot: Spot, folder: string) {
	around := look_around(source, at, name)
	if around.is_local {
		return {source, around.local_at}, ""
	}
	for item in source.scan.imports {
		if item.name == name {
			return {}, import_folder(l.index, source.folder, item.path)
		}
	}
	return find_global(l, source, source.folder, name), ""
}

// A name that is declared in a package, or that every file can use.
@(private = "file")
find_global :: proc(l: ^Lookup, source: ^Source, folder, name: string) -> Spot {
	for package_ in ([?]string{folder, "base:runtime", "base:builtin"}) {
		if package_ != folder && folder != source.folder {
			break // it was asked for by the name of the package
		}
		path := package_ if package_ == folder else import_folder(l.index, folder, package_)
		sync.lock(&l.index.lock)
		places := find_in_package(l.index, path, name, source.folder, source.file)
		sync.unlock(&l.index.lock)
		if len(places) > 0 {
			return spot_of_place(l, places[0])
		}
	}
	return {}
}

@(private = "file")
spot_of_place :: proc(l: ^Lookup, place: Place) -> Spot {
	source := read_source(l, place.folder, place.file)
	if source == nil {
		return {}
	}
	c := cursor_at(source.text, 0)
	for c.line < place.line && c.at < len(c.text) {
		end := strings.index_byte(c.text[c.at:], '\n')
		if end < 0 {
			break
		}
		c.at += end + 1
		c.line += 1
	}
	for c.at < len(c.text) && c.text[c.at] != '\n' {
		start := c.at
		if next_word(&c) == place.name {
			return {source, start}
		}
		if c.at == start {
			c.at += 1
		}
	}
	return {} // the file changed since it was indexed
}

@(private = "file")
read_source :: proc(l: ^Lookup, folder, file: string) -> ^Source {
	for source in l.sources {
		if source.file == file && source.folder == folder {
			return source
		}
	}
	text, error := os.read_entire_file(strings.concatenate({folder, "/", file}), context.allocator)
	if error != nil {
		return nil
	}
	return add_source(l, folder, file, string(text))
}

@(private)
add_source :: proc(l: ^Lookup, folder, file, text: string) -> ^Source {
	source := new(Source)
	source^ = {
		folder = folder,
		file   = file,
		text   = text,
	}
	scan_file(&source.scan, text)
	append(&l.sources, source)
	return source
}

// The type of a name, or what it stands for. use_at is where it is used, in the same file, which
// matters for the v of switch v in value.
@(private = "file")
thing_of_name :: proc(
	l: ^Lookup,
	source: ^Source,
	at: int,
	name: string,
	parameters: ^Parameter,
	use_at: int,
) -> Thing {
	if name == "context" {
		spot := find_global(l, source, import_folder(l.index, "", "base:runtime"), "Context")
		return thing_at(spot.source, spot.at, .Value, nil) if spot.source != nil else {}
	}
	spot, folder := find_name(l, source, at, name)
	if folder != "" {
		return Thing{kind = .Package, folder = folder}
	}
	if spot.source == nil {
		return {}
	}
	return declared(l, spot, parameters if spot.source == source else nil, use_at)
}

// The type of what is declared at a place, or what it stands for.
@(private = "file")
declared :: proc(l: ^Lookup, spot: Spot, parameters: ^Parameter, use_at: int) -> Thing {
	if l.depth == MaxDepth {
		return {}
	}
	l.depth += 1
	defer l.depth -= 1

	source := spot.source
	text := source.text
	if spot.at > 0 && text[spot.at - 1] == '$' {
		name := word_at(text, spot.at)
		for parameter := parameters; parameter != nil; parameter = parameter.next {
			if parameter.name == name {
				return parameter.type
			}
		}
		return {}
	}

	// Which one is it, in a, b := 1, 2?
	position := 0
	first := spot.at
	for {
		before := skip_back(text, first)
		if before > 0 && text[before - 1] == '&' {
			first = before - 1
			before = skip_back(text, first)
		}
		if before == 0 || text[before - 1] != ',' {
			break
		}
		end := skip_back(text, before - 1)
		start := name_start(text, end)
		in_front := start
		for in_front > 0 && (text[in_front - 1] == ' ' || text[in_front - 1] == '\t') {
			in_front -= 1
		}
		if start == end || (in_front > 0 && (strings.index_byte(":=.^])", text[in_front - 1]) >= 0)) {
			break
		}
		first = start
		position += 1
	}

	c := cursor_at(text, spot.at)
	next_word(&c)
	skip_spaces(&c)
	for c.at < len(text) && text[c.at] == ',' {
		c.at += 1
		skip_blank(&c)
		if c.at < len(text) && text[c.at] == '&' {
			c.at += 1
		}
		next_word(&c)
		skip_spaces(&c)
	}
	rest := text[c.at:]
	if strings.has_prefix(rest, "in ") {
		c.at += len("in ")
		if word_before(text, first) == "for" {
			return thing_in_loop(l, source, c, parameters, position)
		}
		return thing_in_type_switch(l, source, c, parameters, use_at)
	}
	if !strings.has_prefix(rest, ":") {
		return {}
	}
	c.at += 1
	skip_spaces(&c)
	if c.at == len(text) {
		return {}
	}
	if text[c.at] == ':' || text[c.at] == '=' {
		is_constant := text[c.at] == ':'
		c.at += 1
		for position > 0 {
			look := c
			skip_item(&look, true)
			if look.at == len(text) || text[look.at] != ',' {
				break // a call that returns them all
			}
			look.at += 1
			c = look
			position -= 1
		}
		thing := expression(l, source, &c, parameters, position)
		if !is_constant && thing.kind != .Value {
			return {}
		}
		return thing
	}
	return thing_at(source, c.at, .Value, parameters)
}

// for value, index in values. The cursor is after the in.
@(private = "file")
thing_in_loop :: proc(l: ^Lookup, source: ^Source, c: Cursor, parameters: ^Parameter, position: int) -> Thing {
	c := c
	c.no_literals = true
	start := c
	values := expression(l, source, &c, parameters, 0)
	rest := c.text[c.at:]
	if strings.has_prefix(rest, "..") {
		return values if position == 0 else {}
	}
	if values.kind == .Type {
		values.kind = .Value // for value in Some_Enum
		return values if position == 0 else {}
	}
	// for value, index in next(&state)
	if c.at > 0 && c.text[c.at - 1] == ')' {
		c = start
		second := expression(l, source, &c, parameters, 1)
		if second.kind != .Unknown {
			c = start
			return expression(l, source, &c, parameters, position)
		}
	}
	key, value := parts_of(l, values)
	is_map := key.kind != .Unknown && is_word_at(resolve(l, values), "map")
	if is_map {
		return key if position == 0 else value
	}
	return value if position == 0 else key
}

// switch value in other { case Type: }. The cursor is after the in.
@(private = "file")
thing_in_type_switch :: proc(l: ^Lookup, source: ^Source, c: Cursor, parameters: ^Parameter, use_at: int) -> Thing {
	c := c
	c.no_literals = true
	other := expression(l, source, &c, parameters, 0)
	other.kind = .Value if other.kind != .Unknown else .Unknown
	skip_blank(&c)
	if c.at == len(c.text) || c.text[c.at] != '{' {
		return other
	}
	// The last case before use_at.
	c.at += 1
	case_at := -1
	for c.at < use_at && c.at < len(c.text) {
		if skip_one(&c) {
			continue
		}
		start := c.at
		if next_word(&c) == "case" {
			case_at = c.at
		}
		if c.at == start {
			c.at += 1
		}
	}
	if case_at < 0 {
		return other
	}
	look := cursor_at(c.text, case_at)
	skip_item(&look, true)
	if look.at == len(c.text) || c.text[look.at] != ':' || look.at == skip_blank_at(c.text, case_at) {
		return other // more than one type, or all the rest
	}
	return thing_at(source, case_at, .Value, parameters)
}

// ── Types ───────────────────────────────────

// Follows names until the text says what the type is: struct, [, ^, proc and so on.
@(private)
resolve :: proc(l: ^Lookup, type: Thing) -> Thing {
	if type.kind == .Unknown || type.kind == .Package || l.depth == MaxDepth {
		return {}
	}
	l.depth += 1
	defer l.depth -= 1

	text := type.source.text
	c := Cursor {
		text        = text,
		at          = type.at,
		no_literals = true, // the { after a result is the body
	}
	for {
		skip_blank(&c)
		if c.at == len(text) {
			return {}
		}
		start := c.at
		switch text[c.at] {
		case '^', '[', '.':
			found := type
			found.at = c.at
			return found
		case '(':
			c.at += 1
			continue
		case '$':
			// $Q/Queue($T) says what Q is.
			c.at += 1
			look := c
			next_word(&look)
			if look.at < len(text) && text[look.at] == '/' {
				c.at = look.at + 1
			}
			continue
		case '#':
			c.at += 1
			next_word(&c)
			continue
		}
		word := next_word(&c)
		switch word {
		case "":
			return {}
		case "struct", "enum", "union", "bit_set", "bit_field", "map", "matrix", "proc":
			found := type
			found.at = start
			return found
		case "distinct":
			continue
		}
		c.at = start
		named := operand(l, type.source, &c, type.parameters, 0)
		if named.kind != .Type || (named.source == type.source && named.at == start) {
			return {}
		}
		found := resolve(l, named)
		found.kind = type.kind if found.kind != .Unknown else .Unknown
		found.pointers += type.pointers
		return found
	}
}

// What it points to, or itself.
@(private = "file")
without_pointer :: proc(l: ^Lookup, thing: Thing) -> Thing {
	if thing.pointers > 0 {
		found := thing
		found.pointers -= 1
		return found
	}
	found := resolve(l, thing)
	if found.kind != .Unknown && found.pointers == 0 && found.source.text[found.at] == '^' {
		found.at += 1
	}
	return found
}

// What goes in the brackets of value[key], and what comes out.
@(private = "file")
parts_of :: proc(l: ^Lookup, thing: Thing) -> (key, value: Thing) {
	found := resolve(l, without_pointer(l, thing))
	if found.kind == .Unknown {
		return {}, {}
	}
	text := found.source.text
	c := cursor_at(text, found.at)
	key, value = found, found
	key.kind, value.kind = .Value, .Value
	key.pointers, value.pointers = 0, 0
	if strings.has_prefix(text[c.at:], "..") {
		value.at += 2
		return {}, value
	}
	word := next_word(&c)
	if (word != "" && word != "map" && word != "bit_set" && word != "matrix") ||
	   c.at == len(text) ||
	   text[c.at] != '[' {
		return {}, {}
	}
	key.at = c.at + 1
	skip_one(&c)
	value.at = c.at
	if word == "bit_set" {
		return {}, key
	}
	if word == "" && resolve(l, key).kind == .Unknown {
		key = {} // [3], [], [dynamic] or [^]
	}
	return key, value
}

// The names in a struct, enum, union or bit_field, or the types when there are no names. opening
// is the bracket.
@(private)
read_fields :: proc(source: ^Source, opening: int) -> []Field {
	fields: [dynamic]Field
	text := source.text
	c := cursor_at(text, opening + 1)
	first := 0 // of those that wait for their type: a, b: int
	is_using, is_poly := false, false
	for {
		skip_blank(&c)
		if c.at == len(text) {
			break
		}
		start := c.at
		switch text[c.at] {
		case ')', ']', '}':
			return fields[:]
		case ',':
			c.at += 1
			is_using, is_poly = false, false
			continue
		case '$':
			c.at += 1
			is_poly = true
			continue
		case '#':
			c.at += 1
			next_word(&c)
			if c.at < len(text) && text[c.at] == '(' {
				skip_one(&c)
			}
			continue
		case '"', '`':
			skip_string_or_comment(&c)
			continue
		}
		word := next_word(&c)
		if word == "using" {
			is_using = true
			continue
		}
		skip_spaces(&c)
		is_only_type := word == "" || (c.at < len(text) && strings.index_byte(",:=)}\r\n/", text[c.at]) < 0)
		append(
			&fields,
			Field {
				name = "" if is_only_type else word,
				at = start,
				type_at = start,
				has_type = true,
				is_using = is_using,
				is_poly = is_poly,
			},
		)
		if !is_only_type && c.at < len(text) && text[c.at] == ':' {
			c.at += 1
			skip_blank(&c)
			has_type := !strings.has_prefix(text[c.at:], "=")
			for &field in fields[first:] {
				field.type_at = c.at if has_type else c.at + 1
				field.has_type = has_type
			}
			first = len(fields)
		}
		skip_item(&c, false)
		if c.at == start {
			c.at += 1
		}
	}
	return fields[:]
}

// The bracket with the fields of a struct, enum, union or bit_field.
@(private = "file")
body_of :: proc(type: Thing) -> (opening: int, found: bool) {
	c := cursor_at(type.source.text, type.at)
	switch next_word(&c) {
	case "struct", "enum", "union", "bit_field":
	case:
		return 0, false
	}
	for c.at < len(c.text) {
		if c.text[c.at] == '{' {
			return c.at, true
		}
		if !skip_one(&c) {
			c.at += 1
		}
	}
	return 0, false
}

// A field or an enum value by its name, and its type.
@(private)
find_field :: proc(l: ^Lookup, owner: Thing, name: string) -> (spot: Spot, thing: Thing) {
	type := resolve(l, without_pointer(l, owner))
	if type.kind == .Unknown || l.depth == MaxDepth {
		return {}, {}
	}
	opening, has_fields := body_of(type)
	if !has_fields {
		if is_built_in_part(type, name) {
			return type, type
		}
		return {}, {}
	}
	l.depth += 1
	defer l.depth -= 1

	is_enum := is_word_at(type, "enum")
	fields := read_fields(type.source, opening)
	if is_word_at(type, "union") {
		// Its enums: error = .Not_Found
		for field in fields {
			spot, thing = find_field(l, thing_of_field(l, type, field), name)
			if spot.source != nil && is_word_at(thing, "enum") {
				return spot, thing
			}
		}
		return {}, {}
	}
	for field in fields {
		if field.name == name {
			if is_enum {
				type.kind = .Value
				return {type.source, field.at}, type
			}
			return {type.source, field.at}, thing_of_field(l, type, field)
		}
	}
	for field in fields {
		if field.is_using {
			spot, thing = find_field(l, thing_of_field(l, type, field), name)
			if spot.source != nil {
				return spot, thing
			}
		}
	}
	return {}, {}
}

// The x of a vector, the rgb of a color, the allocator of a map. Nobody declared these, so what
// there is to see is the type that has them.
@(private = "file")
is_built_in_part :: proc(type: Thing, name: string) -> bool {
	text := type.source.text[type.at:]
	if name == "allocator" {
		return strings.has_prefix(text, "[dynamic]") || strings.has_prefix(text, "map")
	}
	has_no_size :=
		strings.has_prefix(text, "[]") || strings.has_prefix(text, "[^") || strings.has_prefix(text, "[dynamic")
	if text[0] != '[' || has_no_size || len(name) == 0 || len(name) > 4 {
		return false
	}
	is_vector, is_color := true, true
	for i in 0 ..< len(name) {
		is_vector &&= strings.index_byte("xyzw", name[i]) >= 0
		is_color &&= strings.index_byte("rgba", name[i]) >= 0
	}
	return is_vector || is_color
}

@(private = "file")
thing_of_field :: proc(l: ^Lookup, owner: Thing, field: Field) -> Thing {
	if !field.has_type {
		c := cursor_at(owner.source.text, field.type_at)
		return expression(l, owner.source, &c, owner.parameters, 0)
	}
	return thing_at(owner.source, field.type_at, .Value, owner.parameters)
}

// ── Expressions ─────────────────────────────

// Reads an expression up to where it ends, and says what it is. For a call that returns more than
// one value, position says which.
@(private)
expression :: proc(l: ^Lookup, source: ^Source, c: ^Cursor, parameters: ^Parameter, position: int) -> Thing {
	thing := operand(l, source, c, parameters, position)
	for {
		skip_spaces(c)
		rest := c.text[c.at:]
		if rest == "" {
			return thing
		}
		size := 0
		switch rest[0] {
		case '=', '!', '<', '>', '&', '|':
			for op in ([?]string{"==", "!=", "<=", ">=", "&&", "||"}) {
				if strings.has_prefix(rest, op) {
					return {} // a bool
				}
			}
			if rest[0] == '=' {
				return thing
			}
			for op in ([?]string{"<<", ">>", "&~", "&", "|"}) {
				if size == 0 && strings.has_prefix(rest, op) {
					size = len(op)
				}
			}
			if size == 0 {
				return {}
			}
		case '+', '-', '*', '/', '%', '~':
			size = 2 if strings.has_prefix(rest, "%%") else 1
		case '?':
			c.at += 1
			return expression(l, source, c, parameters, position)
		case:
			look := c^
			switch next_word(&look) {
			case "if", "when":
				if thing.kind != .Unknown {
					return thing
				}
				expression(l, source, &look, parameters, 0)
				skip_spaces(&look)
				if next_word(&look) != "else" {
					return {}
				}
				c^ = look
				return expression(l, source, c, parameters, position)
			case "or_else":
				c^ = look
				other := expression(l, source, c, parameters, position)
				return thing if thing.kind != .Unknown else other
			case "in", "not_in":
				return {}
			}
			return thing
		}
		if strings.has_prefix(rest[size:], "=") {
			return thing // a += b is not an expression
		}
		c.at += size
		skip_blank(c)
		other := operand(l, source, c, parameters, 0)
		if thing.kind == .Unknown {
			thing = other // 2 * size
		}
	}
}

// One value of an expression, with everything that is behind it.
@(private)
operand :: proc(l: ^Lookup, source: ^Source, c: ^Cursor, parameters: ^Parameter, position: int) -> Thing {
	skip_blank(c)
	l.steps += 1
	if c.at == len(c.text) || l.depth == MaxDepth || l.steps > MaxSteps {
		return {}
	}
	l.depth += 1
	defer l.depth -= 1

	text := c.text
	thing: Thing
	start := c.at
	switch text[c.at] {
	case '&':
		c.at += 1
		thing = operand(l, source, c, parameters, 0)
		thing.pointers += 1
		return thing
	case '-', '+', '!', '~':
		c.at += 1
		return operand(l, source, c, parameters, 0)
	case '(':
		c.at += 1
		inside := c^
		inside.no_literals = false
		thing = expression(l, source, &inside, parameters, 0)
		c.at = start
		skip_one(c)
	case '[', '^':
		skip_type(c)
		thing = thing_at(source, start, .Type, parameters)
	case '.':
		c.at += 1
		next_word(c)
		return {}
	case '{', '"', '\'', '`':
		skip_one(c)
	case '#':
		c.at += 1
		switch next_word(c) {
		case "force_inline", "force_no_inline", "partial", "no_bounds_check", "bounds_check", "type":
			return operand(l, source, c, parameters, position)
		case "soa", "simd", "sparse":
			skip_type(c)
			thing = thing_at(source, start, .Type, parameters)
		}
	case '0' ..= '9':
		for c.at < len(text) &&
		    (is_name_byte[text[c.at]] || (text[c.at] == '.' && !strings.has_prefix(text[c.at:], ".."))) {
			c.at += 1
		}
		return {}
	case:
		word := next_word(c)
		switch word {
		case "":
			return {}
		case "cast", "transmute":
			skip_spaces(c)
			if c.at < len(text) && text[c.at] == '(' {
				thing = thing_at(source, c.at + 1, .Value, parameters)
				skip_one(c)
			}
			operand(l, source, c, parameters, 0)
			return thing
		case "auto_cast":
			return operand(l, source, c, parameters, 0)
		case "struct", "enum", "union", "bit_set", "bit_field", "map", "matrix", "proc", "distinct":
			c.at = start
			skip_type(c)
			thing = thing_at(source, start, .Type, parameters)
			if word == "proc" && (text[c.at - 1] == '}' || skip_to_body(c)) { 	// proc{a, b}, or one with a body
				thing.kind = .Value
				return thing
			}
		case:
			thing = thing_of_name(l, source, start, word, parameters, start)
			if thing.kind == .Unknown && is_builtin_type(word) {
				thing = thing_at(source, start, .Type, nil)
			}
		}
	}

	for c.at < len(text) {
		piece := c.at
		switch text[c.at] {
		case '.':
			c.at += 1
			if c.at == len(text) || text[c.at] == '.' {
				c.at = piece
				return thing // a range
			}
			if text[c.at] == '(' {
				thing = thing_at(source, c.at + 1, .Value, parameters)
				skip_one(c)
			} else {
				_, thing = find_member(l, source, thing, next_word(c))
			}
		case '^':
			c.at += 1
			thing = without_pointer(l, thing)
		case '[':
			skip_one(c)
			if !has_colon(text[piece + 1:c.at - 1]) {
				_, thing = parts_of(l, thing)
			}
		case '(':
			skip_one(c)
			look := c^
			skip_spaces(&look)
			is_last := look.at == len(text) || strings.index_byte(".[(^", text[look.at]) < 0
			thing = thing_of_call(l, source, thing, piece, parameters, position if is_last else 0)
		case '{', ' ':
			skip_spaces(c)
			is_body := c.at < len(text) && text[c.at] == '{'
			if !is_body || c.no_literals || thing.kind != .Type {
				c.at = piece
				return thing
			}
			skip_one(c)
			thing.kind = .Value
		case:
			look := c^
			switch next_word(&look) {
			case "or_return", "or_break", "or_continue":
				c^ = look
				continue
			}
			return thing
		}
	}
	return thing
}

// owner.name, where owner can also be a package or an enum.
@(private)
find_member :: proc(l: ^Lookup, source: ^Source, owner: Thing, name: string) -> (spot: Spot, thing: Thing) {
	if owner.kind == .Package {
		spot = find_global(l, source, owner.folder, name)
		if spot.source != nil {
			thing = declared(l, spot, nil, 0)
		}
		return spot, thing
	}
	return find_field(l, owner, name)
}

// thing(arguments): a call, another type for a value, or a type with parameters.
@(private = "file")
thing_of_call :: proc(
	l: ^Lookup,
	source: ^Source,
	callee: Thing,
	opening: int,
	parameters: ^Parameter,
	position: int,
) -> Thing {
	type := resolve(l, callee)
	if callee.kind == .Type {
		if is_word_at(type, "struct") || is_word_at(type, "union") {
			c := cursor_at(type.source.text, type.at)
			next_word(&c)
			skip_spaces(&c)
			if c.at < len(c.text) && c.text[c.at] == '(' {
				type.parameters = parameters_of_call(l, type, c.at, source, opening, parameters)
				type.kind = .Type
				return type
			}
		}
		found := callee
		found.kind = .Value
		return found
	}
	if !is_word_at(type, "proc") {
		return {}
	}
	type = first_of_group(l, type)
	if type.kind == .Unknown {
		return {}
	}
	inputs, results := brackets_of_procedure(type.source.text, type.at)
	if results < 0 {
		return {}
	}
	type.kind = .Value
	type.parameters = parameters_of_call(l, type, inputs, source, opening, parameters)
	if type.source.text[results] != '(' {
		type.at = results
		return type if position == 0 else {}
	}
	fields := read_fields(type.source, results)
	if position >= len(fields) {
		return {}
	}
	return thing_of_field(l, type, fields[position])
}

// Which one of proc{a, b} a call takes can depend on the types of all its arguments. This says the
// first one: they mostly return the same.
@(private)
first_of_group :: proc(l: ^Lookup, type: Thing) -> Thing {
	text := type.source.text
	opening := skip_blank_at(text, type.at + len("proc"))
	if opening == len(text) || text[opening] != '{' {
		return type
	}
	c := cursor_at(text, opening + 1)
	first := resolve(l, operand(l, type.source, &c, nil, 0))
	return first if is_word_at(first, "proc") else {}
}

// The procedure that is called, and where its ( is. -1 when it is something else.
@(private = "file")
inputs_of_callee :: proc(l: ^Lookup, callee: Thing) -> (type: Thing, inputs: int) {
	type = resolve(l, callee)
	if type.kind != .Value || !is_word_at(type, "proc") {
		return {}, -1
	}
	type = first_of_group(l, type)
	if type.kind == .Unknown {
		return {}, -1
	}
	inputs, _ = brackets_of_procedure(type.source.text, type.at)
	return type, inputs
}

// Where the ( of proc(a: int) -> (b: int) are, or the type when it returns only that. -1 when it
// doesn't have them.
@(private)
brackets_of_procedure :: proc(text: string, at: int) -> (inputs, results: int) {
	c := cursor_at(text, at + len("proc"))
	skip_blank(&c)
	if c.at < len(text) && text[c.at] == '"' {
		skip_one(&c) // proc "c" (
		skip_blank(&c)
	}
	if c.at == len(text) || text[c.at] != '(' {
		return -1, -1
	}
	inputs = c.at
	skip_one(&c)
	skip_blank(&c)
	if !strings.has_prefix(text[c.at:], "->") {
		return inputs, -1
	}
	c.at += 2
	skip_blank(&c)
	return inputs, c.at if c.at < len(text) else -1
}

// Where each argument of a call starts.
@(private = "file")
read_arguments :: proc(source: ^Source, opening: int) -> []int {
	arguments: [dynamic]int
	c := cursor_at(source.text, opening + 1)
	for {
		skip_blank(&c)
		if c.at == len(c.text) || c.text[c.at] == ')' {
			return arguments[:]
		}
		append(&arguments, c.at)
		skip_item(&c, false)
		if c.at == len(c.text) || c.text[c.at] != ',' {
			return arguments[:]
		}
		c.at += 1
	}
}

// What the $T in inputs stand for, going by the arguments.
@(private = "file")
parameters_of_call :: proc(
	l: ^Lookup,
	type: Thing,
	inputs: int,
	source: ^Source,
	opening: int,
	parameters: ^Parameter,
) -> ^Parameter {
	end := cursor_at(type.source.text, inputs)
	skip_one(&end)
	if strings.index_byte(end.text[inputs:end.at], '$') < 0 {
		return type.parameters
	}
	found := type.parameters
	arguments := read_arguments(source, opening)
	for field, i in read_fields(type.source, inputs) {
		if i >= len(arguments) {
			break
		}
		c := cursor_at(source.text, arguments[i])
		argument := expression(l, source, &c, parameters, 0)
		if argument.kind == .Unknown {
			continue
		}
		// $T: typeid is the type itself. For x: $T, it is the type of x.
		name := field.name
		if !field.is_poly {
			at := field.type_at
			if !strings.has_prefix(type.source.text[at:], "$") {
				continue
			}
			name = word_at(type.source.text, at + 1)
		}
		argument.kind = .Type
		found = new_clone(Parameter{name, argument, found})
	}
	return found
}

// ── What a place expects ────────────────────

// What should go at a place in the code, like the enum in mode = .Fast. brackets are
// those around it, the closest one last.
@(private)
expected_at :: proc(l: ^Lookup, source: ^Source, brackets: []Bracket, at: int) -> Thing {
	if len(brackets) == 0 || l.depth == MaxDepth {
		return {}
	}
	l.depth += 1
	defer l.depth -= 1

	text := source.text
	bracket := brackets[len(brackets) - 1]
	item := skip_blank_at(text, bracket.item)
	if item >= at {
		return expected_item(l, source, brackets)
	}

	before := skip_back(text, at)
	switch word_before(text, at) {
	case "case":
		return subject_of_switch(l, source, brackets)
	case "return":
		return result_at(l, source, brackets, 0)
	case "or_else":
		return value_before(l, source, before - len("or_else"))
	}
	if before < 2 {
		return {}
	}
	pair := text[before - 2:before]
	switch pair {
	case "==", "!=", "<=", ">=", "&~":
		return value_before(l, source, before - 2)
	case "..", ".=", ".<":
		return expected_item(l, source, brackets)
	}
	switch text[before - 1] {
	case '|', '&', '~', '+', '-', '<', '>':
		return value_before(l, source, before - 1)
	}
	// x = .A, and also x = .A if y else .B
	c := cursor_at(text, item)
	for c.at < before {
		if skip_one(&c) {
			continue
		}
		c.at += 1
		if text[c.at - 1] == '=' {
			if c.at < len(text) && text[c.at] == '=' {
				c.at += 1
				continue
			}
			return expected_after(l, source, brackets, item, c.at - 1)
		}
	}
	first := cursor_at(text, item)
	if next_word(&first) == "return" {
		return result_at(l, source, brackets, 0)
	}
	return expected_item(l, source, brackets)
}

// What goes after the = of one item: a: Type = here, a = here, name = here
@(private = "file")
expected_after :: proc(l: ^Lookup, source: ^Source, brackets: []Bracket, item, equals: int) -> Thing {
	text := source.text
	c := cursor_at(text, item)
	skip_item(&c, true)
	if c.at < equals && text[c.at] == ':' {
		if skip_blank_at(text, c.at + 1) == equals {
			return {} // a :=
		}
		return thing_at(source, c.at + 1, .Value, nil)
	}
	end := skip_back(text, equals)
	for end > item && strings.index_byte("+-*/%&|~<>", text[end - 1]) >= 0 {
		end -= 1
	}
	_, label := find_label(l, source, brackets, item)
	if label.kind != .Unknown {
		return label
	}
	return value_before(l, source, end)
}

// name = value, in a call or between the {} of a value. Finds the parameter or the field.
@(private)
find_label :: proc(l: ^Lookup, source: ^Source, brackets: []Bracket, at: int) -> (spot: Spot, thing: Thing) {
	bracket := brackets[len(brackets) - 1]
	if bracket.at < 0 {
		return {}, {}
	}
	name := word_at(source.text, at)
	if source.text[bracket.at] == '(' {
		type, inputs := inputs_of_callee(l, value_before(l, source, bracket.at))
		if inputs < 0 {
			return {}, {}
		}
		for field in read_fields(type.source, inputs) {
			if field.name == name {
				return {type.source, field.at}, thing_of_field(l, type, field)
			}
		}
		return {}, {}
	}
	if source.text[bracket.at] != '{' {
		return {}, {}
	}
	literal := type_of_braces(l, source, brackets)
	if name != "" {
		spot, thing = find_field(l, literal, name)
		if spot.source != nil {
			return spot, thing
		}
	}
	if name == "" || word_before(source.text, at) == "" {
		_, thing = parts_of(l, literal) // .Left = value
	}
	return {}, thing
}

// The enum in a bit_set.
@(private)
set_value :: proc(l: ^Lookup, thing: Thing) -> (value: Thing, is_set: bool) {
	type := resolve(l, thing)
	if !is_word_at(type, "bit_set") {
		return {}, false
	}
	_, value = parts_of(l, type)
	return value, true
}

// What goes in front of the = in [Enum]Type{.Name = value}.
@(private)
find_index :: proc(l: ^Lookup, source: ^Source, brackets: []Bracket) -> (value, key: Thing) {
	bracket := brackets[len(brackets) - 1]
	if bracket.at < 0 || source.text[bracket.at] != '{' {
		return {}, {}
	}
	key, value = parts_of(l, type_of_braces(l, source, brackets))
	return value, key
}

// What goes between two commas in a bracket, when nothing says more.
@(private = "file")
expected_item :: proc(l: ^Lookup, source: ^Source, brackets: []Bracket) -> Thing {
	text := source.text
	bracket := brackets[len(brackets) - 1]
	first := cursor_at(text, skip_blank_at(text, bracket.statement))
	switch next_word(&first) {
	case "case":
		return subject_of_switch(l, source, brackets)
	case "return":
		return result_at(l, source, brackets, bracket.items)
	}
	if bracket.at < 0 {
		return {}
	}
	switch text[bracket.at] {
	case '[':
		key, _ := parts_of(l, value_before(l, source, bracket.at))
		return key
	case '(':
		callee := value_before(l, source, bracket.at)
		if callee.kind == .Unknown {
			return expected_at(l, source, brackets[:len(brackets) - 1], bracket.at)
		}
		if callee.kind == .Type {
			callee.kind = .Value
			return callee
		}
		type, inputs := inputs_of_callee(l, callee)
		if inputs < 0 {
			return {}
		}
		type.parameters = parameters_of_call(l, type, inputs, source, bracket.at, nil)
		fields := read_fields(type.source, inputs)
		if len(fields) == 0 {
			return {}
		}
		last := fields[min(bracket.items, len(fields) - 1)]
		thing := thing_of_field(l, type, last)
		if strings.has_prefix(type.source.text[last.type_at:], "..") {
			thing.at += 2
		}
		return thing
	case '{':
		type := resolve(l, type_of_braces(l, source, brackets))
		if type.kind == .Unknown {
			return {}
		}
		if opening, has_fields := body_of(type); has_fields {
			fields := read_fields(type.source, opening)
			return thing_of_field(l, type, fields[bracket.items]) if bracket.items < len(fields) else {}
		}
		_, value := parts_of(l, type)
		return value
	}
	return {}
}

// The type that Type{...} or {...} makes. Unknown when these are the {} of a block.
@(private = "file")
type_of_braces :: proc(l: ^Lookup, source: ^Source, brackets: []Bracket) -> Thing {
	text := source.text
	opening := brackets[len(brackets) - 1].at
	end := opening
	for end > 0 && (text[end - 1] == ' ' || text[end - 1] == '\t') {
		end -= 1
	}
	if end == 0 {
		return {}
	}
	if is_end_of_value(text[end - 1]) {
		start := type_start(text, end)
		if start != end {
			word := word_at(text, start)
			in_front := skip_back(text, start)
			if word == "return" || word == "in" || word == "else" {
				return expected_at(l, source, brackets[:len(brackets) - 1], opening)
			}
			if in_front > 1 && text[in_front - 2:in_front] == "->" {
				return {} // the body of a procedure
			}
			c := Cursor {
				text        = text[:end],
				at          = start,
				no_literals = true,
			}
			thing := operand(l, source, &c, nil, 0)
			if thing.kind != .Type || c.at != end {
				return {}
			}
			thing.kind = .Value
			return thing
		}
	}
	if before := skip_back(text, opening); before > 0 && strings.index_byte("=,({[:?|&+-~", text[before - 1]) >= 0 {
		return expected_at(l, source, brackets[:len(brackets) - 1], opening)
	}
	return {}
}

// The value in switch value {, from inside those {}.
@(private = "file")
subject_of_switch :: proc(l: ^Lookup, source: ^Source, brackets: []Bracket) -> Thing {
	if len(brackets) < 2 {
		return {}
	}
	c := Cursor {
		text        = source.text,
		at          = brackets[len(brackets) - 2].statement,
		no_literals = true,
	}
	skip_blank(&c)
	for {
		look := c
		if look.at < len(look.text) && look.text[look.at] == '#' {
			look.at += 1
		}
		word := next_word(&look)
		if word != "partial" && word != "switch" {
			break
		}
		c = look
		skip_spaces(&c)
	}
	return expression(l, source, &c, nil, 0)
}

// The result of the procedure around a place.
@(private = "file")
result_at :: proc(l: ^Lookup, source: ^Source, brackets: []Bracket, position: int) -> Thing {
	#reverse for bracket in brackets {
		if bracket.word != "proc" {
			continue
		}
		_, results := brackets_of_procedure(source.text, bracket.word_at)
		if results < 0 {
			return {}
		}
		if source.text[results] != '(' {
			return thing_at(source, results, .Value, nil) if position == 0 else {}
		}
		fields := read_fields(source, results)
		return thing_of_field(l, {type = {source, 0}}, fields[position]) if position < len(fields) else {}
	}
	return {}
}

// The value that ends right before a place, like the one in front of ==
@(private)
value_before :: proc(l: ^Lookup, source: ^Source, at: int) -> Thing {
	end := skip_back(source.text, at)
	start := operand_start(source.text, end)
	if start == end {
		return {}
	}
	c := cursor_at(source.text[:end], start)
	thing := operand(l, source, &c, nil, 0)
	return thing if c.at == end else {}
}

@(private = "file")
is_builtin_type :: proc(name: string) -> bool {
	switch name {
	case "string", "cstring", "rune", "bool", "int", "uint", "uintptr", "rawptr", "typeid", "any", "byte":
		return true
	case "i8", "i16", "i32", "i64", "i128", "u8", "u16", "u32", "u64", "u128", "f16", "f32", "f64":
		return true
	}
	return false
}
