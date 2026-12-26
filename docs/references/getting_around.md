# Tabs, project search and long lines

What it takes to work in more than one file: several of them open, text found in all of them, and
lines that are wider than the window.

![Project search](../images/editor_project_search.png)

## Keys

| | macOS | Linux | Vim |
|---|---|---|---|
| Find in the project | Shift+Command+F | Shift+Control+F | |
| Next and previous tab | Shift+Command+`]` and `[`, or Control+Tab and Shift+Control+Tab | with Control for Command | `gt` and `gT` |
| Close the tab | Command+W | Control+W, except with Vim on | |
| Close the window | Shift+Command+W | | |

## Tabs

- **A new tab comes right after the one it was opened from,** and closing it goes back there. So
  looking up a definition and closing it again ends where it started.
- **A file that isn't saved** has a blue dot, and takes a second Command+W within 5 seconds.
- **Two files with the same name** also show their folder.
- **All of them follow the disk,** not only the one on screen: see [saving](saving_and_merging.md).
- There is no limit, and nothing closes by itself. More tabs than fit scroll sideways.

## Project search

It shows every line with the text in it while you type, in the order of the files. Small letters also
find capitals; with a capital in the text it has to be exactly that. It starts with what is selected
in the editor, or with the last search. The row that was selected last is still selected, so
Shift+Command+F, Down, Enter goes to the next place.

**There is no index.** A thread reads all the files again for every search (`text_search.odin`):

| Decision | Because |
|---|---|
| **Read everything each time** | The system has the files in memory after the first time. An index would have to be kept right while agents write files, to save 0.15 s |
| **Look at 32 places at once** for the first and last byte of the text | That is what makes one thread enough |
| **One thread, in order** | What it has so far is always the start of the answer, so rows don't jump |
| **Stop as soon as the text changes** | Typing fast costs no more than the last letter |
| **Ask Git which files there are** (`git ls-files`) | Nobody else knows what is ignored. Without Git it looks at everything that isn't hidden |
| **Use the text in the editor** for files that aren't saved | Otherwise it goes to the wrong line |
| **End after 1,000 lines** | Nobody reads more. It says that there are more |

The thread starts with the first search and sleeps between them. Closing the panel frees the list of
files and the answer.

It leaves out binary files (a zero in the first 8,000 bytes, as in Git), files over 16 MB, which the
editor doesn't open, and symbolic links.

## Long lines

The library's scroll bar works along both axes now (`begin_scroll_sideways` in `core/ui`). The text
stops at the end of the longest line of the file. The numbers on the left stay where they are.

## Numbers

Squeeze with everything in `ext/`: 36,700 files, 307 MB. Linux cloud machine, release build:

| | |
|---|---|
| Searching all of it | 0.13 to 0.17 s, on one thread |
| The very first time, from disk | 2.4 s |
| Until the first lines show up | under 1 ms when they are in the first files |
| Asking Git for the list, when the panel opens | 0.3 s |
| CPU with the panel open and nothing happening | 0 |
| Memory with the panel open | 8 MB more |
| After closing it | 5 MB more, which Linux's allocator keeps. It doesn't grow with more searches |
| Memory per open file | 0.07 MB for files of a few hundred lines |

## Checked

- **Against `git grep`** for 6 different texts in all of Squeeze: the same number of lines each time.
- **The search in one text** against a slow and simple one, on 20,000 random texts.
- **Opened, typed in and closed** 100 times with random pauses, also with the address and thread
  sanitizers of the compiler. The warnings of the second one were all about memory that is given back
  and handed out again, which it can't follow in Odin.
- **Never run on a Mac.** Command+W belongs to SDL's own Window menu there, for closing the window. The
  app moves that to Shift+Command+W when it starts.

## Not yet

- Replacing, whole words, and patterns in a search.
- The lines around a found one.
- Going back to where the caret was before a jump.
- Finding text in the open file, without Vim.
- Tabs are not there any more the next time the app starts.
