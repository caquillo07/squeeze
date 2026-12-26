package index

import "core:strings"
import "core:sync"

// A place where something is declared. The strings are copies, so it stays good while the index
// goes on.
Place :: struct {
	name:   string,
	folder: string,
	file:   string,
	line:   int, // from 0
	kind:   Kind,
}

MaxResults :: 100

@(private = "file")
Match :: struct {
	score:       int, // lower is better
	folder:      int,
	file:        int,
	declaration: int,
}

// The declarations that a few typed letters could mean, best first, at most MaxResults of
// them. count is how many there are in all. Goes through every name each time: there are tens
// of thousands, and that is a millisecond.
search :: proc(index: ^Index, typed: string, allocator := context.temp_allocator) -> (places: []Place, count: int) {
	query := strings.to_lower(typed, context.temp_allocator)
	if query == "" {
		return nil, 0
	}
	best: [dynamic; MaxResults + 1]Match // sorted

	sync.guard(&index.lock)
	for folder, folder_index in index.folders {
		for file, file_index in folder.files {
			for declaration, i in file.declarations {
				score, matches := match_name(declaration_name(file, declaration), query)
				if !matches {
					continue
				}
				if !folder.in_project {
					if declaration.visibility != .Public || !file.builds_here {
						continue // nothing to go to for somebody who only uses it
					}
					score += NotInProject
				}
				count += 1
				if len(best) == MaxResults && score >= best[MaxResults - 1].score {
					continue
				}
				at := len(best)
				for at > 0 && best[at - 1].score > score {
					at -= 1
				}
				inject_at(&best, at, Match{score, folder_index, file_index, i})
				if len(best) > MaxResults {
					pop(&best)
				}
			}
		}
	}

	places = make([]Place, len(best), allocator)
	for match, i in best {
		folder := index.folders[match.folder]
		places[i] = place_of(folder, folder.files[match.file], match.declaration, allocator)
	}
	return places, count
}

// Lower is better. These are added up, and each is worth more than all the ones after it.
@(private = "file")
NotInOnePiece :: 16384 // the letters are there, with others between them
@(private = "file")
NotAtStart :: 8192 // or, when it is not in one piece, the first letters differ
@(private = "file")
Longer :: 2048 // than what was typed
@(private = "file")
NotInProject :: 512 // the rest is how long the name is

// query is in lower case.
@(private = "file")
match_name :: proc(name, query: string) -> (score: int, matches: bool) {
	// Its letters have to be in the name in the same order. Most names fail here.
	found := 0
	for i in 0 ..< len(name) {
		if lower(name[i]) == query[found] {
			found += 1
			if found == len(query) {
				break
			}
		}
	}
	if found < len(query) {
		return 0, false
	}

	for start in 0 ..= len(name) - len(query) {
		size := 0
		for size < len(query) && lower(name[start + size]) == query[size] {
			size += 1
		}
		if size == len(query) {
			if size == len(name) {
				return 0, true
			}
			return Longer + len(name) + (0 if start == 0 else NotAtStart), true
		}
	}
	starts_the_same := lower(name[0]) == query[0]
	return Longer + len(name) + NotInOnePiece + (0 if starts_the_same else NotAtStart), true
}

@(private = "file")
lower :: #force_inline proc(b: u8) -> u8 {
	return b + 32 if b >= 'A' && b <= 'Z' else b
}

@(private)
place_of :: proc(folder: Folder, file: File, declaration: int, allocator := context.allocator) -> Place {
	d := file.declarations[declaration]
	return {
		name = strings.clone(declaration_name(file, d), allocator),
		folder = strings.clone(folder.path, allocator),
		file = strings.clone(file.name, allocator),
		line = int(d.line),
		kind = d.kind,
	}
}
