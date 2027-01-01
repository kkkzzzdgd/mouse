import Foundation
import MouseModels

public struct LineCandidate: Sendable, Hashable {
    public var sourceIndex: Int
    public var episodeIndex: Int
    public var flag: String
    public var episode: Episode

    public var key: String {
        LineSwitchPlanner.lineSwitchKey(sourceIndex: sourceIndex, flag: flag)
    }
}

/// Plans same-site fallback lines when an episode fails or buffers too long
/// (xiugou-tv `line_switch_planner.dart` behaviour spec).
///
/// Matches by **original episode index on the line** (never substitutes a different episode number
/// silently), skips lines already in `tried` and episodes with the exact same URL (except opaque
/// spider handles under buffering rescue where two different flags may resolve differently).
public enum LineSwitchPlanner {
    public static func lineSwitchKey(sourceIndex: Int, flag: String) -> String {
        "\(sourceIndex)\u{0}\(flag)"
    }

    /// Deterministic normalization of episode titles:
    /// full-width → half-width, whitespace stripped, `第` prefix and `集/话/期/回` suffix removed,
    /// leading zeros stripped (`第01集` / `01` → `1`), lowercased.
    public static func normalizeEpisodeName(_ value: String) -> String {
        var scalars = String.UnicodeScalarView()
        for rune in value.unicodeScalars {
            if rune.value >= 0xFF01 && rune.value <= 0xFF5E {
                scalars.append(Unicode.Scalar(rune.value - 0xFEE0) ?? rune)
            } else if rune.value == 0x3000 {
                scalars.append(" ")
            } else {
                scalars.append(rune)
            }
        }
        var text = String(scalars).lowercased().components(separatedBy: .whitespacesAndNewlines).joined()
        if text.hasPrefix("第") { text.removeFirst() }
        for suffix in ["集", "话", "期", "回"] where text.hasSuffix(suffix) {
            text.removeLast()
            break
        }
        if !text.isEmpty, text.allSatisfy({ $0.isNumber }) {
            while text.count > 1 && text.hasPrefix("0") {
                text.removeFirst()
            }
        }
        return text
    }

    public static func matchEpisode(in source: PlayFrom, episodeIndex: Int) -> Int? {
        guard episodeIndex >= 0, episodeIndex < source.episodes.count else { return nil }
        return episodeIndex
    }

    /// Plans fallback candidates on other lines of the same title.
    ///
    /// - Returns: candidates in line order, or empty if none qualify.
    /// - Parameters:
    ///   - sources: all lines of the current title in site order.
    ///   - currentSourceIndex: index of the active line in `sources`.
    ///   - episodeIndex: index of the episode playing (or failing) on `sources[currentSourceIndex]`.
    ///   - currentEpisodeURL: raw URL/episode handle currently being played.
    ///   - tried: ``lineSwitchKey(sourceIndex:flag:)`` values already attempted in this session.
    ///   - maxCandidates: maximum candidates to return.
    ///   - forBuffering: when true, lines already tried once may be retried for opaque spider handles
    ///     (different line flags often resolve the same episode token to different real streams).
    public static func planCandidates(
        sources: [PlayFrom],
        currentSourceIndex: Int,
        episodeIndex: Int,
        currentEpisodeURL: String,
        tried: Set<String>,
        maxCandidates: Int = 2,
        forBuffering: Bool = false
    ) -> [LineCandidate] {
        guard episodeIndex >= 0, maxCandidates > 0,
            currentSourceIndex >= 0, currentSourceIndex < sources.count,
            episodeIndex < sources[currentSourceIndex].episodes.count
        else { return [] }

        let targetURL = currentEpisodeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentFlag = sources[currentSourceIndex].flag.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidates: [LineCandidate] = []

        var seenLineAndURL = Set<String>()

        for (sourceIndex, source) in sources.enumerated() where sourceIndex != currentSourceIndex {
            if tried.contains(lineSwitchKey(sourceIndex: sourceIndex, flag: source.flag)) {
                // Buffering rescue allows retrying a previously tried line for opaque spider handles,
                // because a different line flag (or fresh spider session) may resolve a different stream.
                let opaqueRetry =
                    forBuffering && source.episodes.indices.contains(episodeIndex)
                    && isOpaqueEpisodeID(source.episodes[episodeIndex].url)
                if !opaqueRetry { continue }
            }
            guard let match = matchEpisode(in: source, episodeIndex: episodeIndex) else { continue }
            let episode = source.episodes[match]
            let url = episode.url.trimmingCharacters(in: .whitespacesAndNewlines)
            if url.isEmpty { continue }

            let lineFlag = source.flag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard seenLineAndURL.insert("\(lineFlag)\u{0}\(url)").inserted else { continue }

            if url == targetURL {
                let allowOpaque =
                    forBuffering
                    && lineFlag != currentFlag
                    && isOpaqueEpisodeID(url)
                if !allowOpaque { continue }
            }

            candidates.append(
                LineCandidate(sourceIndex: sourceIndex, episodeIndex: match, flag: source.flag, episode: episode))
            if candidates.count >= maxCandidates { break }
        }
        return candidates
    }

    /// Whether an episode handle is an opaque spider token rather than a direct media URL.
    ///
    /// JSON parameters may themselves contain URLs, so
    /// non-JSON values with schemes, slashes or media file extensions are excluded.
    static func isOpaqueEpisodeID(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") {
            return (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) is [String: Any]
        }
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix(".") || trimmed.contains("/") || trimmed.contains("\\") { return false }
        if trimmed.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil {
            return false
        }
        if trimmed.range(of: #"\.[a-zA-Z0-9]{1,6}([?#].*)?$"#, options: .regularExpression) != nil {
            return false
        }
        return true
    }

    /// Only trust declared file sizes when a file-type handle carries `file_name` and `size`
    /// matching the actual file (xiugou-tv `episodeDeclaresFileSize`).
    public static func episodeDeclaresFileSize(handle: String, fileSize: Int64) -> Bool {
        guard fileSize > 0 else { return false }
        let trimmed = handle.drop(while: { $0.isWhitespace })
        guard trimmed.hasPrefix("{"),
            let object = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any],
            let name = object["file_name"] as? String,
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        if let size = object["size"] as? NSNumber {
            return size.int64Value == fileSize
        }
        if let sizeString = object["size"] as? String, let size = Int64(sizeString) {
            return size == fileSize
        }
        return false
    }
}
