// A small immediate-mode UI library. The app calls begin, draws the whole screen with
// procs from this package, and calls end. The result is a Frame: plain data that a
// backend turns into GPU work. See README.md.
//
// This package knows nothing about SDL, the GPU, or Squeeze.
package ui

import "core:math"
import "core:mem"
import stbtt "vendor:stb/truetype"

Context :: struct {
	// Set by begin; read them freely.
	input:           Input,
	size:            Vec2, // logical units
	scale:           f32, // pixels per logical unit
	dt:              f32, // seconds
	theme:           Theme,

	// Interaction
	hot:             Id, // under the mouse this frame
	active:          Id, // was pressed, and keeps the mouse until the button is up
	last_mouse:      Vec2,
	focus:           Id, // has the keyboard
	next_focus:      Id, // gets it at the next begin
	cursor:          Cursor,
	animations:      [MaxAnimations]Animation,
	animation_count: int,
	frame_index:     u64,
	wake_after:      Maybe(f64), // for the Frame

	// Drawing
	rects:           []Rect_Instance,
	rect_count:      int,
	batches:         []Batch,
	batch_count:     int,
	clip:            Rect,
	clips:           [MaxClips]Rect,
	clip_count:      int,
	discarded:       Rect_Instance,
	dropped_rects:   u64, // whole run; more than 0 means MaxRects or MaxBatches is too small

	// Text
	fonts:           [Font]stbtt.fontinfo,
	styles:          [Text_Style]Baked_Style,
	baked_scale:     f32,
	atlas:           []u8, // AtlasSize×AtlasSize, one byte of coverage per texel
	atlas_version:   u32, // goes up each time the atlas changes
	atlas_next:      [2]i32, // where the next glyph goes
	atlas_row:       i32, // height of the row it is in
	other_glyphs:    map[Glyph_Key]Glyph, // characters outside ASCII that were drawn
}

// What happened since the last frame. The app fills it from its window library.
Input :: struct {
	mouse:              Vec2, // logical units; far outside the window when the mouse left it
	mouse_down:         bool, // held now
	mouse_pressed:      bool, // went down since the last frame, even if it is up again
	mouse_clicks:       int, // 2 when that press was the second of a double-click, and so on
	scroll:             Vec2, // x: positive moves the view right. y: positive moves it up
	time:               f64, // seconds, counting from anywhere
	keys:               []Key_Press, // typed text and other keys, in order; read until end
	modifiers:          bit_set[Key_Modifier], // held now, for clicks; a Key_Press has its own
	window_focused:     bool, // the window gets the keyboard

	// The system's setting. Without it they only show up while scrolling.
	scroll_bars_always: bool,
}

Key_Press :: struct {
	key:       Key,
	modifiers: bit_set[Key_Modifier],
	character: rune, // for Character
}

// What an app does something with. Character is typed text, after the keyboard layout, dead
// keys and input methods. A letter key comes on top of that, for shortcuts.
Key :: enum {
	Character,
	Left,
	Right,
	Up,
	Down,
	Home,
	End,
	Page_Up,
	Page_Down,
	Backspace,
	Delete,
	Enter,
	Tab,
	Escape,
	A,
	B,
	C,
	D,
	F,
	O,
	R,
	S,
	U,
	V,
	W,
	X,
	Y,
	Z,
	Left_Bracket,
	Right_Bracket,
}

// Named by what they do, because that differs per system: Shortcut is Command on a Mac and
// Control elsewhere. Word, which makes the arrows jump, is Option on a Mac and Control
// elsewhere. Control is that key itself, on every system.
Key_Modifier :: enum {
	Shift,
	Shortcut,
	Word,
	Control,
}

Cursor :: enum {
	Arrow,
	Hand,
	Text,
	Resize_X,
	Resize_Y,
}

// Everything the backend and the app loop need. Borrowed from the Context: valid until
// the next begin.
Frame :: struct {
	size:          Vec2, // logical units
	scale:         f32, // pixels per logical unit
	rects:         []Rect_Instance,
	batches:       []Batch,
	atlas:         []u8,
	atlas_version: u32, // upload the atlas when this is not the version the GPU has
	cursor:        Cursor,
	wake_after:    Maybe(f64), // seconds until the next frame; nil sleeps until input
}

// Allocates everything the library will ever use. The font files must stay in memory;
// #load does that.
init :: proc(
	c: ^Context,
	regular_font, semibold_font, mono_font: []u8,
	theme: Theme,
	allocator := context.allocator,
) -> mem.Allocator_Error {
	c.theme = theme
	c.rects = make([]Rect_Instance, MaxRects, allocator) or_return
	c.batches = make([]Batch, MaxBatches, allocator) or_return
	c.atlas = make([]u8, AtlasSize * AtlasSize, allocator) or_return
	c.other_glyphs = make(map[Glyph_Key]Glyph, MaxOtherGlyphs, allocator) or_return

	// The fonts are compiled in, so a bad one is a broken build.
	regular_ok := stbtt.InitFont(&c.fonts[.Regular], raw_data(regular_font), 0)
	semibold_ok := stbtt.InitFont(&c.fonts[.Semibold], raw_data(semibold_font), 0)
	mono_ok := stbtt.InitFont(&c.fonts[.Mono], raw_data(mono_font), 0)
	assert(bool(regular_ok && semibold_ok && mono_ok), "embedded font is not a TrueType or OpenType file")
	return nil
}

begin :: proc(c: ^Context, input: Input, size: Vec2, scale: f32, dt: f64) {
	c.last_mouse = c.input.mouse
	c.input = input
	c.size = size
	c.scale = scale
	c.dt = f32(dt)
	c.frame_index += 1
	c.wake_after = nil

	c.hot = 0
	c.focus = c.next_focus
	c.cursor = .Arrow

	c.rect_count = 0
	c.batch_count = 0
	c.clip = {{0, 0}, size}

	if c.baked_scale != scale {
		c.baked_scale = scale
		bake_text(c)
	}
}

end :: proc(c: ^Context) -> Frame {
	assert(c.clip_count == 0, "push_clip without pop_clip")

	if !c.input.mouse_down {
		// The active widget may not have been drawn this frame, so it can't let go itself.
		c.active = 0
	}

	// Forget animations nobody asked about this frame.
	kept := 0
	for animation in c.animations[:c.animation_count] {
		if animation.frame_index == c.frame_index {
			c.animations[kept] = animation
			kept += 1
		}
	}
	c.animation_count = kept

	frame := Frame {
		size          = c.size,
		scale         = c.scale,
		rects         = c.rects[:c.rect_count],
		batches       = c.batches[:c.batch_count],
		atlas         = c.atlas,
		atlas_version = c.atlas_version,
		cursor        = c.cursor,
		wake_after    = c.wake_after,
	}
	return frame
}

// Asks for another frame right after this one. Call it when something changed after the
// part of the screen that shows it was already drawn. With a number of seconds, asks for one
// after that long, for something that goes away by itself.
request_frame :: proc(c: ^Context, after: f64 = 0) {
	c.wake_after = min(after, c.wake_after.? or_else after)
}

// ── Interaction ─────────────────────────────

// Names a widget across frames, so it can be hovered, dragged or animated. 0 is nobody.
Id :: distinct u64

// Index tells apart widgets that come from the same line of code, like rows of a list.
id :: proc(name: string, index := 0) -> Id {
	// FNV-1a
	hash: u64 = 0xcbf29ce484222325
	for i in 0 ..< len(name) {
		hash = (hash ~ u64(name[i])) * 0x100000001b3
	}
	hash = (hash ~ u64(index)) * 0x100000001b3
	return Id(hash)
}

Signal :: struct {
	hovered: bool,
	pressed: bool, // the button went down on it this frame
	held:    bool, // it has the mouse, wherever the pointer is now
	clicked: bool, // the button came up while still over it
}

// Where widgets overlap, the first one to ask wins, so call this for what is on top
// before what is under it.
interact :: proc(c: ^Context, id: Id, r: Rect, cursor: Cursor = .Arrow) -> Signal {
	s: Signal
	inside := rect_contains(rect_intersect(r, c.clip), c.input.mouse)
	mouse_is_free := c.active == 0 || c.active == id
	s.hovered = inside && c.hot == 0 && mouse_is_free
	if s.hovered {
		c.hot = id
		s.pressed = c.input.mouse_pressed
	}
	if s.pressed {
		c.active = id
	}
	s.held = c.active == id
	if s.held && !c.input.mouse_down {
		s.clicked = inside
		c.active = 0
	}
	if s.hovered || s.held {
		c.cursor = cursor
	}

	// A press, a drag or a release usually changes something drawn earlier this frame.
	moved := c.input.mouse != c.last_mouse
	if s.pressed || s.clicked || (s.held && moved) {
		request_frame(c)
	}
	return s
}

// ── Keyboard ────────────────────────────────

// Gives the keyboard to a widget until another one takes it. That happens at the next frame,
// so a key that moves the focus is not seen by both widgets.
take_focus :: proc(c: ^Context, id: Id) {
	if c.next_focus != id {
		c.next_focus = id
		request_frame(c)
	}
}

// The keys pressed since the last frame, for the widget that has the keyboard. Others get none.
focused_keys :: proc(c: ^Context, id: Id) -> []Key_Press {
	if c.focus != id {
		return nil
	}
	return c.input.keys
}

// ── Animation ───────────────────────────────

MaxAnimations :: 128

Animation :: struct {
	id:          Id,
	value:       f32,
	frame_index: u64, // last frame that asked for it
}

// Returns a value that eases toward target over a few frames, and keeps the app awake
// until it gets there. The first call for an id starts at the target.
animate :: proc(c: ^Context, id: Id, target: f32) -> f32 {
	for &animation in c.animations[:c.animation_count] {
		if animation.id != id {
			continue
		}
		animation.frame_index = c.frame_index
		// Covers most of the distance in about 0.15 s, whatever the frame rate.
		animation.value += (target - animation.value) * (1 - math.exp(-20 * c.dt))
		if abs(target - animation.value) < 0.002 {
			animation.value = target
		} else {
			request_frame(c)
		}
		return animation.value
	}
	if c.animation_count < MaxAnimations {
		c.animations[c.animation_count] = {id, target, c.frame_index}
		c.animation_count += 1
	}
	return target
}
