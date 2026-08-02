import bb.cascades 1.4
import bb.multimedia 1.0
import QtQuick 1.0
import "dcagent.js" as Agent

NavigationPane {
    id: nav

    // ---- bridge state ----
    // bootPhase: 0 idle, 1 loading bridge page, 2 agent injected (waiting ack),
    //            3 ready, 9 failed
    property int bootPhase: 0
    property bool bridgeReady: false
    property bool bootFallbackTried: false
    property int bootWaitTicks: 0
    property string bridgeStatus: "연결 준비 중…"

    // ---- request bookkeeping ----
    property int reqSeq: 0
    property int pendingCount: 0
    property variant lastReqAt: 0
    property variant reqQueue: []

    // ---- page tracking ----
    property variant currentGalleryPage: null
    property variant currentArticlePage: null
    property variant currentSearchPage: null
    property variant currentWritePage: null

    // ---- login ----
    property bool loggedIn: false
    // 로그인 검증 중인 웹뷰 페이지(성공/실패를 URL로 구분 못 해 브리지로 확인). null이면 검증 안 함.
    property variant pendingLoginPage: null
    property int loginVerifyTries: 0

    // 앱 메뉴(메뉴 버튼): 상태에 따라 로그인/로그아웃 한 항목만 노출.
    Menu.definition: MenuDefinition {
        actions: [
            ActionItem {
                title: nav.loggedIn ? "로그아웃" : "로그인"
                imageSource: "asset:///icons/ic_user.png"
                onTriggered: nav.loggedIn ? nav.openLogout() : nav.openLogin()
            }
        ]
    }

    property string mobileUserAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    onCreationCompleted: {
        dcClient.clearImageCache()
        refreshRecent()
        ensureBoot()
    }

    // 다른 페이지가 위에 올라오면 본문 인라인 비디오(ForeignWindow — 별도
    // 네이티브 서피스라 페이지에 가려지지 않을 수 있음)를 일시정지하고,
    // 본문으로 돌아오면 재개한다.
    onTopChanged: {
        if (currentArticlePage !== null) {
            currentArticlePage.setVideosPaused(top !== currentArticlePage)
        }
    }

    onPopTransitionEnded: {
        // 갤러리 뷰어는 peek를 꺼두므로 pop 후 최상단 페이지 기준으로 복원
        // ("확대" 단일뷰에서 갤러리로 돌아온 경우는 계속 꺼둠)
        peekEnabled = ! (nav.top !== null && nav.top.pageKind === "imageGallery")
        // 글쓰기/댓글 웹페이지에서 돌아오면 원래 화면을 새로고침해서
        // 방금 쓴 글/댓글이 바로 보이게 한다.
        if (page.pageKind === "web") {
            if (page.refreshKind === "article" && currentArticlePage !== null) {
                currentArticlePage.reload()
            } else if (page.refreshKind === "gallery" && currentGalleryPage !== null) {
                currentGalleryPage.reload()
            }
        }
        if (page === currentGalleryPage) {
            currentGalleryPage = null
        }
        if (page === currentArticlePage) {
            currentArticlePage = null
        }
        if (page === currentSearchPage) {
            currentSearchPage = null
        }
        if (page === currentWritePage) {
            currentWritePage = null
        }
        page.destroy()
    }

    // ================= bridge control =================

    function ensureBoot() {
        if (bootPhase === 0 || bootPhase === 9) {
            bootPhase = 1
            bootWaitTicks = 0
            bridgeStatus = "dcinside 연결 중…"
            webBridge.settings.userAgent = mobileUserAgent
            webBridge.settings.imageDownloadingEnabled = false
            webBridge.url = bootFallbackTried
                    ? "https://m.dcinside.com/"
                    : "https://m.dcinside.com/robots.txt"
        }
    }

    function bootRetry() {
        if (! bootFallbackTried) {
            bootFallbackTried = true
            bootPhase = 1
            bootWaitTicks = 0
            bridgeStatus = "dcinside 연결 재시도 중…"
            webBridge.url = "https://m.dcinside.com/"
        } else {
            bootPhase = 9
            bridgeReady = false
            bridgeStatus = "연결 실패 — 네트워크 확인 후 다시 시도하세요"
            failAllPending("dcinside에 연결하지 못했습니다")
        }
    }

    function reinjectAgent() {
        bootPhase = 2
        bootWaitTicks = 0
        webBridge.evaluateJavaScript(Agent.source())
    }

    function nextSeq() {
        reqSeq = reqSeq + 1
        return reqSeq
    }

    function sendReq(req) {
        pendingCount = pendingCount + 1
        lastReqAt = (new Date()).getTime()
        if (bridgeReady) {
            execNow(req)
        } else {
            var qq = reqQueue
            qq.push(req)
            reqQueue = qq
            ensureBoot()
        }
    }

    function execNow(req) {
        webBridge.evaluateJavaScript(
            "window.__dc ? window.__dc.exec(" + JSON.stringify(JSON.stringify(req)) + ") : '__dc_gone__'")
    }

    function flushQueue() {
        var qq = reqQueue
        reqQueue = []
        for (var i = 0; i < qq.length; i++) {
            execNow(qq[i])
        }
        if (qq.length > 0) {
            lastReqAt = (new Date()).getTime()
        }
    }

    function requestList(galleryId, page, recommend, append) {
        var req = {
            op: "list",
            seq: nextSeq(),
            id: galleryId,
            page: page,
            recommend: recommend ? 1 : 0,
            append: append ? 1 : 0
        }
        sendReq(req)
        return req.seq
    }

    function requestArticle(galleryId, no) {
        var req = { op: "article", seq: nextSeq(), id: galleryId, no: no }
        sendReq(req)
        return req.seq
    }

    function requestSearch(keyword) {
        var req = { op: "search", seq: nextSeq(), keyword: keyword }
        sendReq(req)
        return req.seq
    }

    function requestComment(fields) {
        var req = {
            op: "comment", seq: nextSeq(),
            id: fields.id, no: fields.no,
            memo: fields.memo, nick: fields.nick, pw: fields.pw,
            captchaCode: fields.captchaCode || "", ranCode: fields.ranCode || ""
        }
        sendReq(req)
        return req.seq
    }

    function requestCommentDelete(id, no, commentNo, pw) {
        var req = { op: "commentDel", seq: nextSeq(), id: id, no: no, commentNo: commentNo, pw: pw }
        sendReq(req)
        return req.seq
    }

    function requestPostDelete(id, no, pw) {
        var req = { op: "postDel", seq: nextSeq(), id: id, no: no, pw: pw }
        sendReq(req)
        return req.seq
    }

    function requestRecommend(id, no, kind, captchaCode, ranCode) {
        var req = { op: "recommend", seq: nextSeq(), id: id, no: no, kind: kind,
                    captchaCode: captchaCode || "", ranCode: ranCode || "" }
        sendReq(req)
        return req.seq
    }

    function requestLoginStatus(delayMs) {
        // 로그인/로그아웃 직후엔 쿠키가 브리지 웹뷰로 전파될 시간이 필요하므로
        // 지연을 준다(부팅 시 확인은 지연 없이 즉시).
        sendReq({ op: "loginStatus", seq: nextSeq(), delay: (delayMs ? delayMs : 0) })
    }

    function openLogin() {
        openWebPage("https://m.dcinside.com/auth/login", "dcinside 로그인", "login")
    }

    // 로그인 웹뷰가 메인으로 이동하기 시작하면 호출: 성공/실패를 브리지로 검증한다.
    // 즉시 1차 확인(성공이면 바로 닫힘) 후, 쿠키 전파 지연 대비 재확인은 dispatch에서.
    function beginLoginVerify(page) {
        pendingLoginPage = page
        loginVerifyTries = 0
        requestLoginStatus(0)
    }

    function openLogout() {
        openWebPage("https://m.dcinside.com/auth/logout", "dcinside 로그아웃", "logout")
    }

    function requestWritePost(fields) {
        var req = {
            op: "write", seq: nextSeq(),
            id: fields.id, subject: fields.subject, memo: fields.memo,
            nick: fields.nick, pw: fields.pw,
            captchaCode: fields.captchaCode || "", ranCode: fields.ranCode || ""
        }
        sendReq(req)
        return req.seq
    }

    function pollTick() {
        if (bootPhase === 1) {
            bootWaitTicks = bootWaitTicks + 1
            if (bootWaitTicks > 260) { // ~40s stuck loading
                bootRetry()
            }
            return
        }
        if (bootPhase === 2) {
            bootWaitTicks = bootWaitTicks + 1
            webBridge.evaluateJavaScript(Agent.source())
            if (bootWaitTicks > 45) { // ~7s without ready ack
                bootRetry()
            }
            return
        }
        if (pendingCount > 0) {
            webBridge.evaluateJavaScript("window.__dc ? window.__dc.take() : '__dc_gone__'")
            if ((new Date()).getTime() - lastReqAt > 35000) {
                failAllPending("응답 시간 초과 — 다시 시도해 주세요")
            }
        }
    }

    function handleBridgeResult(result) {
        var text = result === undefined || result === null ? "" : "" + result
        if (text === "__dc_ready__") {
            if (bootPhase !== 3) {
                bootPhase = 3
                bridgeReady = true
                bridgeStatus = "온라인"
                flushQueue()
                requestLoginStatus()
            }
            return
        }
        if (text === "__dc_gone__") {
            bridgeReady = false
            failAllPending("연결이 초기화되었습니다 — 새로고침해 주세요")
            reinjectAgent()
            return
        }
        if (text.length === 0 || text.charAt(0) !== "{") {
            return
        }
        var msg
        try {
            msg = JSON.parse(text)
        } catch (e) {
            return
        }
        dispatch(msg)
    }

    function dispatch(msg) {
        // 진행 상황 메시지는 요청이 아직 끝난 게 아니므로 pendingCount를 깎지
        // 않는다 (깎으면 폴링이 멈춰 최종 결과를 못 받는다). liveness 갱신만.
        if (msg.type === "writeProgress") {
            lastReqAt = (new Date()).getTime()
            if (currentWritePage !== null) {
                currentWritePage.onWriteProgress(msg)
            }
            return
        }
        pendingCount = Math.max(0, pendingCount - 1)
        if (msg.type === "loginStatus") {
            loggedIn = (msg.loggedIn === 1)
            if (pendingLoginPage !== null) {
                if (nav.top !== pendingLoginPage) {
                    // 사용자가 이미 웹뷰를 벗어남 → 검증 취소
                    pendingLoginPage = null
                } else if (loggedIn) {
                    // 로그인 성공 확인 → 웹뷰 닫기
                    var okPage = pendingLoginPage
                    pendingLoginPage = null
                    okPage.refreshKind = "done"
                    nav.pop()
                } else {
                    // 아직 로그아웃 상태 → 쿠키 전파 지연 대비 재확인(0→1.2s→1s),
                    // 그래도 아니면 실패로 보고 로그인 페이지로 되돌린다.
                    loginVerifyTries = loginVerifyTries + 1
                    if (loginVerifyTries < 3) {
                        requestLoginStatus(loginVerifyTries === 1 ? 1200 : 1000)
                    } else {
                        var failPage = pendingLoginPage
                        pendingLoginPage = null
                        failPage.retryLogin()
                    }
                }
            }
            return
        }
        if (msg.type === "list") {
            if (currentGalleryPage !== null) {
                currentGalleryPage.onListResult(msg)
            }
        } else if (msg.type === "article") {
            if (currentArticlePage !== null) {
                currentArticlePage.onArticleResult(msg)
            }
        } else if (msg.type === "search") {
            if (currentSearchPage !== null) {
                currentSearchPage.onSearchResult(msg)
            }
        } else if (msg.type === "commentResult") {
            if (currentArticlePage !== null) {
                currentArticlePage.onCommentResult(msg)
            }
        } else if (msg.type === "commentDelResult") {
            if (currentArticlePage !== null) {
                currentArticlePage.onCommentDelResult(msg)
            }
        } else if (msg.type === "postDelResult") {
            if (currentArticlePage !== null) {
                currentArticlePage.onPostDelResult(msg)
            }
        } else if (msg.type === "recommendResult") {
            if (currentArticlePage !== null) {
                currentArticlePage.onRecommendResult(msg)
            }
        } else if (msg.type === "writeResult") {
            if (currentWritePage !== null) {
                currentWritePage.onWriteResult(msg)
            }
        } else if (msg.type === "error") {
            var op = msg.req ? msg.req.op : ""
            if (op === "list" && currentGalleryPage !== null) {
                currentGalleryPage.onListError(msg)
            } else if (op === "article" && currentArticlePage !== null) {
                currentArticlePage.onArticleError(msg.message)
            } else if (op === "search" && currentSearchPage !== null) {
                currentSearchPage.onSearchError(msg.message)
            } else if ((op === "comment" || op === "commentDel") && currentArticlePage !== null) {
                currentArticlePage.onCommentError(msg.message)
            } else if (op === "postDel" && currentArticlePage !== null) {
                currentArticlePage.onPostDelResult({ ok: false, message: msg.message })
            } else if (op === "recommend" && currentArticlePage !== null) {
                currentArticlePage.onRecommendResult({ ok: false, message: msg.message })
            } else if (op === "write" && currentWritePage !== null) {
                currentWritePage.onWriteResult({ ok: false, message: msg.message })
            }
        }
    }

    function failAllPending(message) {
        if (pendingCount <= 0 && reqQueue.length === 0) {
            return
        }
        pendingCount = 0
        reqQueue = []
        if (currentGalleryPage !== null) {
            currentGalleryPage.onListError({ message: message, req: null })
        }
        if (currentArticlePage !== null) {
            currentArticlePage.onArticleError(message)
        }
        if (currentSearchPage !== null) {
            currentSearchPage.onSearchError(message)
        }
    }

    // ================= navigation actions =================

    function refreshRecent() {
        recentModel.clear()
        var items = dcClient.recentGalleries()
        for (var i = 0; i < items.length; i++) {
            recentModel.append(items[i])
        }
        homePage.recentCount = items.length
    }

    function doSearch(keyword) {
        var trimmed = ("" + (keyword || "")).replace(/^\s+|\s+$/g, "")
        if (trimmed.length === 0) {
            homePage.hint = "검색어를 입력해 주세요"
            return
        }
        // 갤러리 주소가 들어오면 검색 대신 바로 이동
        if (trimmed.indexOf("dcinside.com") >= 0 || trimmed.indexOf("/board/") >= 0
                || /[?&]id=/.test(trimmed)) {
            goDirect(trimmed)
            return
        }
        homePage.hint = ""
        var page = searchPageDef.createObject()
        currentSearchPage = page
        nav.push(page)
        page.start(trimmed)
    }

    function extractGalleryId(input) {
        var s = ("" + (input || "")).replace(/^\s+|\s+$/g, "")
        if (s.length === 0) {
            return ""
        }
        var m = /[?&]id=([A-Za-z0-9_\-]+)/.exec(s)
        if (m) {
            return m[1]
        }
        m = /board\/([A-Za-z0-9_\-]+)/.exec(s)
        if (m) {
            return m[1]
        }
        if (/^[A-Za-z0-9_\-]+$/.test(s)) {
            return s
        }
        return ""
    }

    function goDirect(input) {
        var galleryId = extractGalleryId(input)
        if (galleryId.length === 0) {
            homePage.hint = "갤러리 ID 또는 주소를 입력해 주세요"
            return
        }
        homePage.hint = ""
        openGallery(galleryId, galleryId, "G")
    }

    function openGallery(galleryId, galleryName, galleryType) {
        var page = galleryPageDef.createObject()
        currentGalleryPage = page
        nav.push(page)
        page.start(galleryId, galleryType || "G", galleryName || galleryId)
        dcClient.rememberGallery(galleryId, galleryType || "G", galleryName || galleryId)
    }

    function openArticle(galleryId, galleryName, postNo, postTitle) {
        var page = articlePageDef.createObject()
        currentArticlePage = page
        nav.push(page)
        page.start(galleryId, galleryName, postNo, postTitle)
    }

    function openWebPage(url, title, refreshKind) {
        var page = webPageDef.createObject()
        nav.push(page)
        page.start(url, title, refreshKind)
    }

    function openWritePost(galleryId, galleryName) {
        var page = writePageDef.createObject()
        currentWritePage = page
        nav.push(page)
        page.start(galleryId, galleryName)
    }

    function openImageViewer(kind, src, w, h) {
        var page = (kind === "gif" ? gifViewerDef : imageViewerDef).createObject()
        nav.push(page)
        page.show(src, w, h)
    }

    function typeLabel(t) {
        if (t === "M") {
            return "마이너"
        }
        if (t === "MI") {
            return "미니"
        }
        if (t === "PR") {
            return "인물"
        }
        return "정식"
    }

    // ================= home =================

    Page {
        id: homePage
        property string hint: ""
        property int recentCount: 0

        Container {
            background: Color.create("#121216")
            horizontalAlignment: HorizontalAlignment.Fill
            verticalAlignment: VerticalAlignment.Fill

            // header
            Container {
                background: Color.create("#3b4890")
                horizontalAlignment: HorizontalAlignment.Fill
                leftPadding: 24
                rightPadding: 24
                topPadding: 8
                bottomPadding: 8
                layout: StackLayout {
                    orientation: LayoutOrientation.LeftToRight
                }

                Label {
                    text: "DCinside"
                    textStyle.color: Color.White
                    textStyle.fontWeight: FontWeight.Bold
                    textStyle.base: SystemDefaults.TextStyles.PrimaryText
                    verticalAlignment: VerticalAlignment.Center
                    layoutProperties: StackLayoutProperties {
                        spaceQuota: 1
                    }
                }

                Label {
                    text: nav.bootPhase === 3 ? "온라인" : (nav.bootPhase === 9 ? "오프라인" : "연결중…")
                    textStyle.color: nav.bootPhase === 3 ? Color.create("#9fe8a8")
                            : (nav.bootPhase === 9 ? Color.create("#ff8f7a") : Color.create("#c8cdea"))
                    textStyle.base: SystemDefaults.TextStyles.SmallText
                    verticalAlignment: VerticalAlignment.Center
                }

                // 로그인/로그아웃 칩: 상태에 따라 라벨이 바뀐다(로그아웃=로그인 노출).
                Container {
                    verticalAlignment: VerticalAlignment.Center
                    leftMargin: 16
                    leftPadding: 14
                    rightPadding: 14
                    topPadding: 8
                    bottomPadding: 8
                    background: nav.loggedIn ? Color.create("#8a3b3b") : Color.create("#2f6bff")
                    layout: StackLayout {
                        orientation: LayoutOrientation.LeftToRight
                    }

                    gestureHandlers: [
                        TapHandler {
                            onTapped: nav.loggedIn ? nav.openLogout() : nav.openLogin()
                        }
                    ]

                    ImageView {
                        imageSource: "asset:///icons/ic_user.png"
                        preferredWidth: 26
                        preferredHeight: 26
                        verticalAlignment: VerticalAlignment.Center
                        rightMargin: 8
                    }

                    Label {
                        text: nav.loggedIn ? "로그아웃" : "로그인"
                        textStyle.color: Color.White
                        textStyle.fontWeight: FontWeight.Bold
                        textStyle.base: SystemDefaults.TextStyles.SmallText
                        verticalAlignment: VerticalAlignment.Center
                    }
                }
            }

            // search row
            Container {
                horizontalAlignment: HorizontalAlignment.Fill
                leftPadding: 24
                rightPadding: 24
                topPadding: 14
                bottomPadding: 8
                layout: StackLayout {
                    orientation: LayoutOrientation.LeftToRight
                }

                TextField {
                    id: searchField
                    hintText: "갤러리 검색 (엔터로 검색)"
                    verticalAlignment: VerticalAlignment.Center
                    layoutProperties: StackLayoutProperties {
                        spaceQuota: 1
                    }
                    input {
                        submitKey: SubmitKey.Search
                        onSubmitted: nav.doSearch(searchField.text)
                    }
                }
            }

            Container {
                horizontalAlignment: HorizontalAlignment.Fill
                leftPadding: 24
                rightPadding: 24
                // Cascades는 컨테이너 첫 자식의 topMargin을 무시하므로
                // (힌트 라벨이 평소 invisible) 간격은 패딩으로 확보한다.
                topPadding: 22

                Label {
                    text: homePage.hint
                    visible: homePage.hint.length > 0
                    bottomMargin: 16
                    textStyle.color: Color.create("#ffb43a")
                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                }

                // recent galleries
                Container {
                    horizontalAlignment: HorizontalAlignment.Fill
                    layout: StackLayout {
                        orientation: LayoutOrientation.LeftToRight
                    }

                    Label {
                        text: "최근 방문한 갤러리"
                        verticalAlignment: VerticalAlignment.Center
                        textStyle.color: Color.create("#8f8f98")
                        textStyle.fontWeight: FontWeight.Bold
                        textStyle.base: SystemDefaults.TextStyles.SubtitleText
                        layoutProperties: StackLayoutProperties {
                            spaceQuota: 1
                        }
                    }

                    Button {
                        text: "지우기"
                        visible: homePage.recentCount > 0
                        preferredWidth: 150
                        leftMargin: 16
                        verticalAlignment: VerticalAlignment.Center
                        onClicked: dcClient.clearRecentGalleries()
                    }
                }

                Label {
                    text: "아직 방문한 갤러리가 없습니다.\n갤러리를 검색하거나 실시간 베스트로 시작해 보세요."
                    visible: homePage.recentCount === 0
                    multiline: true
                    topMargin: 12
                    textStyle.color: Color.create("#5c5c66")
                    textStyle.base: SystemDefaults.TextStyles.BodyText
                }
            }

            ListView {
                id: recentList
                horizontalAlignment: HorizontalAlignment.Fill
                topMargin: 6
                layoutProperties: StackLayoutProperties {
                    spaceQuota: 1
                }
                dataModel: ArrayDataModel {
                    id: recentModel
                }
                function itemType(data, indexPath) {
                    return "recent"
                }
                listItemComponents: [
                    ListItemComponent {
                        type: "recent"
                        CustomListItem {
                            dividerVisible: false
                            highlightAppearance: HighlightAppearance.Default

                            Container {
                                horizontalAlignment: HorizontalAlignment.Fill
                                leftPadding: 24
                                rightPadding: 24
                                topPadding: 6
                                bottomPadding: 6

                                Label {
                                    text: ListItemData.name
                                    bottomMargin: 0
                                    textStyle.color: Color.create("#8fa3ff")
                                    textStyle.fontWeight: FontWeight.Bold
                                    textStyle.base: SystemDefaults.TextStyles.PrimaryText
                                }

                                Label {
                                    text: ListItemData.id
                                    topMargin: 0
                                    textStyle.color: Color.create("#6b6b74")
                                    textStyle.base: SystemDefaults.TextStyles.SmallText
                                }

                                Container {
                                    background: Color.create("#26262c")
                                    horizontalAlignment: HorizontalAlignment.Fill
                                    preferredHeight: 2
                                    topMargin: 6
                                }
                            }
                        }
                    }
                ]
                onTriggered: {
                    var item = dataModel.data(indexPath)
                    nav.openGallery(item.id, item.name, item.type)
                }
            }

            // bridge status footer
            Container {
                horizontalAlignment: HorizontalAlignment.Fill
                leftPadding: 24
                rightPadding: 24
                topPadding: 8
                bottomPadding: 10
                layout: StackLayout {
                    orientation: LayoutOrientation.LeftToRight
                }

                ActivityIndicator {
                    running: nav.bootPhase === 1 || nav.bootPhase === 2 || nav.pendingCount > 0
                    visible: running
                    preferredWidth: 60
                    preferredHeight: 60
                    verticalAlignment: VerticalAlignment.Center
                }

                Label {
                    text: nav.bridgeStatus
                    leftMargin: 10
                    verticalAlignment: VerticalAlignment.Center
                    textStyle.color: Color.create("#6b6b74")
                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                    layoutProperties: StackLayoutProperties {
                        spaceQuota: 1
                    }
                }

                Button {
                    text: "재연결"
                    color: Color.create("#4a5bc4")
                    visible: nav.bootPhase === 9
                    verticalAlignment: VerticalAlignment.Center
                    onClicked: {
                        nav.bootFallbackTried = false
                        nav.ensureBoot()
                    }
                }
            }

            // hidden crawling bridge — loads one tiny page, then only XHR
            WebView {
                id: webBridge
                preferredWidth: 320
                preferredHeight: 1
                opacity: 0.01
                // WebView는 별도 서피스로 합성돼 opacity로는 완전히 안 숨고
                // 홈 하단에 흰 줄로 비친다 → 화면 밖으로 밀어낸다
                translationY: 300
                // 트랙패드가 웹뷰에 닿으면 마우스 포인터 모드로 바뀌므로
                // 포커스/터치를 아예 받지 않게 차단 (JS 브리지 동작과는 무관)
                focusPolicy: FocusPolicy.None
                touchPropagationMode: TouchPropagationMode.None

                onLoadingChanged: {
                    if (loadRequest.status === WebLoadStatus.Succeeded) {
                        if (nav.bootPhase === 1) {
                            nav.reinjectAgent()
                        }
                    } else if (loadRequest.status === WebLoadStatus.Failed) {
                        if (nav.bootPhase === 1) {
                            nav.bootRetry()
                        }
                    }
                }

                onJavaScriptResult: {
                    nav.handleBridgeResult(result)
                }
            }
        }
    }

    attachedObjects: [
        Timer {
            id: pollTimer
            interval: 150
            repeat: true
            running: nav.bootPhase === 1 || nav.bootPhase === 2 || nav.pendingCount > 0
            onTriggered: nav.pollTick()
        },

        Connections {
            target: dcClient

            onRecentGalleriesChanged: {
                recentModel.clear()
                for (var i = 0; i < galleries.length; i++) {
                    recentModel.append(galleries[i])
                }
                homePage.recentCount = galleries.length
            }

            onImageReady: {
                if (nav.currentArticlePage !== null) {
                    nav.currentArticlePage.setImage(key, path, width, height)
                }
            }

            onGifReady: {
                if (nav.currentArticlePage !== null) {
                    nav.currentArticlePage.setGif(key, htmlPath, mediaPath, width, height)
                }
            }

            onImageFailed: {
                if (nav.currentArticlePage !== null) {
                    nav.currentArticlePage.setImageFailed(key, error)
                }
            }
        },

        // ================= fullscreen image viewer =================
        ComponentDefinition {
            id: imageViewerDef
            Page {
                id: ivPage

                function show(src, w, h) {
                    var dispW = 720
                    var dispH = 720
                    if (w > 0 && h > 0) {
                        var scale = Math.min(720 / w, 720 / h)
                        dispW = Math.max(1, Math.round(w * scale))
                        dispH = Math.max(1, Math.round(h * scale))
                    }
                    ivImage.preferredWidth = dispW
                    ivImage.preferredHeight = dispH
                    ivImage.imageSource = "file://" + src
                }

                Container {
                    background: Color.Black
                    horizontalAlignment: HorizontalAlignment.Fill
                    verticalAlignment: VerticalAlignment.Fill
                    layout: DockLayout {
                    }

                    ScrollView {
                        horizontalAlignment: HorizontalAlignment.Fill
                        verticalAlignment: VerticalAlignment.Fill
                        scrollViewProperties {
                            scrollMode: ScrollMode.Both
                            pinchToZoomEnabled: true
                            minContentScale: 1.0
                            maxContentScale: 6.0
                        }

                        Container {
                            horizontalAlignment: HorizontalAlignment.Fill
                            verticalAlignment: VerticalAlignment.Fill
                            layout: DockLayout {
                            }

                            ImageView {
                                id: ivImage
                                horizontalAlignment: HorizontalAlignment.Center
                                verticalAlignment: VerticalAlignment.Center
                                scalingMethod: ScalingMethod.AspectFit
                            }
                        }
                    }
                }
            }
        },

        // ================= fullscreen gif viewer =================
        ComponentDefinition {
            id: gifViewerDef
            Page {
                id: gvPage

                function show(src, w, h) {
                    gvView.url = "file://" + src
                }

                Container {
                    background: Color.Black
                    horizontalAlignment: HorizontalAlignment.Fill
                    verticalAlignment: VerticalAlignment.Fill

                    ScrollView {
                        horizontalAlignment: HorizontalAlignment.Fill
                        verticalAlignment: VerticalAlignment.Fill
                        scrollViewProperties {
                            scrollMode: ScrollMode.Both
                            pinchToZoomEnabled: true
                            minContentScale: 1.0
                            maxContentScale: 6.0
                        }

                        WebView {
                            id: gvView
                        }
                    }
                }
            }
        },

        // ================= swipe photo gallery =================
        ComponentDefinition {
            id: galleryViewerDef
            Page {
                id: galPage
                property string pageKind: "imageGallery"
                property variant items: []
                property int index: 0
                property variant saveList: []
                property int saveIdx: 0
                property int saveOk: 0
                property double touchStartX: 0
                property double touchStartY: 0
                property double zoomScale: 1.0
                property double pinchBase: 1.0
                property bool pinching: false
                property bool swipeArmed: false
                property double lastX: 0
                property double lastY: 0
                property double viewW: 720
                property double viewH: 720

                function open(list, start) {
                    items = list
                    index = start && start > 0 ? start : 0
                    showCurrent()
                }

                function setZoom(s) {
                    if (s < 1.0) {
                        s = 1.0
                    }
                    if (s > 6.0) {
                        s = 6.0
                    }
                    zoomScale = s
                    clampPan()
                }

                function clampPan() {
                    var lx = (zoomScale - 1.0) * viewW / 2
                    var ly = (zoomScale - 1.0) * viewH / 2
                    if (galZoom.translationX > lx) {
                        galZoom.translationX = lx
                    }
                    if (galZoom.translationX < - lx) {
                        galZoom.translationX = - lx
                    }
                    if (galZoom.translationY > ly) {
                        galZoom.translationY = ly
                    }
                    if (galZoom.translationY < - ly) {
                        galZoom.translationY = - ly
                    }
                }

                function resetZoom() {
                    zoomScale = 1.0
                    galZoom.translationX = 0
                    galZoom.translationY = 0
                }

                function showCurrent() {
                    resetZoom()
                    var it = items[index]
                    galCounter.text = (index + 1) + " / " + items.length
                    galStatus.text = ""
                    if (it.kind === "video") {
                        // 네이티브 플레이어 인라인 재생 (GIF처럼 반복).
                        // 실제 비율은 재생 시작 후 metaData로 재조정된다(초기값 16:9).
                        var pw = it.w > 0 && it.h > 0 ? it.w : 16
                        var ph = it.w > 0 && it.h > 0 ? it.h : 9
                        var sc = Math.min(viewW / pw, viewH / ph)
                        galVideo.preferredWidth = Math.floor(pw * sc)
                        galVideo.preferredHeight = Math.floor(ph * sc)
                        galPlayer.windowGroupId = dcClient.mainWindowGroupId()
                        galPlayer.windowId = galVideo.windowId
                        galPlayer.sourceUrl = "file://" + it.mediaPath
                        galVideo.visible = true
                        galImage.visible = false
                        galGif.visible = false
                        galPlayer.play()
                        return
                    }
                    galPlayer.stop()
                    galVideo.visible = false
                    if (it.kind === "gif") {
                        galGif.url = "file://" + it.viewPath
                        galGif.visible = true
                        galImage.visible = false
                    } else {
                        galImage.imageSource = "file://" + it.viewPath
                        galImage.visible = true
                        galGif.visible = false
                    }
                }

                function prev() {
                    if (index > 0) {
                        index = index - 1
                        showCurrent()
                    }
                }

                function next() {
                    if (index < items.length - 1) {
                        index = index + 1
                        showCurrent()
                    }
                }

                function saveCurrent() {
                    var saved = dcClient.saveImageToGallery(items[index].mediaPath)
                    galStatus.text = saved.length > 0 ? "저장됨 → 사진 앱" : "저장 실패"
                }

                function saveAll() {
                    saveList = items
                    saveIdx = 0
                    saveOk = 0
                    galStatus.text = "0 / " + items.length + " 저장 중…"
                    galSaveTimer.start()
                }

                function zoomCurrent() {
                    var it = items[index]
                    if (it.kind === "image") {
                        nav.openImageViewer("image", it.viewPath, it.w, it.h)
                    }
                }

                attachedObjects: [
                    MediaPlayer {
                        id: galPlayer
                        videoOutput: VideoOutput.PrimaryDisplay
                        repeatMode: RepeatMode.Track
                        onMetaDataChanged: {
                            var w = parseInt(metaData.width || 0)
                            var h = parseInt(metaData.height || 0)
                            if (w > 0 && h > 0) {
                                var scale = Math.min(galPage.viewW / w, galPage.viewH / h)
                                galVideo.preferredWidth = Math.floor(w * scale)
                                galVideo.preferredHeight = Math.floor(h * scale)
                            }
                        }
                    },
                    Timer {
                        id: galSaveTimer
                        interval: 60
                        repeat: true
                        running: false
                        onTriggered: {
                            if (galPage.saveIdx >= galPage.saveList.length) {
                                stop()
                                galStatus.text = galPage.saveOk + " / "
                                        + galPage.saveList.length + " 저장 완료 → 사진 앱"
                                return
                            }
                            var item = galPage.saveList[galPage.saveIdx]
                            var saved = dcClient.saveImageToGallery(item.mediaPath)
                            if (saved.length > 0) {
                                galPage.saveOk = galPage.saveOk + 1
                            }
                            galPage.saveIdx = galPage.saveIdx + 1
                            galStatus.text = galPage.saveOk + " / "
                                    + galPage.saveList.length + " 저장 중…"
                        }
                    }
                ]

                Container {
                    background: Color.Black
                    horizontalAlignment: HorizontalAlignment.Fill
                    verticalAlignment: VerticalAlignment.Fill
                    layout: DockLayout {
                    }

                    attachedObjects: [
                        LayoutUpdateHandler {
                            onLayoutFrameChanged: {
                                galPage.viewW = layoutFrame.width
                                galPage.viewH = layoutFrame.height
                            }
                        }
                    ]

                    gestureHandlers: [
                        PinchHandler {
                            onPinchStarted: {
                                galPage.pinching = true
                                galPage.swipeArmed = false
                                galPage.pinchBase = galPage.zoomScale
                            }
                            onPinchUpdated: {
                                galPage.setZoom(galPage.pinchBase * event.pinchRatio)
                            }
                            onPinchEnded: {
                                galPage.pinching = false
                            }
                            onPinchCancelled: {
                                galPage.pinching = false
                            }
                        },
                        DoubleTapHandler {
                            onDoubleTapped: {
                                if (galPage.zoomScale > 1.05) {
                                    galPage.resetZoom()
                                } else {
                                    galPage.setZoom(2.5)
                                }
                            }
                        }
                    ]

                    onTouch: {
                        if (event.touchType === TouchType.Down) {
                            galPage.touchStartX = event.windowX
                            galPage.touchStartY = event.windowY
                            galPage.lastX = event.windowX
                            galPage.lastY = event.windowY
                            galPage.swipeArmed = true
                        } else if (event.touchType === TouchType.Move) {
                            if (! galPage.pinching && galPage.zoomScale > 1.05) {
                                galZoom.translationX = galZoom.translationX
                                        + (event.windowX - galPage.lastX)
                                galZoom.translationY = galZoom.translationY
                                        + (event.windowY - galPage.lastY)
                                galPage.clampPan()
                            }
                            galPage.lastX = event.windowX
                            galPage.lastY = event.windowY
                        } else if (event.touchType === TouchType.Up) {
                            if (! galPage.pinching && galPage.swipeArmed
                                    && galPage.zoomScale <= 1.05) {
                                var dx = event.windowX - galPage.touchStartX
                                var dy = event.windowY - galPage.touchStartY
                                if (Math.abs(dx) > 90 && Math.abs(dx) > Math.abs(dy) * 1.4) {
                                    if (dx < 0) {
                                        galPage.next()
                                    } else {
                                        galPage.prev()
                                    }
                                }
                            }
                            galPage.swipeArmed = false
                        } else if (event.touchType === TouchType.Cancel) {
                            galPage.swipeArmed = false
                        }
                    }

                    Container {
                        id: galZoom
                        horizontalAlignment: HorizontalAlignment.Fill
                        verticalAlignment: VerticalAlignment.Fill
                        layout: DockLayout {
                        }
                        scaleX: galPage.zoomScale
                        scaleY: galPage.zoomScale

                        ImageView {
                            id: galImage
                            horizontalAlignment: HorizontalAlignment.Fill
                            verticalAlignment: VerticalAlignment.Fill
                            scalingMethod: ScalingMethod.AspectFit
                        }

                        WebView {
                            id: galGif
                            visible: false
                            touchPropagationMode: TouchPropagationMode.None
                            horizontalAlignment: HorizontalAlignment.Fill
                            verticalAlignment: VerticalAlignment.Fill
                        }

                        // mp4 움짤 인라인 재생 서피스 (뷰어는 한 번에 하나만 재생).
                        // Fill이면 화면(720x720)에 강제 스트레치돼 비율이 깨지므로
                        // Center + 메타데이터 기반 aspect-fit 크기를 쓴다.
                        ForeignWindowControl {
                            id: galVideo
                            windowId: "dcGalVideo"
                            visible: false
                            updatedProperties: WindowProperty.Size
                                    | WindowProperty.Position
                                    | WindowProperty.Visible
                            horizontalAlignment: HorizontalAlignment.Center
                            verticalAlignment: VerticalAlignment.Center
                        }
                    }

                    // 좌우 이동 화살표
                    Container {
                        horizontalAlignment: HorizontalAlignment.Left
                        verticalAlignment: VerticalAlignment.Center
                        background: Color.create("#66000000")
                        leftPadding: 14
                        rightPadding: 14
                        topPadding: 20
                        bottomPadding: 20
                        visible: galPage.index > 0
                        gestureHandlers: [
                            TapHandler { onTapped: galPage.prev() }
                        ]
                        Label {
                            text: "‹"
                            textStyle.color: Color.White
                            textStyle.base: SystemDefaults.TextStyles.TitleText
                        }
                    }

                    Container {
                        horizontalAlignment: HorizontalAlignment.Right
                        verticalAlignment: VerticalAlignment.Center
                        background: Color.create("#66000000")
                        leftPadding: 14
                        rightPadding: 14
                        topPadding: 20
                        bottomPadding: 20
                        visible: galPage.index < galPage.items.length - 1
                        gestureHandlers: [
                            TapHandler { onTapped: galPage.next() }
                        ]
                        Label {
                            text: "›"
                            textStyle.color: Color.White
                            textStyle.base: SystemDefaults.TextStyles.TitleText
                        }
                    }

                    // 상단 오버레이: 카운터 + 저장 컨트롤
                    Container {
                        horizontalAlignment: HorizontalAlignment.Fill
                        verticalAlignment: VerticalAlignment.Top
                        background: Color.create("#99000000")
                        leftPadding: 16
                        rightPadding: 16
                        topPadding: 12
                        bottomPadding: 12

                        Container {
                            horizontalAlignment: HorizontalAlignment.Fill
                            layout: StackLayout {
                                orientation: LayoutOrientation.LeftToRight
                            }

                            Label {
                                id: galCounter
                                verticalAlignment: VerticalAlignment.Center
                                textStyle.color: Color.White
                                textStyle.fontWeight: FontWeight.Bold
                                layoutProperties: StackLayoutProperties {
                                    spaceQuota: 1
                                }
                            }

                            Button {
                                text: "저장"
                                color: Color.create("#4a5bc4")
                                preferredWidth: 150
                                onClicked: galPage.saveCurrent()
                            }

                            Button {
                                text: "전체저장"
                                color: Color.create("#4a5bc4")
                                preferredWidth: 190
                                leftMargin: 8
                                onClicked: galPage.saveAll()
                            }

                            Button {
                                text: "확대"
                                preferredWidth: 150
                                leftMargin: 8
                                visible: galPage.items.length > 0
                                        && galPage.items[galPage.index].kind === "image"
                                onClicked: galPage.zoomCurrent()
                            }
                        }

                        Label {
                            id: galStatus
                            visible: text.length > 0
                            topMargin: 6
                            textStyle.color: Color.create("#9fe8a8")
                            textStyle.base: SystemDefaults.TextStyles.SubtitleText
                        }
                    }
                }
            }
        },

        // ================= in-app web page (글쓰기/댓글/삭제) =================
        // dcinside 글쓰기·댓글은 캡차와 난독화된 검증 코드가 페이지 JS로
        // 계산되므로, 실제 모바일 페이지를 그대로 띄우는 것이 안전하다.
        ComponentDefinition {
            id: webPageDef
            Page {
                id: wPage
                property string pageKind: "web"
                property string refreshKind: ""
                property string pageTitle: ""
                property bool wLoading: true

                function start(url, title, kind) {
                    pageTitle = title
                    refreshKind = kind
                    wView.settings.userAgent = nav.mobileUserAgent
                    wView.url = url
                }

                // 로그인 실패 시 로그인 페이지로 되돌린다(웹뷰는 그대로 유지).
                // 진행 중이던 메인 페이지 로드는 즉시 중단하고 이동한다.
                function retryLogin() {
                    refreshKind = "login"
                    wLoading = true
                    if (wView.stop) {
                        wView.stop()
                    }
                    wView.url = "https://m.dcinside.com/auth/login"
                }

                Container {
                    background: Color.create("#121216")
                    horizontalAlignment: HorizontalAlignment.Fill
                    verticalAlignment: VerticalAlignment.Fill
                    layout: DockLayout {
                    }

                    Container {
                        horizontalAlignment: HorizontalAlignment.Fill
                        verticalAlignment: VerticalAlignment.Fill

                        Container {
                            background: Color.create("#3b4890")
                            horizontalAlignment: HorizontalAlignment.Fill
                            leftPadding: 24
                            rightPadding: 24
                            topPadding: 14
                            bottomPadding: 14

                            Label {
                                text: wPage.pageTitle
                                textStyle.color: Color.White
                                textStyle.fontWeight: FontWeight.Bold
                                textStyle.base: SystemDefaults.TextStyles.SubtitleText
                            }
                        }

                        // WebView는 ScrollView로 감싸야 내용 스크롤이 가능하다
                        ScrollView {
                            horizontalAlignment: HorizontalAlignment.Fill
                            layoutProperties: StackLayoutProperties {
                                spaceQuota: 1
                            }
                            scrollViewProperties {
                                scrollMode: ScrollMode.Both
                                pinchToZoomEnabled: true
                            }

                            WebView {
                                id: wView

                                onLoadingChanged: {
                                    if (loadRequest.status === WebLoadStatus.Succeeded
                                            || loadRequest.status === WebLoadStatus.Failed) {
                                        wPage.wLoading = false
                                    } else {
                                        wPage.wLoading = true
                                    }

                                    // 로그인/로그아웃 흐름 자동 종료.
                                    // 메인 페이지 로드 "시작(Started)" 시점부터 처리해서 무거운 홈이
                                    // 다 그려질 때까지 기다리지 않는다(실패 후 복귀가 느리던 문제).
                                    if ((loadRequest.status === WebLoadStatus.Started
                                            || loadRequest.status === WebLoadStatus.Succeeded)
                                            && (wPage.refreshKind === "login" || wPage.refreshKind === "logout")) {
                                        // 로그인 페이지 URL은 msign.dcinside.com/login?r_url=https://m.dcinside.com
                                        // 처럼 쿼리스트링에 m.dcinside.com 을 품고 있다. 단순 substring 검사는
                                        // 여기에 오탐해 로그인 화면이 뜨자마자 닫혔다. 반드시 URL의 호스트가
                                        // m.dcinside.com 일 때만(시작 앵커) 로그인 성공/로그아웃 완료로 본다.
                                        var u = (loadRequest.url + "").split("#")[0]
                                        var onMain = /^https?:\/\/m\.dcinside\.com(\/|\?|$)/.test(u)
                                        var path = u.replace(/^https?:\/\/m\.dcinside\.com/, "")
                                        var onAuth = (path.indexOf("/auth/") === 0)
                                        if (onMain && !onAuth) {
                                            if (wPage.refreshKind === "logout") {
                                                // 로그아웃은 실패 개념이 없다 → 바로 닫고 상태 갱신
                                                wPage.refreshKind = "done"
                                                nav.loggedIn = false
                                                nav.pop()
                                                nav.requestLoginStatus(1200)
                                            } else if (nav.pendingLoginPage !== wPage) {
                                                // 로그인은 성공/실패 둘 다 메인으로 오므로 URL로 구분 불가.
                                                // 브리지로 실제 로그인 여부를 확인해 성공이면 닫고 실패면 로그인
                                                // 페이지로 되돌린다. (가드: Started/Succeeded 중복 시작 방지)
                                                nav.beginLoginVerify(wPage)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Container {
                        horizontalAlignment: HorizontalAlignment.Center
                        verticalAlignment: VerticalAlignment.Center
                        visible: wPage.wLoading

                        ActivityIndicator {
                            running: wPage.wLoading
                            preferredWidth: 140
                            preferredHeight: 140
                            horizontalAlignment: HorizontalAlignment.Center
                        }

                        Label {
                            text: "페이지 불러오는 중…"
                            horizontalAlignment: HorizontalAlignment.Center
                            textStyle.color: Color.create("#8f8f98")
                        }
                    }
                }
            }
        },

        // ================= 네이티브 게시글 작성 =================
        ComponentDefinition {
            id: writePageDef
            Page {
                id: wpPage
                property string pageKind: "writePost"
                property string galleryId: ""
                property string galleryName: ""
                property bool busy: false
                property int expectSeq: -1
                property bool captchaVisible: false
                property string captchaRan: ""
                property string captchaUrl: ""

                function start(id, name) {
                    galleryId = id
                    galleryName = name
                    wpNick.text = dcClient.lastCommentNick()
                    wpPw.text = dcClient.lastCommentPw()
                }

                function submit() {
                    if (busy) {
                        return
                    }
                    var subject = wpTitle.text.replace(/^\s+|\s+$/g, "")
                    var memo = wpBody.text
                    var nick = wpNick.text.replace(/^\s+|\s+$/g, "")
                    var pw = wpPw.text
                    if (subject.length === 0) {
                        wpStatus.text = "제목을 입력해 주세요"
                        return
                    }
                    if (memo.replace(/^\s+|\s+$/g, "").length === 0) {
                        wpStatus.text = "내용을 입력해 주세요 (사진은 아래 웹 글쓰기 버튼)"
                        return
                    }
                    if (nick.length === 0) {
                        wpStatus.text = "닉네임을 입력해 주세요"
                        return
                    }
                    if (pw.length < 2) {
                        wpStatus.text = "비밀번호를 2자리 이상 입력해 주세요"
                        return
                    }
                    busy = true
                    wpStatus.text = "등록 중…"
                    dcClient.saveCommentNick(nick)
                    dcClient.saveCommentPw(pw)
                    expectSeq = nav.requestWritePost({
                        id: galleryId, subject: subject, memo: memo,
                        nick: nick, pw: pw,
                        captchaCode: captchaVisible ? wpCaptcha.text : "",
                        ranCode: captchaVisible ? captchaRan : ""
                    })
                }

                function onWriteProgress(msg) {
                    wpStatus.text = msg.message || "처리 중…"
                }

                function onWriteResult(msg) {
                    if (msg.req && msg.req.seq !== expectSeq) {
                        return
                    }
                    busy = false
                    if (msg.ok) {
                        wpStatus.text = "등록 완료"
                        if (nav.currentGalleryPage !== null) {
                            nav.currentGalleryPage.reload()
                        }
                        nav.pop()
                        return
                    }
                    if (msg.captcha) {
                        captchaVisible = true
                        captchaRan = msg.ranCode
                        captchaUrl = msg.captchaUrl
                        wpCaptchaImg.html = "<html><body style=\"margin:0;background:#fff\">"
                                + "<img src=\"" + msg.captchaUrl + "\" style=\"height:60px\"/></body></html>"
                        wpStatus.text = "코드를 입력해 주세요"
                        return
                    }
                    wpStatus.text = msg.message || "등록 실패"
                }

                function reloadCaptcha() {
                    if (captchaUrl.length === 0) {
                        return
                    }
                    wpCaptcha.text = ""
                    wpCaptchaImg.html = "<html><body style=\"margin:0;background:#fff\">"
                            + "<img src=\"" + captchaUrl + "&v=" + (new Date()).getTime()
                            + "\" style=\"height:60px\"/></body></html>"
                }

                titleBar: TitleBar {
                    title: "글쓰기"
                    dismissAction: ActionItem {
                        title: "닫기"
                        onTriggered: nav.pop()
                    }
                    acceptAction: ActionItem {
                        title: "등록"
                        enabled: ! wpPage.busy
                        onTriggered: wpPage.submit()
                    }
                }

                ScrollView {
                    horizontalAlignment: HorizontalAlignment.Fill
                    verticalAlignment: VerticalAlignment.Fill
                    scrollViewProperties.scrollMode: ScrollMode.Vertical

                    Container {
                        background: Color.create("#121216")
                        horizontalAlignment: HorizontalAlignment.Fill
                        leftPadding: 24
                        rightPadding: 24
                        topPadding: 16
                        bottomPadding: 40

                        Label {
                            text: wpPage.galleryName + " 갤러리에 글쓰기"
                            textStyle.color: Color.create("#8f8f98")
                            textStyle.base: SystemDefaults.TextStyles.SmallText
                        }

                        Container {
                            horizontalAlignment: HorizontalAlignment.Fill
                            topMargin: 10
                            layout: StackLayout {
                                orientation: LayoutOrientation.LeftToRight
                            }

                            TextField {
                                id: wpNick
                                hintText: "닉네임"
                                maximumLength: 10
                                layoutProperties: StackLayoutProperties {
                                    spaceQuota: 1
                                }
                            }

                            TextField {
                                id: wpPw
                                hintText: "비밀번호"
                                maximumLength: 20
                                inputMode: TextFieldInputMode.Password
                                leftMargin: 12
                                layoutProperties: StackLayoutProperties {
                                    spaceQuota: 1
                                }
                            }
                        }

                        TextField {
                            id: wpTitle
                            hintText: "제목"
                            topMargin: 12
                            maximumLength: 100
                            horizontalAlignment: HorizontalAlignment.Fill
                        }

                        TextArea {
                            id: wpBody
                            hintText: "내용을 입력해 주세요"
                            topMargin: 12
                            preferredHeight: 520
                            horizontalAlignment: HorizontalAlignment.Fill
                        }

                        Label {
                            text: "※ 사진 첨부는 dcinside 서버 제약으로 네이티브에선 불가능합니다 (텍스트 글만)."
                            topMargin: 10
                            multiline: true
                            textStyle.color: Color.create("#6b6b74")
                            textStyle.base: SystemDefaults.TextStyles.SmallText
                        }

                        // captcha (코드 갤러리에서만)
                        Container {
                            horizontalAlignment: HorizontalAlignment.Fill
                            visible: wpPage.captchaVisible
                            topMargin: 14
                            layout: StackLayout {
                                orientation: LayoutOrientation.LeftToRight
                            }

                            WebView {
                                id: wpCaptchaImg
                                preferredWidth: 200
                                preferredHeight: 70
                                verticalAlignment: VerticalAlignment.Center
                            }

                            ImageButton {
                                defaultImageSource: "asset:///icons/ic_refresh.png"
                                pressedImageSource: "asset:///icons/ic_refresh.png"
                                preferredWidth: 64
                                preferredHeight: 64
                                leftMargin: 6
                                verticalAlignment: VerticalAlignment.Center
                                onClicked: wpPage.reloadCaptcha()
                            }

                            TextField {
                                id: wpCaptcha
                                hintText: "코드 입력"
                                leftMargin: 8
                                verticalAlignment: VerticalAlignment.Center
                                layoutProperties: StackLayoutProperties {
                                    spaceQuota: 1
                                }
                            }
                        }

                        Label {
                            id: wpStatus
                            visible: text.length > 0
                            multiline: true
                            topMargin: 14
                            textStyle.color: Color.create("#ffb43a")
                            textStyle.base: SystemDefaults.TextStyles.SubtitleText
                        }

                        Button {
                            text: wpPage.busy ? "등록 중…" : "등록"
                            color: Color.create("#4a5bc4")
                            enabled: ! wpPage.busy
                            horizontalAlignment: HorizontalAlignment.Fill
                            topMargin: 16
                            onClicked: wpPage.submit()
                        }
                    }
                }
            }
        },

        // ================= search page =================
        ComponentDefinition {
            id: searchPageDef
            Page {
                id: sPage
                property string keyword: ""
                property bool loading: true
                property int expectSeq: -1
                property string errorText: ""
                property int resultCount: 0

                function start(k) {
                    keyword = k
                    loading = true
                    errorText = ""
                    expectSeq = nav.requestSearch(k)
                }

                function onSearchResult(msg) {
                    if (msg.req && msg.req.seq !== expectSeq) {
                        return
                    }
                    loading = false
                    searchModel.clear()
                    var items = msg.items || []
                    for (var i = 0; i < items.length; i++) {
                        var item = items[i]
                        var sub = item.id + " · " + nav.typeLabel(item.type)
                        if (item.rank && item.rank !== "0") {
                            sub += " · 순위 " + item.rank
                        }
                        searchModel.append({
                            id: item.id,
                            name: item.name,
                            type: item.type,
                            sub: sub
                        })
                    }
                    resultCount = items.length
                    if (items.length === 0) {
                        errorText = "검색 결과가 없습니다"
                    }
                }

                function onSearchError(message) {
                    if (! loading) {
                        return
                    }
                    loading = false
                    errorText = message
                }

                Container {
                    background: Color.create("#121216")
                    horizontalAlignment: HorizontalAlignment.Fill
                    verticalAlignment: VerticalAlignment.Fill
                    layout: DockLayout {
                    }

                    Container {
                        horizontalAlignment: HorizontalAlignment.Fill
                        verticalAlignment: VerticalAlignment.Fill

                        Container {
                            background: Color.create("#3b4890")
                            horizontalAlignment: HorizontalAlignment.Fill
                            leftPadding: 24
                            rightPadding: 24
                            topPadding: 8
                            bottomPadding: 8

                            Label {
                                text: "갤러리 검색: " + sPage.keyword
                                textStyle.color: Color.White
                                textStyle.fontWeight: FontWeight.Bold
                                textStyle.base: SystemDefaults.TextStyles.PrimaryText
                            }
                        }

                        Container {
                            horizontalAlignment: HorizontalAlignment.Fill
                            leftPadding: 24
                            rightPadding: 24

                            Label {
                                text: sPage.errorText
                                visible: sPage.errorText.length > 0 && ! sPage.loading
                                multiline: true
                                topMargin: 20
                                textStyle.color: Color.create("#8f8f98")
                                textStyle.base: SystemDefaults.TextStyles.BodyText
                            }
                        }

                        ListView {
                            horizontalAlignment: HorizontalAlignment.Fill
                            layoutProperties: StackLayoutProperties {
                                spaceQuota: 1
                            }
                            dataModel: ArrayDataModel {
                                id: searchModel
                            }
                            function itemType(data, indexPath) {
                                return "gallery"
                            }
                            listItemComponents: [
                                ListItemComponent {
                                    type: "gallery"
                                    CustomListItem {
                                        dividerVisible: false
                                        highlightAppearance: HighlightAppearance.Default

                                        Container {
                                            horizontalAlignment: HorizontalAlignment.Fill
                                            leftPadding: 24
                                            rightPadding: 24
                                            topPadding: 6
                                            bottomPadding: 6

                                            Label {
                                                text: ListItemData.name
                                                bottomMargin: 0
                                                textStyle.color: Color.create("#f2f2f4")
                                                textStyle.fontWeight: FontWeight.Bold
                                                textStyle.base: SystemDefaults.TextStyles.PrimaryText
                                            }

                                            Label {
                                                text: ListItemData.sub
                                                topMargin: 0
                                                textStyle.color: Color.create("#6b6b74")
                                                textStyle.base: SystemDefaults.TextStyles.SmallText
                                            }

                                            Container {
                                                background: Color.create("#26262c")
                                                horizontalAlignment: HorizontalAlignment.Fill
                                                preferredHeight: 2
                                                topMargin: 6
                                            }
                                        }
                                    }
                                }
                            ]
                            onTriggered: {
                                var item = dataModel.data(indexPath)
                                nav.openGallery(item.id, item.name, item.type)
                            }
                        }
                    }

                    Container {
                        horizontalAlignment: HorizontalAlignment.Center
                        verticalAlignment: VerticalAlignment.Center
                        visible: sPage.loading

                        ActivityIndicator {
                            running: sPage.loading
                            preferredWidth: 140
                            preferredHeight: 140
                            horizontalAlignment: HorizontalAlignment.Center
                        }

                        Label {
                            text: "검색 중…"
                            horizontalAlignment: HorizontalAlignment.Center
                            textStyle.color: Color.create("#8f8f98")
                        }
                    }
                }
            }
        },

        // ================= gallery page =================
        ComponentDefinition {
            id: galleryPageDef
            Page {
                id: gPage
                property string galleryId: ""
                property string galleryType: "G"
                property string galleryName: ""
                property int pageNo: 1
                property bool recommendMode: false
                property bool loadingInitial: true
                property bool loadingMore: false
                property bool hasMore: true
                property int postCount: 0
                property int expectSeq: -1
                property string errorText: ""
                property bool pullArmed: false
                property bool listAtTop: true

                function start(id, type, name) {
                    galleryId = id
                    galleryType = type
                    galleryName = name
                    applyModeAction()
                    reload()
                }

                function reload() {
                    gPostModel.clear()
                    postCount = 0
                    pageNo = 1
                    hasMore = true
                    loadingMore = false
                    loadingInitial = true
                    errorText = ""
                    expectSeq = nav.requestList(galleryId, 1, recommendMode, false)
                }

                function requestNextPage() {
                    if (loadingInitial || loadingMore || ! hasMore || postCount === 0) {
                        return
                    }
                    loadingMore = true
                    expectSeq = nav.requestList(galleryId, pageNo + 1, recommendMode, true)
                }

                function onListResult(msg) {
                    if (msg.req && msg.req.seq !== expectSeq) {
                        return
                    }
                    var posts = msg.posts || []
                    var append = msg.req && msg.req.append === 1
                    if (append) {
                        loadingMore = false
                        if (posts.length === 0) {
                            hasMore = false
                        } else {
                            pageNo = msg.req.page
                            appendRows(posts)
                        }
                    } else {
                        loadingInitial = false
                        appendRows(posts)
                        if (posts.length === 0) {
                            hasMore = false
                            errorText = recommendMode
                                    ? "개념글이 없습니다"
                                    : "글이 없거나 갤러리 ID가 잘못되었습니다"
                        }
                    }
                }

                function onListError(msg) {
                    if (loadingInitial) {
                        loadingInitial = false
                        errorText = msg.message || "불러오기 실패"
                    }
                    loadingMore = false
                }

                function appendRows(posts) {
                    for (var i = 0; i < posts.length; i++) {
                        var p = posts[i]
                        var metaParts = []
                        if (p.writer) {
                            metaParts.push(p.writer)
                        }
                        if (p.date) {
                            metaParts.push(p.date)
                        }
                        if (p.views !== "") {
                            metaParts.push("조회 " + p.views)
                        }
                        if (p.recommend !== "") {
                            metaParts.push("추천 " + p.recommend)
                        }
                        gPostModel.append({
                            no: p.no,
                            title: p.title,
                            read: dcClient.isPostRead(galleryId, p.no),
                            hasImage: p.hasImage === 1,
                            recomm: p.recomm === 1,
                            nickIcon: p.nickType === "g" ? "◆" : (p.nickType === "h" ? "◇" : ""),
                            commentBadge: (p.comments && p.comments !== "0") ? p.comments : "",
                            meta: metaParts.join(" · ")
                        })
                        postCount = postCount + 1
                    }
                }

                // ActionItem은 visible/동적 imageSource가 액션바에서 안 먹히므로,
                // 모드별 정적 아이콘 버튼을 addAction/removeAction으로 교체한다.
                attachedObjects: [
                    ActionItem {
                        id: bestAction
                        title: "개념글"
                        imageSource: "asset:///icons/ic_star.png"
                        onTriggered: {
                            gPage.recommendMode = true
                            gPage.applyModeAction()
                            gPage.reload()
                        }
                    },
                    ActionItem {
                        id: allAction
                        title: "전체글"
                        imageSource: "asset:///icons/ic_list.png"
                        onTriggered: {
                            gPage.recommendMode = false
                            gPage.applyModeAction()
                            gPage.reload()
                        }
                    }
                ]

                function applyModeAction() {
                    gPage.removeAction(bestAction)
                    gPage.removeAction(allAction)
                    gPage.addAction(recommendMode ? allAction : bestAction,
                            ActionBarPlacement.OnBar)
                }

                actions: [
                    ActionItem {
                        title: "글쓰기"
                        imageSource: "asset:///icons/ic_write.png"
                        ActionBar.placement: ActionBarPlacement.OnBar
                        onTriggered: nav.openWritePost(gPage.galleryId, gPage.galleryName)
                    }
                ]

                Container {
                    background: Color.create("#121216")
                    horizontalAlignment: HorizontalAlignment.Fill
                    verticalAlignment: VerticalAlignment.Fill
                    layout: DockLayout {
                    }

                    Container {
                        horizontalAlignment: HorizontalAlignment.Fill
                        verticalAlignment: VerticalAlignment.Fill

                        Container {
                            background: Color.create("#3b4890")
                            horizontalAlignment: HorizontalAlignment.Fill
                            leftPadding: 24
                            rightPadding: 24
                            topPadding: 8
                            bottomPadding: 8
                            layout: StackLayout {
                                orientation: LayoutOrientation.LeftToRight
                            }

                            Label {
                                text: gPage.galleryName
                                textStyle.color: Color.White
                                textStyle.fontWeight: FontWeight.Bold
                                textStyle.base: SystemDefaults.TextStyles.PrimaryText
                                verticalAlignment: VerticalAlignment.Center
                                layoutProperties: StackLayoutProperties {
                                    spaceQuota: 1
                                }
                            }

                            Label {
                                text: (gPage.recommendMode ? "개념글 · " : "") + gPage.pageNo + "p"
                                textStyle.color: Color.create("#c8cdea")
                                textStyle.base: SystemDefaults.TextStyles.SmallText
                                verticalAlignment: VerticalAlignment.Center
                            }
                        }

                        Container {
                            horizontalAlignment: HorizontalAlignment.Fill
                            leftPadding: 24
                            rightPadding: 24

                            Label {
                                text: gPage.errorText
                                visible: gPage.errorText.length > 0
                                multiline: true
                                topMargin: 20
                                textStyle.color: Color.create("#8f8f98")
                                textStyle.base: SystemDefaults.TextStyles.BodyText
                            }
                        }

                        ListView {
                            id: gPostList
                            horizontalAlignment: HorizontalAlignment.Fill
                            layoutProperties: StackLayoutProperties {
                                spaceQuota: 1
                            }
                            dataModel: ArrayDataModel {
                                id: gPostModel
                            }
                            // pull-to-refresh: the leading visual is only revealed by
                            // overscroll; snap threshold 2.0 makes it always snap shut.
                            leadingVisualSnapThreshold: 2.0
                            leadingVisual: Container {
                                horizontalAlignment: HorizontalAlignment.Fill
                                topPadding: 30
                                bottomPadding: 30

                                Label {
                                    text: gPage.pullArmed ? "놓으면 새로고침" : "↓ 당겨서 새로고침"
                                    horizontalAlignment: HorizontalAlignment.Center
                                    textStyle.color: Color.create("#8fa3ff")
                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                }

                                attachedObjects: [
                                    LayoutUpdateHandler {
                                        onLayoutFrameChanged: {
                                            if (gPage.loadingInitial || ! gScrollState.scrolling) {
                                                return
                                            }
                                            if (layoutFrame.y >= -8 && gPage.listAtTop) {
                                                gPage.pullArmed = true
                                            } else if (layoutFrame.y < -40) {
                                                gPage.pullArmed = false
                                            }
                                        }
                                    }
                                ]
                            }
                            function itemType(data, indexPath) {
                                return "post"
                            }
                            listItemComponents: [
                                ListItemComponent {
                                    type: "post"
                                    CustomListItem {
                                        dividerVisible: false
                                        highlightAppearance: HighlightAppearance.Default

                                        Container {
                                            horizontalAlignment: HorizontalAlignment.Fill
                                            leftPadding: 24
                                            rightPadding: 24
                                            topPadding: 6
                                            bottomPadding: 6

                                            Container {
                                                horizontalAlignment: HorizontalAlignment.Fill
                                                layout: StackLayout {
                                                    orientation: LayoutOrientation.LeftToRight
                                                }

                                                Label {
                                                    text: "■"
                                                    // 개념글: 진한파랑(사진)/연한파랑(글).
                                                    // 전체글: 노랑(사진)만.
                                                    visible: ListItemData.recomm || ListItemData.hasImage
                                                    textStyle.color: ListItemData.recomm
                                                            ? (ListItemData.hasImage
                                                                    ? Color.create("#2f6bff")
                                                                    : Color.create("#9db4e8"))
                                                            : Color.create("#ffb43a")
                                                    textStyle.base: SystemDefaults.TextStyles.SmallText
                                                }

                                                Label {
                                                    text: ListItemData.title
                                                    multiline: true
                                                    leftMargin: 10
                                                    bottomMargin: 0
                                                    // 이미 본 글은 웹사이트처럼 보라색
                                                    textStyle.color: ListItemData.read
                                                            ? Color.create("#a071d8")
                                                            : Color.create("#f2f2f4")
                                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                                    layoutProperties: StackLayoutProperties {
                                                        spaceQuota: 1
                                                    }
                                                }

                                                Label {
                                                    text: ListItemData.commentBadge
                                                    visible: ListItemData.commentBadge.length > 0
                                                    leftMargin: 14
                                                    verticalAlignment: VerticalAlignment.Center
                                                    textStyle.color: Color.create("#ff6b4a")
                                                    textStyle.fontWeight: FontWeight.Bold
                                                    textStyle.base: SystemDefaults.TextStyles.SmallText
                                                }
                                            }

                                            Container {
                                                horizontalAlignment: HorizontalAlignment.Fill
                                                topMargin: 0
                                                layout: StackLayout {
                                                    orientation: LayoutOrientation.LeftToRight
                                                }

                                                Label {
                                                    text: ListItemData.nickIcon
                                                    visible: ListItemData.nickIcon.length > 0
                                                    topMargin: 0
                                                    textStyle.color: Color.create("#8fa3ff")
                                                    textStyle.base: SystemDefaults.TextStyles.SmallText
                                                }

                                                Label {
                                                    text: ListItemData.meta
                                                    leftMargin: 8
                                                    topMargin: 0
                                                    textStyle.color: Color.create("#6b6b74")
                                                    textStyle.base: SystemDefaults.TextStyles.SmallText
                                                    layoutProperties: StackLayoutProperties {
                                                        spaceQuota: 1
                                                    }
                                                }
                                            }

                                            Container {
                                                background: Color.create("#26262c")
                                                horizontalAlignment: HorizontalAlignment.Fill
                                                preferredHeight: 2
                                                topMargin: 6
                                            }
                                        }
                                    }
                                }
                            ]
                            attachedObjects: [
                                ListScrollStateHandler {
                                    id: gScrollState
                                    onAtEndChanged: {
                                        if (atEnd) {
                                            gPage.requestNextPage()
                                        }
                                    }
                                    onAtBeginningChanged: {
                                        gPage.listAtTop = atBeginning
                                    }
                                    onScrollingChanged: {
                                        if (! scrolling && gPage.pullArmed) {
                                            gPage.pullArmed = false
                                            gPage.reload()
                                        }
                                    }
                                }
                            ]
                            onTriggered: {
                                var item = dataModel.data(indexPath)
                                // 본 글 표시(보라색) — 기록 후 해당 행만 갱신.
                                // ArrayDataModel엔 updateItem이 없다(GroupDataModel 전용)
                                // → replace(정수 인덱스, 값)를 써야 한다.
                                if (! item.read) {
                                    dcClient.markPostRead(gPage.galleryId, item.no)
                                    item.read = true
                                    gPostModel.replace(indexPath[0], item)
                                }
                                nav.openArticle(gPage.galleryId, gPage.galleryName, item.no, item.title)
                            }
                        }

                        Label {
                            text: gPage.loadingMore ? (gPage.pageNo + 1) + "페이지 불러오는 중…"
                                                    : (gPage.hasMore ? "" : "마지막 페이지입니다")
                            visible: gPage.loadingMore || ! gPage.hasMore
                            horizontalAlignment: HorizontalAlignment.Center
                            topMargin: 6
                            bottomMargin: 8
                            textStyle.color: Color.create("#6b6b74")
                            textStyle.base: SystemDefaults.TextStyles.SubtitleText
                        }
                    }

                    Container {
                        horizontalAlignment: HorizontalAlignment.Center
                        verticalAlignment: VerticalAlignment.Center
                        visible: gPage.loadingInitial

                        ActivityIndicator {
                            running: gPage.loadingInitial
                            preferredWidth: 140
                            preferredHeight: 140
                            horizontalAlignment: HorizontalAlignment.Center
                        }

                        Label {
                            text: "글 목록 불러오는 중…"
                            horizontalAlignment: HorizontalAlignment.Center
                            textStyle.color: Color.create("#8f8f98")
                        }
                    }
                }
            }
        },

        // ================= article page =================
        ComponentDefinition {
            id: articlePageDef
            Page {
                id: aPage
                property string galleryId: ""
                property string galleryName: ""
                property string postNo: ""
                property bool loading: true
                property int expectSeq: -1
                property string errorText: ""
                property bool pullArmed: false
                property bool composerBusy: false
                property int composerExpect: -1
                property bool captchaVisible: false
                property string captchaRan: ""
                property string captchaUrl: ""
                property string lastNick: ""
                property string lastPw: ""
                property bool delBusy: false
                property int gifDcconCount: 0
                property string delTargetNo: ""
                property bool postDelBusy: false
                property int recCount: 0
                property int nonRecCount: 0
                property bool recBusy: false
                property bool recCaptchaVisible: false
                property string recCaptchaUrl: ""
                property string recCaptchaRan: ""
                property bool recPendingDown: false
                property variant saveAllList: []
                property int saveAllIndex: 0
                property int saveAllOk: 0

                function start(id, name, no, title) {
                    galleryId = id
                    galleryName = name
                    postNo = no
                    aTitle.text = title || ""
                    reload()
                }

                function reload() {
                    loading = true
                    errorText = ""
                    aBodyBox.removeAll()
                    aCommentBox.removeAll()
                    gifDcconCount = 0
                    aMeta.text = ""
                    aStats.text = ""
                    recCaptchaVisible = false
                    recStatus.text = ""
                    aCommentHeader.text = "댓글"
                    expectSeq = nav.requestArticle(galleryId, postNo)
                }

                function doRecommend(down) {
                    if (recBusy) {
                        return
                    }
                    recBusy = true
                    recPendingDown = down
                    recStatus.text = down ? "비추천 중…" : "추천 중…"
                    nav.requestRecommend(galleryId, postNo, down ? "down" : "up",
                            recCaptchaVisible ? recCaptcha.text : "",
                            recCaptchaVisible ? recCaptchaRan : "")
                }

                function onRecommendResult(msg) {
                    recBusy = false
                    if (msg.ok) {
                        recCaptchaVisible = false
                        recCaptcha.text = ""
                        if (msg.down) {
                            nonRecCount = nonRecCount + 1
                            recStatus.text = "비추천 완료"
                        } else {
                            recCount = recCount + 1
                            recStatus.text = "추천 완료"
                        }
                        return
                    }
                    if (msg.captcha) {
                        recCaptchaVisible = true
                        recCaptchaRan = msg.ranCode
                        recCaptchaUrl = msg.captchaUrl
                        recCaptchaImg.html = "<html><body style=\"margin:0;background:#fff\">"
                                + "<img src=\"" + msg.captchaUrl + "\" style=\"height:60px\"/></body></html>"
                        recStatus.text = (msg.down ? "비추천" : "추천") + " 코드를 입력해 주세요"
                        return
                    }
                    recStatus.text = msg.message || "실패"
                }

                function onArticleResult(msg) {
                    if (msg.req && msg.req.seq !== expectSeq) {
                        return
                    }
                    loading = false
                    var article = msg.article || {}
                    if (article.title && article.title.length > 0) {
                        aTitle.text = article.title
                    } else if (aTitle.text.length === 0) {
                        aTitle.text = "(제목 없음)"
                    }
                    var metaParts = []
                    if (article.writer) {
                        metaParts.push(article.writer)
                    }
                    if (article.date) {
                        metaParts.push(article.date)
                    }
                    aMeta.text = metaParts.join(" · ")
                    aStats.text = article.views ? ("조회 " + article.views) : ""
                    recCount = parseInt(article.recommend || "0") || 0
                    nonRecCount = parseInt(article.nonrecommend || "0") || 0

                    var segments = article.segments || []
                    for (var i = 0; i < segments.length; i++) {
                        var seg = segments[i]
                        if (seg.kind === "text") {
                            var lab = aTextSegDef.createObject()
                            lab.text = seg.value
                            aBodyBox.add(lab)
                        } else if (seg.kind === "image") {
                            var box = aImageSegDef.createObject()
                            box.imgKey = seg.key
                            aBodyBox.add(box)
                        } else if (seg.kind === "video") {
                            var vbtn = aVideoSegDef.createObject()
                            vbtn.videoUrl = seg.url
                            aBodyBox.add(vbtn)
                        }
                    }
                    if (segments.length === 0) {
                        var empty = aTextSegDef.createObject()
                        empty.text = "(본문이 비어 있습니다)"
                        aBodyBox.add(empty)
                    }

                    var comments = msg.comments || []
                    var shown = Math.min(comments.length, 80)
                    aCommentHeader.text = "댓글 " + (msg.totalComments && msg.totalComments !== "0"
                            ? msg.totalComments : comments.length)
                    for (i = 0; i < shown; i++) {
                        var c = aCommentDef.createObject()
                        c.setData(comments[i])
                        aCommentBox.add(c)
                    }
                    if (comments.length === 0) {
                        var noc = aTextSegDef.createObject()
                        noc.text = "댓글이 없습니다"
                        aCommentBox.add(noc)
                    } else if (comments.length > shown) {
                        var more = aTextSegDef.createObject()
                        more.text = "…댓글이 더 있습니다 (브라우저에서 확인)"
                        aCommentBox.add(more)
                    }

                    var images = msg.images || []
                    var referer = "https://m.dcinside.com/board/" + galleryId + "/" + postNo
                    for (i = 0; i < images.length; i++) {
                        dcClient.fetchImage(images[i].key, images[i].url, referer)
                    }
                    // 댓글 디시콘도 같은 이미지 파이프라인으로 받아온다
                    for (i = 0; i < shown; i++) {
                        if (comments[i].dcconKey && comments[i].dcconUrl) {
                            dcClient.fetchImage(comments[i].dcconKey,
                                    comments[i].dcconUrl, referer)
                        }
                    }
                }

                function onArticleError(message) {
                    if (! loading) {
                        return
                    }
                    loading = false
                    errorText = message || "글을 불러오지 못했습니다"
                }

                function setImage(key, path, width, height) {
                    // 댓글 디시콘 (키 접두사 cmt)
                    if (key.indexOf("cmt") === 0) {
                        for (var j = 0; j < aCommentBox.count(); j++) {
                            var cc = aCommentBox.at(j)
                            if (cc.dcconKey === key) {
                                cc.showDccon(path, width, height)
                                return
                            }
                        }
                        return
                    }
                    for (var i = 0; i < aBodyBox.count(); i++) {
                        var child = aBodyBox.at(i)
                        if (child.objectName === "imgseg" && child.imgKey === key) {
                            child.showImage(path, width, height)
                            return
                        }
                    }
                }

                function setGif(key, htmlPath, mediaPath, width, height) {
                    if (key.indexOf("cmt") === 0) {
                        // 움짤 디시콘은 WebView가 필요해 비싸다 → 한 글에 몇 개까지만
                        // 움직이게 하고 나머지는 이름 텍스트로 둔다.
                        if (gifDcconCount >= 6) {
                            return
                        }
                        for (var j = 0; j < aCommentBox.count(); j++) {
                            var cc = aCommentBox.at(j)
                            if (cc.dcconKey === key) {
                                cc.showDcconGif(htmlPath, width, height)
                                gifDcconCount = gifDcconCount + 1
                                return
                            }
                        }
                        return
                    }
                    for (var i = 0; i < aBodyBox.count(); i++) {
                        var child = aBodyBox.at(i)
                        if (child.objectName === "imgseg" && child.imgKey === key) {
                            child.showGif(htmlPath, mediaPath, width, height)
                            return
                        }
                    }
                }

                function setImageFailed(key, reason) {
                    for (var i = 0; i < aBodyBox.count(); i++) {
                        var child = aBodyBox.at(i)
                        if (child.objectName === "imgseg" && child.imgKey === key) {
                            child.showFailed(reason)
                            return
                        }
                    }
                }

                // 본문에 로드된 모든 이미지/움짤을 순서대로 수집
                function setVideosPaused(paused) {
                    for (var i = 0; i < aBodyBox.count(); i++) {
                        var child = aBodyBox.at(i)
                        if (child.objectName === "imgseg" && child.viewerKind === "video") {
                            child.setVideoPaused(paused)
                        }
                    }
                }

                function collectImages() {
                    var list = []
                    for (var i = 0; i < aBodyBox.count(); i++) {
                        var child = aBodyBox.at(i)
                        if (child.objectName === "imgseg" && child.loadState === "done"
                                && child.mediaPath.length > 0) {
                            list.push({
                                key: child.imgKey,
                                kind: child.viewerKind,
                                viewPath: child.viewerSrc,
                                mediaPath: child.mediaPath,
                                w: child.natW, h: child.natH
                            })
                        }
                    }
                    return list
                }

                function openGallery(key) {
                    var list = collectImages()
                    var start = 0
                    for (var i = 0; i < list.length; i++) {
                        if (list[i].key === key) {
                            start = i
                            break
                        }
                    }
                    if (list.length === 0) {
                        return
                    }
                    // peek(좌→우 스와이프 뒤로가기)가 갤러리의 "이전 사진" 스와이프를
                    // 가로채 페이지를 pop해버리므로 뷰어가 떠 있는 동안은 꺼둔다.
                    // onPopTransitionEnded에서 복원.
                    nav.peekEnabled = false
                    var page = galleryViewerDef.createObject()
                    nav.push(page)
                    page.open(list, start)
                }

                function saveAllImages() {
                    var list = collectImages()
                    if (list.length === 0) {
                        errorText = "저장할 사진이 없습니다"
                        return
                    }
                    saveAllList = list
                    saveAllIndex = 0
                    saveAllOk = 0
                    imgSaveStatus.text = "0 / " + list.length + " 저장 중…"
                    saveAllTimer.start()
                }

                function openComposer() {
                    composerSheet.reset()
                    composerSheet.open()
                }

                function submitComment() {
                    if (composerBusy) {
                        return
                    }
                    var memo = composerMemo.text
                    var nick = composerNick.text
                    var pw = composerPw.text
                    if (memo.replace(/^\s+|\s+$/g, "").length === 0) {
                        composerStatus.text = "내용을 입력해 주세요"
                        return
                    }
                    if (nick.replace(/^\s+|\s+$/g, "").length === 0) {
                        composerStatus.text = "닉네임을 입력해 주세요"
                        return
                    }
                    if (pw.length < 2) {
                        composerStatus.text = "비밀번호를 2자리 이상 입력해 주세요"
                        return
                    }
                    composerBusy = true
                    composerStatus.text = "등록 중…"
                    dcClient.saveCommentNick(nick)
                    dcClient.saveCommentPw(pw)
                    lastNick = nick
                    lastPw = pw
                    composerExpect = nav.requestComment({
                        id: galleryId, no: postNo,
                        memo: memo, nick: nick, pw: pw,
                        captchaCode: captchaVisible ? composerCaptcha.text : "",
                        ranCode: captchaVisible ? captchaRan : ""
                    })
                }

                function onCommentResult(msg) {
                    if (msg.req && msg.req.seq !== composerExpect) {
                        return
                    }
                    composerBusy = false
                    if (msg.ok) {
                        composerSheet.close()
                        reload()
                        return
                    }
                    if (msg.captcha) {
                        captchaVisible = true
                        captchaRan = msg.ranCode
                        captchaUrl = msg.captchaUrl
                        showCaptchaImage(captchaUrl)
                        composerStatus.text = "코드를 입력해 주세요"
                        return
                    }
                    composerStatus.text = msg.message || "댓글 등록 실패"
                }

                function showCaptchaImage(url) {
                    captchaImage.html = "<html><body style=\"margin:0;background:#fff\">"
                            + "<img src=\"" + url + "\" style=\"height:60px\"/></body></html>"
                }

                // dcinside 새로고침과 동일: 같은 캡차 URL을 &v= 캐시버스터만 바꿔
                // 다시 로드하면 서버가 세션 기준으로 새 코드를 그려준다.
                function reloadCaptcha() {
                    if (captchaUrl.length === 0) {
                        return
                    }
                    composerCaptcha.text = ""
                    showCaptchaImage(captchaUrl + "&v=" + (new Date()).getTime())
                }

                function onCommentError(message) {
                    composerBusy = false
                    composerStatus.text = message || "통신 오류"
                }

                function deleteComment(commentNo) {
                    if (delBusy) {
                        return
                    }
                    delTargetNo = commentNo
                    delPw.text = lastPw
                    delStatus.text = ""
                    delSheet.open()
                }

                function submitDelete() {
                    if (delBusy) {
                        return
                    }
                    if (delPw.text.length < 2) {
                        delStatus.text = "비밀번호를 입력해 주세요"
                        return
                    }
                    delBusy = true
                    delStatus.text = "삭제 중…"
                    nav.requestCommentDelete(galleryId, postNo, delTargetNo, delPw.text)
                }

                function onCommentDelResult(msg) {
                    delBusy = false
                    if (msg.ok) {
                        delSheet.close()
                        reload()
                    } else {
                        delStatus.text = msg.message || "댓글 삭제 실패"
                    }
                }

                function openPostDelete() {
                    postDelPw.text = lastPw.length > 0 ? lastPw : dcClient.lastCommentPw()
                    postDelStatus.text = ""
                    postDelSheet.open()
                }

                function submitPostDelete() {
                    if (postDelBusy) {
                        return
                    }
                    if (postDelPw.text.length < 2) {
                        postDelStatus.text = "비밀번호를 입력해 주세요"
                        return
                    }
                    postDelBusy = true
                    postDelStatus.text = "삭제 중…"
                    nav.requestPostDelete(galleryId, postNo, postDelPw.text)
                }

                function onPostDelResult(msg) {
                    postDelBusy = false
                    if (msg.ok) {
                        postDelSheet.close()
                        if (nav.currentGalleryPage !== null) {
                            nav.currentGalleryPage.reload()
                        }
                        nav.pop()
                    } else {
                        postDelStatus.text = msg.message || "글 삭제 실패 (비밀번호 확인)"
                    }
                }

                actions: [
                    ActionItem {
                        title: "댓글쓰기"
                        imageSource: "asset:///icons/ic_comment.png"
                        ActionBar.placement: ActionBarPlacement.OnBar
                        onTriggered: aPage.openComposer()
                    },
                    ActionItem {
                        title: "사진 전체저장"
                        imageSource: "asset:///icons/ic_save_all.png"
                        ActionBar.placement: ActionBarPlacement.OnBar
                        onTriggered: aPage.saveAllImages()
                    },
                    ActionItem {
                        title: "글 삭제"
                        imageSource: "asset:///icons/ic_trash.png"
                        onTriggered: aPage.openPostDelete()
                    }
                ]

                attachedObjects: [
                    // 전체저장을 한 장씩 처리해 진행상황(1/5, 2/5…)이 보이게 한다
                    Timer {
                        id: saveAllTimer
                        interval: 60
                        repeat: true
                        running: false
                        onTriggered: {
                            if (aPage.saveAllIndex >= aPage.saveAllList.length) {
                                stop()
                                imgSaveStatus.text = aPage.saveAllOk + " / "
                                        + aPage.saveAllList.length + " 저장 완료 (사진 앱)"
                                return
                            }
                            var item = aPage.saveAllList[aPage.saveAllIndex]
                            var saved = dcClient.saveImageToGallery(item.mediaPath)
                            if (saved.length > 0) {
                                aPage.saveAllOk = aPage.saveAllOk + 1
                            }
                            aPage.saveAllIndex = aPage.saveAllIndex + 1
                            imgSaveStatus.text = aPage.saveAllOk + " / "
                                    + aPage.saveAllList.length + " 저장 중…"
                        }
                    },
                    ComponentDefinition {
                        id: aTextSegDef
                        Label {
                            multiline: true
                            topMargin: 10
                            textStyle.color: Color.create("#e8e8ec")
                            textStyle.base: SystemDefaults.TextStyles.BodyText
                        }
                    },
                    ComponentDefinition {
                        id: aVideoSegDef
                        Button {
                            property string videoUrl: ""
                            text: "▶ 동영상 브라우저에서 열기"
                            topMargin: 12
                            horizontalAlignment: HorizontalAlignment.Fill
                            onClicked: dcClient.openInBrowser(videoUrl)
                        }
                    },
                    ComponentDefinition {
                        id: aImageSegDef
                        Container {
                            id: imgSegRoot
                            objectName: "imgseg"
                            property string imgKey: ""
                            property string loadState: "loading"
                            property string failReason: ""
                            property string viewerKind: ""
                            property string viewerSrc: ""
                            property string mediaPath: ""
                            property int natW: 0
                            property int natH: 0
                            // 배경이 있어야 컨테이너 전체가 탭 대상이 된다
                            background: Color.create("#121216")
                            horizontalAlignment: HorizontalAlignment.Fill
                            topMargin: 14
                            bottomMargin: 6

                            gestureHandlers: [
                                TapHandler {
                                    onTapped: {
                                        // 비디오도 이미지와 동일: 탭 = 풀스크린 뷰어
                                        // (뷰어에서 반복 재생 + 저장 가능)
                                        if (imgSegRoot.viewerKind.length > 0) {
                                            aPage.openGallery(imgSegRoot.imgKey)
                                        }
                                    }
                                }
                            ]

                            Label {
                                text: imgSegRoot.loadState === "loading"
                                        ? "이미지 불러오는 중…"
                                        : "[이미지 로드 실패] " + imgSegRoot.failReason
                                visible: imgSegRoot.loadState !== "done"
                                multiline: true
                                textStyle.color: Color.create("#6b6b74")
                                textStyle.base: SystemDefaults.TextStyles.SubtitleText
                            }

                            ImageView {
                                id: segImage
                                visible: false
                                scalingMethod: ScalingMethod.AspectFit
                                horizontalAlignment: HorizontalAlignment.Fill
                            }

                            // Animated GIFs render here instead: ImageView can't
                            // animate them, the web engine can. Touch is disabled
                            // so the article keeps scrolling over it.
                            WebView {
                                id: segGif
                                visible: false
                                touchPropagationMode: TouchPropagationMode.None
                                horizontalAlignment: HorizontalAlignment.Fill
                            }

                            // mp4 움짤: WebView는 재생 못 하므로(제스처 정책+터치 차단)
                            // 네이티브 MediaPlayer를 ForeignWindow로 임베드해 GIF처럼
                            // 자동 반복 재생한다.
                            ForeignWindowControl {
                                id: segVideo
                                visible: false
                                updatedProperties: WindowProperty.Size
                                        | WindowProperty.Position
                                        | WindowProperty.Visible
                                // Fill이면 preferred 크기를 무시하고 늘어나 비율이
                                // 깨진다(비디오 창은 박스를 그대로 채움) → Center.
                                horizontalAlignment: HorizontalAlignment.Center
                            }

                            attachedObjects: [
                                MediaPlayer {
                                    id: segPlayer
                                    videoOutput: VideoOutput.PrimaryDisplay
                                    repeatMode: RepeatMode.Track
                                    // mp4 치수는 미리 알 수 없음(readImageSize 미지원) →
                                    // 재생 시작 시 메타데이터로 받아 비율대로 박스 재조정.
                                    onMetaDataChanged: {
                                        var w = parseInt(metaData.width || 0)
                                        var h = parseInt(metaData.height || 0)
                                        if (w > 0 && h > 0
                                                && imgSegRoot.viewerKind === "video") {
                                            var size = imgSegRoot.displaySize(w, h)
                                            segVideo.preferredWidth = size.w
                                            segVideo.preferredHeight = size.h
                                            imgSegRoot.natW = w
                                            imgSegRoot.natH = h
                                        }
                                    }
                                }
                            ]

                            function displaySize(w, h) {
                                var displayWidth = 672
                                var displayHeight = 500
                                if (w > 0 && h > 0) {
                                    displayHeight = Math.round(displayWidth * h / w)
                                    if (displayHeight > 1400) {
                                        displayHeight = 1400
                                    }
                                    if (displayHeight < 40) {
                                        displayHeight = 40
                                    }
                                }
                                return { w: displayWidth, h: displayHeight }
                            }

                            function showImage(path, w, h) {
                                var size = displaySize(w, h)
                                segImage.preferredWidth = size.w
                                segImage.preferredHeight = size.h
                                segImage.imageSource = "file://" + path
                                segImage.visible = true
                                viewerKind = "image"
                                viewerSrc = path
                                mediaPath = path
                                natW = w
                                natH = h
                                loadState = "done"
                            }

                            function showGif(htmlPath, media, w, h) {
                                if (media.indexOf(".mp4") === media.length - 4
                                        && (w <= 0 || h <= 0)) {
                                    // mp4 치수는 아직 모름 → 16:9로 시작, metaData가 보정
                                    w = 16
                                    h = 9
                                }
                                var size = displaySize(w, h)
                                if (media.indexOf(".mp4") === media.length - 4) {
                                    // 인라인 자동 반복 재생 (GIF처럼)
                                    segVideo.preferredWidth = size.w
                                    segVideo.preferredHeight = size.h
                                    segVideo.windowId = "vidseg_" + imgKey
                                    segVideo.visible = true
                                    segPlayer.windowGroupId = dcClient.mainWindowGroupId()
                                    segPlayer.windowId = segVideo.windowId
                                    segPlayer.sourceUrl = "file://" + media
                                    segPlayer.play()
                                    viewerKind = "video"
                                    viewerSrc = media
                                } else {
                                    segGif.preferredWidth = size.w
                                    segGif.preferredHeight = size.h
                                    segGif.url = "file://" + htmlPath
                                    segGif.visible = true
                                    viewerKind = "gif"
                                    viewerSrc = htmlPath
                                }
                                mediaPath = media
                                natW = w
                                natH = h
                                loadState = "done"
                            }

                            function showFailed(reason) {
                                failReason = reason || ""
                                loadState = "failed"
                            }

                            function setVideoPaused(paused) {
                                if (viewerKind !== "video") {
                                    return
                                }
                                if (paused) {
                                    segPlayer.pause()
                                } else {
                                    segPlayer.play()
                                }
                            }
                        }
                    },
                    ComponentDefinition {
                        id: aCommentDef
                        Container {
                            id: cItem
                            property int depth: 0
                            property string commentNo: ""
                            property bool deletable: false
                            property string dcconKey: ""
                            property string dcconAlt: ""
                            property bool gifShown: false

                            attachedObjects: [
                                ComponentDefinition {
                                    id: dcconGifDef
                                    WebView {
                                        topMargin: 4
                                        touchPropagationMode: TouchPropagationMode.None
                                    }
                                }
                            ]
                            horizontalAlignment: HorizontalAlignment.Fill
                            leftPadding: depth > 0 ? 40 : 0
                            topPadding: 12

                            Container {
                                horizontalAlignment: HorizontalAlignment.Fill
                                layout: StackLayout {
                                    orientation: LayoutOrientation.LeftToRight
                                }

                                Label {
                                    id: cNick
                                    verticalAlignment: VerticalAlignment.Center
                                    textStyle.color: Color.create("#aab4e8")
                                    textStyle.fontWeight: FontWeight.Bold
                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                    layoutProperties: StackLayoutProperties {
                                        spaceQuota: 1
                                    }
                                }

                                Label {
                                    id: cDate
                                    verticalAlignment: VerticalAlignment.Center
                                    textStyle.color: Color.create("#55555e")
                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                }

                                Label {
                                    text: "삭제"
                                    visible: cItem.deletable
                                    leftMargin: 12
                                    verticalAlignment: VerticalAlignment.Center
                                    textStyle.color: Color.create("#ff6b4a")
                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                    gestureHandlers: [
                                        TapHandler {
                                            onTapped: aPage.deleteComment(cItem.commentNo)
                                        }
                                    ]
                                }
                            }

                            Label {
                                id: cMemo
                                multiline: true
                                topMargin: 2
                                visible: text.length > 0
                                textStyle.color: Color.create("#dcdce2")
                                textStyle.base: SystemDefaults.TextStyles.SubtitleText
                            }

                            // 디시콘: 로드 전엔 대체 텍스트, 로드되면 그림으로 교체
                            Label {
                                id: cDcconWait
                                text: cItem.dcconAlt.length > 0
                                        ? "[디시콘 " + cItem.dcconAlt + "]" : "[디시콘]"
                                visible: cItem.dcconKey.length > 0 && ! cDccon.visible
                                        && ! cItem.gifShown
                                topMargin: 2
                                textStyle.color: Color.create("#6b6b74")
                                textStyle.base: SystemDefaults.TextStyles.SubtitleText
                            }

                            ImageView {
                                id: cDccon
                                visible: false
                                topMargin: 4
                                scalingMethod: ScalingMethod.AspectFit
                            }

                            // 움직이는 디시콘(GIF)용 자리. WebView는 매우 무거워서
                            // (댓글 수만큼 만들면 웹킷이 죽는다) GIF가 실제로 도착한
                            // 댓글에만 그때 만들어 넣는다.
                            Container {
                                id: cDcconHolder
                                horizontalAlignment: HorizontalAlignment.Left
                            }

                            Container {
                                background: Color.create("#1e1e24")
                                horizontalAlignment: HorizontalAlignment.Fill
                                preferredHeight: 2
                                topMargin: 12
                            }

                            function setData(d) {
                                depth = d.depth === 1 ? 1 : 0
                                commentNo = d.no || ""
                                deletable = d.guest === 1 && commentNo.length > 0
                                cNick.text = (depth === 1 ? "↳ " : "") + (d.name || "익명")
                                cDate.text = d.date || ""
                                cMemo.text = d.memo || ""
                                dcconKey = d.dcconKey || ""
                                dcconAlt = d.dcconAlt || ""
                            }

                            // 디시콘은 원본이 커도 이모티콘 크기로 (최대 260px)
                            function dcconSize(w, h) {
                                if (w > 0 && h > 0) {
                                    var sc = Math.min(260 / w, 260 / h, 1)
                                    return { w: Math.round(w * sc), h: Math.round(h * sc) }
                                }
                                return { w: 260, h: 260 }
                            }

                            function showDccon(path, w, h) {
                                var s = dcconSize(w, h)
                                cDccon.preferredWidth = s.w
                                cDccon.preferredHeight = s.h
                                cDccon.imageSource = "file://" + path
                                cDccon.visible = true
                            }

                            function showDcconGif(htmlPath, w, h) {
                                if (cDcconHolder.count() > 0) {
                                    return
                                }
                                var s = dcconSize(w, h)
                                var gv = dcconGifDef.createObject()
                                if (! gv) {
                                    return
                                }
                                gv.preferredWidth = s.w
                                gv.preferredHeight = s.h
                                gv.url = "file://" + htmlPath
                                cDcconHolder.add(gv)
                                gifShown = true
                            }
                        }
                    },

                    // 게스트 댓글 삭제 비밀번호 입력 시트
                    Sheet {
                        id: delSheet
                        Page {
                            titleBar: TitleBar {
                                title: "댓글 삭제"
                                dismissAction: ActionItem {
                                    title: "취소"
                                    onTriggered: delSheet.close()
                                }
                                acceptAction: ActionItem {
                                    title: "삭제"
                                    enabled: ! aPage.delBusy
                                    onTriggered: aPage.submitDelete()
                                }
                            }
                            Container {
                                background: Color.create("#121216")
                                horizontalAlignment: HorizontalAlignment.Fill
                                verticalAlignment: VerticalAlignment.Fill
                                leftPadding: 24
                                rightPadding: 24
                                topPadding: 24

                                Label {
                                    text: "댓글 작성 시 사용한 비밀번호를 입력하세요."
                                    multiline: true
                                    textStyle.color: Color.create("#c8cdea")
                                    textStyle.base: SystemDefaults.TextStyles.BodyText
                                }

                                TextField {
                                    id: delPw
                                    hintText: "비밀번호"
                                    inputMode: TextFieldInputMode.Password
                                    topMargin: 16
                                    horizontalAlignment: HorizontalAlignment.Fill
                                }

                                Label {
                                    id: delStatus
                                    visible: text.length > 0
                                    topMargin: 12
                                    textStyle.color: Color.create("#ffb43a")
                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                }

                                Button {
                                    text: aPage.delBusy ? "삭제 중…" : "삭제"
                                    color: Color.create("#b33a3a")
                                    enabled: ! aPage.delBusy
                                    topMargin: 16
                                    horizontalAlignment: HorizontalAlignment.Fill
                                    onClicked: aPage.submitDelete()
                                }
                            }
                        }
                    },

                    // 게시글 삭제 비밀번호 입력 시트
                    Sheet {
                        id: postDelSheet
                        Page {
                            titleBar: TitleBar {
                                title: "게시글 삭제"
                                dismissAction: ActionItem {
                                    title: "취소"
                                    onTriggered: postDelSheet.close()
                                }
                                acceptAction: ActionItem {
                                    title: "삭제"
                                    enabled: ! aPage.postDelBusy
                                    onTriggered: aPage.submitPostDelete()
                                }
                            }
                            Container {
                                background: Color.create("#121216")
                                horizontalAlignment: HorizontalAlignment.Fill
                                verticalAlignment: VerticalAlignment.Fill
                                leftPadding: 24
                                rightPadding: 24
                                topPadding: 24

                                Label {
                                    text: "글 작성 시 사용한 비밀번호를 입력하세요.\n삭제된 글은 복구할 수 없습니다."
                                    multiline: true
                                    textStyle.color: Color.create("#c8cdea")
                                    textStyle.base: SystemDefaults.TextStyles.BodyText
                                }

                                TextField {
                                    id: postDelPw
                                    hintText: "비밀번호"
                                    inputMode: TextFieldInputMode.Password
                                    topMargin: 16
                                    horizontalAlignment: HorizontalAlignment.Fill
                                }

                                Label {
                                    id: postDelStatus
                                    visible: text.length > 0
                                    multiline: true
                                    topMargin: 12
                                    textStyle.color: Color.create("#ffb43a")
                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                }

                                Button {
                                    text: aPage.postDelBusy ? "삭제 중…" : "게시글 삭제"
                                    color: Color.create("#b33a3a")
                                    enabled: ! aPage.postDelBusy
                                    topMargin: 16
                                    horizontalAlignment: HorizontalAlignment.Fill
                                    onClicked: aPage.submitPostDelete()
                                }
                            }
                        }
                    },

                    // 네이티브 댓글 작성 시트
                    Sheet {
                        id: composerSheet

                        function reset() {
                            aPage.captchaVisible = false
                            aPage.captchaRan = ""
                            aPage.captchaUrl = ""
                            composerMemo.text = ""
                            composerCaptcha.text = ""
                            composerStatus.text = ""
                            composerNick.text = aPage.lastNick.length > 0
                                    ? aPage.lastNick : dcClient.lastCommentNick()
                            composerPw.text = aPage.lastPw.length > 0
                                    ? aPage.lastPw : dcClient.lastCommentPw()
                            aPage.composerBusy = false
                        }

                        Page {
                            titleBar: TitleBar {
                                title: "댓글 쓰기"
                                dismissAction: ActionItem {
                                    title: "닫기"
                                    onTriggered: composerSheet.close()
                                }
                                acceptAction: ActionItem {
                                    title: "등록"
                                    enabled: ! aPage.composerBusy
                                    onTriggered: aPage.submitComment()
                                }
                            }

                            Container {
                                background: Color.create("#121216")
                                horizontalAlignment: HorizontalAlignment.Fill
                                verticalAlignment: VerticalAlignment.Fill
                                leftPadding: 24
                                rightPadding: 24
                                topPadding: 20

                                Container {
                                    horizontalAlignment: HorizontalAlignment.Fill
                                    layout: StackLayout {
                                        orientation: LayoutOrientation.LeftToRight
                                    }

                                    TextField {
                                        id: composerNick
                                        hintText: "닉네임"
                                        maximumLength: 10
                                        layoutProperties: StackLayoutProperties {
                                            spaceQuota: 1
                                        }
                                    }

                                    TextField {
                                        id: composerPw
                                        hintText: "비밀번호"
                                        maximumLength: 20
                                        inputMode: TextFieldInputMode.Password
                                        leftMargin: 12
                                        layoutProperties: StackLayoutProperties {
                                            spaceQuota: 1
                                        }
                                    }
                                }

                                TextArea {
                                    id: composerMemo
                                    hintText: "댓글을 입력해 주세요 (최대 200자)"
                                    maximumLength: 200
                                    topMargin: 12
                                    preferredHeight: 300
                                    horizontalAlignment: HorizontalAlignment.Fill
                                }

                                // captcha (필요할 때만 노출)
                                Container {
                                    horizontalAlignment: HorizontalAlignment.Fill
                                    visible: aPage.captchaVisible
                                    topMargin: 12
                                    layout: StackLayout {
                                        orientation: LayoutOrientation.LeftToRight
                                    }

                                    WebView {
                                        id: captchaImage
                                        preferredWidth: 200
                                        preferredHeight: 70
                                        verticalAlignment: VerticalAlignment.Center
                                    }

                                    ImageButton {
                                        defaultImageSource: "asset:///icons/ic_refresh.png"
                                        pressedImageSource: "asset:///icons/ic_refresh.png"
                                        preferredWidth: 64
                                        preferredHeight: 64
                                        leftMargin: 6
                                        verticalAlignment: VerticalAlignment.Center
                                        onClicked: aPage.reloadCaptcha()
                                    }

                                    TextField {
                                        id: composerCaptcha
                                        hintText: "코드 입력"
                                        leftMargin: 8
                                        verticalAlignment: VerticalAlignment.Center
                                        layoutProperties: StackLayoutProperties {
                                            spaceQuota: 1
                                        }
                                    }
                                }

                                Label {
                                    id: composerStatus
                                    visible: text.length > 0
                                    multiline: true
                                    topMargin: 12
                                    textStyle.color: Color.create("#ffb43a")
                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                }

                                Button {
                                    text: aPage.composerBusy ? "등록 중…" : "댓글 등록"
                                    color: Color.create("#4a5bc4")
                                    enabled: ! aPage.composerBusy
                                    horizontalAlignment: HorizontalAlignment.Fill
                                    topMargin: 16
                                    onClicked: aPage.submitComment()
                                }
                            }
                        }
                    }
                ]

                Container {
                    background: Color.create("#121216")
                    horizontalAlignment: HorizontalAlignment.Fill
                    verticalAlignment: VerticalAlignment.Fill
                    layout: DockLayout {
                    }

                    Container {
                        horizontalAlignment: HorizontalAlignment.Fill
                        verticalAlignment: VerticalAlignment.Fill

                        Container {
                            background: Color.create("#3b4890")
                            horizontalAlignment: HorizontalAlignment.Fill
                            leftPadding: 24
                            rightPadding: 24
                            topPadding: 8
                            bottomPadding: 8

                            Label {
                                text: aPage.pullArmed ? "놓으면 새로고침" : aPage.galleryName
                                textStyle.color: aPage.pullArmed ? Color.White : Color.create("#c8cdea")
                                textStyle.fontWeight: FontWeight.Bold
                                textStyle.base: SystemDefaults.TextStyles.PrimaryText
                            }
                        }

                        ScrollView {
                            id: aScroll
                            horizontalAlignment: HorizontalAlignment.Fill
                            layoutProperties: StackLayoutProperties {
                                spaceQuota: 1
                            }
                            scrollViewProperties.scrollMode: ScrollMode.Vertical

                            // pull-to-refresh: overscroll above the top pushes
                            // viewableArea.y negative while dragging.
                            onViewableAreaChanging: {
                                if (aPage.loading) {
                                    return
                                }
                                if (viewableArea.y <= -110) {
                                    aPage.pullArmed = true
                                } else if (viewableArea.y > -20) {
                                    aPage.pullArmed = false
                                }
                            }

                            onViewableAreaChanged: {
                                if (aPage.pullArmed) {
                                    aPage.pullArmed = false
                                    aPage.reload()
                                }
                            }

                            Container {
                                horizontalAlignment: HorizontalAlignment.Fill
                                leftPadding: 24
                                rightPadding: 24
                                topPadding: 20
                                bottomPadding: 40

                                Label {
                                    id: aTitle
                                    multiline: true
                                    textStyle.color: Color.create("#f2f2f4")
                                    textStyle.fontWeight: FontWeight.Bold
                                    textStyle.base: SystemDefaults.TextStyles.BodyText
                                }

                                Label {
                                    id: aMeta
                                    visible: text.length > 0
                                    topMargin: 8
                                    textStyle.color: Color.create("#8f8f98")
                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                }

                                Label {
                                    id: aStats
                                    visible: text.length > 0
                                    topMargin: 2
                                    textStyle.color: Color.create("#6b6b74")
                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                }

                                Label {
                                    text: aPage.errorText
                                    visible: aPage.errorText.length > 0
                                    multiline: true
                                    topMargin: 20
                                    textStyle.color: Color.create("#ffb43a")
                                    textStyle.base: SystemDefaults.TextStyles.BodyText
                                }

                                Label {
                                    id: imgSaveStatus
                                    visible: text.length > 0
                                    topMargin: 12
                                    textStyle.color: Color.create("#9fe8a8")
                                    textStyle.fontWeight: FontWeight.Bold
                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                }

                                Container {
                                    background: Color.create("#26262c")
                                    horizontalAlignment: HorizontalAlignment.Fill
                                    preferredHeight: 2
                                    topMargin: 16
                                }

                                Container {
                                    id: aBodyBox
                                    horizontalAlignment: HorizontalAlignment.Fill
                                    topMargin: 6
                                }

                                Container {
                                    background: Color.create("#26262c")
                                    horizontalAlignment: HorizontalAlignment.Fill
                                    preferredHeight: 2
                                    topMargin: 24
                                }

                                // 추천 / 비추천
                                Container {
                                    horizontalAlignment: HorizontalAlignment.Center
                                    topMargin: 18
                                    layout: StackLayout {
                                        orientation: LayoutOrientation.LeftToRight
                                    }

                                    Button {
                                        text: "▲ 추천 " + aPage.recCount
                                        color: Color.create("#2f6bff")
                                        preferredWidth: 240
                                        enabled: ! aPage.recBusy
                                        onClicked: aPage.doRecommend(false)
                                    }

                                    Button {
                                        text: "▼ 비추천 " + aPage.nonRecCount
                                        color: Color.create("#8a3b3b")
                                        preferredWidth: 240
                                        leftMargin: 12
                                        enabled: ! aPage.recBusy
                                        onClicked: aPage.doRecommend(true)
                                    }
                                }

                                // 추천 코드(캡차) — 필요할 때만
                                Container {
                                    horizontalAlignment: HorizontalAlignment.Center
                                    visible: aPage.recCaptchaVisible
                                    topMargin: 10
                                    layout: StackLayout {
                                        orientation: LayoutOrientation.LeftToRight
                                    }

                                    WebView {
                                        id: recCaptchaImg
                                        preferredWidth: 180
                                        preferredHeight: 66
                                        verticalAlignment: VerticalAlignment.Center
                                    }

                                    TextField {
                                        id: recCaptcha
                                        hintText: "코드"
                                        preferredWidth: 200
                                        leftMargin: 10
                                        verticalAlignment: VerticalAlignment.Center
                                    }

                                    Button {
                                        text: "확인"
                                        color: Color.create("#4a5bc4")
                                        leftMargin: 8
                                        verticalAlignment: VerticalAlignment.Center
                                        onClicked: aPage.doRecommend(aPage.recPendingDown)
                                    }
                                }

                                Label {
                                    id: recStatus
                                    visible: text.length > 0
                                    horizontalAlignment: HorizontalAlignment.Center
                                    topMargin: 8
                                    textStyle.color: Color.create("#9fe8a8")
                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                }

                                Container {
                                    background: Color.create("#26262c")
                                    horizontalAlignment: HorizontalAlignment.Fill
                                    preferredHeight: 2
                                    topMargin: 18
                                }

                                Label {
                                    id: aCommentHeader
                                    text: "댓글"
                                    topMargin: 16
                                    textStyle.color: Color.create("#ffb43a")
                                    textStyle.fontWeight: FontWeight.Bold
                                    textStyle.base: SystemDefaults.TextStyles.SubtitleText
                                }

                                Container {
                                    id: aCommentBox
                                    horizontalAlignment: HorizontalAlignment.Fill
                                    topMargin: 4
                                }
                            }
                        }
                    }

                    Container {
                        horizontalAlignment: HorizontalAlignment.Center
                        verticalAlignment: VerticalAlignment.Center
                        visible: aPage.loading

                        ActivityIndicator {
                            running: aPage.loading
                            preferredWidth: 140
                            preferredHeight: 140
                            horizontalAlignment: HorizontalAlignment.Center
                        }

                        Label {
                            text: "글 불러오는 중…"
                            horizontalAlignment: HorizontalAlignment.Center
                            textStyle.color: Color.create("#8f8f98")
                        }
                    }
                }
            }
        }
    ]
}
