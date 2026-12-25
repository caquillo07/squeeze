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
	assert(init(c, regular, semibold, DarkTheme, context.temp_allocator) == nil)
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

@(test)
scroll_stops_at_the_end_of_its_content :: proc(t: ^testing.T) {
	c := test_context()
	view := Rect{{0, 0}, {100, 100}}
	s: Scroll
	scroll_frame :: proc(c: ^Context, view: Rect, s: ^Scroll, wheel: f32) -> Frame {
		begin(c, {mouse = {50, 50}, scroll = {0, wheel}}, TestSize, 1, 0.01)
		area := begin_scroll(c, view, 0, s)
		cut_top(&area, 250)
		end_scroll(c, view, s, area)
		return end(c)
	}
	// The first frame only measures, so it has to ask for a second one.
	frame := scroll_frame(c, view, &s, 0)
	testing.expect_value(t, s.content_height, 250)
	testing.expect_value(t, frame.wake_after, Maybe(f64)(0))

	scroll_frame(c, view, &s, -1000)
	testing.expect_value(t, s.offset, 150)
	frame = scroll_frame(c, view, &s, 1000)
	testing.expect_value(t, s.offset, 0)
	testing.expect_value(t, frame.wake_after, nil)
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
