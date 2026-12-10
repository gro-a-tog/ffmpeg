const std = @import("std");
const components = @import("build/components.zig");
const dav1d = @import("build/dav1d.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const t = target.result;
    const is_darwin = t.os.tag.isDarwin();
    const is_windows = t.os.tag == .windows;

    const features: Features = .{
        .vulkan = b.option(
            bool,
            "vulkan",
            "Decode H.264, HEVC, AV1 and VP9 on the GPU through Vulkan video (default: on for Linux and Windows)",
        ) orelse (t.os.tag == .linux or is_windows),
        .dav1d = b.option(
            bool,
            "dav1d",
            "Decode AV1 in software through dav1d, which the build compiles from source (default: on)",
        ) orelse true,
        .vaapi = b.option(
            bool,
            "vaapi",
            "Decode through VA-API, which links the system's libva, libva-drm and libdrm (default: off)",
        ) orelse false,
        .gpl = b.option(
            bool,
            "gpl",
            "Build the parts of FFmpeg under the GPL, which puts the whole library under it (default: off)",
        ) orelse false,
    };

    // zlib is configured twice, for FFmpeg here and for the assembler
    // below, and one package configured two ways in one namespace fails
    // the configuration, so each takes a namespace of its own.
    const libz_dep = b.createNamespace().dependency("libz", .{
        .target = target,
        .optimize = optimize,
    });

    const omit_frame_pointer = false;
    const pic = true;
    const lib = b.addLibrary(.{
        .name = "ffmpeg",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .omit_frame_pointer = omit_frame_pointer,
            .pic = pic,
            // A debug build of Zig compiles C with checks of undefined
            // behavior, and FFmpeg is not written to them: libswscale stores
            // four bytes at a time into a picture whose rows the caller may
            // start at any address, which the check of alignment traps.
            .sanitize_c = .off,
        }),
    });
    lib.root_module.linkLibrary(libz_dep.artifact("z"));
    lib.root_module.addIncludePath(b.path("."));
    if (features.vulkan) {
        if (b.lazyDependency("vulkan_headers", .{})) |vulkan_headers| {
            lib.root_module.addIncludePath(vulkan_headers.path("include"));
            // FFmpeg's libavutil/hwcontext_vulkan.h includes Vulkan's
            // headers. A project that includes it takes them from here, or
            // brings its own.
            b.addNamedLazyPath("vulkan_headers", vulkan_headers.path("include"));
        }
    }
    // The assembler runs on the host and is optimized whatever mode FFmpeg
    // is built in. FFmpeg and dav1d both put their x86 code through it.
    const nasm_exe: ?*std.Build.Step.Compile = if (t.cpu.arch.isX86())
        b.createNamespace().dependency("nasm", .{ .optimize = .fast }).artifact("nasm")
    else
        null;
    if (features.dav1d) {
        if (b.lazyDependency("dav1d", .{})) |upstream| {
            lib.root_module.linkLibrary(dav1d.library(b, upstream, .{
                .target = target,
                .optimize = optimize,
                .nasm = nasm_exe,
            }));
        }
    }
    if (features.vaapi) {
        for ([_][]const u8{ "libva", "libva-drm", "libdrm" }) |name| {
            lib.root_module.linkSystemLibrary(name, .{ .use_pkg_config = .force });
        }
    }
    if (is_windows) {
        // Upstream configure's mingw EXTRALIBS.
        lib.root_module.linkSystemLibrary("ws2_32", .{});
        lib.root_module.linkSystemLibrary("bcrypt", .{});
    }

    const avconfig_h = b.addConfigHeader(.{
        .style = .blank,
        .include_path = "libavutil/avconfig.h",
    }, .{
        .AV_HAVE_BIGENDIAN = t.cpu.arch.endian() == .big,
        .AV_HAVE_FAST_UNALIGNED = fastUnalignedLoads(t),
    });
    lib.root_module.addConfigHeader(avconfig_h);

    // What configure decides from the target. build/components.zig has
    // every key with the value configure gave it for x86_64-linux, and a
    // key named here takes this value instead.
    const overrides = .{
        .ARCH_AARCH64 = t.cpu.arch.isAarch64(),
        .ARCH_ARM = t.cpu.arch.isArm(),
        .ARCH_LOONGARCH = switch (t.cpu.arch) {
            .loongarch32, .loongarch64 => true,
            else => false,
        },
        .ARCH_LOONGARCH32 = t.cpu.arch == .loongarch32,
        .ARCH_LOONGARCH64 = t.cpu.arch == .loongarch64,
        .ARCH_M68K = t.cpu.arch == .m68k,
        .ARCH_MIPS = switch (t.cpu.arch) {
            .mips, .mipsel => true,
            else => false,
        },
        .ARCH_MIPS64 = switch (t.cpu.arch) {
            .mips64, .mips64el => true,
            else => false,
        },
        .ARCH_PPC = t.cpu.arch.isPowerpc(),
        .ARCH_PPC64 = t.cpu.arch.isPowerpc64(),
        .ARCH_RISCV = t.cpu.arch.isRiscv(),
        .ARCH_S390 = t.cpu.arch == .s390x,
        .ARCH_SPARC = t.cpu.arch.isSparc(),
        .ARCH_SPARC64 = t.cpu.arch == .sparc64,
        .ARCH_WASM = t.cpu.arch.isWasm(),
        .ARCH_X86 = t.cpu.arch.isX86(),
        .ARCH_X86_32 = t.cpu.arch == .x86,
        .ARCH_X86_64 = t.cpu.arch == .x86_64,
        .HAVE_ARMV5TE = have_arm_feat(t, .v5te),
        .HAVE_ARMV6 = have_arm_feat(t, .v6),
        .HAVE_ARMV6T2 = have_arm_feat(t, .v6t2),
        .HAVE_ARMV8 = have_arm_feat(t, .v8) or have_aarch64_feat(t, .aclass),
        .HAVE_ARM_AES = have_arm_feat(t, .aes) or have_aarch64_feat(t, .aes),
        .HAVE_ARM_CRC = have_arm_feat(t, .crc) or have_aarch64_feat(t, .crc),
        .HAVE_DOTPROD = have_arm_feat(t, .dotprod) or have_aarch64_feat(t, .dotprod),
        .HAVE_I8MM = have_arm_feat(t, .i8mm) or have_aarch64_feat(t, .i8mm),
        .HAVE_PMULL = have_aarch64_feat(t, .aes),
        .HAVE_EOR3 = have_aarch64_feat(t, .sha3),
        .HAVE_NEON = have_arm_feat(t, .neon) or have_aarch64_feat(t, .neon),
        .HAVE_VFP = have_arm_feat(t, .vfp2),
        .HAVE_VFPV3 = have_arm_feat(t, .vfp3),
        .HAVE_SVE = have_aarch64_feat(t, .sve),
        .HAVE_SVE2 = have_aarch64_feat(t, .sve2),
        .HAVE_SME = have_aarch64_feat(t, .sme),
        .HAVE_SME_I16I64 = have_aarch64_feat(t, .sme_i16i64),
        .HAVE_SME2 = have_aarch64_feat(t, .sme2),
        .HAVE_ALTIVEC = have_ppc_feat(t, .altivec),
        .HAVE_LDBRX = have_ppc_feat(t, .ldbrx),
        .HAVE_POWER8 = have_ppc_feat(t, .power8_vector),
        .HAVE_VSX = have_ppc_feat(t, .vsx),
        .HAVE_SIMD128 = have_wasm_feat(t, .simd128),
        .HAVE_AESNI = have_x86_feat(t, .aes),
        .HAVE_CLMUL = have_x86_feat(t, .pclmul),
        .HAVE_AMD3DNOW = have_x86_feat(t, .@"3dnow"),
        .HAVE_AMD3DNOWEXT = have_x86_feat(t, .@"3dnow"),
        .HAVE_AVX = have_x86_feat(t, .avx),
        .HAVE_AVX2 = have_x86_feat(t, .avx2),
        .HAVE_AVX512 = have_x86_feat(t, .avx512f),
        .HAVE_AVX512ICL = have_x86_feat(t, .avx512f),
        .HAVE_FMA3 = have_x86_feat(t, .fma),
        .HAVE_FMA4 = have_x86_feat(t, .fma4),
        .HAVE_MMX = have_x86_feat(t, .mmx),
        .HAVE_MMXEXT = have_x86_feat(t, .mmx),
        .HAVE_SSE = have_x86_feat(t, .sse),
        .HAVE_SSE2 = have_x86_feat(t, .sse2),
        .HAVE_SSE3 = have_x86_feat(t, .sse3),
        .HAVE_SSE4 = have_x86_feat(t, .sse4_1),
        .HAVE_SSE42 = have_x86_feat(t, .sse4_2),
        .HAVE_SSSE3 = have_x86_feat(t, .ssse3),
        .HAVE_XOP = have_x86_feat(t, .xop),
        .HAVE_I686 = have_x86_feat(t, .cmov) and
            have_x86_feat(t, .cx8) and
            have_x86_feat(t, .vzeroupper) and
            have_x86_feat(t, .@"387"),
        .HAVE_MIPSFPU = haveMipsHardFloat(t),
        .HAVE_MIPS32R2 = have_mips_feat(t, .mips32r2),
        .HAVE_MIPS32R5 = have_mips_feat(t, .mips32r5),
        .HAVE_MIPS64R2 = have_mips_feat(t, .mips64r2),
        .HAVE_MIPS32R6 = have_mips_feat(t, .mips32r6),
        .HAVE_MIPS64R6 = have_mips_feat(t, .mips64r6),
        .HAVE_MIPSDSP = have_mips_feat(t, .dsp),
        .HAVE_MIPSDSPR2 = have_mips_feat(t, .dspr2),
        .HAVE_MSA = have_mips_feat(t, .msa),
        .HAVE_ARMV5TE_EXTERNAL = have_arm_feat(t, .v5te),
        .HAVE_ARMV6_EXTERNAL = have_arm_feat(t, .v6),
        .HAVE_ARMV6T2_EXTERNAL = have_arm_feat(t, .v6t2),
        .HAVE_ARMV8_EXTERNAL = have_arm_feat(t, .v8) or have_aarch64_feat(t, .aclass),
        .HAVE_ARM_AES_EXTERNAL = have_arm_feat(t, .aes) or have_aarch64_feat(t, .aes),
        .HAVE_ARM_CRC_EXTERNAL = have_arm_feat(t, .crc) or have_aarch64_feat(t, .crc),
        .HAVE_DOTPROD_EXTERNAL = have_arm_feat(t, .dotprod) or have_aarch64_feat(t, .dotprod),
        .HAVE_I8MM_EXTERNAL = have_arm_feat(t, .i8mm) or have_aarch64_feat(t, .i8mm),
        .HAVE_PMULL_EXTERNAL = have_aarch64_feat(t, .aes),
        .HAVE_EOR3_EXTERNAL = have_aarch64_feat(t, .sha3),
        .HAVE_NEON_EXTERNAL = have_arm_feat(t, .neon) or have_aarch64_feat(t, .neon),
        .HAVE_VFP_EXTERNAL = have_arm_feat(t, .vfp2),
        .HAVE_VFPV3_EXTERNAL = have_arm_feat(t, .vfp3),
        .HAVE_SVE_EXTERNAL = have_aarch64_feat(t, .sve),
        .HAVE_SVE2_EXTERNAL = have_aarch64_feat(t, .sve2),
        .HAVE_SME_EXTERNAL = have_aarch64_feat(t, .sme),
        .HAVE_SME_I16I64_EXTERNAL = have_aarch64_feat(t, .sme_i16i64),
        .HAVE_SME2_EXTERNAL = have_aarch64_feat(t, .sme2),
        .HAVE_ALTIVEC_EXTERNAL = have_ppc_feat(t, .altivec),
        .HAVE_LDBRX_EXTERNAL = have_ppc_feat(t, .ldbrx),
        .HAVE_POWER8_EXTERNAL = have_ppc_feat(t, .power8_vector),
        .HAVE_VSX_EXTERNAL = have_ppc_feat(t, .vsx),
        .HAVE_SIMD128_EXTERNAL = have_wasm_feat(t, .simd128),
        .HAVE_AESNI_EXTERNAL = have_x86_feat(t, .aes),
        .HAVE_CLMUL_EXTERNAL = have_x86_feat(t, .pclmul),
        .HAVE_AMD3DNOW_EXTERNAL = have_x86_feat(t, .@"3dnow"),
        .HAVE_AMD3DNOWEXT_EXTERNAL = have_x86_feat(t, .@"3dnowa"),
        .HAVE_AVX_EXTERNAL = have_x86_feat(t, .avx),
        .HAVE_AVX2_EXTERNAL = have_x86_feat(t, .avx2),
        .HAVE_AVX512_EXTERNAL = have_x86_feat(t, .avx512f),
        .HAVE_AVX512ICL_EXTERNAL = have_x86_feat(t, .avx512f),
        .HAVE_FMA3_EXTERNAL = have_x86_feat(t, .fma),
        .HAVE_FMA4_EXTERNAL = have_x86_feat(t, .fma4),
        .HAVE_MMX_EXTERNAL = have_x86_feat(t, .mmx),
        .HAVE_MMXEXT_EXTERNAL = have_x86_feat(t, .mmx),
        .HAVE_SSE_EXTERNAL = have_x86_feat(t, .sse),
        .HAVE_SSE2_EXTERNAL = have_x86_feat(t, .sse2),
        .HAVE_SSE3_EXTERNAL = have_x86_feat(t, .sse3),
        .HAVE_SSE4_EXTERNAL = have_x86_feat(t, .sse4_1),
        .HAVE_SSE42_EXTERNAL = have_x86_feat(t, .sse4_2),
        .HAVE_SSSE3_EXTERNAL = have_x86_feat(t, .ssse3),
        .HAVE_XOP_EXTERNAL = have_x86_feat(t, .xop),
        .HAVE_I686_EXTERNAL = have_x86_feat(t, .cmov) and
            have_x86_feat(t, .cx8) and
            have_x86_feat(t, .vzeroupper) and
            have_x86_feat(t, .@"387"),
        .HAVE_MIPSFPU_EXTERNAL = haveMipsHardFloat(t),
        .HAVE_MIPS32R2_EXTERNAL = have_mips_feat(t, .mips32r2),
        .HAVE_MIPS32R5_EXTERNAL = have_mips_feat(t, .mips32r5),
        .HAVE_MIPS64R2_EXTERNAL = have_mips_feat(t, .mips64r2),
        .HAVE_MIPS32R6_EXTERNAL = have_mips_feat(t, .mips32r6),
        .HAVE_MIPS64R6_EXTERNAL = have_mips_feat(t, .mips64r6),
        .HAVE_MIPSDSP_EXTERNAL = have_mips_feat(t, .dsp),
        .HAVE_MIPSDSPR2_EXTERNAL = have_mips_feat(t, .dspr2),
        .HAVE_MSA_EXTERNAL = have_mips_feat(t, .msa),
        .HAVE_ARMV5TE_INLINE = have_arm_feat(t, .v5te),
        .HAVE_ARMV6_INLINE = have_arm_feat(t, .v6),
        .HAVE_ARMV6T2_INLINE = have_arm_feat(t, .v6t2),
        .HAVE_ARMV8_INLINE = have_arm_feat(t, .v8) or have_aarch64_feat(t, .aclass),
        .HAVE_ARM_AES_INLINE = have_arm_feat(t, .aes) or have_aarch64_feat(t, .aes),
        .HAVE_ARM_CRC_INLINE = have_arm_feat(t, .crc) or have_aarch64_feat(t, .crc),
        .HAVE_DOTPROD_INLINE = have_arm_feat(t, .dotprod) or have_aarch64_feat(t, .dotprod),
        .HAVE_I8MM_INLINE = have_arm_feat(t, .i8mm) or have_aarch64_feat(t, .i8mm),
        .HAVE_PMULL_INLINE = have_aarch64_feat(t, .aes),
        .HAVE_EOR3_INLINE = have_aarch64_feat(t, .sha3),
        .HAVE_NEON_INLINE = have_arm_feat(t, .neon) or have_aarch64_feat(t, .neon),
        .HAVE_VFP_INLINE = have_arm_feat(t, .vfp2),
        .HAVE_VFPV3_INLINE = have_arm_feat(t, .vfp3),
        .HAVE_SVE_INLINE = have_aarch64_feat(t, .sve),
        .HAVE_SVE2_INLINE = have_aarch64_feat(t, .sve2),
        .HAVE_SME_INLINE = have_aarch64_feat(t, .sme),
        .HAVE_SME_I16I64_INLINE = have_aarch64_feat(t, .sme_i16i64),
        .HAVE_SME2_INLINE = have_aarch64_feat(t, .sme2),
        .HAVE_ALTIVEC_INLINE = have_ppc_feat(t, .altivec),
        .HAVE_LDBRX_INLINE = have_ppc_feat(t, .ldbrx),
        .HAVE_POWER8_INLINE = have_ppc_feat(t, .power8_vector),
        .HAVE_VSX_INLINE = have_ppc_feat(t, .vsx),
        .HAVE_SIMD128_INLINE = have_wasm_feat(t, .simd128),
        .HAVE_AESNI_INLINE = have_x86_feat(t, .aes),
        .HAVE_CLMUL_INLINE = have_x86_feat(t, .pclmul),
        .HAVE_AMD3DNOW_INLINE = have_x86_feat(t, .@"3dnow"),
        .HAVE_AMD3DNOWEXT_INLINE = have_x86_feat(t, .@"3dnowa"),
        .HAVE_AVX_INLINE = have_x86_feat(t, .avx),
        .HAVE_AVX2_INLINE = have_x86_feat(t, .avx2),
        .HAVE_AVX512_INLINE = have_x86_feat(t, .avx512f),
        .HAVE_AVX512ICL_INLINE = have_x86_feat(t, .avx512f),
        .HAVE_FMA3_INLINE = have_x86_feat(t, .fma),
        .HAVE_FMA4_INLINE = have_x86_feat(t, .fma4),
        .HAVE_MMX_INLINE = have_x86_feat(t, .mmx),
        .HAVE_MMXEXT_INLINE = have_x86_feat(t, .mmx),
        .HAVE_SSE_INLINE = have_x86_feat(t, .sse),
        .HAVE_SSE2_INLINE = have_x86_feat(t, .sse2),
        .HAVE_SSE3_INLINE = have_x86_feat(t, .sse3),
        .HAVE_SSE4_INLINE = have_x86_feat(t, .sse4_1),
        .HAVE_SSE42_INLINE = have_x86_feat(t, .sse4_2),
        .HAVE_SSSE3_INLINE = have_x86_feat(t, .ssse3),
        .HAVE_XOP_INLINE = have_x86_feat(t, .xop),
        .HAVE_I686_INLINE = have_x86_feat(t, .cmov) and
            have_x86_feat(t, .cx8) and
            have_x86_feat(t, .vzeroupper) and
            have_x86_feat(t, .@"387"),
        .HAVE_MIPSFPU_INLINE = haveMipsHardFloat(t),
        .HAVE_MIPS32R2_INLINE = have_mips_feat(t, .mips32r2),
        .HAVE_MIPS32R5_INLINE = have_mips_feat(t, .mips32r5),
        .HAVE_MIPS64R2_INLINE = have_mips_feat(t, .mips64r2),
        .HAVE_MIPS32R6_INLINE = have_mips_feat(t, .mips32r6),
        .HAVE_MIPS64R6_INLINE = have_mips_feat(t, .mips64r6),
        .HAVE_MIPSDSP_INLINE = have_mips_feat(t, .dsp),
        .HAVE_MIPSDSPR2_INLINE = have_mips_feat(t, .dspr2),
        .HAVE_MSA_INLINE = have_mips_feat(t, .msa),
        .HAVE_FAST_CMOV = have_x86_feat(t, .cmov),
        .HAVE_FAST_FLOAT16 = have_x86_feat(t, .fast_imm16),
        .HAVE_X86_SSE2AVX = have_x86_feat(t, .avx),
        .HAVE_INT128 = t.ptrBitWidth() == 64,
        .HAVE_RDTSC = is_windows,
        .HAVE_SEM_TIMEDWAIT = !is_darwin and !is_windows,
        .HAVE_X86ASM = t.cpu.arch.isX86(),
        .HAVE_BIGENDIAN = t.cpu.arch.endian() == .big,
        .HAVE_FAST_UNALIGNED = fastUnalignedLoads(t),
        .HAVE_ARPA_INET_H = !is_windows,
        .HAVE_ASM_TYPES_H = !is_windows,
        .HAVE_DISPATCH_DISPATCH_H = is_darwin,
        .HAVE_DIRECT_H = is_windows,
        .HAVE_DXGIDEBUG_H = is_windows,
        .HAVE_DXVA_H = is_windows,
        .HAVE_IO_H = is_windows,
        .HAVE_LINUX_DMA_BUF_H = t.os.tag == .linux,
        .HAVE_LINUX_PERF_EVENT_H = t.os.tag == .linux,
        .HAVE_MALLOC_H = t.os.tag == .linux,
        .HAVE_POLL_H = !is_windows,
        .HAVE_SYS_RESOURCE_H = !is_windows,
        .HAVE_SYS_SELECT_H = !is_windows,
        .HAVE_SYS_SOUNDCARD_H = t.os.tag == .linux,
        .HAVE_SYS_UN_H = !is_windows,
        .HAVE_TERMIOS_H = !is_windows,
        .HAVE_WINDOWS_H = is_windows,
        .HAVE_WINSOCK2_H = is_windows,
        .HAVE_INTRINSICS_NEON = have_arm_feat(t, .neon) or have_aarch64_feat(t, .neon),
        .HAVE_INTRINSICS_SSE2 = have_x86_feat(t, .sse2),
        .HAVE_DOS_PATHS = is_windows,
        .HAVE_SECTION_DATA_REL_RO = t.os.tag == .linux,
        .HAVE_ALIGNED_MALLOC = is_windows,
        .HAVE_ARC4RANDOM_BUF = switch (t.os.tag) {
            .dragonfly, .netbsd, .freebsd, .illumos, .openbsd, .serenity, .driverkit, .ios, .maccatalyst, .macos, .tvos, .visionos, .watchos => true,
            else => false,
        },
        .HAVE_CLOSESOCKET = is_windows,
        .HAVE_COMMANDLINETOARGVW = is_windows,
        .HAVE_EVENTFD = t.os.tag == .linux,
        .HAVE_FCNTL = !is_windows,
        .HAVE_GETAUXVAL = t.os.tag == .linux,
        .HAVE_GETMODULEHANDLE = is_windows,
        .HAVE_GETPROCESSAFFINITYMASK = is_windows,
        .HAVE_GETPROCESSMEMORYINFO = is_windows,
        .HAVE_GETPROCESSTIMES = is_windows,
        .HAVE_GETRUSAGE = !is_windows,
        .HAVE_GETSTDHANDLE = is_windows,
        .HAVE_GETSYSTEMTIMEASFILETIME = is_windows,
        .HAVE_GLOB = !is_windows,
        .HAVE_INET_ATON = !is_windows,
        .HAVE_IOCTL = !is_windows,
        .HAVE_KBHIT = is_windows,
        .HAVE_LSTAT = !is_windows,
        .HAVE_MACH_ABSOLUTE_TIME = is_darwin,
        .HAVE_MAPVIEWOFFILE = is_windows,
        .HAVE_MEMALIGN = t.os.tag == .linux,
        .HAVE_MMAP = !is_windows,
        .HAVE_MPROTECT = !is_windows,
        .HAVE_OPEN_OSFHANDLE = is_windows,
        .HAVE_PEEKNAMEDPIPE = is_windows,
        .HAVE_POSIX_MEMALIGN = !is_windows,
        .HAVE_PRCTL = t.os.tag == .linux,
        .HAVE_PTHREAD_SETAFFINITY_NP = t.os.tag == .linux,
        .HAVE_REALPATH = !is_windows,
        .HAVE_PTHREAD_SETNAME_NP = is_darwin,
        .HAVE_SCHED_GETAFFINITY = t.os.tag == .linux,
        .HAVE_SECITEMIMPORT = is_darwin,
        .HAVE_SETCONSOLETEXTATTRIBUTE = is_windows,
        .HAVE_SETCONSOLECTRLHANDLER = is_windows,
        .HAVE_SETDLLDIRECTORY = is_windows,
        .HAVE_SETMODE = is_windows,
        .HAVE_SETRLIMIT = !is_windows,
        .HAVE_SIGACTION = !is_windows,
        .HAVE_SIGLONGJMP = !is_windows,
        .HAVE_SLEEP = is_windows,
        .HAVE_STRERROR_R = !is_windows,
        .HAVE_SYSCONF = !is_windows,
        .HAVE_SYSCTL = is_darwin,
        .HAVE_SYSCTLBYNAME = is_darwin,
        .HAVE_UTGETOSTYPEFROMSTRING = is_darwin,
        .HAVE_VIRTUALALLOC = is_windows,
        .HAVE_BCRYPT = is_windows,
        .HAVE_PTHREADS = !is_windows,
        .HAVE_W32THREADS = is_windows,
        .HAVE_AS_ARCH_DIRECTIVE = t.cpu.arch == .aarch64,
        .HAVE_AS_ARCHEXT_DOTPROD_DIRECTIVE = t.cpu.arch == .aarch64,
        .HAVE_AS_ARCHEXT_I8MM_DIRECTIVE = t.cpu.arch == .aarch64,
        .HAVE_AS_ARCHEXT_SHA3_DIRECTIVE = t.cpu.arch == .aarch64,
        .HAVE_AS_ARCHEXT_AES_DIRECTIVE = t.cpu.arch == .aarch64,
        .HAVE_AS_ARCHEXT_SVE_DIRECTIVE = t.cpu.arch == .aarch64,
        .HAVE_AS_ARCHEXT_SVE2_DIRECTIVE = t.cpu.arch == .aarch64,
        .HAVE_AS_ARCHEXT_SME_DIRECTIVE = t.cpu.arch == .aarch64,
        .HAVE_AS_ARCHEXT_SME_I16I64_DIRECTIVE = t.cpu.arch == .aarch64,
        .HAVE_AS_ARCHEXT_SME2_DIRECTIVE = t.cpu.arch == .aarch64,
        .HAVE_EBX_AVAILABLE = t.cpu.arch == .x86_64,
        .HAVE_X86_6REGS = t.cpu.arch == .x86_64,
        .HAVE_X86_7REGS = t.cpu.arch == .x86_64,
        .HAVE_INLINE_ASM_DIRECT_SYMBOL_REFS = t.cpu.arch == .x86_64,
        .HAVE_SYMVER_ASM_LABEL = is_darwin,
        .HAVE_SYMVER_GNU_ASM = t.os.tag == .linux,
        .HAVE_XMM_CLOBBERS = t.cpu.arch == .aarch64,
        .HAVE_DPI_AWARENESS_CONTEXT = is_windows,
        .HAVE_IDXGIOUTPUT5 = is_windows,
        .HAVE_SECPKGCONTEXT_KEYINGMATERIALINFO = is_windows,
        .HAVE_STRUCT_MSGHDR_MSG_FLAGS = !is_windows,
        .HAVE_STRUCT_RUSAGE_RU_MAXRSS = !is_windows,
        .HAVE_STRUCT_SOCKADDR_SA_LEN = is_darwin,
        .HAVE_STRUCT_STAT_ST_MTIM_TV_NSEC = t.os.tag == .linux,
        .HAVE_STRUCT_V4L2_FRMIVALENUM_DISCRETE = t.os.tag == .linux,
        .CONFIG_V4L2_M2M = t.os.tag == .linux,
        .CONFIG_RUNTIME_CPUDETECT = !target.query.isNativeCpu(),
        .CONFIG_SMALL = optimize == .small,
        .CONFIG_FAST_UNALIGNED = fastUnalignedLoads(t),
        .CONFIG_PIC = pic,
        .CONFIG_H263_V4L2M2M_DECODER = t.os.tag == .linux,
        .CONFIG_H264_V4L2M2M_DECODER = t.os.tag == .linux,
        .CONFIG_HEVC_V4L2M2M_DECODER = t.os.tag == .linux,
        .CONFIG_MPEG4_V4L2M2M_DECODER = t.os.tag == .linux,
        .CONFIG_MPEG1_V4L2M2M_DECODER = t.os.tag == .linux,
        .CONFIG_MPEG2_V4L2M2M_DECODER = t.os.tag == .linux,
        .CONFIG_VC1_V4L2M2M_DECODER = t.os.tag == .linux,
        .CONFIG_VP8_V4L2M2M_DECODER = t.os.tag == .linux,
        .CONFIG_VP9_V4L2M2M_DECODER = t.os.tag == .linux,
        .CONFIG_H263_V4L2M2M_ENCODER = t.os.tag == .linux,
        .CONFIG_H264_V4L2M2M_ENCODER = t.os.tag == .linux,
        .CONFIG_HEVC_V4L2M2M_ENCODER = t.os.tag == .linux,
        .CONFIG_MPEG4_V4L2M2M_ENCODER = t.os.tag == .linux,
        .CONFIG_VP8_V4L2M2M_ENCODER = t.os.tag == .linux,
        .CONFIG_UNIX_PROTOCOL = !is_windows,
    };
    var override_values: std.hash_map.String(bool) = .empty;
    @setEvalBranchQuota(10_000);
    inline for (@typeInfo(@TypeOf(overrides)).@"struct".field_names) |name| {
        override_values.put(b.allocator, name, @field(overrides, name)) catch @panic("OOM");
    }

    const config_h = b.addConfigHeader(.{
        .style = .blank,
        .include_path = "config.h",
        .include_guard = "FFMPEG_CONFIG_H",
    }, .{
        .FFMPEG_CONFIGURATION = "",
        .FFMPEG_LICENSE = if (features.gpl) "GPL version 2 or later" else "LGPL version 2.1 or later",
        .CONFIG_THIS_YEAR = 2026,
        .FFMPEG_DATADIR = "/dev/null",
        .AVCONV_DATADIR = "/dev/null",
        .CC_IDENT = "clang " ++ @import("builtin").zig_version_string,
        .OS_NAME = osName(t.os.tag),
        .EXTERN_PREFIX = externPrefix(t),
    });
    if (externPrefix(t).len != 0) {
        config_h.addIdent("EXTERN_ASM", "_");
    } else {
        config_h.addValues(.{ .EXTERN_ASM = {} });
    }
    config_h.addValues(.{
        .BUILDSUF = "",
        .SLIBSUF = t.os.tag.dynamicLibSuffix(),
        .SWS_MAX_FILTER_SIZE = 256,
    });
    switch (t.cpu.arch) {
        .aarch64 => config_h.addIdent("AS_ARCH_LEVEL", asArchLevel(b, t)),
        else => {},
    }
    const config_asm = b.addConfigHeader(.{
        .style = .nasm,
        .include_path = "config.asm",
    }, .{});
    const config_components_h = b.addConfigHeader(.{
        .style = .blank,
        .include_path = "config_components.h",
        .include_guard = "FFMPEG_CONFIG_COMPONENTS_H",
    }, .{});
    const config_components_asm = b.addConfigHeader(.{
        .style = .nasm,
        .include_path = "config_components.asm",
    }, .{});

    var overrides_used: usize = 0;
    for (&components.config) |key| {
        const value = if (override_values.get(key.name)) |value| used: {
            overrides_used += 1;
            break :used value;
        } else features.has(key.when);
        config_h.addValue(key.name, bool, value);
        config_asm.addValue(key.name, bool, value);
    }
    for (&components.components) |key| {
        const value = if (override_values.get(key.name)) |value| used: {
            overrides_used += 1;
            break :used value;
        } else features.has(key.when);
        config_components_h.addValue(key.name, bool, value);
        config_components_asm.addValue(key.name, bool, value);
    }
    if (overrides_used != override_values.count()) {
        @panic("overrides names a key that build/components.zig has not; update/sync.py prints which");
    }
    lib.root_module.addConfigHeader(config_h);
    lib.root_module.addConfigHeader(config_components_h);

    const sources = categorizeSources(b.allocator, t, features);

    inline for (@typeInfo(CategorizedSources).@"struct".field_names) |name| {
        if (!std.mem.eql(u8, name, "x86asm")) lib.root_module.addCSourceFiles(.{
            .files = @field(sources, name),
            .flags = ffmpeg_cflags ++ [_][]const u8{"-DBUILDING_" ++ name},
        });
    }
    if (sources.x86asm.len != 0) {
        // For x86 there is one additional complication which is compiling .asm
        // files into object files with NASM.
        const nasm_args = nasmArgs(t);

        // The macros of libswscale's x86 code are a header that upstream's
        // makefile runs through the C preprocessor of the host.
        const preprocess = b.addSystemCommand(&.{ b.graph.zig_exe, "cc", "-E", "-P", "-o" });
        const uops_macros = preprocess.addOutputFileArg2("libswscale/x86/uops_macros.gen.asm", .{});
        preprocess.addFileArg2(b.path("libswscale/x86/uops_macros.asm.h"), .{});
        preprocess.addFileInput(b.path("libswscale/uops_macros.h"));
        const generated_dir = uops_macros.dirname().dirname().dirname();

        for (sources.x86asm) |input_file| {
            const output_basename = basenameNewExtension(b, input_file, ".o");
            const nasm_run = b.addRunArtifact(nasm_exe.?);

            nasm_run.addArgs(nasm_args);

            // nasm requires a trailing slash on include directories
            const include: std.Build.Step.Run.PathArgOptions = .{ .prefix = "-I", .suffix = "/" };
            nasm_run.addDirectoryArg2(b.path("."), include);
            nasm_run.addDirectoryArg2(b.path(std.fs.path.dirname(input_file).?), include);
            nasm_run.addDirectoryArg2(config_components_asm.getOutputDir(), include);
            nasm_run.addDirectoryArg2(generated_dir, include);

            nasm_run.addArgs(&.{"--include"});
            nasm_run.addFileArg2(config_asm.getOutputFile(), .{});

            nasm_run.addArgs(&.{"-o"});
            lib.root_module.addObjectFile(nasm_run.addOutputFileArg2(output_basename, .{}));

            nasm_run.addFileArg2(b.path(input_file), .{});
        }
    }

    if (t.cpu.arch == .aarch64 and have_aarch64_feat(t, .neon)) {
        // libswscale writes the NEON code of its conversions with a program
        // that upstream's makefile builds for the host and runs.
        const generator = b.addExecutable(.{
            .name = "ops_static",
            .root_module = b.createModule(.{
                .target = b.graph.host,
                .optimize = .fast,
                .link_libc = true,
                .sanitize_c = .off,
            }),
        });
        generator.root_module.addCSourceFiles(.{
            .files = &.{"libswscale/aarch64/ops_static.c"},
            .flags = ffmpeg_cflags,
        });
        generator.root_module.addIncludePath(b.path("."));
        generator.root_module.addConfigHeader(config_h);
        const generated = b.addRunArtifact(generator).captureStdOut(.{ .basename = "ops_neon.gen.S" });
        lib.root_module.addCSourceFile(.{
            .file = generated,
            .flags = ffmpeg_cflags,
            .language = .assembly_with_preprocessor,
        });
    }

    b.installArtifact(lib);
    lib.installConfigHeader(avconfig_h);
    for (components.headers) |h| lib.installHeader(b.path(h), h);

    // The check of the build: a C program that links the libraries, prints
    // their versions and looks up what a build with these options must have.
    const versions = b.addExecutable(.{
        .name = "versions",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    versions.root_module.addCSourceFiles(.{ .files = &.{"check/versions.c"} });
    versions.root_module.linkLibrary(lib);
    const run_versions = b.addRunArtifact(versions);
    run_versions.addArgs(&.{
        "demuxer=matroska", "demuxer=mov",       "demuxer=ogg",
        "demuxer=wav",      "demuxer=flac",      "demuxer=mp3",
        "decoder=h264",     "decoder=hevc",      "decoder=vp8",
        "decoder=vp9",      "decoder=av1",       "decoder=aac",
        "decoder=opus",     "decoder=vorbis",    "decoder=flac",
        "decoder=mp3",      "decoder=pcm_s16le",
    });
    if (features.dav1d) run_versions.addArg("decoder=libdav1d");
    if (features.vulkan) run_versions.addArgs(&.{ "vulkan=h264", "vulkan=hevc", "vulkan=av1", "vulkan=vp9" });
    const test_step = b.step("test", "Link the libraries into a program that prints their versions");
    test_step.dependOn(&run_versions.step);
}

/// The parts of the build that an option turns on. build/components.zig
/// names one of them, or a pair, as the condition of a key or a source.
const Features = struct {
    vulkan: bool = false,
    dav1d: bool = false,
    vaapi: bool = false,
    gpl: bool = false,

    fn has(features: Features, when: components.When) bool {
        return switch (when) {
            .always => true,
            .never => false,
            .vulkan => features.vulkan,
            .dav1d => features.dav1d,
            .vaapi => features.vaapi,
            .gpl => features.gpl,
            .vulkan_or_vaapi => features.vulkan or features.vaapi,
            .not_vulkan => !features.vulkan,
        };
    }
};

fn osName(os_tag: std.Target.Os.Tag) enum { linux, darwin, mingw32 } {
    return switch (os_tag) {
        .driverkit,
        .ios,
        .maccatalyst,
        .macos,
        .tvos,
        .visionos,
        .watchos,
        => .darwin,
        .windows => .mingw32,
        else => .linux,
    };
}

/// The leading underscore the C compiler decorates symbols with, if any.
fn externPrefix(t: std.Target) []const u8 {
    return switch (t.ofmt) {
        .macho => "_",
        .coff => if (t.cpu.arch == .x86) "_" else "",
        else => "",
    };
}

/// PREFIX wherever `externPrefix` applies, and debug info for ELF only.
fn nasmArgs(t: std.Target) []const []const u8 {
    const is_64 = t.cpu.arch == .x86_64;
    return switch (t.ofmt) {
        .macho => if (is_64)
            &.{ "-f", "macho64", "-DPREFIX" }
        else
            &.{ "-f", "macho32", "-DPREFIX" },
        .coff => if (is_64)
            &.{ "-f", "win64" }
        else
            &.{ "-f", "win32", "-DPREFIX" },
        else => if (is_64)
            &.{ "-f", "elf64", "-g", "-F", "dwarf" }
        else
            &.{ "-f", "elf32", "-g", "-F", "dwarf" },
    };
}

fn asArchLevel(b: *std.Build, t: std.Target) []const u8 {
    const prefix = if (have_aarch64_feat(t, .v9_6a))
        "armv9.6-a"
    else if (have_aarch64_feat(t, .v9_5a))
        "armv9.5-a"
    else if (have_aarch64_feat(t, .v9_4a))
        "armv9.4-a"
    else if (have_aarch64_feat(t, .v9_3a))
        "armv9.3-a"
    else if (have_aarch64_feat(t, .v9_2a))
        "armv9.2-a"
    else if (have_aarch64_feat(t, .v9_1a))
        "armv9.1-a"
    else if (have_aarch64_feat(t, .v8_9a))
        "armv8.9-a"
    else if (have_aarch64_feat(t, .v8_8a))
        "armv8.8-a"
    else if (have_aarch64_feat(t, .v8_7a))
        "armv8.6-a"
    else if (have_aarch64_feat(t, .v8_6a))
        "armv8.6-a"
    else if (have_aarch64_feat(t, .v8_5a))
        "armv8.5-a"
    else if (have_aarch64_feat(t, .v8_4a))
        "armv8.4-a"
    else if (have_aarch64_feat(t, .v8_3a))
        "armv8.3-a"
    else if (have_aarch64_feat(t, .v8_2a))
        "armv8.2-a"
    else if (have_aarch64_feat(t, .v8_1a))
        "armv8.1-a"
    else
        "armv8-a";

    const crc = if (have_aarch64_feat(t, .crc)) "+crc" else "";

    return b.fmt("{s}{s}", .{ prefix, crc });
}

const CategorizedSources = struct {
    avcodec: []const []const u8,
    avfilter: []const []const u8,
    avformat: []const []const u8,
    avutil: []const []const u8,
    swresample: []const []const u8,
    swscale: []const []const u8,
    /// The .asm files of every library, which NASM assembles.
    x86asm: []const []const u8,
};

/// Sorts the sources that `target` and `features` compile by the library
/// they belong to.
fn categorizeSources(ally: std.mem.Allocator, target: std.Target, features: Features) CategorizedSources {
    const field_names = @typeInfo(CategorizedSources).@"struct".field_names;

    var libs: [field_names.len]struct {
        prefix: []const u8,
        list: std.ArrayList([]const u8) = .empty,
    } = undefined;

    inline for (field_names, 0..) |field_name, i| {
        libs[i] = .{ .prefix = "lib" ++ field_name ++ "/" };
    }
    const x86asm = &libs[field_names.len - 1].list;
    for (&components.sources) |source| {
        if (!features.has(source.when)) continue;
        switch (source.os) {
            .any => {},
            .linux => if (target.os.tag != .linux) continue,
            .windows => if (target.os.tag != .windows) continue,
            .not_windows => if (target.os.tag == .windows) continue,
        }
        const path = source.path;

        const lib = for (&libs) |*lib| {
            if (std.mem.startsWith(u8, path, lib.prefix))
                break lib;
        } else {
            std.debug.panic("source file '{s}' is not prefixed with any ffmpeg library name", .{
                path,
            });
        };

        const sub_path = path[lib.prefix.len..];

        // Skip files from wrong targets.
        if (std.mem.startsWith(u8, sub_path, "aarch64/")) {
            if (!target.cpu.arch.isAarch64()) continue;
        } else if (std.mem.startsWith(u8, sub_path, "arm/")) {
            if (!target.cpu.arch.isArm()) continue;
        } else if (isComponentSubdir(sub_path)) {
            // This is a component subdirectory, not a target one.
        } else if (std.mem.startsWith(u8, sub_path, "loongarch/")) {
            switch (target.cpu.arch) {
                .loongarch32, .loongarch64 => {},
                else => continue,
            }
        } else if (std.mem.startsWith(u8, sub_path, "wasm/")) {
            switch (target.cpu.arch) {
                .wasm32, .wasm64 => {},
                else => continue,
            }
        } else if (std.mem.startsWith(u8, sub_path, "mips/")) {
            if (!target.cpu.arch.isMips()) continue;
        } else if (std.mem.startsWith(u8, sub_path, "neon/")) {
            switch (target.cpu.arch) {
                .arm, .armeb => {
                    if (!std.Target.arm.featureSetHas(target.cpu.features, .neon))
                        continue;
                },
                .aarch64, .aarch64_be => {
                    if (!std.Target.aarch64.featureSetHas(target.cpu.features, .neon))
                        continue;
                },
                else => continue,
            }
        } else if (std.mem.startsWith(u8, sub_path, "ppc/")) {
            if (!target.cpu.arch.isPowerpc()) continue;
        } else if (std.mem.startsWith(u8, sub_path, "riscv/")) {
            if (!target.cpu.arch.isRiscv()) continue;
        } else if (std.mem.startsWith(u8, sub_path, "sparc/")) {
            if (!target.cpu.arch.isSparc()) continue;
        } else if (std.mem.startsWith(u8, sub_path, "x86/")) {
            if (!target.cpu.arch.isX86()) continue;
        } else if (std.mem.findScalar(u8, sub_path, '/') != null) {
            std.debug.panic("unrecognized subdirectory in path '{s}'", .{path});
        }

        // The .asm files are passed through nasm.
        const list = if (std.mem.endsWith(u8, path, ".asm")) x86asm else &lib.list;
        list.append(ally, path) catch @panic("OOM");
    }

    var result: CategorizedSources = undefined;
    inline for (field_names, 0..) |field_name, i| {
        @field(result, field_name) = libs[i].list.items;
    }
    return result;
}

const component_subdirs = [_][]const u8{
    "dnn/", "bsf/", "vvc/", "aac/", "hevc/", "opus/", "vulkan/", "h26x/",
};

fn isComponentSubdir(sub_path: []const u8) bool {
    for (component_subdirs) |component_prefix| {
        if (std.mem.startsWith(u8, sub_path, component_prefix))
            return true;
    }
    return false;
}

const ffmpeg_cflags: []const []const u8 = &.{
    "-D_ISOC11_SOURCE",
    "-D_FILE_OFFSET_BITS=64",
    "-D_LARGEFILE_SOURCE",
    "-D_POSIX_C_SOURCE=200112",
    "-D_XOPEN_SOURCE=600",
    "-D_DARWIN_C_SOURCE",
    "-DZLIB_CONST",
    "-DHAVE_AV_CONFIG_H",
    "-std=c17",
    "-fno-math-errno",
    "-fno-signed-zeros",
    "-Wno-pointer-to-int-cast",
    "-Wno-parentheses",
    "-Wno-switch",
    "-Wno-format-zero-length",
    "-Wno-pointer-sign",
    "-Wno-unused-const-variable",
    "-Wno-bool-operation",
    "-Wno-char-subscripts",
    "-Wno-implicit-const-int-float-conversion",
};

fn fastUnalignedLoads(t: std.Target) bool {
    return switch (t.cpu.arch) {
        .x86_64, .aarch64 => true,
        else => false,
    };
}

fn have_x86_feat(t: std.Target, feat: std.Target.x86.Feature) bool {
    return switch (t.cpu.arch) {
        .x86, .x86_64 => std.Target.x86.featureSetHas(t.cpu.features, feat),
        else => false,
    };
}

fn have_arm_feat(t: std.Target, feat: std.Target.arm.Feature) bool {
    return switch (t.cpu.arch) {
        .arm, .armeb => std.Target.arm.featureSetHas(t.cpu.features, feat),
        else => false,
    };
}

fn have_aarch64_feat(t: std.Target, feat: std.Target.aarch64.Feature) bool {
    return switch (t.cpu.arch) {
        .aarch64,
        .aarch64_be,
        => std.Target.aarch64.featureSetHas(t.cpu.features, feat),

        else => false,
    };
}

fn have_ppc_feat(t: std.Target, feat: std.Target.powerpc.Feature) bool {
    return switch (t.cpu.arch) {
        .powerpc,
        .powerpcle,
        .powerpc64,
        .powerpc64le,
        => std.Target.powerpc.featureSetHas(t.cpu.features, feat),

        else => false,
    };
}

fn have_wasm_feat(t: std.Target, feat: std.Target.wasm.Feature) bool {
    return switch (t.cpu.arch) {
        .wasm32,
        .wasm64,
        => std.Target.wasm.featureSetHas(t.cpu.features, feat),
        else => false,
    };
}

fn have_mips_feat(t: std.Target, feat: std.Target.mips.Feature) bool {
    return switch (t.cpu.arch) {
        .mips,
        .mipsel,
        .mips64,
        .mips64el,
        => std.Target.mips.featureSetHas(t.cpu.features, feat),

        else => false,
    };
}

fn haveMipsHardFloat(t: std.Target) bool {
    return t.cpu.arch.isMips() and t.abi.float() != .soft;
}

fn basenameNewExtension(b: *std.Build, path: []const u8, new_extension: []const u8) []const u8 {
    const basename = std.fs.path.basename(path);
    const ext = std.fs.path.extension(basename);
    return b.fmt("{s}{s}", .{ basename[0 .. basename.len - ext.len], new_extension });
}
