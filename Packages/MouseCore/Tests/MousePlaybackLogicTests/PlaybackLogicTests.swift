import Foundation
import MouseModels
@testable import MousePlaybackLogic
import Testing

@Suite("PlaybackErrorGate")
struct PlaybackErrorGateTests {
    @Test("Non-fatal decoder hiccup while position advances is ignored")
    func transientIgnored() {
        var gate = PlaybackErrorGate()
        gate.onPosition(10.0)
        let delay = gate.onError("ffmpeg: decode error at frame 120", position: 10.0, mediaOpened: true)
        #expect(delay == 3.0)
        let resolved = gate.resolve(position: 11.0)
        #expect(resolved == nil)
        #expect(gate.pending == nil)
    }

    @Test("Permanent error before first playback progress uses fast window and commits")
    func permanentFastPath() {
        var gate = PlaybackErrorGate()
        gate.onPosition(0)
        let delay = gate.onError("HTTP error 404 Not Found", position: 0, mediaOpened: false)
        #expect(delay == 1.0)
        let confirmed = gate.resolve(position: 0.1)
        #expect(confirmed == "HTTP error 404 Not Found")
    }

    @Test("Confirmed error recovers once position advances by recoverThreshold")
    func recovery() {
        var gate = PlaybackErrorGate()
        _ = gate.onError("stream stalled", position: 20.0, mediaOpened: true)
        let committed = gate.resolve(position: 20.2)
        #expect(committed == "stream stalled")
        let tooEarly = gate.recovered(position: 20.8)
        let onTime = gate.recovered(position: 21.3)
        let again = gate.recovered(position: 25.0)
        #expect(!tooEarly)
        #expect(onTime)
        #expect(!again)
    }

    @Test("Force-seekable hint is ignored; seek failure does not overwrite pending cause")
    func specialStrings() {
        var gate = PlaybackErrorGate()
        let ignored = gate.onError("You can force it with '--force-seekable=yes'.", position: 0, mediaOpened: false)
        let first = gate.onError("first cause", position: 0, mediaOpened: true)
        let merged = gate.onError("Cannot seek in this stream.", position: 0, mediaOpened: true)
        #expect(ignored == nil)
        #expect(first != nil)
        #expect(merged == nil)
        #expect(gate.pending == "first cause")
    }
}

@Suite("ParseTargetPlanner")
struct ParseTargetPlannerTests {
    @Test("json:, parse: and plain URLs select their respective parse strategies")
    func targetKinds() {
        #expect(
            ParseTargetPlanner.plan(
                playResult: PlayResult(url: "json:https://api.test/jx.php?url=abc"), useParse: false
            )
            .kind == .inlineJSON(endpoint: "https://api.test/jx.php?url=abc"))
        #expect(
            ParseTargetPlanner.plan(playResult: PlayResult(url: "parse:极速解析"), useParse: false).kind
                == .namedParse(name: "极速解析"))
        #expect(
            ParseTargetPlanner.plan(
                playResult: PlayResult(url: "json:https://api.test/x"), useParse: true
            ).kind == .configurationDefault)
        #expect(
            ParseTargetPlanner.plan(playResult: PlayResult(url: "https://cdn.test/a.m3u8"), useParse: false).kind
                == .direct)
    }

    @Test("jsonParse handles data wrapper, video:// prefix, // scheme and merged headers")
    func jsonParsing() {
        let body = """
            {"header":{"Referer":"https://outer.test/","X-Outer":"1"},
             "data":{"url":"//cdn.test/live/index.m3u8","parse":"1",
                     "header":{"User-Agent":"InnerUA/1.0"},"user-agent":"UA2"}}
            """
        let result = ParseTargetPlanner.parseJSONResponse(body)
        #expect(result?.url == "http://cdn.test/live/index.m3u8")
        #expect(result?.parse == true)
        #expect(result?.header["Referer"] == "https://outer.test/")
        #expect(result?.header["User-Agent"] == "UA2")

        let video = ParseTargetPlanner.parseJSONResponse(#"{"url":"video://https://cdn.test/x.mp4"}"#)
        #expect(video?.url == "https://cdn.test/x.mp4" && video?.parse == true)

        #expect(ParseTargetPlanner.parseJSONResponse(#"{"url":"javascript:alert(1)"}"#) == nil)
        #expect(ParseTargetPlanner.parseJSONResponse("not json") == nil)
    }

    @Test("Failure messages separate timeout, explicit reason and all-lines exhaustion")
    func failureText() {
        #expect(ParseTargetPlanner.failureMessage(reason: "源方已关闭") == "源方已关闭")
        #expect(ParseTargetPlanner.failureMessage(reason: nil, isTimeout: true) == "解析播放地址超时，请稍后重试或换一条线路")
        #expect(ParseTargetPlanner.failureMessage(reason: nil, allLinesFailed: true) == "所有备用线路均不可用，请稍后重试")
    }
}

@Suite("LineSwitchPlanner")
struct LineSwitchPlannerTests {
    @Test("Episode name normalization handles full-width digits, 第/集 wrappers and leading zeros")
    func normalization() {
        #expect(LineSwitchPlanner.normalizeEpisodeName("第01集") == "1")
        #expect(LineSwitchPlanner.normalizeEpisodeName(" １ 集 ") == "1")
        #expect(LineSwitchPlanner.normalizeEpisodeName("第03话") == "3")
        #expect(LineSwitchPlanner.normalizeEpisodeName("第12期") == "12")
        #expect(LineSwitchPlanner.normalizeEpisodeName("0") == "0")
        #expect(LineSwitchPlanner.normalizeEpisodeName("000") == "0")
    }

    @Test("Plans same-index fallback lines excluding current, tried and identical URLs")
    func planning() {
        let sources = [
            PlayFrom(
                flag: "hd",
                episodes: [
                    Episode(name: "1", url: "https://a.test/1.m3u8"), Episode(name: "2", url: "https://a.test/2.m3u8"),
                ]),
            PlayFrom(
                flag: "sd",
                episodes: [
                    Episode(name: "1", url: "https://b.test/1.m3u8"), Episode(name: "2", url: "https://b.test/2.m3u8"),
                ]),
            PlayFrom(flag: "dup", episodes: [Episode(name: "1", url: "https://a.test/1.m3u8")]),
            PlayFrom(flag: "short", episodes: [Episode(name: "1", url: "https://c.test/1.m3u8")]),
        ]
        let candidates = LineSwitchPlanner.planCandidates(
            sources: sources, currentSourceIndex: 0, episodeIndex: 1,
            currentEpisodeURL: "https://a.test/2.m3u8", tried: [], maxCandidates: 5)
        #expect(candidates.map(\.flag) == ["sd"], "only lines with episode index 1 and distinct URLs")

        let ep0 = LineSwitchPlanner.planCandidates(
            sources: sources, currentSourceIndex: 0, episodeIndex: 0,
            currentEpisodeURL: "https://a.test/1.m3u8",
            tried: [LineSwitchPlanner.lineSwitchKey(sourceIndex: 1, flag: "sd")],
            maxCandidates: 5)
        #expect(ep0.map(\.flag) == ["short"])
    }

    @Test("Buffering rescue allows opaque spider handles across different line flags but not duplicate pairs")
    func bufferingOpaque() {
        let sources = [
            PlayFrom(flag: "lineA", episodes: [Episode(name: "1", url: #"{"fid":"123"}"#)]),
            PlayFrom(flag: "lineB", episodes: [Episode(name: "1", url: #"{"fid":"123"}"#)]),
            PlayFrom(flag: "lineC", episodes: [Episode(name: "1", url: #"{"fid":"123"}"#)]),
        ]
        let candidates = LineSwitchPlanner.planCandidates(
            sources: sources, currentSourceIndex: 0, episodeIndex: 0,
            currentEpisodeURL: sources[0].episodes[0].url, tried: [], maxCandidates: 5, forBuffering: true)
        #expect(candidates.map(\.flag) == ["lineB", "lineC"])
        #expect(!LineSwitchPlanner.isOpaqueEpisodeID("https://cdn.test/1.m3u8"))
        #expect(LineSwitchPlanner.isOpaqueEpisodeID("opaque-token-42"))
    }

    @Test("episodeDeclaresFileSize requires JSON file_name and matching size")
    func fileSizeCheck() {
        #expect(
            LineSwitchPlanner.episodeDeclaresFileSize(handle: #"{"file_name":"a.mp4","size":12345}"#, fileSize: 12_345))
        #expect(
            LineSwitchPlanner.episodeDeclaresFileSize(
                handle: #"{"file_name":"a.mp4","size":"12345"}"#, fileSize: 12_345))
        #expect(
            !LineSwitchPlanner.episodeDeclaresFileSize(handle: #"{"file_name":"a.mp4","size":99}"#, fileSize: 12_345))
        #expect(!LineSwitchPlanner.episodeDeclaresFileSize(handle: #"{"size":12345}"#, fileSize: 12_345))
    }
}
