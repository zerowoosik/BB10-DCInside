#ifndef DCCLIENT_HPP_
#define DCCLIENT_HPP_

#include <QObject>
#include <QSet>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QSslError>
#include <QUrl>

namespace bb {
namespace system {
class InvokeManager;
}
}

class DcClient : public QObject
{
    Q_OBJECT

public:
    explicit DcClient(QObject *parent = 0);

    Q_INVOKABLE void searchGalleries(const QString &keyword);
    Q_INVOKABLE void openGallery(const QString &id, const QString &type, const QString &name);
    Q_INVOKABLE void openPost(const QString &no, const QString &title);
    Q_INVOKABLE void refreshCurrentGallery();
    Q_INVOKABLE QVariantList recentGalleries() const;
    Q_INVOKABLE void rememberGallery(const QString &id, const QString &type, const QString &name);
    Q_INVOKABLE void fetchImage(const QString &key, const QString &url, const QString &referer);
    Q_INVOKABLE void clearImageCache();
    Q_INVOKABLE QString saveImageToGallery(const QString &srcPath);
    Q_INVOKABLE void clearRecentGalleries();
    Q_INVOKABLE void openInBrowser(const QString &url);
    Q_INVOKABLE void openVideo(const QString &path);
    Q_INVOKABLE bool isPostRead(const QString &id, const QString &no) const;
    Q_INVOKABLE void markPostRead(const QString &id, const QString &no);
    Q_INVOKABLE QString mainWindowGroupId() const;
    Q_INVOKABLE QString lastCommentNick() const;
    Q_INVOKABLE void saveCommentNick(const QString &nick);
    Q_INVOKABLE QString lastCommentPw() const;
    Q_INVOKABLE void saveCommentPw(const QString &pw);

signals:
    void loadingChanged(bool loading);
    void statusChanged(const QString &message);
    void gallerySearchReady(const QVariantList &galleries);
    void galleryReady(const QString &galleryId, const QString &galleryName, const QVariantList &posts);
    void articleReady(const QVariantMap &article, const QVariantList &comments);
    void recentGalleriesChanged(const QVariantList &galleries);
    void imageReady(const QString &key, const QString &path, int width, int height);
    void gifReady(const QString &key, const QString &htmlPath, const QString &mediaPath, int width, int height);
    void imageFailed(const QString &key, const QString &error);

private slots:
    void onReplyFinished();
    void onSslErrors(const QList<QSslError> &errors);

private:
    enum RequestKind {
        SearchRequest,
        GalleryRequest,
        ArticleRequest,
        CommentRequest,
        ImageRequest
    };

    QNetworkReply *get(const QUrl &url, RequestKind kind);
    QNetworkReply *post(const QUrl &url, const QByteArray &body, RequestKind kind, const QString &referer);
    void applySslConfiguration(QNetworkRequest *request) const;

    void handleSearch(const QByteArray &bytes);
    void handleGallery(const QByteArray &bytes, QNetworkReply *reply);
    void handleArticle(const QByteArray &bytes, QNetworkReply *reply);
    void handleComments(const QByteArray &bytes, QNetworkReply *reply);

    QVariantList parsePosts(const QString &html) const;
    QVariantMap parseArticle(const QString &html, QString *commentKey) const;
    QVariantList parseComments(const QByteArray &jsonBytes) const;

    QString encodeDcKeyword(const QString &keyword) const;
    QString cleanText(QString html) const;
    QString htmlDecode(const QString &text) const;
    QString matchFirst(const QString &text, const QString &pattern, int group = 1) const;
    QString galleryListPath(const QString &id, const QString &type) const;
    void setLoading(bool loading);
    void addRecentGallery(const QString &id, const QString &type, const QString &name);

    void startImageRequest(const QString &key, const QUrl &url, const QString &referer,
                           int redirectHops, const QString &httpsFallback);
    void handleImage(QNetworkReply *reply, const QByteArray &bytes);
    QString imageCacheDir() const;
    QString imageExtension(const QByteArray &bytes) const;

    QNetworkAccessManager m_network;
    bool m_loading;
    int m_imageSerial;
    bb::system::InvokeManager *m_invokeManager;
    QString m_currentGalleryId;
    QString m_currentGalleryType;
    QString m_currentGalleryName;
    QString m_pendingPostNo;
    QString m_pendingPostTitle;
    QVariantMap m_pendingArticle;
    QSet<QString> m_readPosts;
    QStringList m_readOrder;
};

#endif
