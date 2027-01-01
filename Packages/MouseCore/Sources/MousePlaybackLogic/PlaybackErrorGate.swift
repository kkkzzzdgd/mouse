import Foundation

/// Classification of a playback failure text (whether it is worth fast-failing on before playback ever started).
public enum PlaybackFailureKind: Sendable, Hashable {
    /// 404 / NXDOMAIN / connection refused etc.: unlikely to heal by waiting a few more seconds.
    case permanent
    /// Decoder/frame/HLS segment hiccups that often recover on their own.
    case transient
}

/// Pure classification of common mpv / ffmpeg / AVPlayer error strings (port of xiugou-tv `play_failure_text.dart`).
public enum PlaybackErrorClassifier {
    public static func classify(_ message: String) -> PlaybackFailureKind {
        let lower = message.lowercased()
        let permanentSignals = [
            "404", "403", "410", "401", "403 forbidden",
            "name not known", "could not resolve", "nodename nor servname", "no address associated",
            "connection refused", "unknown host", "errno=11001", "server returned 4", "not found",
            "file does not exist", "invalid data found",
        ]
        return permanentSignals.contains { lower.contains($0) } ? .permanent : .transient
    }
}

/// Makes playback errors "pending" first and confirms them as fatal only if playback position
/// stops advancing (xiugou-tv §56 `PlaybackErrorGate`).
///
/// mpv/libmpv pushes many non-fatal `error` lines (a single dropped frame, ffmpeg TCP reconnect,
/// skipped HLS segment, missing external subtitle). Treating the first one as fatal produces
/// "error dialog shown while video keeps playing". Feed positions via ``onPosition(_:)`` and
/// drive the returned confirmation deadline via ``resolve(position:)``.
public struct PlaybackErrorGate: Sendable, Equatable {
    public var confirmWindow: TimeInterval
    public var fastWindow: TimeInterval
    public var progressThreshold: TimeInterval
    public var recoverThreshold: TimeInterval

    private var pendingText: String?
    private var pendingBase: TimeInterval = 0
    private var committedBase: TimeInterval?
    private var progressed = false
    private var lastPosition: TimeInterval?

    public init(
        confirmWindow: TimeInterval = 3.0,
        fastWindow: TimeInterval = 1.0,
        progressThreshold: TimeInterval = 0.5,
        recoverThreshold: TimeInterval = 1.0
    ) {
        self.confirmWindow = confirmWindow
        self.fastWindow = fastWindow
        self.progressThreshold = progressThreshold
        self.recoverThreshold = recoverThreshold
    }

    public var pending: String? { pendingText }

    public mutating func reset() {
        pendingText = nil
        pendingBase = 0
        committedBase = nil
        progressed = false
        lastPosition = nil
    }

    public mutating func onPosition(_ position: TimeInterval) {
        if let last = lastPosition, position > last {
            progressed = true
        }
        lastPosition = position
    }

    /// Reports a candidate error at the current playback position.
    ///
    /// - Returns: seconds to wait before calling ``resolve(position:)``, or `nil` when the error
    ///   is ignored or merged into an already pending confirmation timer.
    public mutating func onError(_ error: String, position: TimeInterval, mediaOpened: Bool) -> TimeInterval? {
        let text = error.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "You can force it with '--force-seekable=yes'." { return nil }
        if pendingText != nil {
            if text != "Cannot seek in this stream." {
                pendingText = error
            }
            return nil
        }
        pendingText = error
        pendingBase = position
        let permanent = PlaybackErrorClassifier.classify(error) == .permanent
        return permanent && !progressed && !mediaOpened ? fastWindow : confirmWindow
    }

    /// Called when the confirmation timer fires.
    ///
    /// Returns the confirmed fatal error text, or `nil` if playback advanced past
    /// ``progressThreshold`` (non-fatal).
    public mutating func resolve(position: TimeInterval) -> String? {
        guard let error = pendingText else { return nil }
        pendingText = nil
        if position - pendingBase >= progressThreshold {
            return nil
        }
        committedBase = position
        return error
    }

    /// After a fatal error was confirmed, position advancing past `recoverThreshold` clears the
    /// error state (fires only once per committed error).
    public mutating func recovered(position: TimeInterval) -> Bool {
        guard let base = committedBase else { return false }
        if position - base < recoverThreshold { return false }
        committedBase = nil
        return true
    }
}
