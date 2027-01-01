import Foundation

/// State of a playback session as observed by UI.
public enum PlaybackState: Sendable, Equatable {
    case idle
    case loading
    case ready
    case playing
    case paused
    case ended
    case failed(String)
}

/// Snapshot of current playback for UI updates and telemetry.
public struct PlaybackSnapshot: Sendable, Equatable {
    public var state: PlaybackState
    public var position: TimeInterval
    public var duration: TimeInterval
    /// Audio/video tracks in playback order; UI labels them.
    public var audioTracks: [String]
    public var subtitleTracks: [String]
    public var videoWidth: Int
    public var videoHeight: Int

    public init(
        state: PlaybackState = .idle, position: TimeInterval = 0, duration: TimeInterval = 0,
        audioTracks: [String] = [], subtitleTracks: [String] = [], videoWidth: Int = 0, videoHeight: Int = 0
    ) {
        self.state = state
        self.position = position
        self.duration = duration
        self.audioTracks = audioTracks
        self.subtitleTracks = subtitleTracks
        self.videoWidth = videoWidth
        self.videoHeight = videoHeight
    }
}

/// Everything an engine needs to open one item.
public struct PlaybackItem: Sendable, Hashable {
    public var url: String
    public var headers: [String: String]

    public init(url: String, headers: [String: String] = [:]) {
        self.url = url
        self.headers = headers
    }
}

/// Common interface of the player kernels.
///
/// Both AVPlayer and mpv implement it so `KernelSelector` can fall back between them and UI only
/// talks to this contract. Methods are called on the main thread (UI owns playback state).
@MainActor
public protocol PlaybackEngine: AnyObject {
    var name: String { get }
    var onSnapshotChange: (@MainActor (PlaybackSnapshot) -> Void)? { get set }

    func load(_ item: PlaybackItem) async throws
    func play()
    func pause()
    func seek(to seconds: TimeInterval) async
    func stop()
    func snapshot() -> PlaybackSnapshot
}
