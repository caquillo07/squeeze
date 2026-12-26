package main

// Linux has no setting that every desktop shares.
system_always_shows_scroll_bars :: proc() -> bool {
	return false
}
