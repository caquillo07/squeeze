package main

import "core:strings"
import "core:sys/linux"
import "core:sys/posix"

// Linux has no setting that every desktop shares.
system_always_shows_scroll_bars :: proc() -> bool {
	return false
}

// There is no menu that takes keys.
system_set_up_menu :: proc() {
}

// ── Files ───────────────────────────────────

// The permissions are copied by the caller. A file that has more than that, like an access list,
// can't be replaced by a new one.
system_copy_attributes :: proc(from, to: posix.FD) -> bool {
	info: posix.stat_t
	if posix.fstat(from, &info) != .OK {
		return false
	}
	posix.fchown(to, info.st_uid, info.st_gid) // the caller looks at whether that worked
	// This binding returns the size where the error goes. None at all is a size of 0.
	error := linux.flistxattr(linux.Fd(from), nil, 0)
	return error == .NONE || error == .EOPNOTSUPP
}

system_watch_queue :: proc() -> posix.FD {
	queue, error := linux.inotify_init1({.CLOEXEC})
	if error != .NONE {
		return -1
	}
	return posix.FD(queue)
}

// path is a file, or a folder to hear about files that come and go in it.
system_watch :: proc(queue: posix.FD, path: string) -> Watched {
	name := strings.clone_to_cstring(path, context.temp_allocator)
	events :: linux.Inotify_Event_Mask{.MODIFY, .ATTRIB, .DELETE_SELF, .MOVE_SELF, .CREATE, .MOVED_TO}
	watched, error := linux.inotify_add_watch(linux.Fd(queue), name, events)
	if error != .NONE {
		return NotWatched
	}
	return Watched(watched)
}

system_unwatch :: proc(queue: posix.FD, watched: Watched) {
	linux.inotify_rm_watch(linux.Fd(queue), linux.Wd(watched))
}

// Sleeps until something happens. Returns false when that will never work.
system_watch_wait :: proc(queue: posix.FD) -> bool {
	events: [4096]u8
	for {
		_, error := linux.read(linux.Fd(queue), events[:])
		if error != .EINTR {
			return error == .NONE
		}
	}
}
