#ifndef WEBPIMAGE_HPP_
#define WEBPIMAGE_HPP_

#include <QByteArray>
#include <QString>

// Decodes a (non-animated) WebP into an RGBA PNG file that Cascades
// ImageView can display; downscales to at most 720px wide. Returns false
// for animated/corrupt input.
bool decodeWebpToPng(const QByteArray &webpBytes, const QString &pngPath,
                     int *width, int *height);

#endif
