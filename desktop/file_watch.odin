package main

import "base:runtime"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"

// Says when something happens to a few files, and costs nothing until then: a thread waits in
// the kernel. It doesn't say which file or what happened. Looking at a handful of files takes
// microseconds, and is the only way to be sure anyway.
//
// It watches the file itself and not its path. Many programs write a new file and give it the
// name of the old one, and then the new one has to be watched. While there is no file, watch the
// folder to hear about a new one.

File_Watch :: struct {
	queue:    posix.FD,
	has_news: bool, // atomic
	on_news:  proc(), // called on the watching thread
}

// What system_watch returns: something to give to system_unwatch.
Watched :: distinct i32
NotWatched :: Watched(-1)

// It goes on until the program ends: nothing can wake the thread to tell it to stop. So it has
// memory of its own that is never freed.
file_watch_start :: proc(on_news: proc()) -> ^File_Watch {
	w := new(File_Watch, runtime.heap_allocator())
	w.on_news = on_news
	w.queue = system_watch_queue()
	if w.queue >= 0 {
		context.allocator = runtime.heap_allocator()
		thread.create_and_start_with_poly_data(w, file_watch_thread, self_cleanup = true)
	}
	return w
}

// Returns true once after something happened.
file_watch_has_news :: proc(w: ^File_Watch) -> bool {
	return sync.atomic_exchange(&w.has_news, false)
}

@(private = "file")
file_watch_thread :: proc(w: ^File_Watch) {
	// A program that writes all the time should not keep the app busy all the time.
	Pause :: 30 * time.Millisecond
	for system_watch_wait(w.queue) {
		sync.atomic_store(&w.has_news, true)
		w.on_news()
		time.sleep(Pause)
	}
}
