# Architecture — Squeeze

## Current Scope

Desktop/core only, currently built and verified on macOS arm64. The inactive iOS
app and tooling were removed to avoid maintenance rot; Git history preserves the
source. Its plans are deferred under `docs/sprints/deferred/`, not active targets.
Linux support is planned but not implemented or verified.

## Layout

```text
squeeze/
├── core/
│   ├── ui/                 immediate-mode UI library; knows nothing about SDL or Squeeze
│   └── vd/
│       ├── vd.h            backend-neutral public C API
│       ├── vd.c            unity compilation entry point
│       ├── vd_ffmpeg.c     private FFmpeg backend
│       ├── vd_ffmpeg_memory.c  FFmpeg allocator hooks + heap counters
│       ├── vd_stub.c       backend-unavailable implementation
│       └── tests/          VD-owned smoke tests
├── desktop/                Odin + SDL3 application
├── ext/                    vendored dependency source
├── scripts/                explicit dependency-build helpers
├── CMakeLists.txt          C build, flags, archive merge, tests
├── CMakePresets.json       shared terminal / CLion configurations
├── justfile                commands
└── todo.md                 current work
```

## VD Boundary

Application code depends on `vd.h` and one `libvd.a`, not FFmpeg headers, enums,
or library lists. Backend selection is compile-time. `vd.c` includes the selected
implementation; backend files are not independently compiled. Odin only sees the
public C signatures.

FFmpeg objects are merged with the VD unity object into the app-facing static
archive. Backend-specific system requirements stay in the build integration.
Portable policy remains separate from private platform/library calls.

See [VD backend specification](vd_backend.md) for the API boundary, ownership,
vendoring, license policy, and build details. The current API is proof of life;
opening media and decoding frames are not implemented yet.

## Desktop

The desktop app is Odin + SDL3. SDL owns windowing, input, and presentation.
The app draws its screen with [`core/ui`](../../core/ui/README.md) and SDL GPU. On this branch
that screen is a code editor, an experiment with the library. The library's own demo is still
in `demo.odin`, but nothing calls it.

| File | Role |
|---|---|
| `main.odin` | Loop, events, `update_and_present` |
| `app.odin` | Turns input into one `ui.Frame` |
| `editor.odin`, `editor_icons.odin` | The screen around the two parts below, mostly made up |
| `editor_tree.odin` | The file tree |
| `editor_document.odin` | The text of a file: storage, edits, undo, caret. No drawing |
| `editor_view.odin` | Draws a document and turns input into edits |
| `editor_files.odin`, `editor_merge.odin`, `editor_disk.odin`, `file_watch.odin` | [Saving, and taking in what other programs write](saving_and_merging.md) |
| `editor_tabs.odin`, `editor_search.odin`, `text_search.odin` | [The open files, and searching the project](getting_around.md) |
| `editor_panel.odin` | The list to pick from, for that search and for symbols |
| `editor_syntax.odin` | Colors for Odin |
| `editor_vim.odin`, `editor_vim_motions.odin` | [Vim's keys](vim_bindings.md), off by default |
| `editor_symbols.odin` | Go to symbol and go to definition, on top of [`core/index`](code_index.md) |
| `gpu_renderer.odin`, `ui_renderer.odin` | Device and swapchain; drawing a `ui.Frame` |

The loop is event driven: it sleeps in SDL until there is input or a deadline, and draws
one frame each time it wakes. `app_update_and_render` returns a frame whose `wake_after`
says when it wants to run again: `0` for the next display frame, a number of seconds, or `nil` to sleep until
input. Another thread wakes the loop by pushing an SDL event: the index does that when it has
looked at the disk, and so do the watch on the open files and the project search.

Playback, gallery, and processing remain future work.

Odin uses context allocators; our C code uses arenas/caller-owned storage. Resource
allocations performed by backend libraries must use their matching cleanup APIs.

## Dependencies and Build

Vendored FFmpeg source lives in `ext/ffmpeg/`. Its configure/make build is explicit,
out-of-tree, and independent of ordinary VD or Odin builds. The initial configuration
has no external codec libraries, GPL/nonfree options, encoders, or network support.
SDL3 3.4.20 and SDL_gpu_shadercross are vendored and built explicitly together,
with local SDL headers and separate Debug/Release artifacts. Odin uses pinned
project-local SDL bindings that import the selected static archive, never system
SDL3. Vendored Odin packages use the `ext` collection (for example,
`ext:odin-sdl3`), registered centrally in `justfile` and as a collection root in
CLion. See [SDL build notes](../../ext/SDL3.README.md).

```sh
just build-deps                       # explicit dependency builds
just build-sdl                        # explicit Debug SDL3 + shadercross build/tests
just smoke-sdl                        # Odin bindings against local SDL artifacts
just build-shim                       # Debug VD archive, published for Odin
just smoke-vd                         # Debug C tests
just vd_config=release smoke-vd       # Release C tests
just check-desktop                    # Odin check with shared collections
just run-desktop                      # Debug: Tracy on (see profiling.md)
just build-desktop                    # C archive + shaders + Odin app
just run-desktop
just clean                            # project outputs; dependencies preserved
just clean-all                        # all build outputs, including dependencies
```

CMake owns VD and the explicit SDL dependency project; Odin compilation stays in
`justfile`. CLion and the
terminal consume the same presets and tools. Debug/Release each have their own
cache under `build/vd/`; the IDE and terminal share the directory for each configuration.
Only one build/configure process should use a given directory at a time.

## Future Processing Architecture

UI relays intent and presents results; core owns processing policy and backend work.
The planned job API uses addressable jobs with submit/poll/cancel. Desktop polls
from its frame loop; core never calls up into the UI. Jobs, queues, workers,
thumbnail caching, compression, and probing are design plans, not current code.

## Data Flow

```text
filesystem → Odin application → VD C API → private backend
                                  │
                                  └→ pixels/status → SDL presentation
```

Profiling, the shutdown report, and Tracy: see [profiling](profiling.md).
