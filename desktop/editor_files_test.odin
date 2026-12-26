package main

import "../core/index"
import "../core/ui"
import "core:fmt"
import vmem "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"

// The editor with real files, and a second program that writes to them. No window: a frame here is
// only the part that looks after the files.

@(private = "file")
Desk :: struct {
	t:       ^testing.T,
	c:       ui.Context,
	e:       Editor,
	folder:  string,
	path:    string,
	started: time.Tick,
	arena:   vmem.Arena,
}

@(private = "file")
desk_open :: proc(t: ^testing.T, name, text: string) -> (^Desk, ^Document) {
	desk := new(Desk, context.temp_allocator)
	desk.t = t
	desk.started = time.tick_now()
	desk.folder = fmt.tprintf("/tmp/squeeze-files-%s-%d", name, posix.getpid())
	os.remove_all(desk.folder)
	os.make_directory(desk.folder)
	desk.path = strings.concatenate({desk.folder, "/file.txt"}, context.temp_allocator)
	write(desk, text)
	context.allocator = vmem.arena_allocator(&desk.arena)
	index.init(&desk.e.symbols.code_index, desk.folder, "")
	desk.e.watch = file_watch_start(proc() {  })
	desk.c.input.window_focused = true
	desk.e.documents = make([dynamic]^Document)
	desk.e.document = document_open(desk.path)
	append(&desk.e.documents, desk.e.document)
	frame(desk)
	return desk, desk.e.document
}

@(private = "file")
desk_close :: proc(desk: ^Desk) {
	index.destroy(&desk.e.symbols.code_index)
	for d in desk.e.documents {
		editor_forget_document(&desk.e, d)
	}
	vmem.arena_destroy(&desk.e.message_arena)
	vmem.arena_destroy(&desk.arena)
	os.remove_all(desk.folder)
}

@(private = "file")
frame :: proc(desk: ^Desk, keys: ..ui.Key_Press) {
	desk.c.input.time = time.duration_seconds(time.tick_since(desk.started))
	desk.c.input.keys = keys
	defer desk.c.input.keys = nil
	desk.c.wake_after = nil
	editor_update_files(&desk.c, &desk.e)
	editor_update_tabs(&desk.c, &desk.e)
}

// Only goes on when something wakes the app, as the real loop does. So this also notices when
// nothing would.
@(private = "file")
frames_for :: proc(desk: ^Desk, seconds: f64) {
	until := time.duration_seconds(time.tick_since(desk.started)) + seconds
	for {
		now := time.duration_seconds(time.tick_since(desk.started))
		if now >= until {
			return
		}
		wake_after, has_wake := desk.c.wake_after.?
		if (has_wake && now >= desk.c.input.time + wake_after) || desk.e.watch.has_news {
			frame(desk)
		}
		time.sleep(2 * time.Millisecond)
	}
}

// Until that is the text, which is soon, unless this computer has a lot to do.
@(private = "file")
wait_for_text :: proc(desk: ^Desk, expected: string, loc := #caller_location) {
	for _ in 0 ..< 500 {
		if string(desk.e.document.text[:]) == expected && !desk.e.document.disk.is_behind {
			return
		}
		frames_for(desk, 0.01)
	}
	expect_text(desk, expected, loc = loc)
}

@(private = "file")
wait_for_trouble :: proc(desk: ^Desk, trouble: Disk_Trouble, loc := #caller_location) {
	for i := 0; i < 500 && desk.e.document.disk.trouble != trouble; i += 1 {
		frames_for(desk, 0.01)
	}
	testing.expect_value(desk.t, desk.e.document.disk.trouble, trouble, loc = loc)
}

@(private = "file")
save :: proc(desk: ^Desk) {
	frame(desk, {key = .S, modifiers = {.Shortcut}})
}

@(private = "file")
write :: proc(desk: ^Desk, text: string) {
	testing.expect(desk.t, os.write_entire_file(desk.path, transmute([]u8)text) == nil)
}

@(private = "file")
expect_file :: proc(desk: ^Desk, expected: string, loc := #caller_location) {
	data, _ := os.read_entire_file(desk.path, context.temp_allocator)
	testing.expect_value(desk.t, string(data), expected, loc = loc)
}

@(private = "file")
expect_text :: proc(desk: ^Desk, expected: string, loc := #caller_location) {
	testing.expect_value(desk.t, string(desk.e.document.text[:]), expected, loc = loc)
}

@(private = "file")
type_at :: proc(d: ^Document, at: int, text: string) {
	document_move(d, at, false)
	document_insert(d, text, .Typing)
}

@(test)
saving_leaves_the_rest_as_it_was :: proc(t: ^testing.T) {
	desk, d := desk_open(t, "saving", "one\r\ntwo\r\n")
	defer desk_close(desk)
	path := strings.clone_to_cstring(desk.path, context.temp_allocator)

	// Nothing to save, nothing written.
	before := disk_stamp(desk.path)
	save(desk)
	testing.expect_value(t, disk_stamp(desk.path), before)

	// Line ends and permissions.
	posix.chmod(path, {.IRUSR, .IWUSR, .IXUSR, .IRGRP})
	type_at(d, 3, "!\n")
	testing.expect(t, document_is_unsaved(d))
	save(desk)
	testing.expect(t, !document_is_unsaved(d))
	expect_file(desk, "one!\r\n\r\ntwo\r\n")
	info: posix.stat_t
	posix.stat(path, &info)
	testing.expect_value(t, info.st_mode - posix.S_IFMT, posix.mode_t{.IRUSR, .IWUSR, .IXUSR, .IRGRP})
	files, _ := os.read_all_directory_by_path(desk.folder, context.temp_allocator)
	testing.expect_value(t, len(files), 1) // nothing left behind

	// A second name for the same file.
	other := fmt.ctprintf("%s/other", desk.folder)
	posix.link(path, other)
	type_at(d, 0, "zero ")
	save(desk)
	testing.expect_value(t, disk_stamp(string(other)), disk_stamp(desk.path))
	expect_file(desk, "zero one!\r\n\r\ntwo\r\n")

	// Undo goes back past a save, and what is there then is not what is on disk.
	document_undo(d)
	testing.expect(t, document_is_unsaved(d))
	document_redo(d)
	testing.expect(t, !document_is_unsaved(d))

	// Nobody but the owner's own programs may write to it, and we are not to be clever about it.
	if posix.getuid() != 0 {
		posix.chmod(path, {.IRUSR})
		type_at(d, 0, "x")
		save(desk)
		testing.expect(t, document_is_unsaved(d))
		expect_file(desk, "zero one!\r\n\r\ntwo\r\n")
	}
}

@(test)
saving_a_file_that_is_not_all_utf8 :: proc(t: ^testing.T) {
	desk, d := desk_open(t, "bytes", "caf\xe9 one\r\ntwo\n\xff\xfe three")
	defer desk_close(desk)
	vim := Vim {
		is_on = true,
	}
	for key in "gUUjiX\e" {
		vim_key(&vim, d, {character = key} if key != '\e' else {key = .Escape}, 10)
	}
	save(desk)
	// Both kinds of line ends, too.
	expect_file(desk, "CAF\xe9 ONE\r\nXtwo\n\xff\xfe three")
}

@(test)
saving_through_a_symbolic_link :: proc(t: ^testing.T) {
	desk, d := desk_open(t, "link", "one\n")
	defer desk_close(desk)
	real := fmt.ctprintf("%s/real", desk.folder)
	path := strings.clone_to_cstring(desk.path, context.temp_allocator)
	posix.rename(path, real)
	posix.symlink("real", path)
	frames_for(desk, 0.2) // it's the same file, but that's for the editor to find out
	type_at(d, 0, "zero ")
	save(desk)
	expect_file(desk, "zero one\n")
	info: posix.stat_t
	posix.lstat(path, &info)
	testing.expect(t, posix.S_ISLNK(info.st_mode))
}

@(test)
other_programs_write_while_typing :: proc(t: ^testing.T) {
	desk, d := desk_open(t, "outside", "one\ntwo\nthree\nfour\n")
	defer desk_close(desk)

	// Written over, with something here that isn't saved.
	type_at(d, 5, "XX")
	write(desk, "zero\none\ntwo\nthree\nFOUR\n")
	wait_for_text(desk, "zero\none\ntXXwo\nthree\nFOUR\n")
	testing.expect_value(t, d.caret, 12)
	testing.expect(t, document_is_unsaved(d))

	// Another file with the same name.
	new_file := strings.concatenate({desk.folder, "/new"}, context.temp_allocator)
	testing.expect(t, os.write_entire_file(new_file, "one\ntwo\nthree\nFOUR\n") == nil)
	os.rename(new_file, desk.path)
	wait_for_text(desk, "one\ntXXwo\nthree\nFOUR\n")

	// That one is watched now. This time the save comes right after the write.
	write(desk, "one\ntwo\nthree\nFOUR\nfive\n")
	save(desk)
	expect_file(desk, "one\ntwo\nthree\nFOUR\nfive\n") // not yet
	wait_for_text(desk, "one\ntXXwo\nthree\nFOUR\nfive\n")
	expect_file(desk, "one\ntXXwo\nthree\nFOUR\nfive\n")
	testing.expect(t, !document_is_unsaved(d))

	// Undo takes back what was typed here, and nothing else.
	document_undo(d)
	expect_text(desk, "one\ntwo\nthree\nFOUR\nfive\n")

	// Nothing happens when nothing changed, and nobody has to look again.
	frames_for(desk, 0.2)
	testing.expect(t, desk.c.wake_after == nil)
}

@(test)
other_programs_write_in_pieces :: proc(t: ^testing.T) {
	desk, d := desk_open(t, "pieces", "one\ntwo\nthree\nfour\nfive\n")
	defer desk_close(desk)
	type_at(d, 14, "XX")
	path := strings.clone_to_cstring(desk.path, context.temp_allocator)
	expected := "one\ntwo\nthree\nXXfour\nfive\n"

	// As cat > file does: it's empty for a while, and then it grows.
	fd := posix.open(path, {.WRONLY, .TRUNC})
	frames_for(desk, 0.25)
	expect_text(desk, expected)
	for piece in ([?]string{"zero\n", "one\nt", "wo\nthr", "ee\nfour\n", "five\n"}) {
		posix.write(fd, raw_data(piece), len(piece))
		frames_for(desk, 0.03)
		testing.expect(t, strings.contains(string(d.text[:]), "XXfour"))
	}
	posix.close(fd)
	wait_for_text(desk, "zero\none\ntwo\nthree\nXXfour\nfive\n")

	// Many times in a row.
	for i in 0 ..< 200 {
		write(desk, fmt.tprintf("zero\none\ntwo %d\nthree\nfour\nfive\n", i))
		if i % 8 == 0 {
			frames_for(desk, 0.003)
		}
	}
	wait_for_text(desk, "zero\none\ntwo 199\nthree\nXXfour\nfive\n")
	save(desk)
	expect_file(desk, "zero\none\ntwo 199\nthree\nXXfour\nfive\n")
}

@(test)
files_that_go_away :: proc(t: ^testing.T) {
	desk, d := desk_open(t, "gone", "one\ntwo\n")
	defer desk_close(desk)

	os.remove(desk.path)
	wait_for_trouble(desk, .Missing)
	expect_text(desk, "one\ntwo\n")
	testing.expect(t, document_is_unsaved(d))

	// It comes back, as with git checkout.
	write(desk, "one\nTWO\n")
	wait_for_text(desk, "one\nTWO\n")
	testing.expect(t, !document_is_unsaved(d))

	// And saving brings it back too.
	os.remove(desk.path)
	wait_for_trouble(desk, .Missing)
	save(desk)
	expect_file(desk, "one\nTWO\n")
	testing.expect(t, !document_is_unsaved(d))

	// What isn't text doesn't come in, and isn't written over.
	write(desk, "one\x00two")
	wait_for_trouble(desk, .Not_Text)
	expect_text(desk, "one\nTWO\n")
	type_at(d, 0, "x")
	save(desk)
	expect_file(desk, "one\x00two")
	write(desk, "one\n2\n")
	wait_for_text(desk, "xone\n2\n")
}

@(test)
both_change_the_same_line :: proc(t: ^testing.T) {
	desk, d := desk_open(t, "both", "one\ntwo\nthree\n")
	defer desk_close(desk)
	type_at(d, 7, " mine")
	write(desk, "one\ntwo theirs\nthree\n")
	both := "one\n" + ConflictStart + "\ntwo mine\n" + ConflictMiddle + "\ntwo theirs\n" + ConflictEnd + "\nthree\n"
	wait_for_text(desk, both)
	testing.expect_value(t, d.caret, len("one\n" + ConflictStart + "\ntwo mine"))
	type_at(d, d.caret, "!") // still in the same place

	// Saving waits for a pick.
	save(desk)
	expect_file(desk, "one\ntwo theirs\nthree\n")

	// They change their side again, and ours doesn't move.
	write(desk, "one\ntwo theirs again\nthree\n")
	both, _ = strings.replace(both, "mine", "mine!", 1, context.temp_allocator)
	both, _ = strings.replace(both, "theirs", "theirs again", 1, context.temp_allocator)
	wait_for_text(desk, both)

	for pick in Conflict_Pick {
		document_pick(d, document_conflicts(d)[0], pick)
		testing.expect_value(t, len(document_conflicts(d)), 0)
		switch pick {
		case .Ours:
			expect_text(desk, "one\ntwo mine!\nthree\n")
		case .Theirs:
			expect_text(desk, "one\ntwo theirs again\nthree\n")
			testing.expect(t, !document_is_unsaved(d))
		case .Both:
			expect_text(desk, "one\ntwo mine!\ntwo theirs again\nthree\n")
		}
		document_undo(d)
		testing.expect_value(t, len(document_conflicts(d)), 1)
	}

	// With a key, by where the caret is.
	document_move(d, d.lines[document_conflicts(d)[0].start + 1].start, false)
	testing.expect(t, document_pick_at_caret(d))
	save(desk)
	expect_file(desk, "one\ntwo mine!\nthree\n")
}

@(test)
quitting_with_something_unsaved :: proc(t: ^testing.T) {
	desk, d := desk_open(t, "quit", "one\n")
	defer desk_close(desk)
	testing.expect(t, editor_can_quit(&desk.e, 1))
	type_at(d, 0, "x")
	testing.expect(t, !editor_can_quit(&desk.e, 1))
	testing.expect(t, editor_can_quit(&desk.e, 2))
	testing.expect(t, !editor_can_quit(&desk.e, 60))
}

@(test)
tabs :: proc(t: ^testing.T) {
	desk, _ := desk_open(t, "tabs", "first\n")
	defer desk_close(desk)
	context.allocator = vmem.arena_allocator(&desk.arena)
	e := &desk.e
	expect_tabs :: proc(desk: ^Desk, expected: string, loc := #caller_location) {
		names := make([dynamic]string, context.temp_allocator)
		for d in desk.e.documents {
			append(&names, fmt.tprintf("[%s]" if d == desk.e.document else "%s", d.name))
		}
		testing.expect_value(desk.t, strings.join(names[:], " ", context.temp_allocator), expected, loc = loc)
	}
	open :: proc(desk: ^Desk, name: string) {
		path := strings.concatenate({desk.folder, "/", name}, context.temp_allocator)
		_ = os.write_entire_file(path, "text\n")
		editor_open_file(&desk.e, path)
	}
	open(desk, "b")
	open(desk, "c")
	expect_tabs(desk, "file.txt b [c]")

	// Around, with every kind of key.
	next := ui.Key_Press{.Right_Bracket, {.Shortcut, .Shift}, 0}
	previous := ui.Key_Press{.Left_Bracket, {.Shortcut, .Shift}, 0}
	frame(desk, next)
	expect_tabs(desk, "[file.txt] b c")
	frame(desk, previous, previous)
	expect_tabs(desk, "file.txt [b] c")
	frame(desk, {key = .Tab, modifiers = {.Control}})
	expect_tabs(desk, "file.txt b [c]")
	frame(desk, {key = .Tab, modifiers = {.Control, .Shift}})
	expect_tabs(desk, "file.txt [b] c")

	// A file that is open already isn't opened twice, and a new one comes next to this one.
	open(desk, "c")
	open(desk, "b")
	open(desk, "d")
	expect_tabs(desk, "file.txt b [d] c")

	// Closing goes back to where it was opened from.
	close := ui.Key_Press{.W, {.Shortcut}, 0}
	frame(desk, close)
	expect_tabs(desk, "file.txt [b] c")

	// Not saved: only the second time, and only for the same file.
	document_insert(e.document, "x", .Typing)
	frame(desk, close)
	frame(desk, next, close)
	frame(desk, close)
	expect_tabs(desk, "file.txt [b]")
	frame(desk, close)
	expect_tabs(desk, "[file.txt]")
	frame(desk, close)
	expect_tabs(desk, "")
	testing.expect(t, e.document == nil)
	frame(desk, close, next)
}
