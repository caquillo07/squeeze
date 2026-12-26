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
│       ├── vd_ffmpeg.c     private FFmpeg backend: versions
│       ├── vd_ffmpeg_media.c   private FFmpeg backend: reading and decoding files
│       ├── vd_ffmpeg_memory.c  FFmpeg allocator hooks + heap counters
│       ├── vd_stub.c       backend-unavailable implementation
│       └── tests/          VD-owned smoke tests and their synthetic media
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
vendoring, license policy, and build details.

## Desktop

The desktop app is Odin + SDL3. SDL owns windowing, input, and presentation.
The app plays a video file and draws a debugger screen around it with
[`core/ui`](../../core/ui/README.md) and SDL GPU. Every number on that screen is read from
the file or measured while it plays.

| File | Role |
|---|---|
| `main.odin` | Loop, events, `update_and_present` |
| `app.odin` | Turns input into one `ui.Frame` |
| `player.odin` | Player state, keys, what to show next |
| `clip.odin`, `clip_loader.odin` | What we know about a file; reading it from the file |
| `pipeline.odin` | Threads, queues, clock and sound of the clip that plays |
| `picture.odin` | Waveform and histogram of a picture |
| `player_screen.odin`, `inspector.odin`, `scopes.odin`, `timeline.odin` | The screen |
| `gpu_renderer.odin`, `ui_renderer.odin`, `picture_renderer.odin` | Device and swapchain; drawing a `ui.Frame`; overlays on the picture |

The loop is event driven: it sleeps in SDL until there is input or a deadline, and draws
one frame each time it wakes. `app_update_and_render` returns a frame whose `wake_after`
says when it wants to run again: `0` for the next display frame, a number of seconds, or `nil` to sleep until
input. Another thread wakes the loop by pushing an SDL event.

### Playback

A loader thread reads every packet of the file once, so the timeline knows all frames
before the first one plays. Then three threads and the system's audio callback play it:

```text
            ┌─ video packets ─► video thread ─ pictures ─► main thread, on screen
demux thread┤
            └─ audio packets ─► audio thread ── sound ───► audio callback, speakers
```

- Queues are bounded. A thread that gets ahead waits, so a paused player uses no CPU.
- The clock follows the sound that is being heard; without sound it is the system clock.
  Pictures that are late are dropped, sound never waits for them.
- A seek reads from the keyframe before the frame and decodes up to it, so every frame can
  be reached exactly. Stepping back costs that much each time.
- The volume is applied to the sound as it goes to the device, so a change is heard with the
  next buffer. It moves over 20 ms, since a jump would click.
- A paused player lets go of the audio device after two seconds.
- A hidden window stops drawing, but sound and decoding go on.

Limits today: MP4 and MOV with H.264 or HEVC video, decoded in software. Sound can be AAC,
MP3, Opus, AC-3, E-AC-3, ALAC, FLAC or PCM; it always comes out as stereo, and of several
tracks the first default one plays. When there is sound but none plays, the toolbar says why. HDR
is not tone mapped. Headphone delay is not measured, so the picture can be ahead of it.

Gallery and processing remain future work.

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
just test-player                      # loading, seeking and playback, without a window
just run-desktop ~/Movies/clip.mp4    # Debug: Tracy on (see profiling.md)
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
