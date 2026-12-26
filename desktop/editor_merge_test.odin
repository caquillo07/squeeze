package main

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"

// Two sides that change the same text, and what comes out.

@(private = "file")
make_changes :: proc(text: string, changes: []Change) -> string {
	builder := strings.builder_make(context.temp_allocator)
	at := 0
	for change in changes {
		strings.write_string(&builder, text[at:change.low])
		strings.write_string(&builder, change.text)
		at = change.high
	}
	strings.write_string(&builder, text[at:])
	return strings.to_string(builder)
}

@(test)
merging_two_sides :: proc(t: ^testing.T) {
	Case :: struct {
		base, mine, theirs, merged: string, // in merged, [ | ] are the lines around a conflict
	}
	cases := []Case {
		{"a\nb\nc\n", "a\nb\nc\n", "a\nX\nc\n", "a\nX\nc\n"},
		{"a\nb\nc\n", "a\nX\nc\n", "a\nb\nc\n", "a\nX\nc\n"},
		{"a\nb\nc\n", "X\nb\nc\n", "a\nb\nY\n", "X\nb\nY\n"},
		{"", "", "a\nb\n", "a\nb\n"},
		{"a\n", "a\nmine\n", "", "mine\n"},
		// The same change on both sides is one change.
		{"a\nb\nc\n", "a\nX\nc\n", "a\nX\nc\n", "a\nX\nc\n"},
		// Lines right next to each other.
		{"a\nb\nc\n", "a\nX\nc\n", "a\nb\nY\n", "a\nX\nY\n"},
		{"a\nb\nc\n", "a\nX\nc\n", "a\nnew\nb\nc\n", "a\nnew\nX\nc\n"},
		{"a\nb\nc\n", "a\nX\nc\n", "a\nb\nnew\nc\n", "a\nX\nnew\nc\n"},
		// The same lines.
		{"a\nb\nc\n", "a\nX\nc\n", "a\nY\nc\n", "a\n[\nX\n|\nY\n]\nc\n"},
		{"a\nb\n", "a\nX\nb\n", "a\nY\nb\n", "a\n[\nX\n|\nY\n]\nb\n"},
		{"a\nb\nc\n", "a\nc\n", "a\nY\nc\n", "a\n[\n|\nY\n]\nc\n"},
		{"a\nb\nc\n", "a\nX\nc\n", "a\nc\n", "a\n[\nX\n|\n]\nc\n"},
		// Only the part that differs has to be picked.
		{"a\nb\n", "a\nsame\nX\nb\n", "a\nsame\nY\nb\n", "a\nsame\n[\nX\n|\nY\n]\nb\n"},
		// No \n at the end of the file.
		{"a\nb", "a\nb2", "A\nb", "A\nb2"},
		{"a\nb", "a\nX", "a\nY", "a\n[\nX\n|\nY\n]\n"},
		// They change their side of a conflict again. Ours is still there.
		{"a\nY\nc\n", "a\n[\nX\n|\nY\n]\nc\n", "a\nZ\nc\n", "a\n[\nX\n|\nZ\n]\nc\n"},
		{"a\nY\nc\n", "a\n[\nX\n|\nY\n]\nc\n", "a\nc\n", "a\n[\nX\n|\n]\nc\n"},
		{"a\nc\n", "a\n[\nX\n|\n]\nc\n", "a\nZ\nc\n", "a\n[\nX\n|\nZ\n]\nc\n"},
		{"a\nY\nc\n", "a\n[\nX\n|\nY\n]\nc\n", "a\nY\nC\n", "a\n[\nX\n|\nY\n]\nC\n"},
		// And then it is what we had.
		{"a\nY\nc\n", "a\n[\nX\n|\nY\n]\nc\n", "a\nX\nc\n", "a\nX\nc\n"},
		// Our edit on their side is not lost either.
		{"a\nY\nc\n", "a\n[\nX\n|\nY!\n]\nc\n", "a\nZ\nc\n", "a\n[\nX\nY!\n|\nZ\n]\nc\n"},
	}
	spell_out :: proc(text: string) -> string {
		lines := strings.split_lines(text, context.temp_allocator)
		for &line in lines {
			switch line {
			case "[":
				line = ConflictStart
			case "|":
				line = ConflictMiddle
			case "]":
				line = ConflictEnd
			}
		}
		return strings.join(lines, "\n", context.temp_allocator)
	}
	for c in cases {
		mine := spell_out(c.mine)
		changes, _ := merge_texts(c.base, mine, c.theirs)
		merged := make_changes(mine, changes)
		testing.expectf(t, merged == spell_out(c.merged), "%q %q %q gives %q", c.base, c.mine, c.theirs, merged)
	}
}

@(test)
merging_changes_no_more_than_needed :: proc(t: ^testing.T) {
	changes, _ := merge_texts("a\nüber x\nc\n", "a\nüber x\nc\n", "a\nöber x!\nc\n")
	testing.expect_value(t, len(changes), 1)
	testing.expect_value(t, changes[0].low, 2) // the first byte of ü and ö is the same, but not half of it
	changes, _ = merge_texts("f(a)\ng(b)\n", "f(a)\ng(b)\n", "f(aa)\ng(bb)\n")
	testing.expect_value(t, len(changes), 2)
	testing.expect_value(t, changes[0].high - changes[0].low + changes[1].high - changes[1].low, 0)
}

// Many rounds, with both sides changing things and the conflicts staying there. Every word that
// somebody writes is a new one, so it's easy to see what got lost.
@(test)
merging_loses_nothing :: proc(t: ^testing.T) {
	word :: proc(count: ^int, prefix: string) -> string {
		count^ += 1
		return fmt.tprintf("%s%d", prefix, count^)
	}
	// Puts words in a few places. The user only adds, the others also take lines out.
	edit :: proc(text: string, count: ^int, is_user: bool) -> string {
		lines: [dynamic]string
		lines.allocator = context.temp_allocator
		append(&lines, ..strings.split_lines_after(text, context.temp_allocator))
		if lines[len(lines) - 1] == "" {
			pop(&lines)
		}
		for _ in 0 ..< rand.int_max(4) {
			at := rand.int_max(len(lines) + 1)
			switch kind := rand.int_max(3); {
			case kind == 0 || at == len(lines):
				inject_at(&lines, at, fmt.tprintf("%s\n", word(count, "user" if is_user else "disk")))
			case kind == 1 && !is_user:
				ordered_remove(&lines, at)
			case strings.has_prefix(lines[at], "<<<") ||
			     strings.has_prefix(lines[at], "===") ||
			     strings.has_prefix(lines[at], ">>>"):
			case:
				line := strings.trim_suffix(lines[at], "\n")
				lines[at] = fmt.tprintf("%s %s\n", line, word(count, "user" if is_user else "disk"))
			}
		}
		return strings.concatenate(lines[:], context.temp_allocator)
	}
	// What is left when theirs is picked everywhere, and what the user wrote is taken out.
	without_user :: proc(text: string) -> string {
		builder := strings.builder_make(context.temp_allocator)
		is_ours := false
		for line in strings.split_lines_after(text, context.temp_allocator) {
			switch line {
			case ConflictStart + "\n":
				is_ours = true
				continue
			case ConflictMiddle + "\n":
				is_ours = false
				continue
			case ConflictEnd + "\n":
				continue
			}
			if is_ours || line == "" || strings.has_prefix(line, "user") {
				continue
			}
			words := strings.fields(line, context.temp_allocator)
			for w, i in words {
				if !strings.has_prefix(w, "user") {
					if i > 0 {
						strings.write_byte(&builder, ' ')
					}
					strings.write_string(&builder, w)
				}
			}
			strings.write_byte(&builder, '\n')
		}
		return strings.to_string(builder)
	}

	conflicts := 0
	for _ in 0 ..< 300 {
		count := 0
		base := edit("", &count, false)
		mine := base
		for _ in 0 ..< 10 {
			mine = edit(mine, &count, true)
			theirs := edit(base, &count, false)
			changes, new_conflicts := merge_texts(base, mine, theirs)
			merged := make_changes(mine, changes)
			conflicts += new_conflicts
			ok := testing.expectf(t, without_user(merged) == theirs, "%q %q %q gives %q", base, mine, theirs, merged)
			for w in strings.fields(mine, context.temp_allocator) {
				if strings.has_prefix(w, "user") {
					ok &&= testing.expectf(t, strings.contains(merged, w), "%s is gone from %q", w, merged)
				}
			}
			if !ok {
				return
			}
			base, mine = theirs, merged
		}
	}
	testing.expect(t, conflicts > 100)
}
