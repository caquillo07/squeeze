package main

import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "core:time"

// Reading and writing the file of a document, so that nothing on disk can get lost. No window
// and no Document here.

// Which file is at a path, and which version of it. All zero when there is none.
File_Stamp :: struct {
	device, inode: u64,
	size:          i64,
	modified:      i64, // nanoseconds
}

Disk_Error :: enum {
	None,
	Missing,
	Not_Regular,
	Too_Large,
	Read_Only,
	Changed, // not the version that the caller knows
	Failed, // anything else: no space, no access to the folder
}

disk_stamp :: proc(path: string) -> File_Stamp {
	info: posix.stat_t
	if posix.stat(strings.clone_to_cstring(path, context.temp_allocator), &info) != .OK {
		return {}
	}
	return stamp_of(info)
}

@(private = "file")
stamp_of :: proc(info: posix.stat_t) -> File_Stamp {
	return {
		device = u64(info.st_dev),
		inode = u64(info.st_ino),
		size = i64(info.st_size),
		modified = i64(info.st_mtim.tv_sec) * 1e9 + i64(info.st_mtim.tv_nsec),
	}
}

// The stamp is of exactly this data. When the file changes while it's being read, that is an
// error: nobody ever wrote what came out then.
disk_read :: proc(
	path: string,
	allocator := context.temp_allocator,
) -> (
	data: []u8,
	stamp: File_Stamp,
	error: Disk_Error,
) {
	// Without waiting, because opening a pipe could take forever.
	fd := posix.open(strings.clone_to_cstring(path, context.temp_allocator), {.NONBLOCK, .CLOEXEC})
	if fd < 0 {
		return nil, {}, .Missing if posix.errno() == .ENOENT else .Failed
	}
	defer posix.close(fd)
	info: posix.stat_t
	if posix.fstat(fd, &info) != .OK {
		return nil, {}, .Failed
	}
	stamp = stamp_of(info)
	if !posix.S_ISREG(info.st_mode) {
		return nil, stamp, .Not_Regular
	}
	if info.st_size > MaxFileBytes {
		return nil, stamp, .Too_Large
	}

	data = make([]u8, int(info.st_size) + 1, allocator) // one more, to see that it didn't grow
	size := 0
	for size < len(data) {
		count := posix.read(fd, raw_data(data[size:]), uint(len(data)) - uint(size))
		if count < 0 && posix.errno() == .EINTR {
			continue
		}
		if count < 0 {
			return nil, stamp, .Failed
		}
		if count == 0 {
			break
		}
		size += count
	}
	if posix.fstat(fd, &info) != .OK || stamp_of(info) != stamp || size != int(stamp.size) {
		return nil, stamp, .Changed
	}
	return data[:size], stamp, .None
}

// Writes the whole file, unless it's no longer the version that known says.
//
// The text goes to a new file next to it first, and that one takes its place in one step. So
// whatever happens on the way, the old or the new text is there, and never half of one. The new
// file gets the permissions and so on of the old one.
//
// That can't be done for a file with a second name (a hard link), or with an owner that we can't
// give to a new one. Those are written over, while the new file next to it still has everything.
disk_write :: proc(path, text: string, known: File_Stamp) -> (stamp: File_Stamp, error: Disk_Error) {
	target := strings.clone_to_cstring(path, context.temp_allocator)
	is_new := known == {}
	if !is_new {
		// A symbolic link stays one: the file it leads to gets written.
		resolved := posix.realpath(target)
		if resolved == nil {
			return {}, .Changed
		}
		target = strings.clone_to_cstring(string(resolved), context.temp_allocator)
		posix.free(rawptr(resolved))
		if posix.access(target, {.W_OK}) != .OK {
			return {}, .Read_Only
		}
	}

	folder := string(target)[:strings.last_index_byte(string(target), '/') + 1]
	new_file := fmt.ctprintf("%s.squeeze-save-%x", folder, time.now()._nsec)
	permissions :: posix.mode_t{.IRUSR, .IWUSR, .IRGRP, .IWGRP, .IROTH, .IWOTH} // less the umask
	fd := posix.open(new_file, {.WRONLY, .CREAT, .EXCL, .CLOEXEC}, permissions)
	if fd < 0 {
		return {}, .Failed
	}
	is_there := true
	defer {
		posix.close(fd)
		if is_there {
			posix.unlink(new_file)
		}
	}

	old, new: posix.stat_t
	replaces_it := true
	if !is_new {
		old_fd := posix.open(target, {.CLOEXEC})
		if old_fd < 0 || posix.fstat(old_fd, &old) != .OK {
			return {}, .Failed // not even readable
		}
		can_copy := system_copy_attributes(old_fd, fd)
		posix.close(old_fd)
		if posix.fstat(fd, &new) != .OK {
			return {}, .Failed
		}
		replaces_it = can_copy && old.st_nlink == 1 && new.st_uid == old.st_uid && new.st_gid == old.st_gid
	}
	if !write_all(fd, text) || (!is_new && posix.fchmod(fd, old.st_mode - posix.S_IFMT) != .OK) {
		return {}, .Failed
	}
	if posix.fsync(fd) != .OK {
		return {}, .Failed
	}

	// The last moment to notice that somebody else wrote to it.
	if disk_stamp(string(target)) != known {
		return {}, .Changed
	}
	if replaces_it {
		if posix.rename(new_file, target) != 0 {
			return {}, .Failed
		}
		is_there = false
	} else {
		old_fd := posix.open(target, {.WRONLY, .CLOEXEC})
		if old_fd < 0 {
			return {}, .Failed
		}
		defer posix.close(old_fd)
		if !write_all(old_fd, text) ||
		   posix.ftruncate(old_fd, posix.off_t(len(text))) != .OK ||
		   posix.fsync(old_fd) != .OK {
			is_there = false // the only place where all of it is
			return {}, .Failed
		}
		if posix.fstat(old_fd, &new) != .OK {
			return {}, .Failed
		}
		return stamp_of(new), .None
	}
	if posix.fstat(fd, &new) != .OK {
		return {}, .Failed
	}
	return stamp_of(new), .None
}

@(private = "file")
write_all :: proc(fd: posix.FD, text: string) -> bool {
	rest := text
	for len(rest) > 0 {
		count := posix.write(fd, raw_data(rest), uint(len(rest)))
		if count < 0 && posix.errno() == .EINTR {
			continue
		}
		if count <= 0 {
			return false
		}
		rest = rest[count:]
	}
	return true
}
