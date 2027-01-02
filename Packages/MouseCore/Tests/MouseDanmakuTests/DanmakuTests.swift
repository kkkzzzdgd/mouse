import Foundation
@testable import MouseDanmaku
import Testing

@Suite("Danmaku parsing and colors")
struct DanmakuParserTests {
    @Test("Color parser handles decimal, hex, ARGB signed/negative and rgb() strings")
    func colors() {
        #expect(parseDanmakuColor("16777215") == 0xFF_FFFF)
        #expect(parseDanmakuColor("#ff0000") == 0xFF_0000)
        #expect(parseDanmakuColor("#f00") == 0xFF_0000)
        #expect(parseDanmakuColor("-65536") == 0xFF_0000)
        #expect(parseDanmakuColor("rgb(255, 128, 0)") == 0xFF_80_00)
        #expect(parseDanmakuColor("0") == nil)
        #expect(parseDanmakuColor("0", zeroAsNull: false) == 0)
        #expect(parseDanmakuColor("garbage") == nil)
    }

    @Test("FongMi 3/4-field JSON and 8-field dandanplay p strings put color in the right slot")
    func jsonFields() throws {
        let body = """
            {"count":3,"comments":[
              {"p":"10.5,1,16711680,uid","m":"红色滚动"},
              {"p":"12.0,5,25,65280,1700000000,0,hash,99","m":"弹弹play绿字顶部"},
              {"p":"0,4,16777215","m":"底部\\u200B弹幕"}
            ]}
            """
        let track = try DanmakuParser.parseResponse(body: body, strict: true)
        #expect(track.items.count == 3)
        let red = try #require(track.items.first { $0.text == "红色滚动" })
        let green = try #require(track.items.first { $0.text == "弹弹play绿字顶部" })
        #expect(red.color == 0xFF_0000 && red.mode == .scroll)
        #expect(green.color == 0x00_FF_00, "8-field format uses 4th segment for color")
        #expect(green.mode == .top)
        #expect(track.items.first?.text == "底部弹幕", "items are sorted by time ascending (0, 10.5, 12)")
        #expect(track.lowerBound(11) == 2)
    }

    @Test("Bilibili XML response auto-detects and decodes entities, and service errors throw")
    func xmlAndErrors() throws {
        let xml = """
            <?xml version="1.0"?><i><d p="3.0,1,16777215,0,1700,0,hash,1">甲&amp;乙 &lt;3</d><d p="1.0,5,255,0">置顶</d></i>
            """
        let track = try DanmakuParser.parseResponse(body: xml, strict: true)
        #expect(track.items.count == 2)
        #expect(track.items[0].time == 1.0 && track.items[0].color == 255)
        #expect(track.items[1].text == "甲&乙 <3")
        #expect(throws: DanmakuParser.DanmakuParseError.self) {
            try DanmakuParser.parseResponse(body: #"{"success":false,"errorCode":-1}"#, strict: true)
        }
    }
}

@Suite("DanmakuLayout")
struct DanmakuLayoutTests {
    private func makeTrack() -> DanmakuTrack {
        DanmakuTrack(
            items: (0..<20).map { index in
                DanmakuItem(time: Double(index) * 0.1, text: "弹幕\(index)", mode: index % 5 == 0 ? .top : .scroll)
            })
    }

    @Test("Never overlaps scroll comments on the same lane and drops beyond density quota")
    func noOverlap() {
        let config = DanmakuLayoutConfig(width: 800, height: 360, maxLines: 4, maxPerSecond: 5)
        let burst = DanmakuTrack(
            items: (0..<60).map { DanmakuItem(time: 0.2 + Double($0) * 0.008, text: "弹幕\($0)") })
        let layout = DanmakuLayout(track: burst, config: config, measure: { _ in 120 })
        var placedAll: [PlacedDanmaku] = []
        var time = 0.0
        while time <= 12.0 {
            let visible = layout.advance(time)
            for item in visible {
                if !placedAll.contains(item) { placedAll.append(item) }
                // Within the same frame, two items on the same lane must not overlap horizontally.
                let sameLane = visible.filter { $0.lane == item.lane && $0.item.mode == item.item.mode }
                if sameLane.count > 1, item.item.mode != .top {
                    let positions = sameLane.map { layout.positionX($0, at: time) }.sorted()
                    for index in 1..<positions.count {
                        #expect(positions[index] - positions[index - 1] >= 120)
                    }
                }
            }
            time += 0.2
        }
        #expect(placedAll.count < 20, "high density and few lanes must drop excess items")
        #expect(placedAll.count > 2)
    }

    @Test("Seek clears screen and resumes from target time without backlog storm")
    func seekResets() {
        let layout = DanmakuLayout(
            track: makeTrack(), config: DanmakuLayoutConfig(width: 800, height: 300),
            measure: { _ in 100 })
        layout.advance(1.0)
        layout.seek(20.0)
        #expect(layout.advance(20.0).isEmpty)
        layout.seek(0.5)
        let afterSeek = layout.advance(0.5)
        #expect(afterSeek.allSatisfy { $0.item.time <= 0.5 })
    }
}
