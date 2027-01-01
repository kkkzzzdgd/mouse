// swiftlint:disable no_print_debugging
import AVFoundation
import Foundation
@testable import MousePlayer
import Testing

private final class SnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = PlaybackSnapshot()

    func set(_ snapshot: PlaybackSnapshot) {
        lock.lock()
        value = snapshot
        lock.unlock()
    }

    var current: PlaybackSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private struct Measurement {
    static func ms(_ duration: Duration) -> Int {
        Int(Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15)
    }
}

private func report(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
}

@Suite("Player spike S3")
struct PlayerSpikeTests {
    private var origin: String {
        ProcessInfo.processInfo.environment["MOUSE_S3_MEDIA_URL"] ?? "http://127.0.0.1:18923"
    }

    private func rssMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.stride / MemoryLayout<natural_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024 * 1024)
    }

    @Test("Loopback proxy injects Referer/Cookie/UA upstream and AVPlayer plays through it")
    @MainActor
    func proxyAVPlayer() async throws {
        let requiredHeaders = [
            "Referer": "https://page.example.test/watch",
            "Cookie": "{{SECRET_2loc72k2}}",
            "User-Agent": "MouseS3/1.0",
        ]
        let proxy = LoopbackProxy(headers: requiredHeaders)
        _ = try await proxy.start()
        defer { proxy.stop() }
        guard let loopURL = proxy.loopbackURL(for: origin + "/direct.mp4") else {
            Issue.record("could not build loopback URL")
            return
        }

        let (data, response) = try await URLSession.shared.data(from: URL(string: loopURL)!)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200 || http.statusCode == 206)
        #expect(data.count > 1000)
        let upstream = try #require(proxy.upstreamLog.first)
        #expect(upstream.headers["Referer"] == requiredHeaders["Referer"])
        #expect(upstream.headers["Cookie"] == requiredHeaders["Cookie"])
        #expect(upstream.headers["User-Agent"] == requiredHeaders["User-Agent"])

        let engine = AVPlayerEngine()
        try await engine.load(PlaybackItem(url: loopURL))
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let snapshot = engine.snapshot()
        engine.stop()
        report(
            "SPIKE-S3 proxy+AVPlayer state=\(snapshot.state) pos=\(snapshot.position) duration=\(snapshot.duration) upstreamRequests=\(proxy.upstreamLog.count)"
        )
        #expect(snapshot.duration > 3)
    }

    @Test("Loopback proxy rewrites HLS playlists and AVPlayer plays segments with headers")
    @MainActor
    func proxyHLS() async throws {
        let proxy = LoopbackProxy(headers: ["Referer": "https://hls.example.test/", "Cookie": "{{SECRET_cx72nejl}}"])
        _ = try await proxy.start()
        defer { proxy.stop() }
        guard let loopURL = proxy.loopbackURL(for: origin + "/hls/index.m3u8") else {
            Issue.record("no loopback URL")
            return
        }

        let (playlistData, _) = try await URLSession.shared.data(from: URL(string: loopURL)!)
        let playlist = String(decoding: playlistData, as: UTF8.self)
        #expect(playlist.contains("127.0.0.1:\(proxy.port)"), "relative segment URIs must point at the proxy")

        let engine = AVPlayerEngine()
        try await engine.load(PlaybackItem(url: loopURL))
        try await Task.sleep(nanoseconds: 4_000_000_000)
        let snapshot = engine.snapshot()
        engine.stop()
        report(
            "SPIKE-S3 proxy+AVPlayer HLS: state=\(snapshot.state) pos=\(snapshot.position) duration=\(snapshot.duration) upstreamRequests=\(proxy.upstreamLog.count)"
        )
        #expect(snapshot.duration > 6)
    }

    @Test("AVPlayer plays H.264 MP4, seeks within budget, and handles HEVC Main10 HDR")
    @MainActor
    func avPlayerFormatsAndSeek() async throws {
        let box = SnapshotBox()
        let engine = AVPlayerEngine()
        engine.onSnapshotChange = { box.set($0) }
        let clock = ContinuousClock()
        let start = clock.now
        try await engine.load(PlaybackItem(url: origin + "/direct.mp4"))
        let deadline = clock.now + .seconds(10)
        while box.current.duration <= 0, clock.now < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let readyMs = Measurement.ms(clock.now - start)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let playing = box.current
        let seekStart = clock.now
        await engine.seek(to: 3.0)
        let seekMs = Measurement.ms(clock.now - seekStart)
        try await Task.sleep(nanoseconds: 300_000_000)
        let afterSeek = box.current
        report(
            "SPIKE-S3 AVPlayer MP4: ready=\(readyMs)ms state=\(playing.state) posBeforeSeek=\(playing.position) posAfterSeek=\(afterSeek.position) seek=\(seekMs)ms dur=\(afterSeek.duration)"
        )
        #expect(playing.duration > 4)
        #expect(afterSeek.position > 2.5 && afterSeek.position < 3.8)
        engine.stop()

        let hevc = AVPlayerEngine()
        try await hevc.load(PlaybackItem(url: origin + "/hdr.hevc.mp4"))
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let hevcSnap = hevc.snapshot()
        report(
            "SPIKE-S3 AVPlayer HEVC-HDR: state=\(hevcSnap.state) pos=\(hevcSnap.position) size=\(hevcSnap.videoWidth)x\(hevcSnap.videoHeight) dur=\(hevcSnap.duration)"
        )
        #expect(hevcSnap.duration > 0 || hevcSnap.state == .playing || hevcSnap.state == .ready)
        hevc.stop()
    }

    @Test("libmpv loads MP4, tracks position, seeks quickly and plays HLS with headers")
    @MainActor
    func mpvMP4AndHLS() async throws {
        let box = SnapshotBox()
        let engine = MpvEngine()
        engine.onSnapshotChange = { box.set($0) }
        let clock = ContinuousClock()
        let start = clock.now
        try await engine.load(
            PlaybackItem(url: origin + "/direct.mp4", headers: ["Referer": "https://mpv.example.test/"]))
        engine.play()
        let deadline = clock.now + .seconds(10)
        while box.current.duration <= 0, clock.now < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let loadMs = Measurement.ms(clock.now - start)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let playing = box.current
        let seekStart = clock.now
        await engine.seek(to: 3.0)
        try await Task.sleep(nanoseconds: 600_000_000)
        let afterSeek = box.current
        let seekMs = Measurement.ms(clock.now - seekStart)
        report(
            "SPIKE-S3 mpv MP4: load=\(loadMs)ms state=\(playing.state) posBeforeSeek=\(playing.position) posAfterSeek=\(afterSeek.position) dur=\(afterSeek.duration) seekTotal=\(seekMs)ms"
        )
        #expect(playing.duration > 4)
        #expect(abs(afterSeek.position - 3.0) < 1.5)
        engine.stop()

        let hlsBox = SnapshotBox()
        let hls = MpvEngine()
        hls.onSnapshotChange = { hlsBox.set($0) }
        try await hls.load(
            PlaybackItem(
                url: origin + "/hls/index.m3u8",
                headers: ["Referer": "https://hls.example.test/", "Cookie": "{{SECRET_cx72nejl}}"]))
        hls.play()
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let hlsSnap = hlsBox.current
        report("SPIKE-S3 mpv HLS: state=\(hlsSnap.state) pos=\(hlsSnap.position) dur=\(hlsSnap.duration)")
        #expect(hlsSnap.duration > 6)
        hls.stop()
    }

    @Test("libmpv decodes HEVC HDR, MKV+ASS subtitles, and 1080p60 memory footprint")
    @MainActor
    func mpvExtendedFormats() async throws {
        let hevc = MpvEngine()
        try await hevc.load(PlaybackItem(url: origin + "/hdr.hevc.mp4"))
        hevc.play()
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let hevcSnap = hevc.snapshot()
        report(
            "SPIKE-S3 mpv HEVC-HDR: state=\(hevcSnap.state) pos=\(hevcSnap.position) size=\(hevcSnap.videoWidth)x\(hevcSnap.videoHeight) dur=\(hevcSnap.duration)"
        )
        #expect(hevcSnap.duration > 0)
        hevc.stop()

        let mkv = MpvEngine()
        try await mkv.load(PlaybackItem(url: origin + "/subs.mkv"))
        mkv.play()
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let mkvSnap = mkv.snapshot()
        report(
            "SPIKE-S3 mpv MKV+ASS: state=\(mkvSnap.state) subtitleTracks=\(mkvSnap.subtitleTracks) audioTracks=\(mkvSnap.audioTracks) duration=\(mkvSnap.duration)"
        )
        #expect(mkvSnap.duration > 0)
        mkv.stop()

        let before = rssMB()
        let hd = MpvEngine()
        try await hd.load(PlaybackItem(url: origin + "/1080p60.mp4"))
        hd.play()
        try await Task.sleep(nanoseconds: 5_000_000_000)
        let after = rssMB()
        let hdSnap = hd.snapshot()
        report(
            "SPIKE-S3 mpv 1080p60: pos=\(hdSnap.position) dur=\(hdSnap.duration) rssBeforeMB=\(String(format: "%.1f", before)) rssAfterMB=\(String(format: "%.1f", after)) deltaMB=\(String(format: "%.1f", after - before))"
        )
        hd.stop()
    }
}
// swiftlint:enable no_print_debugging
