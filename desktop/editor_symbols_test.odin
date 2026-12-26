package main

import "../core/index"
import "../core/ui"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

// The whole editor without its window: keys in, and then where the caret is.

@(private = "file")
frame :: proc(app: ^App_State, keys: ..ui.Key_Press) {
	@(static) time_now := 0.0
	time_now += 1.0 / 60
	ui.begin(&app.ui, {keys = keys, window_focused = true, time = time_now}, {1200, 700}, 1, 1.0 / 60)
	editor_screen(&app.ui, &app.editor)
	ui.end(&app.ui)
}

@(private = "file")
type :: proc(app: ^App_State, text: string) {
	for character in text {
		frame(app, {character = character})
	}
}

@(private = "file")
expect_caret :: proc(t: ^testing.T, app: ^App_State, file, line: string, loc := #caller_location) {
	d := app.editor.document
	if !testing.expect(t, d != nil, loc = loc) {
		return
	}
	testing.expect_value(t, d.name, file, loc = loc)
	testing.expect_value(t, document_line_text(d, document_line_at(d, d.caret)), line, loc = loc)
}

@(test)
going_to_symbols :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator // the app never frees its own
	folder, error := os.make_directory_temp("", "symbols_*", context.allocator)
	testing.expect_value(t, error, nil)
	defer os.remove_all(folder)
	a := strings.concatenate({folder, "/a.odin"})
	b := strings.concatenate({folder, "/b.odin"})
	_ = os.write_entire_file(a, "package a\n\nmain :: proc() {\n\thelper()\n}\n")
	_ = os.write_entire_file(b, "package a\n\nhelper :: proc() {\n}\n")

	app := new(App_State)
	app_init(app, folder)
	defer app_close(app)
	for i := 0; i < 2000 && index.status(&app.editor.symbols.code_index).is_working; i += 1 {
		time.sleep(time.Millisecond)
	}
	shortcut :: bit_set[ui.Key_Modifier]{.Shortcut}

	// By name.
	frame(app)
	frame(app, {key = .O, modifiers = shortcut})
	type(app, "mai")
	frame(app, {key = .Enter})
	frame(app)
	expect_caret(t, app, "a.odin", "main :: proc() {")

	// The name under the caret, in the other file.
	frame(app, {key = .Down}, {key = .Right})
	frame(app, {key = .B, modifiers = shortcut})
	expect_caret(t, app, "b.odin", "helper :: proc() {")

	// What was just typed can be found, and moves what is below it. None of it is on disk.
	frame(app)
	type(app, "typed :: 1")
	frame(app, {key = .Enter})
	frame(app, {key = .O, modifiers = shortcut})
	type(app, "typed")
	frame(app, {key = .Enter})
	frame(app)
	expect_caret(t, app, "b.odin", "typed :: 1")
	frame(app, {key = .O, modifiers = shortcut})
	type(app, "main")
	frame(app, {key = .Enter})
	frame(app)
	frame(app, {key = .Down}, {key = .Right})
	frame(app, {key = .B, modifiers = shortcut})
	expect_caret(t, app, "b.odin", "helper :: proc() {")

	// Nowhere to go: it stays, and says so. Escape gives the keyboard back.
	frame(app)
	frame(app, {key = .Up})
	frame(app, {key = .End})
	frame(app, {key = .B, modifiers = shortcut})
	expect_caret(t, app, "b.odin", "typed :: 1")
	frame(app, {key = .O, modifiers = shortcut})
	type(app, "nothing like this")
	frame(app, {key = .Enter})
	testing.expect_value(t, app.editor.symbols.panel, Symbols_Panel.Search)
	frame(app, {key = .Escape})
	frame(app)
	testing.expect_value(t, app.editor.symbols.panel, Symbols_Panel.Closed)
	testing.expect_value(t, app.ui.focus, ui.id(EditorText))
}
