#!/bin/sh
# Runs the configure script of an FFmpeg source tree once for each set of
# features the package can build, and keeps what each run decided: the
# config headers, the lists of components, and the commands make would run.
# update/sync.py turns the result into build/components.zig.
#
# usage: update/configure.sh <FFmpeg source tree> <output directory>
#
# It needs make, pkg-config, nasm, and the headers of Vulkan, dav1d, libva
# and libdrm on the machine. It builds nothing.
set -eu

src=$(cd "$1" && pwd)
mkdir -p "$2"
out=$(cd "$2" && pwd)

# What every variant shares. The package links zlib and nothing else that
# configure would find on the machine, builds no libavdevice, and keeps the
# V4L2 decoders that the kernel's own headers are enough for.
common="--disable-autodetect --enable-zlib --enable-v4l2-m2m --disable-avdevice \
--disable-doc --disable-programs --disable-shared --enable-static --enable-pic"

# Vulkan video decoding alone. The Vulkan encoders, the Vulkan filters and
# the hwaccels that decode with compute shaders need glslc when they are
# built, and the Vulkan backend of libswscale needs the SPIR-V headers.
vulkan="--enable-vulkan --disable-encoder=*_vulkan --disable-filter=*_vulkan \
--disable-hwaccel=apv_vulkan,dpx_vulkan,ffv1_vulkan,prores_vulkan,prores_raw_vulkan"
dav1d="--enable-libdav1d"
vaapi="--enable-vaapi --enable-libdrm"
gpl="--enable-gpl"

run() {
    name=$1
    shift
    mkdir -p "$out/$name"
    (
        cd "$out/$name"
        # shellcheck disable=SC2086
        "$src/configure" --cc="zig cc" $common "$@" >configure.log 2>&1
        make -n >make.log 2>/dev/null
        make -n install-headers DESTDIR=/destdir >install.log 2>/dev/null
    ) || {
        echo "configure failed for $name, see $out/$name/configure.log" >&2
        exit 1
    }
    echo "$name"
}

# shellcheck disable=SC2086
{
    run base &
    run vulkan $vulkan &
    run dav1d $dav1d &
    run vaapi $vaapi &
    run gpl $gpl &
    run all $vulkan $dav1d $vaapi $gpl &
    wait
}
