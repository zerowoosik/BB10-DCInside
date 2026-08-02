#include "dcclient.hpp"
#include "webpimage.hpp"

#include <bb/data/JsonDataAccess>
#include <bb/cascades/Application>
#include <bb/cascades/Window>
#include <bb/system/FileTransferMode>
#include <bb/system/InvokeManager>
#include <bb/system/InvokeRequest>

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QNetworkCookieJar>
#include <QNetworkRequest>
#include <QRegExp>
#include <QSettings>
#include <QStringList>
#include <QSslConfiguration>
#include <QSslSocket>
#include <QTextCodec>
#include <QUrl>

using namespace bb::data;

static const char *kUserAgent =
        "Mozilla/5.0 (BB10; Touch) AppleWebKit/537.10+ "
        "(KHTML, like Gecko) Version/10.3 Mobile Safari/537.10+ DCInsideNative/0.1";

// QtGui is stripped from Cascades builds, so image dimensions are sniffed
// straight from the file headers (PNG/GIF/JPEG cover dcinside uploads).
static bool readImageSize(const QByteArray &bytes, int *width, int *height)
{
    const uchar *d = reinterpret_cast<const uchar *>(bytes.constData());
    const int n = bytes.size();
    *width = 0;
    *height = 0;

    if (n >= 24 && d[0] == 0x89 && d[1] == 'P' && d[2] == 'N' && d[3] == 'G') {
        *width = (d[16] << 24) | (d[17] << 16) | (d[18] << 8) | d[19];
        *height = (d[20] << 24) | (d[21] << 16) | (d[22] << 8) | d[23];
        return *width > 0 && *height > 0;
    }

    if (n >= 10 && d[0] == 'G' && d[1] == 'I' && d[2] == 'F') {
        *width = d[6] | (d[7] << 8);
        *height = d[8] | (d[9] << 8);
        return *width > 0 && *height > 0;
    }

    if (n >= 30 && d[0] == 'R' && d[1] == 'I' && d[2] == 'F' && d[3] == 'F'
            && d[8] == 'W' && d[9] == 'E' && d[10] == 'B' && d[11] == 'P') {
        if (d[12] == 'V' && d[13] == 'P' && d[14] == '8' && d[15] == 'X') {
            *width = 1 + (d[24] | (d[25] << 8) | (d[26] << 16));
            *height = 1 + (d[27] | (d[28] << 8) | (d[29] << 16));
            return *width > 0 && *height > 0;
        }
        if (d[12] == 'V' && d[13] == 'P' && d[14] == '8' && d[15] == ' '
                && d[23] == 0x9D && d[24] == 0x01 && d[25] == 0x2A) {
            *width = (d[26] | (d[27] << 8)) & 0x3FFF;
            *height = (d[28] | (d[29] << 8)) & 0x3FFF;
            return *width > 0 && *height > 0;
        }
        if (d[12] == 'V' && d[13] == 'P' && d[14] == '8' && d[15] == 'L'
                && d[20] == 0x2F) {
            *width = 1 + (d[21] | ((d[22] & 0x3F) << 8));
            *height = 1 + ((d[22] >> 6) | (d[23] << 2) | ((d[24] & 0x0F) << 10));
            return *width > 0 && *height > 0;
        }
        return false;
    }

    if (n >= 4 && d[0] == 0xFF && d[1] == 0xD8) {
        int pos = 2;
        while (pos + 9 < n) {
            if (d[pos] != 0xFF) {
                ++pos;
                continue;
            }
            const uchar marker = d[pos + 1];
            if (marker == 0xFF) {
                ++pos;
                continue;
            }
            if (marker >= 0xC0 && marker <= 0xCF
                    && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
                *height = (d[pos + 5] << 8) | d[pos + 6];
                *width = (d[pos + 7] << 8) | d[pos + 8];
                return *width > 0 && *height > 0;
            }
            const int len = (d[pos + 2] << 8) | d[pos + 3];
            if (len < 2) {
                break;
            }
            pos += 2 + len;
        }
    }

    return false;
}

DcClient::DcClient(QObject *parent) :
        QObject(parent),
        m_loading(false),
        m_imageSerial(0),
        m_invokeManager(0)
{
    m_network.setCookieJar(new QNetworkCookieJar(this));

    // 읽은 글 목록: 목록 렌더링마다 조회하므로 메모리에 올려두고 쓴다.
    QSettings settings;
    const QStringList read = settings.value("read/posts").toStringList();
    for (int i = 0; i < read.size(); ++i) {
        m_readPosts.insert(read.at(i));
    }
    m_readOrder = read;
}

bool DcClient::isPostRead(const QString &id, const QString &no) const
{
    return m_readPosts.contains(id + "/" + no);
}

void DcClient::markPostRead(const QString &id, const QString &no)
{
    if (id.isEmpty() || no.isEmpty()) {
        return;
    }
    const QString key = id + "/" + no;
    if (m_readPosts.contains(key)) {
        return;
    }
    m_readPosts.insert(key);
    m_readOrder.append(key);
    // 무한정 쌓이지 않게 오래된 것부터 버린다.
    const int kMaxReadPosts = 3000;
    while (m_readOrder.size() > kMaxReadPosts) {
        m_readPosts.remove(m_readOrder.takeFirst());
    }
    QSettings settings;
    settings.setValue("read/posts", m_readOrder);
}

void DcClient::fetchImage(const QString &key, const QString &url, const QString &referer)
{
    if (key.isEmpty() || url.isEmpty()) {
        return;
    }

    // The device TLS stack (Qt 4.8) tops out at TLS 1.0, which dcinside's
    // image CDNs reject; they still serve plain HTTP, so go HTTP first and
    // keep the original URL as a fallback attempt.
    QString target = url;
    QString fallback;
    if (target.startsWith("https://")) {
        fallback = url;
        target.replace(0, 6, "http:");
    }
    startImageRequest(key, QUrl::fromEncoded(target.toUtf8()), referer, 0, fallback);
}

void DcClient::startImageRequest(const QString &key, const QUrl &url, const QString &referer,
                                 int redirectHops, const QString &httpsFallback)
{
    QNetworkRequest request(url);
    request.setRawHeader("User-Agent", kUserAgent);
    request.setRawHeader("Accept", "image/*,*/*");
    request.setRawHeader("Accept-Language", "ko-KR,ko;q=0.9,en;q=0.6");
    if (!referer.isEmpty()) {
        request.setRawHeader("Referer", referer.toUtf8());
    }
    applySslConfiguration(&request);

    QNetworkReply *reply = m_network.get(request);
    reply->setProperty("kind", ImageRequest);
    reply->setProperty("imageKey", key);
    reply->setProperty("imageReferer", referer);
    reply->setProperty("redirectHops", redirectHops);
    reply->setProperty("httpsFallback", httpsFallback);
    connect(reply, SIGNAL(finished()), this, SLOT(onReplyFinished()));
    connect(reply, SIGNAL(sslErrors(QList<QSslError>)), this, SLOT(onSslErrors(QList<QSslError>)));
}

void DcClient::handleImage(QNetworkReply *reply, const QByteArray &bytes)
{
    const QString key = reply->property("imageKey").toString();

    const QVariant redirect = reply->attribute(QNetworkRequest::RedirectionTargetAttribute);
    if (redirect.isValid()) {
        const int hops = reply->property("redirectHops").toInt();
        if (hops < 3) {
            startImageRequest(key, reply->url().resolved(redirect.toUrl()),
                              reply->property("imageReferer").toString(), hops + 1,
                              reply->property("httpsFallback").toString());
        } else {
            emit imageFailed(key, "too many redirects");
        }
        return;
    }

    if (reply->error() != QNetworkReply::NoError) {
        const QString fallback = reply->property("httpsFallback").toString();
        if (!fallback.isEmpty()) {
            startImageRequest(key, QUrl::fromEncoded(fallback.toUtf8()),
                              reply->property("imageReferer").toString(), 0, QString());
        } else {
            emit imageFailed(key, reply->errorString());
        }
        return;
    }

    if (bytes.isEmpty() || bytes.size() > 100 * 1024 * 1024) {
        emit imageFailed(key, QString::fromUtf8("이미지가 비었거나 100MB를 넘습니다"));
        return;
    }

    QDir dir(imageCacheDir());
    if (!dir.exists() && !QDir().mkpath(dir.absolutePath())) {
        emit imageFailed(key, "cannot create cache dir");
        return;
    }

    QString safeKey = key;
    safeKey.replace(QRegExp("[^A-Za-z0-9_]"), "_");
    const QString base = QString("%1_%2").arg(safeKey).arg(++m_imageSerial);

    const bool isGif = bytes.startsWith("GIF8");
    const bool isWebp = bytes.size() >= 16 && bytes.startsWith("RIFF")
            && bytes.mid(8, 4) == "WEBP";
    // 신형 webp-mp4 움짤은 data-mp4(h264)를 받는다: [4..7]=="ftyp"
    const bool isMp4 = bytes.size() >= 12 && bytes.mid(4, 4) == "ftyp";

    // WebP: decode with the bundled libwebp into a PNG that ImageView can
    // show. Animated WebP falls through to the WebView route below.
    if (isWebp) {
        const QString pngPath = dir.absoluteFilePath(base + ".png");
        int pngWidth = 0;
        int pngHeight = 0;
        if (decodeWebpToPng(bytes, pngPath, &pngWidth, &pngHeight)) {
            emit imageReady(key, pngPath, pngWidth, pngHeight);
            return;
        }
    }

    // GIF (ImageView cannot animate it), undecodable WebP, and mp4 움짤:
    // write the raw file plus a wrapper page, rendered by an inline WebView.
    // A local file instead of a data URI avoids pushing megabytes through
    // the QML bridge.
    if (isGif || isWebp || isMp4) {
        int rawWidth = 0;
        int rawHeight = 0;
        readImageSize(bytes, &rawWidth, &rawHeight);

        const QString ext = isMp4 ? ".mp4" : (isGif ? ".gif" : ".webp");
        const QString mediaPath = dir.absoluteFilePath(base + ext);
        QFile imgFile(mediaPath);
        if (!imgFile.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            emit imageFailed(key, "cannot write cache file");
            return;
        }
        imgFile.write(bytes);
        imgFile.close();

        // onerror 대체 문구가 한글이므로 charset 메타가 없으면 Latin-1로
        // 해석되어 외계어로 깨진다.
        const QString media = isMp4
                ? QString::fromUtf8(
                        "<video src=\"%1\" style=\"width:100%\" "
                        "autoplay loop muted controls "
                        "onerror=\"document.body.innerHTML="
                        "'<div style=&quot;color:#8f8f98;padding:8px&quot;>"
                        "[동영상을 재생할 수 없습니다]</div>'\"></video>")
                : QString::fromUtf8(
                        "<img src=\"%1\" style=\"width:100%\" "
                        "onerror=\"document.body.innerHTML="
                        "'<div style=&quot;color:#8f8f98;padding:8px&quot;>"
                        "[이 형식은 기기에서 표시할 수 없습니다]</div>'\"/>");

        const QString htmlPath = dir.absoluteFilePath(base + ".html");
        QFile htmlFile(htmlPath);
        if (!htmlFile.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            emit imageFailed(key, "cannot write cache file");
            return;
        }
        const QString html = QString::fromUtf8(
                "<!DOCTYPE html><html><head><meta charset=\"utf-8\"/>"
                "<meta name=\"viewport\" "
                "content=\"width=device-width, initial-scale=1.0\"/></head>"
                "<body style=\"margin:0;padding:0;background-color:#121216\">"
                "%1</body></html>").arg(media.arg(base + ext));
        htmlFile.write(html.toUtf8());
        htmlFile.close();

        emit gifReady(key, htmlPath, mediaPath, rawWidth, rawHeight);
        return;
    }

    const QString path = dir.absoluteFilePath(base + imageExtension(bytes));
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        emit imageFailed(key, "cannot write cache file");
        return;
    }
    file.write(bytes);
    file.close();

    int width = 0;
    int height = 0;
    readImageSize(bytes, &width, &height);
    emit imageReady(key, path, width, height);
}

QString DcClient::imageExtension(const QByteArray &bytes) const
{
    if (bytes.startsWith("\x89PNG")) {
        return ".png";
    }
    if (bytes.startsWith("GIF8")) {
        return ".gif";
    }
    if (bytes.size() >= 3 && (uchar)bytes.at(0) == 0xFF && (uchar)bytes.at(1) == 0xD8) {
        return ".jpg";
    }
    if (bytes.size() >= 12 && bytes.startsWith("RIFF") && bytes.mid(8, 4) == "WEBP") {
        return ".webp";
    }
    if (bytes.size() >= 12 && bytes.mid(4, 4) == "ftyp") {
        return ".mp4";
    }
    return ".jpg";
}

QString DcClient::saveImageToGallery(const QString &srcPath)
{
    QFile src(srcPath);
    if (!src.open(QIODevice::ReadOnly)) {
        return QString();
    }
    const QByteArray bytes = src.readAll();
    src.close();
    if (bytes.isEmpty()) {
        return QString();
    }

    const QString destDir = "/accounts/1000/shared/photos/DCInside";
    if (!QDir(destDir).exists() && !QDir().mkpath(destDir)) {
        return QString();
    }

    const QString ext = imageExtension(bytes);
    const QString dest = QString("%1/dc_%2_%3%4")
            .arg(destDir)
            .arg(QDateTime::currentMSecsSinceEpoch())
            .arg(++m_imageSerial)
            .arg(ext);

    QFile out(dest);
    if (!out.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        return QString();
    }
    out.write(bytes);
    out.close();
    return dest;
}

QString DcClient::imageCacheDir() const
{
    return QDir::currentPath() + "/data/imgcache";
}

void DcClient::clearImageCache()
{
    QDir dir(imageCacheDir());
    if (!dir.exists()) {
        return;
    }
    const QStringList entries = dir.entryList(QDir::Files);
    for (int i = 0; i < entries.size(); ++i) {
        dir.remove(entries.at(i));
    }
}

void DcClient::clearRecentGalleries()
{
    QSettings settings;
    settings.remove("recentGalleries");
    emit recentGalleriesChanged(QVariantList());
}

QString DcClient::lastCommentNick() const
{
    QSettings settings;
    return settings.value("comment/nick").toString();
}

void DcClient::saveCommentNick(const QString &nick)
{
    QSettings settings;
    settings.setValue("comment/nick", nick);
}

QString DcClient::lastCommentPw() const
{
    QSettings settings;
    return settings.value("comment/pw").toString();
}

void DcClient::saveCommentPw(const QString &pw)
{
    QSettings settings;
    settings.setValue("comment/pw", pw);
}

// 움짤 mp4 재생: WebView는 사용자 제스처 없이는 video 재생을 막고, 본문/뷰어의
// WebView는 터치도 차단돼 있어 재생 버튼을 누를 길이 없다 → 네이티브 플레이어
// 카드로 여는 것이 유일하게 확실한 경로(하드웨어 h264).
void DcClient::openVideo(const QString &path)
{
    if (path.isEmpty()) {
        return;
    }
    if (!m_invokeManager) {
        m_invokeManager = new bb::system::InvokeManager(this);
    }
    bb::system::InvokeRequest request;
    request.setAction("bb.action.OPEN");
    request.setMimeType("video/mp4");
    request.setUri(QUrl::fromLocalFile(path));
    // mp4는 앱 프라이빗 캐시에 있으므로, 플레이어가 읽을 수 있도록
    // 인보케이션 프레임워크가 파일을 복사(브로커링)하게 한다.
    request.setFileTransferMode(bb::system::FileTransferMode::CopyReadOnly);
    m_invokeManager->invoke(request);
}

// 인라인 비디오(MediaPlayer+ForeignWindow)가 앱 메인 창 그룹에 붙도록
// 그룹 ID를 QML에 제공한다.
QString DcClient::mainWindowGroupId() const
{
    return bb::cascades::Application::instance()->mainWindow()->groupId();
}

void DcClient::openInBrowser(const QString &url)
{
    if (url.isEmpty()) {
        return;
    }
    if (!m_invokeManager) {
        m_invokeManager = new bb::system::InvokeManager(this);
    }
    bb::system::InvokeRequest request;
    request.setTarget("sys.browser");
    request.setAction("bb.action.OPEN");
    request.setUri(QUrl::fromEncoded(url.toUtf8()));
    m_invokeManager->invoke(request);
}

void DcClient::searchGalleries(const QString &keyword)
{
    const QString trimmed = keyword.trimmed();
    if (trimmed.isEmpty()) {
        emit statusChanged("Enter a search word.");
        return;
    }

    const QString url = QString("https://search.dcinside.com/autocomplete?callback=dc&q=gallery&t=%1&k=%2")
            .arg(QDateTime::currentMSecsSinceEpoch())
            .arg(encodeDcKeyword(trimmed));
    get(QUrl(url), SearchRequest);
}

void DcClient::openGallery(const QString &id, const QString &type, const QString &name)
{
    m_currentGalleryId = id.trimmed();
    m_currentGalleryType = type.trimmed().isEmpty() ? QString("G") : type.trimmed();
    m_currentGalleryName = name.trimmed().isEmpty() ? m_currentGalleryId : name.trimmed();

    if (m_currentGalleryId.isEmpty()) {
        emit statusChanged("Gallery ID is empty.");
        return;
    }

    addRecentGallery(m_currentGalleryId, m_currentGalleryType, m_currentGalleryName);
    get(QUrl("https://gall.dcinside.com" + galleryListPath(m_currentGalleryId, m_currentGalleryType)),
        GalleryRequest);
}

void DcClient::openPost(const QString &no, const QString &title)
{
    if (m_currentGalleryId.isEmpty() || no.isEmpty()) {
        return;
    }

    m_pendingPostNo = no;
    m_pendingPostTitle = title;
    QString path = galleryListPath(m_currentGalleryId, m_currentGalleryType);
    path.replace("lists/", "view/");
    path += "&no=" + QString::fromLatin1(QUrl::toPercentEncoding(no)) + "&page=1";
    get(QUrl("https://gall.dcinside.com" + path), ArticleRequest);
}

void DcClient::refreshCurrentGallery()
{
    if (!m_currentGalleryId.isEmpty()) {
        openGallery(m_currentGalleryId, m_currentGalleryType, m_currentGalleryName);
    }
}

QVariantList DcClient::recentGalleries() const
{
    QSettings settings;
    QVariantList result;
    const int size = settings.beginReadArray("recentGalleries");
    for (int i = 0; i < size; ++i) {
        settings.setArrayIndex(i);
        QVariantMap item;
        item["id"] = settings.value("id").toString();
        item["type"] = settings.value("type", "G").toString();
        item["name"] = settings.value("name").toString();
        if (!item["id"].toString().isEmpty()) {
            result << item;
        }
    }
    settings.endArray();
    return result;
}

void DcClient::rememberGallery(const QString &id, const QString &type, const QString &name)
{
    const QString galleryId = id.trimmed();
    if (galleryId.isEmpty()) {
        return;
    }

    const QString galleryType = type.trimmed().isEmpty() ? QString("G") : type.trimmed();
    const QString galleryName = name.trimmed().isEmpty() ? galleryId : name.trimmed();
    addRecentGallery(galleryId, galleryType, galleryName);
}

QNetworkReply *DcClient::get(const QUrl &url, RequestKind kind)
{
    QNetworkRequest request(url);
    request.setRawHeader("User-Agent", kUserAgent);
    request.setRawHeader("Accept", "text/html,application/json,*/*");
    request.setRawHeader("Accept-Language", "ko-KR,ko;q=0.9,en;q=0.6");
    applySslConfiguration(&request);

    QNetworkReply *reply = m_network.get(request);
    reply->setProperty("kind", kind);
    connect(reply, SIGNAL(finished()), this, SLOT(onReplyFinished()));
    connect(reply, SIGNAL(sslErrors(QList<QSslError>)), this, SLOT(onSslErrors(QList<QSslError>)));
    setLoading(true);
    return reply;
}

QNetworkReply *DcClient::post(const QUrl &url, const QByteArray &body, RequestKind kind, const QString &referer)
{
    QNetworkRequest request(url);
    request.setRawHeader("User-Agent", kUserAgent);
    request.setRawHeader("Accept", "application/json,text/javascript,*/*;q=0.01");
    request.setRawHeader("Accept-Language", "ko-KR,ko;q=0.9,en;q=0.6");
    request.setRawHeader("Content-Type", "application/x-www-form-urlencoded; charset=UTF-8");
    request.setRawHeader("X-Requested-With", "XMLHttpRequest");
    request.setRawHeader("Referer", referer.toUtf8());
    applySslConfiguration(&request);

    QNetworkReply *reply = m_network.post(request, body);
    reply->setProperty("kind", kind);
    connect(reply, SIGNAL(finished()), this, SLOT(onReplyFinished()));
    connect(reply, SIGNAL(sslErrors(QList<QSslError>)), this, SLOT(onSslErrors(QList<QSslError>)));
    setLoading(true);
    return reply;
}

void DcClient::applySslConfiguration(QNetworkRequest *request) const
{
    QSslConfiguration ssl = QSslConfiguration::defaultConfiguration();
    ssl.setProtocol(QSsl::SecureProtocols);
    ssl.setPeerVerifyMode(QSslSocket::VerifyPeer);
    request->setSslConfiguration(ssl);
}

void DcClient::onReplyFinished()
{
    QNetworkReply *reply = qobject_cast<QNetworkReply *>(sender());
    if (!reply) {
        return;
    }

    const RequestKind kind = static_cast<RequestKind>(reply->property("kind").toInt());
    const QByteArray bytes = reply->readAll();

    if (kind == ImageRequest) {
        handleImage(reply, bytes);
        reply->deleteLater();
        return;
    }

    if (reply->error() != QNetworkReply::NoError) {
        const QString sslErrorText = reply->property("sslErrorText").toString();
        emit statusChanged(sslErrorText.isEmpty()
                ? QString("Network error: " + reply->errorString())
                : QString(sslErrorText + "\nNetwork error: " + reply->errorString()));
        reply->deleteLater();
        setLoading(false);
        return;
    }

    if (kind == SearchRequest) {
        handleSearch(bytes);
    } else if (kind == GalleryRequest) {
        handleGallery(bytes, reply);
    } else if (kind == ArticleRequest) {
        handleArticle(bytes, reply);
    } else if (kind == CommentRequest) {
        handleComments(bytes, reply);
    }

    reply->deleteLater();
    setLoading(false);
}

void DcClient::onSslErrors(const QList<QSslError> &errors)
{
    QNetworkReply *reply = qobject_cast<QNetworkReply *>(sender());

    // Image CDNs may chain to roots missing from the 2016-era device store;
    // images are non-sensitive, so let those handshakes proceed.
    if (reply && static_cast<RequestKind>(reply->property("kind").toInt()) == ImageRequest) {
        reply->ignoreSslErrors();
        return;
    }

    QStringList messages;
    for (int i = 0; i < errors.size(); ++i) {
        messages << errors.at(i).errorString();
    }

    const QString host = reply ? reply->url().host() : QString("unknown host");
    const QString text = QString("SSL error on %1: %2")
            .arg(host)
            .arg(messages.isEmpty() ? QString("no detail") : messages.join("; "));

    if (reply) {
        reply->setProperty("sslErrorText", text);
    }
    emit statusChanged(text);
}

void DcClient::handleSearch(const QByteArray &bytes)
{
    QString text = QString::fromUtf8(bytes);
    const int open = text.indexOf('(');
    const int close = text.lastIndexOf(')');
    if (open >= 0 && close > open) {
        text = text.mid(open + 1, close - open - 1);
    }

    JsonDataAccess json;
    const QVariant root = json.loadFromBuffer(text.toUtf8());
    const QVariantMap rootMap = root.toMap();
    const QVariantMap galleries = rootMap.value("gallery").toMap();
    QVariantList result;

    QVariantMap::const_iterator it = galleries.constBegin();
    for (; it != galleries.constEnd(); ++it) {
        bool ok = false;
        it.key().toInt(&ok);
        if (!ok) {
            continue;
        }

        const QVariantMap source = it.value().toMap();
        QVariantMap item;
        item["id"] = source.value("name").toString();
        item["name"] = source.value("ko_name").toString();
        item["type"] = source.value("gall_type", "G").toString();
        item["posts"] = source.value("total_post").toString();
        item["rank"] = source.value("rank").toString();
        item["link"] = source.value("link").toString();
        result << item;
    }

    emit gallerySearchReady(result);
    emit statusChanged(result.isEmpty() ? QString("No search results.") : QString());
}

void DcClient::handleGallery(const QByteArray &bytes, QNetworkReply *reply)
{
    QTextCodec *codec = QTextCodec::codecForName("UTF-8");
    const QString html = codec->toUnicode(bytes);
    const QVariantList posts = parsePosts(html);

    if (posts.isEmpty() && !reply->url().toString().contains("/mgallery/")
            && m_currentGalleryType == "G") {
        m_currentGalleryType = "M";
        get(QUrl("https://gall.dcinside.com" + galleryListPath(m_currentGalleryId, m_currentGalleryType)),
            GalleryRequest);
        return;
    }

    emit galleryReady(m_currentGalleryId, m_currentGalleryName, posts);
    emit statusChanged(posts.isEmpty() ? QString("No posts found.") : QString());
}

void DcClient::handleArticle(const QByteArray &bytes, QNetworkReply *reply)
{
    QTextCodec *codec = QTextCodec::codecForName("UTF-8");
    const QString html = codec->toUnicode(bytes);
    QString commentKey;
    m_pendingArticle = parseArticle(html, &commentKey);

    if (m_pendingArticle.value("title").toString().isEmpty()) {
        m_pendingArticle["title"] = m_pendingPostTitle;
    }
    m_pendingArticle["no"] = m_pendingPostNo;

    if (commentKey.isEmpty()) {
        emit articleReady(m_pendingArticle, QVariantList());
        return;
    }

    const QString referer = reply->url().toString();
    QByteArray body;
    body.append("id=");
    body.append(QUrl::toPercentEncoding(m_currentGalleryId));
    body.append("&no=");
    body.append(QUrl::toPercentEncoding(m_pendingPostNo));
    body.append("&cmt_id=");
    body.append(QUrl::toPercentEncoding(m_currentGalleryId));
    body.append("&cmt_no=");
    body.append(QUrl::toPercentEncoding(m_pendingPostNo));
    body.append("&focus_cno=&focus_pno=&e_s_n_o=");
    body.append(QUrl::toPercentEncoding(commentKey));
    body.append("&comment_page=1&sort=D&prevCnt=&board_type=&_GALLTYPE_=");
    body.append(QUrl::toPercentEncoding(m_currentGalleryType));
    body.append("&secret_article_key=");

    post(QUrl("https://gall.dcinside.com/board/comment/"), body, CommentRequest, referer);
}

void DcClient::handleComments(const QByteArray &bytes, QNetworkReply *)
{
    emit articleReady(m_pendingArticle, parseComments(bytes));
}

QVariantList DcClient::parsePosts(const QString &html) const
{
    QVariantList posts;
    QRegExp rowRe("<tr class=\"ub-content[^\"]*\"([^>]*)>([\\s\\S]*?)</tr>");
    rowRe.setMinimal(true);

    int pos = 0;
    while ((pos = rowRe.indexIn(html, pos)) != -1) {
        const QString attrs = rowRe.cap(1);
        const QString row = rowRe.cap(2);
        const QString no = matchFirst(attrs, "data-no=\"(\\d+)\"");
        if (no.isEmpty()) {
            pos += rowRe.matchedLength();
            continue;
        }

        QVariantMap item;
        item["no"] = no;
        item["title"] = cleanText(matchFirst(row, "<td class=\"gall_tit[^\"]*\">([\\s\\S]*?)</td>"));
        item["writer"] = cleanText(matchFirst(row, "<td class=\"gall_writer[^\"]*\"[^>]*>([\\s\\S]*?)</td>"));
        item["date"] = cleanText(matchFirst(row, "<td class=\"gall_date\"[^>]*>([\\s\\S]*?)</td>"));
        item["views"] = cleanText(matchFirst(row, "<td class=\"gall_count\">([\\s\\S]*?)</td>"));
        item["recommend"] = cleanText(matchFirst(row, "<td class=\"gall_recommend\">([\\s\\S]*?)</td>"));
        item["comments"] = cleanText(matchFirst(row, "<span class=\"reply_num\">\\[([^\\]]+)\\]</span>"));

        if (!item["title"].toString().isEmpty()) {
            posts << item;
        }

        pos += rowRe.matchedLength();
    }

    return posts;
}

QVariantMap DcClient::parseArticle(const QString &html, QString *commentKey) const
{
    QVariantMap article;
    article["title"] = cleanText(matchFirst(html, "<span class=\"title_subject\">([\\s\\S]*?)</span>"));
    article["writer"] = cleanText(matchFirst(html, "<div class=\"gall_writer[\\s\\S]*?</div>"));
    article["date"] = cleanText(matchFirst(html, "<span class=\"gall_date\"[^>]*>([\\s\\S]*?)</span>"));
    article["views"] = cleanText(matchFirst(html, "<span class=\"gall_count\">([\\s\\S]*?)</span>"));
    article["recommend"] = cleanText(matchFirst(html, "<span class=\"gall_reply_num\">([\\s\\S]*?)</span>"));

    QString bodyHtml;
    QRegExp startRe("<div class=\"write_div\"[^>]*>");
    const int bodyStart = startRe.indexIn(html);
    if (bodyStart >= 0) {
        const int contentStart = bodyStart + startRe.matchedLength();
        int bodyEnd = html.indexOf("<div id=\"jquery_jplayer\"", contentStart);
        const int appendBox = html.indexOf("appending_file_box", contentStart);
        if (appendBox > contentStart && (bodyEnd < 0 || appendBox < bodyEnd)) {
            bodyEnd = appendBox;
        }
        if (bodyEnd > contentStart) {
            bodyHtml = html.mid(contentStart, bodyEnd - contentStart);
        }
    }
    article["body"] = cleanText(bodyHtml);

    if (commentKey) {
        *commentKey = matchFirst(html, "id=\"e_s_n_o\"[^>]*value=\"([^\"]*)\"");
        if (commentKey->isEmpty()) {
            *commentKey = matchFirst(html, "name=\"e_s_n_o\"[^>]*value=\"([^\"]*)\"");
        }
    }

    return article;
}

QVariantList DcClient::parseComments(const QByteArray &jsonBytes) const
{
    JsonDataAccess json;
    const QVariant root = json.loadFromBuffer(jsonBytes);
    const QVariantMap rootMap = root.toMap();
    const QVariantList source = rootMap.value("comments").toList();
    QVariantList comments;

    for (int i = 0; i < source.size(); ++i) {
        const QVariantMap src = source.at(i).toMap();
        QVariantMap item;
        item["no"] = src.value("no").toString();
        item["name"] = src.value("name").toString();
        item["ip"] = src.value("ip").toString();
        item["date"] = src.value("reg_date").toString();
        item["memo"] = cleanText(src.value("memo").toString());
        item["depth"] = src.value("depth").toInt();
        comments << item;
    }

    return comments;
}

QString DcClient::encodeDcKeyword(const QString &keyword) const
{
    QByteArray encoded = QUrl::toPercentEncoding(keyword);
    encoded.replace("%", ".");
    return QString::fromLatin1(encoded);
}

QString DcClient::cleanText(QString html) const
{
    html.replace(QRegExp("<br\\s*/?>"), "\n");
    html.replace(QRegExp("</p\\s*>"), "\n");
    html.replace(QRegExp("</div\\s*>"), "\n");
    html.remove(QRegExp("<script[\\s\\S]*?</script>"));
    html.remove(QRegExp("<style[\\s\\S]*?</style>"));
    html.remove(QRegExp("<[^>]+>"));
    html = htmlDecode(html);
    html.replace(QRegExp("[\\t\\r ]+"), " ");
    html.replace(QRegExp("\\n\\s*\\n+"), "\n\n");
    return html.trimmed();
}

QString DcClient::htmlDecode(const QString &text) const
{
    QString decoded = text;
    decoded.replace("&amp;", "&");
    decoded.replace("&lt;", "<");
    decoded.replace("&gt;", ">");
    decoded.replace("&quot;", "\"");
    decoded.replace("&#039;", "'");
    decoded.replace("&#39;", "'");
    decoded.replace("&nbsp;", " ");

    QRegExp decRef("&#(\\d+);");
    int pos = 0;
    while ((pos = decRef.indexIn(decoded, pos)) != -1) {
        bool ok = false;
        const uint code = decRef.cap(1).toUInt(&ok);
        if (ok) {
            decoded.replace(pos, decRef.matchedLength(), QString(QChar(code)));
            pos += 1;
        } else {
            pos += decRef.matchedLength();
        }
    }

    QRegExp hexRef("&#x([0-9a-fA-F]+);");
    pos = 0;
    while ((pos = hexRef.indexIn(decoded, pos)) != -1) {
        bool ok = false;
        const uint code = hexRef.cap(1).toUInt(&ok, 16);
        if (ok) {
            decoded.replace(pos, hexRef.matchedLength(), QString(QChar(code)));
            pos += 1;
        } else {
            pos += hexRef.matchedLength();
        }
    }

    return decoded;
}

QString DcClient::matchFirst(const QString &text, const QString &pattern, int group) const
{
    QRegExp re(pattern);
    re.setMinimal(true);
    if (re.indexIn(text) >= 0) {
        return re.cap(group);
    }
    return QString();
}

QString DcClient::galleryListPath(const QString &id, const QString &type) const
{
    const QString encodedId = QString::fromLatin1(QUrl::toPercentEncoding(id));
    if (type == "M") {
        return "/mgallery/board/lists/?id=" + encodedId;
    }
    if (type == "MI") {
        return "/mini/board/lists/?id=" + encodedId;
    }
    if (type == "PR") {
        return "/person/board/lists/?id=" + encodedId;
    }
    return "/board/lists/?id=" + encodedId;
}

void DcClient::setLoading(bool loading)
{
    if (m_loading == loading) {
        return;
    }
    m_loading = loading;
    emit loadingChanged(m_loading);
}

void DcClient::addRecentGallery(const QString &id, const QString &type, const QString &name)
{
    QVariantList current = recentGalleries();
    QVariantList next;

    QVariantMap first;
    first["id"] = id;
    first["type"] = type;
    first["name"] = name;
    next << first;

    for (int i = 0; i < current.size() && next.size() < 10; ++i) {
        const QVariantMap item = current.at(i).toMap();
        if (item.value("id").toString() != id) {
            next << item;
        }
    }

    QSettings settings;
    settings.beginWriteArray("recentGalleries");
    for (int i = 0; i < next.size(); ++i) {
        settings.setArrayIndex(i);
        const QVariantMap item = next.at(i).toMap();
        settings.setValue("id", item.value("id"));
        settings.setValue("type", item.value("type"));
        settings.setValue("name", item.value("name"));
    }
    settings.endArray();
    emit recentGalleriesChanged(next);
}
