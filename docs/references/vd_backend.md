# VD — Backend Boundary and Vendored Build

**Status:** FFmpeg/stub selection, vendored static build, archive composition, reading and
decoding files, and tests. Builds on macOS arm64.
See [vendored source/build notes](../../ext/ffmpeg.README.md).

## Contract

Apps depend on `core/vd/vd.h` and link one artifact: `libvd.a`.
FFmpeg and platform codec APIs are private implementation details. Keep complexity
at the lowest scope that needs it; application code does not know which decoder is active.

The public C API exposes (`vd.h` has the details):
- `vd_source`: where the bytes come from. The app supplies random-access reads, so a file on
  another machine can come later without touching a backend.
- `vd_media`: an open file. Stream info, packets in file order with their timestamps and
  frame types, seeking to a keyframe.
- `vd_decoder`: one stream. Send a packet, receive pictures or sound, with distinct ready,
  needs-a-packet, end-of-stream and error statuses.
- Pictures as upright RGBA without row padding; sound as 48 kHz stereo floats. Both go into
  caller-owned storage with a stated capacity.
- Errors in words the app can show, for damaged files, unsupported media and missing backends.

Handles are single-threaded and independent of each other, which is what lets one thread
read while two others decode.

No FFmpeg structs, enums, headers, or platform types cross this boundary. Our own
buffers use arenas or caller-owned storage; backend-owned resources, the handles
included, are released through the backend's matching APIs.

`vd_backend_describe(buffer, capacity)` reports the linked backend and its library
versions, queried at runtime, into caller-owned storage (snprintf semantics). The
desktop run report prints it; the public smoke test checks it names the configured
backend, so a stale archive for the other backend fails.

`vd_heap_stats_get(&stats)` reports whole-run backend heap counters (allocations,
frees, live, peak live, total; allocator usable sizes). The FFmpeg backend counts
through its `--malloc-prefix` hooks; the stub returns false. Desktop's `Heap_Stats`
mirrors the struct (layout asserted on both sides).

## Compile-Time Selection

Layout:

```text
core/vd/
    vd.h              backend-neutral public API
    vd.c              backend selection; only compilation entry point
    vd_ffmpeg.c       private FFmpeg implementation: versions
    vd_ffmpeg_media.c private FFmpeg implementation: files and decoding
    vd_ffmpeg_memory.c  FFmpeg allocator hooks (--malloc-prefix=vd_), heap counters
    vd_stub.c         backend-unavailable implementation
    tests/            public and backend-private smoke tests
```

```c
#if defined(VD_BACKEND_FFMPEG) && defined(VD_BACKEND_STUB)
#error "Select exactly one VD backend"
#elif defined(VD_BACKEND_FFMPEG)
#include "vd_ffmpeg_memory.c"
#include "vd_ffmpeg.c"
#include "vd_ffmpeg_media.c"
#elif defined(VD_BACKEND_STUB)
#include "vd_stub.c"
#else
#error "Select a VD backend"
#endif
```

Implementation files are included by `vd.c`, **not compiled independently**.
Build systems must not glob them as separate source files.
Both builds export the same public symbols and use the same library name.
The stub builds without FFmpeg and returns backend-unavailable, never fake success.

A future native backend uses the same boundary. VideoToolbox alone does not replace
file demuxing; the Apple backend also needs container/sample access. Runtime backend
selection is deferred: no registry or function-pointer dispatch until needed.
Backend-neutral does not guarantee identical codec support. Capability queries are
added only when a real consumer needs them.

## One Library Upwards

FFmpeg headers are visible only while compiling the C implementation. Application
foreign imports expose only VD's API.

For the FFmpeg build, combine the shim object and required FFmpeg archive members
into a self-contained `libvd.a`. On macOS use `libtool -static`; do not put nested
`.a` files inside another archive. Use the appropriate archive tool on other targets.

The final linker must resolve backend symbols, but apps do not manage a list of
FFmpeg libraries. Platform SDK frameworks/system libraries remain explicit target
build requirements; a static archive does not bundle the OS. Future backend-specific
link requirements stay in the VD build integration, not application source.

## Vendoring Policy

- Commit actual source under `ext/ffmpeg/`; no submodule or build-time downloads.
- Start with the latest stable release **at import time**, then pin it. Record
  version, upstream URL, source checksum, and license; retain upstream license files.
- No package-manager libraries or implicit system-installed codec dependencies.
  Compiler, build tools, and platform SDKs remain prerequisites.
- Disable external-library autodetection. Any future external dependency must be
  explicitly selected, source-vendored, and license-reviewed.
- Start with GPL and nonfree options disabled. Enabling either later requires an
  explicit license/distribution decision. Static linking still has LGPL obligations.

Initial FFmpeg libraries:
`libavformat`, `libavcodec`, `libavutil`, `libswscale`, `libswresample`.
Disable command-line programs, documentation, unused libraries, and network protocols.
Use built-in demuxers/decoders; no x264/x265 dependency is needed for initial decoding.
Retain only what the first-frame milestone needs, expanding deliberately thereafter.
Platform SDK facilities are allowed explicitly.

Build out-of-tree:

```text
ext/ffmpeg/                            committed source
build/deps/ffmpeg/debug/                Debug configure/build output
build/deps/ffmpeg/debug/install/        Debug headers and static libraries
build/deps/ffmpeg/release/              Release configure/build output
build/deps/ffmpeg/release/install/      Release headers and static libraries
build/desktop/libvd.a                  app-facing artifact
```

`just build-ffmpeg` builds Debug explicitly and incrementally;
`just vd_config=release build-ffmpeg` builds Release. The matching VD preset selects
the corresponding prebuilt installation. Debug retains `-g3 -O0`, frame pointers,
and unstripped symbols; Release uses `-O3` without debug information. Normal VD,
test, and desktop builds never build FFmpeg; missing prebuilt artifacts produce an
error telling the user to build it. Stub builds need no FFmpeg artifacts.

The root `CMakeLists.txt` owns the C23 unity build, strict C flags, archive merging,
and all applicable tests. `just build-shim` publishes the archive to
`build/desktop/libvd.a`; `just smoke-vd` builds/runs tests under `build/vd/debug/`
or `build/vd/release/`.

For CLion, open the root CMake project. Backend implementation files are listed as
header-only sources for IDE visibility, but compiled only through `vd.c`. The
compilation database includes all applicable tests even when building only the
archive. Each configuration has its database in its build directory; CLion uses
the CMake project directly.
Building different targets does not change its contents; selecting a different
backend does. Generated databases contain machine-local paths and are ignored.

`CMakePresets.json` is the shared configuration. A hidden base selects Makefiles,
`/usr/bin/clang`, `~/.local/bin/make`, the macOS SDK, arm64, and FFmpeg. `vd-debug`
and `vd-release` select Debug and Release in `build/vd/debug/` and
`build/vd/release/`. Each has named configure/build/test presets with descriptions.
`just` uses them. Both configurations keep their binaries and caches.

`CMakeLists.txt` explicitly owns the configuration flags: Debug `-g -O0`, Release
`-O3 -g0 -DNDEBUG`, replacing CMake's compiler-module defaults. Tests keep
assertions enabled in both configurations. Use `just vd_config=release smoke-vd`
or `just vd_config=release build-shim`; the default is Debug. This selector controls
C and FFmpeg only, not Odin compilation. Switching configurations reuses that configuration's
existing outputs rather than overwriting the other configuration.

In CLion, select keg's CMake executable and the imported Debug or Release preset.
Both configurations can be enabled, but select only one pairing per configuration.
Disable old independently configured profiles; do not override the preset's toolchain,
generator, or output directory. Terminal and IDE share each configuration's cache;
never run their builds/configures concurrently in the same directory. Use modern GNU Make (verified with
4.4.1); macOS's `/usr/bin/make` 3.81 ignores subsecond dependency timestamps and
can silently reuse stale objects during rapid changes.

`just vd_backend=stub smoke-vd` explicitly overrides the backend in the same cache.
Keep CLion idle during that experiment. The next default configure restores FFmpeg;
reload the IDE project afterwards. No second backend profile/cache is created.
Only `just build-shim` publishes a copy to `build/desktop/libvd.a` for Odin; that
path holds the last requested configuration. Do not publish both concurrently.
SDL3 and shadercross are now separately source-vendored and built explicitly;
see [SDL build notes](../../ext/SDL3.README.md). They remain desktop dependencies,
not part of the backend-neutral VD archive.

For Odin → VD → FFmpeg debugging, see [desktop debugger setup](desktop_debugging.md).

## First Milestone

1. Vendor and build the pinned FFmpeg source.
2. Build the FFmpeg and stub variants of `libvd.a`.
3. Verify desktop links only VD for decoding and the existing test frame still runs.
4. Open a CLI filename, decode one frame, convert to RGBA, and render it.

Done, and passed: the desktop app plays files with sound. See [architecture](architecture.md).

