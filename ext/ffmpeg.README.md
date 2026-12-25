# Vendored FFmpeg

- Version: **9.0.2**, as reported by the supplied release archive and `VERSION`.
- Upstream source URL: https://ffmpeg.org/releases/ffmpeg-9.0.2.tar.xz
- Archive SHA-256: `8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e`
- Imported from the user-supplied archive; upstream authenticity/latest-release
  status was not independently verified because network access was blocked.
- Source extracted into `ext/ffmpeg/` with its top-level directory stripped.
- Upstream source is unmodified. Build artifacts live under `build/deps/ffmpeg/`.
- Keep `LICENSE.md` and `COPYING.*` in the source tree. Our current configuration
  reports **LGPL version 2.1 or later**; GPL, nonfree, and version3 are disabled.
  Merely retaining upstream GPL-licensed optional sources does not enable them.

## Build

```sh
just build-ffmpeg                  # explicit incremental Debug dependency build
just vd_config=release build-ffmpeg # explicit incremental Release dependency build
just smoke-vd                      # merged archive + smoke tests; FFmpeg must exist
just vd_backend=stub smoke-vd      # no FFmpeg compilation/linking
just build-desktop                 # desktop links only libvd.a for VD
just vd_backend=stub build-desktop
```

macOS arm64 only for now. Uses `/usr/bin/clang`, the platform SDK, and modern GNU
Make at `~/.local/bin/make`; VD additionally uses CMake. No downloads or
package-manager library lookup. `FFMPEG_JOBS` overrides the default eight jobs.

Debug and Release build/install separately under `build/deps/ffmpeg/debug/` and
`build/deps/ffmpeg/release/`. Debug uses `-g3 -O0`, retains frame pointers, disables
compiler optimizations and stripping. Release uses `-O3` without debug information.
The corresponding VD preset selects that configuration's `install/` directory.
Normal project builds never compile FFmpeg. The `vd_config` selector controls C
and FFmpeg, not Odin compilation.

Changing configure flags triggers reconfiguration. Delete the affected dependency
configuration directory for a clean rebuild after replacing the vendored
release/toolchain. The former `build/deps/ffmpeg/install/` is no longer consumed.
See [desktop debugger setup](../docs/references/desktop_debugging.md).

The minimal configuration enables local MP4/MOV demuxing, decoder threads, and the five
libraries (`avformat`, `avcodec`, `avutil`, `swscale`, `swresample`). Decoders: H.264 and
HEVC for pictures; AAC, MP3, Opus, AC-3, E-AC-3, ALAC, FLAC and PCM for sound, with the
parsers they need. That covers most phone, camera and screen recordings, and most films.
Not included: ProRes, AV1 and VP9 pictures, DTS and TrueHD sound.
No encoders, network protocols, external libraries, or hardware accelerators.
Add codecs/formats explicitly in `scripts/build_ffmpeg.sh` when needed.

Allocator: configured with `--malloc-prefix=vd_`, so `libavutil/mem.c` calls
`vd_posix_memalign`, `vd_realloc`, and `vd_free`, implemented in `core/vd/vd_ffmpeg_memory.c`
(heap counters for the run report, Tracy pool `ffmpeg`). `-Wl,-U,_vd_posix_memalign`
lets configure's link probe succeed so aligned allocation is detected; without it,
configure refuses to build with assembly. Only static libraries are built, and every
final link includes `libvd.a`. No other FFmpeg code calls libc allocators directly.

The VD smoke test references all five library versions through the public API.
The backend-private smoke test opens each decoder without feeding
media, allocates/frees format and frame resources, and verifies tiny pixel and audio
sample conversions. `vd_media_smoke` decodes a real (synthetic) clip through `vd.h`.

The original tarball is not required by the build: commit the extracted source,
not a second binary copy. See `docs/references/vd_backend.md` for the boundary.
