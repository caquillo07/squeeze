package main

import "core:strings"

// Puts together what two sides did to the same text: what was typed here, and what another
// program wrote to the file meanwhile. Text in and changes out: no files, no Document.
//
// It goes by whole lines. The text that both sides started from is compared with each of them.
// What only they changed becomes changes to our text. Where both changed the same lines, both
// versions go into the text with a line above, between and below them, as Git does. Nothing is
// left out.

// Text to put in place of the bytes low to high.
Change :: struct {
	low, high: int,
	text:      string,
}

// These are lines of the text like any other. They have to go before it can be saved.
ConflictStart :: "<<<<<<< yours, not saved"
ConflictMiddle :: "======="
ConflictEnd :: ">>>>>>> on disk"

// Returns the changes that bring theirs into mine, in order. Their places are in mine as it is,
// so before any of them is made.
merge_texts :: proc(
	base, mine, theirs: string,
	allocator := context.temp_allocator,
) -> (
	changes: []Change,
	conflicts: int,
) {
	context.allocator = allocator
	m: Merge

	// Most of it is the same in all three. The rest only looks at what is not.
	skipped, kept := 0, len(mine)
	{
		same := min(len(base), len(mine), len(theirs))
		start := 0
		for start < same && base[start] == mine[start] && mine[start] == theirs[start] {
			start += 1
		}
		skipped = strings.last_index_byte(mine[:start], '\n') + 1

		same -= skipped
		end := 0
		for end < same {
			b := mine[len(mine) - 1 - end]
			if base[len(base) - 1 - end] != b || theirs[len(theirs) - 1 - end] != b {
				break
			}
			end += 1
		}
		line_end := strings.index_byte(mine[len(mine) - end:], '\n')
		end = end - line_end - 1 if line_end >= 0 else 0
		kept = len(mine) - end
		m.base = split_lines(base[skipped:len(base) - end])
		m.mine = split_lines(mine[skipped:kept])
		m.theirs = split_lines(theirs[skipped:len(theirs) - end])
		m.offset = skipped
	}

	numbers := make(map[string]int)
	base_numbers := number_lines(&numbers, m.base)
	mine_numbers := number_lines(&numbers, m.mine)
	theirs_numbers := number_lines(&numbers, m.theirs)
	hide_our_side_of_conflicts(m.mine, mine_numbers)

	ours := compare_lines(base_numbers, mine_numbers)
	ours = join_conflicts(m.mine, ours)
	shift := 0 // from a line in base to the same one in mine
	next := 0 // in ours
	hunks := compare_lines(base_numbers, theirs_numbers)
	for i := 0; i < len(hunks); i += 1 {
		hunk := hunks[i]
		for next < len(ours) && ours[next].high <= hunk.low && !hunks_overlap(ours[next], hunk) {
			shift += hunk_growth(ours[next])
			next += 1
		}
		if next == len(ours) || !hunks_overlap(ours[next], hunk) {
			take_theirs(&m, hunk, hunk.low + shift)
			continue
		}

		// Both changed the same lines. Take in everything that overlaps, from both sides.
		low, high := min(ours[next].low, hunk.low), max(ours[next].high, hunk.high)
		mine_low := low + shift
		theirs_low := hunk.other_low - (hunk.low - low)
		theirs_shift := hunk.other_high - hunk.high
		shift += hunk_growth(ours[next])
		next += 1
		for {
			region := Hunk {
				low  = low,
				high = high,
			}
			if next < len(ours) && hunks_overlap(ours[next], region) {
				high = max(high, ours[next].high)
				shift += hunk_growth(ours[next])
				next += 1
			} else if i + 1 < len(hunks) && hunks_overlap(hunks[i + 1], region) {
				i += 1
				high = max(high, hunks[i].high)
				theirs_shift = hunks[i].other_high - hunks[i].high
			} else {
				break
			}
		}
		if keep_both(&m, low, high, mine_low, high + shift, theirs_low, high + theirs_shift) {
			conflicts += 1
		}
	}
	return m.changes[:], conflicts
}

@(private = "file")
Merge :: struct {
	base, mine, theirs: []string, // lines, with their \n
	offset:             int, // where these lines of mine start in the whole text
	changes:            [dynamic]Change,
}

// A few lines of base, and the lines that the other side has there. Both can be empty.
@(private = "file")
Hunk :: struct {
	low, high:             int, // in base
	other_low, other_high: int,
}

// How many lines more the other side has after it.
@(private = "file")
hunk_growth :: proc(h: Hunk) -> int {
	return (h.other_high - h.other_low) - (h.high - h.low)
}

// Next to each other is fine, except for two that put something in at the same place: nobody
// can say which goes first.
@(private = "file")
hunks_overlap :: proc(a, b: Hunk) -> bool {
	if a.low == a.high && b.low == b.high {
		return a.low == b.low
	}
	return a.low < b.high && b.low < a.high
}

// Where a line of mine starts in the whole text.
@(private = "file")
offset_in_mine :: proc(m: ^Merge, line: int) -> int {
	if len(m.mine) == 0 {
		return m.offset
	}
	if line == len(m.mine) {
		last := m.mine[line - 1]
		return m.offset + int(uintptr(raw_data(last)) - uintptr(raw_data(m.mine[0]))) + len(last)
	}
	return m.offset + int(uintptr(raw_data(m.mine[line])) - uintptr(raw_data(m.mine[0])))
}

// Lines that only they changed.
@(private = "file")
take_theirs :: proc(m: ^Merge, hunk: Hunk, mine_line: int) {
	old, new := m.base[hunk.low:hunk.high], m.theirs[hunk.other_low:hunk.other_high]
	if len(old) == len(new) {
		// Line by line, so a caret on one of them stays where it is in the line.
		for line, i in old {
			add_change(m, offset_in_mine(m, mine_line + i), line, new[i])
		}
		return
	}
	add_change(m, offset_in_mine(m, mine_line), strings.concatenate(old), strings.concatenate(new))
}

// Only what is really different, for the same reason.
@(private = "file")
add_change :: proc(m: ^Merge, at: int, old, new: string) {
	is_inside_character :: proc(text: string, at: int) -> bool {
		return at < len(text) && text[at] & 0xC0 == 0x80
	}
	if old == new {
		return
	}
	size := min(len(old), len(new))
	start := 0
	for start < size && old[start] == new[start] {
		start += 1
	}
	for start > 0 && (is_inside_character(old, start) || is_inside_character(new, start)) {
		start -= 1
	}
	end := 0
	for end < size - start && old[len(old) - 1 - end] == new[len(new) - 1 - end] {
		end += 1
	}
	for end > 0 && is_inside_character(old, len(old) - end) {
		end -= 1
	}
	append(&m.changes, Change{at + start, at + len(old) - end, new[start:len(new) - end]})
}

// Lines that both changed. Returns false when they did the same, so there is nothing to pick.
@(private = "file")
keep_both :: proc(m: ^Merge, low, high, mine_low, mine_high, theirs_low, theirs_high: int) -> bool {
	mine, theirs := m.mine[mine_low:mine_high], m.theirs[theirs_low:theirs_high]
	from, to := offset_in_mine(m, mine_low), offset_in_mine(m, mine_high)

	old_conflict, has_old := find_conflict(mine, 0)
	if has_old {
		is_all_of_it := old_conflict.start == 0 && old_conflict.end == len(mine) - 1
		theirs_text := strings.concatenate(theirs)
		ours: [dynamic]string
		base_text := strings.concatenate(m.base[low:high])
		conflict := old_conflict
		line := 0
		for {
			end := conflict.start if has_old else len(mine)
			append(&ours, ..mine[line:end])
			if !has_old {
				break
			}
			append(&ours, ..mine[conflict.start + 1:conflict.middle])
			was_theirs := mine[conflict.middle + 1:conflict.end]
			if !strings.contains(base_text, strings.concatenate(was_theirs)) {
				append(&ours, ..was_theirs) // not just what was on disk, so it was edited here
				is_all_of_it = false
			}
			line = conflict.end + 1
			conflict, has_old = find_conflict(mine, line)
		}
		ours_text := strings.concatenate(ours[:])
		if ours_text == theirs_text {
			append(&m.changes, Change{from, to, theirs_text})
			return false
		}
		if is_all_of_it {
			// They changed their side once more. Ours stays as it is, with the caret in it.
			from = offset_in_mine(m, mine_low + old_conflict.middle + 1)
			to = offset_in_mine(m, mine_low + old_conflict.end)
			append(&m.changes, Change{from, to, with_new_line(theirs_text)})
			return true
		}
		text := strings.concatenate(
			{
				ConflictStart + "\n",
				with_new_line(ours_text),
				ConflictMiddle + "\n",
				with_new_line(theirs_text),
				ConflictEnd + "\n",
			},
		)
		append(&m.changes, Change{from, to, text})
		return true
	}

	// What is the same at the start and the end needs no picking.
	for len(mine) > 0 && len(theirs) > 0 && mine[0] == theirs[0] {
		from += len(mine[0])
		mine, theirs = mine[1:], theirs[1:]
	}
	for len(mine) > 0 && len(theirs) > 0 && mine[len(mine) - 1] == theirs[len(theirs) - 1] {
		to -= len(mine[len(mine) - 1])
		mine, theirs = mine[:len(mine) - 1], theirs[:len(theirs) - 1]
	}
	if len(mine) == 0 && len(theirs) == 0 {
		return false
	}
	// The last line of a file can be without its \n, and here it needs one.
	new_line := "\n" if len(mine) > 0 && !strings.has_suffix(mine[len(mine) - 1], "\n") else ""
	theirs_text := with_new_line(strings.concatenate(theirs))
	append(&m.changes, Change{from, from, ConflictStart + "\n"})
	append(
		&m.changes,
		Change{to, to, strings.concatenate({new_line, ConflictMiddle + "\n", theirs_text, ConflictEnd + "\n"})},
	)
	return true
}

@(private = "file")
with_new_line :: proc(text: string) -> string {
	if text == "" || strings.has_suffix(text, "\n") {
		return text
	}
	return strings.concatenate({text, "\n"})
}

// ── Conflicts that are in the text already ──

// The three lines around the two versions.
Conflict :: struct {
	start, middle, end: int,
}

Conflict_Search :: struct {
	start, middle: int, // so far; 0 is none, and otherwise one more than the line
}

// Give it one line after another, without the \n. Returns true at the last line of a conflict.
conflict_line :: proc(search: ^Conflict_Search, line: int, text: string) -> (conflict: Conflict, is_end: bool) {
	// The first byte says no to nearly all of them.
	if len(text) == 0 || (text[0] != '<' && text[0] != '=' && text[0] != '>') {
		return {}, false
	}
	switch text {
	case ConflictStart:
		search.start, search.middle = line + 1, 0
	case ConflictMiddle:
		if search.start > 0 && search.middle == 0 {
			search.middle = line + 1
		}
	case ConflictEnd:
		if search.middle > 0 {
			conflict = {search.start - 1, search.middle - 1, line}
			search^ = {}
			return conflict, true
		}
	}
	return {}, false
}

@(private = "file")
find_conflict :: proc(lines: []string, from: int) -> (conflict: Conflict, found: bool) {
	search: Conflict_Search
	for i in from ..< len(lines) {
		conflict, found = conflict_line(&search, i, strings.trim_suffix(lines[i], "\n"))
		if found {
			return conflict, true
		}
	}
	return {}, false
}

// Our side of a conflict and the lines around it are not on disk, even when a line of it looks
// like one that is. Numbers that nothing else has make sure that compare_lines sees that.
@(private = "file")
hide_our_side_of_conflicts :: proc(lines: []string, numbers: []int) {
	unique := -1
	line := 0
	for {
		conflict := find_conflict(lines, line) or_break
		for i in conflict.start ..= conflict.middle {
			numbers[i] = unique
			unique -= 1
		}
		numbers[conflict.end] = unique
		unique -= 1
		line = conflict.end + 1
	}
}

// Makes one hunk of everything between the first and the last line of a conflict. Then a change
// to their side of it overlaps with it, and goes to keep_both.
@(private = "file")
join_conflicts :: proc(lines: []string, hunks: []Hunk) -> []Hunk {
	conflict, found := find_conflict(lines, 0)
	if !found {
		return hunks
	}
	joined: [dynamic]Hunk
	for hunk in hunks {
		for found && conflict.end < hunk.other_low {
			conflict, found = find_conflict(lines, conflict.end + 1)
		}
		last := len(joined) - 1
		if found && last >= 0 && joined[last].other_high > conflict.start {
			joined[last].high, joined[last].other_high = hunk.high, hunk.other_high
		} else {
			append(&joined, hunk)
		}
	}
	return joined[:]
}

// ── Comparing ───────────────────────────────

@(private = "file")
split_lines :: proc(text: string) -> []string {
	lines := make([dynamic]string, 0, strings.count(text, "\n") + 1)
	rest := text
	for rest != "" {
		end := strings.index_byte(rest, '\n')
		size := end + 1 if end >= 0 else len(rest)
		append(&lines, rest[:size])
		rest = rest[size:]
	}
	return lines[:]
}

// The same number for the same line, so that comparing two of them is cheap.
@(private = "file")
number_lines :: proc(numbers: ^map[string]int, lines: []string) -> []int {
	result := make([]int, len(lines))
	for line, i in lines {
		number, found := numbers[line]
		if !found {
			number = len(numbers)
			numbers[line] = number
		}
		result[i] = number
	}
	return result
}

@(private = "file")
Compare :: struct {
	base, other:                 []int,
	base_changed, other_changed: []bool,
	forward, backward:           []int, // for find_middle
}

// More lines than this in or out, and find_middle takes a good split instead of the best one.
// Otherwise two large files with nothing in common would take forever.
@(private = "file")
MaxCompareSteps :: 256

@(private = "file")
compare_lines :: proc(base, other: []int) -> []Hunk {
	c := Compare {
		base          = base,
		other         = other,
		base_changed  = make([]bool, len(base)),
		other_changed = make([]bool, len(other)),
		forward       = make([]int, 2 * MaxCompareSteps + 3),
		backward      = make([]int, 2 * MaxCompareSteps + 3),
	}
	compare_range(&c, 0, len(base), 0, len(other))

	hunks: [dynamic]Hunk
	x, y := 0, 0
	for x < len(base) || y < len(other) {
		hunk := Hunk {
			low       = x,
			other_low = y,
		}
		for x < len(base) && c.base_changed[x] {
			x += 1
		}
		for y < len(other) && c.other_changed[y] {
			y += 1
		}
		hunk.high, hunk.other_high = x, y
		if hunk.low < x || hunk.other_low < y {
			append(&hunks, hunk)
		}
		x += 1 // the same on both sides
		y += 1
	}
	return hunks[:]
}

// Marks the lines that are only on one side. Skips what is the same at the start and the end,
// and splits what is left in two.
@(private = "file")
compare_range :: proc(c: ^Compare, base_low, base_high, other_low, other_high: int) {
	x_low, x_high, y_low, y_high := base_low, base_high, other_low, other_high
	for {
		for x_low < x_high && y_low < y_high && c.base[x_low] == c.other[y_low] {
			x_low += 1
			y_low += 1
		}
		for x_low < x_high && y_low < y_high && c.base[x_high - 1] == c.other[y_high - 1] {
			x_high -= 1
			y_high -= 1
		}
		if x_low == x_high || y_low == y_high {
			for &changed in c.base_changed[x_low:x_high] {
				changed = true
			}
			for &changed in c.other_changed[y_low:y_high] {
				changed = true
			}
			return
		}
		x, y := find_middle(c, c.base[x_low:x_high], c.other[y_low:y_high])
		compare_range(c, x_low, x_low + x, y_low, y_low + y)
		x_low += x
		y_low += y
	}
}

// A place in the middle of the shortest way from a to b, where a step takes a line out or puts
// one in, and lines that are the same are free. This is Myers' algorithm from 1986: search from
// both ends at once, one step at a time, until the two meet.
//
// On diagonal k, x - y is k. forward[k] is the furthest x that can be reached on it. backward is
// the same from the other end, where x and y count from there.
@(private = "file")
find_middle :: proc(c: ^Compare, a, b: []int) -> (x, y: int) {
	Zero :: MaxCompareSteps + 1 // where diagonal 0 is in the arrays
	steps := min((len(a) + len(b) + 1) / 2, MaxCompareSteps)
	forward := c.forward[Zero - steps - 1:Zero + steps + 2]
	backward := c.backward[Zero - steps - 1:Zero + steps + 2]
	zero := steps + 1
	for i in 0 ..< len(forward) {
		forward[i], backward[i] = -1, -1
	}
	forward[zero + 1], backward[zero + 1] = 0, 0
	difference := len(a) - len(b) // diagonal k is difference - k from the other end
	is_odd := difference % 2 != 0

	// The first and the last diagonals that are still inside.
	forward_low, forward_high, backward_low, backward_high := 0, 0, 0, 0
	for step in 0 ..= steps {
		for k := -step + forward_low; k <= step - forward_high; k += 2 {
			at_x := next_on_diagonal(forward, zero + k, k == -step, k == step)
			at_y := at_x - k
			for at_x < len(a) && at_y < len(b) && a[at_x] == b[at_y] {
				at_x += 1
				at_y += 1
			}
			forward[zero + k] = at_x
			if at_x > len(a) {
				forward_high += 2
			} else if at_y > len(b) {
				forward_low += 2
			} else if other := zero + difference - k; is_odd && other >= 0 && other < len(backward) {
				if backward[other] >= 0 && at_x + backward[other] >= len(a) {
					return at_x, at_y
				}
			}
		}
		for k := -step + backward_low; k <= step - backward_high; k += 2 {
			at_x := next_on_diagonal(backward, zero + k, k == -step, k == step)
			at_y := at_x - k
			for at_x < len(a) && at_y < len(b) && a[len(a) - 1 - at_x] == b[len(b) - 1 - at_y] {
				at_x += 1
				at_y += 1
			}
			backward[zero + k] = at_x
			if at_x > len(a) {
				backward_high += 2
			} else if at_y > len(b) {
				backward_low += 2
			} else if other := zero + difference - k; !is_odd && other >= 0 && other < len(forward) {
				if forward[other] >= 0 && forward[other] + at_x >= len(a) {
					return forward[other], forward[other] - (difference - k)
				}
			}
		}
	}

	// Too different. Split at the place that is the furthest from where it started.
	furthest := -1
	for i in 0 ..< len(forward) {
		k := i - zero
		at_x, at_y := forward[i], forward[i] - k
		if at_x >= 0 && at_x <= len(a) && at_y >= 0 && at_y <= len(b) && at_x + at_y > furthest {
			furthest = at_x + at_y
			x, y = at_x, at_y
		}
		at_x, at_y = backward[i], backward[i] - k
		if at_x >= 0 && at_x <= len(a) && at_y >= 0 && at_y <= len(b) && at_x + at_y > furthest {
			furthest = at_x + at_y
			x, y = len(a) - at_x, len(b) - at_y
		}
	}
	return x, y
}

// One step further: a line of a from the diagonal before it, or a line of b from the one after.
@(private = "file")
next_on_diagonal :: proc(reached: []int, k: int, is_first, is_last: bool) -> int {
	if is_first || (!is_last && reached[k - 1] < reached[k + 1]) {
		return reached[k + 1]
	}
	return reached[k - 1] + 1
}
