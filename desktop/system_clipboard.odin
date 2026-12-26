package main

import "core:strings"
import sdl "ext:odin-sdl3"

// Empty when there is no text on the clipboard.
system_clipboard :: proc() -> string {
	text := sdl.GetClipboardText()
	if text == nil {
		log_sdl_warn("failed to read the clipboard")
		return ""
	}
	defer sdl.free(text)
	return strings.clone_from_cstring(cstring(text), context.temp_allocator)
}

system_set_clipboard :: proc(text: string) -> bool {
	if !sdl.SetClipboardText(strings.clone_to_cstring(text, context.temp_allocator)) {
		log_sdl_warn("failed to write to the clipboard")
		return false
	}
	return true
}
