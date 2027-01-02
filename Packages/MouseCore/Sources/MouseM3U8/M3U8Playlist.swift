import Foundation

/// One variant stream of a multi-variant playlist (`#EXT-X-STREAM-INF`).
public struct M3U8Variant: Sendable, Hashable {
    public var uri: String
    public var absoluteURI: String
    public var bandwidth: Int
    public var resolution: String?
    public var codecs: String?
    public var name: String?

    public init(
        uri: String, absoluteURI: String, bandwidth: Int, resolution: String? = nil,
        codecs: String? = nil, name: String? = nil
    ) {
        self.uri = uri
        self.absoluteURI = absoluteURI
        self.bandwidth = bandwidth
        self.resolution = resolution
        self.codecs = codecs
        self.name = name
    }
}

/// One media segment (`#EXTINF` plus any segment-scoped tags and its URI line).
public struct M3U8Segment: Sendable, Hashable {
    public var uri: String
    public var absoluteURI: String
    public var duration: Double
    public var title: String
    /// Tags that belong to this segment (`#EXTINF`, `#EXT-X-KEY`, `#EXT-X-MAP`, etc., without URI).
    public var tags: [String]
    public var discontinuityBefore: Bool

    public init(
        uri: String, absoluteURI: String, duration: Double, title: String,
        tags: [String], discontinuityBefore: Bool
    ) {
        self.uri = uri
        self.absoluteURI = absoluteURI
        self.duration = duration
        self.title = title
        self.tags = tags
        self.discontinuityBefore = discontinuityBefore
    }
}

/// Parsed HLS playlist (either multi-variant or media).
public struct M3U8Playlist: Sendable, Hashable {
    public var baseURL: String
    public var isMultiVariant: Bool
    public var variants: [M3U8Variant]
    public var segments: [M3U8Segment]
    public var targetDuration: Double
    public var hasEndList: Bool

    public init(
        baseURL: String, isMultiVariant: Bool, variants: [M3U8Variant], segments: [M3U8Segment],
        targetDuration: Double, hasEndList: Bool
    ) {
        self.baseURL = baseURL
        self.isMultiVariant = isMultiVariant
        self.variants = variants
        self.segments = segments
        self.targetDuration = targetDuration
        self.hasEndList = hasEndList
    }

    public var duration: Double {
        segments.reduce(0) { $0 + $1.duration }
    }
}

/// Attribute parser for tags like `#EXT-X-STREAM-INF:BANDWIDTH=1280000,RESOLUTION=1920x1080,CODECS="avc1..."`.
enum M3U8Attributes {
    static func parse(_ line: String) -> [String: String] {
        guard let colon = line.firstIndex(of: ":") else { return [:] }
        var rest = Substring(line[line.index(after: colon)...])
        var result: [String: String] = [:]
        while !rest.isEmpty {
            guard let equals = rest.firstIndex(of: "=") else { break }
            let key = String(rest[..<equals]).trimmingCharacters(in: .whitespaces)
            rest = rest[rest.index(after: equals)...]
            let value: String
            if rest.first == "\"" {
                let afterQuote = rest.index(after: rest.startIndex)
                if let closing = rest[afterQuote...].firstIndex(of: "\"") {
                    value = String(rest[afterQuote..<closing])
                    rest = rest[rest.index(after: closing)...]
                } else {
                    value = String(rest[afterQuote...])
                    rest = ""
                }
            } else if let comma = rest.firstIndex(of: ",") {
                value = String(rest[..<comma])
                rest = rest[comma...]
            } else {
                value = String(rest)
                rest = ""
            }
            result[key.uppercased()] = value
            if rest.first == "," { rest = rest.dropFirst() }
        }
        return result
    }
}

public enum M3U8Parser {
    /// Resolves `uri` relative to `baseURL` (both may themselves be absolute).
    public static func absoluteURL(base: String, uri: String) -> String {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") || trimmed.hasPrefix("data:") {
            return trimmed
        }
        guard let baseURL = URL(string: base) else { return trimmed }
        return URL(string: trimmed, relativeTo: baseURL)?.absoluteString ?? trimmed
    }

    /// Parses a playlist body (UTF-8 string, BOM tolerated).
    ///
    /// Returns `nil` if the text is not an M3U8 playlist.
    public static func parse(baseURL: String, content: String) -> M3U8Playlist? {
        var text = content
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let rawLines = text.components(separatedBy: .newlines).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }

        guard rawLines.first == "#EXTM3U" else { return nil }
        let isMultiVariant = rawLines.contains { $0.hasPrefix("#EXT-X-STREAM-INF") }
        return isMultiVariant
            ? parseMultiVariant(baseURL: baseURL, lines: rawLines) : parseMedia(baseURL: baseURL, lines: rawLines)
    }

    private static func parseMultiVariant(baseURL: String, lines: [String]) -> M3U8Playlist {
        var variants: [M3U8Variant] = []
        var pending: [String: String] = [:]
        var targetDuration = 0.0
        var hasEndList = false

        for line in lines {
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                pending = M3U8Attributes.parse(line)
            } else if line.hasPrefix("#EXT-X-TARGETDURATION") {
                targetDuration = durationValue(line) ?? targetDuration
            } else if line == "#EXT-X-ENDLIST" {
                hasEndList = true
            } else if !line.hasPrefix("#") {
                let bandwidth = Int(pending["BANDWIDTH"] ?? "") ?? 0
                variants.append(
                    M3U8Variant(
                        uri: line, absoluteURI: absoluteURL(base: baseURL, uri: line), bandwidth: bandwidth,
                        resolution: pending["RESOLUTION"], codecs: pending["CODECS"], name: pending["NAME"]))
                pending = [:]
            }
        }
        return M3U8Playlist(
            baseURL: baseURL, isMultiVariant: true, variants: variants, segments: [],
            targetDuration: targetDuration, hasEndList: hasEndList)
    }

    private static func parseMedia(baseURL: String, lines: [String]) -> M3U8Playlist {
        var segments: [M3U8Segment] = []
        var pendingTags: [String] = []
        var duration = 0.0
        var title = ""
        var targetDuration = 0.0
        var hasEndList = false
        var discontinuity = false
        var globalTags: [String] = []

        for line in lines where line != "#EXTM3U" {
            if line == "#EXT-X-DISCONTINUITY" {
                // Only attach discontinuity when segments follow; trailing markers are preserved as global tags.
                discontinuity = true
                continue
            }
            if line.hasPrefix("#EXT-X-TARGETDURATION") {
                targetDuration = durationValue(line) ?? targetDuration
                globalTags.append(line)
            } else if line.hasPrefix("#EXTINF") {
                let raw = line.dropFirst(8)
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if let comma = trimmed.firstIndex(of: ",") {
                    duration = Double(trimmed[..<comma].trimmingCharacters(in: .whitespaces)) ?? 0
                    title = String(trimmed[trimmed.index(after: comma)...])
                } else {
                    duration = Double(trimmed) ?? 0
                    title = ""
                }
            } else if line.hasPrefix("#EXT-X-KEY") || line.hasPrefix("#EXT-X-MAP") || line.hasPrefix("#EXT-X-BYTERANGE")
            {
                pendingTags.append(line)
            } else if line.hasPrefix("#EXT-X-ENDLIST") {
                hasEndList = true
            } else if line.hasPrefix("#") {
                // Media-level tags (PLAYLIST-TYPE, MEDIA-SEQUENCE, PROGRAM-DATE-TIME) and other tags.
                globalTags.append(line)
            } else {
                segments.append(
                    M3U8Parser.makeMediaSegment(
                        baseURL: baseURL, uri: line, tags: pendingTags,
                        info: (discontinuity, duration, title)))
                pendingTags = []
                duration = 0
                title = ""
                discontinuity = false
            }
        }
        return M3U8Playlist(
            baseURL: baseURL, isMultiVariant: false, variants: [], segments: segments,
            targetDuration: targetDuration, hasEndList: hasEndList)
    }

    fileprivate static func makeMediaSegment(
        baseURL: String, uri: String, tags: [String], info: (discontinuity: Bool, duration: Double, title: String)
    ) -> M3U8Segment {
        var tags = tags
        let safeTitle = info.title.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: " ")
        tags.insert("#EXTINF:\(formatDuration(info.duration)),\(safeTitle)", at: 0)
        return M3U8Segment(
            uri: uri, absoluteURI: absoluteURL(base: baseURL, uri: uri), duration: info.duration, title: info.title,
            tags: tags, discontinuityBefore: info.discontinuity)
    }

    static func durationValue(_ line: String) -> Double? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        return Double(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
    }

    static func formatDuration(_ value: Double) -> String {
        if value == value.rounded(.down) {
            return String(format: "%.1f", value)
        }
        return String(format: "%.3f", value).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
    }

    /// Extracts the wrapped target URL of a proxy link carrying `?url=<encoded>`.
    ///
    /// Matches CatTV's `if (url.contains("url="))` fast path that bypasses playlist processing.
    public static func extractForwardURL(fromPlaylistURL playlistURL: String) -> String? {
        guard playlistURL.contains("url="),
            let components = URLComponents(string: playlistURL)
        else { return nil }
        for item in components.queryItems ?? [] where item.name.lowercased() == "url" {
            if let value = item.value, !value.isEmpty { return value }
        }
        return nil
    }

    /// Extracts a plain `http(s)://` URL returned as plain text by a parse/redirect endpoint.
    public static func extractForwardURL(fromBody content: String) -> String? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"),
            let first = trimmed.split(separator: "\n").first
        else { return nil }
        let candidate = String(first).trimmingCharacters(in: .whitespaces)
        guard URL(string: candidate)?.host != nil else { return nil }
        return candidate
    }

    /// Serializes a media playlist preserving segment tags and ordering.
    ///
    /// Multi-variant playlists are handled by ``renderMultiVariant(_:)``.
    public static func renderMedia(_ playlist: M3U8Playlist, headerExtras: [String] = []) -> String {
        var out = ["#EXTM3U"]
        out.append(String(format: "#EXT-X-TARGETDURATION:%d", Int(playlist.targetDuration.rounded(.up))))
        out.append(contentsOf: headerExtras)
        for segment in playlist.segments {
            if segment.discontinuityBefore {
                out.append("#EXT-X-DISCONTINUITY")
            }
            out.append(contentsOf: segment.tags.filter { !$0.hasPrefix("#EXTINF") })
            out.append(segment.tags.first(where: { $0.hasPrefix("#EXTINF") }) ?? "#EXTINF:10.0,")
            out.append(segment.uri)
        }
        if playlist.hasEndList {
            out.append("#EXT-X-ENDLIST")
        }
        return out.joined(separator: "\n") + "\n"
    }

    public static func renderMultiVariant(_ playlist: M3U8Playlist) -> String {
        var out = ["#EXTM3U"]
        for variant in playlist.variants {
            var attr = "BANDWIDTH=\(max(variant.bandwidth, 1))"
            if let resolution = variant.resolution { attr += ",RESOLUTION=\(resolution)" }
            if let codecs = variant.codecs { attr += ",CODECS=\"\(codecs)\"" }
            if let name = variant.name { attr += ",NAME=\"\(name)\"" }
            out.append("#EXT-X-STREAM-INF:\(attr)")
            out.append(variant.uri)
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// Rewrites segment URIs, `#EXT-X-KEY` and `#EXT-X-MAP` URIs through `rewrite`, returning a new playlist.
    public static func rewriteURIs(
        in playlist: M3U8Playlist, rewrite: @Sendable (String) -> String
    ) -> M3U8Playlist {
        func rewriteTag(_ tag: String) -> String {
            guard tag.contains("URI=\"") else { return tag }
            var result = tag
            while let range = result.range(of: "URI=\"") {
                let after = result.index(range.lowerBound, offsetBy: 5)
                guard let close = result[after...].firstIndex(of: "\"") else { break }
                let original = String(result[after..<close])
                let mapped = rewrite(absoluteURL(base: playlist.baseURL, uri: original))
                result.replaceSubrange(result.index(after: range.lowerBound)..<result.index(after: close), with: mapped)
            }
            return result
        }

        var copy = playlist
        copy.segments = playlist.segments.map { segment in
            var seg = segment
            seg.uri = rewrite(segment.absoluteURI)
            seg.tags = segment.tags.map(rewriteTag)
            return seg
        }
        copy.variants = playlist.variants.map { variant in
            var item = variant
            item.uri = rewrite(variant.absoluteURI)
            return item
        }
        return copy
    }
}
