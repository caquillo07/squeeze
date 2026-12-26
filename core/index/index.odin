// Finds where things are declared in a folder of Odin code, by name. Types are worked out
// only for a name that somebody goes to the definition of: see types.odin.
//
// Everything is in memory and nothing is saved: reading all the files again takes less time
// than it would take to be careful with a saved index. See docs/references/code_index.md for
// the numbers.
//
// One thread does the reading, and sleeps until refresh wakes it. The app asks from its
// own thread, and gets an answer from whatever has been read so far.
package index

import "base:runtime"
import "core:mem/virtual"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"

// A folder with more in it than this is not a project, but somebody's home folder. The rest is
// left out.
MaxFoldersToWalk :: 50_000
MaxFileBytes :: 16 * 1024 * 1024 // what the editor opens

Index :: struct {
	root:       string, // the folder that is open
	odin_root:  string, // the folder with core, base and vendor in it
	on_pass:    proc(), // called on the index's thread after each look at the disk

	// Below here only with the lock. It is never held while reading a file.
	lock:       sync.Mutex,
	folders:    [dynamic]Folder,
	is_wanted:  bool, // there is a reason to look at the disk again
	is_working: bool,
	is_ending:  bool,
	wake:       sync.Cond,
	thread:     ^thread.Thread,
	passes:     int,
	last_pass:  Pass,
}

// A folder is a package. Those that only got here because something imports them stay until the
// app ends, even when the import goes away.
Folder :: struct {
	path:       string,
	in_project: bool, // inside root
	walked_at:  int, // the last pass that came past it on the way through root
	files:      [dynamic]File,
}

File :: struct {
	name:         string,
	size:         i64,
	modified:     i64, // nanoseconds
	builds_here:  bool, // on this system
	in_editor:    bool, // its text came from set_text, so the disk doesn't matter
	declarations: []Declaration, // names is in the same allocation, right after them
	names:        string,
}

// What one look at the disk did.
Pass :: struct {
	folders_walked, files, files_read, bytes_read: int,
	is_cut_off:                                    bool,
}

// ── From the app's thread ───────────────────

start :: proc(index: ^Index, root, odin_root: string, on_pass: proc()) {
	init(index, root, odin_root)
	index.on_pass = on_pass
	index.is_wanted = true
	context.allocator = runtime.heap_allocator() // the thread is freed in stop
	index.thread = thread.create_and_start_with_poly_data(index, index_thread)
}

// Without the thread, for tests: call update for each look at the disk.
init :: proc(index: ^Index, root, odin_root: string) {
	allocator := runtime.heap_allocator()
	index.root = strings.clone(root, allocator)
	index.odin_root = strings.clone(odin_root, allocator)
	index.folders.allocator = allocator
	// Every file can use what is in these without an import.
	add_import(index, root, "base:runtime")
	add_import(index, root, "base:builtin")
}

stop :: proc(index: ^Index) {
	sync.lock(&index.lock)
	index.is_ending = true
	sync.unlock(&index.lock)
	sync.cond_signal(&index.wake)
	thread.join(index.thread)
	context.allocator = runtime.heap_allocator()
	thread.destroy(index.thread)
	destroy(index)
}

// Looks for files that changed on disk, in the background.
refresh :: proc(index: ^Index) {
	sync.lock(&index.lock)
	index.is_wanted = true
	sync.unlock(&index.lock)
	sync.cond_signal(&index.wake)
}

// The editor has this file open, so this is what is in it, whatever is on disk. What it
// imports is indexed too, also when the file is not in the project.
set_text :: proc(index: ^Index, path, text: string) {
	context.allocator = runtime.heap_allocator() // for the scan; the caller's can be an arena
	scan: Scan
	defer scan_destroy(&scan)
	scan_file(&scan, text)

	split := strings.last_index_byte(path, '/')
	sync.lock(&index.lock)
	count := len(index.folders)
	folder := add_folder(index, path[:split])
	file := add_file(&index.folders[folder], path[split + 1:])
	file.in_editor = true
	file_set_scan(file, scan)
	for item in scan.imports {
		add_import(index, path[:split], item.path)
	}
	is_new := len(index.folders) > count
	sync.unlock(&index.lock)
	if is_new {
		refresh(index)
	}
}

// The editor closed the file. From here on it is what is on disk again.
forget_text :: proc(index: ^Index, path: string) {
	split := strings.last_index_byte(path, '/')
	sync.lock(&index.lock)
	if folder := find_folder(index, path[:split]); folder >= 0 {
		file := add_file(&index.folders[folder], path[split + 1:])
		file.in_editor = false
		file.modified = 0
	}
	sync.unlock(&index.lock)
	refresh(index)
}

Status :: struct {
	is_working:   bool, // so there can be more in a moment
	passes:       int, // goes up with each look at the disk
	declarations: int,
	is_cut_off:   bool, // there were more than MaxFoldersToWalk
}

status :: proc(index: ^Index) -> Status {
	sync.guard(&index.lock)
	status := Status {
		is_working = index.is_working || index.is_wanted,
		passes     = index.passes,
		is_cut_off = index.last_pass.is_cut_off,
	}
	for folder in index.folders {
		for file in folder.files {
			status.declarations += len(file.declarations)
		}
	}
	return status
}

// The line where a file declares name. When it does so more than once, the closest to near.
find_line :: proc(index: ^Index, path, name: string, near: int) -> (line: int, found: bool) {
	split := strings.last_index_byte(path, '/')
	sync.guard(&index.lock)
	folder := find_folder(index, path[:split])
	if folder < 0 {
		return 0, false
	}
	file := add_file(&index.folders[folder], path[split + 1:])
	for declaration in file.declarations {
		if declaration_name(file^, declaration) != name {
			continue
		}
		if !found || abs(int(declaration.line) - near) < abs(line - near) {
			line, found = int(declaration.line), true
		}
	}
	return line, found
}

// ── On its own thread ───────────────────────

@(private = "file")
index_thread :: proc(index: ^Index) {
	for {
		sync.lock(&index.lock)
		for !index.is_wanted && !index.is_ending {
			sync.cond_wait(&index.wake, &index.lock)
		}
		is_ending := index.is_ending
		index.is_wanted = false
		index.is_working = true
		sync.unlock(&index.lock)
		if is_ending {
			return
		}
		update(index)
		free_all(context.temp_allocator)
		sync.lock(&index.lock)
		index.is_working = false
		sync.unlock(&index.lock)
		if index.on_pass != nil {
			index.on_pass()
		}
	}
}

@(private = "file")
Found_File :: struct {
	name:           string,
	size, modified: i64,
}

// Everything one pass needs besides the index itself. It all goes away at the end.
@(private = "file")
Work :: struct {
	pass:    Pass,
	scan:    Scan,
	text:    [dynamic]u8,
	files:   [dynamic]Found_File, // in the folder that is being looked at
	folders: [dynamic]string, // still to look at
}

// Brings the index up to date with the disk: lists every folder, and reads the files that are
// new or have another size or time. Returns whether anything is different. The thread calls it;
// tests call it directly.
update :: proc(index: ^Index) -> (changed: bool) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	work: Work

	sync.lock(&index.lock)
	index.passes += 1
	pass := index.passes
	sync.unlock(&index.lock)

	append(&work.folders, index.root)
	for len(work.folders) > 0 && !sync.atomic_load(&index.is_ending) {
		if work.pass.folders_walked == MaxFoldersToWalk {
			work.pass.is_cut_off = true
			break
		}
		work.pass.folders_walked += 1
		path := pop(&work.folders)
		list_folder(&work, path, with_folders = true)
		if len(work.files) > 0 {
			sync.lock(&index.lock)
			folder := add_folder(index, path)
			index.folders[folder].walked_at = pass
			sync.unlock(&index.lock)
			changed |= update_folder(index, &work, folder)
		}
	}

	// The other folders: what the project imports, which can become more meanwhile, and folders
	// of the project that are gone.
	for folder := 0; !sync.atomic_load(&index.is_ending); folder += 1 {
		sync.lock(&index.lock)
		if folder == len(index.folders) {
			index.last_pass = work.pass
			sync.unlock(&index.lock)
			break
		}
		path, is_done := index.folders[folder].path, index.folders[folder].walked_at == pass
		sync.unlock(&index.lock)
		if !is_done {
			list_folder(&work, path, with_folders = false)
			changed |= update_folder(index, &work, folder)
		}
	}
	return changed
}

// Puts the Odin files of a folder in work.files.
@(private = "file")
list_folder :: proc(work: ^Work, path: string, with_folders: bool) {
	clear(&work.files)
	folder := posix.opendir(strings.clone_to_cstring(path))
	if folder == nil {
		return // gone, or not for us
	}
	defer posix.closedir(folder)
	for entry := posix.readdir(folder); entry != nil; entry = posix.readdir(folder) {
		name := string(cstring(&entry.d_name[0]))
		if name[0] == '.' {
			continue // also .git and the like
		}
		if strings.has_suffix(name, ".odin") {
			info: posix.stat_t
			if posix.fstatat(posix.dirfd(folder), cstring(&entry.d_name[0]), &info, {}) != .OK {
				continue
			}
			if posix.S_ISREG(info.st_mode) && info.st_size <= MaxFileBytes {
				modified := i64(info.st_mtim.tv_sec) * 1e9 + i64(info.st_mtim.tv_nsec)
				append(&work.files, Found_File{strings.clone(name), i64(info.st_size), modified})
			}
		} else if with_folders && entry.d_type == .DIR {
			append(&work.folders, strings.concatenate({path, "/", name}))
		}
	}
}

// Makes the index have the files in work.files for this folder, and no others.
@(private = "file")
update_folder :: proc(index: ^Index, work: ^Work, folder: int) -> (changed: bool) {
	work.pass.files += len(work.files)
	for found in work.files {
		sync.lock(&index.lock)
		file := add_file(&index.folders[folder], found.name)
		path := index.folders[folder].path
		is_same := file.in_editor || (file.size == found.size && file.modified == found.modified)
		sync.unlock(&index.lock)
		if is_same || !read_file(&work.text, path, found) {
			continue
		}
		work.pass.files_read += 1
		work.pass.bytes_read += len(work.text)
		scan_file(&work.scan, string(work.text[:]))

		sync.lock(&index.lock)
		file = add_file(&index.folders[folder], found.name)
		if !file.in_editor { 	// it could have been opened just now
			file.size, file.modified = found.size, found.modified
			file_set_scan(file, work.scan)
			if index.folders[folder].in_project {
				for item in work.scan.imports {
					add_import(index, path, item.path)
				}
			}
			changed = true
		}
		sync.unlock(&index.lock)
	}

	sync.guard(&index.lock)
	files := &index.folders[folder].files
	if len(files) > len(work.files) {
		#reverse for &file, i in files {
			is_there := file.in_editor
			for found in work.files {
				is_there ||= found.name == file.name
			}
			if !is_there {
				file_destroy(&file)
				ordered_remove(files, i)
				changed = true
			}
		}
	}
	return changed
}

@(private = "file")
read_file :: proc(text: ^[dynamic]u8, folder: string, found: Found_File) -> bool {
	clear(text)
	path := strings.concatenate({folder, "/", found.name, "\x00"})
	fd := posix.open(cstring(raw_data(path)), {})
	if fd < 0 {
		return false
	}
	defer posix.close(fd)
	non_zero_resize(text, int(found.size))
	size := 0
	for size < len(text) {
		count := posix.read(fd, raw_data(text[size:]), uint(len(text)) - uint(size))
		if count <= 0 {
			break // shorter than it was a moment ago, or an error; the next pass sees the new time
		}
		size += int(count)
	}
	resize(text, size)
	return true
}

// ── With the lock ───────────────────────────

@(private)
find_folder :: proc(index: ^Index, path: string) -> int {
	for folder, i in index.folders {
		if folder.path == path {
			return i
		}
	}
	return -1
}

@(private = "file")
add_folder :: proc(index: ^Index, path: string) -> int {
	if folder := find_folder(index, path); folder >= 0 {
		return folder
	}
	inside := strings.trim_prefix(path, index.root)
	folder := Folder {
		path       = strings.clone(path, index.folders.allocator),
		in_project = len(inside) < len(path) && (inside == "" || inside[0] == '/'),
	}
	folder.files.allocator = index.folders.allocator
	append(&index.folders, folder)
	return len(index.folders) - 1
}

@(private = "file")
add_file :: proc(folder: ^Folder, name: string) -> ^File {
	for &file in folder.files {
		if file.name == name {
			return &file
		}
	}
	append(&folder.files, File{name = strings.clone(name, folder.files.allocator)})
	return &folder.files[len(folder.files) - 1]
}

// Adds the folder an import is about, when there is one.
@(private = "file")
add_import :: proc(index: ^Index, from, path: string) {
	folder := import_folder(index, from, path)
	if find_folder(index, folder) < 0 &&
	   posix.access(strings.clone_to_cstring(folder, context.temp_allocator), {}) == .OK {
		add_folder(index, folder)
	}
}

// Where the package is that a file in the folder `from` imports. A collection the compiler
// doesn't come with, like ext in ext:odin-sdl3, is a folder with that name in the project.
@(private)
import_folder :: proc(index: ^Index, from, path: string) -> string {
	base := from
	inside := path
	if colon := strings.index_byte(path, ':'); colon >= 0 {
		collection := path[:colon]
		inside = path[colon + 1:]
		switch collection {
		case "core", "base", "vendor", "shared":
			base = index.odin_root
		case:
			base = index.root
		}
		base = strings.concatenate({base, "/", collection}, context.temp_allocator)
	}
	folder, _ := filepath.clean(
		strings.concatenate({base, "/", inside}, context.temp_allocator),
		context.temp_allocator,
	)
	return folder
}

// Copies the declarations into one allocation that is exactly large enough.
@(private = "file")
file_set_scan :: proc(file: ^File, scan: Scan) {
	allocator := runtime.heap_allocator()
	free(raw_data(file.declarations), allocator)
	file.declarations, file.names = nil, ""
	file.builds_here = scan.builds_here && file_name_is_for_here(file.name)
	count := len(scan.declarations)
	if count == 0 {
		return
	}
	table_size := count * size_of(Declaration)
	memory, error := runtime.mem_alloc_non_zeroed(table_size + len(scan.names), align_of(Declaration), allocator)
	if error != nil {
		return // these can't be found then
	}
	file.declarations = slice.from_ptr(cast(^Declaration)raw_data(memory), count)
	copy(file.declarations, scan.declarations[:])
	copy(memory[table_size:], scan.names[:])
	file.names = string(memory[table_size:])
}

@(private = "file")
file_destroy :: proc(file: ^File) {
	allocator := runtime.heap_allocator()
	delete(file.name, allocator)
	free(raw_data(file.declarations), allocator)
}

destroy :: proc(index: ^Index) {
	for &folder in index.folders {
		for &file in folder.files {
			file_destroy(&file)
		}
		delete(folder.files)
		delete(folder.path, index.folders.allocator)
	}
	delete(index.root, index.folders.allocator)
	delete(index.odin_root, index.folders.allocator)
	delete(index.folders)
	index^ = {}
}

declaration_name :: proc(file: File, declaration: Declaration) -> string {
	return file.names[declaration.name:][:declaration.name_size]
}
