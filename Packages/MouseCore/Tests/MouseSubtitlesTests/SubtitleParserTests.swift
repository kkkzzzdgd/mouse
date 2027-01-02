import Foundation
@testable import MouseSubtitles
import Testing

@Suite("SubtitleParser")
struct SubtitleParserTests {
    @Test("SRT with BOM, CRLF, tags and commas parses and answers activeCues")
    func srt() {
        let text =
            "\u{FEFF}1\r\n00:00:01,500 --> 00:00:04,200\r\n<i>Hello</i>, world!\r\n\r\n"
            + "2\r\n00:00:05,000 --> 00:00:06,000\r\n第二行\r\n换行\\n不对，普通换行\r\n"
        let track = SubtitleParser.parse(text: text, fileName: "sub.srt")
        #expect(track.format == .srt)
        #expect(track.cues.count == 2)
        #expect(track.cues[0].start == 1.5)
        #expect(track.cues[0].end == 4.2)
        #expect(track.cues[0].text == "Hello, world!")
        #expect(track.cues[1].text == "第二行\n换行\n不对，普通换行")
        #expect(track.activeCues(at: 1.5).count == 1)
        #expect(track.activeCues(at: 4.2).isEmpty)
        #expect(track.activeCues(at: 5.5).count == 1)
    }

    @Test("WebVTT parses mm:ss shorthand, cue settings, NOTE and STYLE blocks")
    func vtt() {
        let text = """
            WEBVTT

            NOTE This is a comment
            00:00:02.000 --> 00:00:03.000
            Should not parse as cue

            1
            01:02.500 --> 01:05.000 align:start position:25%
            Left aligned

            01:10.000 --> 01:12.000
            Simple
            """
        let track = SubtitleParser.parse(text: text, fileName: "sub.vtt")
        #expect(track.format == .webvtt)
        #expect(track.cues.count == 2)
        #expect(track.cues[0].id == "1")
        #expect(track.cues[0].start == 62.5)
        #expect(track.cues[0].position.alignment == 1)
        #expect(track.cues[0].position.xPercent == 25)
        #expect(track.cues[1].text == "Simple")
    }

    @Test("ASS Dialogue splits commas only before Text, handles override tags, commas in text and \\pos")
    func ass() {
        let text = """
            [Script Info]
            ScriptType: v4.00+
            PlayResX: 1920
            PlayResY: 1080

            [V4+ Styles]
            Format: Name, Fontname, Fontsize
            Style: Default,Arial,48

            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            Dialogue: 0,0:00:01.50,0:00:05.25,Default,,0,0,0,,{\\an8\\pos(960,540)}你好, 世界\\N第二行
            Dialogue: 1,0:00:06.00,0:00:08.00,Default,,0,0,0,,{\\i1}斜体{\\i0}结尾
            """
        let track = SubtitleParser.parse(text: text, fileName: "subs.mkv.ass")
        #expect(track.format == .ass)
        #expect(track.cues.count == 2)
        #expect(track.cues[0].start == 1.5 && track.cues[0].end == 5.25)
        #expect(track.cues[0].text == "你好, 世界\n第二行")
        #expect(track.cues[0].position.alignment == 8)
        #expect(track.cues[0].position.xPercent == 50)
        #expect(track.cues[0].position.yPercent == 50)
        #expect(track.cues[1].text == "斜体结尾")
    }

    @Test("TTML parses <p begin end> with s/ms timestamps and <br/>")
    func ttml() {
        let text = """
            <?xml version="1.0" encoding="utf-8"?>
            <tt><body><div>
              <p xml:id="c1" begin="0s" end="2500ms">First<br/>line</p>
              <p xml:id="c2" begin="00:00:03.000" end="00:00:05.500">Second</p>
            </div></body></tt>
            """
        let track = SubtitleParser.parse(text: text, fileName: "sub.ttml")
        #expect(track.format == .ttml)
        #expect(track.cues.count == 2)
        #expect(track.cues[0].id == "c1" && track.cues[0].end == 2.5 && track.cues[0].text == "First\nline")
        #expect(track.cues[1].start == 3.0 && track.cues[1].end == 5.5)
    }

    @Test("UTF-16 LE BOM data is decoded")
    func utf16() throws {
        let srt = "1\n00:00:00,000 --> 00:00:02,000\nUTF16 测试"
        let data = try #require(srt.data(using: .utf16LittleEndian))
        var withBOM = Data([0xFF, 0xFE])
        withBOM.append(data)
        let track = SubtitleParser.parse(data: withBOM, fileName: "a.srt")
        #expect(track.cues.count == 1 && track.cues[0].text == "UTF16 测试")
    }
}
