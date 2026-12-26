// Times core/index on a folder, without a window:
//
//	odin run scripts/index_bench -o:speed -- . ~/odin
//
// The second folder is where Odin is; without it, it is the one this was compiled with. A third
// argument is a file to change and put back, to see what that takes: give it one in a copy.
package main

import "../../core/index"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintln("usage: index_bench <folder> [odin folder] [file to change]")
		os.exit(1)
	}
	root, _ := os.get_absolute_path(os.args[1], context.allocator)
	odin_root := os.args[2] if len(os.args) > 2 else strings.trim_suffix(ODIN_ROOT, "/")

	before := memory_in_use()
	it: index.Index
	index.init(&it, root, odin_root)

	measure("first pass", &it)
	measure("nothing changed", &it)
	for _ in 0 ..< 3 {
		measure("nothing changed", &it)
	}
	if len(os.args) > 3 {
		text, _ := os.read_entire_file(os.args[3], context.allocator)
		_ = os.write_entire_file(os.args[3], text)
		measure("one file changed", &it)
		// A library nothing else here uses, so all of it has to be read.
		with_import := strings.concatenate({string(text), "\nimport _ \"vendor:raylib\"\n"})
		_ = os.write_entire_file(os.args[3], with_import)
		measure("import added", &it)
		_ = os.write_entire_file(os.args[3], text)
		measure("import removed", &it)
	}

	folders, files, project_files, declarations, project_declarations, names, table: int
	for folder in it.folders {
		folders += 1
		files += len(folder.files)
		for file in folder.files {
			declarations += len(file.declarations)
			names += len(file.names)
			if folder.in_project {
				project_files += 1
				project_declarations += len(file.declarations)
			}
		}
		table += cap(folder.files) * size_of(index.File) + size_of(index.Folder)
	}
	fmt.printfln("%d packages, %d files, %d in the project", folders, files, project_files)
	fmt.printfln("%d declarations, %d in the project", declarations, project_declarations)
	kb :: proc(bytes: int) -> f64 { return f64(bytes) / 1024 }
	fmt.printfln(
		"names %.0f KB, declarations %.0f KB, files and folders %.0f KB",
		kb(names),
		kb(declarations * size_of(index.Declaration)),
		kb(table),
	)
	if before > 0 {
		fmt.printfln("process memory: %.0f KB more than before the index", kb(memory_in_use() - before))
	}

	for typed in ([]string{"e", "ed", "edi", "open", "open_file", "documentmove", "dmw", "zzzz"}) {
		best := max(time.Duration)
		count := 0
		first := ""
		for _ in 0 ..< 20 {
			start := time.tick_now()
			places: []index.Place
			places, count = index.search(&it, typed)
			best = min(best, time.tick_since(start))
			first = strings.clone(places[0].name) if len(places) > 0 else ""
			free_all(context.temp_allocator)
		}
		fmt.printfln(
			"search %-14s %8.3f ms  %6d found, first %s",
			typed,
			time.duration_milliseconds(best),
			count,
			first,
		)
	}
}

measure :: proc(label: string, it: ^index.Index) {
	cpu := cpu_time()
	start := time.tick_now()
	index.update(it)
	elapsed := time.tick_since(start)
	pass := it.last_pass
	fmt.printfln(
		"%-18s %7.2f ms, %7.2f ms of CPU: %d folders walked, %d files, read %d (%.1f MB)",
		label,
		time.duration_milliseconds(elapsed),
		time.duration_milliseconds(cpu_time() - cpu),
		pass.folders_walked,
		pass.files,
		pass.files_read,
		f64(pass.bytes_read) / 1e6,
	)
}

cpu_time :: proc() -> time.Duration {
	usage: posix.rusage
	posix.getrusage(.SELF, &usage)
	total := (i64(usage.ru_utime.tv_sec) + i64(usage.ru_stime.tv_sec)) * 1e6
	total += i64(usage.ru_utime.tv_usec) + i64(usage.ru_stime.tv_usec)
	return time.Duration(total * 1000)
}

// What is in physical memory now, and not in a file. Only on Linux, 0 elsewhere.
memory_in_use :: proc() -> int {
	status, error := os.read_entire_file("/proc/self/status", context.temp_allocator)
	if error != nil {
		return 0
	}
	text := string(status)
	for line in strings.split_lines_iterator(&text) {
		if strings.has_prefix(line, "RssAnon:") {
			kilobytes := 0
			for c in line {
				if c >= '0' && c <= '9' {
					kilobytes = kilobytes * 10 + int(c - '0')
				}
			}
			return kilobytes * 1024
		}
	}
	return 0
}
