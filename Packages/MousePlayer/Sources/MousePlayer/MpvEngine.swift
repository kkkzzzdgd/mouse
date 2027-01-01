import Foundation
import Libmpv

/// The compatibility kernel: libmpv (via MPVKit) for containers, codecs and subtitles AVPlayer
/// cannot handle (RTSP/RTMP, MKV, embedded ASS subtitles, exotic audio tracks).
///
/// For spike and early integration it uses `vo=null` (no video layer) which is enough to verify
/// demuxing, decoding, seeking, tracks and header passing; attaching a Metal/CAMetalLayer video
/// output is an M3 task.
@MainActor
public final class MpvEngine: PlaybackEngine {
    public let name = "mpv"
    public var onSnapshotChange: (@MainActor (PlaybackSnapshot) -> Void)?

    private var handle: OpaquePointer?
    private var cachedState: PlaybackState = .idle
    private var pollTimer: Timer?

    public init() {}

    private func createHandleIfNeeded() -> Bool {
        if handle != nil { return true }
        guard let context = mpv_create() else { return false }
        mpv_set_option_string(context, "vo", "null")
        mpv_set_option_string(context, "ao", "null")
        mpv_set_option_string(context, "sub-auto", "fuzzy")
        mpv_set_option_string(context, "network-timeout", "15")
        mpv_set_option_string(context, "cache", "auto")
        mpv_set_option_string(context, "demuxer-max-bytes", "64MiB")
        guard mpv_initialize(context) >= 0 else {
            mpv_destroy(context)
            return false
        }
        handle = context
        startPolling()
        return true
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshFromEvents() }
        }
    }

    private func refreshFromEvents() {
        guard let handle else { return }
        while true {
            guard let event = mpv_wait_event(handle, 0), event.pointee.event_id != MPV_EVENT_NONE else { break }
            switch event.pointee.event_id {
            case MPV_EVENT_END_FILE:
                cachedState = .ended
            case MPV_EVENT_PLAYBACK_RESTART:
                cachedState = .playing
            default:
                break
            }
        }
        if readProperty("pause") == "yes", cachedState == .playing { cachedState = .paused }
        emit()
    }

    public func load(_ item: PlaybackItem) async throws {
        guard createHandleIfNeeded(), let handle else {
            throw MpvError.couldNotInitialize
        }
        cachedState = .loading
        emit()
        // Headers for mpv's http/https demuxer: user-agent plus http-header-fields joined by commas.
        mpv_set_option_string(handle, "user-agent", item.headers["User-Agent"] ?? "MousePlayer/1.0")
        var extraHeaders: [String] = []
        for (name, value) in item.headers where name.lowercased() != "user-agent" {
            extraHeaders.append("\(name): \(value)")
        }
        let joined = extraHeaders.joined(separator: ",")
        joined.withCString { value in
            _ = mpv_set_property_string(handle, "http-header-fields", value)
        }

        let code = runCommand(["loadfile", item.url])
        if code < 0 {
            cachedState = .failed("loadfile failed (\(code))")
            emit()
            throw MpvError.loadFailed(code)
        }
        cachedState = .ready
        emit()
    }

    public func play() {
        guard let handle else { return }
        mpv_set_property_string(handle, "pause", "no")
        cachedState = .playing
        emit()
    }

    public func pause() {
        guard let handle else { return }
        mpv_set_property_string(handle, "pause", "yes")
        cachedState = .paused
        emit()
    }

    public func seek(to seconds: TimeInterval) async {
        guard handle != nil else { return }
        _ = runCommand(["seek", "\(seconds)", "absolute", "exact"])
        emit()
    }

    public func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        if let handle {
            mpv_terminate_destroy(handle)
            self.handle = nil
        }
        cachedState = .idle
        emit()
    }

    public func snapshot() -> PlaybackSnapshot {
        let position = propertyDouble("time-pos") ?? 0
        let duration = propertyDouble("duration") ?? 0
        return PlaybackSnapshot(
            state: cachedState,
            position: position.isFinite ? max(0, position) : 0,
            duration: duration.isFinite ? max(0, duration) : 0,
            audioTracks: trackNames(type: "audio"),
            subtitleTracks: trackNames(type: "sub"),
            videoWidth: Int(propertyDouble("width") ?? 0),
            videoHeight: Int(propertyDouble("height") ?? 0)
        )
    }

    private func propertyDouble(_ name: String) -> Double? {
        guard let handle, let value = mpv_get_property_string(handle, name) else { return nil }
        let text = String(cString: value)
        mpv_free(value)
        return Double(text)
    }

    private func trackNames(type: String) -> [String] {
        guard handle != nil, let count = propertyDouble("track-list/count"), count > 0 else { return [] }
        var names: [String] = []
        for index in 0..<Int(count) {
            if readProperty("track-list/\(index)/type") == type {
                let title = readProperty("track-list/\(index)/title") ?? ""
                let lang = readProperty("track-list/\(index)/lang") ?? ""
                if !title.isEmpty {
                    names.append(title)
                } else if !lang.isEmpty {
                    names.append("\(type):\(lang)")
                } else {
                    names.append("\(type)#\(index + 1)")
                }
            }
        }
        return names
    }

    private func runCommand(_ arguments: [String]) -> Int32 {
        guard let handle else { return -1 }
        let allocated: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        var pointers: [UnsafePointer<CChar>?] = allocated.map { item in
            item.map { UnsafePointer<CChar>($0) }
        }
        pointers.append(nil)
        defer {
            for item in allocated where item != nil {
                free(item)
            }
        }
        return pointers.withUnsafeMutableBufferPointer { buffer in
            mpv_command(handle, buffer.baseAddress)
        }
    }

    private func readProperty(_ path: String) -> String? {
        guard let handle, let value = mpv_get_property_string(handle, path) else { return nil }
        let text = String(cString: value)
        mpv_free(value)
        return text
    }

    private func emit() {
        onSnapshotChange?(snapshot())
    }

    public enum MpvError: Error, CustomStringConvertible {
        case couldNotInitialize
        case loadFailed(Int32)

        public var description: String {
            switch self {
            case .couldNotInitialize: "could not initialize libmpv"
            case .loadFailed(let code): "mpv loadfile failed with code \(code)"
            }
        }
    }
}
