package main

import "../core/ui"
import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

@(private = "file")
Folder :: struct {
	path:   string,
	search: Text_Search,
}

@(private = "file")
folder_open :: proc(t: ^testing.T, with_git: bool) -> ^Folder {
	f := new(Folder)
	error: os.Error
	f.path, error = os.make_directory_temp("", "search_*", context.allocator)
	testing.expect_value(t, error, nil)
	if with_git {
		command := []string{"git", "init", "-q", f.path}
		state, _, _, _ := os.process_exec({command = command}, context.allocator)
		testing.expect(t, state.success)
	}
	text_search_init(&f.search, f.path, proc() {  })
	return f
}

@(private = "file")
folder_close :: proc(f: ^Folder) {
	text_search_stop(&f.search)
	os.remove_all(f.path)
}

@(private = "file")
folder_write :: proc(f: ^Folder, path, text: string) {
	full := strings.concatenate({f.path, "/", path})
	os.make_directory_all(full[:strings.last_index_byte(full, '/')])
	_ = os.write_entire_file(full, text)
}

@(private = "file")
is_answered :: proc(s: ^Text_Search) -> bool {
	sync.guard(&s.lock)
	return s.is_done && s.answer == s.request
}

// Waits for the whole answer, and returns "path:line path:line".
@(private = "file")
search_for :: proc(f: ^Folder, text: string) -> string {
	s := &f.search
	text_search_for(s, text)
	for i := 0; i < 5000 && !is_answered(s); i += 1 {
		time.sleep(time.Millisecond)
	}
	sync.guard(&s.lock)
	b := strings.builder_make()
	for match in s.matches {
		fmt.sbprintf(&b, "%s%s:%d", "" if strings.builder_len(b) == 0 else " ", match.path, match.line + 1)
	}
	return strings.to_string(b)
}

@(test)
searching_a_folder :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	for with_git in ([]bool{true, false}) {
		f := folder_open(t, with_git)
		defer folder_close(f)
		folder_write(f, "a.txt", "one\ntwo Words\r\n\twords and words\n")
		folder_write(f, "sub/deep/b.txt", "no newline at the end: words")
		folder_write(f, "binary", "words\x00words")
		folder_write(f, "empty", "")
		folder_write(f, ".hidden/c.txt", "words")
		folder_write(f, "in_editor.txt", "words on disk")
		os.symlink("a.txt", strings.concatenate({f.path, "/link"}))
		text_search_open(&f.search, {{"in_editor.txt", "in memory\nwords"}})

		// Git also knows about hidden files, and the order is up to the file system without it.
		found := strings.split(search_for(f, "words"), " ")
		expected := []string{"a.txt:2", "a.txt:3", "sub/deep/b.txt:1", "in_editor.txt:2", ".hidden/c.txt:1"}
		testing.expect_value(t, len(found), 5 if with_git else 4)
		for place in expected[:len(found)] {
			testing.expectf(t, contains(found, place), "%s is not in %v", place, found)
		}
		testing.expect_value(t, search_for(f, "Words"), "a.txt:2")
		testing.expect_value(t, search_for(f, "on disk"), "")
		testing.expect_value(t, search_for(f, "nothing like it"), "")
		testing.expect_value(t, search_for(f, ""), "")

		// The next time it knows about new files, and no longer about closed ones.
		text_search_close(&f.search)
		folder_write(f, "new.txt", "a new one")
		text_search_open(&f.search, nil)
		testing.expect_value(t, search_for(f, "a new one"), "new.txt:1")
		testing.expect_value(t, search_for(f, "on disk"), "in_editor.txt:1")
	}

	contains :: proc(list: []string, text: string) -> bool {
		for item in list {
			if item == text {
				return true
			}
		}
		return false
	}
}

@(test)
searching_leaves_out_what_git_ignores :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	f := folder_open(t, with_git = true)
	defer folder_close(f)
	folder_write(f, ".gitignore", "build/\n")
	folder_write(f, "build/out.txt", "words")
	folder_write(f, "in.txt", "words")
	text_search_open(&f.search, nil)
	testing.expect_value(t, search_for(f, "words"), "in.txt:1")
}

@(test)
long_lines_and_many_of_them :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	f := folder_open(t, with_git = false)
	defer folder_close(f)
	folder_write(f, "long", strings.concatenate({strings.repeat("é", 500), "\tneedle ", strings.repeat("ü", 500)}))
	folder_write(f, "many", strings.repeat("hay\n", MaxTextMatches + 1))
	text_search_open(&f.search, nil)
	testing.expect_value(t, search_for(f, "needle"), "long:1")
	{
		sync.guard(&f.search.lock)
		match := f.search.matches[0]
		testing.expect_value(t, match.preview[match.low:match.high], "needle")
		testing.expect(t, strings.has_prefix(match.preview, "…é"))
		testing.expect(t, len(match.preview) < 300)
	}
	search_for(f, "hay")
	testing.expect_value(t, len(f.search.matches), MaxTextMatches)
	testing.expect(t, f.search.is_cut)
	search_for(f, "needle")
	testing.expect(t, !f.search.is_cut)
}

// Somebody types fast, and opens and closes it all the time.
@(test)
only_the_last_search_counts :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	f := folder_open(t, with_git = false)
	defer folder_close(f)
	for i in 0 ..< 50 {
		folder_write(f, fmt.tprintf("%d", i), fmt.tprintf("some text\nnumber %d.\n", i))
	}
	for i in 0 ..< 100 {
		text_search_open(&f.search, {{"7", "some text of my own"}})
		for text in ([]string{"s", "so", "some"}) {
			text_search_for(&f.search, text)
			time.sleep(time.Duration(rand.int_max(200)) * time.Microsecond)
		}
		if i % 2 == 0 {
			testing.expect_value(t, search_for(f, "number 42."), "42:2")
		}
		text_search_close(&f.search)
		testing.expect_value(t, len(f.search.matches), 0)
	}
}

@(test)
finding_text_agrees_with_looking_everywhere :: proc(t: ^testing.T) {
	slow_find :: proc(needle, text: string, from: int) -> int {
		is_small := strings.to_lower(needle, context.temp_allocator) == needle
		for at in from ..= len(text) - len(needle) {
			part := text[at:][:len(needle)]
			if part == needle || (is_small && strings.to_lower(part, context.temp_allocator) == needle) {
				return at
			}
		}
		return -1
	}
	letters := "aAbB@`_\n"
	for _ in 0 ..< 20_000 {
		text: [120]u8
		for &b in text {
			b = letters[rand.int_max(len(letters))]
		}
		size := rand.int_max(len(text) + 1)
		needle_size := 1 + rand.int_max(3 if rand.int_max(2) == 0 else 50)
		from := rand.int_max(size + 1)
		needle := string(text[len(text) - needle_size:]) // which can also be in the text
		n := needle_make(needle)
		found := needle_find(&n, text[:size], from)
		expected := slow_find(needle, string(text[:size]), from)
		if !testing.expect_value(t, found, expected) {
			return
		}
		free_all(context.temp_allocator)
	}
}

@(private = "file")
frame :: proc(app: ^App_State, keys: ..ui.Key_Press) {
	@(static) time_now := 0.0
	time_now += 1.0 / 60
	ui.begin(&app.ui, {keys = keys, window_focused = true, time = time_now}, {1200, 700}, 1, 1.0 / 60)
	editor_screen(&app.ui, &app.editor)
	ui.end(&app.ui)
}

@(test)
from_a_search_to_the_line :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator // the app never frees its own
	f := folder_open(t, with_git = true) // which has them in order
	defer folder_close(f)
	folder_write(f, "a", "one\ntwo\nthree\nseven\n")
	folder_write(f, "b", "more than seven\n")
	app := new(App_State)
	app_init(app, f.path)
	defer app_close(app)
	e := &app.editor
	search :: ui.Key_Press{.F, {.Shortcut, .Shift}, 0}
	press_enter :: proc(t: ^testing.T, app: ^App_State, file, line: string, loc := #caller_location) {
		frame(app, {key = .Enter}) // before there is an answer
		for i := 0; i < 5000 && app.editor.panel != .Closed; i += 1 {
			time.sleep(time.Millisecond)
			frame(app)
		}
		d := app.editor.document
		testing.expect_value(t, d.name, file, loc = loc)
		testing.expect_value(
			t,
			string(d.text[d.caret:document_line_end(d, document_line_at(d, d.caret))]),
			line,
			loc = loc,
		)
	}

	frame(app)
	frame(app, search)
	frame(app)
	for character in "hre" {
		frame(app, {character = character})
	}
	press_enter(t, app, "a", "hree")

	// What isn't saved is found where it is in the editor.
	d := e.document
	document_replace(d, 0, 0, "new\n", .Other)
	frame(app, search)
	frame(app)
	press_enter(t, app, "a", "hree")
	testing.expect_value(t, document_line_at(d, d.caret), 3)

	// The selection is what it looks for. The next time the same row is still selected, and Down
	// goes to the one after it.
	document_move(d, len(d.text) - 6, false)
	document_move(d, len(d.text) - 1, true)
	frame(app, search)
	frame(app)
	testing.expect_value(t, string(e.search.panel.query.text[:]), "seven")
	press_enter(t, app, "a", "seven")
	frame(app, search)
	for i := 0; i < 5000 && !is_answered(&e.search.text); i += 1 {
		time.sleep(time.Millisecond)
		frame(app)
	}
	frame(app, {key = .Down})
	press_enter(t, app, "b", "seven")

	frame(app, search)
	frame(app, {key = .Escape})
	frame(app)
	testing.expect_value(t, e.panel, Editor_Panel.Closed)
	testing.expect_value(t, app.ui.focus, ui.id(EditorText))
}
