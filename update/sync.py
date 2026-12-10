#!/usr/bin/env python3
"""Writes what the build takes from FFmpeg's configure script.

usage: update/sync.py <output directory of update/configure.sh>

It reads the variants that update/configure.sh ran and writes, in the
package:

  build/components.zig         the keys of config.h and config_components.h,
                               the sources and the installed headers, each
                               with the feature that turns it on
  libavcodec/codec_list.c      and the six other lists FFmpeg includes, where
                               an entry that is not always on sits inside
                               `#if CONFIG_...`
  libavutil/ffversion.h        the version of the release

A key that depends on the target is not configure's to decide for every
target. build.zig names those in `overrides`, and this script reads their
names there so that the lists guard them too.
"""

import os
import re
import subprocess
import sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# The variants of update/configure.sh. `base` and `all` are the two ends,
# and each other one turns on the feature of its name.
features = ["vulkan", "dav1d", "vaapi", "gpl"]
variants = ["base"] + features + ["all"]

# What configure turns on because this machine has the headers for it, and
# the package cannot build. The Vulkan backend of libswscale needs the
# SPIR-V headers, which the package does not fetch.
never_keys = {"HAVE_SPIRV_UNIFIED1_SPIRV_H", "CONFIG_SWSCALE_VULKAN"}
# What configure turns on because of a tool or a header it found here, and
# iconv, which it takes from glibc and the package has always left off.
never_keys |= {
    "HAVE_VALGRIND_VALGRIND_H",
    "HAVE_VALGRIND_MEMCHECK_H",
    "HAVE_MAKEINFO_HTML",
    "HAVE_PERL",
    "HAVE_POD2MAN",
    "HAVE_XMLLINT",
    "CONFIG_ICONV",
}
never_sources = re.compile(
    r"libswscale/vulkan/"
    # What libswscale's aarch64 code includes as text, and the program that
    # writes its NEON code, which build.zig builds for the host.
    r"|libswscale/aarch64/(ops_asmgen|ops_entries|ops_impl_conv|ops_static|rasm|rasm_print)\.c$"
)

# Sources that make builds on Linux and that another system cannot build.
os_of = [
    (re.compile(r"libavformat/unix\.c$"), "not_windows"),
    (re.compile(r"libavcodec/v4l2_.*\.c$"), "linux"),
]

# Sources that only Windows builds, which configure on Linux never names.
windows_sources = [
    "libavfilter/vf_deinterlace_d3d12.c",
    "libavfilter/vf_mestimate_d3d12.c",
]

# Directories that hold the code of one architecture. The build compiles
# the ones of its target, so every file in them is listed. The x86 files
# are the ones make builds, since some of them are templates that others
# include.
other_arch_dirs = ["aarch64", "arm", "loongarch", "mips", "neon", "ppc", "riscv", "sparc", "wasm"]

list_files = {
    "libavcodec/codec_list.c": lambda n: n,
    "libavcodec/parser_list.c": lambda n: n,
    "libavcodec/bsf_list.c": lambda n: n,
    "libavformat/demuxer_list.c": lambda n: n,
    "libavformat/muxer_list.c": lambda n: n,
    "libavformat/protocol_list.c": lambda n: n,
    # A filter is named ff_vf_scale and its key is CONFIG_SCALE_FILTER.
    "libavfilter/filter_list.c": lambda n: n.split("_", 1)[1] + "_filter",
}


# Entries configure writes into a list whatever is enabled.
fixed_entries = {
    "source_bsf",
    "sink_bsf",
    "asrc_abuffer",
    "vsrc_buffer",
    "asink_abuffer",
    "vsink_buffer",
}


def fail(message):
    sys.exit("sync.py: " + message)


def defines(path):
    found = {}
    for line in open(path):
        m = re.match(r"#define (\w+) (.*)$", line)
        if m:
            found[m.group(1)] = m.group(2)
    return found


def when_of(on):
    """Names the condition under which something is on, from the variants
    in which it was on."""
    on = set(on)
    if on == set(variants):
        return "always"
    if not on:
        return "never"
    if "base" not in on and "all" in on:
        return "_or_".join(f for f in features if f in on)
    off = set(variants) - on
    if "base" in on and "all" in off and len(off) == 2:
        return "not_" + (off - {"all"}).pop()
    fail("on in %s, which no option of the build describes" % sorted(on))


def keys(cfg, name):
    per = {v: defines(os.path.join(cfg, v, name)) for v in variants}
    out = []
    for key, value in per["base"].items():
        if any(key not in per[v] for v in variants):
            fail("%s is missing from a variant of %s" % (key, name))
        values = [per[v][key] for v in variants]
        if not all(v in ("0", "1") for v in values):
            continue
        on = [] if key in never_keys else [v for v in variants if per[v][key] == "1"]
        out.append((key, when_of(on)))
    return out


def built(cfg, variant):
    found = set()
    for line in open(os.path.join(cfg, variant, "make.log")):
        m = re.match(r'printf "(CC|X86ASM)\\t%s\\n" \S+;.* src/(\S+)$', line)
        if m:
            found.add(m.group(2))
    return found


def sources(cfg):
    per = {v: built(cfg, v) for v in variants}
    out = {}
    for path in sorted(set().union(*per.values())):
        if never_sources.search(path):
            continue
        system = "any"
        for pattern, name in os_of:
            if pattern.search(path):
                system = name
        out[path] = (when_of(v for v in variants if path in per[v]), system)
    for path in windows_sources:
        out[path] = ("always", "windows")
    tracked = subprocess.run(
        ["git", "ls-files", "lib*"], cwd=root, capture_output=True, text=True, check=True
    ).stdout.split()
    for path in tracked:
        parts = path.split("/")
        # The package builds no libavdevice.
        if parts[0] == "libavdevice":
            continue
        if not any(d in parts[1:-1] for d in other_arch_dirs):
            continue
        if not re.search(r"\.(c|S)$", path) or re.search(r"_(template|tablegen)\.c$", path):
            continue
        if never_sources.search(path):
            continue
        out[path] = ("always", "any")
    for path in out:
        if not os.path.exists(os.path.join(root, path)):
            fail("%s is built by make and is not in the package" % path)
    return sorted(out.items())


def headers(cfg):
    found = set()
    for line in open(os.path.join(cfg, "all", "install.log")):
        _, found_install, files = line.partition("install -m 644 ")
        if not found_install:
            continue
        for word in files.split():
            m = re.search(r"(lib\w+/[\w.]+\.h)$", word)
            if m:
                found.add(m.group(1))
    # The build writes avconfig.h for its target and installs it by itself.
    found.discard("libavutil/avconfig.h")
    for path in found:
        if not os.path.exists(os.path.join(root, path)):
            fail("%s is installed by make and is not in the package" % path)
    return sorted(found)


def override_names():
    text = open(os.path.join(root, "build.zig")).read()
    m = re.search(r"\n    const overrides = \.\{\n(.*?)\n    \};\n", text, re.S)
    if not m:
        fail("build.zig has no `const overrides = .{`")
    return set(re.findall(r"^        \.(\w+) = ", m.group(1), re.M))


def write_lists(cfg, component_keys, overridden):
    when = dict(component_keys)
    for path, key_of in list_files.items():
        out = []
        for line in open(os.path.join(cfg, "all", path)):
            m = re.match(r"    &ff_(\w+),$", line)
            if not m or m.group(1) in fixed_entries:
                out.append(line)
                continue
            key = "CONFIG_" + key_of(m.group(1)).upper()
            if key not in when:
                fail("%s names %s, and config_components.h has no %s" % (path, m.group(1), key))
            if when[key] == "always" and key not in overridden:
                out.append(line)
            else:
                out += ["#if %s\n" % key, line, "#endif\n"]
        if any(line.startswith("#if ") for line in out):
            # The file that includes a list does not always include the
            # header that the conditions read, and an undefined name in a
            # condition counts as zero without a word.
            out.insert(0, '#include "config_components.h"\n')
        open(os.path.join(root, path), "w").write("".join(out))


def zig_keys(name, doc, entries):
    lines = ["", doc, "pub const %s = [_]Key{" % name]
    lines += ['    .{ .name = "%s", .when = .%s },' % e for e in entries]
    lines.append("};")
    return lines


def main():
    if len(sys.argv) != 2:
        fail("usage: update/sync.py <output directory of update/configure.sh>")
    cfg = sys.argv[1]

    version = open(os.path.join(cfg, "all", "libavutil", "ffversion.h")).read()
    m = re.search(r'#define FFMPEG_VERSION "n?([^"]+)"', version)
    if not m:
        fail("no FFMPEG_VERSION in libavutil/ffversion.h")
    release = m.group(1)
    open(os.path.join(root, "libavutil", "ffversion.h"), "w").write(version)

    config = keys(cfg, "config.h")
    components = keys(cfg, "config_components.h")
    srcs = sources(cfg)
    used = sorted(
        {w for _, w in config + components} | {w for _, (w, _) in srcs},
        key=lambda w: (w not in ("always", "never"), w),
    )

    lines = [
        "//! This file is generated by update/sync.py from what the configure script",
        "//! of FFmpeg %s decides for x86_64-linux. Change the script, not this file." % release,
        "",
        "/// The release of FFmpeg that the package builds.",
        'pub const release = "%s";' % release,
        "",
        "/// What the build has to have on for a key to be 1 or a source to be",
        "/// compiled.",
        "pub const When = enum {",
    ]
    lines += ["    %s," % w for w in used]
    lines += [
        "};",
        "",
        "/// The systems a source compiles for.",
        "pub const Os = enum { any, linux, windows, not_windows };",
        "",
        "pub const Key = struct {",
        "    name: []const u8,",
        "    when: When,",
        "};",
        "",
        "pub const Source = struct {",
        "    path: []const u8,",
        "    when: When = .always,",
        "    os: Os = .any,",
        "};",
    ]
    lines += zig_keys(
        "config",
        "/// The keys of config.h and config.asm whose value is 0 or 1.",
        config,
    )
    lines += zig_keys(
        "components",
        "/// The keys of config_components.h and config_components.asm.",
        components,
    )
    lines += [
        "",
        "/// The C and assembly sources of the libraries. The sources of another",
        "/// architecture than x86 are all here, and the build takes the ones of",
        "/// its target by their directory.",
        "pub const sources = [_]Source{",
    ]
    for path, (when, system) in srcs:
        fields = ['.path = "%s"' % path]
        if when != "always":
            fields.append(".when = .%s" % when)
        if system != "any":
            fields.append(".os = .%s" % system)
        lines.append("    .{ %s }," % ", ".join(fields))
    lines += [
        "};",
        "",
        "/// The headers `make install` installs, but for avconfig.h, which the",
        "/// build writes.",
        "pub const headers = [_][]const u8{",
    ]
    lines += ['    "%s",' % h for h in headers(cfg)]
    lines.append("};")
    os.makedirs(os.path.join(root, "build"), exist_ok=True)
    open(os.path.join(root, "build", "components.zig"), "w").write("\n".join(lines) + "\n")

    overridden = override_names()
    known = {k for k, _ in config + components}
    for name in sorted(overridden - known):
        print("build.zig overrides %s, which configure no longer writes" % name)
    write_lists(cfg, components, overridden)

    for name in ("config.h", "config_components.h"):
        other = defines(os.path.join(cfg, "base", name))
        print("%s: %d keys, %d of them not 0 or 1:" % (name, len(other), sum(v not in "01" for v in other.values())))
        for key, value in other.items():
            if value not in ("0", "1"):
                print("  %s %s" % (key, value))
    print("%d sources, %d headers, FFmpeg %s" % (len(srcs), len(headers(cfg)), release))


if __name__ == "__main__":
    main()
