# ui

A small immediate-mode UI library. An app draws its whole screen every frame from its own
state; the library keeps only what has to survive between frames: which widget has the
mouse, animations, and the glyph atlas.

```text
app code ──► components ──► draw_* and interact ──► ui.Frame ──► backend ──► GPU
```

| File | What is in it |
|---|---|
| `rect.odin` | `Rect` and the cut procs, which are the whole layout system |
| `draw.odin` | `Rect_Instance`, the one struct that draws everything |
| `text.odin` | Text styles, glyph baking, `draw_text` |
| `ui.odin` | `begin`, `end`, `interact`, `focused_keys`, `animate` |
| `components.odin` | Button, toggle, slider, splitter |
| `text_field.odin` | One line of text to type into |
| `scroll.odin` | Scrolling content down or sideways, and the scroll bars |
| `panels.odin` | Side panels that open, close and resize, and their buttons |
| `theme.odin` | Colors |

The SDL GPU backend is `desktop/ui_renderer.odin`. The example is `desktop/demo.odin`, one
screen with every component, text style and color. On this branch the app shows a code editor
instead, which is an example of a larger screen.

`just test-ui` runs the tests, which need no window.

## Try something with it

Branch off `ui_library`, where the app is nothing but the demo:

```sh
git checkout -b my_experiment ui_library
```

Write a screen next to `demo.odin` and call it from `app_update_and_render` in
`desktop/app.odin`, in place of `demo_screen`. Its state goes in `App_State`. Keys reach
widgets through `ui.focused_keys`; `desktop/input.odin` has the list and the app-wide ones.

## One frame

```odin
ui.begin(&c, input, window_size, pixels_per_unit, dt)
settings_screen(&c, &app)
frame := ui.end(&c)

render(frame)              // the backend
sleep_for(frame.wake_after) // 0: next display frame. nil: until there is input
```

```odin
settings_screen :: proc(c: ^ui.Context, app: ^App) {
	screen := ui.Rect{{0, 0}, c.size}
	ui.draw_rect(c, screen, c.theme.background)

	area := ui.rect_inset(screen, {20, 20})
	row := ui.cut_top(&area, 24)
	ui.toggle(c, ui.id("loop"), ui.cut_right(&row, 40), &app.loop)
	ui.draw_text(c, row, .Body, c.theme.text, "Loop playback")

	ui.cut_top(&area, 12) // space
	if ui.button(c, ui.id("reset"), ui.cut_top(&area, 28), "Reset") {
		app_reset(app)
	}
}
```

## Drawing a graph

There is no graph component. Turn each value into a place on the screen and draw there:

```odin
line_graph :: proc(c: ^ui.Context, plot: ui.Rect, values: []f32, low, high: f32) {
	size := ui.rect_size(plot)
	previous: ui.Vec2
	for value, i in values {
		x := plot.min.x + size.x * f32(i) / f32(len(values) - 1)
		y := plot.max.y - size.y * (value - low) / (high - low) // y points down
		if i > 0 {
			ui.draw_line(c, previous, {x, y}, c.theme.accent, 2)
		}
		previous = {x, y}
	}
}
```

`demo.odin` on the `ui_library` branch also has bars, and a graph that shows the value under
the pointer.

## Things to know

- **Ids** name a widget across frames. Two widgets with the same id share hover, drags and
  animations. Rows of a list pass their index: `ui.id("row", i)`.
- **Overlap:** the first widget to call `interact` wins the mouse, while the last thing drawn
  is on top. So ask for input front to back.
- **Changes show up one frame later** when the part of the screen that shows them was already
  drawn. `interact` asks for that extra frame by itself. If something else changes state in
  the middle of a frame, call `request_frame`.
- **Strings** are read immediately, so `fmt.tprintf` is fine.
- **Keyboard:** call `take_focus` when a widget is clicked, and read `focused_keys` in it. Typed
  text and other keys arrive in one list, in order. `c.input.window_focused` says whether to
  show a caret at all.
- **Characters** outside ASCII are rasterized the first time they are drawn. One the font
  doesn't have, like most emoji, draws as □.
- **Images:** `draw_image` takes a texture made by the backend. The demo has none, so
  uploading one in `renderer_present_frame` is up to the app.
- **Limits** are constants (`MaxRects`, `MaxBatches`, `MaxAnimations`, `AtlasSize`) and all
  memory is allocated in `init`. Rects past the limit are dropped and counted in
  `Context.dropped_rects`.

## Writing a backend

Draw each batch in order: set the scissor to `clip`, bind the atlas and the batch's `image`,
and draw `count` instances from `first`, four vertices each. The two shaders in
`desktop/shaders/` do the rest. Upload the atlas when `atlas_version` changes.

## Not here

Content-sized layout, selecting text in a text field, moving the focus with Tab, text shaping and kerning, blur,
and accessibility. Each waits for a screen that needs it.
