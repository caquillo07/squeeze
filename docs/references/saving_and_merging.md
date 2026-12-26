# Saving, and other programs that write to the open file

An agent, a formatter or `git checkout` can change a file while it's open and has unsaved edits. The
editor never asks which version to keep. What changed on disk comes into the text by itself, next to
what was typed.

![Both changed the same line](../images/editor_two_versions.png)

## How it works

1. **The document remembers the text on disk** from when it was last read or written (`Document_Disk.text`).
2. **When the file changes, all three are compared:** that text, the open one and the new one on disk.
   The difference between the first and the last becomes edits to the open text. This is a three-way
   merge, as in Git, line by line (`editor_merge.odin`).
3. **From then on, the new text on disk is the one it remembers.** So the open text always has
   everything that is on disk, and saving can't throw away what another program wrote.

That's enough while one program owns the text. No CRDT is needed. Edits from outside all go through
`document_take_changes`, so an agent that types along in the same process would go through there too.

## The same lines on both sides

Both versions go into the text, with a line above, between and below, as Git does. Nothing gets
lost and nothing pops up. They are ordinary lines: they can be edited, and undo works.

- Pick with the buttons, or with Command+Enter for the version that the caret is in. On the line in
  the middle that keeps both.
- Saving waits for the pick. The file on disk never gets these lines.
- When the other program changes its version once more, only that side changes.
- Two edits on lines next to each other are not a conflict here. In Git they are.

## Undo

**Undo takes back what you did, and not what another program did.** Taking back somebody else's work
with Command+Z would be a surprise, and the next save would write that to disk.

The history is a list of edits with positions, so a change from outside is put in front of all of it:
walking back through the edits, each one moves along with the change. When everything is undone, the
text is what the other program wrote.

One case has no such place: you typed something and saved it, and then the other program writes over
exactly that. Then its change stays in the history, after your edit. Undo first takes back theirs, and
then yours. The text is then not what is on disk, and the tab shows that.

Undo also goes back past a save.

## Saving

Command+S, or `:w` with Vim's keys. A dot in the tab and a blue name in the tree mean that something
is only in memory. Closing or quitting then takes a second try within 5 seconds.

1. Changes on disk that aren't in the text yet come in first.
2. The text goes to a new file in the same folder, `.squeeze-save-...`, with the permissions, the
   owner and the other attributes of the old one. Then it's flushed.
3. If the file is still the version we know, the new one takes its place in one step.

So after a crash, the old or the new text is there and never half of one. A file with a second name (a
hard link), or with an owner we can't give away, is written over instead. The new file next to it
still has everything until that is done.

- **Line ends:** a file with only `\r\n` gets them back. When a file has both kinds, every line keeps
  its own.
- **Bytes that aren't UTF-8** stay what they are.
- **A symbolic link** stays one. The file it leads to is written.
- **A read-only file** is not written, even when the folder would allow it.
- **Nothing to save** writes nothing, so nothing gets built again.

Between the last look at the file and step 3 are some microseconds. What another program writes
exactly then is lost. No editor can rule that out without the other one's help.

## Noticing a change

A thread sleeps in the kernel (`kqueue` on macOS, `inotify` on Linux) until something happens to an
open file. It costs nothing until then, and works while the window is in the background. Coming back to
the window looks as well, for disks that don't report changes.

- **The file is read once it has been quiet for 0.1 seconds,** because programs write in pieces.
- **It waits up to 2 seconds when the file looks unfinished:** empty, only the start of what was
  there, or without the `\n` at the end that it had.
- **Empty or deleted:** the text stays, and counts as not saved. When the file is back, the difference
  comes in as always.
- **Not text any more:** the text stays, and saving doesn't write over the file.

## What others do

Read in Zed's source on Dec 26, 2026 (`crates/language/src/buffer.rs`): without unsaved edits it
takes the new file as a difference, so the caret stays. With unsaved edits it marks a conflict and
doesn't merge. Its CRDT is for people who edit together, not for the disk.

## Numbers

Linux cloud machine with 4 cores, release build:

| | |
|---|---|
| Merging 143 changes into a 36 KB file | 0.7 ms |
| Merging 400 changes on each side of a 12 MB file | 220 ms |
| Two 12 MB files with nothing in common, the worst case | 680 ms |
| CPU with a file open and nothing happening | 0 |
| Memory, whole editor | the same as before, within 0.1 MB |

## Checked

- **Against `git merge-file`,** 11,000 random merges on short texts full of equal lines: where both
  merge without a conflict, 8,144 of 8,150 are the same. The rest have several equal lines to choose
  from. In 6 more, Git finds a way to merge and this leaves a conflict.
- **54,000 random rounds** with conflicts left open: every word that either side wrote is still there.
- **Killed 300 times while saving a 6 MB file:** the file was always whole, or with a hard link, the
  one next to it.
- **End to end** with real files (`editor_files_test.odin`): written over, replaced, written in pieces,
  200 times in a row, deleted, and back.
- **Never run on a Mac.** The code for `kqueue` ran on Linux through `libkqueue`, except for hearing
  about a new file in a folder, which that library can't do.

## Not yet

- Unsaved text is only in memory. A crash of the editor loses it.
- The tree doesn't notice new files.
- An open file that changed is not marked in the places where it did.
