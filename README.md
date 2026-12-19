# ffmpeg

[FFmpeg](https://ffmpeg.org/) 9.1, built with `build.zig` in place of
FFmpeg's own build system. `zig build` compiles FFmpeg's libraries into one
static library and installs their headers. The only tool it needs is Zig.

This repository is the build alone, with no Zig bindings. The bindings are
in [zig-ffmpeg](https://github.com/gro-a-tog/zig-ffmpeg), which depends on
this repository. A project that uses FFmpeg as a C library depends on this
one alone.

It is a fork of [allyourcodebase/ffmpeg](https://github.com/allyourcodebase/ffmpeg)
at commit `f7020e30bef9bf2c0d63a9d2ffcf7d225a033e48`, which built FFmpeg
8.1.3.

The build requires Zig master. `build.zig.zon` names the oldest compiler
that builds it. `-Dvaapi` also needs the system's libva, libva-drm and
libdrm, and pkg-config to find them.

## What is built

- **Library.** One static library, `ffmpeg`, holds libavcodec,
  libavformat, libavutil, libavfilter, libswscale and libswresample. There
  is no shared library.
- **Headers.** The public headers are installed beside the library, so
  `#include <libavformat/avformat.h>` works in whatever links it.
- **Components.** Every decoder, encoder, demuxer, muxer, parser and
  filter of FFmpeg that needs no outside library. They include Matroska
  and WebM, MP4 and MOV, Ogg, WAV, FLAC and MP3, and H.264, HEVC, VP8,
  VP9, AAC, Opus, Vorbis, FLAC, MP3 and PCM. The x86 assembly goes through
  NASM, which the build compiles from source.
- **AV1 in software.** [dav1d](https://code.videolan.org/videolan/dav1d)
  1.5.5, which `build/dav1d.zig` compiles from source with its assembly
  for x86 and aarch64.
- **Vulkan video.** H.264, HEVC, AV1 and VP9 decode on a GPU. FFmpeg
  loads the Vulkan loader at run time, so the build needs only Vulkan's
  headers, which it fetches.
- **V4L2.** On Linux, the V4L2 memory-to-memory decoders and encoders,
  which need only the kernel's headers.
- **Network protocols.** The ones that need no TLS library, such as HTTP,
  RTMP, TCP and UDP.

Not built:

- The `ffmpeg` and `ffprobe` programs.
- libavdevice.
- The documentation and FFmpeg's tests.
- Network protocols that need a TLS library.
- The Vulkan encoders and filters, the Vulkan decoders that run on compute
  shaders, and libswscale's Vulkan backend. They need a shader compiler or
  the SPIR-V headers to build.

## Options

| Option | Default | What it does |
|---|---|---|
| `-Dvulkan` | on for Linux and Windows | Builds Vulkan video decoding. When off, the build fetches no Vulkan headers. |
| `-Ddav1d` | on | Builds AV1 decoding in software through dav1d. When off, the build fetches no dav1d, and AV1 decodes only on a GPU. |
| `-Dvaapi` | off | Builds VA-API decoding. It links the system's `libva`, `libva-drm` and `libdrm`, found with pkg-config. |
| `-Dgpl` | off | Builds the parts of FFmpeg under the GPL. The whole library is then under the GPL, version 2 or later. |

`-Dtarget`, `-Dcpu` and `-Doptimize` are Zig's own. The build always
compiles FFmpeg without the undefined-behavior checks that Zig adds to C
in a debug build, because FFmpeg is not written for them. For example,
libswscale stores four bytes at a time into picture rows that may start
at any address, which the alignment check traps.

## Install

```sh
zig fetch --save git+https://github.com/gro-a-tog/ffmpeg#<commit>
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

C code in `exe` can then include FFmpeg's headers. Zig code uses a
translation of the headers it needs, or the bindings in zig-ffmpeg.

`libavutil/hwcontext_vulkan.h` includes Vulkan's headers. A project that
includes it adds the headers FFmpeg was compiled against, or its own:

```zig
exe.root_module.addIncludePath(ffmpeg.namedLazyPath("vulkan_headers"));
```

## Build and test

| Command | What it does |
|---|---|
| `zig build` | Builds the library and installs it with its headers. |
| `zig build test` | Builds and runs `check/versions.c`, a C program that links the library. |

The check program prints the version of each of FFmpeg's libraries beside
the version its header states. It also looks up the demuxers and decoders
that the build's options promise. It fails when a version differs or a
part is missing.

## CPU features

`build.zig` turns each SIMD extension on or off by the CPU the build
targets, as the base did. FFmpeg's own build compiles code for every
extension and picks one at run time.

By default, Zig targets the CPU of the build machine. A build for a
baseline x86_64, such as `-Dtarget=x86_64-linux`, leaves out the AVX2
code. Set `-Dcpu` to the CPU the program will run on.

## Dependencies

The build fetches these packages:

| Package | From | Why |
|---|---|---|
| zlib | `allyourcodebase/zlib` at `4c7c61e452b5086bdf571d06b9efdc77d8124e2a` | FFmpeg uses zlib directly, for example in PNG and Matroska. |
| NASM 3.01 | `deps/nasm`, a copy of the build of `allyourcodebase/nasm` at `d7356eadb2d7771542fe74e8fc0668bd78732b59` with one name changed for Zig master. It fetches `nasm-3.01.tar.gz` from nasm.us and another commit of `allyourcodebase/zlib`. | Assembles the x86 code of FFmpeg and dav1d. It runs on the build machine. |
| Vulkan headers 1.4.363 | `KhronosGroup/Vulkan-Headers` at `6802bb4733b63ed5efd3adb308a6c885ef180ea1` | Only with `-Dvulkan`. |
| dav1d 1.5.5 | `code.videolan.org/videolan/dav1d` at `6c7bee685677fd997a431302be4fea8ea4017606` | Only with `-Ddav1d`. |

## Differences from allyourcodebase/ffmpeg

- FFmpeg 9.1 in place of 8.1.3, on Zig master.
- The options above. The base built neither Vulkan, dav1d nor VA-API.
- No Zig bindings. The base's `av.zig`, which declared FFmpeg's structs by
  hand, is gone.
- No libmp3lame, libvorbis or libogg. They served encoders and a second
  Vorbis decoder. FFmpeg decodes MP3 and Vorbis by itself, and their
  packages do not build on Zig master.
- No TLS option. The base linked mbedTLS or OpenSSL, but listed no
  protocol that used them.
- `build/components.zig` and the lists of codecs, formats and filters are
  generated from what FFmpeg's own `configure` decides. The base kept them
  by hand.

## Moving to another FFmpeg release

[docs/updating.md](docs/updating.md) describes the steps.

## License

FFmpeg's license, as [LICENSE.md](LICENSE.md) describes it. A build
without `-Dgpl` is under the LGPL, version 2.1 or later. A build with
`-Dgpl` is under the GPL, version 2 or later.

dav1d is under the BSD 2-clause license, and zlib under the zlib license.
NASM, which is not linked into the library, is under the BSD 2-clause
license.
