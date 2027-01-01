import Foundation

public enum SubtitleFormat: String, Sendable, Hashable, Codable, CaseIterable {
    case srt, webvtt, ass, ttml, unknown
}

/// Position/alignment metadata of an ASS or VTT cue.
public struct SubtitlePosition: Sendable, Hashable, Equatable {
    /// 1–9 numpad-style alignment (1 = bottom-left, 5 = middle-center, 9 = top-right); `nil` = default.
    public var alignment: Int?
    public var xPercent: Double?
    public var yPercent: Double?

    public init(alignment: Int? = nil, xPercent: Double? = nil, yPercent: Double? = nil) {
        self.alignment = alignment
        self.xPercent = xPercent
        self.yPercent = yPercent
    }
}

/// One subtitle line on the screen between `start` and `end` seconds.
public struct SubtitleCue: Sendable, Hashable, Equatable {
    public var id: String
    public var start: TimeInterval
    public var end: TimeInterval
    /// Plain text with line breaks (`\n`), tags stripped.
    public var text: String
    public var position: SubtitlePosition

    public init(id: String, start: TimeInterval, end: TimeInterval, text: String, position: SubtitlePosition = .init())
    {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.position = position
    }
}

public struct SubtitleTrack: Sendable, Hashable {
    public var format: SubtitleFormat
    public var cues: [SubtitleCue]
    /// ASS `PlayResX`/`PlayResY` for scaling coordinates, if declared.
    public var playRes: (width: Double, height: Double)?

    public init(format: SubtitleFormat, cues: [SubtitleCue], playRes: (width: Double, height: Double)? = nil) {
        self.format = format
        self.cues = cues
        self.playRes = playRes
    }

    public static func == (lhs: SubtitleTrack, rhs: SubtitleTrack) -> Bool {
        lhs.format == rhs.format && lhs.cues == rhs.cues
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(format)
        hasher.combine(cues)
    }

    /// Cues active at `time` in seconds, in cue order (sorted by start).
    public func activeCues(at time: TimeInterval) -> [SubtitleCue] {
        cues.filter { $0.start <= time && time < $0.end }
    }
}
