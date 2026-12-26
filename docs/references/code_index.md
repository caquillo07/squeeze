# The code index

The editor can go to a symbol by a part of its name, and from a name to where it is declared.
[`core/index`](../../core/index/index.odin) finds those places, for Odin, by name. Types are only worked
out for a name somebody clicks on, and only the ones that name hangs on.

![Go to symbol](../images/editor_go_to_symbol.png)

The reason it exists: GoLand takes minutes, a hot computer and gigabytes after a change to
`go.mod`, or when a project wasn't opened for a while. So this starts with why that is.

## How IntelliJ does it

Read from the source of [intellij-community](https://github.com/JetBrains/intellij-community)
at `ac1f0019`. Paths are inside `platform/`; `backend/` is
`indexing-impl/backend/src/com/intellij/util/indexing/`.

**Many indexes, each a function of one file.** An index turns the content of a file into keys and
values, and may look at nothing else (`indexing-api/…/FileBasedIndexExtension.java`). The platform
brings eight, and languages and frameworks in the same repository about 45 more. Every file goes
through all that apply to it (`backend/FileBasedIndexImpl.java:1708`). The heavy ones:

- `IdIndex` has every word of every file, `TrigramIndex` every three letters in a row. They make
  "find usages" and "find in files" fast.
- `StubUpdatingIndex` parses the file with the language's own parser and saves a small tree of its
  declarations, a stub. Further indexes go from a name to the files with a stub for it. Go to
  symbol and most of jump to definition start there.

**On disk.** Each index is a folder of hash maps: from key to files, and from file back to its keys, so
a changed file can take its old keys out (`util/…/impl/MapReduceIndex.java`).

**A file is a path, not its content.** Whether a file is up to date is a stamp per file and index
(`backend/IndexingStamp.java`, `backend/dependencies/FileIndexingStamp.kt`). There is code to reuse
the result for the same content somewhere else, but it is turned off for stubs
(`indexing-impl/…/stubs/StubUpdatingIndex.java:72`).

**What starts it again:**

| What changed | What is done again |
|---|---|
| One file | That file, when somebody next asks |
| The project's folders or libraries | Look at every file in them, index those that are new (`backend/ProjectEntityIndexingService.kt:66`) |
| The version of one index | That index, for every file (`backend/IndexVersion.java`) |
| The IDE or its set of plugins, or a damaged index | The stamps of all files (`backend/dependencies/AppIndexingDependenciesService.kt:119`) |

**Dumb mode.** From 20 files on (`backend/DumbModeWhileScanningTrigger.kt:28`), everything that needs
an index refuses to work until all of them are done. Looking for changes uses every core but one,
and indexing about as many (`lang-impl/…/UnindexedFilesUpdater.kt`).

**So why does `go.mod` hurt?** This part is inferred: the Go plugin isn't public. (An old one from
before GoLand is, and has seven stub indexes.) A new version of a module is a new folder, so all its
files are new paths, even when nearly all their content is the same. They go through every index
from the start, on all cores, and there are more than 20 of them, so most of the IDE waits.

## What we keep, and what we drop

| | Why |
|---|---|
| **Keep:** a file is indexed on its own | One changed file is one file of work |
| **Keep:** size and time say whether a file changed | Cheap, and good enough for them too |
| **Keep:** the text in the editor wins over the disk | Otherwise the caret lands on the wrong line |
| **Drop:** saving to disk | Reading everything again takes 40 ms here. A saved index would need versions, repair and invalidation to save that |
| **Drop:** every word, every three letters | Only declarations are needed. Usages would need this, or a plain search through the files |
| **Drop:** a parser and a tree | One pass over the bytes finds declarations: 0.14 s for 1.45 million lines, `core:odin/parser` takes 1.2 s |
| **Drop:** a general key and value store | It's an array of names. Searching all of it takes a millisecond |
| **Drop:** dumb mode | An answer comes from whatever has been read so far |
| **Drop:** all cores | One thread, asleep unless there is something to look at |

What makes this possible is doing much less, not doing the same thing better. IntelliJ knows all
types, finds usages and completes names in dozens of languages. This finds declarations in one.

## How it works

- **What is in it:** the Odin files in the open folder, the packages they import, and Odin's own
  `base:runtime` and `base:builtin`. Not what those packages import in turn.
- **What is kept:** 8 bytes per declaration, and its name. No text, no paths per declaration.
- **When it looks:** at the start, when the window comes to the front, and when the search opens. It
  lists the folders, and reads only files with another size or time. Nothing watches the disk.
- **While typing:** nothing. The open file is scanned again when somebody asks for a symbol.
- **A changed import:** the packages that are new get read. Those no longer imported stay until the
  editor closes.

## Types, on a click

For `person.name` the type of `person` says where to look, and for `mode = .Fast` it's the type of
`mode`. [`types.odin`](../../core/index/types.odin) works that out when somebody goes to the
definition, and forgets it again right after.

![A click on .Closed, and where it goes](../images/editor_go_to_enum_value.png)

- **A type is a place in the code.** It's never turned into a tree or a table. The type of `person` is
  the file and the byte where `^Person` is written. The name there leads to `Person :: struct {`
  through the index, and the field is found by reading what is between the brackets.
- **One step leads to the next.** `x := get().list[0]` takes the result of `get`, then the
  field, then what's in the brackets. Each file on the way is read from disk, usually one to five.
- **For `.Fast` it looks at what is around it:** the other side of `==`, the field or parameter it's
  for, the `switch`, the result of the procedure.
- **The `a` of a color** isn't declared anywhere when `Color :: [4]u8`. It goes to `Color`, which
  says what it is.
- **It checks nothing.** So half-typed code is fine, and when it can't tell, it says so.

It costs nothing until then: no memory in the index, and no work while reading or typing. It does
cost code: `core/index` went from about 1,550 lines to 3,370.

What was tried and left out, because it found next to nothing in 9,000 lines of Squeeze and 38,000 of
Odin's core:

| | Names it found | Lines |
|---|---|---|
| `[]$T` and `Queue($T)` in a parameter, worked out from the argument | 2 | 70 |
| Picking the right one of `proc{a, b}` by the number of arguments | 0 | 35 |
| Skipping `when ODIN_OS == ...` blocks for other systems | 55 | 55 |
| `maybe.?.field` | 5 | 10 |

## Numbers

On a 4-core cloud machine with Linux, `-o:speed`, files already in the system's cache. It hasn't been
measured on a Mac. To do that: `just bench-index ~/some/folder`.

| | Squeeze | The Odin repository |
|---|---|---|
| Files read | 540 (6.6 MB) | 3,511 (74 MB) |
| Declarations | 30,100 | 234,600 |
| First time | 40 to 56 ms | 430 ms, 270 ms of CPU |
| First time, nothing cached | 190 ms | 460 ms |
| Nothing changed | 18 ms, for 2,400 folders | 6 to 9 ms |
| One file changed | 18 ms | 7 ms |
| `vendor:raylib` imported | 19 ms | |
| A letter typed in the search | 0.7 to 1.6 ms | 5 to 13 ms |
| Go to definition, most names | 0.03 ms | 0.1 ms |
| Go to definition, the slowest of all names | 1.5 ms | 8 ms |
| Memory | 0.9 MB | 8.2 MB |

The whole editor with Squeeze open takes 126 MB with the index and 125 MB without, and nearly all of
that is the window and the graphics driver. At rest it uses no CPU either way, and typing costs
the same. Going to a definition takes up to 1 MB more, until it's there.

## What it gets wrong

Checked against [ols](https://github.com/DanielGavin/ols), Odin's language server, on every name it has
an answer for. That's how many go to the same place:

| | Names | By name only | With types on a click |
|---|---|---|---|
| Squeeze: `desktop/`, `core/ui`, `core/index` | 19,358 | 79% | 98% |
| 11 packages of Odin's core, also used to find mistakes | 63,305 | 80% | 97% |
| 21 others and the demo, only looked at after | 71,100 | 88% | 97% |

Most of what is left in Squeeze are words like `import` and `private`, which `ols` also has a
place for, and places where `ols` points at the wrong line. What this really can't do:

- **`any`:** its `data` and `id` are built into the language.
- **Generic code on itself:** in `proc(list: []$T)`, nobody knows what `T` is. From the outside it works
  for `$T: typeid`, `x: $T` and `Box(int)`.
- **`list.allocator`** of a dynamic array.
- **Code for several systems in one file:** in a `when ODIN_OS == ...` it can pick the wrong block.
- **Another file with changes that aren't saved:** its types are read from disk.
- **A `proc{a, b}`** counts as the first one in it, when it returns something or takes a `name = value`.

A name with several declarations shows them all, best first, like the same procedure for each system
when none of them is this one.

Against `core:odin/parser`, on the 3,594 files of Odin and Squeeze that it can parse: all 237,289
declarations are found, with no extra ones. For 25 it disagrees on the kind, such as whether a
`#soa` literal is a type. `just compare-index` runs that on `core` and `vendor`.
