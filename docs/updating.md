# Moving to another FFmpeg release

The build takes its lists of components and sources from what FFmpeg's
own `configure` script decides. The scripts in `update/` run `configure`
and write its decisions into the build.

## Steps

1. Replace the library directories and `compat` with the release's, from
   its tarball or a checkout of its tag. Do it in one commit that names
   the tag and its commit. This repository holds none of FFmpeg's history,
   so there is no tag here to merge.
2. Run `update/configure.sh <FFmpeg source tree> <scratch directory>`. It
   runs FFmpeg's `configure` with `zig cc` once for each set of options,
   and keeps what each run decided. It needs make, pkg-config, nasm, and
   the headers of Vulkan, dav1d, libva and libdrm. It builds nothing.
3. Run `update/sync.py <scratch directory>`, which needs Python 3. It
   writes `build/components.zig`, the component lists and
   `libavutil/ffversion.h`. It also reports each key of the hand-kept
   `overrides` in `build.zig` that no longer exists.
4. Run `zig build test`.

## What configure does not decide

`configure` decides for x86_64 Linux. `build.zig` sets what depends on the
target by hand, in `overrides`.
