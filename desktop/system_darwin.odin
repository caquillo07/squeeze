package main

import "base:intrinsics"
import "core:strings"
import "core:sys/darwin"
import "core:sys/kqueue"
import "core:sys/posix"

@(objc_class = "NSScroller")
NSScroller :: struct {
	using _: intrinsics.objc_object,
}

// System Settings > Appearance > Show scroll bars, which by default also depends on whether a
// mouse is connected. AppKit keeps the answer up to date, so asking every frame is cheap and
// picks up a change by itself. SDL has already loaded AppKit.
system_always_shows_scroll_bars :: proc() -> bool {
	NSScrollerStyleLegacy :: 0
	return intrinsics.objc_send(int, NSScroller, "preferredScrollerStyle") == NSScrollerStyleLegacy
}

// ── Files ───────────────────────────────────

// Permissions, owner, access lists, and extended attributes like Finder's tags.
system_copy_attributes :: proc(from, to: posix.FD) -> bool {
	return darwin.fcopyfile(from, to, nil, darwin.COPYFILE_METADATA) == 0
}

system_watch_queue :: proc() -> posix.FD {
	queue, error := kqueue.kqueue()
	if error != nil {
		return -1
	}
	return queue
}

// path is a file, or a folder to hear about files that come and go in it.
system_watch :: proc(queue: posix.FD, path: string) -> Watched {
	EventsOnly :: 0x8000 // O_EVTONLY: doesn't keep a disk from being ejected
	flags := posix.O_Flags{.CLOEXEC, .NONBLOCK} + transmute(posix.O_Flags)i32(EventsOnly)
	fd := posix.open(strings.clone_to_cstring(path, context.temp_allocator), flags)
	if fd < 0 {
		return NotWatched
	}
	event := kqueue.KEvent {
		ident  = uintptr(fd),
		filter = .VNode,
		flags  = {.Add, .Clear},
	}
	event.fflags.vnode = {.Delete, .Write, .Extend, .Attrib, .Rename, .Revoke}
	if _, error := kqueue.kevent(queue, {event}, nil, nil); error != nil {
		posix.close(fd)
		return NotWatched
	}
	return Watched(fd)
}

system_unwatch :: proc(queue: posix.FD, watched: Watched) {
	posix.close(posix.FD(watched)) // takes it out of the queue as well
}

// Sleeps until something happens. Returns false when that will never work.
system_watch_wait :: proc(queue: posix.FD) -> bool {
	events: [16]kqueue.KEvent
	for {
		_, error := kqueue.kevent(queue, nil, events[:], nil)
		if error != .EINTR {
			return error == nil
		}
	}
}
