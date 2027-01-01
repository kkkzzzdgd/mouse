@testable import MouseCms
@testable import MouseModels
import Testing

/// Answers requests from a script and remembers what was asked.
///
/// Without a script, `handler` produces every response. With one, the body is chosen by the
/// `ac` query value (`*` matching anything else) and the keys used are recorded, which lets a
/// test assert the order of a fallback chain.
actor RecordingTransport: CMSTransport {
    private(set) var requests: [CMSRequest] = []
    private(set) var keysUsed: [String] = []
    private var handler: @Sendable (CMSRequest) async throws -> CMSResponse
    private let script: [String: String]

    init(handler: @Sendable @escaping (CMSRequest) async throws -> CMSResponse) {
        self.handler = handler
        script = [:]
    }

    init(script: [String: String]) {
        handler = { _ in CMSResponse(url: "", body: "") }
        self.script = script
    }

    func fetch(_ request: CMSRequest) async throws -> CMSResponse {
        requests.append(request)
        guard !script.isEmpty else { return try await handler(request) }
        // Look-ups by id (details, posters) answer differently from listings, so they get their own key.
        let query = CMSFixtures.query(of: request.url)
        let key =
            query["ids"] != nil && script["ids"] != nil
            ? "ids" : (query["ac"].flatMap { script[$0] != nil ? $0 : nil } ?? "*")
        keysUsed.append(key)
        guard let body = script[key] else { throw CMSError.transport("404") }
        return CMSResponse(url: request.url, body: body)
    }

    /// The URLs requested so far.
    var urls: [String] { requests.map(\.url) }
}

enum CMSFixtures {
    static let api = "https://cms.example.test/api.php/provide/vod/"

    static let home = """
        {"code":1,"msg":"数据列表","page":1,"pagecount":1,"limit":"20","total":2,"siteicon":"https://cms.example.test/logo.png",
         "class":[{"type_id":1,"type_name":"电影"},{"type_id":2,"type_name":"剧集"},{"type_id":3,"type_name":"综艺"}],
         "filters":{"1":[{"key":"year","name":"年份","value":[{"n":"全部","v":""},{"n":"2024","v":"2024"}]}]},
         "list":[{"vod_id":1,"vod_name":"甲","vod_pic":"https://img.example.test/1.jpg","vod_remarks":"HD","type_name":"电影"},
                 {"vod_id":2,"vod_name":"乙","vod_pic":"https://img.example.test/2.jpg","vod_remarks":"更新至3集","type_name":"剧集"}]}
        """

    static let category = """
        {"code":1,"msg":"数据列表","page":2,"pagecount":50,"limit":"20","total":988,
         "list":[{"vod_id":23145,"vod_name":"示例电影","type_id":6,"type_name":"动作片","vod_en":"Example","type_id_1":4,
                  "vod_pic":"https://img.example.test/23145.jpg","vod_remarks":"HD","vod_year":"2023","vod_area":"美国",
                  "vod_actor":"A,B","vod_director":"C","vod_content":"剧情简介","vod_douban_id":"3545852","vod_score":"8.2",
                  "vod_play_from":"qiyi$$$qq","vod_play_url":"第1集$https://v.example.test/1.m3u8#第2集$https://v.example.test/2.m3u8$$$正片$https://v2.example.test/1.m3u8"},
                 {"vod_id":23146,"vod_name":"另一部","vod_pic":"","vod_remarks":"第2集"}]}
        """

    static let searchWithoutPosters = """
        {"code":1,"page":1,"pagecount":1,"limit":"20","total":2,
         "list":[{"vod_id":7,"vod_name":"甲乙丙","vod_pic":"","vod_remarks":"HD"},{"vod_id":8,"vod_name":"丁","vod_pic":"https://img.example.test/8.jpg"}]}
        """

    static let detail = """
        {"code":1,"msg":"数据列表","page":1,"pagecount":1,"limit":"20","total":1,
         "list":[{"vod_id":23145,"vod_name":"示例电影","vod_pic":"https://img.example.test/23145.jpg","type_name":"动作片","vod_year":"2023",
                  "vod_content":"<p>剧情简介</p>","vod_play_from":"qiyi$$$qq",
                  "vod_play_url":"第1集$https://v.example.test/1.m3u8#第2集$https://v.example.test/2.m3u8$$$正片$https://v2.example.test/1.m3u8"}]}
        """

    static let xmlList = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="5.1">
        <list page="1" pagecount="3" pagesize="20" total="45">
        <video><last>2024-05-01</last><id>1001</id><tid>1</tid><name><![CDATA[XML 电影]]></name><type>动作片</type>
        <pic>https://img.example.test/1001.jpg</pic><lang>英语</lang><area>美国</area><year>2024</year><state>1</state>
        <note><![CDATA[HD中字]]></note><actor>甲 / 乙</actor><director>丙</director>
        <dl><dd flag="qiyi"><![CDATA[第01集$http://v.example.test/1.m3u8#第02集$http://v.example.test/2.m3u8]]></dd></dl>
        <des><![CDATA[简介 & 更多 <i>细节</i>]]></des></video>
        <video><id>1002</id><name><![CDATA[没有备注的]]></name><pic>https://img.example.test/1002.jpg</pic><type>喜剧片</type><state>0</state></video>
        <class><ty id="1">电影</ty><ty id="2">电视剧</ty><ty>没有 id</ty></class>
        </list>
        </rss>
        """

    static let xmlDetail = """
        <rss><list page="1" pagecount="1" pagesize="1" total="1"><video><last id="1001"><name><![CDATA[XML 电影]]></name><type>动作片</type>
        <pic>https://img.example.test/1001.jpg</pic><year>2024</year><actor>甲</actor><director>丙</director><vod_douban_id>1234567</vod_douban_id>
        <dl><dd flag="qiyi"><![CDATA[第01集$http://v.example.test/1.m3u8#第02集$http://v.example.test/2.m3u8]]></dd>
        <dd flag="qq"><![CDATA[正片$http://v2.example.test/1.m3u8]]></dd></dl><des><![CDATA[详情简介]]></des></last></video></list></rss>
        """

    static let htmlError = """
        <html><head><title>503 Service Temporarily Unavailable</title></head><body><center><h1>503 Service Temporarily Unavailable</h1></center></body></html>
        """

    static func headers(_ values: [String: String]) -> HTTPHeaders {
        var headers = HTTPHeaders()
        for (name, value) in values.sorted(by: { $0.key < $1.key }) {
            headers.set(value, for: HTTPHeaders.Name(name), policy: .allowNonASCII)
        }
        return headers
    }

    static func site(
        _ key: String = "s", type: SiteType = .jsonCMS, api: String = api, ext: String? = nil,
        categories: [String] = [],
        header: [String: String] = [:]
    ) -> Site {
        Site(
            key: SiteKey(key), name: "站点", type: type, api: api, ext: ext, categories: categories,
            header: headers(header))
    }

    /// The query of a URL as `name → value`, decoded.
    static func query(of url: String) -> [String: String] {
        guard let mark = url.firstIndex(of: "?") else { return [:] }
        var result: [String: String] = [:]
        for pair in String(url[url.index(after: mark)...]).splitting(on: "&") {
            let parts = pair.splitting(on: "=")
            result[PercentEncoding.decodeQueryComponent(parts[0])] = PercentEncoding.decodeQueryComponent(
                parts.count > 1 ? parts[1] : "")
        }
        return result
    }
}

@Suite("CMS request building")
struct CMSRequestTests {
    @Test(arguments: [
        ("https://x.example.test/api.php/provide/vod/", "https://x.example.test/api.php/provide/vod/?ac=detail&t=1"),
        ("https://x.example.test/api.php/provide/vod/?", "https://x.example.test/api.php/provide/vod/?ac=detail&t=1"),
        ("https://x.example.test/api.php/provide/vod/?&", "https://x.example.test/api.php/provide/vod/?ac=detail&t=1"),
        (
            "https://x.example.test/api.php/provide/vod/?at=xml",
            "https://x.example.test/api.php/provide/vod/?at=xml&ac=detail&t=1"
        ),
        ("  https://x.example.test/api  ", "https://x.example.test/api?ac=detail&t=1"),
    ])
    func joins(api: String, expected: String) {
        #expect(CMSURL.build(api: api, query: [("ac", "detail"), ("t", "1")]) == expected)
    }

    @Test("Values are percent-encoded; an empty query leaves the address alone")
    func encoding() {
        let url = CMSURL.build(api: "https://x/", query: [("wd", "流浪 地球&2"), ("f", #"{"class":"喜剧"}"#), ("t", "6")])
        #expect(
            url
                == "https://x/?wd=%E6%B5%81%E6%B5%AA%20%E5%9C%B0%E7%90%83%262&f=%7B%22class%22%3A%22%E5%96%9C%E5%89%A7%22%7D&t=6"
        )
        #expect(CMSURL.build(api: "https://x/vod/?", query: []) == "https://x/vod/")
        #expect(PercentEncoding.decodeQueryComponent("a%20b%2Fc+d%3D") == "a b/c d=")
        #expect(PercentEncoding.decodeQueryComponent("100%+ok") == "100% ok", "a stray % stays")
    }
}

@Suite("XML reader")
struct MiniXMLTests {
    @Test("Elements, attributes, CDATA and entities")
    func elements() throws {
        let root = try #require(
            XMLDocument.parse(
                """
                <?xml version="1.0"?><!DOCTYPE rss [ <!ENTITY x "y"> ]>
                <!-- comment -->
                <rss version='5.1' flag="a&amp;b">
                  <list page="1"><video><id>1</id><name><![CDATA[A & B <b>raw</b>]]></name><pic src="p.jpg"/></video></list>
                  <tail>trailing</tail>
                </rss>
                """))
        #expect(root.name == "rss")
        #expect(root.attribute("VERSION") == "5.1" && root.attribute("flag") == "a&b")
        let list = try #require(root.first(named: "list"))
        #expect(list.attribute("page") == "1" && list.text == "")
        let video = try #require(list.first(named: "video"))
        #expect(video.text(of: "id") == "1")
        #expect(video.text(of: "name") == "A & B <b>raw</b>")
        #expect(
            video.first(named: "pic")?.attribute("src") == "p.jpg"
                && video.first(named: "pic")?.children.isEmpty == true)
        #expect(root.text(of: "tail") == "trailing")
        #expect(root.all(named: "nothing").isEmpty)
    }

    @Test("Broken markup is recovered from")
    func lenient() throws {
        let root = try #require(XMLDocument.parse("<a><b>1</b><c>2</c></b><d>3</d>"))
        #expect(root.name == "a")
        #expect(root.children.map(\.name) == ["b", "c", "d"], "implicitly closed and unclosed elements are kept")
        #expect(root.text(of: "c") == "2" && root.text(of: "d") == "3")

        let stray = try #require(XMLDocument.parse("<a>price < 5 and <b>x</b></a>"))
        #expect(stray.text(of: "b") == "x")
        #expect(XMLDocument.parse("<1>no</1>") == nil)
        #expect(XMLDocument.parse("just text") == nil)
        let many = try #require(XMLDocument.parse("<a/><b/>"))
        #expect(many.name == "#document" && many.children.map(\.name) == ["a", "b"])
    }

    @Test("Entities decode, unknown ones stay")
    func entities() {
        #expect(
            XMLDocument.decodeEntities("&lt;b&gt; &quot;x&quot; &apos;y&apos; &#65;&#x42; &unknown; &amp")
                == #"<b> "x" 'y' AB &unknown; &amp"#)
    }
}

@Suite("CMS response parsing")
struct CMSResponseParserTests {
    let site = CMSFixtures.site()

    @Test("JSON list pages")
    func jsonPages() throws {
        let page = CMSResponseParser.page(CMSFixtures.category, site: site)
        #expect(page.page == 2 && page.pageCount == 50 && page.total == 988 && page.pageSize == 20 && page.hasMore)
        #expect(page.categories.isEmpty && page.filters.isEmpty)
        let first = try #require(page.list.first)
        #expect(
            first
                == VodItem(
                    id: "23145", name: "示例电影", pic: "https://img.example.test/23145.jpg", remarks: "HD", year: "2023",
                    area: "美国", actor: "A,B", director: "C", content: "剧情简介", typeName: "动作片", score: "8.2",
                    doubanID: "3545852", siteKey: SiteKey("s"), siteName: "站点"))
        #expect(page.list[1].pic.isEmpty && page.list[1].remarks == "第2集")

        let home = CMSResponseParser.page(CMSFixtures.home, site: site)
        #expect(home.categories.map(\.name) == ["电影", "剧集", "综艺"])
        #expect(home.filters["1"]?.first?.name == "年份")
        #expect(home.siteIcon == "https://cms.example.test/logo.png")
        #expect(home.list.count == 2 && !home.hasMore)
    }

    @Test("XML list pages")
    func xmlPages() throws {
        let page = CMSResponseParser.page(CMSFixtures.xmlList, site: site)
        #expect(page.page == 1 && page.pageCount == 3 && page.total == 45 && page.pageSize == 20)
        #expect(page.categories == [VodCategory(id: "1", name: "电影"), VodCategory(id: "2", name: "电视剧")])
        let first = try #require(page.list.first)
        #expect(
            first
                == VodItem(
                    id: "1001", name: "XML 电影", pic: "https://img.example.test/1001.jpg", remarks: "HD中字", year: "2024",
                    area: "美国", actor: "甲 / 乙", director: "丙", content: "简介 & 更多 <i>细节</i>", typeName: "动作片",
                    siteKey: SiteKey("s"), siteName: "站点"))
        #expect(page.list[1].remarks == nil, "a 0 state is not a note")
    }

    @Test("Details in both formats")
    func details() throws {
        let json = try #require(CMSResponseParser.detail(CMSFixtures.detail, site: site))
        #expect(json.item.name == "示例电影")
        #expect(
            json.sources
                == [
                    PlayFrom(
                        flag: "qiyi",
                        episodes: [
                            Episode(name: "第1集", url: "https://v.example.test/1.m3u8"),
                            Episode(name: "第2集", url: "https://v.example.test/2.m3u8"),
                        ]),
                    PlayFrom(flag: "qq", episodes: [Episode(name: "正片", url: "https://v2.example.test/1.m3u8")]),
                ])

        let xml = try #require(CMSResponseParser.detail(CMSFixtures.xmlDetail, site: site))
        #expect(
            xml.item.id == "1001" && xml.item.name == "XML 电影" && xml.item.year == "2024"
                && xml.item.doubanID == "1234567")
        #expect(xml.item.content == "详情简介" && xml.item.siteKey == SiteKey("s"))
        #expect(xml.sources.map(\.flag) == ["qiyi", "qq"])
        #expect(xml.sources[0].episodes.map(\.name) == ["第01集", "第02集"])

        #expect(CMSResponseParser.detail(#"{"code":1,"list":[]}"#, site: site) == nil)
        #expect(CMSResponseParser.detail(CMSFixtures.htmlError, site: site) == nil)
    }

    @Test("Messy JSON bodies")
    func messyBodies() {
        #expect(CMSResponseParser.json("\u{FEFF} {\"a\":1}\n") == .object(["a": .int(1)]))
        #expect(CMSResponseParser.json("callback({\"a\":[1,2]});") == .object(["a": .array([.int(1), .int(2)])]))
        #expect(CMSResponseParser.json("<html>{&quot;code&quot;:1}</html>") == .object(["code": .int(1)]))
        #expect(
            CMSResponseParser.json("<html><body>{\"code\":1,\"list\":[]}</body></html>")
                == .object(["code": .int(1), "list": .array([])]))
        #expect(CMSResponseParser.json(CMSFixtures.htmlError) == nil)
        #expect(CMSResponseParser.json("") == nil)
        #expect(CMSResponseParser.page(CMSFixtures.htmlError, site: site) == .empty)
        #expect(CMSResponseParser.page("", site: site) == .empty)
    }
}
