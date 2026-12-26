package main

import "base:intrinsics"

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
