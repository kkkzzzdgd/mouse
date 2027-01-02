import Foundation
@testable import MouseM3U8
import Testing

@Suite("M3U8 parsing and rewriting")
struct M3U8ParserTests {
    @Test("Parses master playlist variants with attributes and resolves relative URIs")
    func multiVariant() throws {
        let text =
            "\u{FEFF}#EXTM3U\n"
            + "#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1920x1080,CODECS=\"avc1.640028,mp4a.40.2\"\n"
            + "1080/index.m3u8\n" + "#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\n" + "360/index.m3u8\n"
        let playlist = try #require(M3U8Parser.parse(baseURL: "https://cdn.test/vod/play.m3u8?token=x", content: text))
        #expect(playlist.isMultiVariant)
        #expect(playlist.variants.count == 2)
        #expect(playlist.variants.first?.resolution == "1920x1080")
        #expect(playlist.variants.first?.codecs == "avc1.640028,mp4a.40.2")
        #expect(playlist.variants.first?.absoluteURI == "https://cdn.test/vod/1080/index.m3u8")
        let rewritten = M3U8Parser.rewriteURIs(in: playlist) { "http://127.0.0.1:8888/proxy?n=\($0.count)" }
        let rendered = M3U8Parser.renderMultiVariant(rewritten)
        #expect(rendered.contains("http://127.0.0.1:8888/proxy"))
        #expect(!rendered.contains("1080/index.m3u8"))
    }

    @Test("Parses media segments with EXT-X-KEY and URI rewriting")
    func mediaAndKeyRewrite() throws {
        let text = [
            "#EXTM3U",
            "#EXT-X-TARGETDURATION:6",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-MEDIA-SEQUENCE:100",
            "#EXT-X-KEY:METHOD=AES-128,URI=\"https://keys.test/k.key?token=abc\"",
            "#EXTINF:5.994,第一集",
            "seg0.ts",
            "#EXTINF:5.994,",
            "../other/seg1.ts",
            "#EXT-X-ENDLIST",
        ].joined(separator: "\n")
        let playlist = try #require(M3U8Parser.parse(baseURL: "https://cdn.test/a/b/index.m3u8", content: text))
        #expect(playlist.segments.count == 2)
        #expect(playlist.segments[0].absoluteURI == "https://cdn.test/a/b/seg0.ts")
        #expect(playlist.segments[1].absoluteURI == "https://cdn.test/a/other/seg1.ts")
        #expect(playlist.segments[0].title == "第一集")

        let proxied = M3U8Parser.rewriteURIs(in: playlist) { url in
            "http://127.0.0.1:9000/fetch?url="
                + (url.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        }
        let output = M3U8Parser.renderMedia(proxied, headerExtras: ["#EXT-X-MEDIA-SEQUENCE:100"])
        #expect(output.contains("127.0.0.1:9000/fetch"))
        #expect(!output.contains("https://cdn.test/a/b/seg0.ts"))
        let reparsed = try #require(M3U8Parser.parse(baseURL: "http://127.0.0.1:9000", content: output))
        #expect(reparsed.segments.count == 2)
    }

    @Test("Extracts forward URLs from url= parameter or body text")
    func forwardURL() {
        #expect(
            M3U8Parser.extractForwardURL(
                fromPlaylistURL: "https://api.test/play?url=https%3A%2F%2Freal.test%2Findex.m3u8")
                == "https://real.test/index.m3u8")
        #expect(M3U8Parser.extractForwardURL(fromPlaylistURL: "https://api.test/play") == nil)
        #expect(
            M3U8Parser.extractForwardURL(fromBody: "  https://forward.test/a.m3u8?x=1\n其它说明")
                == "https://forward.test/a.m3u8?x=1")
        #expect(M3U8Parser.extractForwardURL(fromBody: "#EXTM3U\n#EXTINF:10,") == nil)
    }
}

@Suite("M3U8Purifier")
struct M3U8PurifierTests {
    private func numberedPlaylist(_ count: Int) -> String {
        var lines = ["#EXTM3U", "#EXT-X-TARGETDURATION:10", "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-MEDIA-SEQUENCE:0"]
        for index in 0..<count {
            lines.append("#EXTINF:10.000,")
            lines.append("https://cdn.main.test/video/main_\(100 + index).ts")
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n")
    }

    @Test("Removes CUE-OUT ... CUE-IN ad break and keeps end list and VOD markers")
    func cueBreak() {
        let content = [
            "#EXTM3U",
            "#EXT-X-TARGETDURATION:10",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXTINF:10.0,",
            "https://cdn.main.test/a_0.ts",
            "#EXT-X-CUE-OUT:30.0",
            "#EXTINF:10.0,",
            "https://ads.test/ad_0.ts",
            "#EXTINF:10.0,",
            "https://ads.test/ad_1.ts",
            "#EXT-X-CUE-IN",
            "#EXTINF:10.0,",
            "https://cdn.main.test/a_1.ts",
            "#EXT-X-ENDLIST",
        ].joined(separator: "\n")
        let result = M3U8Purifier().purify(baseURL: "https://cdn.main.test/index.m3u8", content: content)
        #expect(result.removedCount == 2)
        #expect(result.content.contains("#EXT-X-MEDIA-SEQUENCE:0"))
        #expect(result.content.contains("#EXT-X-ENDLIST"))
        #expect(!result.content.contains("ads.test"))
        #expect(result.content.contains("a_0.ts") && result.content.contains("a_1.ts"))
    }

    @Test("Removes structural closed-break block inserted in the middle of a numbered series")
    func structuralClosedBreak() {
        var lines = ["#EXTM3U", "#EXT-X-TARGETDURATION:10"]
        for index in 0..<8 {
            lines.append("#EXTINF:10.0,")
            lines.append("https://cdn.main.test/main_\(100 + index).ts")
        }
        lines.append("#EXT-X-DISCONTINUITY")
        for index in 0..<3 {
            lines.append("#EXTINF:8.0,")
            lines.append("https://cdn.other.test/ads/ad_\(index).ts")
        }
        lines.append("#EXT-X-DISCONTINUITY")
        for index in 8..<20 {
            lines.append("#EXTINF:10.0,")
            lines.append("https://cdn.main.test/main_\(100 + index).ts")
        }
        lines.append("#EXT-X-ENDLIST")
        let result = M3U8Purifier().purify(
            baseURL: "https://cdn.main.test/index.m3u8", content: lines.joined(separator: "\n"))
        #expect(result.removedCount == 3, "structural ad block should be removed; reasons=\(result.reasons)")
        #expect(!result.content.contains("/ads/ad_"))
        #expect(result.content.contains("main_107.ts") && result.content.contains("main_108.ts"))
    }

    @Test("Refuses to remove more than maxRemovalRatio of segments (fallback to original)")
    func safetyFallback() {
        let content = [
            "#EXTM3U",
            "#EXTINF:5,",
            "https://a.test/ad/1.ts",
            "#EXTINF:5,",
            "https://a.test/ad/2.ts",
            "#EXTINF:5,",
            "https://b.test/main/1.ts",
            "#EXTINF:5,",
            "https://b.test/main/2.ts",
            "#EXTINF:5,",
            "https://b.test/main/3.ts",
            "#EXTINF:5,",
            "https://b.test/main/4.ts",
            "#EXT-X-ENDLIST",
        ].joined(separator: "\n")
        let rules = M3U8PurifyRules(hostRules: ["a.test": [".*"]], maxRemovalRatio: 0.4)
        let result = M3U8Purifier(rules: rules).purify(baseURL: "https://a.test/x.m3u8", content: content)
        #expect(result.removedCount == 0)
    }

    @Test("Leaves clean playlists and master playlists untouched")
    func cleanPassthrough() {
        let clean = numberedPlaylist(20)
        let result = M3U8Purifier().purify(baseURL: "https://cdn.main.test/x.m3u8", content: clean)
        #expect(result.removedCount == 0)
        #expect(
            M3U8Parser.parse(baseURL: "https://cdn.main.test/x.m3u8", content: result.content)?.segments.count == 20)
        let multiVariant = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\nsub.m3u8\n"
        let multiVariantResult = M3U8Purifier().purify(baseURL: "https://cdn.main.test/m.m3u8", content: multiVariant)
        #expect(multiVariantResult.content == multiVariant && multiVariantResult.removedCount == 0)
    }
}
