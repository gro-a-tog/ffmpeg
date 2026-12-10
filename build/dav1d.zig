//! Builds dav1d, the AV1 decoder that FFmpeg decodes through in software,
//! from the sources of its release, as `meson.build` and `src/meson.build`
//! of dav1d 1.5.5 build it. The x86 assembly goes through NASM and the
//! aarch64 assembly through the C compiler. Every other architecture gets
//! the C code alone.

const std = @import("std");

/// The release of dav1d that the manifest fetches.
pub const release = "1.5.5";

pub const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    /// The assembler for the x86 code. Without one an x86 target gets the
    /// C code alone.
    nasm: ?*std.Build.Step.Compile = null,
};

/// Returns the static library `dav1d`, which installs the headers of
/// `include/dav1d` beside it. `upstream` is the source tree of dav1d.
pub fn library(b: *std.Build, upstream: *std.Build.Dependency, options: Options) *std.Build.Step.Compile {
    const t = options.target.result;
    const is_windows = t.os.tag == .windows;
    const is_x86 = t.cpu.arch.isX86();
    const is_aarch64 = t.cpu.arch == .aarch64;
    const has_asm = (is_x86 and options.nasm != null) or is_aarch64;

    const config_h = b.addConfigHeader(.{ .style = .blank, .include_path = "config.h" }, .{
        .ARCH_AARCH64 = is_aarch64,
        .ARCH_ARM = t.cpu.arch.isArm(),
        .ARCH_LOONGARCH = t.cpu.arch.isLoongarch(),
        .ARCH_LOONGARCH32 = t.cpu.arch == .loongarch32,
        .ARCH_LOONGARCH64 = t.cpu.arch == .loongarch64,
        .ARCH_PPC64LE = t.cpu.arch == .powerpc64le,
        .ARCH_RISCV = t.cpu.arch.isRiscv(),
        .ARCH_RV32 = t.cpu.arch == .riscv32,
        .ARCH_RV64 = t.cpu.arch == .riscv64,
        .ARCH_X86 = is_x86,
        .ARCH_X86_32 = t.cpu.arch == .x86,
        .ARCH_X86_64 = t.cpu.arch == .x86_64,
        .CONFIG_16BPC = true,
        .CONFIG_8BPC = true,
        .CONFIG_ASM_DEBUG = false,
        .CONFIG_LOG = true,
        .ENDIANNESS_BIG = t.cpu.arch.endian() == .big,
        .HAVE_ALIGNED_ALLOC = !is_windows,
        .HAVE_ASM = has_asm,
        // Clang assembles every extension the aarch64 code asks for, and
        // has no `.func` directive.
        .HAVE_AS_ARCHEXT_DOTPROD_DIRECTIVE = is_aarch64,
        .HAVE_AS_ARCHEXT_I8MM_DIRECTIVE = is_aarch64,
        .HAVE_AS_ARCHEXT_SVE2_DIRECTIVE = is_aarch64,
        .HAVE_AS_ARCHEXT_SVE_DIRECTIVE = is_aarch64,
        .HAVE_AS_ARCH_DIRECTIVE = is_aarch64,
        .HAVE_AS_FUNC = false,
        .HAVE_C11_GENERIC = true,
        .HAVE_CLOCK_GETTIME = !is_windows,
        .HAVE_DLSYM = t.os.tag == .linux,
        .HAVE_DOTPROD = is_aarch64,
        .HAVE_ELF_AUX_INFO = false,
        .HAVE_GETAUXVAL = t.os.tag == .linux and !is_x86,
        .HAVE_I8MM = is_aarch64,
        .HAVE_IO_H = is_windows,
        .HAVE_MEMALIGN = t.os.tag == .linux,
        .HAVE_POSIX_MEMALIGN = !is_windows,
        .HAVE_PTHREAD_GETAFFINITY_NP = t.os.tag == .linux,
        .HAVE_PTHREAD_NP_H = false,
        .HAVE_PTHREAD_SETAFFINITY_NP = t.os.tag == .linux,
        .HAVE_PTHREAD_SETNAME_NP = t.os.tag == .linux,
        .HAVE_PTHREAD_SET_NAME_NP = false,
        .HAVE_SIGACTION = !is_windows,
        .HAVE_SVE = is_aarch64,
        .HAVE_SVE2 = is_aarch64,
        .HAVE_SYS_TYPES_H = true,
        .HAVE_UNISTD_H = true,
        // Leaves out the functions a CPU older than the target's would
        // take, as a release build of meson does.
        .TRIM_DSP_FUNCTIONS = options.optimize != .debug,
    });
    if (is_aarch64) {
        config_h.addIdent("AS_ARCH_LEVEL", "armv8.6-a+crc");
        config_h.addValues(.{ .PIC = 3 });
    }
    if (is_windows) config_h.addValues(.{
        ._WIN32_WINNT = 0x0601,
        .UNICODE = 1,
        ._UNICODE = 1,
        .__USE_MINGW_ANSI_STDIO = 1,
        ._CRT_DECLARE_NONSTDC_NAMES = 1,
        ._FILE_OFFSET_BITS = 64,
    });
    const has_prefix = t.os.tag.isDarwin() or (is_windows and t.cpu.arch == .x86);
    if (has_prefix) config_h.addValues(.{ .PREFIX = true });

    // meson writes this header from the tag of the checkout.
    const version_h = b.addWriteFiles().add("vcs_version.h", "#define DAV1D_VERSION \"" ++ release ++ "\"\n");

    var flags: std.ArrayList([]const u8) = .empty;
    flags.appendSlice(b.allocator, &.{
        "-std=c99",
        "-fvisibility=hidden",
        "-Wno-missing-field-initializers",
        "-Wno-unused-parameter",
    }) catch @panic("OOM");
    if (t.os.tag == .linux) flags.append(b.allocator, "-D_GNU_SOURCE") catch @panic("OOM");
    if (t.cpu.arch == .x86) flags.appendSlice(b.allocator, &.{ "-msse2", "-mfpmath=sse" }) catch @panic("OOM");
    if (options.optimize != .debug) flags.append(b.allocator, "-ffast-math") catch @panic("OOM");
    if (is_aarch64) flags.append(b.allocator, "-fno-align-functions") catch @panic("OOM");

    const lib = b.addLibrary(.{ .name = "dav1d", .root_module = createModule(b, upstream, options, config_h, version_h) });
    lib.root_module.addCSourceFiles(.{
        .root = upstream.path("src"),
        .files = &sources,
        .flags = flags.items,
    });
    if (is_windows) lib.root_module.addCSourceFiles(.{
        .root = upstream.path("src"),
        .files = &.{"win32/thread.c"},
        .flags = flags.items,
    });

    // The templates are compiled once for pictures of 8 bits and once for
    // pictures of more, each into one object.
    for ([_][]const u8{ "8", "16" }) |bitdepth| {
        const object = b.addObject(.{
            .name = b.fmt("dav1d_bitdepth_{s}", .{bitdepth}),
            .root_module = createModule(b, upstream, options, config_h, version_h),
        });
        const bitdepth_flags = std.mem.concat(b.allocator, []const u8, &.{
            flags.items,
            &.{b.fmt("-DBITDEPTH={s}", .{bitdepth})},
        }) catch @panic("OOM");
        object.root_module.addCSourceFiles(.{
            .root = upstream.path("src"),
            .files = &template_sources,
            .flags = bitdepth_flags,
        });
        lib.root_module.addObject(object);
    }

    if (has_asm and is_x86) {
        lib.root_module.addCSourceFiles(.{
            .root = upstream.path("src"),
            .files = &.{"x86/cpu.c"},
            .flags = flags.items,
        });
        const config_asm = b.addConfigHeader(.{ .style = .nasm, .include_path = "config.asm" }, .{
            .ARCH_X86_32 = t.cpu.arch == .x86,
            .ARCH_X86_64 = t.cpu.arch == .x86_64,
            // The SSE code of a target that has AVX is encoded with VEX.
            .FORCE_VEX_ENCODING = std.Target.x86.featureSetHas(t.cpu.features, .avx),
            .PIC = true,
            .STACK_ALIGNMENT = @as(i64, if (t.cpu.arch == .x86_64 or t.os.tag == .linux or t.os.tag.isDarwin()) 16 else 4),
        });
        config_asm.addIdent("private_prefix", "dav1d");
        if (has_prefix) config_asm.addValues(.{ .PREFIX = true });

        const format: []const u8 = switch (t.ofmt) {
            .coff => if (t.cpu.arch == .x86_64) "win64" else "win32",
            .macho => if (t.cpu.arch == .x86_64) "macho64" else "macho32",
            else => if (t.cpu.arch == .x86_64) "elf64" else "elf32",
        };
        // nasm requires a trailing slash on include directories
        const include: std.Build.Step.Run.PathArgOptions = .{ .prefix = "-I", .suffix = "/" };
        for (x86_assembly) |input_file| {
            const run = b.addRunArtifact(options.nasm.?);
            run.addArgs(&.{ "-f", format });
            run.addDirectoryArg2(upstream.path("src"), include);
            run.addDirectoryArg2(config_asm.getOutputDir(), include);
            run.addArgs(&.{"-o"});
            const stem = std.fs.path.stem(input_file);
            lib.root_module.addObjectFile(run.addOutputFileArg2(b.fmt("{s}.o", .{stem}), .{}));
            run.addFileArg2(upstream.path("src").path(b, input_file), .{});
        }
    }
    if (is_aarch64) {
        lib.root_module.addCSourceFiles(.{
            .root = upstream.path("src"),
            .files = &.{"arm/cpu.c"},
            .flags = flags.items,
        });
        lib.root_module.addCSourceFiles(.{
            .root = upstream.path("src"),
            .files = &aarch64_assembly,
            .language = .assembly_with_preprocessor,
        });
    }

    for (headers) |header| {
        lib.installHeader(upstream.path("include/dav1d").path(b, header), b.fmt("dav1d/{s}", .{header}));
    }
    return lib;
}

fn createModule(
    b: *std.Build,
    upstream: *std.Build.Dependency,
    options: Options,
    config_h: *std.Build.Step.ConfigHeader,
    version_h: std.Build.LazyPath,
) *std.Build.Module {
    const module = b.createModule(.{
        .target = options.target,
        .optimize = options.optimize,
        .link_libc = true,
        .pic = true,
        // dav1d is not written for the checks of undefined behavior that
        // a debug build of Zig compiles C with, and its assembly reads
        // past what they allow.
        .sanitize_c = .off,
    });
    module.addConfigHeader(config_h);
    module.addIncludePath(version_h.dirname());
    module.addIncludePath(upstream.path("."));
    module.addIncludePath(upstream.path("include/dav1d"));
    module.addIncludePath(upstream.path("include"));
    return module;
}

const headers = [_][]const u8{
    "common.h",
    "data.h",
    "dav1d.h",
    "headers.h",
    "picture.h",
    "version.h",
};

const sources = [_][]const u8{
    "cdf.c",
    "cpu.c",
    "ctx.c",
    "data.c",
    "decode.c",
    "dequant_tables.c",
    "getbits.c",
    "intra_edge.c",
    "itx_1d.c",
    "lf_mask.c",
    "lib.c",
    "log.c",
    "mem.c",
    "msac.c",
    "obu.c",
    "pal.c",
    "picture.c",
    "qm.c",
    "ref.c",
    "refmvs.c",
    "scan.c",
    "tables.c",
    "thread_task.c",
    "warpmv.c",
    "wedge.c",
};

const template_sources = [_][]const u8{
    "cdef_apply_tmpl.c",
    "cdef_tmpl.c",
    "fg_apply_tmpl.c",
    "filmgrain_tmpl.c",
    "ipred_prepare_tmpl.c",
    "ipred_tmpl.c",
    "itx_tmpl.c",
    "lf_apply_tmpl.c",
    "loopfilter_tmpl.c",
    "looprestoration_tmpl.c",
    "lr_apply_tmpl.c",
    "mc_tmpl.c",
    "recon_tmpl.c",
};

const x86_assembly = [_][]const u8{
    "x86/cpuid.asm",
    "x86/lf_mask.asm",
    "x86/msac.asm",
    "x86/pal.asm",
    "x86/refmvs.asm",
    "x86/itx_avx512.asm",
    "x86/cdef_avx2.asm",
    "x86/cdef_avx512.asm",
    "x86/itx_avx2.asm",
    "x86/cdef_sse.asm",
    "x86/itx_sse.asm",
    "x86/filmgrain_avx512.asm",
    "x86/ipred_avx512.asm",
    "x86/loopfilter_avx512.asm",
    "x86/looprestoration_avx512.asm",
    "x86/mc_avx512.asm",
    "x86/filmgrain_avx2.asm",
    "x86/ipred_avx2.asm",
    "x86/loopfilter_avx2.asm",
    "x86/looprestoration_avx2.asm",
    "x86/mc_avx2.asm",
    "x86/filmgrain_sse.asm",
    "x86/ipred_sse.asm",
    "x86/loopfilter_sse.asm",
    "x86/looprestoration_sse.asm",
    "x86/mc_sse.asm",
    "x86/cdef16_avx512.asm",
    "x86/filmgrain16_avx512.asm",
    "x86/ipred16_avx512.asm",
    "x86/itx16_avx512.asm",
    "x86/loopfilter16_avx512.asm",
    "x86/looprestoration16_avx512.asm",
    "x86/mc16_avx512.asm",
    "x86/cdef16_avx2.asm",
    "x86/filmgrain16_avx2.asm",
    "x86/ipred16_avx2.asm",
    "x86/itx16_avx2.asm",
    "x86/loopfilter16_avx2.asm",
    "x86/looprestoration16_avx2.asm",
    "x86/mc16_avx2.asm",
    "x86/cdef16_sse.asm",
    "x86/filmgrain16_sse.asm",
    "x86/ipred16_sse.asm",
    "x86/itx16_sse.asm",
    "x86/loopfilter16_sse.asm",
    "x86/looprestoration16_sse.asm",
    "x86/mc16_sse.asm",
};

const aarch64_assembly = [_][]const u8{
    "arm/64/itx.S",
    "arm/64/lf_mask.S",
    "arm/64/looprestoration_common.S",
    "arm/64/msac.S",
    "arm/64/refmvs.S",
    "arm/64/cdef.S",
    "arm/64/filmgrain.S",
    "arm/64/ipred.S",
    "arm/64/loopfilter.S",
    "arm/64/looprestoration.S",
    "arm/64/mc.S",
    "arm/64/mc_dotprod.S",
    "arm/64/cdef16.S",
    "arm/64/filmgrain16.S",
    "arm/64/ipred16.S",
    "arm/64/itx16.S",
    "arm/64/loopfilter16.S",
    "arm/64/looprestoration16.S",
    "arm/64/mc16.S",
    "arm/64/mc16_sve.S",
};
