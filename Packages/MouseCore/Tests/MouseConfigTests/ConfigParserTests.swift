@testable import MouseConfig
@testable import MouseModels
import Testing

@Suite("Config parser")
struct ConfigParserTests {
    private static let base = ConfigBase(url: "https://example.test/dir/sub/config.json")

    @Test("VOD subscription: classification and relative addresses")
    func vod() throws {
        let text = """
            {
              "spider": "./jar/spider.jar;md5;abc",
              "wallpaper": "https://img.example.test/wp.jpg",
              "header": {"User-Agent": "Mouse/1.0", "Referer": "https://example.test/"},
              "sites": [
                {"key":"csp_A","type":3,"api":"csp_A","ext":{"userScript":"./u.js","text":"./not-an-address"},"jar":"jar/custom.jar"},
                {"key":"js","type":3,"api":"./js/drpy2.min.js;md5;def","ext":"./cfg/x.json"},
                {"key":"cms","type":1,"api":"https://cms.example.test/api.php/provide/vod/","header":{"Referer":"https://cms.example.test/"},"playUrl":"json:./parse.html?url="},
                {"key":"xbpq","type":3,"api":"csp_XBPQ","ext":"分类url:http://x/{cateId}\\n片库url:./relative"}
              ],
              "parses": [{"name":"p","type":1,"url":"./parse?url=","ext":{"flag":["qq"]}}],
              "lives": [{"name":"live","type":0,"url":"../live/tv.txt","logo":"./logo.png"}],
              "urls": [{"name":"仓库","url":"depot/a.json"}]
            }
            """
        let parsed = ConfigParser.parse(text, base: Self.base)
        #expect(parsed.kind == .vod && parsed.carriers == [])
        let config = parsed.config

        #expect(config.spider == "https://example.test/dir/sub/jar/spider.jar;md5;abc")
        #expect(config.wallpaper == "https://img.example.test/wp.jpg")
        #expect(config.depots == [DepotReference(name: "仓库", url: "https://example.test/dir/sub/depot/a.json")])

        let example = try #require(config.site(SiteKey("csp_A")))
        #expect(example.api == "csp_A", "class names are left alone")
        #expect(example.jar == "https://example.test/dir/sub/jar/custom.jar", "jars are certainly addresses")
        #expect(example.extJSON?["userScript"] == .string("https://example.test/dir/sub/u.js"))
        #expect(example.extJSON?["text"] == .string("./not-an-address"), "only script-address members are resolved")
        #expect(example.header[.userAgent] == "Mouse/1.0" && example.header[.referer] == "https://example.test/")

        let jsSite = try #require(config.site(SiteKey("js")))
        #expect(jsSite.api == "https://example.test/dir/sub/js/drpy2.min.js;md5;def")
        #expect(jsSite.ext == "https://example.test/dir/sub/cfg/x.json")

        let cms = try #require(config.site(SiteKey("cms")))
        #expect(cms.api == "https://cms.example.test/api.php/provide/vod/")
        #expect(cms.playUrl == "json:https://example.test/dir/sub/parse.html?url=")
        #expect(cms.header[.referer] == "https://cms.example.test/", "site headers win over the subscription's")
        #expect(cms.header[.userAgent] == "Mouse/1.0")

        let xbpq = try #require(config.site(SiteKey("xbpq")))
        #expect(xbpq.ext == "分类url:http://x/{cateId}\n片库url:./relative", "free-text ext is not an address")

        #expect(
            config.parses == [
                Parse(
                    name: "p", type: .jsonAPI, url: "https://example.test/dir/sub/parse?url=",
                    ext: .object(["flag": .array([.string("qq")])]))
            ])
        #expect(config.lives.count == 1)
        #expect(config.lives[0].url == "https://example.test/dir/live/tv.txt")
        #expect(config.lives[0].logo == "https://example.test/dir/sub/logo.png")
    }

    @Test("Without a base nothing is resolved but headers still apply")
    func noBase() throws {
        let parsed = ConfigParser.parse(
            #"{"header":{"User-Agent":"Mouse"},"sites":[{"key":"a","type":1,"api":"./api.php/provide/vod/"}]}"#)
        let site = try #require(parsed.config.site(SiteKey("a")))
        #expect(site.api == "./api.php/provide/vod/")
        #expect(site.header[.userAgent] == "Mouse")
    }

    @Test("Multi-depot lists and mixed documents")
    func depots() {
        let depot = ConfigParser.parse(
            #"{"urls":[{"name":"A","url":"./a.json"},{"name":"B","url":"/b.json","icon":"b.png"},"https://example.test/c.json"],"sites":[{"name":"D","url":"d.json"}]}"#,
            base: Self.base)
        #expect(depot.kind == .depot)
        #expect(depot.config.sites.isEmpty)
        #expect(
            depot.config.depots == [
                DepotReference(name: "A", url: "https://example.test/dir/sub/a.json"),
                DepotReference(
                    name: "B", url: "https://example.test/b.json", icon: "https://example.test/dir/sub/b.png"),
                DepotReference(name: "https://example.test/c.json", url: "https://example.test/c.json"),
                DepotReference(name: "D", url: "https://example.test/dir/sub/d.json"),
            ])

        let mixed = ConfigParser.parse(
            #"{"sites":[{"key":"a","type":1,"api":"https://a/"},{"url":"./b.json"}],"urls":[{"url":"./c.json"}]}"#,
            base: Self.base)
        #expect(mixed.kind == .vod, "a document with its own sites is a subscription that also lists others")
        #expect(mixed.config.sites.count == 1)
        #expect(
            mixed.config.depots.map(\.url) == [
                "https://example.test/dir/sub/c.json", "https://example.test/dir/sub/b.json",
            ], "urls[] entries come before sites[] references")
    }

    @Test("CMS interface lists")
    func cmsInterfaces() throws {
        let parsed = ConfigParser.parse(
            #"""
            [
              {"name":"甲","api":"https://www.a.example.test/api.php/provide/vod/","apiType":"json"},
              {"name":"乙","api":"http://b.example.test/api.php/provide/vod/","apiType":"XML"},
              {"api":"https://c.example.test/api.php/provide/vod/"},
              {"name":"丁","api":"https://a.example.test/other/","apiType":"xml"},
              {"name":"不是接口","url":"https://d.example.test/"},
              "https://e.example.test/"
            ]
            """#)
        #expect(parsed.kind == .cmsInterfaces)
        #expect(
            parsed.config.sites == [
                Site(
                    key: SiteKey("a.example.test"), name: "甲", type: .jsonCMS,
                    api: "https://www.a.example.test/api.php/provide/vod/"),
                Site(
                    key: SiteKey("b.example.test"), name: "乙", type: .xmlCMS,
                    api: "http://b.example.test/api.php/provide/vod/"),
                Site(key: SiteKey("a.example.test-2"), name: "丁", type: .xmlCMS, api: "https://a.example.test/other/"),
            ], "an entry with only `api` is not an interface")
        #expect(ConfigParser.parse(#"[{"name":"x"}]"#).kind == .unknown)
    }

    @Test("Carriers are decoded before classification")
    func carriers() {
        let marked = "Ab12Cd34**" + Base64.encode(Array(#"{"sites":[{"key":"a","type":1,"api":"https://a/"}]}"#.utf8))
        let parsed = ConfigParser.parse("<pre>\(marked)</pre>")
        #expect(parsed.kind == .vod && parsed.carriers == [.htmlPre, .markerBase64])
        #expect(parsed.config.sites.count == 1)
    }

    @Test("Text that is not a subscription")
    func unknown() {
        let parsed = ConfigParser.parse("<html><body>Nothing here</body></html>")
        #expect(parsed.kind == .unknown)
        #expect(parsed.config.issues == [.init(.undecodable, "the text is not a subscription")])
        #expect(ConfigParser.parse("").kind == .unknown)
        #expect(ConfigParser.parse("42").config.issues.first?.kind == .undecodable)
    }
}
