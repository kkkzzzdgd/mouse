@testable import MouseCms
@testable import MouseModels
import Testing

@Suite("CMS client")
struct CMSClientTests {
    private typealias Fixtures = CMSFixtures

    private func url(_ transport: RecordingTransport, _ index: Int) async -> String {
        await transport.urls[index]
    }

    private func query(_ transport: RecordingTransport, _ index: Int) async -> [String: String] {
        Fixtures.query(of: await url(transport, index))
    }

    private func count(_ transport: RecordingTransport) async -> Int {
        await transport.urls.count
    }

    @Test("Endpoints and extend parameters")
    func endpoints() {
        #expect(CMSClient.endpoint(for: Fixtures.site()) == Fixtures.api)
        #expect(CMSClient.extendParameter(for: Fixtures.site()) == nil)
        let extended = Fixtures.site(
            "t4", type: .extendedCMS, api: "https://t4.example.test/api", ext: "https://cfg.example.test/drpy.json")
        #expect(
            CMSClient.endpoint(for: extended) == "https://t4.example.test/api"
                && CMSClient.extendParameter(for: extended) == "https://cfg.example.test/drpy.json")
        let cspDirect = Fixtures.site(
            "d", type: .spider, api: "csp_AppYsV2", ext: "https://app.example.test/api.php/provide/vod/")
        #expect(
            CMSClient.endpoint(for: cspDirect) == "https://app.example.test/api.php/provide/vod/"
                && CMSClient.extendParameter(for: cspDirect) == nil)
        let cspJSON = Fixtures.site(
            "j", type: .spider, api: "csp_XBPQ", ext: #"{"url":"https://x.example.test/vod/","cat":"y"}"#)
        #expect(CMSClient.endpoint(for: cspJSON) == "https://x.example.test/vod/")
        let plain = Fixtures.site("p", type: .jsonCMS, ext: "abc123")
        #expect(CMSClient.extendParameter(for: plain) == "abc123", "a non-address ext is passed through")
        let spider = Fixtures.site("z", type: .spider, api: "csp_XPath", ext: "./rules.json")
        #expect(CMSClient.endpoint(for: spider) == nil && !CMSClient.supports(spider))
    }

    @Test("Home: headers, first-try success and category restriction")
    func home() async throws {
        let transport = RecordingTransport { CMSResponse(url: $0.url, body: Fixtures.home) }
        let site = Fixtures.site(
            categories: ["剧集", "综艺", "不存在"], header: ["Referer": "https://r.example.test/", "User-Agent": "SiteUA"])
        let result = try await CMSClient(transport: transport).home(site)
        #expect(result.categories.map(\.name) == ["剧集", "综艺"], "the site's declared subset wins when it matches")
        #expect(result.list.count == 2 && result.siteIcon == "https://cms.example.test/logo.png")
        #expect(await count(transport) == 1)
        #expect(await url(transport, 0) == "https://cms.example.test/api.php/provide/vod/")
        let sent = await transport.requests[0]
        #expect(sent.headers[.userAgent] == "SiteUA" && sent.headers[.referer] == "https://r.example.test/")
        #expect(sent.headers[.accept] == "application/json, text/xml, application/xml, text/html, */*")
    }

    @Test("Home: falls back through ac=videolist to ac=detail")
    func homeFallbacks() async throws {
        let transport = RecordingTransport(script: [
            "*": #"{"code":1,"msg":"ok"}"#,
            "videolist": #"{"code":1,"class":[],"list":[]}"#,
            "detail": #"{"code":1,"class":[{"type_id":1,"type_name":"电影"}],"list":[{"vod_id":9,"vod_name":"丙"}]}"#,
        ])
        let result = try await CMSClient(transport: transport).home(Fixtures.site())
        #expect(result.categories.map(\.name) == ["电影"] && result.list.map(\.name) == ["丙"])
        #expect(await transport.keysUsed == ["*", "videolist", "detail"])
        #expect(await query(transport, 1) == ["ac": "videolist", "pg": "1"])
        #expect(await query(transport, 2) == ["ac": "detail", "pg": "1"])
    }

    @Test("Home of an XML site never asks for detail; type 4 sends filter and extend")
    func homeVariants() async throws {
        let xml = RecordingTransport { _ in CMSResponse(url: "", body: #"{"code":1}"#) }
        _ = try await CMSClient(transport: xml).home(Fixtures.site("x", type: .xmlCMS))
        #expect(await count(xml) == 2, "plain, then ac=videolist")
        #expect(await query(xml, 1) == ["ac": "videolist", "pg": "1"])

        let extended = RecordingTransport { _ in
            CMSResponse(url: "", body: #"{"code":1,"list":[{"id":"1","name":"a"}]}"#)
        }
        _ = try await CMSClient(transport: extended).home(
            Fixtures.site(
                "t4", type: .extendedCMS, api: "https://t4.example.test/api", ext: "https://cfg.example.test/x.json"))
        #expect(await count(extended) == 1)
        #expect(await query(extended, 0) == ["filter": "1", "extend": "https://cfg.example.test/x.json"])
    }

    @Test("Category: filters, page clamp and the fallback chain")
    func category() async throws {
        let transport = RecordingTransport(script: [
            "detail": #"{"code":1,"list":[]}"#,
            "videolist": #"{"code":1,"list":[]}"#,
            "*": #"{"code":1,"page":3,"pagecount":9,"list":[{"vod_id":1,"vod_name":"a"}]}"#,
        ])
        let result = try await CMSClient(transport: transport).category(
            Fixtures.site(ext: "ext-text"), id: "6", page: 0, filters: ["year": "2024", "class": "喜剧"])
        #expect(result.list.map(\.name) == ["a"] && result.page == 3 && result.hasMore)
        #expect(await transport.keysUsed == ["detail", "videolist", "*"])
        #expect(
            await query(transport, 0)
                == ["ac": "detail", "t": "6", "pg": "1", "extend": "ext-text", "f": #"{"class":"喜剧","year":"2024"}"#])
        #expect(
            await query(transport, 2)
                == ["t": "6", "pg": "1", "extend": "ext-text", "f": #"{"class":"喜剧","year":"2024"}"#])
    }

    @Test("Category of XML and type-4 sites")
    func categoryVariants() async throws {
        let xml = RecordingTransport { _ in CMSResponse(url: "", body: Fixtures.xmlList) }
        let xmlResult = try await CMSClient(transport: xml).category(
            Fixtures.site("x", type: .xmlCMS), id: "1", page: 2, filters: ["year": "2024"])
        #expect(xmlResult.list.count == 2)
        #expect(await query(xml, 0) == ["ac": "videolist", "t": "1", "pg": "2"], "XML sites ignore filters")

        let extended = RecordingTransport { _ in CMSResponse(url: "", body: Fixtures.category) }
        let result = try await CMSClient(transport: extended).category(
            Fixtures.site("t4", type: .extendedCMS, api: "https://t4.example.test/api", ext: "cfg"), id: "2", page: 1,
            filters: ["year": "2024"])
        #expect(result.list.count == 2)
        let query = await query(extended, 0)
        #expect(
            query["ext"] == Base64.encode(Array(#"{"year":"2024"}"#.utf8)) && query["extend"] == "cfg"
                && query["filter"] == "true")
    }

    @Test("Detail: found, retried with id, or reported missing")
    func detail() async throws {
        let working = RecordingTransport { _ in CMSResponse(url: "", body: Fixtures.detail) }
        let found = try await CMSClient(transport: working).detail(Fixtures.site(), id: "23145")
        #expect(found.sources.count == 2 && found.item.siteKey == SiteKey("s"))
        #expect(await query(working, 0) == ["ac": "detail", "ids": "23145"])

        let retry = RecordingTransport(script: ["ids": #"{"code":1,"list":[]}"#, "detail": Fixtures.detail])
        let second = try await CMSClient(transport: retry).detail(Fixtures.site(), id: "23145")
        #expect(second.item.name == "示例电影")
        #expect(await retry.keysUsed == ["ids", "detail"])
        #expect(await count(retry) == 2)
        #expect(await query(retry, 1) == ["ac": "detail", "id": "23145"])

        let xml = RecordingTransport { _ in CMSResponse(url: "", body: Fixtures.xmlDetail) }
        let xmlDetail = try await CMSClient(transport: xml).detail(Fixtures.site("x", type: .xmlCMS), id: "1001")
        #expect(xmlDetail.sources.map(\.flag) == ["qiyi", "qq"])
        #expect(await query(xml, 0) == ["ac": "videolist", "ids": "1001"])

        let missing = RecordingTransport { _ in CMSResponse(url: "", body: #"{"code":0,"list":[]}"#) }
        await #expect(throws: CMSError.notFound("4040")) {
            _ = try await CMSClient(transport: missing).detail(Fixtures.site(), id: "4040")
        }
        let extended = RecordingTransport { _ in CMSResponse(url: "", body: "{}") }
        await #expect(throws: CMSError.notFound("1")) {
            _ = try await CMSClient(transport: extended).detail(
                Fixtures.site("t4", type: .extendedCMS, api: "https://t/api"), id: "1")
        }
        #expect(await count(extended) == 1, "type 4 does not retry")
    }

    @Test("Search: fallbacks, poster fill-in and blank keywords")
    func search() async throws {
        let transport = RecordingTransport(script: [
            "*": #"{"code":1,"list":[]}"#,
            "detail": Fixtures.searchWithoutPosters,
            "ids": #"{"code":1,"list":[{"vod_id":7,"vod_name":"甲乙丙","vod_pic":"https://img.example.test/7.jpg"}]}"#,
            "videolist": "should not be reached",
        ])
        let result = try await CMSClient(transport: transport).search(Fixtures.site(), keyword: "  流浪 地球 ")
        #expect(result.list.map(\.pic) == ["https://img.example.test/7.jpg", "https://img.example.test/8.jpg"])
        #expect(await transport.keysUsed == ["*", "detail", "ids"])
        #expect(
            await url(transport, 0)
                == "https://cms.example.test/api.php/provide/vod/?wd=%E6%B5%81%E6%B5%AA%20%E5%9C%B0%E7%90%83&pg=1")
        #expect(await query(transport, 1) == ["ac": "detail", "wd": "流浪 地球", "pg": "1"])
        #expect(await query(transport, 2) == ["ac": "detail", "ids": "7"], "only the ids without a poster are fetched")

        let blank = RecordingTransport { _ in CMSResponse(url: "", body: "") }
        #expect(try await CMSClient(transport: blank).search(Fixtures.site(), keyword: "   ") == .empty)
        #expect(await count(blank) == 0)

        let xml = RecordingTransport { _ in CMSResponse(url: "", body: Fixtures.xmlList) }
        _ = try await CMSClient(transport: xml).search(Fixtures.site("x", type: .xmlCMS), keyword: "k")
        #expect(await query(xml, 0) == ["wd": "k", "pg": "1"], "XML sites search without ac first")
    }

    @Test("Type-4 play resolves through the endpoint")
    func play() async throws {
        let transport = RecordingTransport { _ in
            CMSResponse(
                url: "",
                body:
                    #"{"code":1,"url":"https://v.example.test/hls/index.m3u8","parse":0,"header":{"User-Agent":"T4"}}"#)
        }
        let result = try await CMSClient(transport: transport).play(
            Fixtures.site("t4", type: .extendedCMS, api: "https://t4.example.test/api", ext: "cfg"), flag: "qiyi",
            id: "ep-12")
        #expect(
            result
                == PlayResult(
                    url: "https://v.example.test/hls/index.m3u8", header: Fixtures.headers(["User-Agent": "T4"]),
                    parse: false))
        #expect(await query(transport, 0) == ["play": "ep-12", "flag": "qiyi", "extend": "cfg"])
    }

    @Test("Failures are reported, and sites without endpoints never make a request")
    func failures() async throws {
        let failing = RecordingTransport { _ in throw CMSError.transport("timeout") }
        await #expect(throws: CMSError.transport("timeout")) {
            _ = try await CMSClient(transport: failing).category(Fixtures.site(), id: "1", page: 1)
        }
        #expect(await count(failing) == 1, "a transport error is not retried with other spellings")

        struct Boom: Error {}
        let other = RecordingTransport { _ in throw Boom() }
        await #expect(throws: CMSError.transport("Boom()")) {
            _ = try await CMSClient(transport: other).search(Fixtures.site(), keyword: "k")
        }

        let idle = RecordingTransport { _ in CMSResponse(url: "", body: "") }
        let unsupported = Fixtures.site("z", type: .spider, api: "csp_XPath", ext: "./rules.json")
        await #expect(throws: CMSError.noEndpoint("z")) { _ = try await CMSClient(transport: idle).home(unsupported) }
        await #expect(throws: CMSError.noEndpoint("z")) {
            _ = try await CMSClient(transport: idle).detail(unsupported, id: "1")
        }
        await #expect(throws: CMSError.noEndpoint("z")) {
            _ = try await CMSClient(transport: idle).category(unsupported, id: "1", page: 1)
        }
        await #expect(throws: CMSError.noEndpoint("z")) {
            _ = try await CMSClient(transport: idle).search(unsupported, keyword: "k")
        }
        await #expect(throws: CMSError.noEndpoint("s")) {
            _ = try await CMSClient(transport: idle).play(Fixtures.site(), flag: "f", id: "1")
        }
        #expect(await count(idle) == 0)
    }
}
