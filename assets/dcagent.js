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
    var lastWriteFields = "";   // 진단: 마지막 글 제출에 실린 필드명들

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

    function httpPost(url, body, headers, req, onDone) {
        var xhr = new XMLHttpRequest();
        var finished = false;
        try {
            xhr.open("POST", url, true);
            xhr.setRequestHeader("Content-Type",
                    "application/x-www-form-urlencoded; charset=UTF-8");
            xhr.setRequestHeader("X-Requested-With", "XMLHttpRequest");
            for (var k in headers) {
                if (headers.hasOwnProperty(k)) {
                    try { xhr.setRequestHeader(k, headers[k]); } catch (he) {}
                }
            }
            xhr.onreadystatechange = function () {
                if (xhr.readyState !== 4 || finished) {
                    return;
                }
                finished = true;
                if (xhr.status >= 200 && xhr.status < 400) {
                    try {
                        onDone(xhr.responseText || "");
                    } catch (e) {
                        fail(req, "응답 해석 실패: " + e);
                    }
                } else {
                    fail(req, "HTTP " + xhr.status);
                }
            };
            xhr.send(body);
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
        }, 20000);
    }

    function attrFrom(html, pattern) {
        var re = new RegExp(pattern, "i");
        var m = re.exec(html || "");
        return m ? m[1] : "";
    }

    function inputValue(html, id) {
        return attrFrom(html,
            '<input[^>]*id="' + id + '"[^>]*value="([^"]*)"');
    }

    function parsePostTokens(html) {
        var t = {};
        t.csrf = attrFrom(html, '<meta name="csrf-token" content="([^"]*)"');
        t.id = inputValue(html, "id");
        t.no = inputValue(html, "no");
        t.board_id = inputValue(html, "board_id");
        t.best_chk = inputValue(html, "best_chk");
        t.reple_id = inputValue(html, "reple_id");
        t.user_id = inputValue(html, "user_id");
        t.use_gall_nickname = inputValue(html, "use_gall_nickname");
        t.hideRobot = attrFrom(html, '<input[^>]*name="([^"]*)"[^>]*class="hide-robot"')
                || attrFrom(html, '<input[^>]*class="hide-robot"[^>]*name="([^"]*)"');
        var titEl = attrFrom(html, '<span class="tit">([\\s\\S]*?)</span>');
        t.subject = titEl.replace(/<[^>]+>/g, "").replace(/\s+/g, " ")
                .replace(/^\s+|\s+$/g, "").substring(0, 40);
        // 코드(캡차) 등록된 갤러리는 서버가 댓글 폼에 캡차를 미리 렌더한다.
        // 그 hidden ran_code를 읽어두면 첫 제출 전에 캡차를 띄울 수 있다.
        // (rand_codeC input value, 또는 code_img src의 dccode= 에서 추출)
        t.pageRan = attrFrom(html, 'id="rand_codeC"[^>]*value="([^"]*)"')
                || attrFrom(html, 'name="rand_codeC"[^>]*value="([^"]*)"')
                || attrFrom(html, 'value="([^"]*)"[^>]*id="rand_codeC"')
                || attrFrom(html, 'id="code_img"[^>]*dccode=([^&"]+)')
                || attrFrom(html, 'dccode=([^&"]+)[^>]*id="code_img"');
        return t;
    }

    function captchaUrlFor(id, ran) {
        return "https://m.dcinside.com/captcha/code?id=" + enc(id)
                + "&dccode=" + enc(ran) + "&type=F&t=" + (new Date()).getTime();
    }

    function enc(s) {
        return encodeURIComponent(s == null ? "" : s);
    }

    // dcinside의 댓글 anti-bot은 access/write XHR의 Referer가 실제 게시글
    // 페이지인지 확인한다. 브리지는 robots.txt/홈에 주차돼 있어 Referer가
    // 틀리므로, replaceState로 문서 URL을 게시글로 바꿔 Referer를 맞춘다.
    // (same-origin이라 리로드 없이 URL만 바뀜)
    function setReferer(path) {
        try { history.replaceState({}, "", path); } catch (e) {}
    }

    function doCommentWrite(req) {
        var postPath = "/board/" + enc(req.id) + "/" + enc(req.no);
        setReferer(postPath);
        httpGet(postPath, req, function (html) {
            var tk = parsePostTokens(html);
            // 코드 갤러리: 폼에 캡차가 미리 박혀 있는데 아직 코드를 안 받았으면
            // 제출하지 말고 캡차부터 띄운다 (헛제출 1회 방지).
            if (!req.captchaCode && tk.pageRan) {
                send({
                    type: "commentResult", req: req, ok: false, captcha: true,
                    captchaUrl: captchaUrlFor(tk.id || req.id, tk.pageRan),
                    ranCode: tk.pageRan
                });
                return;
            }
            httpPost("/ajax/access", "token_verify=com_submit", {}, req, function (accRes) {
                var acc;
                try { acc = JSON.parse(accRes); } catch (e) { acc = {}; }
                var blockKey = acc.Block_key || "";
                if (!blockKey) {
                    // access 단계에서 거부됨(대개 봇 판정) — 원문을 그대로 올려 진단
                    send({ type: "commentResult", req: req, ok: false,
                           message: "access 거부: " + (acc.cause || accRes || "").substring(0, 120) });
                    return;
                }
                try {
                    document.cookie = "cmtw_chk=" + blockKey + "; path=/";
                } catch (ce) {}

                var body = "comment_memo=" + enc(req.memo)
                        + "&comment_nick=" + enc(req.nick)
                        + "&comment_pw=" + enc(req.pw)
                        + "&mode=com_write"
                        + "&comment_no="
                        + "&id=" + enc(tk.id || req.id)
                        + "&no=" + enc(tk.no || req.no)
                        + "&best_chk=" + enc(tk.best_chk)
                        + "&subject=" + enc(tk.subject)
                        + "&board_id=" + enc(tk.board_id)
                        + "&reple_id=" + enc(tk.reple_id)
                        + "&cpage=1"
                        + "&con_key=" + enc(blockKey);
                if (tk.hideRobot) {
                    body += "&" + enc(tk.hideRobot) + "=1";
                }
                if (tk.use_gall_nickname) {
                    body += "&use_gall_nickname=" + enc(tk.use_gall_nickname);
                }
                if (req.captchaCode) {
                    body += "&captcha_code=" + enc(req.captchaCode)
                            + "&rand_code=" + enc(req.ranCode);
                }

                httpPost("/ajax/comment-write", body,
                        { "X-CSRF-TOKEN": tk.csrf }, req, function (writeRes) {
                    var out;
                    try { out = JSON.parse(writeRes); } catch (e) { out = {}; }
                    if (out.result == 1 || out.result === true || out.result === "true") {
                        send({ type: "commentResult", req: req, ok: true });
                        return;
                    }
                    var cause = out.cause || "댓글 등록 실패";
                    if (cause === "captcha" && out.ran_code) {
                        send({
                            type: "commentResult", req: req, ok: false, captcha: true,
                            captchaUrl: captchaUrlFor(tk.id || req.id, out.ran_code),
                            ranCode: out.ran_code
                        });
                    } else if (/캡차|코드|captcha|code/i.test(cause) && tk.pageRan) {
                        // 코드 요구인데 ran_code가 응답에 없으면 폼에 박힌 걸 쓴다
                        send({
                            type: "commentResult", req: req, ok: false, captcha: true,
                            captchaUrl: captchaUrlFor(tk.id || req.id, tk.pageRan),
                            ranCode: tk.pageRan
                        });
                    } else {
                        send({ type: "commentResult", req: req, ok: false,
                               message: cause + (out.result === undefined
                                       ? " [write원문: " + (writeRes || "").substring(0, 100) + "]" : "") });
                    }
                });
            });
        });
    }

    // ---- 게시글 작성 (제목/내용/사진) ----
    // 실제 모바일 write.min.js 흐름을 재현: 사진은 mupload로 업로드해 URL을
    // 본문에 넣고, /ajax/access(dc_check2) → /ajax/w_filter → writeForm 폼을
    // XHR POST로 제출한다. writeForm의 hidden 필드는 DOM으로 통째로 읽어
    // 그대로 실어 보내고 동적 값만 덮어쓴다.
    function htmlEscape(s) {
        return (s || "").replace(/&/g, "&amp;").replace(/</g, "&lt;")
                .replace(/>/g, "&gt;");
    }

    function dcimgHost(gallId) {
        var o = (gallId || "").replace("mi$", "").replace("pr$", "");
        if (/^[0-9a-fA-F]/.test(o)) {
            return "https://dcimg6.dcinside.co.kr/";
        }
        if (/^[g-mG-M]/.test(o)) {
            return "https://dcimg7.dcinside.co.kr/";
        }
        return "https://dcimg8.dcinside.co.kr/";
    }

    function b64ToBlob(b64, mime) {
        var bin = atob(b64);
        var len = bin.length;
        var arr = new Uint8Array(len);
        for (var i = 0; i < len; i++) {
            arr[i] = bin.charCodeAt(i);
        }
        return new Blob([arr], { type: mime || "image/jpeg" });
    }

    // 이미지 하나를 mupload에 올려 viewimageM URL을 콜백으로 돌려준다.
    function uploadImage(gallId, img, onDone, onErr) {
        var fd = new FormData();
        fd.append("id", gallId);
        try {
            fd.append("upload[]", b64ToBlob(img.b64, img.mime), img.name || "photo.jpg");
        } catch (e) {
            onErr("이미지 변환 실패: " + e);
            return;
        }
        var xhr = new XMLHttpRequest();
        var done = false;
        try {
            xhr.open("POST", "https://mupload.dcinside.com/upload_img.php", true);
            xhr.onreadystatechange = function () {
                if (xhr.readyState !== 4 || done) {
                    return;
                }
                done = true;
                if (xhr.status < 200 || xhr.status >= 400) {
                    onErr("업로드 HTTP " + xhr.status);
                    return;
                }
                var r;
                try { r = JSON.parse(xhr.responseText); } catch (e) { r = {}; }
                if (r.result == 1 && r.thumb && r.thumb.length > 0) {
                    // raw 이미지 번호(no) 배열을 넘긴다 — 본문 img src 구성용.
                    onDone(r.thumb);
                } else {
                    onErr((r.msg || "업로드 실패") + " [" + (xhr.responseText || "").substring(0, 80) + "]");
                }
            };
            xhr.send(fd);
        } catch (e) {
            if (!done) {
                done = true;
                onErr("업로드 요청 실패: " + e);
            }
        }
        window.setTimeout(function () {
            if (!done) {
                done = true;
                try { xhr.abort(); } catch (e2) {}
                onErr("업로드 시간 초과");
            }
        }, 45000);
    }

    function attrOf(tag, attr) {
        var m = new RegExp(attr + '\\s*=\\s*"([^"]*)"', "i").exec(tag)
                || new RegExp(attr + "\\s*=\\s*'([^']*)'", "i").exec(tag);
        return m ? m[1] : null;
    }

    // 구형 엔진의 DOM 파싱이 큰 폼의 히든 필드를 누락하는 경우가 있어
    // 원문 HTML을 정규식으로 훑어 input/textarea/select를 모두 모은다.
    function collectForm(html, formId) {
        formId = formId || "writeForm";
        // form action
        var formTag = new RegExp('<form\\b[^>]*id\\s*=\\s*["\']'
                + formId + '["\'][^>]*>', "i").exec(html || "");
        if (!formTag) {
            return null;
        }
        var action = attrOf(formTag[0], "action") || "";
        var info = { action: action, fields: {} };

        // 폼 내부 HTML만 스캔 (페이지의 다른 input 혼입 방지).
        var startIdx = formTag.index + formTag[0].length;
        var endIdx = html.indexOf("</form>", startIdx);
        var scope = endIdx >= 0 ? html.substring(startIdx, endIdx) : html.substring(startIdx);

        // input 태그 전부
        var inputRe = /<input\b[^>]*>/gi;
        var m;
        while ((m = inputRe.exec(scope)) !== null) {
            var tag = m[0];
            var name = attrOf(tag, "name");
            if (!name) {
                continue;
            }
            var type = (attrOf(tag, "type") || "text").toLowerCase();
            if (type === "file" || type === "submit" || type === "button"
                    || type === "image" || type === "reset") {
                continue;
            }
            if ((type === "checkbox" || type === "radio")
                    && !/\bchecked\b/i.test(tag)) {
                continue;
            }
            var val = attrOf(tag, "value");
            info.fields[name] = val != null ? val : "";
        }

        // textarea (값은 태그 사이 내용 — 우리가 memo 등으로 덮어씀)
        var taRe = /<textarea\b([^>]*)>([\s\S]*?)<\/textarea>/gi;
        while ((m = taRe.exec(scope)) !== null) {
            var tn = attrOf("<x " + m[1] + ">", "name");
            if (tn && !(tn in info.fields)) {
                info.fields[tn] = m[2] || "";
            }
        }

        // select (선택된 option 값)
        var selRe = /<select\b([^>]*)>([\s\S]*?)<\/select>/gi;
        while ((m = selRe.exec(scope)) !== null) {
            var sn = attrOf("<x " + m[1] + ">", "name");
            if (!sn || (sn in info.fields)) {
                continue;
            }
            var body = m[2] || "";
            var opt = /<option\b[^>]*\bselected\b[^>]*>/i.exec(body)
                    || /<option\b[^>]*>/i.exec(body);
            info.fields[sn] = opt ? (attrOf(opt[0], "value") || "") : "";
        }
        return info;
    }

    // 글쓰기 단계별 라벨드 XHR — 실패 시 단계/URL/상태를 그대로 보고한다.
    function wx(method, url, body, headers, req, stage, onOk) {
        var xhr = new XMLHttpRequest();
        var done = false;
        try {
            xhr.open(method, url, true);
            if (method === "POST") {
                xhr.setRequestHeader("Content-Type",
                        "application/x-www-form-urlencoded; charset=UTF-8");
            }
            xhr.setRequestHeader("X-Requested-With", "XMLHttpRequest");
            for (var k in headers) {
                if (headers.hasOwnProperty(k)) {
                    try { xhr.setRequestHeader(k, headers[k]); } catch (he) {}
                }
            }
            xhr.onreadystatechange = function () {
                if (xhr.readyState !== 4 || done) {
                    return;
                }
                done = true;
                if (xhr.status === 0) {
                    send({ type: "writeResult", req: req, ok: false,
                           message: stage + " HTTP 0 — " + url + " (크로스오리진/리다이렉트 추정)" });
                    return;
                }
                if (xhr.status < 200 || xhr.status >= 400) {
                    send({ type: "writeResult", req: req, ok: false,
                           message: stage + " HTTP " + xhr.status + " — " + url });
                    return;
                }
                try {
                    onOk(xhr.responseText || "", xhr.status, xhr.responseURL || "");
                } catch (e) {
                    send({ type: "writeResult", req: req, ok: false,
                           message: stage + " 처리오류: " + e });
                }
            };
            xhr.send(method === "POST" ? (body || "") : null);
        } catch (e) {
            if (!done) {
                done = true;
                send({ type: "writeResult", req: req, ok: false,
                       message: stage + " 요청실패: " + e + " — " + url });
            }
        }
        window.setTimeout(function () {
            if (!done) {
                done = true;
                try { xhr.abort(); } catch (e2) {}
                send({ type: "writeResult", req: req, ok: false,
                       message: stage + " 시간초과 — " + url });
            }
        }, 30000);
    }

    // 글쓰기 페이지의 캡차: 필드명이 댓글과 다르다 (#dcblock 입력 / #code ran).
    // 코드 갤러리는 폼에 캡차 이미지가 박혀 있다. {url, ran} 또는 null.
    function parseWriteCaptcha(html) {
        var url = attrFrom(html, '<img[^>]+src="([^"]*captcha/code[^"]*)"');
        if (!url) {
            return null;
        }
        var ran = attrFrom(html, 'id="code"[^>]*value="([^"]*)"')
                || attrFrom(html, 'name="code"[^>]*value="([^"]*)"')
                || attrFrom(html, 'value="([^"]*)"[^>]*id="code"')
                || attrFrom(html, 'dccode=([^&"]+)');
        return { url: url.replace(/&amp;/g, "&"), ran: ran };
    }

    function submitWrite(req, html, imgNos) {
        var tk = parsePostTokens(html);
        var form = collectForm(html);
        if (!form || !form.action) {
            // 진단: 폼을 못 찾으면 왜 그런지 원문 단서를 올린다.
            var hasForm = (html || "").indexOf("writeForm") >= 0;
            var snip = (html || "").replace(/\s+/g, " ").substring(0, 160);
            fail(req, "글쓰기 폼 없음 (writeForm발견=" + hasForm
                    + ", 로그인/마크업 확인) [" + snip + "]");
            return;
        }
        // 코드 갤러리: 아직 코드 안 받았으면 제출 말고 캡차부터 띄운다.
        if (!req.captchaCode) {
            var wc = parseWriteCaptcha(html);
            if (wc) {
                send({
                    type: "writeResult", req: req, ok: false, captcha: true,
                    captchaUrl: wc.url, ranCode: wc.ran
                });
                return;
            }
        }
        // 본문 HTML: summernote 에디터 출력과 동일한 <p> 블록 구조로 구성한다.
        // (서버가 에디터 콘텐츠로 인식해야 이미지를 이스케이프하지 않고 변환)
        // 이미지 먼저(각 <p>), 그 다음 텍스트 줄들(각 <p>).
        var imgHost = dcimgHost(req.id);
        var memo = "";
        for (var k = 0; k < imgNos.length; k++) {
            memo += '<p><img src="' + imgHost + 'viewimageM.php?no=' + imgNos[k] + '"></p>';
        }
        var lines = (req.memo || "").split(/\r\n|\r|\n/);
        for (var li2 = 0; li2 < lines.length; li2++) {
            var ln = htmlEscape(lines[li2]);
            memo += "<p>" + (ln.length > 0 ? ln : "<br>") + "</p>";
        }
        if (memo === "") {
            memo = "<p><br></p>";
        }

        // writeForm 필드 전체 + 동적 값 덮어쓰기
        var f = form.fields;
        f.subject = req.subject;
        f.memo = memo;
        if ("name" in f || req.nick) { f.name = req.nick; }
        if ("password" in f || req.pw) { f.password = req.pw; }
        if (req.captchaCode) {
            f.dcblock = req.captchaCode;   // 게시글 캡차 입력칸
            f.code = req.ranCode;
        }
        if (tk.hideRobot) { f.GEY3JWF = tk.hideRobot; }
        var action = form.action || ("/write/" + enc(req.id));
        var gallId = f.gall_id || req.id;
        var isMini = ("is_mini" in f) ? 1 : 0;
        var isPerson = ("is_person" in f) ? 1 : 0;

        wx("POST", "/ajax/access", "token_verify=dc_check2", {}, req, "access", function (accRes) {
            var acc;
            try { acc = JSON.parse(accRes); } catch (e) { acc = {}; }
            if (acc.msg == 44) {
                fail(req, "access 거부: " + (acc.data || accRes || "").toString().substring(0, 120));
                return;
            }
            if (acc.Block_key) { f.Block_key = acc.Block_key; }

            // w_filter (same-origin) — 실사이트가 제출 직전에 호출하는 콘텐츠
            // 검증. 응답을 읽을 수 있어 거부 사유가 그대로 드러난다.
            var wfBody = "subject=" + enc(req.subject)
                    + "&memo=" + enc(memo)
                    + "&id=" + enc(gallId)
                    + "&captcha_code=" + enc(req.captchaCode || "")
                    + "&rand_code=" + enc(req.ranCode || "")
                    + "&mode=" + enc(f.mode || "")
                    + "&is_mini=" + isMini
                    + "&is_person=" + isPerson
                    + "&nickname=" + enc(req.nick || "");
            wx("POST", "/ajax/w_filter", wfBody, { "X-CSRF-TOKEN": tk.csrf }, req, "w_filter",
                    function (wfRes) {
                var wf;
                try { wf = JSON.parse(wfRes); } catch (e) { wf = null; }
                if (wf && (wf.result == 0 || wf.result === false)) {
                    var wcR = parseWriteCaptcha(html);
                    if (/캡차|코드|captcha|code/i.test(wf.cause || "") && wcR) {
                        send({ type: "writeResult", req: req, ok: false, captcha: true,
                               captchaUrl: wcR.url, ranCode: wcR.ran });
                    } else {
                        send({ type: "writeResult", req: req, ok: false,
                               message: "등록 거부(w_filter): "
                                       + (wf.cause || wfRes || "").toString().substring(0, 200) });
                    }
                    return;
                }
                // 통과 → mupload write_new.php로 폼 navigation 제출.
                submitViaForm(req, action, f);
            });
        });
    }

    function submitViaForm(req, action, fields) {
        var host = document.body || document.documentElement;
        var ifr = document.getElementById("dc_write_iframe");
        if (!ifr) {
            ifr = document.createElement("iframe");
            ifr.id = "dc_write_iframe";
            ifr.name = "dc_write_iframe";
            ifr.style.display = "none";
            host.appendChild(ifr);
        }
        var form = document.createElement("form");
        form.method = "POST";
        form.action = action;
        form.target = "dc_write_iframe";
        try { form.acceptCharset = "UTF-8"; } catch (ce) {}
        form.style.display = "none";
        var fnames = [];
        for (var key in fields) {
            if (fields.hasOwnProperty(key)) {
                fnames.push(key);
                var inp = document.createElement("input");
                inp.type = "hidden";
                inp.name = key;
                inp.value = fields[key] == null ? "" : ("" + fields[key]);
                form.appendChild(inp);
            }
        }
        lastWriteFields = fnames.join(",");
        host.appendChild(form);

        send({ type: "writeProgress", req: req, message: "등록 전송 중…" });
        var settled = false;
        var submitted = false;

        // write_new.php는 성공 시 글 페이지(m.dcinside.com=same-origin)로
        // 리다이렉트하므로 iframe 내용을 읽어 성공/실패·서버메시지를 잡는다.
        // 실패로 mupload(cross-origin)에 머물면 읽기가 막혀(throw) 목록확인으로.
        ifr.onload = function () {
            if (!submitted || settled) {
                return;
            }
            var url = "";
            var txt = "";
            var readable = false;
            try {
                var w = ifr.contentWindow;
                url = w.location.href;
                if (url === "about:blank") {
                    return;
                }
                var d = w.document;
                readable = true;
                txt = (d.body ? (d.body.innerText || d.body.textContent || "") : "")
                        .replace(/\s+/g, " ").replace(/^\s+|\s+$/g, "");
            } catch (e) {
                readable = false;   // cross-origin (mupload 에러페이지 추정)
            }
            settled = true;
            var m = /\/board\/[^\/?#"']+\/([0-9]+)/.exec(url);
            if (m) {
                writeSuccess(req, m[1]);
            } else if (readable) {
                // same-origin인데 글이 아님 = 서버가 에러/알림 페이지를 준 것
                send({ type: "writeResult", req: req, ok: false,
                       message: "등록 거부 — " + (txt.substring(0, 200) || ("url=" + url)) });
            } else {
                // 못 읽음 → 목록에서 확인 (여기 걸리면 대개 실패)
                verifyWrite(req, 0, "제출응답 읽기불가(cross-origin)");
            }
        };
        try {
            submitted = true;
            form.submit();
        } catch (e) {
            settled = true;
            send({ type: "writeResult", req: req, ok: false,
                   message: "폼 제출 실패: " + e + " (action=" + action + ")" });
            return;
        }
        window.setTimeout(function () {
            if (!settled) {
                settled = true;
                verifyWrite(req, 0, "제출응답 없음(타임아웃)");
            }
        }, 12000);
    }

    // 등록 성공. 이미지 글이면 실제 글을 받아 이미지가 변환됐는지 진단한다.
    function writeSuccess(req, no) {
        var url = "/board/" + req.id + "/" + no;
        if (!req.images || req.images.length === 0) {
            send({ type: "writeResult", req: req, ok: true, url: url });
            return;
        }
        httpGet(url, req, function (html) {
            // 본문 영역(.thum-txtin)만 검사 — 광고/아이콘 이미지 오탐 방지.
            var bx = /class="[^"]*thum-txtin[^"]*"[\s\S]{0,4000}/i.exec(html);
            var body = bx ? bx[0] : html;
            var rawM = /viewimageM\.php/i.test(body);
            var esc = /&lt;img/i.test(body);
            var conv = ! rawM && ! esc
                    && (/viewimage\.php\?/i.test(body) || /data-fileno/i.test(body));
            if (conv) {
                send({ type: "writeResult", req: req, ok: true, url: url });
                return;
            }
            // 이미지가 변환 안 됨 — 저장된 마크업을 그대로 올려 원인 파악.
            var m = /(&lt;img[\s\S]{0,120})/i.exec(body)
                    || /(<img[^>]{0,160}>)/i.exec(body)
                    || /thum-txtin[\s\S]{0,200}/i.exec(body);
            var snip = m ? m[0].replace(/\s+/g, " ").substring(0, 200) : "(img 못찾음)";
            send({ type: "writeResult", req: req, ok: false,
                   url: url,
                   message: "글은 올라갔으나 이미지 미변환 esc=" + esc + " rawM=" + rawM
                           + " fields=[" + lastWriteFields + "] [" + snip + "]" });
        });
    }

    // 목록을 받아 방금 쓴 제목이 상단에 있으면 성공으로 판정한다.
    function verifyWrite(req, attempt, diag) {
        send({ type: "writeProgress", req: req, message: "등록 확인 중…" });
        httpGet("/board/" + enc(req.id), req, function (html) {
            var posts = parseList(html);
            var key = (req.subject || "").replace(/\s+/g, " ")
                    .replace(/^\s+|\s+$/g, "").substring(0, 18);
            var found = null;
            var lim = Math.min(posts.length, 8);
            for (var i = 0; i < lim; i++) {
                var ti = (posts[i].title || "").replace(/\s+/g, " ");
                if (key.length > 0 && ti.indexOf(key) >= 0) {
                    found = posts[i];
                    break;
                }
            }
            if (found) {
                writeSuccess(req, found.no);
            } else if (attempt < 2) {
                window.setTimeout(function () { verifyWrite(req, attempt + 1, diag); }, 1500);
            } else {
                send({ type: "writeResult", req: req, ok: false,
                       message: "등록 실패 — 목록에 없음 [" + (diag || "") + "]" });
            }
        });
    }

    function doWritePost(req) {
        var writePath = "/write/" + enc(req.id);
        setReferer(writePath);
        wx("GET", writePath, null, {}, req, "글쓰기페이지", function (html, st, furl) {
            var imgs = req.images || [];
            if (imgs.length === 0) {
                submitWrite(req, html, []);
                return;
            }
            // 사진들을 순서대로 업로드 (raw 이미지 no 수집)
            var imgNos = [];
            var idx = 0;
            function next() {
                if (idx >= imgs.length) {
                    submitWrite(req, html, imgNos);
                    return;
                }
                var cur = imgs[idx];
                send({ type: "writeProgress", req: req,
                       message: "사진 업로드 " + (idx + 1) + " / " + imgs.length });
                uploadImage(req.id, cur, function (u) {
                    for (var i = 0; i < u.length; i++) { imgNos.push(u[i]); }
                    idx++;
                    next();
                }, function (err) {
                    send({ type: "writeResult", req: req, ok: false,
                           message: "사진 업로드 실패: " + err });
                });
            }
            next();
        });
    }

    function doCommentDelete(req) {
        var postPath = "/board/" + enc(req.id) + "/" + enc(req.no);
        setReferer(postPath);
        httpGet(postPath, req, function (html) {
            var tk = parsePostTokens(html);
            httpPost("/ajax/access", "token_verify=com_submitDel", {}, req, function (accRes) {
                var acc;
                try { acc = JSON.parse(accRes); } catch (e) { acc = {}; }
                var blockKey = acc.Block_key || "";

                var body = "comment_no=" + enc(req.commentNo)
                        + "&_token="
                        + "&commentDel_pw=" + enc(req.pw)
                        + "&id=" + enc(tk.id || req.id)
                        + "&no=" + enc(tk.no || req.no)
                        + "&best_chk=" + enc(tk.best_chk)
                        + "&board_id=" + enc(tk.board_id)
                        + "&con_key=" + enc(blockKey);

                httpPost("/del/comment", body,
                        { "X-CSRF-TOKEN": tk.csrf }, req, function (delRes) {
                    var out;
                    try { out = JSON.parse(delRes); } catch (e) { out = {}; }
                    if (out.result == 1 || out.result === true || out.result === "true") {
                        send({ type: "commentDelResult", req: req, ok: true });
                    } else {
                        send({ type: "commentDelResult", req: req, ok: false,
                               message: out.cause || "삭제 실패 (비밀번호 확인)" });
                    }
                });
            });
        });
    }

    // 게시글 삭제 (게스트 글, 비밀번호). confirmpw 페이지의 board_pw_form을
    // 파싱 → /ajax/access(board_Del) → /del/board (con_key + board_pw).
    function doPostDelete(req) {
        var cpPath = "/confirmpw/board/" + enc(req.id) + "/" + enc(req.no) + "/?mode=del";
        setReferer(cpPath);
        httpGet(cpPath, req, function (html) {
            var tk = parsePostTokens(html);
            var form = collectForm(html, "board_pw_form");
            var f = (form && form.fields) ? form.fields : {};
            f.board_pw = req.pw;
            if (!("id" in f)) { f.id = req.id; }
            if (!("no" in f)) { f.no = req.no; }
            if (!("mode" in f)) { f.mode = "del"; }
            httpPost("/ajax/access", "token_verify=board_Del", {}, req, function (accRes) {
                var acc;
                try { acc = JSON.parse(accRes); } catch (e) { acc = {}; }
                var body = "";
                for (var k in f) {
                    if (f.hasOwnProperty(k)) {
                        body += (body ? "&" : "") + enc(k) + "=" + enc(f[k]);
                    }
                }
                body += "&con_key=" + enc(acc.Block_key || "");
                httpPost("/del/board", body, { "X-CSRF-TOKEN": tk.csrf }, req, function (delRes) {
                    var out;
                    try { out = JSON.parse(delRes); } catch (e) { out = {}; }
                    if (out.result == 1 || out.result === true || out.result === "true") {
                        send({ type: "postDelResult", req: req, ok: true });
                    } else {
                        send({ type: "postDelResult", req: req, ok: false,
                               message: (out.cause || "삭제 실패 (비밀번호 확인)")
                                       + " [" + (delRes || "").substring(0, 80) + "]" });
                    }
                });
            });
        });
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
            // .ginfo li = [말머리(옵션), 작성자, 시간/날짜, "조회 N", "추천 N"].
            // 갤러리마다 말머리 유무로 인덱스가 밀리므로 라벨/패턴으로 잡는다.
            var gWriter = "";
            var gWhen = "";
            var gViews = "";
            var gRec = "";
            var whenIdx = -1;
            for (var gi = 0; gi < info.length; gi++) {
                var gt = trimText(info[gi].textContent);
                if (gt.indexOf("조회") >= 0) {
                    gViews = digits(gt);
                } else if (gt.indexOf("추천") >= 0) {
                    gRec = digits(gt);
                } else if (whenIdx < 0
                        && /^(\d{1,2}:\d{2}|\d{2,4}[.\-]\d{1,2}([.\-]\d{1,2})?)$/.test(gt)) {
                    // 시간(HH:MM) 또는 날짜(YY.MM.DD 등)가 항목 전체와 일치할 때만.
                    // (닉네임의 IP "221.147"이 걸리지 않도록 앵커)
                    gWhen = gt;
                    whenIdx = gi;
                }
            }
            // 작성자 = 시간 바로 앞 항목 (없으면 첫 항목)
            if (whenIdx > 0) {
                gWriter = trimText(info[whenIdx - 1].textContent);
            } else if (info.length > 0) {
                gWriter = trimText(info[0].textContent);
            }
            posts.push({
                no: no,
                title: title,
                writer: gWriter,
                date: gWhen,
                views: gViews,
                recommend: gRec,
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
            c.no = row.getAttribute("no") || "";
            // data-type 2 = guest(비밀번호 삭제 가능), 0/1 = 고정닉/반고닉
            c.guest = row.getAttribute("data-type") === "2" ? 1 : 0;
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
                } else if (req.op === "comment") {
                    doCommentWrite(req);
                } else if (req.op === "commentDel") {
                    doCommentDelete(req);
                } else if (req.op === "postDel") {
                    doPostDelete(req);
                } else if (req.op === "write") {
                    doWritePost(req);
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
