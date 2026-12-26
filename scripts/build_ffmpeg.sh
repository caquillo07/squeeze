#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
source_dir="$root/ext/ffmpeg"
config="${1:-debug}"
if [[ $# -gt 1 || ( "$config" != debug && "$config" != release ) ]]; then
    echo "Usage: scripts/build_ffmpeg.sh [debug|release]" >&2
    exit 1
fi
build_dir="$root/build/deps/ffmpeg/$config"
prefix="$build_dir/install"
make_program="$HOME/.local/bin/make"

if [[ $(uname -sm) != "Darwin arm64" ]]; then
    echo "FFmpeg build currently supports macOS arm64 only." >&2
    exit 1
fi
if [[ ! -f "$source_dir/configure" ]]; then
    echo "Missing vendored source: ext/ffmpeg/configure" >&2
    exit 1
fi
if [[ ! -x "$make_program" ]]; then
    echo "Missing modern GNU Make: $make_program" >&2
    exit 1
fi

mkdir -p "$build_dir"
cd "$build_dir"
flags=(
    --prefix="$prefix"
    --cc=/usr/bin/clang --arch=aarch64 --target-os=darwin
    --enable-static --disable-shared
    --disable-autodetect --disable-gpl --disable-nonfree --disable-version3
    --disable-programs --disable-doc --disable-network
    --disable-avdevice --disable-avfilter
    --disable-everything
    --enable-avformat --enable-avcodec --enable-avutil
    --enable-swscale --enable-swresample
    --enable-demuxer=mov
    --enable-decoder=h264,hevc --enable-parser=h264,hevc
    # Sound found in MP4 and MOV: streaming and phones, films, music, cameras and editors.
    --enable-decoder=aac,mp3float,opus --enable-decoder=ac3,eac3 --enable-decoder=alac,flac
    --enable-decoder=pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be
    --enable-decoder=pcm_s32le,pcm_s32be,pcm_f32le,pcm_f32be
    --enable-parser=mpegaudio,ac3
    # Decodes on every core. --disable-autodetect would otherwise leave threads out.
    --enable-pthreads
    --enable-protocol=file
    # Route libavutil's allocator through VD's counting/Tracy hooks (core/vd/vd_ffmpeg_memory.c).
    # configure detects posix_memalign by linking against vd_posix_memalign, which only
    # exists in libvd.a; allow it undefined in that probe so aligned allocation (required
    # with asm) is detected. Static libraries only: every final link includes libvd.a.
    --malloc-prefix=vd_
    # macOS ld64 only. Linux (GNU ld/lld) equivalent, scoped to this one symbol:
    #   --extra-ldflags=-Wl,--defsym=vd_posix_memalign=posix_memalign
    # Never --unresolved-symbols=ignore-all: every other configure probe would pass.
    --extra-ldflags=-Wl,-U,_vd_posix_memalign
)
if [[ "$config" == debug ]]; then
    flags+=(--enable-debug=3 --disable-optimizations --optflags=-O0
        --disable-stripping --extra-cflags=-fno-omit-frame-pointer)
else
    flags+=(--disable-debug --enable-optimizations --optflags=-O3)
fi
printf '%s\n' "${flags[@]}" > configure.flags.next
if [[ ! -f ffbuild/config.mak ]] || ! cmp -s configure.flags.next configure.flags; then
    printf 'FFmpeg %s: configuring (compiler probes may be quiet)…\n' "$config"
    printf 'Probe log: %s/ffbuild/config.log\n' "$build_dir"
    configure_start=$SECONDS
    "$source_dir/configure" "${flags[@]}"
    mv configure.flags.next configure.flags
    printf 'FFmpeg %s: configured in %ss\n' "$config" "$((SECONDS - configure_start))"
else
    rm configure.flags.next
    printf 'FFmpeg %s: configuration unchanged; skipping configure.\n' "$config"
fi
printf 'FFmpeg %s: compiling with %s jobs…\n' "$config" "${FFMPEG_JOBS:-8}"
"$make_program" -j"${FFMPEG_JOBS:-8}"
printf 'FFmpeg %s: installing…\n' "$config"
"$make_program" install
printf 'FFmpeg %s static libraries: %s/lib/\n' "$config" "$prefix"
