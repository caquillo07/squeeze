package main

import "../core/ui"
import vmem "core:mem/virtual"
import "core:strings"
import "core:testing"

// Vim's keys without a window. What each case has to come to was taken from Vim 9.1, given the
// same keys on the same text.

@(private = "file")
Vim_Case :: struct {
	keys:   string,
	before: string, // `|` is where the caret is
	after:  string,
}

@(private = "file")
VimCases := [?]Vim_Case {
	// motions
	{"w", "|foo.bar baz", "foo|.bar baz"},
	{"3w", "|foo.bar baz", "foo.bar |baz"},
	{"W", "|foo.bar baz", "foo.bar |baz"},
	{"e", "|foo bar", "fo|o bar"},
	{"ge", "foo |bar", "fo|o bar"},
	{"b", "foo ba|r", "foo |bar"},
	{"w", "fo|o\n\nbar", "foo\n|\nbar"},
	{"0", "\tfo|o", "|\tfoo"},
	{"^", "\tfo|o", "\t|foo"},
	{"$", "|foo\nbar", "fo|o\nbar"},
	{"2$", "|foo\nbar", "foo\nba|r"},
	{"j", "abc|def\nab\nabcdef", "abcdef\na|b\nabcdef"},
	{"jj", "abc|def\nab\nabcdef", "abcdef\nab\nabc|def"},
	{"$jj", "|a\nabcdef\nabc", "a\nabcdef\nab|c"},
	{"j", "\t|x\nabcdef", "\tx\nabcd|ef"},
	{"G", "|a\nb\n\tc", "a\nb\n\t|c"},
	{"2G", "|a\n  b\nc", "a\n  |b\nc"},
	{"gg", "a\n|b", "|a\nb"},
	{"}", "|a\nb\n\nc", "a\nb\n|\nc"},
	{"{", "a\n\nb\n|c", "a\n|\nb\nc"},
	{"%", "|if (a[1]) {", "if (a[1]|) {"},
	{"%", "f(a, (b)|)", "f|(a, (b))"},
	{"fa", "|banana", "b|anana"},
	{"2fa", "|banana", "ban|ana"},
	{"ta;", "|banana", "ba|nana"},
	{"fa,", "ban|ana", "ban|ana"},
	{"Fb", "bana|na", "|banana"},
	{"*", "|foo food foo", "foo food |foo"},
	{"#", "foo food |foo", "|foo food foo"},
	{"/fo\n", "|a foo", "a |foo"},
	{"/fo\nn", "|a foo fo", "a foo |fo"},
	{"?a\n", "a b |c", "|a b c"},
	{"/zz\n", "|a", "|a"},
	{"l", "a|b\nc", "a|b\nc"},
	{"3l", "|ab\nc", "a|b\nc"},
	// operators
	{"dw", "a |foo bar", "a |bar"},
	{"dw", "a |foo\nbar", "a| \nbar"},
	{"d2w", "|a b c", "|c"},
	{"2d2w", "|a b c d e", "|e"},
	{"de", "a |foo bar", "a | bar"},
	{"db", "foo ba|r", "foo |r"},
	{"dd", "a\n|b\nc", "a\n|c"},
	{"dd", "a\n|b", "|a"},
	{"3dd", "|a\nb\nc\nd", "|d"},
	{"dj", "|a\nb\nc", "|c"},
	{"dk", "a\n|b\nc", "|c"},
	{"dG", "a\n|b\nc", "|a"},
	{"d}", "|a\nb\n\nc", "|\nc"},
	{"d}", "a|b\nc\n\nd", "|a\n\nd"},
	{"d$", "fo|o bar\nx", "f|o\nx"},
	{"D", "fo|o bar\nx", "f|o\nx"},
	{"df,", "f(|a, b)", "f(| b)"},
	{"dt,", "f(|a, b)", "f(|, b)"},
	{"d%", "f|(a, b) c", "f| c"},
	{"x", "|abc", "|bc"},
	{"9x", "a|bc\nd", "|a\nd"},
	{"X", "ab|c", "a|c"},
	{"x", "|", "|"},
	{"d/c\n", "a |b c", "a |c"},
	{"cwx\e", "a |foo bar", "a |x bar"},
	{"cwx\e", "a|  foo", "a|xfoo"},
	{"ccx\e", "\t|foo\nbar", "\t|x\nbar"},
	{"cc\e", "\t|foo\nbar", "|\nbar"},
	{"Cx\e", "fo|o bar", "fo|x"},
	{"sx\e", "|foo", "|xoo"},
	{"Sx\e", "  f|oo", "  |x"},
	{"cjx\e", "\ta|a\nb\nc", "\t|x\nc"},
	{"yyp", "|a\nb", "a\n|a\nb"},
	{"yyP", "a\n|b", "a\n|b\nb"},
	{"yw$p", "|foo bar", "foo barfoo| "},
	{"ylp", "|ab", "a|ab"},
	{"yl3p", "|ab", "aaa|ab"},
	{"yy2p", "|a\nb", "a\n|a\na\nb"},
	{"ddp", "|a\nb", "b\n|a"},
	{"ddp", "a\n|b", "a\n|b"},
	{"xp", "|ab", "b|a"},
	{"yjGp", "|a\nb\nc", "a\nb\nc\n|a\nb"},
	{">>", "|a\nb", "\t|a\nb"},
	{"2>>", "|a\nb", "\t|a\n\tb"},
	{"<<", "\t\ta|b", "\t|ab"},
	{">}", "|a\nb\n\nc", "\t|a\n\tb\n\nc"},
	{"guw", "|FOO BAR", "|foo BAR"},
	{"gUiw", "a f|oo b", "a |FOO b"},
	{"g~~", "|Foo", "|fOO"},
	{"~", "|foo", "F|oo"},
	{"3~", "|foo", "FO|O"},
	{"rx", "|foo", "|xoo"},
	{"2rx", "|foo", "x|xo"},
	{"4rx", "|foo", "|foo"},
	{"r\n", "a|bc", "a\n|c"},
	// text objects
	{"diw", "a fo|o b", "a | b"},
	{"daw", "a fo|o b", "a |b"},
	{"daw", "a fo|o", "|a"},
	{"diW", "a f.o|o b", "a | b"},
	{"di(", "f(a, |b)", "f(|)"},
	{"da(", "f(a, |b)", "|f"},
	{"dib", "|f(a)", "f(|)"},
	{"di(", "f(a(|b))", "f(a(|))"},
	{"d2i(", "f(a(|b))", "f(|)"},
	{"di{", "x {\n\ta\n\t|b\n}", "x {\n|}"},
	{"ci{x\e", "x {\n\ta\n\t|b\n}", "x {\n\t|x\n}"},
	{"di\"", "x := \"a|b c\"", "x := \"|\""},
	{"da\"", "x := \"a|b c\" + y", "x := |+ y"},
	{"di\"", "|x := \"ab\"", "x := \"|\""},
	{"dip", "a\n\nb\n|c\n\nd", "a\n\n|\nd"},
	{"dap", "a\n\nb\n|c\n\nd", "a\n\n|d"},
	{"di[", "a[|1]", "a[|]"},
	{"di<", "<|a>", "<|>"},
	{"ci(x\e", "f(|)", "f(|x)"},
	// insert
	{"ix\e", "a|b", "a|xb"},
	{"ax\e", "a|b", "ab|x"},
	{"Ix\e", "\ta|b", "\t|xab"},
	{"Ax\e", "|ab", "ab|x"},
	{"ox\e", "\t|a\nb", "\ta\n\t|x\nb"},
	{"Ox\e", "\t|a\nb", "\t|x\n\ta\nb"},
	{"o\e", "\t|a\nb", "\ta\n|\nb"},
	{"o\nx\e", "\t|a", "\ta\n\n\t|x"},
	{"3ix\e", "|a", "xx|xa"},
	{"2ox\e", "|a\nb", "a\nx\n|x\nb"},
	{"ifoo bar\x17x\e", "|", "foo |x"},
	// visual
	{"vld", "a|bcd", "a|d"},
	{"vd", "a|bcd", "a|cd"},
	{"v$d", "a|b\nc", "a|c"},
	{"vjd", "a|b\ncd", "|a"},
	{"vhd", "ab|cd", "a|d"},
	{"Vd", "a\n|b\nc", "a\n|c"},
	{"Vjd", "|a\nb\nc", "|c"},
	{"viwd", "a f|oo b", "a | b"},
	{"viwcx\e", "a f|oo b", "a |x b"},
	{"vi(d", "f(a, |b)", "f(|)"},
	{"vi(a(d", "f(a, |b)", "|f"},
	{"vipd", "|a\nb\n\nc", "|\nc"},
	{"vly$p", "|abc", "abca|b"},
	{"v2lU", "|abcd", "|ABCd"},
	{"v2l~", "|aBcd", "|AbCd"},
	{"V>", "|a\nb", "\t|a\nb"},
	{"V2>", "|a\nb", "\t\t|a\nb"},
	{"vlrx", "|abc", "|xxc"},
	{"vjJ", "|a\nb", "a| b"},
	{"vlod", "a|bcd", "a|d"},
	{"yiwwviwp", "|foo bar", "foo fo|o"},
	{"yyjVp", "|a\nb", "a\n|a"},
	{"ylVp", "|ab\nc", "|a\nc"},
	{"yyjvp", "|a\nbcd", "a\n\n|a\ncd"},
	// dot, undo and macros
	{"dw.", "|a b c", "|c"},
	{"dw2.", "|a b c d", "|d"},
	{"x3.", "|abcdef", "|ef"},
	{"cwx\ew.", "|a b c", "x |x c"},
	{"ax\ej.", "|a\nb", "ax\nb|x"},
	{"A;\ej.", "|a\nb", "a;\nb|;"},
	{"ox\e.", "|a", "a\nx\n|x"},
	{"dd.", "|a\nb\nc", "|c"},
	{">>.", "|a", "\t\t|a"},
	{"vld.", "|abcdef", "|ef"},
	{"ci(x\ej.", "f(|a)\ng(b)", "f(x)\ng(|x)"},
	{"dfa.", "|banana", "|na"},
	{"3ix\e.", "|a", "xxxx|xxa"},
	{"dwu", "a |b c", "a |b c"},
	{"dwu\x12", "a |b c", "a |c"},
	{"ione two\eu", "|a", "|a"},
	{"cwone two\eu", "|a b", "|a b"},
	{"oone\ntwo\eu", "|a", "|a"},
	{"xxu", "|abc", "|bc"},
	{"xx2u", "|abc", "|abc"},
	{"Au\euu\x12", "|a", "a|u"},
	{"ddpu", "|a\nb", "|b"},
	{"qaA;\ejq2@a", "|a\nb\nc\nd", "a;\nb;\nc;\n|d"},
	{"qaxjq@a@@", "|ab\nab\nab", "b\nb\n|b"},
	{"qaxq5@a", "|abc", "|"},
	{"qaxjq@au", "|ab\nab\nab", "b\n|ab\nab"},
	// registers
	{"\"adw\"bdw\"aP", "|a b c", "a| c"},
	{"\"ayyj\"Ayyjp", "|a\nb\nc", "a\nb\nc\n|a\nb"},
	{"yiww\"_diwP", "|a b", "a|a "},
	{"yiwwdiw\"0P", "|a b", "a|a "},
	// lines
	{"J", "|a\n\tb", "a| b"},
	{"3J", "|a\nb\nc", "a b| c"},
	{"J", "f(|a\n)", "f(a|)"},
	{"J", "|a \nb", "a |b"},
}

@(private = "file")
Vim_Editor :: struct {
	vim: Vim,
	d:   ^Document,
}

@(private = "file")
vim_editor_with :: proc(text: string) -> ^Vim_Editor {
	e := new(Vim_Editor)
	e.vim.is_on = true
	e.d = document_new("/tmp/test.odin")
	caret := strings.index_byte(text, '|')
	document_load(e.d, transmute([]u8)strings.concatenate({text[:caret], text[caret + 1:]}, context.temp_allocator))
	document_move(e.d, caret, false)
	return e
}

@(private = "file")
vim_editor_close :: proc(e: ^Vim_Editor) {
	document_close(e.d)
	// The app has one Vim for as long as it runs, so only a test gives its memory back.
	for &register in e.vim.registers {
		vmem.arena_destroy(&register.text.arena)
	}
	vmem.arena_destroy(&e.vim.change.typed.arena)
	vmem.arena_destroy(&e.vim.search_text.arena)
	free(e)
}

// As the editor does it: Vim first, and what it leaves alone goes to the text.
@(private = "file")
press :: proc(e: ^Vim_Editor, key: ui.Key, modifiers: bit_set[ui.Key_Modifier] = {}) {
	key_press := ui.Key_Press {
		key       = key,
		modifiers = modifiers,
	}
	if !vim_key(&e.vim, e.d, key_press, 10) {
		document_key(e.d, key_press, 10)
	}
}

@(private = "file")
type :: proc(e: ^Vim_Editor, keys: string) {
	for character in keys {
		switch character {
		case '\e':
			press(e, .Escape)
		case '\n':
			press(e, .Enter)
		case '\x12':
			press(e, .R, {.Control})
		case '\x17':
			press(e, .W, {.Control})
		case:
			if !vim_key(&e.vim, e.d, {character = character}, 10) {
				document_key(e.d, {character = character}, 10)
			}
		}
	}
}

@(private = "file")
expect_text :: proc(t: ^testing.T, e: ^Vim_Editor, expected: string, message := "", loc := #caller_location) {
	text := string(e.d.text[:])
	with_caret := strings.concatenate({text[:e.d.caret], "|", text[e.d.caret:]}, context.temp_allocator)
	testing.expectf(t, with_caret == expected, "%s: expected %q, got %q", message, expected, with_caret, loc = loc)
}

@(test)
keys_do_what_they_do_in_vim :: proc(t: ^testing.T) {
	for test_case in VimCases {
		e := vim_editor_with(test_case.before)
		defer vim_editor_close(e)
		loaded := strings.clone(string(e.d.text[:]), context.temp_allocator)
		type(e, test_case.keys)
		expect_text(t, e, test_case.after, test_case.keys)
		for e.d.edits_done > 0 {
			document_undo(e.d)
		}
		testing.expect_value(t, string(e.d.text[:]), loaded)
	}
}

@(test)
vim_is_off_until_turned_on :: proc(t: ^testing.T) {
	e := vim_editor_with("|one")
	defer vim_editor_close(e)
	e.vim.is_on = false
	type(e, "dw:x")
	expect_text(t, e, "dw:x|one")
	press(e, .Escape)
	type(e, "i")
	expect_text(t, e, "dw:xi|one")
}

@(test)
shortcuts_work_in_every_vim_mode :: proc(t: ^testing.T) {
	e := vim_editor_with("|one two")
	defer vim_editor_close(e)
	for keys in ([]string{"", "i", "\ev"}) {
		type(e, keys)
		press(e, .A, {.Shortcut})
		start, end := document_selection(e.d)
		testing.expect_value(t, start, 0)
		testing.expect_value(t, end, 7)
	}
}

@(test)
a_mouse_selection_is_visual_mode :: proc(t: ^testing.T) {
	e := vim_editor_with("|one two")
	defer vim_editor_close(e)
	// What dragging over "one" leaves behind.
	document_move(e.d, 0, false)
	document_move(e.d, 3, true)
	vim_settle(&e.vim, e.d)
	testing.expect_value(t, vim_mode_name(&e.vim, e.d), "VISUAL")
	type(e, "d")
	expect_text(t, e, "| two")
	testing.expect_value(t, vim_mode_name(&e.vim, e.d), "NORMAL")
}

@(test)
runaway_vim_commands_end :: proc(t: ^testing.T) {
	// A macro that calls itself, and counts nobody means.
	for keys in ([]string{"qaix\e@aq@a", "99999999999999999999x", "9999999ix\e", "9999999p"}) {
		e := vim_editor_with("|one two\nthree")
		defer vim_editor_close(e)
		type(e, "yy")
		type(e, keys)
		testing.expect(t, len(e.d.text) <= MaxFileBytes)
	}
}

@(test)
vim_goes_to_other_tabs :: proc(t: ^testing.T) {
	e := vim_editor_with("|one two")
	defer vim_editor_close(e)
	Try :: struct {
		keys:      string,
		wants_tab: int,
	}
	// The last one goes by number in Vim, and does nothing here.
	for try in ([]Try{{"gt", 1}, {"gT", -1}, {"2gT", -2}, {"2gt", 0}}) {
		e.vim.wants_tab = 0
		type(e, try.keys)
		testing.expect_value(t, e.vim.wants_tab, try.wants_tab)
	}
}
