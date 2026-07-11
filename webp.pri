# Bundled libwebp 1.0.3 decoder subset (thirdparty/libwebp).
# Plain-C reference paths only: without -mfpu=neon the NEON/SSE variants
# are compiled out by libwebp's own guards, so they are not included.

INCLUDEPATH += $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp)
LIBS += -lz

SOURCES += \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dec/alpha_dec.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dec/buffer_dec.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dec/frame_dec.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dec/idec_dec.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dec/io_dec.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dec/quant_dec.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dec/tree_dec.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dec/vp8_dec.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dec/vp8l_dec.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dec/webp_dec.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dsp/alpha_processing.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dsp/cpu.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dsp/dec.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dsp/dec_clip_tables.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dsp/filters.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dsp/lossless.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dsp/rescaler.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dsp/upsampling.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/dsp/yuv.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/utils/bit_reader_utils.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/utils/color_cache_utils.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/utils/filters_utils.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/utils/huffman_utils.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/utils/quant_levels_dec_utils.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/utils/random_utils.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/utils/rescaler_utils.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/utils/thread_utils.c) \
    $$quote($$_PRO_FILE_PWD_/thirdparty/libwebp/src/utils/utils.c)
