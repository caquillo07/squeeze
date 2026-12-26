package main

import "../core/index"
import "../core/ui"
import "core:fmt"
import vmem "core:mem/virtual"
import "core:strings"

// Keeps the open files and the disk together: saves, and takes in what other programs write.
//
// There is no question whether to keep the text in memory or the one on disk, because both
// started from the same one. The document remembers that text (disk.text). When the file
// changes, the difference goes into the open text like any edit (editor_merge.odin), next to
// what was typed and not saved yet. Then the new text on disk is the one both started from.
//
// So the text always has everything that is on disk, and saving can't throw away what another
// program wrote.

Document_Disk :: struct {
	text:         [dynamic]u8, // in the file when it was last read or written, with \n line ends
	stamp:        File_Stamp, // of that file
	is_crlf:      bool,
	trouble:      Disk_Trouble,
	wants_save:   bool, // as soon as it has caught up with the file

	// There is a newer version than stamp, and it's not in the text yet.
	is_behind:    bool,
	behind_since: f64, // Input.time
	newest:       File_Stamp,
	newest_since: f64, // Input.time

	// The file that is being watched, or the folder when there is no file.
	watched:      Watched,
	watched_file: File_Stamp,
	is_watched:   bool,
}

// Why disk.text is not what is there now. The document keeps its text.
Disk_Trouble :: enum {
	None,
	Missing, // deleted, or moved away
	Empty, // which it also is while a program works on what to put in it
	Not_Text, // too large, binary, or not readable any more
}

// Reads a file once nothing has happened to it for this long. Programs write in pieces, and half
// a file is not what anybody meant.
QuietSeconds :: 0.1
// Longer than this it doesn't wait.
PatienceSeconds :: 2.0
// How long a second click or key still means "yes, really".
ConfirmSeconds :: 5.0

// ── Every frame ─────────────────────────────

// Call it first thing: it takes the key that saves, and may change the text.
editor_update_files :: proc(c: ^ui.Context, e: ^Editor) {
	for press in c.input.keys {
		if press.key == .S && .Shortcut in press.modifiers && e.document != nil {
			e.document.disk.wants_save = true
		}
	}

	// The watch hears about a change right away. When it can't, on some network disks, coming
	// back to the window is the moment to look.
	came_back := c.input.window_focused && !e.was_focused
	e.was_focused = c.input.window_focused
	if came_back {
		index.refresh(&e.symbols.code_index)
	}
	look := file_watch_has_news(e.watch) || came_back

	for &d in e.documents {
		if look || !d.disk.is_watched || d.disk.is_behind || d.disk.wants_save {
			document_look_at_disk(e.watch, d, c.input.time)
		}
		if d.disk.is_behind {
			if d.problem != "" {
				// There was nothing to show, so there is nothing to lose.
				path := strings.clone(d.path, context.temp_allocator)
				is_on_screen := d == e.document
				editor_forget_document(e, d)
				d = document_open(path)
				if is_on_screen {
					e.document = d
				}
				document_look_at_disk(e.watch, d, c.input.time)
				symbols_index_document(&e.symbols, d)
				continue
			}
			document_catch_up(c, e, d)
		}
		if d.disk.wants_save && !d.disk.is_behind {
			d.disk.wants_save = false
			document_save(c, e, d)
		}
	}
}

// Closes it, without a question.
editor_forget_document :: proc(e: ^Editor, d: ^Document) {
	symbols_forget_document(&e.symbols, d)
	if d.disk.is_watched && d.disk.watched != NotWatched {
		system_unwatch(e.watch.queue, d.disk.watched)
	}
	document_close(d)
}

// Something in it is only in memory.
document_is_unsaved :: proc(d: ^Document) -> bool {
	return d.is_changed || d.disk.trouble == .Missing || d.disk.trouble == .Empty
}

// The app wants to end. Returns false the first time when something would get lost.
editor_can_quit :: proc(e: ^Editor, now: f64) -> bool {
	unsaved := 0
	name := ""
	for d in e.documents {
		if document_is_unsaved(d) {
			unsaved += 1
			name = d.name
		}
	}
	if unsaved == 0 || now < e.quit_until {
		return true
	}
	e.quit_until = now + ConfirmSeconds
	if unsaved == 1 {
		editor_say(e, now, fmt.tprintf("%s is not saved. Quit again to lose the changes", name))
	} else {
		editor_say(e, now, fmt.tprintf("%d files are not saved. Quit again to lose the changes", unsaved))
	}
	return false
}

// In the status bar, for a few seconds.
editor_say :: proc(e: ^Editor, now: f64, text: string) {
	vmem.arena_free_all(&e.message_arena)
	e.message = strings.clone(text, vmem.arena_allocator(&e.message_arena))
	e.message_until = now + ConfirmSeconds
}

// ── From disk to the text ───────────────────

// Finds out whether there is a newer version, and watches the right file.
@(private = "file")
document_look_at_disk :: proc(w: ^File_Watch, d: ^Document, now: f64) {
	disk := &d.disk
	newest := disk_stamp(d.path)
	is_same_file := newest.device == disk.watched_file.device && newest.inode == disk.watched_file.inode
	if !disk.is_watched || !is_same_file {
		if disk.is_watched && disk.watched != NotWatched {
			system_unwatch(w.queue, disk.watched)
		}
		folder := d.path[:max(strings.last_index_byte(d.path, '/'), 1)]
		disk.watched = system_watch(w.queue, d.path if newest != {} else folder)
		disk.watched_file = newest
		disk.is_watched = true
		newest = disk_stamp(d.path) // it can have changed before the watch was there
	}

	if newest == disk.stamp {
		disk.is_behind = false
	} else if !disk.is_behind {
		disk.is_behind = true
		disk.behind_since, disk.newest_since = now, now
	} else if newest != disk.newest {
		disk.newest_since = now
	}
	disk.newest = newest
}

// Takes in the newest version, or asks for another frame when it's too early for that.
@(private = "file")
document_catch_up :: proc(c: ^ui.Context, e: ^Editor, d: ^Document) {
	disk := &d.disk
	now := c.input.time
	patience := disk.behind_since + PatienceSeconds - now
	if quiet_in := disk.newest_since + QuietSeconds - now; quiet_in > 0 && patience > 0 {
		ui.request_frame(c, quiet_in)
		return
	}
	data, stamp, error := disk_read(d.path)
	if error == .Changed {
		ui.request_frame(c, QuietSeconds) // somebody is writing right now
		return
	}

	text: string
	is_crlf: bool
	trouble := Disk_Trouble.None
	#partial switch error {
	case .None:
		problem: string
		text, is_crlf, problem = text_of_file(data)
		if problem != "" {
			trouble = .Not_Text
		} else if text == "" && len(disk.text) > 0 {
			trouble = .Empty
		}
	case .Missing:
		trouble = .Missing
	case:
		trouble = .Not_Text
	}
	looks_unfinished := trouble == .Empty
	if trouble == .None {
		// The start of what was there, or a last line that is cut off.
		old := string(disk.text[:])
		looks_unfinished = len(text) < len(old) && strings.has_prefix(old, text)
		looks_unfinished ||= strings.has_suffix(old, "\n") && !strings.has_suffix(text, "\n")
	}
	if looks_unfinished && patience > 0 {
		ui.request_frame(c, patience)
		return
	}

	disk.stamp, disk.newest = stamp, stamp
	disk.is_behind = false
	disk.trouble = trouble
	switch trouble {
	case .None:
		document_take_disk_text(c, e, d, text)
		if strings.contains_rune(text, '\n') {
			disk.is_crlf = is_crlf
		}
	case .Missing:
		editor_say(e, now, fmt.tprintf("%s was deleted on disk. Saving puts it back", d.name))
	case .Empty:
		editor_say(e, now, fmt.tprintf("%s is empty on disk. Saving puts the text back", d.name))
	case .Not_Text:
		editor_say(e, now, fmt.tprintf("%s is not a text file on disk any more", d.name))
	}
	ui.request_frame(c) // for what is above the text
}

@(private = "file")
document_take_disk_text :: proc(c: ^ui.Context, e: ^Editor, d: ^Document, text: string) {
	changes, conflicts := merge_texts(string(d.disk.text[:]), string(d.text[:]), text)

	// The line with the caret stays where it is on the screen. When it's not on the screen, the
	// first line that is.
	view := &d.view
	at := d.caret
	top := f32(document_line_at(d, at) * LineHeight)
	if top < view.scroll.offset || top + LineHeight > view.scroll.offset + view.height {
		at = d.lines[clamp(int(view.scroll.offset / LineHeight), 0, len(d.lines) - 1)].start
	}
	line := document_line_at(d, at)
	#reverse for change in changes {
		at = place_after(at, change)
	}
	is_typing_here := e.vim.insert_caret == d.caret

	document_take_changes(d, changes)
	document_set_disk_text(d, text)
	d.has_conflicts ||= conflicts > 0

	view.scroll.offset += f32((document_line_at(d, at) - line) * LineHeight)
	if d == e.document && is_typing_here {
		e.vim.insert_caret = d.caret // it wasn't the mouse that moved it
	}
	if len(changes) > 0 {
		symbols_index_document(&e.symbols, d)
	}
	if conflicts > 0 {
		message := fmt.tprintf("%s changed on disk where you changed it too. Both versions are here", d.name)
		editor_say(e, c.input.time, message)
	} else if len(changes) > 0 {
		editor_say(e, c.input.time, fmt.tprintf("%s changed on disk", d.name))
	}
}

@(private = "file")
document_set_disk_text :: proc(d: ^Document, text: string) {
	if len(text) > cap(d.disk.text) {
		reserve(&d.disk.text, len(text) + len(text) / 2) // the arena keeps the old memory
	}
	clear(&d.disk.text)
	append(&d.disk.text, text)
	document_compare_with_disk(d)
}

// ── From the text to disk ───────────────────

@(private = "file")
document_save :: proc(c: ^ui.Context, e: ^Editor, d: ^Document) {
	disk := &d.disk
	now := c.input.time
	if d.problem != "" || !document_is_unsaved(d) {
		return
	}
	if disk.trouble == .Not_Text {
		message := fmt.tprintf("Not saved: %s is not a text file on disk any more", d.name)
		editor_say(e, now, message)
		return
	}
	if conflicts := document_conflicts(d); len(conflicts) > 0 {
		document_move(d, d.lines[conflicts[0].start].start, false)
		d.view.show_caret = true
		editor_say(e, now, "Not saved: pick one of the two versions first")
		return
	}

	text := string(d.text[:])
	written := text
	if disk.is_crlf {
		written, _ = strings.replace_all(text, "\n", "\r\n", context.temp_allocator)
	}
	stamp, error := disk_write(d.path, written, disk.stamp)
	#partial switch error {
	case .None:
	case .Changed:
		// Just now. Take that in first, and then save.
		disk.wants_save = true
		ui.request_frame(c)
		return
	case .Read_Only:
		editor_say(e, now, fmt.tprintf("Not saved: %s is read-only", d.name))
		return
	case:
		editor_say(e, now, fmt.tprintf("Not saved: the folder of %s can't be written to, or the disk is full", d.name))
		return
	}
	disk.stamp, disk.newest = stamp, stamp
	disk.trouble = .None
	document_set_disk_text(d, text)
	document_look_at_disk(e.watch, d, now) // it's another file now
	ui.request_frame(c)
}

// ── Two versions of the same lines ──────────

// The conflicts that are still in the text. Costs a look at every line, but only in a document
// that has had one.
document_conflicts :: proc(d: ^Document) -> []Conflict {
	if !d.has_conflicts {
		return nil
	}
	found := make([dynamic]Conflict, context.temp_allocator)
	search: Conflict_Search
	for line in 0 ..< len(d.lines) {
		if conflict, is_end := conflict_line(&search, line, document_line_text(d, line)); is_end {
			append(&found, conflict)
		}
	}
	return found[:]
}

Conflict_Pick :: enum {
	Ours,
	Theirs,
	Both,
}

// Takes out the lines around a conflict, and the version that wasn't picked. Undo brings them
// back.
document_pick :: proc(d: ^Document, conflict: Conflict, pick: Conflict_Pick) {
	low, high := d.lines[conflict.start].start, document_next_line_start(d, conflict.end)
	ours := string(d.text[d.lines[conflict.start + 1].start:d.lines[conflict.middle].start])
	theirs := string(d.text[d.lines[conflict.middle + 1].start:d.lines[conflict.end].start])
	text: string
	switch pick {
	case .Ours:
		text = strings.clone(ours, context.temp_allocator)
	case .Theirs:
		text = strings.clone(theirs, context.temp_allocator)
	case .Both:
		text = strings.concatenate({ours, theirs}, context.temp_allocator)
	}
	document_replace(d, low, high, text, .Other)
	document_move(d, low, false)
}

// The version that the caret is in, for picking it with a key. On the line between the two it's
// both of them.
document_pick_at_caret :: proc(d: ^Document) -> bool {
	line := document_line_at(d, d.caret)
	for conflict in document_conflicts(d) {
		if line < conflict.start || line > conflict.end {
			continue
		}
		pick := Conflict_Pick.Both
		if line < conflict.middle {
			pick = .Ours
		} else if line > conflict.middle {
			pick = .Theirs
		}
		document_pick(d, conflict, pick)
		return true
	}
	return false
}
