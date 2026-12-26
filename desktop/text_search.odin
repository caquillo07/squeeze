package main

import "../core/index"
import "base:intrinsics"
import "base:runtime"
import "core:bytes"
import vmem "core:mem/virtual"
import "core:os"
import "core:simd"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"

// Finds the lines with some text in them, in every file of a folder. No window here.
//
// Nothing is prepared or kept: a thread reads all the files again for every search, because the
// system still has them in memory. It goes through them in order, so what it has found so far is
// the start of the answer, and it stops when the text to look for changes. It doesn't exist
// before the first search and sleeps between them.

Text_Search :: struct {
	root:      string, // the folder
	on_news:   proc(), // called on the thread
	thread:    ^thread.Thread,
	is_ending: bool, // atomic
	request:   int, // atomic; goes up when there is something else to do

	// Below here only with the lock. It is never held while reading a file.
	lock:      sync.Mutex,
	wake:      sync.Cond,
	needle:    Needle,
	files:     ^Search_Files, // for the thread to take over
	has_files: bool, // also when they are nil: the search was closed

	// The answer. It stays until the next one has something to show.
	answer:    int, // the request it is for
	is_done:   bool,
	is_cut:    bool, // there are more
	matches:   [dynamic; MaxTextMatches]Text_Match,
	files_hit: int,
	arena:     vmem.Arena, // owns the strings in matches
}

MaxTextMatches :: 1000 // nobody goes through more than that

// A line with the text in it.
Text_Match :: struct {
	path:      string, // inside the folder
	line:      int,
	preview:   string, // of the line, or a part of it when it's long
	low, high: int, // the text in preview
}

// What to look through. It goes away when the search is closed.
Search_Files :: struct {
	arena:   vmem.Arena, // owns everything here, this too
	paths:   string, // inside the folder, every one with a 0 at its end; from the thread
	unsaved: []Unsaved_Text,
}

// A file that has something else in the editor than on disk.
Unsaved_Text :: struct {
	path, text: string,
}

// ── From the app's thread ───────────────────

text_search_init :: proc(s: ^Text_Search, root: string, on_news: proc()) {
	s.root = root
	s.on_news = on_news
}

text_search_stop :: proc(s: ^Text_Search) {
	if s.thread == nil {
		return
	}
	sync.lock(&s.lock)
	sync.atomic_store(&s.is_ending, true)
	sync.unlock(&s.lock)
	sync.cond_signal(&s.wake)
	thread.join(s.thread)
	context.allocator = runtime.heap_allocator()
	thread.destroy(s.thread)
	if s.files != nil {
		search_files_destroy(s.files)
	}
	vmem.arena_destroy(&s.arena)
}

// Finds out which files there are. Call it before the first search, and again when some time has
// passed. The texts are copied.
text_search_open :: proc(s: ^Text_Search, unsaved: []Unsaved_Text) {
	files, error := vmem.arena_growing_bootstrap_new(Search_Files, "arena")
	if error != nil {
		panic("Failed to allocate a search")
	}
	allocator := vmem.arena_allocator(&files.arena)
	files.unsaved = make([]Unsaved_Text, len(unsaved), allocator)
	for file, i in unsaved {
		files.unsaved[i] = {strings.clone(file.path, allocator), strings.clone(file.text, allocator)}
	}
	text_search_post(s, files, {})
	if s.thread == nil {
		context.allocator = runtime.heap_allocator() // the thread is freed in stop
		s.thread = thread.create_and_start_with_poly_data(s, text_search_thread)
	}
}

text_search_close :: proc(s: ^Text_Search) {
	text_search_post(s, nil, {})
	sync.guard(&s.lock)
	clear(&s.matches)
	vmem.arena_destroy(&s.arena)
}

@(private = "file")
text_search_post :: proc(s: ^Text_Search, files: ^Search_Files, needle: Needle) {
	sync.lock(&s.lock)
	if s.files != nil {
		search_files_destroy(s.files) // the thread was too busy to see them
	}
	s.files = files
	s.has_files = true
	s.needle = needle
	sync.atomic_add(&s.request, 1)
	sync.unlock(&s.lock)
	sync.cond_signal(&s.wake)
}

// Looks for something else from here on.
text_search_for :: proc(s: ^Text_Search, text: string) {
	sync.lock(&s.lock)
	s.needle = needle_make(text)
	sync.atomic_add(&s.request, 1)
	sync.unlock(&s.lock)
	sync.cond_signal(&s.wake)
}

@(private = "file")
search_files_destroy :: proc(files: ^Search_Files) {
	arena := files.arena // files is inside it
	vmem.arena_destroy(&arena)
}

// ── On its own thread ───────────────────────

@(private = "file")
text_search_thread :: proc(s: ^Text_Search) {
	files: ^Search_Files
	buffer := make([dynamic]u8, runtime.heap_allocator()) // for the file that is being read
	request := 0
	for {
		sync.lock(&s.lock)
		for request == s.request && !s.is_ending {
			sync.cond_wait(&s.wake, &s.lock)
		}
		request = s.request
		needle := s.needle
		had_files := files
		if s.has_files {
			files = s.files
			s.files = nil
			s.has_files = false
		}
		is_ending := s.is_ending
		sync.unlock(&s.lock)

		if had_files != files && had_files != nil {
			search_files_destroy(had_files)
		}
		if is_ending {
			if files != nil {
				search_files_destroy(files)
			}
			delete(buffer)
			return
		}
		if files == nil {
			delete(buffer) // it can be as large as the largest file
			buffer = make([dynamic]u8, runtime.heap_allocator())
			continue
		}
		if had_files != files {
			files.paths = list_files(s, vmem.arena_allocator(&files.arena))
		}
		search_all(s, files, &needle, request, &buffer)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
search_all :: proc(s: ^Text_Search, files: ^Search_Files, needle: ^Needle, request: int, buffer: ^[dynamic]u8) {
	NewsEvery :: 50 * time.Millisecond
	news_at: time.Tick // of the last time

	folder := posix.open(strings.clone_to_cstring(s.root, context.temp_allocator), {.DIRECTORY, .CLOEXEC})
	defer posix.close(folder)
	paths := files.paths
	for path in strings.split_iterator(&paths, "\x00") {
		if needle.size == 0 || path == "" {
			break
		}
		if sync.atomic_load(&s.request) != request || sync.atomic_load(&s.is_ending) {
			return
		}
		text, ok := search_text(files, folder, path, buffer)
		if !ok {
			continue
		}
		at := needle_find(needle, text, 0)
		if at < 0 || bytes.index_byte(text[:min(len(text), 8000)], 0) >= 0 { 	// Git's way to tell what is binary
			continue
		}
		is_full := false
		if !add_matches(s, request, path, text, needle, at, &is_full) {
			return
		}
		if is_full {
			break
		}
		if time.tick_since(news_at) > NewsEvery {
			news_at = time.tick_now()
			s.on_news()
		}
	}

	sync.lock(&s.lock)
	if s.request == request {
		text_search_begin_answer(s, request)
		s.is_done = true
	}
	sync.unlock(&s.lock)
	s.on_news()
}

// Drops the answer to the last request, when that is still there. Call it with the lock.
@(private = "file")
text_search_begin_answer :: proc(s: ^Text_Search, request: int) {
	if s.answer == request {
		return
	}
	s.answer = request
	s.is_done, s.is_cut = false, false
	s.files_hit = 0
	clear(&s.matches)
	vmem.arena_free_all(&s.arena)
}

// Returns false when this is not what the app wants to know any more. first is where the text is
// for the first time.
@(private = "file")
add_matches :: proc(
	s: ^Text_Search,
	request: int,
	path: string,
	text: []u8,
	needle: ^Needle,
	first: int,
	is_full: ^bool,
) -> bool {
	sync.guard(&s.lock)
	if s.request != request {
		return false
	}
	text_search_begin_answer(s, request)
	s.files_hit += 1
	allocator := vmem.arena_allocator(&s.arena)
	path := strings.clone(path, allocator)
	line, counted := 0, 0 // the lines up to there
	for at := first; at >= 0; {
		if len(s.matches) == MaxTextMatches {
			s.is_cut = true
			is_full^ = true
			break
		}
		line += bytes.count(text[counted:at], {'\n'})
		counted = at
		start := bytes.last_index_byte(text[:at], '\n') + 1
		end := bytes.index_byte(text[at:], '\n')
		end = end + at if end >= 0 else len(text)
		match := Text_Match {
			path = path,
			line = line,
		}
		match.preview, match.low, match.high = make_preview(
			string(text[start:end]),
			at - start,
			needle.size,
			allocator,
		)
		append(&s.matches, match)
		at = needle_find(needle, text, end)
	}
	return true
}

// The part of a line around the text, without the space in front of it.
@(private = "file")
make_preview :: proc(line: string, at, size: int, allocator: runtime.Allocator) -> (preview: string, low, high: int) {
	MaxBefore :: 60
	MaxAfter :: 180
	start := 0
	for start < at && (line[start] == ' ' || line[start] == '\t') {
		start += 1
	}
	is_cut := at - start > MaxBefore
	if is_cut {
		start = at - MaxBefore / 2
		for start < at && line[start] & 0xC0 == 0x80 { 	// inside a character
			start += 1
		}
	}
	end := min(len(line), at + size + MaxAfter)

	b := strings.builder_make(0, end - start + 3, allocator)
	if is_cut {
		strings.write_string(&b, "…")
	}
	low = strings.builder_len(b) + at - start
	for i in start ..< end {
		strings.write_byte(&b, line[i] if line[i] >= ' ' else ' ') // a tab has no picture
	}
	return strings.to_string(b), low, min(low + size, strings.builder_len(b))
}

// Returns false for what is not a file to look through. path has a 0 after it.
@(private = "file")
search_text :: proc(
	files: ^Search_Files,
	folder: posix.FD,
	path: string,
	buffer: ^[dynamic]u8,
) -> (
	text: []u8,
	ok: bool,
) {
	for file in files.unsaved {
		if file.path == path {
			return transmute([]u8)file.text, true
		}
	}
	fd := posix.openat(folder, cstring(raw_data(path)), {.NONBLOCK, .CLOEXEC, .NOFOLLOW})
	if fd < 0 {
		return nil, false
	}
	defer posix.close(fd)
	info: posix.stat_t
	if posix.fstat(fd, &info) != .OK || !posix.S_ISREG(info.st_mode) || info.st_size > MaxFileBytes {
		return nil, false
	}
	if int(info.st_size) > len(buffer) {
		clear(buffer) // or it would copy what is in it
		resize(buffer, int(info.st_size))
	}
	size := 0
	for size < int(info.st_size) {
		count := posix.read(fd, raw_data(buffer[size:]), uint(info.st_size) - uint(size))
		if count <= 0 {
			break // when it's shorter now, that will do
		}
		size += count
	}
	return buffer[:size], true
}

// ── Which files ─────────────────────────────

// Every path is inside the folder and has a 0 at its end. Git knows best, because that leaves out
// what is ignored. Without Git it's everything that is not hidden.
@(private = "file")
list_files :: proc(s: ^Text_Search, allocator: runtime.Allocator) -> string {
	command := []string {
		"git",
		"-c",
		"core.fsmonitor=false", // a setting that names a program to run, and the folder can have it
		"-C",
		s.root,
		"ls-files",
		"-z",
		"--cached",
		"--others",
		"--exclude-standard",
		"--deduplicate",
	}
	// From the heap, because this can be megabytes and the temporary memory of a thread stays.
	heap := runtime.heap_allocator()
	state, output, errors, error := os.process_exec({command = command}, heap)
	defer delete(output, heap)
	defer delete(errors, heap)
	if error == nil && state.success && len(output) > 0 {
		return strings.clone(string(output), allocator)
	}

	paths := strings.builder_make(allocator)
	folders := make([dynamic]string, context.temp_allocator) // still to look at
	append(&folders, "")
	for walked := 0; len(folders) > 0 && walked < index.MaxFoldersToWalk; walked += 1 {
		if sync.atomic_load(&s.is_ending) {
			break
		}
		inside := pop(&folders)
		path := strings.concatenate({s.root, "/", inside}, context.temp_allocator)
		folder := posix.opendir(strings.clone_to_cstring(path, context.temp_allocator))
		if folder == nil {
			continue
		}
		defer posix.closedir(folder)
		for entry := posix.readdir(folder); entry != nil; entry = posix.readdir(folder) {
			name := string(cstring(&entry.d_name[0]))
			if name[0] == '.' {
				continue
			}
			if entry.d_type == .DIR {
				append(&folders, strings.concatenate({inside, name, "/"}, context.temp_allocator))
			} else if entry.d_type == .REG {
				strings.write_string(&paths, inside)
				strings.write_string(&paths, name)
				strings.write_byte(&paths, 0)
			}
		}
	}
	return strings.to_string(paths)
}

// ── Finding text in text ────────────────────

MaxNeedleBytes :: 256

// Text to look for. Small letters also find capitals, unless there is a capital in it.
Needle :: struct {
	text: [MaxNeedleBytes]u8,
	fold: [MaxNeedleBytes]u8, // the bit that makes a letter small, for bytes where that is fine
	size: int,
}

needle_make :: proc(text: string) -> Needle {
	n: Needle
	n.size = copy(n.text[:], text)
	has_capital := false
	for b in n.text[:n.size] {
		has_capital ||= b >= 'A' && b <= 'Z'
	}
	for b, i in n.text[:n.size] {
		n.fold[i] = 0x20 if !has_capital && b >= 'a' && b <= 'z' else 0
	}
	return n
}

// Returns -1 when it's not there. This is where the time goes, so it looks at 32 places at once,
// and only at the first and the last byte. Where both fit, it compares the rest.
needle_find :: proc(n: ^Needle, text: []u8, from: int) -> int {
	Lanes :: #simd[32]u8
	first, first_fold: Lanes = n.text[0], n.fold[0]
	last, last_fold: Lanes = n.text[n.size - 1], n.fold[n.size - 1]
	at := from
	end := len(text) - n.size + 1
	for ; at + size_of(Lanes) <= end; at += size_of(Lanes) {
		a := intrinsics.unaligned_load(cast(^Lanes)&text[at])
		b := intrinsics.unaligned_load(cast(^Lanes)&text[at + n.size - 1])
		fits := simd.lanes_eq(a | first_fold, first) & simd.lanes_eq(b | last_fold, last)
		if simd.reduce_or(fits) == 0 {
			continue
		}
		for lane in simd.extract_msbs(fits) {
			if needle_is_at(n, text, at + lane) {
				return at + lane
			}
		}
	}
	for ; at < end; at += 1 {
		if needle_is_at(n, text, at) {
			return at
		}
	}
	return -1
}

@(private = "file")
needle_is_at :: proc(n: ^Needle, text: []u8, at: int) -> bool {
	for b, i in text[at:][:n.size] {
		if b | n.fold[i] != n.text[i] {
			return false
		}
	}
	return true
}
