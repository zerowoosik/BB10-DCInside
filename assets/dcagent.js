// Injected agent for the hidden bridge WebView.
// The bridge page stays on a tiny m.dcinside.com document (robots.txt); every
// board/article fetch is a same-origin XHR parsed off-screen, so nothing is
// ever rendered. QML polls __dc.take() for results.
//
// Everything inside __dcAgentMain must be self-contained ES3: it is stringified
// with Function.toString() and evaluated inside the page's (old WebKit) engine.

function source() {
    return "(" + String(__dcAgentMain) + ")();";
}

function __dcAgentMain() {
    if (window.__dc) {
        return "__dc_ready__";
    }

    var outbox = [];
    var searchSeq = 0;

    function send(obj) {
        try {
            outbox.push(JSON.stringify(obj));
        } catch (e) {
        }
    }

    function fail(req, message) {
        send({ type: "error", req: req, message: String(message) });
    }

    function trimText(s) {
        return (s || "").replace(/ /g, " ").replace(/\s+/g, " ").replace(/^\s+|\s+$/g, "");
    }

    function digits(s) {
        var m = /([0-9][0-9,]*)/.exec(s || "");
        return m ? m[1].replace(/,/g, "") : "";
    }

    function q(root, sel) {
        try { return root ? root.querySelector(sel) : null; } catch (e) { return null; }
    }

    function qa(root, sel) {
        try { return root ? root.querySelectorAll(sel) : []; } catch (e) { return []; }
    }

    function txt(root, sel) {
        var e = q(root, sel);
        return e ? trimText(e.textContent) : "";
    }

    function parseDoc(html) {
        var doc = document.implementation.createHTMLDocument("p");
        doc.documentElement.innerHTML = html;
        return doc;
    }

    function httpGet(url, req, onDone) {
        var xhr = new XMLHttpRequest();
        var finished = false;
        try {
            xhr.open("GET", url, true);
            xhr.onreadystatechange = function () {
                if (xhr.readyState !== 4 || finished) {
                    return;
                }
                finished = true;
                if (xhr.status >= 200 && xhr.status < 400) {
                    try {
                        onDone(xhr.responseText || "");
                    } catch (e) {
                        fail(req, "페이지 해석 실패: " + e);
                    }
                } else {
                    fail(req, "HTTP " + xhr.status);
                }
            };
            xhr.send(null);
        } catch (e) {
            if (!finished) {
                finished = true;
                fail(req, "요청 실패: " + e);
            }
            return;
        }
        window.setTimeout(function () {
            if (!finished) {
                finished = true;
                try { xhr.abort(); } catch (e2) {}
                fail(req, "응답 시간 초과");
            }
        }, 25000);
    }

    // textContent loses line breaks and innerText is empty on detached nodes in
    // this engine, so line structure has to be rebuilt by hand.
    function collectText(node, out) {
        var i, tag;
        if (!node) {
            return;
        }
        if (node.nodeType === 3) {
            out.push(node.nodeValue);
            return;
        }
        if (node.nodeType !== 1) {
            return;
        }
        tag = (node.tagName || "").toLowerCase();
        if (tag === "script" || tag === "style") {
            return;
        }
        if (tag === "br") {
            out.push("\n");
            return;
        }
        for (i = 0; i < node.childNodes.length; i++) {
            collectText(node.childNodes[i], out);
        }
        if (tag === "p" || tag === "div" || tag === "li" || tag === "tr" ||
                tag === "ul" || tag === "ol" || tag === "table" ||
                tag === "h1" || tag === "h2" || tag === "h3" || tag === "h4") {
            out.push("\n");
        }
    }

    function tidyBlockText(s) {
        return (s || "")
            .replace(/ /g, " ")
            .replace(/[ \t]+/g, " ")
            .replace(/ ?\n ?/g, "\n")
            .replace(/\n{3,}/g, "\n\n")
            .replace(/^\s+|\s+$/g, "");
    }

    function blockText(node) {
        var out = [];
        collectText(node, out);
        return tidyBlockText(out.join(""));
    }

    function parseList(html) {
        var doc = parseDoc(html);
        var items = qa(doc, ".gall-detail-lst > li");
        var posts = [];
        var seen = {};
        var i, li, cls, link, href, m, no, title, info;
        for (i = 0; i < items.length; i++) {
            li = items[i];
            cls = li.className || "";
            if (cls.indexOf("adv") >= 0) {
                continue;
            }
            link = q(li, "a.lt");
            if (!link) {
                continue;
            }
            href = link.getAttribute("href") || "";
            m = /\/([0-9]+)(?:\?|#|$)/.exec(href);
            if (!m) {
                continue;
            }
            no = m[1];
            if (seen[no]) {
                continue;
            }
            title = txt(li, ".subjectin");
            if (!title) {
                continue;
            }
            seen[no] = 1;
            info = qa(li, ".ginfo li");
            // "nogonick"(반고닉) contains "gonick", so test it first.
            var nickEl = q(li, ".sp-nick");
            var nickClass = nickEl ? (nickEl.className || "") : "";
            var nickType = "";
            if (nickClass.indexOf("nogonick") >= 0) {
                nickType = "h";
            } else if (nickClass.indexOf("gonick") >= 0) {
                nickType = "g";
            }
            posts.push({
                no: no,
                title: title,
                writer: info.length > 0 ? trimText(info[0].textContent) : "",
                date: info.length > 1 ? trimText(info[1].textContent) : "",
                views: info.length > 2 ? digits(info[2].textContent) : "",
                recommend: info.length > 3 ? digits(info[3].textContent) : "",
                comments: digits(txt(li, ".rt .ct")),
                hasImage: q(li, ".sp-lst-img") ? 1 : 0,
                nickType: nickType
            });
        }
        return posts;
    }

    function extractBody(root, images) {
        var segs = [];
        var buf = [];

        function flushText() {
            var t = tidyBlockText(buf.join(""));
            buf = [];
            if (t) {
                segs.push({ kind: "text", value: t });
            }
        }

        function walk(node) {
            var i, tag, u;
            if (!node) {
                return;
            }
            if (node.nodeType === 3) {
                buf.push(node.nodeValue);
                return;
            }
            if (node.nodeType !== 1) {
                return;
            }
            tag = (node.tagName || "").toLowerCase();
            if (tag === "script" || tag === "style") {
                return;
            }
            if (tag === "br") {
                buf.push("\n");
                return;
            }
            if (tag === "img") {
                // 움짤(class gif-mp4) img는 data-original이 로딩 플레이스홀더이고
                // 진짜 GIF URL은 data-gif에 들어 있다.
                u = node.getAttribute("data-gif") || node.getAttribute("data-original")
                        || node.getAttribute("src") || "";
                if (u.indexOf("http") === 0 && u.indexOf("dccon_loading") < 0 &&
                        u.indexOf("/dc/m/img/") < 0) {
                    flushText();
                    if (images.length < 20) {
                        var key = "img" + images.length;
                        images.push({ key: key, url: u });
                        segs.push({ kind: "image", key: key });
                    } else {
                        segs.push({ kind: "text", value: "[이미지 생략]" });
                    }
                }
                return;
            }
            if (tag === "iframe" || tag === "video" || tag === "embed" || tag === "object") {
                flushText();
                u = node.getAttribute("src") || node.getAttribute("data-src") || "";
                if (!u) {
                    var srcEl = q(node, "source");
                    if (srcEl) {
                        u = srcEl.getAttribute("src") || "";
                    }
                }
                if (u.indexOf("//") === 0) {
                    u = "https:" + u;
                }
                var ym = /youtube\.com\/embed\/([A-Za-z0-9_\-]+)/.exec(u);
                if (ym) {
                    u = "https://www.youtube.com/watch?v=" + ym[1];
                }
                if (u.indexOf("http") === 0) {
                    segs.push({ kind: "video", url: u });
                } else {
                    segs.push({ kind: "text", value: "[동영상/외부 콘텐츠 — 브라우저에서 확인]" });
                }
                return;
            }
            for (i = 0; i < node.childNodes.length; i++) {
                walk(node.childNodes[i]);
            }
            if (tag === "p" || tag === "div" || tag === "li" || tag === "tr" ||
                    tag === "table" || tag === "h1" || tag === "h2" || tag === "h3") {
                buf.push("\n");
            }
        }

        walk(root);
        flushText();
        return segs;
    }

    function parseArticle(html, req) {
        var doc = parseDoc(html);
        var titBox = q(doc, ".gallview-tit-box");
        var article = {};
        var i, t;

        // The title span embeds icon widgets whose label text ("이미지" 등)
        // would otherwise leak into the title — drop them before reading.
        var titEl = q(titBox, ".tit");
        if (titEl) {
            var icons = qa(titEl, "button, em, .sp-icon, .sp-lst");
            for (i = 0; i < icons.length; i++) {
                if (icons[i].parentNode) {
                    icons[i].parentNode.removeChild(icons[i]);
                }
            }
            article.title = trimText(titEl.textContent);
        } else {
            article.title = "";
        }

        // Guest IPs in the header are a bare <span>, so read the whole
        // nick area instead of hunting for an .ip class.
        article.writer = txt(titBox, ".ginfo-area") || txt(titBox, ".nick");
        article.date = "";
        var ginfo = qa(titBox, ".ginfo2 li");
        for (i = 0; i < ginfo.length; i++) {
            t = trimText(ginfo[i].textContent);
            if (/\d{4}\.\d{2}\.\d{2}/.test(t)) {
                article.date = t;
                break;
            }
        }

        article.views = "";
        article.recommend = "";
        var stats = qa(q(doc, ".gall-thum-btm"), ".ginfo2 li");
        for (i = 0; i < stats.length; i++) {
            t = trimText(stats[i].textContent);
            if (t.indexOf("조회") === 0) {
                article.views = digits(t);
            } else if (t.indexOf("추천") === 0) {
                article.recommend = digits(t);
            }
        }

        var images = [];
        article.segments = extractBody(q(doc, ".thum-txtin"), images);

        var totalEl = q(doc, "#reple_totalCnt");
        var totalComments = totalEl ? digits(totalEl.getAttribute("value")) : "";

        var comments = [];
        var rows = qa(doc, ".all-comment-lst > li");
        for (i = 0; i < rows.length; i++) {
            var row = rows[i];
            var rcls = row.className || "";
            if (rcls.indexOf("comment") < 0) {
                continue;
            }
            var c = {};
            c.name = txt(row, ".nick");
            t = txt(row, ".ip");
            if (t) {
                c.name += t.charAt(0) === "(" ? t : "(" + t + ")";
            }
            c.date = txt(row, ".date");
            c.depth = rcls.indexOf("comment-add") >= 0 ? 1 : 0;
            var p = q(row, "p.txt");
            c.memo = p ? blockText(p) : "";
            if (!c.memo) {
                if (q(row, "p.txt img.written_dccon")) {
                    c.memo = "[디시콘]";
                } else if (q(row, "p.txt img")) {
                    c.memo = "[이미지]";
                } else {
                    c.memo = "[내용 없음]";
                }
            }
            if (c.name || c.memo) {
                comments.push(c);
            }
        }

        send({
            type: "article",
            req: req,
            article: article,
            images: images,
            comments: comments,
            totalComments: totalComments
        });
    }

    function doSearch(req) {
        searchSeq++;
        var cbName = "__dcSearchCb" + searchSeq;
        var cleaned = false;
        var script = document.createElement("script");

        function cleanup() {
            if (cleaned) {
                return;
            }
            cleaned = true;
            try { window[cbName] = undefined; } catch (e) {}
            if (script.parentNode) {
                script.parentNode.removeChild(script);
            }
        }

        window[cbName] = function (data) {
            if (cleaned) {
                return;
            }
            try {
                var galleries = (data && data.gallery) ? data.gallery : {};
                var items = [];
                for (var key in galleries) {
                    if (!/^\d+$/.test(key)) {
                        continue;
                    }
                    var src = galleries[key] || {};
                    items.push({
                        id: src.name || "",
                        name: src.ko_name || src.name || "",
                        type: src.gall_type || "G",
                        posts: src.total_post ? String(src.total_post) : "",
                        rank: src.rank ? String(src.rank) : ""
                    });
                }
                send({ type: "search", req: req, items: items });
            } catch (e) {
                fail(req, "검색 결과 해석 실패: " + e);
            }
            cleanup();
        };

        var enc = encodeURIComponent(req.keyword).replace(/%/g, ".");
        script.src = "https://search.dcinside.com/autocomplete?callback=" + cbName +
                "&q=gallery&t=" + (new Date()).getTime() + "&k=" + enc;
        script.onerror = function () {
            if (!cleaned) {
                fail(req, "검색 요청 실패");
                cleanup();
            }
        };
        (document.body || document.documentElement).appendChild(script);
        window.setTimeout(function () {
            if (!cleaned) {
                fail(req, "검색 시간 초과");
                cleanup();
            }
        }, 15000);
    }

    window.__dc = {
        take: function () {
            return outbox.length > 0 ? outbox.shift() : "";
        },
        exec: function (reqJson) {
            var req;
            try {
                req = JSON.parse(reqJson);
            } catch (e) {
                return "bad";
            }
            try {
                if (req.op === "list") {
                    var url = "/board/" + encodeURIComponent(req.id) +
                            "?page=" + (req.page || 1) +
                            (req.recommend ? "&recommend=1" : "");
                    httpGet(url, req, function (html) {
                        send({ type: "list", req: req, posts: parseList(html) });
                    });
                } else if (req.op === "article") {
                    httpGet("/board/" + encodeURIComponent(req.id) + "/" +
                            encodeURIComponent(req.no), req, function (html) {
                        parseArticle(html, req);
                    });
                } else if (req.op === "search") {
                    doSearch(req);
                } else {
                    fail(req, "unknown op");
                }
            } catch (e) {
                fail(req, "exec 실패: " + e);
            }
            return "ok";
        }
    };

    return "__dc_ready__";
}
