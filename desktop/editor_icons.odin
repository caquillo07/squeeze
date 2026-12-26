package main

import "../core/ui"
import "core:strings"

// Small drawings made of lines, rings and rects, each inside about 20 by 20 units around a
// center.

IconColor :: ui.Color{137, 139, 144, 255}

Icon :: enum {
	Chevron_Down,
	Chevron_Right,
	Close,
	Check,
	More,
	More_Down,
	Folder,
	Folder_Small,
	Commits,
	Pull_Request,
	Branch,
	Modules,
	Structure,
	Services,
	Terminal,
	Problems,
	Bell,
	Database,
	Layers,
	Checklist,
	Gauge,
	Play,
	Bug,
	Spark,
	Search,
	Settings,
	Unlocked,
}

draw_icon :: proc(c: ^ui.Context, icon: Icon, center: ui.Vec2, color: ui.Color) {
	switch icon {
	case .Chevron_Down:
		icon_line(c, center, color, {{-3.5, -1.75}, {0, 1.75}, {3.5, -1.75}}, 1.1)
	case .Chevron_Right:
		icon_line(c, center, color, {{-1.75, -3.5}, {1.75, 0}, {-1.75, 3.5}}, 1.1)
	case .Close:
		icon_line(c, center, color, {{-3.5, -3.5}, {3.5, 3.5}}, 1)
		icon_line(c, center, color, {{-3.5, 3.5}, {3.5, -3.5}}, 1)
	case .Check:
		icon_line(c, center, color, {{-5, 0}, {-1.5, 3.5}, {5, -3.5}}, 2)
	case .More:
		for x in ([?]f32{-6, 0, 6}) {
			icon_dot(c, center + {x, 0}, color, 1.5)
		}
	case .More_Down:
		for y in ([?]f32{-5, 0, 5}) {
			icon_dot(c, center + {0, y}, color, 1.25)
		}
	case .Folder:
		icon_line(c, center, color, {{-8, 6}, {-8, -6}, {-3, -6}, {-1, -3.5}, {8, -3.5}, {8, 6}, {-8, 6}})
	case .Folder_Small:
		ui.draw_rect(c, {center - {6, 3}, center + {6, 5}}, ui.with_alpha(color, 0.25))
		icon_line(c, center, color, {{-6, 5}, {-6, -5}, {-2.5, -5}, {-0.5, -3}, {6, -3}, {6, 5}, {-6, 5}}, 1)
	case .Commits:
		icon_ring(c, center, color, 3.5)
		icon_line(c, center, color, {{-9, 0}, {-3.5, 0}})
		icon_line(c, center, color, {{3.5, 0}, {9, 0}})
	case .Pull_Request:
		icon_ring(c, center + {-5.5, -5.5}, color, 2.5)
		icon_ring(c, center + {-5.5, 5.5}, color, 2.5)
		icon_ring(c, center + {5.5, 5.5}, color, 2.5)
		icon_line(c, center, color, {{-5.5, -3}, {-5.5, 3}})
		icon_line(c, center, color, {{5.5, 3}, {5.5, -3}, {3, -5.5}, {0, -5.5}})
		icon_line(c, center, color, {{2.5, -8}, {0, -5.5}, {2.5, -3}})
	case .Branch:
		icon_ring(c, center + {-4, -5.5}, color, 2.25)
		icon_ring(c, center + {5, -3}, color, 2.25)
		icon_line(c, center, color, {{-4, -3.25}, {-4, 7.5}})
		icon_line(c, center, color, {{-4, 4}, {2.5, 3.5}, {5, 1.5}, {5, -0.75}})
	case .Modules:
		for y in ([?]f32{-7, 1}) {
			for x in ([?]f32{-7, 1}) {
				corner := center + {x, y}
				ui.draw_border(c, {corner, corner + 6}, color, 1.5, 1.5)
			}
		}
	case .Structure:
		ui.draw_border(c, {center + {-3, -8.5}, center + {8, -1.5}}, color, 1.5, 1.5)
		ui.draw_border(c, {center + {-3, 1.5}, center + {8, 8.5}}, color, 1.5, 1.5)
		icon_line(c, center, color, {{-8, -8}, {-8, 5}, {-3, 5}})
		icon_line(c, center, color, {{-8, -5}, {-3, -5}})
	case .Services:
		icon_line(c, center, color, {{-4.5, -8}, {4.5, -8}, {9, 0}, {4.5, 8}, {-4.5, 8}, {-9, 0}, {-4.5, -8}})
		icon_line(c, center, color, {{-2, -3.5}, {4, 0}, {-2, 3.5}, {-2, -3.5}})
	case .Terminal:
		ui.draw_border(c, {center - {9, 8}, center + {9, 8}}, color, 2, 1.5)
		icon_line(c, center, color, {{-5, -3}, {-2, 0}, {-5, 3}})
		icon_line(c, center, color, {{0, 3.5}, {5, 3.5}})
	case .Problems:
		icon_ring(c, center, color, 8.5)
		icon_line(c, center, color, {{0, -4}, {0, 1}})
		icon_dot(c, center + {0, 4}, color, 1.1)
	case .Bell:
		icon_line(c, center, color, {{-7.5, 5}, {-5.5, 2}, {-5.5, -2}, {-3.5, -6}, {0, -7.5}})
		icon_line(c, center, color, {{0, -7.5}, {3.5, -6}, {5.5, -2}, {5.5, 2}, {7.5, 5}, {-7.5, 5}})
		icon_line(c, center, color, {{-1.5, 8}, {1.5, 8}})
	case .Database:
		for y in ([?]f32{-8, -2.75, 2.5}) {
			corner := center + {-8, y}
			ui.draw_border(c, {corner, corner + {16, 5.5}}, color, 2.5, 1.5)
		}
	case .Layers:
		icon_line(c, center, color, {{0, -8}, {8, -4}, {0, 0}, {-8, -4}, {0, -8}})
		icon_line(c, center, color, {{-8, 0}, {0, 4}, {8, 0}})
		icon_line(c, center, color, {{-8, 4}, {0, 8}, {8, 4}})
	case .Checklist:
		for y in ([?]f32{-5.5, 0.5, 6.5}) {
			icon_line(c, center, color, {{-8, y - 1}, {-6.5, y + 0.5}, {-4, y - 2.5}})
			icon_line(c, center, color, {{-0.5, y - 1}, {8, y - 1}})
		}
	case .Gauge:
		icon_ring(c, center, color, 8.5)
		icon_line(c, center, color, {{0, 1.5}, {3.5, -3.5}})
		icon_dot(c, center + {0, 1.5}, color, 1.5)
	case .Play:
		icon_line(c, center, color, {{-4.5, -6.5}, {6.5, 0}, {-4.5, 6.5}, {-4.5, -6.5}})
	case .Bug:
		ui.draw_border(c, {center - {4, 5.5}, center + {4, 7}}, color, 4, 1.5)
		icon_line(c, center, color, {{-2.5, -5}, {-4, -8}})
		icon_line(c, center, color, {{2.5, -5}, {4, -8}})
		for y in ([?]f32{-2, 1, 4}) {
			icon_line(c, center, color, {{-7.5, y}, {-4, y}})
			icon_line(c, center, color, {{4, y}, {7.5, y}})
		}
	case .Spark:
		for direction in ([?]ui.Vec2{{1, 0}, {0, 1}, {0.7, 0.7}, {0.7, -0.7}}) {
			ui.draw_line(c, center - direction * 7, center + direction * 7, color, 1.5)
		}
	case .Search:
		icon_ring(c, center - 1.5, color, 6.5)
		icon_line(c, center, color, {{3.5, 3.5}, {8, 8}})
	case .Settings:
		// Sliders.
		for y, i in ([?]f32{-6, 0, 6}) {
			knob: f32 = -3 if i == 1 else 3
			icon_line(c, center, color, {{-8, y}, {knob - 2, y}})
			icon_line(c, center, color, {{knob + 2, y}, {8, y}})
			icon_ring(c, center + {knob, y}, color, 2.25)
		}
	case .Unlocked:
		ui.draw_border(c, {center - {5.5, 1}, center + {3.5, 6}}, color, 1.5, 1.2)
		icon_line(c, center, color, {{2, -1}, {2, -4.5}, {4, -6}, {6, -4.5}, {6, -2.5}}, 1.2)
	}
}

// Next to a name in the tree, the tab and the breadcrumbs.
draw_file_icon :: proc(c: ^ui.Context, name: string, center: ui.Vec2) {
	Blue :: ui.Color{57, 102, 168, 255}
	Purple :: ui.Color{150, 120, 200, 255}
	switch {
	case strings.has_suffix(name, ".odin"):
		icon_ring(c, center, Blue, 6.5, 1.2)
		icon_dot(c, center, Blue, 2)
	case strings.has_suffix(name, ".md"):
		box := ui.Rect{center - {8, 6}, center + {8, 6}}
		ui.draw_text(c, box, .Strong, {84, 138, 247, 255}, "M")
		icon_line(c, center + {6, 0}, {84, 138, 247, 255}, {{0, -4}, {0, 3.5}}, 1.2)
		icon_line(c, center + {6, 0}, {84, 138, 247, 255}, {{-2, 1.5}, {0, 3.5}, {2, 1.5}}, 1.2)
	case strings.has_suffix(name, ".json"):
		ui.draw_text(c, {center - {8, 7}, center + {8, 6}}, .Body, Purple, "{}", .Center)
	case:
		// A page with some text on it.
		ui.draw_border(c, {center - {5, 6.5}, center + {5, 6.5}}, IconColor, 1.5, 1)
		for y in ([?]f32{-3, 0, 3}) {
			icon_line(c, center, IconColor, {{-2.5, y}, {2.5, y}}, 1)
		}
	}
}

// Lines from each point to the next.
@(private = "file")
icon_line :: proc(c: ^ui.Context, center: ui.Vec2, color: ui.Color, points: []ui.Vec2, width: f32 = 1.5) {
	for i in 1 ..< len(points) {
		ui.draw_line(c, center + points[i - 1], center + points[i], color, width)
	}
}

@(private = "file")
icon_ring :: proc(c: ^ui.Context, center: ui.Vec2, color: ui.Color, radius: f32, width: f32 = 1.5) {
	ui.draw_border(c, {center - radius, center + radius}, color, radius, width)
}

@(private = "file")
icon_dot :: proc(c: ^ui.Context, center: ui.Vec2, color: ui.Color, radius: f32) {
	ui.draw_rect(c, {center - radius, center + radius}, color, radius)
}
