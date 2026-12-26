package ui

import "core:testing"

// These drive the library the way an app does: input in, Frame out, no window or GPU.

TestSize :: Vec2{400, 300}
TestButton :: Rect{{10, 10}, {110, 40}}
Outside :: Vec2{300, 200}
OnButton :: Vec2{50, 20}

@(private = "file")
test_context :: proc() -> ^Context {
	c := new(Context, context.temp_allocator)
	regular := #load("../../desktop/fonts/Inter-Regular.otf")
	semibold := #load("../../desktop/fonts/Inter-SemiBold.otf")
	mono := #load("../../desktop/fonts/JetBrainsMono-Medium.ttf")
	assert(init(c, regular, semibold, mono, DarkTheme, context.temp_allocator) == nil)
	return c
}

// One frame with a single button in it.
@(private = "file")
button_frame :: proc(c: ^Context, input: Input) -> (clicked: bool, frame: Frame) {
	begin(c, input, TestSize, 2, 1.0 / 60.0)
	clicked = button(c, id("test"), TestButton, "Test")
	return clicked, end(c)
}

@(test)
cuts_split_a_rect_without_gaps :: proc(t: ^testing.T) {
	r := Rect{{0, 0}, {100, 50}}
	left := cut_left(&r, 30)
	bottom := cut_bottom(&r, 20)
	testing.expect_value(t, left, Rect{{0, 0}, {30, 50}})
	testing.expect_value(t, bottom, Rect{{30, 30}, {100, 50}})
	testing.expect_value(t, r, Rect{{30, 0}, {100, 30}})

	// Asking for more than there is takes what there is.
	rest := cut_top(&r, 999)
	testing.expect_value(t, rest, Rect{{30, 0}, {100, 30}})
	testing.expect_value(t, rect_size(r).y, 0)
}

@(test)
button_clicks_on_release_over_it :: proc(t: ^testing.T) {
	c := test_context()
	clicked, _ := button_frame(c, {mouse = OnButton, mouse_down = true, mouse_pressed = true})
	testing.expect(t, !clicked, "clicked on press")
	clicked, _ = button_frame(c, {mouse = OnButton})
	testing.expect(t, clicked, "no click on release")
	clicked, _ = button_frame(c, {mouse = OnButton})
	testing.expect(t, !clicked, "clicked twice")
}

@(test)
button_ignores_a_release_elsewhere :: proc(t: ^testing.T) {
	c := test_context()
	button_frame(c, {mouse = OnButton, mouse_down = true, mouse_pressed = true})
	clicked, _ := button_frame(c, {mouse = Outside})
	testing.expect(t, !clicked)
}

// The loop sleeps, so a quick click can arrive as one batch of events.
@(test)
button_clicks_when_press_and_release_share_a_frame :: proc(t: ^testing.T) {
	c := test_context()
	clicked, _ := button_frame(c, {mouse = OnButton, mouse_pressed = true})
	testing.expect(t, clicked)
}

@(test)
idle_screen_goes_to_sleep :: proc(t: ^testing.T) {
	c := test_context()
	button_frame(c, {mouse = Outside})
	_, frame := button_frame(c, {mouse = OnButton})
	testing.expect_value(t, frame.wake_after, Maybe(f64)(0)) // the hover is fading in

	frames := 0
	for frame.wake_after != nil && frames < 120 {
		_, frame = button_frame(c, {mouse = OnButton})
		frames += 1
	}
	testing.expect(t, frames < 60, "the hover animation takes more than a second")
	testing.expect_value(t, frame.wake_after, nil)
}

@(test)
slider_follows_the_mouse_past_its_ends :: proc(t: ^testing.T) {
	c := test_context()
	r := Rect{{0, 0}, {214, 20}} // 200 units of travel
	value := 0.0
	drag :: proc(c: ^Context, r: Rect, value: ^f64, x: f32, pressed: bool) {
		begin(c, {mouse = {x, 10}, mouse_down = true, mouse_pressed = pressed}, TestSize, 1, 0.01)
		slider(c, id("slider"), r, value, 0, 10)
		end(c)
	}
	drag(c, r, &value, 107, true)
	testing.expect_value(t, value, 5)
	drag(c, r, &value, 9000, false)
	testing.expect_value(t, value, 10)
	drag(c, r, &value, -9000, false)
	testing.expect_value(t, value, 0)
}

TestView :: Rect{{0, 0}, {100, 100}}

// One frame with content of 250 in a view of 100.
@(private = "file")
scroll_frame :: proc(c: ^Context, s: ^Scroll, input: Input) -> (content: Rect, frame: Frame) {
	begin(c, input, TestSize, 1, 1.0 / 60.0)
	content = begin_scroll(c, TestView, 5, s)
	rest := content
	cut_top(&rest, 250)
	end_scroll(c, TestView, s, rest)
	return content, end(c)
}

@(test)
scroll_stops_at_the_end_of_its_content :: proc(t: ^testing.T) {
	c := test_context()
	s: Scroll
	// The first frame only measures, so it has to ask for a second one.
	_, frame := scroll_frame(c, &s, {mouse = {50, 50}})
	testing.expect_value(t, s.content_size, 250)
	testing.expect_value(t, frame.wake_after, Maybe(f64)(0))
	_, frame = scroll_frame(c, &s, {mouse = {50, 50}})
	testing.expect_value(t, frame.wake_after, nil)

	scroll_frame(c, &s, {mouse = {50, 50}, scroll = {0, -1000}})
	testing.expect_value(t, s.offset, 150)
	scroll_frame(c, &s, {mouse = {50, 50}, scroll = {0, 1000}})
	testing.expect_value(t, s.offset, 0)
}

@(test)
scroll_bar_fades_and_lets_the_app_sleep :: proc(t: ^testing.T) {
	c := test_context()
	s: Scroll
	scroll_frame(c, &s, {mouse = {50, 50}})
	testing.expect(t, !s.visible, "the bar is there before anything scrolls")

	input := Input {
		mouse  = {50, 50},
		scroll = {0, -1},
	}
	_, frame := scroll_frame(c, &s, input)
	testing.expect(t, s.visible)
	input.scroll = {}
	frames := 0
	for frame.wake_after != nil && frames < 120 {
		input.time += max(frame.wake_after.?, 1.0 / 60.0)
		_, frame = scroll_frame(c, &s, input)
		frames += 1
	}
	testing.expect(t, !s.visible, "the bar never goes away")
	testing.expect(t, frames < 60, "the app draws all the time while the bar is there")
}

@(test)
scroll_bar_drags_and_pages :: proc(t: ^testing.T) {
	c := test_context()
	s: Scroll
	scroll_frame(c, &s, {mouse = {50, 50}})
	scroll_frame(c, &s, {mouse = {50, 50}, scroll = {0, 1}}) // makes it visible
	scroll_frame(c, &s, {mouse = {50, 50}})

	// Down on the bar, then far past the end and back to where it was.
	scroll_frame(c, &s, {mouse = {94, 10}, mouse_down = true, mouse_pressed = true})
	testing.expect_value(t, s.offset, 0)
	scroll_frame(c, &s, {mouse = {94, 900}, mouse_down = true})
	testing.expect_value(t, s.offset, 150)
	scroll_frame(c, &s, {mouse = {94, 10}, mouse_down = true})
	testing.expect(t, abs(s.offset) < 0.01)
	scroll_frame(c, &s, {mouse = {94, 10}})

	// Below the bar.
	scroll_frame(c, &s, {mouse = {94, 90}, mouse_down = true, mouse_pressed = true})
	testing.expect(t, abs(s.offset - 100) < 0.01)
}

@(test)
scroll_sideways :: proc(t: ^testing.T) {
	c := test_context()
	s: Scroll
	frame :: proc(c: ^Context, s: ^Scroll, input: Input) {
		begin(c, input, TestSize, 1, 1.0 / 60.0)
		begin_scroll_sideways(c, TestView, s, 250)
		end_scroll_sideways(c, TestView, s)
		end(c)
	}
	// Mostly down is not sideways.
	frame(c, &s, {mouse = {50, 50}, scroll = {2, -3}})
	testing.expect_value(t, s.offset, 0)
	frame(c, &s, {mouse = {50, 50}, scroll = {1, 0}})
	testing.expect_value(t, s.offset, 24)
	frame(c, &s, {mouse = {50, 50}, scroll = {1000, 0}})
	testing.expect_value(t, s.offset, 150)

	// The bar is at the bottom.
	frame(c, &s, {mouse = {90, 94}, mouse_down = true, mouse_pressed = true})
	frame(c, &s, {mouse = {-900, 94}, mouse_down = true})
	testing.expect_value(t, s.offset, 0)
}

@(test)
scroll_bar_takes_room_when_it_is_always_there :: proc(t: ^testing.T) {
	c := test_context()
	s: Scroll
	input := Input {
		mouse              = Outside,
		scroll_bars_always = true,
	}
	scroll_frame(c, &s, input)
	content, frame := scroll_frame(c, &s, input)
	testing.expect_value(t, content.max.x, TestView.max.x - ScrollBarArea)
	testing.expect(t, s.visible)
	testing.expect_value(t, frame.wake_after, nil)

	content, _ = scroll_frame(c, &s, {mouse = Outside})
	testing.expect_value(t, content.max.x, TestView.max.x - 5)
}

@(test)
batches_split_only_for_clips_and_other_images :: proc(t: ^testing.T) {
	c := test_context()
	first, second := Texture(uintptr(1)), Texture(uintptr(2))
	begin(c, {mouse = Outside}, TestSize, 1, 0)
	draw_rect(c, TestButton, White)
	draw_text(c, TestButton, .Body, White, "text")
	draw_image(c, TestButton, first)
	draw_rect(c, TestButton, White)
	draw_image(c, TestButton, second)
	push_clip(c, TestButton)
	draw_rect(c, TestButton, White)
	pop_clip(c)
	frame := end(c)

	testing.expect_value(t, len(frame.batches), 3)
	testing.expect_value(t, frame.batches[0].image, first)
	testing.expect_value(t, frame.batches[1].image, second)
	testing.expect_value(t, frame.batches[2].clip, TestButton)
	covered := 0
	for batch in frame.batches {
		testing.expect_value(t, batch.first, covered)
		covered += batch.count
	}
	testing.expect_value(t, covered, len(frame.rects))
}

@(test)
too_many_rects_are_dropped_and_counted :: proc(t: ^testing.T) {
	c := test_context()
	begin(c, {}, TestSize, 1, 0)
	for _ in 0 ..< MaxRects + 5 {
		draw_rect(c, TestButton, White)
	}
	frame := end(c)
	testing.expect_value(t, len(frame.rects), MaxRects)
	testing.expect_value(t, c.dropped_rects, 5)
}

@(test)
a_character_outside_ascii_is_baked_once :: proc(t: ^testing.T) {
	c := test_context()
	draw :: proc(c: ^Context, text: string) -> Frame {
		begin(c, {}, TestSize, 2, 0)
		draw_text(c, TestButton, .Body, White, text)
		return end(c)
	}
	plain := draw(c, "ab").atlas_version
	first := draw(c, "aé").atlas_version
	testing.expect_value(t, first, plain + 1)
	testing.expect_value(t, draw(c, "éaé").atlas_version, first)

	// Characters the font doesn't have share one glyph.
	missing := draw(c, "漢").atlas_version
	testing.expect_value(t, missing, first + 1)
	frame := draw(c, "字漢")
	testing.expect_value(t, frame.atlas_version, missing)
	testing.expect_value(t, frame.rects[0].src, frame.rects[1].src)
}

@(test)
only_the_focused_widget_gets_keys :: proc(t: ^testing.T) {
	c := test_context()
	first, second := id("first"), id("second")
	keys := []Key_Press{{key = .Enter}}

	begin(c, {}, TestSize, 1, 0)
	take_focus(c, first)
	testing.expect_value(t, end(c).wake_after, Maybe(f64)(0))

	// Enter in the first widget moves the focus. The second must not see that same Enter.
	begin(c, {keys = keys}, TestSize, 1, 0)
	testing.expect_value(t, len(focused_keys(c, first)), 1)
	take_focus(c, second)
	testing.expect_value(t, len(focused_keys(c, second)), 0)
	end(c)

	begin(c, {keys = keys}, TestSize, 1, 0)
	testing.expect_value(t, len(focused_keys(c, first)), 0)
	testing.expect_value(t, len(focused_keys(c, second)), 1)
	end(c)
}

@(test)
scroll_reaches_the_end_of_very_long_content :: proc(t: ^testing.T) {
	c := test_context()
	Height :: 2_400_000 // 100,000 lines
	s: Scroll
	input := Input {
		mouse  = {50, 50},
		scroll = {0, -1e9},
	}
	for _ in 0 ..< 2 {
		begin(c, input, TestSize, 1, 1.0 / 60.0)
		rest := begin_scroll(c, TestView, 0, &s)
		cut_top(&rest, Height)
		end_scroll(c, TestView, &s, rest)
		end(c)
	}
	testing.expect_value(t, s.content_size, Height)
	testing.expect_value(t, s.offset, Height - 100)
}

@(test)
text_field_takes_keys :: proc(t: ^testing.T) {
	c := test_context()
	field: Text_Field
	area := Rect{{10, 10}, {60, 30}} // about eight characters
	press :: proc(c: ^Context, area: Rect, field: ^Text_Field, press: Key_Press) -> bool {
		@(static) keys: [1]Key_Press // the context points at it until the next begin
		keys[0] = press
		begin(c, {keys = keys[:], window_focused = true}, TestSize, 1, 0)
		changed := text_field(c, id("field"), area, field)
		end(c)
		return changed
	}
	begin(c, {}, TestSize, 1, 0)
	take_focus(c, id("field"))
	end(c)

	for character in "one two é" {
		testing.expect(t, press(c, area, &field, {character = character}))
	}
	testing.expect_value(t, string(field.text[:]), "one two é")
	testing.expect_value(t, field.caret, len(field.text))
	testing.expect(t, field.shift > 0, "the caret has to stay in view")

	testing.expect(t, press(c, area, &field, {key = .Backspace}))
	testing.expect_value(t, string(field.text[:]), "one two ")
	testing.expect(t, !press(c, area, &field, {key = .Left, modifiers = {.Word}}))
	testing.expect_value(t, field.caret, len("one "))
	testing.expect(t, press(c, area, &field, {key = .Backspace, modifiers = {.Word}}))
	testing.expect_value(t, string(field.text[:]), "two ")
	testing.expect(t, press(c, area, &field, {key = .Delete, modifiers = {.Word}}))
	testing.expect_value(t, string(field.text[:]), " ")
	testing.expect(t, !press(c, area, &field, {key = .Up}))
	testing.expect_value(t, field.shift, 0)

	// A paste loses its new lines, and what is too long.
	text_field_insert(&field, "a\nb\t")
	testing.expect_value(t, string(field.text[:]), "ab ")
	for _ in 0 ..< MaxFieldBytes {
		text_field_insert(&field, "é")
	}
	testing.expect_value(t, len(field.text), MaxFieldBytes - 1)

	// A click puts the caret between the closest two characters.
	text_field_clear(&field)
	text_field_insert(&field, "abc")
	x := area.min.x + text_width(c, .Body, "ab") + 1
	begin(c, {mouse = {x, 20}, mouse_pressed = true, mouse_down = true}, TestSize, 1, 0)
	text_field(c, id("field"), area, &field)
	end(c)
	testing.expect_value(t, field.caret, 2)
}

@(test)
typing_replaces_a_selected_field :: proc(t: ^testing.T) {
	field: Text_Field
	fill :: proc(field: ^Text_Field) {
		text_field_clear(field)
		text_field_insert(field, "old")
		text_field_key(field, {key = .A, modifiers = {.Shortcut}})
	}
	Try :: struct {
		press: Key_Press,
		text:  string,
		caret: int,
	}
	for try in ([]Try{{{character = 'x'}, "x", 1}, {{key = .Backspace}, "", 0}, {{key = .Left}, "old", 0}, {{key = .Right}, "old", 3}}) {
		fill(&field)
		testing.expect(t, field.is_selected)
		changed := text_field_key(&field, try.press)
		testing.expect_value(t, changed, try.text != "old")
		testing.expect_value(t, string(field.text[:]), try.text)
		testing.expect_value(t, field.caret, try.caret)
		testing.expect(t, !field.is_selected)
	}
}
