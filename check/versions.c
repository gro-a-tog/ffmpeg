// The check of the build: links FFmpeg's libraries, prints the version of
// each beside the one its header states, and looks up the parts named on
// the command line, which build.zig lists for the options of the build.
// An argument is `decoder=NAME`, `demuxer=NAME`, or `vulkan=NAME` for a
// decoder that must be able to decode on a Vulkan device.

#include <stdio.h>
#include <string.h>

#include <libavcodec/avcodec.h>
#include <libavfilter/avfilter.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <libavutil/pixfmt.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>

static int failures;

static void library(const char *name, unsigned linked, unsigned header)
{
    printf("%-14s %u.%u.%u\n", name, AV_VERSION_MAJOR(linked),
           AV_VERSION_MINOR(linked), AV_VERSION_MICRO(linked));
    if (linked != header) {
        printf("%-14s differs from its header, which states %u.%u.%u\n", name,
               AV_VERSION_MAJOR(header), AV_VERSION_MINOR(header),
               AV_VERSION_MICRO(header));
        failures++;
    }
}

static int decodes_on_vulkan(const AVCodec *codec)
{
    const AVCodecHWConfig *config;
    for (int i = 0; (config = avcodec_get_hw_config(codec, i)); i++)
        if (config->pix_fmt == AV_PIX_FMT_VULKAN)
            return 1;
    return 0;
}

int main(int argc, char **argv)
{
    int found = 0;

    printf("FFmpeg %s, %s\n", av_version_info(), avutil_license());
    library("libavutil", avutil_version(), LIBAVUTIL_VERSION_INT);
    library("libavcodec", avcodec_version(), LIBAVCODEC_VERSION_INT);
    library("libavformat", avformat_version(), LIBAVFORMAT_VERSION_INT);
    library("libavfilter", avfilter_version(), LIBAVFILTER_VERSION_INT);
    library("libswscale", swscale_version(), LIBSWSCALE_VERSION_INT);
    library("libswresample", swresample_version(), LIBSWRESAMPLE_VERSION_INT);

    for (int i = 1; i < argc; i++) {
        const char *name = strchr(argv[i], '=');
        int ok;
        if (!name) {
            printf("%s is no kind=name\n", argv[i]);
            return 2;
        }
        name++;
        if (!strncmp(argv[i], "decoder=", 8)) {
            ok = avcodec_find_decoder_by_name(name) != NULL;
        } else if (!strncmp(argv[i], "demuxer=", 8)) {
            ok = av_find_input_format(name) != NULL;
        } else if (!strncmp(argv[i], "vulkan=", 7)) {
            const AVCodec *codec = avcodec_find_decoder_by_name(name);
            ok = codec && decodes_on_vulkan(codec);
        } else {
            printf("%s is no kind=name\n", argv[i]);
            return 2;
        }
        if (ok) {
            found++;
        } else {
            printf("missing %s\n", argv[i]);
            failures++;
        }
    }

    printf("6 libraries, %d of %d parts found, %d failed\n", found, argc - 1,
           failures);
    return failures != 0;
}
