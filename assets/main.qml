import bb.cascades 1.0
import QtQuick 1.0

NavigationPane {
    id: nav
    property string webMode: ""
    property string webGalleryId: ""
    property string webGalleryType: "G"
    property string webGalleryName: ""
    property string webPostNo: ""
    property string webPostTitle: ""
    property int webPageNo: 1
    property bool webAppendMode: false
    property bool webLoadingMore: false
    property variant currentGalleryPage: null
    property string mobileUserAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    property string desktopUserAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0 Safari/537.36"

    Page {
        id: homePage
        titleBar: TitleBar {
            title: "DCInside"
        }

        Container {
            background: Color.Black
            horizontalAlignment: HorizontalAlignment.Fill
            verticalAlignment: VerticalAlignment.Fill
            leftPadding: 18
            rightPadding: 18
            topPadding: 16
            bottomPadding: 12

            Label {
                text: "dcinside.com"
                textStyle.base: SystemDefaults.TextStyles.BigText
                textStyle.color: Color.White
                horizontalAlignment: HorizontalAlignment.Center
            }

            Container {
                topMargin: 12
                layout: StackLayout {
                    orientation: LayoutOrientation.LeftToRight
                }
                horizontalAlignment: HorizontalAlignment.Fill

                TextField {
                    id: searchField
                    hintText: "갤러리 & 통합검색"
                    layoutProperties: StackLayoutProperties {
                        spaceQuota: 1
                    }
                }

                Button {
                    text: "검색"
                    onClicked: openSearchViaWeb(searchField.text)
                }
            }

            Container {
                topMargin: 10
                layout: StackLayout {
                    orientation: LayoutOrientation.LeftToRight
                }
                horizontalAlignment: HorizontalAlignment.Fill

                TextField {
                    id: directGallery
                    hintText: "갤주소 이동"
                    layoutProperties: StackLayoutProperties {
                        spaceQuota: 1
                    }
                }

                Button {
                    text: "이동"
                    onClicked: openGalleryViaWeb(directGallery.text, "G", directGallery.text)
                }
            }

            Label {
                text: "최근 방문"
                textStyle.fontWeight: FontWeight.Bold
                textStyle.color: Color.White
                topMargin: 22
            }

            ListView {
                id: recentList
                dataModel: ArrayDataModel {
                    id: recentModel
                }
                horizontalAlignment: HorizontalAlignment.Fill
                layoutProperties: StackLayoutProperties {
                    spaceQuota: 1
                }
                function itemType(data, indexPath) {
                    return "recent"
                }

                listItemComponents: [
                    ListItemComponent {
                        type: "recent"
                        Container {
                            background: Color.Black
                            leftPadding: 10
                            rightPadding: 10
                            topPadding: 14
                            bottomPadding: 14

                            Label {
                                text: ListItemData.name
                                textStyle.color: Color.White
                                textStyle.base: SystemDefaults.TextStyles.TitleText
                            }

                            Label {
                                text: ListItemData.id + " / " + ListItemData.type
                                textStyle.color: Color.create("#8a8a8a")
                            }

                            Divider {}
                        }
                    }
                ]

                onTriggered: {
                    var item = dataModel.data(indexPath)
                    openGalleryViaWeb(item.id, item.type, item.name)
                }
            }

            Label {
                id: statusLabel
                multiline: true
                textStyle.color: Color.create("#8a8a8a")
                topMargin: 8
            }

            ActivityIndicator {
                id: busy
                horizontalAlignment: HorizontalAlignment.Center
                running: false
                visible: running
            }

            WebView {
                id: webBridge
                preferredWidth: 980
                preferredHeight: 1
                opacity: 0.01

                onLoadingChanged: {
                    if (webMode.length === 0) {
                        return
                    }

                    if (loadRequest.status === WebLoadStatus.Succeeded) {
                        statusLabel.text = "Parsing page..."
                        if (webMode === "search") {
                            webBridge.evaluateJavaScript(searchExtractScript())
                        } else if (webMode === "gallery") {
                            webBridge.evaluateJavaScript(galleryExtractScript())
                        } else if (webMode === "article") {
                            webBridge.evaluateJavaScript(articleExtractScript())
                        }
                    } else if (loadRequest.status === WebLoadStatus.Failed) {
                        if (webAppendMode && currentGalleryPage !== null) {
                            currentGalleryPage.finishLoadingMore(false)
                        }
                        webMode = ""
                        webAppendMode = false
                        webLoadingMore = false
                        busy.running = false
                        statusLabel.text = "WebView load failed: " + loadRequest.url
                    }
                }

                onJavaScriptResult: {
                    handleWebResult(result)
                }
            }
        }
    }

    onCreationCompleted: {
        refreshRecent()
    }

    function refreshRecent() {
        recentModel.clear()
        var items = dcClient.recentGalleries()
        for (var i = 0; i < items.length; ++i) {
            recentModel.append(items[i])
        }
    }

    function openSearchViaWeb(keyword) {
        var trimmed = (keyword || "").replace(/^\s+|\s+$/g, "")
        if (trimmed.length === 0) {
            statusLabel.text = "Enter a search word."
            return
        }

        webMode = "search"
        webAppendMode = false
        webLoadingMore = false
        busy.running = true
        statusLabel.text = "검색 불러오는 중..."
        var encoded = encodeURIComponent(trimmed).replace(/%/g, ".")
        webBridge.url = "https://search.dcinside.com/autocomplete?callback=dc&q=gallery&t=" + (new Date()).getTime() + "&k=" + encoded
    }

    function openGalleryViaWeb(galleryId, galleryType, galleryName, pageNo) {
        var trimmed = (galleryId || "").replace(/^\s+|\s+$/g, "")
        if (trimmed.length === 0) {
            statusLabel.text = "Gallery ID is empty."
            return
        }

        var requestedPage = parseInt(pageNo, 10)
        if (isNaN(requestedPage) || requestedPage < 1) {
            requestedPage = 1
        }

        webMode = "gallery"
        webAppendMode = false
        webLoadingMore = false
        currentGalleryPage = null
        webGalleryId = trimmed
        webGalleryType = galleryType && galleryType.length > 0 ? galleryType : "G"
        webGalleryName = galleryName && galleryName.length > 0 ? galleryName : trimmed
        webPageNo = requestedPage
        dcClient.rememberGallery(webGalleryId, webGalleryType, webGalleryName)
        busy.running = true
        statusLabel.text = "갤러리 " + webPageNo + "페이지 불러오는 중..."
        prepareGalleryBridge()
        webBridge.url = galleryUrl(webGalleryId, webGalleryType, webPageNo)
    }

    function loadMoreGalleryViaWeb(galleryId, galleryType, galleryName, pageNo) {
        if (webMode.length > 0 || webLoadingMore) {
            return
        }

        var requestedPage = parseInt(pageNo, 10)
        if (isNaN(requestedPage) || requestedPage < 1) {
            return
        }

        webMode = "gallery"
        webAppendMode = true
        webLoadingMore = true
        webGalleryId = galleryId
        webGalleryType = galleryType && galleryType.length > 0 ? galleryType : "G"
        webGalleryName = galleryName && galleryName.length > 0 ? galleryName : galleryId
        webPageNo = requestedPage
        busy.running = true
        statusLabel.text = "다음 페이지 불러오는 중..."
        prepareGalleryBridge()
        webBridge.url = galleryUrl(webGalleryId, webGalleryType, webPageNo)
    }

    function openPostViaWeb(postNo, postTitle) {
        if (webGalleryId.length === 0 || !postNo) {
            return
        }

        webMode = "article"
        webAppendMode = false
        webLoadingMore = false
        webPostNo = postNo
        webPostTitle = postTitle || ""
        busy.running = true
        statusLabel.text = "글 불러오는 중..."
        prepareArticleBridge()
        webBridge.url = articleUrl(webGalleryId, webGalleryType, webPostNo)
    }

    function prepareGalleryBridge() {
        webBridge.settings.userAgent = mobileUserAgent
        webBridge.settings.imageDownloadingEnabled = false
    }

    function prepareArticleBridge() {
        webBridge.settings.userAgent = desktopUserAgent
        webBridge.settings.imageDownloadingEnabled = false
    }

    function galleryUrl(galleryId, galleryType, pageNo) {
        var encoded = encodeURIComponent(galleryId)
        var page = pageNo && pageNo > 0 ? pageNo : 1
        return "https://m.dcinside.com/board/" + encoded + "?page=" + page
    }

    function articleUrl(galleryId, galleryType, postNo) {
        var encoded = encodeURIComponent(galleryId)
        var page = webPageNo > 0 ? webPageNo : 1
        if (galleryType === "M") {
            return "https://gall.dcinside.com/mgallery/board/view/?id=" + encoded + "&no=" + encodeURIComponent(postNo) + "&page=" + page
        }
        if (galleryType === "MI") {
            return "https://gall.dcinside.com/mini/board/view/?id=" + encoded + "&no=" + encodeURIComponent(postNo) + "&page=" + page
        }
        if (galleryType === "PR") {
            return "https://gall.dcinside.com/person/board/view/?id=" + encoded + "&no=" + encodeURIComponent(postNo) + "&page=" + page
        }
        return "https://gall.dcinside.com/board/view/?id=" + encoded + "&no=" + encodeURIComponent(postNo) + "&page=" + page
    }

    function searchExtractScript() {
        return [
            "(function(){",
            "var text=document.body ? (document.body.innerText || document.body.textContent || '') : '';",
            "return encodeURIComponent(text);",
            "})()"
        ].join("\n")
    }

    function galleryExtractScript() {
        return [
            "(function(){",
            "var html=document.documentElement?document.documentElement.innerHTML:'';",
            "function clean(s){return (s||'').replace(/&nbsp;/g,' ').replace(/\\s+/g,' ').replace(/^\\s+|\\s+$/g,'');}",
            "function decodeHtml(s){var t=document.createElement('textarea');t.innerHTML=s||'';return t.value||s||'';}",
            "function strip(s){return clean(decodeHtml((s||'').replace(/<script[\\s\\S]*?<\\/script>/gi,' ').replace(/<style[\\s\\S]*?<\\/style>/gi,' ').replace(/<[^>]+>/g,' ')));}",
            "function cap(s,re){var m=re.exec(s||'');return m?m[1]:'';}",
            "function td(row,c){var re=new RegExp('<td\\\\b[^>]*class=\\\"[^\\\"]*'+c+'[^\\\"]*\\\"[^>]*>([\\\\s\\\\S]*?)<\\\\/td>','i');var m=re.exec(row||'');return m?m[1]:'';}",
            "function cellText(row,c){return strip(td(row,c));}",
            "function attr(s,n){var re=new RegExp(n+'=\\\"([^\\\"]*)\\\"','i');return cap(s,re);}",
            "function titleFrom(row,no){var h=td(row,'gall_tit');var m=/<a\\b[^>]*href=\\\"[^\\\"]*view\\/[^\"]*\\\"[^>]*>([\\s\\S]*?)<\\/a>/i.exec(h);var title=m?strip(m[1]):strip(h);if(!title){title=strip(row).replace(no,'');}return clean(title);}",
            "var posts=[];",
            "function nodeText(n){return n?clean(n.textContent||n.innerText||''):'';}",
            "function readMobile(){var rows=document.querySelectorAll('.gall-detail-lst>li');for(var i=0;i<rows.length;i++){var li=rows[i];var cls=li.className||'';if(cls.indexOf('adv')>=0){continue;}var a=li.querySelector('a.lt[href]');if(!a){continue;}var href=a.getAttribute('href')||'';var nm=/\\/([0-9]+)(?:\\?|#|$)/.exec(href);if(!nm){continue;}var no=nm[1];var title=nodeText(li.querySelector('.subjectin'));if(!title){continue;}var info=li.querySelectorAll('.ginfo li');var writer=info.length>0?nodeText(info[0]):'';var date=info.length>1?nodeText(info[1]):'';var views=info.length>2?nodeText(info[2]).replace(/[^0-9]/g,''):'';var recommend=info.length>3?nodeText(info[3]).replace(/[^0-9]/g,''):'';var c=nodeText(li.querySelector('.rt .ct'));if(c==='0'){c='';}posts.push({no:no,title:title,writer:writer,date:date,views:views,recommend:recommend,comments:c});}}",
            "readMobile();",
            "if(posts.length>0){return encodeURIComponent(JSON.stringify({posts:posts,page:1,source:'mobile'}));}",
            "var rowRe=/<tr\\b([^>]*class=\\\"[^\\\"]*ub-content[^\\\"]*\\\"[^>]*)>([\\s\\S]*?)<\\/tr>/gi;",
            "var match;",
            "while((match=rowRe.exec(html))!==null){",
            "var attrs=match[1]||'';var row=match[2]||'';var no=attr(attrs,'data-no');if(!/^\\d+$/.test(no)){continue;}",
            "var comments=cellText(row,'reply_num');var cm=comments.match(/\\[([^\\]]+)\\]/);",
            "var writerCell=td(row,'gall_writer');var writer=attr(writerCell,'data-nick')||attr(writerCell,'user_name')||strip(writerCell);",
            "posts.push({no:no,title:titleFrom(row,no),writer:writer,date:cellText(row,'gall_date'),views:cellText(row,'gall_count'),recommend:cellText(row,'gall_recommend'),comments:cm?cm[1]:''});",
            "}",
            "return encodeURIComponent(JSON.stringify({posts:posts,page:1}));",
            "})()"
        ].join("\n")
    }

    function articleExtractScript() {
        return [
            "(function(){",
            "function clean(s){return (s||'').replace(/\\s+/g,' ').replace(/^\\s+|\\s+$/g,'');}",
            "function txt(root,sel){var e=root.querySelector(sel);return e?clean(e.innerText||e.textContent):'';}",
            "function bodyTxt(root,sel){var e=root.querySelector(sel);return e?(e.innerText||e.textContent||'').replace(/\\r/g,'').replace(/[\\t ]+/g,' ').replace(/\\n[\\t ]+/g,'\\n').replace(/^\\s+|\\s+$/g,''):'';}",
            "var article={title:txt(document,'.title_subject'),writer:txt(document,'.gall_writer'),date:txt(document,'.gall_date'),views:txt(document,'.gall_count'),recommend:txt(document,'.gall_reply_num'),body:bodyTxt(document,'.write_div')};",
            "var rows=document.querySelectorAll('.cmt_list li,.comment_wrap li,.reply_list li');",
            "var comments=[];",
            "for(var i=0;i<rows.length;i++){",
            "var r=rows[i];var memo=txt(r,'.usertxt')||txt(r,'.ub-word')||txt(r,'p');if(memo.length===0){continue;}",
            "comments.push({no:r.getAttribute('data-no')||'',name:txt(r,'.nickname')||txt(r,'.gall_writer'),ip:txt(r,'.ip'),date:txt(r,'.date_time')||txt(r,'.reg_date')||txt(r,'.date'),memo:memo,depth:0});",
            "}",
            "return encodeURIComponent(JSON.stringify({article:article,comments:comments}));",
            "})()"
        ].join("\n")
    }

    function handleWebResult(result) {
        var text = result === undefined || result === null ? "" : "" + result
        try {
            text = decodeURIComponent(text)
        } catch (decodeError) {
        }

        try {
            if (webMode === "search") {
                handleSearchText(text)
            } else if (webMode === "gallery") {
                handleGalleryText(text)
            } else if (webMode === "article") {
                handleArticleText(text)
            }
        } catch (e) {
            if (webAppendMode && currentGalleryPage !== null) {
                currentGalleryPage.finishLoadingMore(false)
            }
            webAppendMode = false
            webLoadingMore = false
            webMode = ""
            busy.running = false
            statusLabel.text = "WebView parse error: " + e
        }
    }

    function handleSearchText(text) {
        var open = text.indexOf("(")
        var close = text.lastIndexOf(")")
        if (open >= 0 && close > open) {
            text = text.substring(open + 1, close)
        }
        var root = JSON.parse(text)
        var galleries = root.gallery || {}
        var items = []
        for (var key in galleries) {
            if (!/^\d+$/.test(key)) {
                continue
            }
            var src = galleries[key]
            var rank = src.rank ? "" + src.rank : ""
            var posts = src.total_post ? "" + src.total_post : ""
            var line2 = (src.name || "") + (rank.length > 0 ? "   rank " + rank : "") + (posts.length > 0 ? "   posts " + posts : "")
            items.push({id:src.name || "",name:src.ko_name || src.name || "",type:src.gall_type || "G",posts:posts,rank:rank,line2:line2,link:src.link || ""})
        }
        var page = searchPageDefinition.createObject()
        page.setResults(items)
        nav.push(page)
        webMode = ""
        webAppendMode = false
        webLoadingMore = false
        busy.running = false
        statusLabel.text = items.length === 0 ? "검색 결과가 없습니다." : ""
    }

    function handleGalleryText(text) {
        var root = JSON.parse(text)
        var posts = root.posts || root
        if (webAppendMode) {
            if (currentGalleryPage !== null) {
                currentGalleryPage.appendPosts(posts, webPageNo)
            }
            webMode = ""
            webAppendMode = false
            webLoadingMore = false
            busy.running = false
            statusLabel.text = posts.length === 0 ? "더 불러올 글이 없습니다." : ""
            return
        }
        if (posts.length === 0 && webGalleryType === "G") {
            openGalleryViaWeb(webGalleryId, "M", webGalleryName, webPageNo)
            return
        }
        var page = galleryPageDefinition.createObject()
        page.setPosts(webGalleryId, webGalleryType, webGalleryName, posts, webPageNo)
        currentGalleryPage = page
        nav.push(page)
        webMode = ""
        webAppendMode = false
        webLoadingMore = false
        busy.running = false
        statusLabel.text = posts.length === 0 ? "글 목록이 비었습니다." : ""
    }

    function handleArticleText(text) {
        var root = JSON.parse(text)
        var article = root.article || {}
        if (!article.title || article.title.length === 0) {
            article.title = webPostTitle
        }
        if (!article.body) {
            article.body = ""
        }
        var page = articlePageDefinition.createObject()
        page.setArticle(article, root.comments || [])
        nav.push(page)
        webMode = ""
        webAppendMode = false
        webLoadingMore = false
        busy.running = false
        statusLabel.text = ""
    }

    attachedObjects: [
        ComponentDefinition {
            id: searchPageDefinition
            Page {
                titleBar: TitleBar {
                    title: "검색"
                }

                Container {
                    background: Color.Black
                    horizontalAlignment: HorizontalAlignment.Fill
                    verticalAlignment: VerticalAlignment.Fill

                    ListView {
                        dataModel: ArrayDataModel {
                            id: searchModel
                        }
                        horizontalAlignment: HorizontalAlignment.Fill
                        verticalAlignment: VerticalAlignment.Fill
                        function itemType(data, indexPath) {
                            return "gallery"
                        }

                        listItemComponents: [
                            ListItemComponent {
                                type: "gallery"
                                Container {
                                    background: Color.Black
                                    leftPadding: 22
                                    rightPadding: 22
                                    topPadding: 18
                                    bottomPadding: 18

                                    Label {
                                        text: ListItemData.name
                                        textStyle.color: Color.create("#d8d8d8")
                                        textStyle.base: SystemDefaults.TextStyles.TitleText
                                    }

                                    Label {
                                        text: ListItemData.line2
                                        textStyle.color: Color.create("#8a8a8a")
                                    }

                                    Divider {}
                                }
                            }
                        ]

                        onTriggered: {
                            var item = dataModel.data(indexPath)
                            nav.openGalleryViaWeb(item.id, item.type, item.name)
                        }
                    }
                }

                function setResults(items) {
                    searchModel.clear()
                    for (var i = 0; i < items.length; ++i) {
                        var item = items[i] || {}
                        if (!item.line2 || item.line2.length === 0) {
                            item.line2 = (item.id || "") + (item.posts ? "   posts " + item.posts : "")
                        }
                        searchModel.append(item)
                    }
                }
            }
        },

        ComponentDefinition {
            id: galleryPageDefinition
            Page {
                id: galleryPage
                property string galleryId
                property string galleryType
                property string galleryName
                property int pageNo: 1
                property bool loadingMore: false
                property bool hasMore: true
                property int postCount: 0

                titleBar: TitleBar {
                    title: galleryName.length > 0 ? galleryName : galleryId
                }

                actions: [
                    ActionItem {
                        title: "Refresh"
                        ActionBar.placement: ActionBarPlacement.OnBar
                        onTriggered: nav.openGalleryViaWeb(galleryId, galleryType, galleryName, pageNo)
                    }
                ]

                Container {
                    background: Color.Black
                    horizontalAlignment: HorizontalAlignment.Fill
                    verticalAlignment: VerticalAlignment.Fill

                    Container {
                        background: Color.create("#202020")
                        horizontalAlignment: HorizontalAlignment.Fill
                        leftPadding: 20
                        rightPadding: 20
                        topPadding: 12
                        bottomPadding: 10

                        Label {
                            text: (galleryName.length > 0 ? galleryName : galleryId) + "  /  page " + pageNo
                            textStyle.color: Color.create("#d8d8d8")
                            textStyle.fontWeight: FontWeight.Bold
                        }
                    }

                    ListView {
                        id: postList
                        dataModel: ArrayDataModel {
                            id: postModel
                        }
                        horizontalAlignment: HorizontalAlignment.Fill
                        verticalAlignment: VerticalAlignment.Fill
                        layoutProperties: StackLayoutProperties {
                            spaceQuota: 1
                        }
                        function itemType(data, indexPath) {
                            return "post"
                        }

                        listItemComponents: [
                            ListItemComponent {
                                type: "post"
                                Container {
                                    background: Color.Black
                                    leftPadding: 22
                                    rightPadding: 22
                                    topPadding: 14
                                    bottomPadding: 10

                                    Label {
                                        text: ListItemData.line1
                                        multiline: true
                                        textStyle.color: Color.create("#eeeeee")
                                        textStyle.base: SystemDefaults.TextStyles.TitleText
                                    }

                                    Label {
                                        text: ListItemData.line2
                                        multiline: true
                                        textStyle.color: Color.create("#8a8a8a")
                                        textStyle.base: SystemDefaults.TextStyles.BodyText
                                    }

                                    Divider {}
                                }
                            }
                        ]

                        attachedObjects: [
                            ListScrollStateHandler {
                                onAtEndChanged: {
                                    if (atEnd) {
                                        galleryPage.requestNextPage()
                                    }
                                }
                            }
                        ]

                        onTriggered: {
                            var item = dataModel.data(indexPath)
                            nav.openPostViaWeb(item.no, item.title)
                        }
                    }

                    Label {
                        id: loadingMoreLabel
                        horizontalAlignment: HorizontalAlignment.Fill
                        textStyle.color: Color.create("#8a8a8a")
                        textStyle.textAlign: TextAlign.Center
                        topMargin: 6
                        bottomMargin: 8
                    }
                }

                function setPosts(galleryKey, type, galleryTitle, posts, currentPage) {
                    galleryId = galleryKey
                    galleryType = type
                    galleryName = galleryTitle
                    pageNo = currentPage && currentPage > 0 ? currentPage : 1
                    loadingMore = false
                    hasMore = true
                    postCount = 0
                    postModel.clear()
                    appendPosts(posts, pageNo)
                }

                function requestNextPage() {
                    if (loadingMore || !hasMore || postCount <= 0) {
                        return
                    }

                    loadingMore = true
                    loadingMoreLabel.text = "Loading page " + (pageNo + 1) + "..."
                    nav.loadMoreGalleryViaWeb(galleryId, galleryType, galleryName, pageNo + 1)
                }

                function finishLoadingMore(moreAvailable) {
                    loadingMore = false
                    hasMore = moreAvailable
                    loadingMoreLabel.text = moreAvailable ? "" : "End of list"
                }

                function appendPosts(posts, loadedPage) {
                    pageNo = loadedPage && loadedPage > 0 ? loadedPage : pageNo
                    if (!posts || posts.length === 0) {
                        finishLoadingMore(false)
                        return
                    }

                    for (var i = 0; i < posts.length; ++i) {
                        appendPost(posts[i])
                    }
                    finishLoadingMore(true)
                }

                function appendPost(post) {
                    post = post || {}
                    var postNo = post.no ? "" + post.no : ""
                    var postTitle = post.title ? "" + post.title : "[title empty]"
                    var postWriter = post.writer ? "" + post.writer : ""
                    var postDate = post.date ? "" + post.date : ""
                    var postViews = post.views ? "" + post.views : ""
                    var postRecommend = post.recommend ? "" + post.recommend : ""
                    var postComments = post.comments ? "" + post.comments : ""
                    var meta = postWriter
                    if (postViews.length > 0) {
                        meta += (meta.length > 0 ? " | " : "") + "views " + postViews
                    }
                    if (postRecommend.length > 0) {
                        meta += (meta.length > 0 ? " | " : "") + "up " + postRecommend
                    }
                    if (postDate.length > 0) {
                        meta += (meta.length > 0 ? " | " : "") + postDate
                    }
                    postModel.append({
                        no: postNo,
                        title: postTitle,
                        line1: postTitle + (postComments.length > 0 ? " [" + postComments + "]" : ""),
                        line2: meta
                    })
                    postCount = postCount + 1
                }
            }
        },

        ComponentDefinition {
            id: articlePageDefinition
            Page {
                titleBar: TitleBar {
                    title: articleTitle.text.length > 0 ? articleTitle.text : "Post"
                }

                ScrollView {
                    Container {
                        background: Color.Black
                        leftPadding: 22
                        rightPadding: 22
                        topPadding: 18
                        bottomPadding: 20

                        Label {
                            id: articleTitle
                            multiline: true
                            textStyle.base: SystemDefaults.TextStyles.TitleText
                            textStyle.color: Color.create("#eeeeee")
                        }

                        Label {
                            id: articleMeta
                            multiline: true
                            textStyle.color: Color.create("#8a8a8a")
                            topMargin: 4
                        }

                        Divider {
                            topMargin: 10
                            bottomMargin: 10
                        }

                        Label {
                            id: articleBody
                            multiline: true
                            textStyle.base: SystemDefaults.TextStyles.BodyText
                            textStyle.color: Color.create("#eeeeee")
                        }

                        Divider {
                            topMargin: 22
                            bottomMargin: 10
                        }

                        Label {
                            text: "Comments"
                            textStyle.fontWeight: FontWeight.Bold
                            textStyle.color: Color.create("#d8d8d8")
                        }

                        ListView {
                            dataModel: ArrayDataModel {
                                id: commentModel
                            }
                            preferredHeight: 900
                            function itemType(data, indexPath) {
                                return "comment"
                            }

                            listItemComponents: [
                                ListItemComponent {
                                    type: "comment"
                                    Container {
                                        background: Color.Black
                                        leftPadding: 2
                                        rightPadding: 2
                                        topPadding: 10
                                        bottomPadding: 10

                                        Label {
                                            text: ListItemData.name + ((ListItemData.ip || "").length > 0 ? "(" + ListItemData.ip + ")" : "") + " / " + ListItemData.date
                                            textStyle.fontWeight: FontWeight.Bold
                                            textStyle.color: Color.create("#d8d8d8")
                                        }

                                        Label {
                                            text: ListItemData.memo
                                            multiline: true
                                            textStyle.color: Color.create("#eeeeee")
                                        }

                                        Divider {}
                                    }
                                }
                            ]
                        }
                    }
                }

                function setArticle(article, comments) {
                    articleTitle.text = article.title
                    articleMeta.text = article.writer + " / " + article.date + " / " + article.views + " / " + article.recommend
                    articleBody.text = article.body.length > 0 ? article.body : "(Body was empty or could not be parsed.)"
                    commentModel.clear()
                    for (var i = 0; i < comments.length; ++i) {
                        commentModel.append(comments[i])
                    }
                }
            }
        },

        Connections {
            target: dcClient

            onLoadingChanged: {
                busy.running = loading
            }

            onStatusChanged: {
                statusLabel.text = message
            }

            onRecentGalleriesChanged: {
                recentModel.clear()
                for (var i = 0; i < galleries.length; ++i) {
                    recentModel.append(galleries[i])
                }
            }

            onGallerySearchReady: {
                var page = searchPageDefinition.createObject()
                page.setResults(galleries)
                nav.push(page)
            }

            onGalleryReady: {
                var page = galleryPageDefinition.createObject()
                page.setPosts(galleryId, "G", galleryName, posts)
                currentGalleryPage = page
                nav.push(page)
            }

            onArticleReady: {
                var page = articlePageDefinition.createObject()
                page.setArticle(article, comments)
                nav.push(page)
            }
        }
    ]
}
