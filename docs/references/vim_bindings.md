# Vim's keys in the editor

Click `VIM OFF` at the bottom right to turn them on. The app starts with them off every time.

![Lines selected with vjj](../images/editor_vim.png)

It is our own code, not Neovim inside of the app: `desktop/editor_vim.odin` gets every key first
and changes the text through the same procs as the plain keys do.

## How it works

1. **A key is one character.** Escape is `\e` and Control+R is `\x12`, as in Vim. So the keys of a
   command, of an insert and of a macro are plain text, and playing a macro is feeding that text back in.
2. **Keys are collected until they are a command** (`vim_parse`). `"a2d3w` is register a, count 6,
   operator d, motion w. Every key splits all of it again, so there is no state machine to keep.
3. **A motion says where to go** (`editor_vim_motions.odin`). It changes nothing.
4. **An operator does something to the text on the way there** (`vim_run_operator`). All motions and text
   objects work with all operators, and no pair is written out.

Visual mode is a document that is selecting characters or lines (`Document.selecting`). Copying with
Command+C, drawing the selection and dragging with the mouse go through the same two numbers as always.

One undo takes back a whole command, a whole insert, or a whole macro. For that, `Document.undo_from`
says from which edit on they belong together.

## What there is

| | |
|---|---|
| **Move** | `h j k l`, `w b e ge` and `W B E gE`, `0 ^ $ _ g_`, `gg G`, `{ }`, `%`, `f F t T ; ,` |
| **Search** | `/ ? n N * #`: plain text, upper and lower case matter |
| **Change** | `d c y`, `> <`, `gu gU g~`, with any motion or object; `x X D C s S Y`, `r`, `~`, `J`, `p P` |
| **Objects** | `i` or `a` with `w W p`, `"`, `'`, `` ` ``, `( ) b`, `{ } B`, `[ ]`, `< >` |
| **Insert** | `i a I A o O`; in it Control+W and Control+U. Escape, Control+[ or Control+C leaves it |
| **Select** | `v V`, then motions, objects, `o`, and the operators |
| **Again** | `.`, counts, `u`, Control+R, `q` and `@` with `a` to `z`, `@@` |
| **Registers** | `"a` to `"z`, `"A` to add to it, `"0`, `"_`, and `"+` or `"*` for the system clipboard |
| **View** | `zz zt zb`, Control+D U F B, `gd` for go to definition, `gt gT` for the [tabs](getting_around.md) |

Shortcuts with Command stay the editor's own in every mode. Control+D, F, R, U and W are only taken
while Vim is on.

**Not yet:** visual block, commands after `:` other than `:w`, patterns in a search, marks, `H M L`, `gv`, `R`, `( )`
and Space as motions, settings.

## Where it differs from Vim on purpose

- Yanking stays out of the system clipboard, unless it is `"+y`. (As Vim does without settings.)
- Enter in insert mode is the editor's: it adds the indentation of a new block, and keeps spaces that
  were after the caret. Control+U takes the line up to its start, not only what was typed.
- `>` and `<` add or remove one tab. Vim writes the whole indentation again.
- Text objects stay on their line, except paragraphs and brackets.
- `ci"` between two strings takes the next string. Vim takes the text between them.
- A command that changed nothing is not an undo step, and `.` doesn't repeat it.
- A macro that never ends is stopped after 5 seconds. `u` takes back what it did.

## Checked against Vim

The same keys on the same text went into Vim 9.1 and into this, and text and caret had to be the
same. `editor_vim_test.odin` has 178 cases picked by hand, with Vim's answers. These are random ones, on
lines full of brackets, strings, tabs and empty lines:

| Random keys | Cases | Text and caret are the same |
|---|---|---|
| Motions | 3,000 | 100% |
| An operator, edit or insert, or two of them | 5,000 | 98.8% |
| An operator with a text object | 3,000 | 96.8% |
| Visual mode | 3,000 | 96.6% |
| Yank or delete, then paste | 3,000 | 95.5% |
| A recorded macro, played | 3,000 | 96.5% |
| 2 to 5 commands in a row, as somebody would type them | 6,000 | 97.3% |

The differences that were looked into come from the list above or from the edges of a file, like `P` after `dd` on the only
line, or a count larger than what is left.
