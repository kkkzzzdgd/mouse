import Foundation
@testable import MouseModels
import Testing

@Suite("Config models")
struct ConfigModelsTests {
    private static let sample = """
        {
          "spider": "./spider.jar;md5;abc",
          "wallpaper": "https://example.test/wp.jpg",
          "sites": [
            {"key":"csp_Example","name":"示例","type":3,"api":"csp_Example","ext":{"userScript":"./u.js"},"searchable":1,"quickSearch":"0"},
            {"key":"cms_json","name":"JSON站","type":1,"api":"https://cms.example.test/api.php/provide/vod/","header":{"User-Agent":"Mouse","Referer":["drop"],"X-Count":3}},
            {"key":"cms_xml","type":"0","api":"https://cms.example.test/xml/","jar":"https://example.test/other.jar","ext":"flat","categories":["电影","剧集"]},
            {"key":"py_site","type":3,"api":"py_site.py","ext":"x"},
            {key: dup, name: first, type: 4, api: 'https://a.example.test/'},
            {key: dup, name: second, type: 4, api: 'https://b.example.test/'},
            {"key":"broken","type":1},
            {"key":"future","type":9,"api":"x"},
            42
          ],
          "parses": [
            {"name":"json1","type":1,"url":"https://p.example.test/parse?url=","ext":{"flag":["qq","youku"]}},
            {"name":"web1","type":0,"url":"https://p.example.test/?url=","ext":"qq | iqiyi"},
            {"name":"noname"},
            {"name":"arr","type":2,"url":"https://p.example.test/a","ext":["a","b"]}
          ],
          "lives": [
            {"name":"直播","type":0,"url":"https://live.example.test/tv.txt","epg":"https://epg.example.test/?ch={name}&date={date}","ua":"Mouse/1.0"},
            "https://live.example.test/bare.m3u",
            {"name":"inline","group":"备用","channels":[{"name":"CCTV1","urls":["udp://239.1.1.1:5000"]}]}
          ],
          "rules": [
            {"host":"video.example.test","rule":["\\\\.m3u8"],"filter":["ad"],"script":["ok();"]},
            {"hosts":["alt.example.test"],"regex":["\\\\.mp4","#EXT-X-DISCONTINUITY","0.5"]},
            {"host":"*","rule":["\\\\.mp4"]}
          ],
          "flags": ["qq", "youku"],
          "ads": ["ad.example.test"],
          "hosts": ["a.example.test=1.2.3.4"],
          "danmaku": "https://dm.example.test/",
          "urls": [{"name":"仓库A","url":"https://depot.example.test/a.json"}]
        }
        """

    private func parseSample() throws -> VodConfig {
        VodConfig(json: try LenientJSON.parse(Self.sample))
    }

    private func site(_ config: VodConfig, _ key: String) throws -> Site {
        try #require(config.site(SiteKey(key)))
    }

    @Test("Sites: defaults, coercion and ext handling")
    func sites() throws {
        let config = try parseSample()
        #expect(
            config.sites.map(\.key.rawValue) == [
                "csp_Example", "cms_json", "cms_xml", "py_site", "dup", "dup-2", "future",
            ])

        let example = try site(config, "csp_Example")
        #expect(example.name == "示例")
        #expect(example.type == .spider)
        #expect(example.searchable)
        #expect(example.quickSearch == false)
        #expect(example.changeable)
        #expect(example.filterable)
        #expect(example.ext == #"{"userScript":"./u.js"}"#)
        #expect(example.extJSON?["userScript"] == .string("./u.js"))
        #expect(example.jar == "./spider.jar;md5;abc", "sites without their own jar inherit the global spider")
        #expect(example.usesSpider && example.isJarSpider && !example.isJavaScriptSpider)
        #expect(example.playerType == -1 && example.timeout == nil && example.hide == false && example.danmaku)

        let json = try site(config, "cms_json")
        #expect(json.name == "JSON站")
        #expect(json.type == .jsonCMS)
        #expect(json.header[.userAgent] == "Mouse")
        #expect(json.header[HTTPHeaders.Name("X-Count")] == "3", "numbers are stringified")
        #expect(json.header.contains(.referer) == false, "nested header values are dropped")
        #expect(json.usesSpider == false)

        let xml = try site(config, "cms_xml")
        #expect(xml.name == "cms_xml", "name falls back to the key")
        #expect(xml.type == .xmlCMS)
        #expect(xml.jar == "https://example.test/other.jar")
        #expect(xml.ext == "flat" && xml.extJSON == nil)
        #expect(xml.categories == ["电影", "剧集"])

        let python = try site(config, "py_site")
        #expect(python.isPythonSpider && python.usesSpider)
        #expect(python.filterable, "python sites are always filterable")
        #expect(python.jar == "./spider.jar;md5;abc")

        let dup = try site(config, "dup")
        #expect(dup.api == "https://a.example.test/", "the first definition keeps the key")
        #expect(dup.type == .extendedCMS && dup.usesSpider == false)
        #expect(
            try site(config, "dup-2").api == "https://b.example.test/",
            "the second definition is kept under a unique key")
    }

    @Test("Keyless sites, subscription references and websites lists")
    func unusualSites() throws {
        let config = VodConfig(
            json: try LenientJSON.parse(
                """
                {
                  "sites": [
                    {"name": "无key", "type": 1, "api": "https://a.example.test/api.php/provide/vod/"},
                    {"name": "子仓引用", "url": "https://depot.example.test/a.json", "icon": "./a.png"},
                    "https://depot.example.test/b.json"
                  ],
                  "urls": [{"name": "仓库A", "url": "https://depot.example.test/c.json"}]
                }
                """))
        #expect(config.sites.map(\.key.rawValue) == ["https://a.example.test/api.php/provide/vod/"])
        #expect(
            config.depots == [
                DepotReference(name: "仓库A", url: "https://depot.example.test/c.json"),
                DepotReference(name: "子仓引用", url: "https://depot.example.test/a.json", icon: "./a.png"),
                DepotReference(name: "https://depot.example.test/b.json", url: "https://depot.example.test/b.json"),
            ])

        let nst = VodConfig(
            json: try LenientJSON.parse(
                #"""
                {"websites": [{"id": "w1", "name": "甲", "jsUrl": "https://x.example.test/1.js"}, {"name": "乙", "jsUrl": "./2.js"}, {"id": "w3"}]}
                """#))
        #expect(
            nst.sites == [
                Site(
                    key: SiteKey("nst_w1"), name: "甲", type: .spider, api: "csp_w1",
                    ext: "https://x.example.test/1.js"),
                Site(key: SiteKey("nst_乙"), name: "乙", type: .spider, api: "csp_乙", ext: "./2.js"),
            ])
    }

    @Test("Spider kinds are recognised from the api name only")
    func spiderKinds() throws {
        func make(_ api: String, type: Int = 3) throws -> Site {
            try #require(Site(json: LenientJSON.parse(#"{"key":"k","type":\#(type),"api":"\#(api)"}"#)))
        }
        #expect(try make("csp_Xbpq").isJarSpider)
        #expect(try make("https://cdn.example.test/spider.jar;md5;abc").isJarSpider)
        #expect(try make("./drpy.js;md5;abc").isJavaScriptSpider)
        #expect(
            try make("https://python.example.test/api.php/provide/vod/", type: 1).isPythonSpider == false,
            "a CMS api that merely contains '.py' is not a python spider")
    }

    @Test("Issues are collected instead of failing the config")
    func issues() throws {
        let config = try parseSample()
        #expect(
            config.issues == [
                .init(.duplicateSiteKey, "dup -> dup-2"),
                .init(.incompleteSite, "sites[6] lacks type or api"),
                .init(.unsupportedSiteType, "future: type 9"),
                .init(.incompleteSite, "sites[8] lacks type or api"),
                .init(.incompleteParse, "parses[2] lacks url"),
            ])
        #expect(VodConfig(json: .array([])).issues == [.init(.notAnObject, "configuration is not a JSON object")])
    }

    @Test("Parses: types, flags and headers")
    func parses() throws {
        let config = try parseSample()
        #expect(config.parses.map(\.name) == ["json1", "web1", "arr"])
        #expect(config.parses.map(\.type) == [.jsonAPI, .webSniff, .jsonExtension])
        #expect(config.parses[0].flags == ["qq", "youku"])
        #expect(config.parses[1].flags == ["qq", "iqiyi"])
        #expect(config.parses[2].flags == ["a", "b"])
        #expect(config.parses[0].url == "https://p.example.test/parse?url=")
    }

    @Test("Lives: object and bare-string forms, inline channels")
    func lives() throws {
        let config = try parseSample()
        #expect(config.lives.count == 3)
        #expect(config.lives[0].name == "直播")
        #expect(config.lives[0].epg == "https://epg.example.test/?ch={name}&date={date}")
        #expect(config.lives[0].userAgent == "Mouse/1.0")
        #expect(config.lives[0].raw["type"] == .int(0))
        #expect(config.lives[1].url == "https://live.example.test/bare.m3u")
        #expect(config.lives[1].name == "https://live.example.test/bare.m3u")
        #expect(config.lives[2].name == "inline")
        #expect(config.lives[2].url == "")
        #expect(config.lives[2].group == "备用")
    }

    @Test("Rules: dialects are normalised into host-scoped pattern groups")
    func rules() throws {
        let config = try parseSample()
        #expect(
            config.rules == [
                HostRule(hosts: ["video.example.test"], include: [["\\.m3u8"]], exclude: [["ad"]], scripts: ["ok();"]),
                HostRule(hosts: ["alt.example.test"], include: [["\\.mp4"]], ads: ["#EXT-X-DISCONTINUITY", "0.5"]),
                HostRule(hosts: ["*"], include: [["\\.mp4"]]),
            ])
        #expect(config.rules(matching: "video.example.test").count == 2)
        #expect(config.rules(matching: "cdn.video.example.test").map(\.hosts) == [["video.example.test"], ["*"]])
        #expect(config.rules(matching: "sub.alt.example.test").map(\.ads) == [["#EXT-X-DISCONTINUITY", "0.5"], []])
        #expect(config.rules(matching: "other.test").map(\.hosts) == [["*"]])
    }

    @Test("Ad patterns are HLS tags or bare numbers")
    func adPatterns() {
        #expect(
            HostRule.isAdPattern("#EXTINF:3") && HostRule.isAdPattern("#EXT-X-DATERANGE") && HostRule.isAdPattern("10"))
        #expect(!HostRule.isAdPattern("0") && !HostRule.isAdPattern("\\.m3u8") && !HostRule.isAdPattern("ad\\.mp4"))
    }

    @Test("Scalars, depots and searchable sites")
    func scalars() throws {
        let config = try parseSample()
        #expect(config.spider == "./spider.jar;md5;abc")
        #expect(config.wallpaper == "https://example.test/wp.jpg")
        #expect(config.flags == ["qq", "youku"])
        #expect(config.ads == ["ad.example.test"])
        #expect(config.hosts == ["a.example.test=1.2.3.4"])
        #expect(config.danmaku == "https://dm.example.test/")
        #expect(config.depots == [DepotReference(name: "仓库A", url: "https://depot.example.test/a.json")])
        #expect(
            config.searchableSites.map(\.name) == ["示例", "JSON站", "cms_xml", "py_site", "first", "second", "future"])
    }

    @Test("Codable round-trip of a site")
    func siteCodable() throws {
        let site = try #require(VodConfig(json: try LenientJSON.parse(Self.sample)).site(SiteKey("cms_json")))
        let data = try JSONEncoder().encode(site)
        let decoded = try JSONDecoder().decode(Site.self, from: data)
        #expect(decoded == site)
    }
}
