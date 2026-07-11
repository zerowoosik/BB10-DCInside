#include "webpimage.hpp"

#include "src/webp/decode.h"

#include <zlib.h>

#include <QFile>

static void appendPngChunk(QByteArray *png, const char *type, const QByteArray &data)
{
    const quint32 length = data.size();
    uchar buf[4];
    buf[0] = (length >> 24) & 0xFF;
    buf[1] = (length >> 16) & 0xFF;
    buf[2] = (length >> 8) & 0xFF;
    buf[3] = length & 0xFF;
    png->append(reinterpret_cast<const char *>(buf), 4);

    QByteArray typeAndData(type, 4);
    typeAndData += data;
    png->append(typeAndData);

    const quint32 crc = crc32(0L, reinterpret_cast<const Bytef *>(typeAndData.constData()),
                              typeAndData.size());
    buf[0] = (crc >> 24) & 0xFF;
    buf[1] = (crc >> 16) & 0xFF;
    buf[2] = (crc >> 8) & 0xFF;
    buf[3] = crc & 0xFF;
    png->append(reinterpret_cast<const char *>(buf), 4);
}

bool decodeWebpToPng(const QByteArray &webpBytes, const QString &pngPath,
                     int *width, int *height)
{
    *width = 0;
    *height = 0;

    const uint8_t *input = reinterpret_cast<const uint8_t *>(webpBytes.constData());
    const size_t inputSize = webpBytes.size();

    WebPBitstreamFeatures features;
    if (WebPGetFeatures(input, inputSize, &features) != VP8_STATUS_OK) {
        return false;
    }
    if (features.has_animation) {
        return false;
    }

    WebPDecoderConfig config;
    if (!WebPInitDecoderConfig(&config)) {
        return false;
    }
    config.input = features;
    if (features.width > 720) {
        config.options.use_scaling = 1;
        config.options.scaled_width = 720;
        config.options.scaled_height = features.height * 720 / features.width;
        if (config.options.scaled_height < 1) {
            config.options.scaled_height = 1;
        }
    }
    config.output.colorspace = MODE_RGBA;

    if (WebPDecode(input, inputSize, &config) != VP8_STATUS_OK) {
        WebPFreeDecBuffer(&config.output);
        return false;
    }

    const uint8_t *rgba = config.output.u.RGBA.rgba;
    const int stride = config.output.u.RGBA.stride;
    const int outWidth = config.output.width;
    const int outHeight = config.output.height;

    // PNG scanline stream: one filter byte (0 = None) before each row.
    QByteArray raw;
    raw.reserve((outWidth * 4 + 1) * outHeight);
    for (int y = 0; y < outHeight; ++y) {
        raw.append('\0');
        raw.append(reinterpret_cast<const char *>(rgba) + y * stride, outWidth * 4);
    }
    WebPFreeDecBuffer(&config.output);

    uLongf compressedLength = compressBound(raw.size());
    QByteArray compressed;
    compressed.resize(compressedLength);
    if (compress2(reinterpret_cast<Bytef *>(compressed.data()), &compressedLength,
                  reinterpret_cast<const Bytef *>(raw.constData()), raw.size(),
                  6) != Z_OK) {
        return false;
    }
    compressed.resize(compressedLength);

    QByteArray ihdr;
    uchar dims[8];
    dims[0] = (outWidth >> 24) & 0xFF;
    dims[1] = (outWidth >> 16) & 0xFF;
    dims[2] = (outWidth >> 8) & 0xFF;
    dims[3] = outWidth & 0xFF;
    dims[4] = (outHeight >> 24) & 0xFF;
    dims[5] = (outHeight >> 16) & 0xFF;
    dims[6] = (outHeight >> 8) & 0xFF;
    dims[7] = outHeight & 0xFF;
    ihdr.append(reinterpret_cast<const char *>(dims), 8);
    ihdr.append(char(8));   // bit depth
    ihdr.append(char(6));   // color type RGBA
    ihdr.append(char(0));   // compression
    ihdr.append(char(0));   // filter
    ihdr.append(char(0));   // interlace

    QByteArray png("\x89PNG\r\n\x1a\n", 8);
    appendPngChunk(&png, "IHDR", ihdr);
    appendPngChunk(&png, "IDAT", compressed);
    appendPngChunk(&png, "IEND", QByteArray());

    QFile file(pngPath);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        return false;
    }
    file.write(png);
    file.close();

    *width = outWidth;
    *height = outHeight;
    return true;
}
