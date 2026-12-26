package main

import "../core/ui"
import "core:log"
import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode"

// The files of a folder, as a list that can be opened and closed. The entries are in one
// array in the order they show up in: what is in a folder comes right after it. A folder is
// read from disk the first time it is opened, and not again.

TreeRowHeight :: 24
TreeIndent :: 19
TreeId :: "tree" // the name that has the focus

Tree :: struct {
	entries:       [dynamic]Tree_Entry, // the first one is the folder itself
	visible:       [dynamic]int, // the entries that are not in a closed folder
	selected:      int, // entry
	scroll:        ui.Scroll,
	show_selected: bool, // scroll to it on the next frame
}

Tree_Entry :: struct {
	path:      string,
	name:      string, // the last part of path
	depth:     int,
	is_folder: bool,
	is_open:   bool,
	was_read:  bool,
}

// Everything is allocated with the context's allocator and lives as long as the app.
tree_init :: proc(tree: ^Tree, folder: string) {
	append(
		&tree.entries,
		Tree_Entry{path = folder, name = folder[strings.last_index_byte(folder, '/') + 1:], is_folder = true},
	)
	tree_set_open(tree, 0, true)
}

tree_set_open :: proc(tree: ^Tree, entry: int, open: bool) {
	assert(tree.entries[entry].is_folder)
	tree.entries[entry].is_open = open
	if open && !tree.entries[entry].was_read {
		tree_read_folder(tree, entry)
	}

	clear(&tree.visible)
	hidden_below := max(int) // deeper than this is in a closed folder
	for e, i in tree.entries {
		if e.depth > hidden_below {
			continue
		}
		append(&tree.visible, i)
		hidden_below = max(int)
		if e.is_folder && !e.is_open {
			hidden_below = e.depth
		}
	}
}

@(private = "file")
tree_read_folder :: proc(tree: ^Tree, parent: int) {
	folder := tree.entries[parent]
	tree.entries[parent].was_read = true
	files, error := os.read_all_directory_by_path(folder.path, context.temp_allocator)
	if error != nil {
		log.warnf("can't read folder %s: %v", folder.path, error)
		return
	}

	found := make([dynamic]Tree_Entry, 0, len(files), context.temp_allocator)
	for file in files {
		if file.name == ".git" || file.name == ".DS_Store" {
			continue
		}
		path := strings.concatenate({folder.path, "/", file.name})
		append(
			&found,
			Tree_Entry {
				path = path,
				name = path[len(folder.path) + 1:],
				depth = folder.depth + 1,
				is_folder = file.type == .Directory || (file.type == .Symlink && os.is_directory(path)),
			},
		)
	}
	slice.sort_by(found[:], proc(a, b: Tree_Entry) -> bool {
		if a.is_folder != b.is_folder {
			return a.is_folder
		}
		return name_is_before(a.name, b.name)
	})
	inject_at(&tree.entries, parent + 1, ..found[:])
	if tree.selected > parent {
		tree.selected += len(found)
	}
}

// Without telling upper and lower case apart, unless that is the only difference.
@(private = "file")
name_is_before :: proc(a, b: string) -> bool {
	for i in 0 ..< min(len(a), len(b)) {
		x, y := unicode.to_lower(rune(a[i])), unicode.to_lower(rune(b[i]))
		if x != y {
			return x < y
		}
	}
	if len(a) != len(b) {
		return len(a) < len(b)
	}
	return a < b
}

// Returns the path of a file that was clicked, or "". The documents are for marking the files
// that are not saved.
tree_view :: proc(c: ^ui.Context, tree: ^Tree, area: ui.Rect, documents: []^Document) -> (clicked_file: string) {
	Text :: ui.Color{209, 211, 217, 255}
	Selected :: ui.Color{51, 53, 58, 255}
	SelectedUnfocused :: ui.Color{43, 45, 49, 255}
	Guide :: ui.Color{51, 53, 58, 255}

	id := ui.id(TreeId)
	for press in ui.focused_keys(c, id) {
		if file := tree_key(tree, press); file != "" {
			clicked_file = file
		}
	}
	if tree.show_selected {
		tree.show_selected = false
		if row, found := slice.binary_search(tree.visible[:], tree.selected); found {
			top := f32(row * TreeRowHeight)
			tree.scroll.offset = clamp(tree.scroll.offset, top + TreeRowHeight - ui.rect_size(area).y, top)
		}
	}

	height := f32(len(tree.visible) * TreeRowHeight)
	tree.scroll.content_height = height
	content := ui.begin_scroll(c, area, 0, &tree.scroll)
	first := int((area.min.y - content.min.y) / TreeRowHeight)
	last := min(first + int(ui.rect_size(area).y / TreeRowHeight) + 1, len(tree.visible) - 1)
	toggled := -1
	for row in first ..= last {
		index := tree.visible[row]
		entry := tree.entries[index]
		top := content.min.y + f32(row * TreeRowHeight)
		line := ui.Rect{{area.min.x, top}, {area.max.x, top + TreeRowHeight}}

		s := ui.interact(c, ui.id("tree_row", index), line)
		if s.pressed {
			tree.selected = index
			ui.take_focus(c, id)
		}
		if s.clicked {
			if entry.is_folder {
				toggled = index
			} else {
				clicked_file = entry.path
			}
		}

		if tree.selected == index {
			highlight := ui.Rect{{line.min.x + 11, top}, {line.max.x - 16, line.max.y}}
			ui.draw_rect(c, highlight, Selected if c.focus == id else SelectedUnfocused, 4)
		}
		// One line under every open folder this is in.
		for level in 0 ..< entry.depth {
			x := line.min.x + 20 + f32(level * TreeIndent)
			ui.draw_rect(c, {{x, top}, {x + 0.5, line.max.y}}, Guide)
		}
		left := line.min.x + f32(entry.depth * TreeIndent)
		middle := top + TreeRowHeight / 2
		if entry.is_folder {
			draw_icon(c, .Chevron_Down if entry.is_open else .Chevron_Right, {left + 20, middle}, IconColor)
			draw_icon(c, .Folder_Small, {left + 41, middle}, Text)
		} else {
			draw_file_icon(c, entry.name, {left + 41, middle})
		}
		color := Text
		for d in documents {
			if d.path == entry.path && document_is_unsaved(d) {
				color = UnsavedColor
			}
		}
		ui.draw_text(c, {{left + 52, top}, line.max}, .Body, color, entry.name)
	}
	content.min.y += height
	ui.end_scroll(c, area, &tree.scroll, content)

	// After the loop, because it changes the list.
	if toggled >= 0 {
		tree_set_open(tree, toggled, !tree.entries[toggled].is_open)
	}
	return clicked_file
}

// Returns the path of a file that Enter was pressed on, or "".
@(private = "file")
tree_key :: proc(tree: ^Tree, press: ui.Key_Press) -> string {
	entry := tree.entries[tree.selected]
	row, _ := slice.binary_search(tree.visible[:], tree.selected)
	#partial switch press.key {
	case .Up:
		tree.selected = tree.visible[max(row - 1, 0)]
	case .Down:
		tree.selected = tree.visible[min(row + 1, len(tree.visible) - 1)]
	case .Right:
		if entry.is_folder && !entry.is_open {
			tree_set_open(tree, tree.selected, true)
		}
	case .Left:
		if entry.is_folder && entry.is_open {
			tree_set_open(tree, tree.selected, false)
		} else {
			// To the folder it is in: the closest one before it that is less deep.
			for tree.selected > 0 && tree.entries[tree.selected].depth >= entry.depth {
				tree.selected -= 1
			}
		}
	case .Enter:
		if !entry.is_folder {
			return entry.path
		}
		tree_set_open(tree, tree.selected, !entry.is_open)
	case:
		return ""
	}
	tree.show_selected = true
	return ""
}
