import Foundation
@testable import MouseSpiderJS
import Testing

/// Records every request a stub spider makes and answers from a routing closure.
final class FixtureHTTP: @unchecked Sendable {
    struct Call: Sendable {
        var url: String
        var method: String
        var headers: [String: String]
        var body: String
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private let handler: (JSHTTPRequest) -> JSHTTPResponse

    init(handler: @escaping (JSHTTPRequest) -> JSHTTPResponse) {
        self.handler = handler
    }

    func handle(_ request: JSHTTPRequest) -> JSHTTPResponse {
        lock.lock()
        recorded.append(
            Call(
                url: request.url,
                method: request.method,
                headers: request.headers,
                body: String(decoding: request.body ?? Data(), as: UTF8.self)))
        lock.unlock()
        return handler(request)
    }

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}

@Suite("JS spider host")
struct JSSpiderTests {
    private static let catalogHTML = """
        <html><body>
        <div class="nav"><a href="/c/1">电影</a><a href="/c/2">剧集</a></div>
        <div class="list">
          <div class="item"><a href="/v/101.html"><span class="title">流浪地球</span><img class="pic" data-original="p101.jpg"></a></div>
          <div class="item"><a href="/v/102.html"><span class="title">三体</span><img class="pic" data-original="p102.jpg"></a></div>
        </div>
        </body></html>
        """

    private static let detailHTML = """
        <html><body><h1 class="vod-title">流浪地球</h1>
        <div class="episodes">
          <a href="/play/101/1.m3u8">第1集</a>
          <a href="/play/101/2.m3u8">第2集</a>
        </div></body></html>
        """

    private func parseObject(_ value: JSValue) throws -> [String: Any] {
        let text = try #require(value.toString())
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try #require(object as? [String: Any])
    }

    private func loadCryptoJS() throws -> String {
        let url = try #require(
            Bundle.module.url(forResource: "crypto-js.min", withExtension: "js", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test("HTML spider: list via pdfa/pdfh, detail via pd with relative URL join, playable result under 2s")
    func htmlCatalogSpider() throws {
        let script = #"""
            var HOST = 'https://spider.test';
            function homeContent() {
                var html = req(HOST + '/catalog.html').content;
                var items = pdfa(html, 'div.list .item');
                var list = [];
                for (var i = 0; i < items.length; i++) {
                    list.push({
                        vod_id: pdfh(items[i], 'a&&href').replace(/^.*\/v\//, '').replace(/\.html$/, ''),
                        vod_name: pdfh(items[i], '.title&&Text'),
                        vod_pic: pd(items[i], 'img&&data-original', HOST + '/img/')
                    });
                }
                var categories = [];
                var cats = pdfa(html, '.nav a');
                for (var j = 0; j < cats.length; j++) {
                    categories.push({ type_id: j + 1, type_name: pdfh(cats[j], 'a&&Text') });
                }
                return JSON.stringify({ class: categories, list: list });
            }
            function detailContent(ids) {
                var id = String(ids).split(',')[0];
                var html = req(HOST + '/v/' + id + '.html').content;
                var plays = pdfa(html, '.episodes a');
                var urls = [];
                for (var i = 0; i < plays.length; i++) {
                    urls.push(pdfh(plays[i], 'a&&Text') + '$' + pd(plays[i], 'a&&href', HOST));
                }
                return JSON.stringify({
                    list: [{ vod_id: id, vod_name: pdfh(html, '.vod-title&&Text'), vod_play_from: '线路一', vod_play_url: urls.join('#') }]
                });
            }
            function playerContent(flag, id) { return JSON.stringify({ url: id }); }
            """#
        let fixture = FixtureHTTP { request in
            let path = URLComponents(string: request.url)?.path ?? ""
            switch path {
            case "/catalog.html": return JSHTTPResponse(status: 200, body: Data(Self.catalogHTML.utf8))
            case "/v/101.html": return JSHTTPResponse(status: 200, body: Data(Self.detailHTML.utf8))
            default: return JSHTTPResponse(status: 404)
            }
        }
        let runtime = JSSpiderRuntime(siteKey: "catalog", http: { try fixture.handle($0) })
        let clock = ContinuousClock()
        let start = clock.now

        try runtime.evaluate(script, source: "html_catalog.js")
        let home = try parseObject(try runtime.call("homeContent"))
        let detail = try parseObject(try runtime.call("detailContent", ["101"]))
        let playValue = try runtime.call("playerContent", ["线路一", "https://spider.test/play/101/2.m3u8"])
        let elapsed = start.duration(to: clock.now)

        let categories = try #require(home["class"] as? [[String: Any]])
        #expect(categories.map { $0["type_name"] as? String } == ["电影", "剧集"])
        let list = try #require(home["list"] as? [[String: Any]])
        #expect(list.count == 2)
        #expect(list[0]["vod_id"] as? String == "101")
        #expect(list[0]["vod_name"] as? String == "流浪地球")
        #expect(list[0]["vod_pic"] as? String == "https://spider.test/img/p101.jpg")
        #expect(list[1]["vod_name"] as? String == "三体")

        let detailList = try #require(detail["list"] as? [[String: Any]])
        #expect(detailList[0]["vod_name"] as? String == "流浪地球")
        #expect(
            detailList[0]["vod_play_url"] as? String
                == "第1集$https://spider.test/play/101/1.m3u8#第2集$https://spider.test/play/101/2.m3u8")

        let play = try parseObject(playValue)
        #expect(play["url"] as? String == "https://spider.test/play/101/2.m3u8")
        #expect(fixture.calls.map(\.url) == ["https://spider.test/catalog.html", "https://spider.test/v/101.html"])
        #expect(fixture.calls.allSatisfy { $0.method == "GET" })
        #expect(elapsed < .seconds(2))
    }

    @Test("Signed API spider: CryptoJS MD5 and AES, GET with query and headers, playable result under 2s")
    func signedAPISpider() throws {
        let script = #"""
            var HOST = 'https://signed.test';
            var KEY = CryptoJS.enc.Utf8.parse('1234567890abcdef');
            var IV = CryptoJS.enc.Utf8.parse('abcdef1234567890');

            function smokeCrypto() {
                var md5 = CryptoJS.MD5('hello').toString();
                var payload = JSON.stringify({ id: 42, name: '星战' });
                var encrypted = CryptoJS.AES.encrypt(payload, KEY, { iv: IV, mode: CryptoJS.mode.CBC, padding: CryptoJS.pad.Pkcs7 }).toString();
                var decrypted = CryptoJS.AES.decrypt(encrypted, KEY, { iv: IV, mode: CryptoJS.mode.CBC, padding: CryptoJS.pad.Pkcs7 }).toString(CryptoJS.enc.Utf8);
                return md5 === '5d41402abc4b2a76b9719d911017c592' && decrypted === payload;
            }

            function playerContent(keyword) {
                var token = CryptoJS.AES.encrypt('mouse:' + keyword, KEY, { iv: IV, mode: CryptoJS.mode.CBC, padding: CryptoJS.pad.Pkcs7 }).toString();
                var sign = CryptoJS.MD5(keyword + ':salt').toString();
                var res = req(HOST + '/api/search?token=' + encodeURIComponent(token) + '&sign=' + sign, { headers: { 'X-Client': 'mouse-spike' } });
                var data = JSON.parse(res.content);
                return JSON.stringify({ url: data.play_url, ok: smokeCrypto(), code: res.code, sign: sign });
            }
            """#
        let fixture = FixtureHTTP { request in
            JSHTTPResponse(status: 200, body: Data(#"{"play_url":"https://cdn.signed.test/play/star.m3u8"}"#.utf8))
        }
        let runtime = JSSpiderRuntime(siteKey: "signed", http: { try fixture.handle($0) })
        let clock = ContinuousClock()
        let start = clock.now

        try runtime.evaluate(try loadCryptoJS(), source: "crypto-js.min.js")
        try runtime.evaluate(script, source: "crypto_sign.js")
        let result = try parseObject(try runtime.call("playerContent", ["星战"]))
        let elapsed = start.duration(to: clock.now)

        #expect(result["url"] as? String == "https://cdn.signed.test/play/star.m3u8")
        #expect(result["ok"] as? Bool == true, "CryptoJS MD5/AES known answers must hold")
        #expect(result["code"] as? Int == 200)
        #expect((result["sign"] as? String)?.count == 32)

        let call = try #require(fixture.calls.first)
        #expect(call.headers["X-Client"] == "mouse-spike")
        let query = try #require(URLComponents(string: call.url)?.queryItems)
        #expect(query.contains { $0.name == "token" && !($0.value ?? "").isEmpty })
        #expect(query.contains { $0.name == "sign" && ($0.value ?? "").count == 32 })
        #expect(elapsed < .seconds(2))
    }

    @Test("POST spider: JSON bodies, headers, local token cache and HTML results, under 2s")
    func localPostSpider() throws {
        let script = #"""
            var HOST = 'https://post.test';
            function searchContent(key) {
                var token = local.get('token');
                if (!token) {
                    var login = req(HOST + '/login', { method: 'post', data: { user: 'mouse', pass: 'spike' } });
                    token = JSON.parse(login.content).token;
                    local.set('token', token);
                }
                var res = req(HOST + '/search', { method: 'post', headers: { 'X-Token': token }, data: { wd: key } });
                var items = pdfa(res.content, 'ul.results li');
                var list = [];
                for (var i = 0; i < items.length; i++) {
                    list.push({
                        vod_name: pdfh(items[i], 'a&&Text'),
                        vod_id: pd(items[i], 'a&&href', HOST),
                        score: parseFloat(pdfh(items[i], '.score&&Text') || '0')
                    });
                }
                return JSON.stringify({ list: list, token: token });
            }
            function storedToken() { return local.get('token'); }
            """#
        let resultsHTML = """
            <ul class="results">
              <li><a href="/v/9">星战</a><span class="score">8.8</span></li>
              <li><a href="/v/10">星际穿越</a><span class="score">9.4</span></li>
            </ul>
            """
        let fixture = FixtureHTTP { request in
            let path = URLComponents(string: request.url)?.path ?? ""
            switch path {
            case "/login": return JSHTTPResponse(status: 200, body: Data(#"{"token":"tok-777"}"#.utf8))
            case "/search": return JSHTTPResponse(status: 200, body: Data(resultsHTML.utf8))
            default: return JSHTTPResponse(status: 404)
            }
        }
        let runtime = JSSpiderRuntime(siteKey: "post", http: { try fixture.handle($0) })
        let clock = ContinuousClock()
        let start = clock.now

        try runtime.evaluate(script, source: "local_post.js")
        let first = try parseObject(try runtime.call("searchContent", ["星战"]))
        let second = try parseObject(try runtime.call("searchContent", ["星际"]))
        let elapsed = start.duration(to: clock.now)

        let list = try #require(first["list"] as? [[String: Any]])
        #expect(list.count == 2)
        #expect(list[0]["vod_name"] as? String == "星战")
        #expect(list[0]["vod_id"] as? String == "https://post.test/v/9")
        #expect(list[0]["score"] as? Double == 8.8)
        #expect(first["token"] as? String == "tok-777")
        #expect(second["token"] as? String == "tok-777")

        let calls = fixture.calls
        #expect(calls.filter { $0.url.hasSuffix("/login") }.count == 1, "the cached token avoids a second login")
        #expect(calls.filter { $0.url.hasSuffix("/search") }.count == 2)
        #expect(calls.allSatisfy { $0.method == "POST" })
        #expect(calls.first { $0.url.hasSuffix("/login") }?.body.contains(#""user":"mouse""#) == true)
        #expect(calls.first { $0.url.hasSuffix("/search") }?.headers["X-Token"] == "tok-777")
        #expect(try runtime.call("storedToken").toString() == "tok-777")
        #expect(elapsed < .seconds(2))

        // The local store is passed in and out, so a fresh runtime starts with the saved token.
        let restored = JSSpiderRuntime(siteKey: "post", storage: ["token": "tok-777"], http: { try fixture.handle($0) })
        try restored.evaluate(script, source: "local_post.js")
        #expect(try restored.call("storedToken").toString() == "tok-777")
    }
}
