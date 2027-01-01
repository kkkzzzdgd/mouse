import AVFoundation
import Foundation

/// The system kernel: AVPlayer for HLS and MP4, best for AirPlay, PiP and Dolby Vision.
@MainActor
public final class AVPlayerEngine: NSObject, PlaybackEngine {
    public let name = "AVPlayer"
    public var onSnapshotChange: (@MainActor (PlaybackSnapshot) -> Void)?

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var observations: [NSKeyValueObservation] = []
    private var currentItem: PlaybackItem?
    private var cachedState: PlaybackState = .idle
    private var currentDuration: TimeInterval = 0

    public func load(_ item: PlaybackItem) async throws {
        stop()
        currentItem = item
        cachedState = .loading
        let asset = AVURLAsset(url: URL(string: item.url)!, options: headerOptions(for: item.headers))
        let avItem = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: avItem)
        self.player = player

        observations = [
            avItem.observe(\.status, options: [.new]) { [weak self] item, _ in
                Task { @MainActor in self?.handleStatus(item.status, error: item.error) }
            },
            avItem.observe(\.duration, options: [.new]) { [weak self] item, _ in
                Task { @MainActor in
                    let seconds = item.duration.seconds
                    if seconds.isFinite, seconds > 0 {
                        self?.currentDuration = seconds
                        self?.emit()
                    }
                }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.updatePlayState() }
            },
        ]
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.emit() }
        }
        player.play()
        emit()
    }

    /// AVPlayer cannot put arbitrary custom headers on every HLS segment (that is what the
    /// loopback proxy is for), but for MP4 / direct URLs `AVURLAssetHTTPHeaderFieldsKey` works
    /// and `AVPlayerItemHTTPHeadersKey` is honoured on the manifest.
    private func headerOptions(for headers: [String: String]) -> [String: Any]? {
        guard !headers.isEmpty else { return nil }
        return ["AVURLAssetHTTPHeaderFieldsKey": headers]
    }

    private func handleStatus(_ status: AVPlayerItem.Status, error: Error?) {
        switch status {
        case .readyToPlay:
            if cachedState != .ended { cachedState = .ready }
            let duration = player?.currentItem?.duration.seconds ?? 0
            if duration.isFinite, duration > 0 { currentDuration = duration }
        case .failed:
            cachedState = .failed(error?.localizedDescription ?? "AVPlayer item failed")
        case .unknown:
            break
        @unknown default:
            break
        }
        emit()
    }

    private func updatePlayState() {
        guard let player else { return }
        if case .failed = cachedState {
            emit()
            return
        }
        if cachedState == .ended {
            emit()
            return
        }
        switch player.timeControlStatus {
        case .playing: cachedState = .playing
        case .paused: cachedState = currentDuration > 0 && position >= currentDuration - 0.5 ? .ended : .paused
        case .waitingToPlayAtSpecifiedRate: cachedState = .loading
        @unknown default: break
        }
        emit()
    }

    private var position: TimeInterval {
        let value = player?.currentTime().seconds ?? 0
        return value.isFinite ? max(0, value) : 0
    }

    public func play() {
        player?.play()
        emit()
    }

    public func pause() {
        player?.pause()
        emit()
    }

    public func seek(to seconds: TimeInterval) async {
        guard let player else { return }
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                continuation.resume()
            }
        }
        emit()
    }

    public func stop() {
        if let observer = timeObserver, let player {
            player.removeTimeObserver(observer)
        }
        timeObserver = nil
        observations.removeAll()
        player?.pause()
        player = nil
        cachedState = .idle
        currentDuration = 0
    }

    public func snapshot() -> PlaybackSnapshot {
        PlaybackSnapshot(
            state: cachedState,
            position: position,
            duration: currentDuration,
            audioTracks: [],
            subtitleTracks: [],
            videoWidth: player?.currentItem.map { Int($0.presentationSize.width) } ?? 0,
            videoHeight: player?.currentItem.map { Int($0.presentationSize.height) } ?? 0
        )
    }

    private func emit() {
        onSnapshotChange?(snapshot())
    }
}
