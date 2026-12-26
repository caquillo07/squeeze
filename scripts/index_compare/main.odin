// Holds what core/index finds against what Odin's own parser finds, file by file:
//
//	odin run scripts/index_compare -o:speed -- ~/odin/core ~/odin/vendor
package main

import "../../core/index"
import "core:fmt"
import "core:mem/virtual"
import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:strings"
import "core:time"

Entry :: struct {
	name:       string,
	line:       int, // from 1
	kind:       index.Kind,
	visibility: index.Visibility,
}

Totals :: struct {
	files, bytes, lines, entries, imports:             int,
	not_parsed, missing, extra, other_kind, other_who: int,
	scan_time, parse_time:                             time.Duration,
}

main :: proc() {
	totals: Totals
	scan := index.Scan { 	// kept from file to file, unlike everything else
		declarations = make([dynamic]index.Declaration),
		names        = make([dynamic]u8),
		imports      = make([dynamic]index.Import),
	}
	arena: virtual.Arena
	context.allocator = virtual.arena_allocator(&arena)

	for folder in os.args[1:] {
		walker := os.walker_create(folder)
		for info in os.walker_walk(&walker) {
			if strings.has_suffix(info.name, ".odin") && info.type == .Regular {
				compare_file(&totals, &scan, strings.clone(info.fullpath, context.temp_allocator))
				free_all(context.temp_allocator)
				virtual.arena_free_all(&arena)
			}
		}
		os.walker_destroy(&walker)
	}

	fmt.printfln("%#v", totals)
}

compare_file :: proc(totals: ^Totals, scan: ^index.Scan, path: string) {
	data, read_error := os.read_entire_file(path, context.temp_allocator)
	if read_error != nil {
		return
	}
	text := string(data)

	start := time.tick_now()
	index.scan_file(scan, text)
	totals.scan_time += time.tick_since(start)

	start = time.tick_now()
	package_node := ast.Package {
		fullpath = path,
	}
	file := ast.File {
		pkg      = &package_node,
		src      = text,
		fullpath = path,
	}
	p := parser.default_parser()
	p.err = nil
	p.warn = nil
	ok := parser.parse_file(&p, &file)
	totals.parse_time += time.tick_since(start)
	if !ok || file.syntax_error_count > 0 {
		totals.not_parsed += 1
		return
	}

	totals.files += 1
	totals.bytes += len(text)
	totals.lines += strings.count(text, "\n")

	expected := make([dynamic]Entry, context.temp_allocator)
	who := index.Visibility.Public
	#partial switch parser.parse_file_tags(file, context.temp_allocator).private {
	case .Package:
		who = .Package
	case .File:
		who = .File
	}
	imports := 0
	collect(&expected, &imports, file.decls[:], .Public)
	for &entry in expected {
		// The compiler goes by the file only when the declaration doesn't say.
		entry.visibility = who if entry.visibility == .Public else entry.visibility
	}
	if imports != len(scan.imports) {
		fmt.printfln("%s: %d imports, found %d", path, imports, len(scan.imports))
	}
	totals.imports += imports
	totals.entries += len(expected)

	// Both are in the order of the file.
	i, j := 0, 0
	for i < len(expected) || j < len(scan.declarations) {
		want, got: Entry
		if i < len(expected) {
			want = expected[i]
		}
		if j < len(scan.declarations) {
			d := scan.declarations[j]
			got = {string(scan.names[d.name:][:d.name_size]), int(d.line) + 1, d.kind, d.visibility}
		}
		if want.name == got.name && want.line == got.line {
			if want.kind != got.kind {
				totals.other_kind += 1
				fmt.printfln("%s(%d) %s is a %v, found %v", path, want.line, want.name, want.kind, got.kind)
			}
			if want.visibility != got.visibility {
				totals.other_who += 1
				fmt.printfln("%s(%d) %s is %v, found %v", path, want.line, want.name, want.visibility, got.visibility)
			}
			i += 1
			j += 1
		} else if j == len(scan.declarations) || (i < len(expected) && want.line <= got.line) {
			totals.missing += 1
			fmt.printfln("%s(%d) %s is missing", path, want.line, want.name)
			i += 1
		} else {
			totals.extra += 1
			fmt.printfln("%s(%d) %s is not a declaration", path, got.line, got.name)
			j += 1
		}
	}
}

collect :: proc(entries: ^[dynamic]Entry, imports: ^int, statements: []^ast.Stmt, who: index.Visibility) {
	for statement in statements {
		collect_one(entries, imports, statement, who)
	}
}

collect_one :: proc(entries: ^[dynamic]Entry, imports: ^int, statement: ^ast.Stmt, who: index.Visibility) {
	if statement == nil {
		return
	}
	#partial switch s in statement.derived_stmt {
	case ^ast.Import_Decl:
		imports^ += 1
	case ^ast.When_Stmt:
		collect_one(entries, imports, s.body, who)
		collect_one(entries, imports, s.else_stmt, who)
	case ^ast.Block_Stmt:
		collect(entries, imports, s.stmts, who)
	case ^ast.Foreign_Block_Decl:
		collect_one(entries, imports, s.body, max(who, visibility_of(s.attributes[:])))
	case ^ast.Value_Decl:
		kind := index.Kind.Variable
		if !s.is_mutable {
			kind = .Constant
			if len(s.values) > 0 && s.type == nil {
				kind = kind_of(s.values[0])
			}
		}
		for name in s.names {
			ident, is_ident := name.derived_expr.(^ast.Ident)
			if is_ident && ident.name != "_" {
				entry := Entry {
					strings.clone(ident.name, context.temp_allocator),
					name.pos.line,
					kind,
					max(who, visibility_of(s.attributes[:])),
				}
				append(entries, entry)
			}
		}
	}
}

kind_of :: proc(value: ^ast.Expr) -> index.Kind {
	#partial switch v in value.derived_expr {
	case ^ast.Proc_Lit, ^ast.Proc_Group:
		return .Procedure
	case ^ast.Struct_Type, ^ast.Enum_Type, ^ast.Union_Type, ^ast.Bit_Set_Type, ^ast.Bit_Field_Type, ^ast.Distinct_Type:
		return .Type
	case ^ast.Proc_Type, ^ast.Array_Type, ^ast.Dynamic_Array_Type, ^ast.Map_Type, ^ast.Matrix_Type, ^ast.Helper_Type:
		return .Type
	case ^ast.Pointer_Type, ^ast.Multi_Pointer_Type:
		return .Type
	}
	return .Constant
}

visibility_of :: proc(attributes: []^ast.Attribute) -> index.Visibility {
	who := index.Visibility.Public
	for attribute in attributes {
		for element in attribute.elems {
			#partial switch e in element.derived_expr {
			case ^ast.Ident:
				if e.name == "private" {
					who = .Package
				}
			case ^ast.Field_Value:
				name, is_ident := e.field.derived_expr.(^ast.Ident)
				value, is_literal := e.value.derived_expr.(^ast.Basic_Lit)
				if is_ident && is_literal && name.name == "private" {
					who = .File if value.tok.text == `"file"` else .Package
				}
			}
		}
	}
	return who
}
