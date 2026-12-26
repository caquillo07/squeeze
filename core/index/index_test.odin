package index

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// What was found, one per line: name line kind, with - for package and -- for file private.
@(private = "file")
found_in :: proc(scan: ^Scan, text: string) -> string {
	scan_file(scan, text)
	builder := strings.builder_make(context.temp_allocator)
	for d, i in scan.declarations {
		letters := [Kind]string {
			.Procedure = "p",
			.Type      = "t",
			.Constant  = "c",
			.Variable  = "v",
		}
		private := [Visibility]string {
			.Public  = "",
			.Package = "-",
			.File    = "--",
		}
		name := string(scan.names[d.name:][:d.name_size])
		space := " " if i > 0 else ""
		fmt.sbprintf(&builder, "%s%s%d%s%s", space, name, d.line, letters[d.kind], private[d.visibility])
	}
	return strings.to_string(builder)
}

@(private = "file")
Scan_Case :: struct {
	text:     string,
	expected: string,
}

@(test)
scan_finds_declarations :: proc(t: ^testing.T) {
	cases := []Scan_Case {
		{"", ""},
		{"package a", ""},
		{"package a\n\nmain :: proc() {\n\tx := 1\n}\nB :: 2", "main2p B5c"},
		// Every kind.
		{
			"A :: struct {\n\tfield: int,\n}\nB :: enum {C, D}\nE :: distinct int\nF :: ^A\nG :: [3]int",
			"A0t B3t E4t F5t G6t",
		},
		{
			"A :: 1\nB : int : 2\nC := 3\nD : int = 4\nE: int\nF :: [2]int{1, 2}\nG : [2]int : {1, 2}",
			"A0c B1c C2v D3v E4v F5c G6c",
		},
		{
			"A :: proc(x: int) -> int\nB :: proc{c, d}\nC :: #force_inline proc() {}\nD :: #type proc()",
			"A0t B1p C2p D3t",
		},
		{"A :: proc() -> (x: int, err: Error)\nwhere\n\tT == int ||\n\tT == u8\n{\n\ty := 1\n}\nB :: 1", "A0p B7c"},
		{"A :: proc()\n{\n\tx := 1\n}\nB :: 1", "A0p B4c"},
		// Several at once, in both ways.
		{"a, b := 1, 2\nc,\nd: int\nX :: 1; Y :: 2", "a0v b0v c1v d2v X3c Y3c"},
		// Blocks that don't count.
		{
			"when ODIN_OS == .Linux {\n\tA :: 1\n} else when X {\n\tB :: 2\n} else {\n\tC :: 3\n}\nD :: 4",
			"A1c B3c C5c D7c",
		},
		{"when A {\n\twhen B {\n\t\tC :: 1\n\t}\n\tD :: 2\n}", "C2c D4c"},
		{
			"foreign import lib \"system:c\"\nforeign lib {\n\t@(link_name=\"x\")\n\ta :: proc(b: int) -> int ---\n\tc: int\n}\nd :: 1",
			"a3p c4v d6c",
		},
		{"foreign import lib {\n\t\"a.o\",\n\t\"b.o\",\n}\nA :: 1", "A4c"},
		// Private in all the ways.
		{
			"@(private)\nA :: 1\n@private B :: 2\n@(private=\"file\") C :: 3\n@(private=\"package\") D :: 4\nE :: 5",
			"A1c- B2c- C3c-- D4c- E5c",
		},
		{"#+private file\npackage a\nA :: 1", "A2c--"},
		{"#+private\npackage a\nA :: 1\n@(private=\"file\") B :: 1", "A2c- B3c--"},
		{
			"#+private file\n@(private=\"package\") A :: 1\nwhen X {\n\t@(private) B :: 1\n\tC :: 1\n}",
			"A1c- B3c- C4c--",
		},
		{"@(private, require_results)\nA :: proc() {}\n@(deprecated=\"is private\")\nB :: proc() {}", "A1p- B3p"},
		{
			"@(private=\"file\", default_calling_convention=\"c\")\nforeign x {\n\ta :: proc() ---\n}\nb :: 1",
			"a2p-- b4c",
		},
		// Brackets and declarations that aren't.
		{"/* A :: 1 /* B :: 2 */ C :: 3 */ D :: 4\n// E :: 5\nF :: 6", "D0c F2c"},
		{"A :: `\nB :: 1\n{{{`\nC :: \"}{\\\"{\"\nD :: '{'\nE :: '\\''\nF :: 1", "A0c C3c D4c E5c F6c"},
		{"A :: \"\"\"\nB :: 1 \" { \"\"\nC :: 1\"\"\"\nD :: 1", "A0c D3c"},
		{"#assert(size_of(A) == 8)\nA :: 1\nB :: #load(\"x\")\n_ :: B", "A1c B2c"},
		{"é :: 1\r\nB :: 2\r\n", "é0c B1c"},
	}
	scan: Scan
	defer scan_destroy(&scan)
	for c in cases {
		testing.expectf(
			t,
			found_in(&scan, c.text) == c.expected,
			"in\n%s\nfound %s\nexpected %s",
			c.text,
			found_in(&scan, c.text),
			c.expected,
		)
	}
}

// What can be there while somebody types. The rest of the file has to stay.
@(test)
scan_survives_broken_code :: proc(t: ^testing.T) {
	cases := []Scan_Case {
		{"A :: proc() {\n\tif x {\n}\n\nB :: proc() {}\nC :: 1", "A0p B4p C5c"},
		{"A :: proc(x: int\n\nB :: proc() {\n}\nC :: 1", "A0t B2p C4c"},
		{"A :: proc() {\n\tfoo(\n}\n\nB :: 1", "A0p B4c"},
		{"A :: \"no end\nB :: 1", "A0c B1c"},
		{"A :: 'x\nB :: 1", "A0c B1c"},
		{"}\n)\n]\nA :: 1", "A3c"},
		{"when X\n\nA :: 1\nB :: 2", "A2c B3c"},
		{"foreign\nA :: 1", "A1c"},
		{"@(private\nA :: 1\nB :: 2", "A1c- B2c"},
		{"@\nA :: 1", "A1c"},
		{"import\nA :: 1", "A1c"},
		{"import \"core:\nA :: 1", "A1c"},
		{"A ::", "A0c"},
		{"A :", "A0v"},
		{"A", ""},
		{"a, ", ""},
		{"$ % ^ & =\nA :: 1", "A1c"},
		{"/* no end\nA :: 1", ""},
	}
	scan: Scan
	defer scan_destroy(&scan)
	for c in cases {
		testing.expectf(
			t,
			found_in(&scan, c.text) == c.expected,
			"in\n%s\nfound %s\nexpected %s",
			c.text,
			found_in(&scan, c.text),
			c.expected,
		)
	}

	// Cut off anywhere, or with a byte missing: it must end, and stay inside the text.
	whole := #load("scan.odin", string)
	for size := 0; size < len(whole); size += 7 {
		scan_file(&scan, whole[:size])
	}
	text := make([]u8, len(whole) - 1)
	defer delete(text)
	for at := 0; at < len(text); at += 11 {
		copy(text, whole[:at])
		copy(text[at:], whole[at + 1:])
		scan_file(&scan, string(text))
	}
}

@(test)
scan_reads_imports_and_tags :: proc(t: ^testing.T) {
	scan: Scan
	defer scan_destroy(&scan)
	scan_file(
		&scan,
		"package a\nimport \"core:os\"\nimport sdl \"ext:odin-sdl3\"\nimport \"../core/ui\"\nimport \"core:mem/virtual\"",
	)
	testing.expect_value(t, len(scan.imports), 4)
	testing.expect_value(t, scan.imports[0], Import{"os", "core:os", 1})
	testing.expect_value(t, scan.imports[1], Import{"sdl", "ext:odin-sdl3", 2})
	testing.expect_value(t, scan.imports[2], Import{"ui", "../core/ui", 3})
	testing.expect_value(t, scan.imports[3], Import{"virtual", "core:mem/virtual", 4})

	Other :: "windows" when ODIN_OS != .Windows else "linux"
	here :: proc(tag: string) -> bool {
		scan: Scan
		defer scan_destroy(&scan)
		scan_file(&scan, strings.concatenate({tag, "\npackage a"}, context.temp_allocator))
		return scan.builds_here
	}
	testing.expect(t, here(""))
	testing.expect(t, here("#+build " + ODIN_OS_STRING))
	testing.expect(t, here("#+build " + ODIN_OS_STRING + ":default"))
	testing.expect(t, here("#+build " + Other + ", " + ODIN_OS_STRING + " " + ODIN_ARCH_STRING))
	testing.expect(t, here("#+build !" + Other))
	testing.expect(t, !here("#+build " + Other))
	testing.expect(t, !here("#+build !" + ODIN_OS_STRING))
	testing.expect(t, !here("#+build " + ODIN_OS_STRING + " riscv64"))
	testing.expect(t, !here("#+build " + ODIN_OS_STRING + "\n#+build " + Other))
	testing.expect(t, !here("#+build ignore"))
	testing.expect(t, !here("#+ignore"))
	testing.expect(t, file_name_is_for_here("file.odin"))
	testing.expect(t, file_name_is_for_here("windows.odin"))
	testing.expect(t, file_name_is_for_here("file_" + ODIN_OS_STRING + ".odin"))
	testing.expect(t, file_name_is_for_here("file_" + ODIN_OS_STRING + "_" + ODIN_ARCH_STRING + ".odin"))
	testing.expect(t, !file_name_is_for_here("file_" + Other + ".odin"))
	testing.expect(t, !file_name_is_for_here("file_" + ODIN_OS_STRING + "_riscv64.odin"))
}

// ── With files ──────────────────────────────

// A project with a package, and an Odin folder next to it.
@(private = "file")
test_folder :: proc(t: ^testing.T, name: string) -> (root, odin: string) {
	base, error := os.make_directory_temp(
		"",
		strings.concatenate({"index_", name, "_*"}, context.temp_allocator),
		context.temp_allocator,
	)
	testing.expect_value(t, error, nil)
	write_file(base, "odin/base/runtime/r.odin", "package runtime\nappend :: proc{a, b}")
	write_file(base, "odin/base/builtin/b.odin", "package builtin\nlen :: proc(x: $T) -> int ---")
	write_file(
		base,
		"odin/core/os/file.odin",
		"package os\nimport \"core:mem\"\nopen :: proc() {}\n@(private)\nhidden :: 1",
	)
	write_file(base, "odin/core/mem/mem.odin", "package mem\ncopy :: proc() {}")
	write_file(
		base,
		"root/main.odin",
		"package a\nimport \"core:os\"\nimport my \"ext:lib\"\nmain :: proc() {\n\tos.open()\n}",
	)
	write_file(base, "root/other.odin", "package a\n@(private=\"file\")\nhelper :: 1\nshared :: 2")
	write_file(
		base,
		"root/ext/lib/lib.odin",
		"package lib\nthing :: 1\nShape :: struct {size: Size}\nSize :: struct {\n\twidth: int}\nshape :: proc() -> Shape {}",
	)
	write_file(base, "root/.git/no.odin", "package no\nno :: 1")
	return strings.concatenate(
		{base, "/root"},
		context.temp_allocator,
	), strings.concatenate({base, "/odin"}, context.temp_allocator)
}

@(private = "file")
write_file :: proc(base, name, text: string) {
	path := strings.concatenate({base, "/", name}, context.temp_allocator)
	_ = os.make_directory_all(path[:strings.last_index_byte(path, '/')])
	_ = os.write_entire_file(path, transmute([]u8)text)
}

@(private = "file")
has :: proc(index: ^Index, name: string) -> bool {
	places, _ := search(index, name)
	return len(places) > 0 && places[0].name == name
}

@(test)
index_follows_the_disk :: proc(t: ^testing.T) {
	root, odin := test_folder(t, "disk")
	defer os.remove_all(root[:len(root) - len("/root")])
	index: Index
	init(&index, root, odin)
	defer destroy(&index)

	testing.expect(t, update(&index))
	testing.expect(t, has(&index, "main") && has(&index, "thing") && has(&index, "open") && has(&index, "helper"))
	testing.expect(t, !has(&index, "copy"), "only what the project itself imports")
	testing.expect(t, !has(&index, "hidden"), "private to another package")
	testing.expect(t, !has(&index, "no"), "hidden folder")
	testing.expect_value(t, index.last_pass.files_read, 6)

	testing.expect(t, !update(&index))
	testing.expect_value(t, index.last_pass.files_read, 0)

	// One changed, one new and one gone, and an import more.
	write_file(root, "main.odin", "package a\nimport \"core:mem\"\nmain2 :: proc() {}")
	write_file(root, "sub/new.odin", "package sub\nnew_one :: 1")
	_ = os.remove(strings.concatenate({root, "/other.odin"}, context.temp_allocator))
	testing.expect(t, update(&index))
	testing.expect_value(t, index.last_pass.files_read, 3)
	testing.expect(t, has(&index, "main2") && has(&index, "new_one") && has(&index, "copy"))
	testing.expect(t, !has(&index, "main") && !has(&index, "shared"))

	// A whole package gone.
	_ = os.remove_all(strings.concatenate({root, "/sub"}, context.temp_allocator))
	testing.expect(t, update(&index))
	testing.expect(t, !has(&index, "new_one"))
}

@(test)
index_prefers_the_editor :: proc(t: ^testing.T) {
	root, odin := test_folder(t, "editor")
	defer os.remove_all(root[:len(root) - len("/root")])
	index: Index
	init(&index, root, odin)
	defer destroy(&index)
	update(&index)

	path := strings.concatenate({root, "/other.odin"}, context.temp_allocator)
	set_text(&index, path, "package a\nimport \"core:mem\"\ntyped :: 1")
	testing.expect(t, has(&index, "typed") && !has(&index, "shared"))
	write_file(root, "other.odin", "package a\non_disk :: 1")
	update(&index)
	testing.expect(t, has(&index, "typed") && !has(&index, "on_disk"))
	testing.expect(t, has(&index, "copy"), "what it imports now")

	forget_text(&index, path)
	update(&index)
	testing.expect(t, !has(&index, "typed") && has(&index, "on_disk"))
}

@(test)
index_works_on_its_thread :: proc(t: ^testing.T) {
	root, odin := test_folder(t, "thread")
	defer os.remove_all(root[:len(root) - len("/root")])
	index: Index
	start(&index, root, odin, nil)
	path := strings.concatenate({root, "/main.odin"}, context.temp_allocator)
	for i in 0 ..< 200 {
		set_text(&index, path, fmt.tprintf("package a\nround_%d :: 1", i))
		testing.expect(t, has(&index, fmt.tprintf("round_%d", i)))
		refresh(&index)
	}
	for i := 0; i < 1000 && status(&index).is_working; i += 1 {
		time.sleep(time.Millisecond)
	}
	testing.expect(t, has(&index, "shared") && has(&index, "round_199"))
	stop(&index)
}

@(test)
search_puts_the_best_first :: proc(t: ^testing.T) {
	index: Index
	init(&index, "/nowhere/project", "")
	defer destroy(&index)
	set_text(
		&index,
		"/nowhere/project/a.odin",
		"package a\nreopen :: 1\nopen_file :: 1\nto_pen :: 1\no_p_e_n_ed :: 1\nOpen :: 1\nother :: 1",
	)
	set_text(&index, "/nowhere/library/b.odin", "package b\nopen :: 1\nopen_it :: 1")

	places, count := search(&index, "OPEN")
	testing.expect_value(t, count, 7)
	expected := []string{"Open", "open", "open_file", "open_it", "reopen", "o_p_e_n_ed", "to_pen"}
	for place, i in places {
		testing.expect_value(t, place.name, expected[i])
	}
	places, count = search(&index, "")
	testing.expect_value(t, count, 0)
}

// ‸ is the caret, and « where it should go. Without a « there is nothing to find.
@(private = "file")
expect_definitions :: proc(t: ^testing.T, cases: []string) {
	for marked, i in cases {
		caret := strings.index(marked, "‸")
		target := strings.index(marked, "«")
		if target >= 0 && target < caret {
			caret -= len("«")
		}
		text, _ := strings.remove_all(marked, "«", context.temp_allocator)
		text, _ = strings.remove_all(text, "‸", context.temp_allocator)

		index: Index
		init(&index, "/nowhere", "")
		defer destroy(&index)
		set_text(&index, "/nowhere/a.odin", text)
		found := find_definition(&index, "/nowhere/a.odin", text, caret)
		if target < 0 {
			testing.expectf(t, len(found.places) == 0, "case %d found %v", i, found.places)
			continue
		}
		line := strings.count(text[:target], "\n")
		testing.expectf(
			t,
			len(found.places) == 1 && found.places[0].line == line,
			"case %d found %v, expected line %d",
			i,
			found.places,
			line,
		)
	}
}
@(test)
definition_of_a_local_name :: proc(t: ^testing.T) {
	cases := []string {
		"f :: proc(«a: int) {\n\tx := ‸a\n}",
		"f :: proc(a: int) -> («b: int) {\n\t‸b = 1\n}",
		"f :: proc(x, «a: int) {\n\tx := a‸\n}",
		"f :: proc() {\n\ta := 1\n\t{\n\t\t«a := 2\n\t\tx := ‸a\n\t}\n}",
		"f :: proc() {\n\t«a := 1\n\t{\n\t\ta := 2\n\t}\n\tx := ‸a\n}",
		"f :: proc() {\n\tx, «a := 1, 2\n\tx = ‸a\n}",
		"f :: proc(a: int) {\n\tfor «a in b {\n\t\tx := ‸a\n\t}\n}",
		"f :: proc(«a: int) {\n\tfor a in b {\n\t}\n\tx := ‸a\n}",
		"f :: proc() {\n\tfor &x, «a in b {\n\t\tx := ‸a\n\t}\n}",
		"f :: proc() {\n\tif «a := g(); a {\n\t} else {\n\t\tx := ‸a\n\t}\n}",
		"f :: proc() {\n\tif c do return\n\t«a := 1\n\tfor x in b {}\n\ty := ‸a\n}",
		"f :: proc() {\n\tswitch «a in b {\n\tcase int:\n\t\tx := ‸a\n\t}\n}",
		"f :: proc($«T: typeid) -> ‸T {}",
		"f :: proc(x: []$«T) -> ‸T {}",
		"«a :: 1\nf :: proc() {\n\tx := b[a:c]\n\ty := b ? a : c\n\tswitch x {\n\tcase a:\n\t}\n\tz := ‸a\n}",
		"«a :: 1\nf :: proc() {\n\tS :: struct {\n\t\ta: int,\n\t}\n\tx := ‸a\n}",
		"«a :: 1\ng :: proc(a: int) {\n}\nf :: proc() {\n\tx := ‸a // a :=\n}",
		"f :: proc() {\n\tx := v.‸a\n}",
		"f :: proc() {\n\tx := .‸a\n}",
		"f :: proc() {\n\tx := g().‸a\n}",
		"f :: proc() {\n\tx := ‸a\n}",
	}
	expect_definitions(t, cases)
}

// Fields, enum values and the names in front of a =, which take the type of something.
@(test)
definition_by_type :: proc(t: ^testing.T) {
	Types :: `
Mode :: enum {Slow, Fast}
Flags :: bit_set[Mode]
Error :: union {Mode, string}
Size :: struct {width, height: int}
Shape :: struct {size: Size, mode: Mode, flags: Flags, inner: ^Shape, all: []Shape, by_name: map[string]Size}
Box :: struct($T: typeid) {value: T}
Color :: distinct [4]u8
Pixel :: struct {
	color: Color,
	place: [2]int,
}
Child :: struct {using base: Size, own: int}
get :: proc(count: int, mode: Mode = .Slow) -> (shape: Shape, ok: bool) {return}
new :: proc($T: typeid) -> ^T {return nil}
same :: proc{get}
f :: proc(s: Shape, p: ^Shape, m: Mode) -> Mode {
	`
	// The text after Types, and how the line starts that it should go to. "" when the name can't
	// be found.
	Case :: struct {
		text, line: string,
	}
	cases := []Case {
		// Fields, by way of a value.
		{"s.‸size", "Shape ::"},
		{"s.size.‸width", "Size ::"},
		{"p.inner.size.‸width", "Size ::"},
		{"p^.‸size", "Shape ::"},
		{"(&s).‸size", "Shape ::"},
		{"s.all[0].‸size", "Shape ::"},
		{"s.all[1:][0].size.‸width", "Size ::"},
		{"s.by_name[\"a(\"].‸width", "Size ::"},
		{"x := s.size\n\tx.‸width", "Size ::"},
		{"x := &s.size // x.y\n\tx.‸width", "Size ::"},
		{"x: Shape = {}\n\tx.‸size", "Shape ::"},
		{"x := Size{}\n\tx.‸width", "Size ::"},
		{"x := []Size{{}}\n\tx[0].‸width", "Size ::"},
		{"x, y := get(1)\n\tx.‸size", "Shape ::"},
		{"_, x := 1, s\n\tx.‸size", "Shape ::"},
		{"x := get(1) or_return\n\tx.‸size", "Shape ::"},
		{"same(1).‸size", "Shape ::"},
		{"(cast(^Shape)p).‸size", "Shape ::"},
		{"p.(Shape).‸size", "Shape ::"},
		{"x := s.size if true else {}\n\tx.‸width", "Size ::"},
		{"x := s\n\t{\n\t\tx := x.size\n\t\tx.‸width", "Size ::"},
		{"for x in s.all {\n\t\tx.‸size", "Shape ::"},
		{"for x, i in s.all {\n\t\ti.‸size", ""},
		{"for k, v in s.by_name {\n\t\tv.‸width", "Size ::"},
		{"e: Error\n\tswitch v in e {\n\tcase string:\n\tcase Size:\n\t\tv.‸width", "Size ::"},
		{"c: Child\n\tc.‸width", "Size ::"},
		{"c: Child\n\tc.‸own", "Child ::"},
		// The parts that come with a type. Nobody declared these.
		{"c: Color\n\tc.‸a", "Color ::"},
		{"c: Color\n\tc.rgb.‸r", "Color ::"},
		{"c: Color\n\tc.‸xg", ""},
		{"c: ^Pixel\n\tc.color.‸a", "Color ::"},
		{"c: ^Pixel\n\tc.place.‸x", "\tplace: [2]int"},
		{"s.by_name.‸allocator", "Shape ::"},
		{"s.all.‸x", ""},
		// With a type for a parameter.
		{"new(Shape).‸size", "Shape ::"},
		{"b: Box(Size)\n\tb.value.‸width", "Size ::"},
		{"b: Box(Box(Size))\n\tb.value.value.‸width", "Size ::"},
		// Enum values, by where they go.
		{"m == .‸Fast", "Mode ::"},
		{".‸Fast == m", "Mode ::"},
		{"s.mode = .‸Fast", "Mode ::"},
		{"x: Mode = .‸Fast", "Mode ::"},
		{"s.mode = .Slow if true else .‸Fast", "Mode ::"},
		{"return .‸Fast", "Mode ::"},
		{"Mode.‸Fast", "Mode ::"},
		{"get(1, .‸Fast)", "Mode ::"},
		{"get(1, mode = .‸Fast)", "Mode ::"},
		{"switch m {\n\tcase .Slow, .‸Fast:", "Mode ::"},
		{"#partial switch x := m; x {\n\tcase .Slow:\n\tcase .‸Fast:", "Mode ::"},
		{".‸Fast in s.flags", "Mode ::"},
		{"s.flags += {.Slow, .‸Fast}", "Mode ::"},
		{"x := Shape{mode = .‸Fast}", "Mode ::"},
		{"x := Shape{{1, 2}, .‸Fast}", "Mode ::"},
		{"x := [Mode]int{.‸Fast = 1}", "Mode ::"},
		{"e: Error = .‸Fast", "Mode ::"},
		{"x := .‸Fast", ""},
		{"m == .‸Nope", ""},
		// The names of fields and parameters.
		{"x := Size{‸width = 1}", "Size ::"},
		{"x := Shape {\n\t\tsize = {\n\t\t\t‸width = 1,", "Size ::"},
		{"width := 1\n\tx := Size{‸width = width}", "Size ::"},
		{"get(1, ‸mode = .Fast)", "get ::"},
		{"for x in s.all {\n\t\t‸m = .Fast", "f ::"},
		// Not finished, and in circles.
		{"s.size.‸", ""},
		{"s.all[.‸width", ""},
		{"x := x.size\n\tx.‸size", ""},
		{"a := b\n\tb := a\n\tb.‸size", ""},
	}
	index: Index
	init(&index, "/nowhere", "")
	defer destroy(&index)
	for c in cases {
		text := strings.concatenate({Types, c.text}, context.temp_allocator)
		caret := strings.index(text, "‸")
		text, _ = strings.remove_all(text, "‸", context.temp_allocator)
		set_text(&index, "/nowhere/a.odin", text)
		found := find_definition(&index, "/nowhere/a.odin", text, caret)
		line := ""
		if len(found.places) == 1 {
			lines := strings.split_lines(text, context.temp_allocator)
			line = lines[found.places[0].line]
		}
		is_right := strings.has_prefix(line, c.line) && (c.line != "" || len(found.places) == 0)
		testing.expectf(t, is_right, "%q found %q", c.text, line)
	}
}

@(test)
definition_in_a_package :: proc(t: ^testing.T) {
	root, odin := test_folder(t, "definition")
	defer os.remove_all(root[:len(root) - len("/root")])
	index: Index
	init(&index, root, odin)
	defer destroy(&index)
	update(&index)

	expect :: proc(t: ^testing.T, index: ^Index, root, text, expected: string, loc := #caller_location) {
		whole := strings.concatenate(
			{"package a\nimport \"core:os\"\nimport my \"ext:lib\"\nx := ", text},
			context.temp_allocator,
		)
		path := strings.concatenate({root, "/new.odin"}, context.temp_allocator)
		found := find_definition(index, path, whole, len(whole))
		if expected == "" {
			testing.expect_value(t, len(found.places), 0, loc = loc)
			return
		}
		if !testing.expect_value(t, len(found.places), 1, loc = loc) {
			return
		}
		place := found.places[0]
		base := root[:len(root) - len("root")]
		where_ := fmt.tprintf("%s/%s:%d", place.folder[len(base):], place.file, place.line)
		testing.expect_value(t, where_, expected, loc = loc)
	}
	expect(t, &index, root, "os.open", "odin/core/os/file.odin:2")
	expect(t, &index, root, "os.hidden", "")
	expect(t, &index, root, "my.thing", "root/ext/lib/lib.odin:1")
	expect(t, &index, root, "my.shape().size.width", "root/ext/lib/lib.odin:4")
	expect(t, &index, root, "shared", "root/other.odin:3")
	expect(t, &index, root, "helper", "") // private to its file
	expect(t, &index, root, "os", "root/new.odin:1") // the import
	expect(t, &index, root, "append", "odin/base/runtime/r.odin:1")
	expect(t, &index, root, "len", "odin/base/builtin/b.odin:1")
	expect(t, &index, root, "1", "")
	expect(t, &index, root, "", "")
}
