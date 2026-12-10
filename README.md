# FFmpeg built by Zig

[FFmpeg](https://ffmpeg.org/) 9.1 with its build system replaced by
`build.zig`. `zig build` compiles FFmpeg's libraries into one static library
and installs their headers. The only tool it needs is Zig, and it follows Zig
master: `build.zig.zon` names the oldest compiler that builds it.

This repository is the build alone. It holds no Zig bindings. The bindings
are in `zig-ffmpeg`, which fetches this repository, and a project that wants
FFmpeg as a C library under something else fetches only this one.

It is a fork of [allyourcodebase/ffmpeg](https://github.com/allyourcodebase/ffmpeg)
at its commit `f7020e30bef9bf2c0d63a9d2ffcf7d225a033e48`, which built FFmpeg
8.1.3.

## What is built

- One static library, `ffmpeg`, that holds libavcodec, libavformat, libavutil,
  libavfilter, libswscale and libswresample. No shared library.
- Their public headers, installed beside it, so that `#include
  <libavformat/avformat.h>` works in whatever links the library.
- Every demuxer, parser and decoder of FFmpeg that needs no outside library,
  with the x86 code assembled by NASM, which the build compiles from source.
  Among them are the ones a chat client meets: Matroska and WebM, MP4 and MOV,
  Ogg, WAV, FLAC and MP3; H.264, HEVC, VP8, VP9; AAC, Opus, Vorbis, FLAC, MP3
  and PCM.
- AV1 in software through [dav1d](https://code.videolan.org/videolan/dav1d)
  1.5.5, which `build/dav1d.zig` compiles from source with its assembly.
- H.264, HEVC, AV1 and VP9 decoding on a GPU through Vulkan video. FFmpeg
  loads the Vulkan loader when it runs, so the build needs only Vulkan's
  headers, which it fetches.

Not built: the `ffmpeg` and `ffprobe` programs, libavdevice, the
documentation, FFmpeg's tests, any network protocol that needs a TLS library,
and the Vulkan encoders, filters and compute-shader decoders, which need a
shader compiler when they are built.

## Options

| Option | Default | What it does |
|---|---|---|
| `-Dvulkan` | on for Linux and Windows | Vulkan video decoding. Off, the build fetches no Vulkan headers. |
| `-Ddav1d` | on | AV1 in software through dav1d. Off, the build fetches no dav1d, and AV1 decodes only on a GPU. |
| `-Dvaapi` | off | VA-API decoding. It links the system's `libva`, `libva-drm` and `libdrm`, found with pkg-config. |
| `-Dgpl` | off | The parts of FFmpeg under the GPL. With it the whole library is under the GPL, version 2 or later. |

`-Dtarget` and `-Doptimize` are Zig's own. The library is compiled without
the checks of undefined behavior that a debug build of Zig adds to C, since
FFmpeg is not written to them.

## Use

```
zig fetch --save=ffmpeg git+https://github.com/gro-a-tog/ffmpeg#COMMIT
```

```zig
// build.zig
const ffmpeg = b.dependency("ffmpeg", .{
    .target = target,
    .optimize = optimize,
    // .vulkan = false, .dav1d = false, .vaapi = true, .gpl = true,
});
exe.root_module.linkLibrary(ffmpeg.artifact("ffmpeg"));
```

A C file of `exe` then includes FFmpeg's headers, and a Zig file reaches them
through a translation of the headers it needs.

`libavutil/hwcontext_vulkan.h` includes Vulkan's headers. A project that
includes it adds the ones FFmpeg was compiled against, or brings its own:

```zig
exe.root_module.addIncludePath(ffmpeg.namedLazyPath("vulkan_headers"));
```

## Check

```
zig build test
```

This builds `check/versions.c`, a C program that links the library, prints
the version of each of FFmpeg's libraries beside the one its header states,
and looks up the demuxers and the decoders that the options of the build
promise. It fails when a version differs or a part is missing.

## What the build fetches

| Package | From | Why |
|---|---|---|
| zlib | `allyourcodebase/zlib` at `4c7c61e452b5086bdf571d06b9efdc77d8124e2a` | FFmpeg's own use of zlib, such as in PNG and in Matroska. |
| NASM 3.01 | `deps/nasm`, a copy of the build of `allyourcodebase/nasm` at `d7356eadb2d7771542fe74e8fc0668bd78732b59` with one name changed for Zig master; it fetches `nasm-3.01.tar.gz` from nasm.us and another commit of `allyourcodebase/zlib` | Assembles the x86 code of FFmpeg and dav1d. It runs on the machine that builds. |
| Vulkan headers 1.4.363 | `KhronosGroup/Vulkan-Headers` at `6802bb4733b63ed5efd3adb308a6c885ef180ea1` | Only with `-Dvulkan`. |
| dav1d 1.5.5 | `code.videolan.org/videolan/dav1d` at `6c7bee685677fd997a431302be4fea8ea4017606` | Only with `-Ddav1d`. |

## Differences from the base

- FFmpeg 9.1 in place of 8.1.3, on Zig master.
- The options above. The base built neither Vulkan, dav1d nor VA-API.
- No Zig bindings: the base's `av.zig`, which declared FFmpeg's structs by
  hand, is gone.
- No libmp3lame, libvorbis or libogg. They served encoders and a second
  Vorbis decoder, FFmpeg decodes MP3 and Vorbis by itself, and their packages
  do not build on Zig master.
- No TLS option. The base linked mbedTLS or OpenSSL and listed no protocol
  that used them.
- `build/components.zig` and the lists of codecs, formats and filters are
  generated from what FFmpeg's own `configure` decides, where the base kept
  them by hand.

## Moving to another release of FFmpeg

1. Replace the directories of the libraries and `compat` with the release's,
   from its tarball or a checkout of its tag, in one commit that names the
   tag and its commit. This repository holds none of FFmpeg's history, so
   there is no tag here to merge.
2. Run `update/configure.sh <FFmpeg source tree> <scratch directory>`. It runs
   FFmpeg's `configure` with `zig cc` once for each set of options and keeps
   what each run decided. It needs make, pkg-config, nasm and the headers of
   Vulkan, dav1d, libva and libdrm on the machine, and builds nothing.
3. Run `update/sync.py <scratch directory>`. It writes `build/components.zig`,
   the lists, and `libavutil/ffversion.h`, and says which key of the hand-kept
   `overrides` in `build.zig` no longer exists.
4. `zig build test`.

`configure` decides for x86_64 Linux. `build.zig` sets what depends on the
target by hand, in `overrides`, and ties each SIMD extension to the CPU the
build targets, as the base did: a build for a baseline x86_64 leaves out the
code for AVX2, where FFmpeg's own build would compile it and choose when it
runs. Build with `-Dcpu` set to the CPU the program will run on.

## License

FFmpeg's, in `LICENSE.md`: the LGPL, version 2.1 or later, for a build without
`-Dgpl`. dav1d is under the BSD 2-clause license, zlib under the zlib license,
and NASM, which is not linked, under the BSD 2-clause license.
