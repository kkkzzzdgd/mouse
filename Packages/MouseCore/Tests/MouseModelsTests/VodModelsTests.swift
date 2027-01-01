@testable import MouseModels
import Testing

@Suite("VOD models")
struct VodModelsTests {
    @Test("Play addresses split into lines and episodes")
    func playURL() {
        let sources = PlayURL.sources(
            from: " qiyi $$$qqq ,$$$",
            urls:
                "第1集$http://a.example.test/1.m3u8#第2集$http://a.example.test/2.m3u8$$$http://b.example.test/1.m3u8#正片$http://b.example.test/2.m3u8$$$第3集$#  $$$"
        )
        #expect(
            sources == [
                PlayFrom(
                    flag: "qiyi",
                    episodes: [
                        Episode(name: "第1集", url: "http://a.example.test/1.m3u8"),
                        Episode(name: "第2集", url: "http://a.example.test/2.m3u8"),
                    ]),
                PlayFrom(
                    flag: "qqq ,",
                    episodes: [
                        Episode(name: "1", url: "http://b.example.test/1.m3u8"),
                        Episode(name: "正片", url: "http://b.example.test/2.m3u8"),
                    ]),
            ])
        #expect(
            PlayURL.episodes(from: "A$http://x/a$b.m3u8") == [Episode(name: "A", url: "http://x/a$b.m3u8")],
            "addresses keep their $")
        #expect(
            PlayURL.episodes(from: "A$#B$http://x/b") == [Episode(name: "B", url: "http://x/b")],
            "a title without an address is dropped")
        #expect(
            PlayURL.sources(from: "a$$$b$$$c", urls: "x$http://x/1") == [
                PlayFrom(flag: "a", episodes: [Episode(name: "x", url: "http://x/1")])
            ])
        #expect(PlayURL.sources(from: "", urls: "") == [])
    }

    @Test("Items read the MacCMS fields and their aliases")
    func items() throws {
        let item = VodItem(
            json: try LenientJSON.parse(
                #"""
                {"vod_id": 123, "vod_name": "流浪地球", "vod_pic": "https://p.example.test/a.jpg", "vod_remarks": "HD", "vod_year": "2019",
                 "type_name": "科幻", "vod_score": "8.5", "vod_douban_id": "26266893", "vod_actor": "", "vod_tag": "", "vod_class": "科幻,灾难"}
                """#))
        #expect(
            item
                == VodItem(
                    id: "123", name: "流浪地球", pic: "https://p.example.test/a.jpg", remarks: "HD", year: "2019",
                    typeName: "科幻", score: "8.5", doubanID: "26266893", tag: "科幻,灾难"))

        let spider = VodItem(
            json: try LenientJSON.parse(
                #"""
                {"id":"v_7","name":"甲","pic":"","note":"更新至3集","score":"0.0","douban_id":"0123","action":" login ","cate":{"id":"1"}}
                """#
            ))
        #expect(spider.id == "v_7" && spider.remarks == "更新至3集" && spider.score == nil && spider.doubanID == nil)
        #expect(spider.action == "login" && spider.isFolder)
        #expect(VodItem(json: .object(["name": .string("只有名字")])).id == "只有名字")
        #expect(VodItem.validDoubanID("26266893") == "26266893")
        #expect(
            VodItem.validDoubanID("0123") == nil && VodItem.validDoubanID("1234567890123") == nil
                && VodItem.validDoubanID("12a") == nil)
    }

    @Test("Details read lines and fill gaps from the card")
    func details() throws {
        let detail = VodDetail(
            json: try LenientJSON.parse(
                #"""
                {"vod_id":"1","vod_name":"甲","vod_play_from":"l1$$$l2","vod_play_url":"第1集$http://x/1#第2集$http://x/2$$$第1集$http://y/1"}
                """#))
        #expect(detail.sources.map(\.flag) == ["l1", "l2"])
        #expect(detail.sources[0].episodes.count == 2)

        let card = VodItem(
            id: "1", name: "甲·完整名", pic: "https://p/1.jpg", year: "2024", typeName: "剧情", siteKey: SiteKey("s"),
            siteName: "站点")
        let filled = detail.fillingGaps(from: card)
        #expect(filled.item.name == "甲", "what the detail says wins")
        #expect(filled.item.year == "2024" && filled.item.typeName == "剧情")
        #expect(filled.item.siteKey == SiteKey("s") && filled.item.siteName == "站点")
        #expect(filled.cardPic == "https://p/1.jpg")

        var other = detail
        other.item.siteKey = SiteKey("other")
        #expect(other.fillingGaps(from: card).item.year == nil, "a card from another site fills nothing")
    }

    @Test("Episode order is turned around only when titles clearly count down")
    func episodeOrder() {
        #expect(EpisodeNumbering.number(in: "第12集") == 12 && EpisodeNumbering.number(in: "EP03") == 3)
        #expect(EpisodeNumbering.number(in: "正片") == nil)
        #expect(EpisodeNumbering.isDescending(["第10集", "第9集", "第8集", "第7集"]))
        #expect(!EpisodeNumbering.isDescending(["第1集", "第2集", "第3集"]))
        #expect(!EpisodeNumbering.isDescending(["正片", "预告", "花絮"]), "no numbers, no verdict")

        let descending = PlayFrom(
            flag: "a", episodes: (1...4).reversed().map { Episode(name: "第\($0)集", url: "http://x/\($0)") })
        let detail = VodDetail(item: VodItem(id: "1", name: "n"), sources: [descending])
        #expect(detail.withAscendingEpisodes().sources[0].episodes.map(\.name) == ["第1集", "第2集", "第3集", "第4集"])
        let manyLines = VodDetail(item: VodItem(id: "1", name: "n"), sources: Array(repeating: descending, count: 6))
        #expect(
            manyLines.withAscendingEpisodes().sources[0].episodes.map(\.name).first == "第4集",
            "many lines are left alone")
    }

    @Test("Categories, filters and page results")
    func catalog() throws {
        #expect(
            VodCategory(json: try LenientJSON.parse(#"{"type_id":6,"type_name":"动作","type_flag":"1,2"}"#))
                == VodCategory(id: "6", name: "动作", flag: "1,2"))
        #expect(VodCategory(json: try LenientJSON.parse(#"{"id":"1"}"#)) == nil)
        #expect(
            VodCategory(json: try LenientJSON.parse(#"{"tid":"2","tname":"喜剧"}"#)) == VodCategory(id: "2", name: "喜剧"))

        let filters = VodFilter.groups(
            try LenientJSON.parse(
                #"""
                {"1": [{"key":"class","name":"类型","value":[{"n":"全部","v":""},{"v":"喜剧"},{"n":"  ","v":"动作"}]},
                                   {"name":"没有 key","value":[{"n":"a","v":"b"}]},
                                   {"key":"年份","value":[]}],
                 "": [{"key":"x","value":[{"n":"a","v":"b"}]}],
                 "2": {"key":"area","value":[{"n":"大陆","v":"大陆"}]}}
                """#))
        #expect(filters.count == 2)
        #expect(
            filters["1"] == [
                VodFilter(
                    key: "class", name: "类型",
                    options: [
                        VodFilterOption(name: "全部", value: ""), VodFilterOption(name: "喜剧", value: "喜剧"),
                        VodFilterOption(name: "动作", value: "动作"),
                    ])
            ])
        #expect(
            filters["2"] == [VodFilter(key: "area", name: "area", options: [VodFilterOption(name: "大陆", value: "大陆")])],
            "a single group object works too")

        let page = VodPageResult(
            json: try LenientJSON.parse(
                #"""
                {"code":1,"page":"2","pagecount":"10","limit":"20","total":187,
                 "class":[{"type_id":1,"type_name":"电影"},{"type_id":2,"type_name":"剧集"}],
                 "list":[{"vod_id":1,"vod_name":"甲"},{"vod_id":2,"vod_name":"乙","site_key":"other"}],
                 "filters":{"1":[{"key":"year","value":[{"n":"2024","v":"2024"}]}]}}
                """#), siteKey: SiteKey("s"), siteName: "站点")
        #expect(page.page == 2 && page.pageCount == 10 && page.total == 187 && page.pageSize == 20 && page.hasMore)
        #expect(page.categories.map(\.name) == ["电影", "剧集"])
        #expect(page.list.map(\.siteKey) == [SiteKey("s"), SiteKey("other")])
        #expect(page.list[0].siteName == "站点")
        #expect(page.filters["1"]?.first?.key == "year")

        let bare = VodPageResult(json: try LenientJSON.parse(#"[{"id":"a","name":"A"}]"#))
        #expect(bare.list == [VodItem(id: "a", name: "A")] && bare.total == 1 && !bare.hasMore)
        let alternate = VodPageResult(
            json: try LenientJSON.parse(
                #"{"data":[{"id":"a","name":"A"}],"categories":[{"id":"7","name":"综艺"}],"pages":3}"#))
        #expect(
            alternate.list.count == 1 && alternate.categories.map(\.id) == ["7"] && alternate.pageCount == 1,
            "unknown page keys fall back")
        #expect(VodPageResult(json: .string("oops")).list.isEmpty)
    }

    @Test("Posters and category subsets are applied on top of a result")
    func resultHelpers() {
        let result = VodPageResult(
            page: 1, pageCount: 3,
            categories: [
                VodCategory(id: "1", name: "电影"), VodCategory(id: "2", name: "剧集"), VodCategory(id: "3", name: "综艺"),
            ],
            list: [
                VodItem(id: "1", name: "a"), VodItem(id: "2", name: "b", pic: "https://p/2.jpg"),
                VodItem(id: "3", name: "c"),
            ],
            filters: ["2": [VodFilter(key: "k", name: "k", options: [])]]
        )
        let filled = result.fillingPosters(from: [
            VodItem(id: "1", name: "a", pic: "https://p/1.jpg"), VodItem(id: "3", name: "c", pic: ""),
        ])
        #expect(filled.list.map(\.pic) == ["https://p/1.jpg", "https://p/2.jpg", ""])
        #expect(filled.filters["2"]?.count == 1, "other fields survive")

        let restricted = result.restricted(toCategories: ["剧集", "综艺", "不存在的"])
        #expect(restricted.categories.map(\.name) == ["剧集", "综艺"])
        #expect(restricted.list.count == 3 && restricted.filters["2"] != nil)
        #expect(
            result.restricted(toCategories: ["不存在"]).categories.count == 3,
            "an empty intersection keeps the site's categories")
        #expect(result.restricted(toCategories: []).categories.count == 3)
    }

    @Test("String search helpers")
    func stringSearch() {
        let text = "a$$$b$$$c"
        #expect(text.splitting(on: "$$$") == ["a", "b", "c"])
        #expect("$$$".splitting(on: "$$$") == ["", ""])
        #expect("abc".splitting(on: "$$$") == ["abc"])
        #expect(text.range(of: "$$$")!.lowerBound == text.index(after: text.startIndex))
        #expect(
            text.range(of: "$$$", atOrAfter: text.range(of: "$$$")!.upperBound)!.lowerBound
                == text.index(text.startIndex, offsetBy: 5))
        #expect(text.range(of: "zzz") == nil)
        #expect(text.range(of: "") == nil)
    }
}
