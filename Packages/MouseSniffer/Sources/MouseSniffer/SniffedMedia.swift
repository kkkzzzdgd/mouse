import Foundation

/// What a sniffer caught: the media address plus what the request used to fetch it.
public struct SniffedMedia: Sendable, Hashable {
    public var url: String
    /// Content type the request saw or inferred (mpegurl, dash+xml, video/mp4).
    public var contentType: String
    /// Referer the page sent (or its own URL).
    public var referer: String
    /// User agent of the web view.
    public var userAgent: String
    /// Cookie header for the page at the moment of capture, if any.
    public var cookie: String
    /// Request headers captured on the network call that requested `url`.
    public var requestHeaders: [String: String]
    /// Host page that triggered the request.
    public var pageURL: String
    public var capturedAt: Date

    public init(
        url: String,
        contentType: String = "",
        referer: String = "",
        userAgent: String = "",
        cookie: String = "",
        requestHeaders: [String: String] = [:],
        pageURL: String = "",
        capturedAt: Date = Date()
    ) {
        self.url = url
        self.contentType = contentType
        self.referer = referer
        self.userAgent = userAgent
        self.cookie = cookie
        self.requestHeaders = requestHeaders
        self.pageURL = pageURL
        self.capturedAt = capturedAt
    }

    /// Parses the dictionary a page-side hook passes over the `WKScriptMessage` bridge.
    public init?(message: [String: Any]) {
        guard let url = (message["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty,
            url.range(of: #"^https?://"#, options: .regularExpression) != nil
        else { return nil }
        self.url = url
        contentType = (message["contentType"] as? String) ?? ""
        referer = (message["referer"] as? String) ?? ""
        userAgent = (message["ua"] as? String) ?? ""
        cookie = (message["cookie"] as? String) ?? ""
        requestHeaders = (message["headers"] as? [String: String]) ?? [:]
        pageURL = (message["page"] as? String) ?? ""
        capturedAt = Date()
    }

    /// Media types and URLs worth treating as playable candidates.
    public static func looksLikeVideo(url: String, contentType: String = "") -> Bool {
        let type = contentType.lowercased()
        if type.contains("mpegurl") || type.contains("dash+xml") || type.hasPrefix("video/") {
            return !type.contains("text/html")
        }
        let withoutQuery = url.split(separator: "?").first.map(String.init) ?? url
        let lower = withoutQuery.lowercased()
        return [".m3u8", ".mp4", ".mpd", ".mkv", ".flv", ".ts", ".mov"].contains { lower.hasSuffix($0) }
    }
}

/// Decides whether a candidate is one the caller wants.
public protocol SniffMatcher: Sendable {
    func matches(_ candidate: SniffedMedia) -> Bool
}

/// Default matcher: known video extensions or MIME types; ad-host and segment URLs can be filtered out.
public struct VideoSniffMatcher: SniffMatcher {
    public var includeSegments: Bool
    public var blockedHosts: [String]
    /// Extra regex strings (from `Site.rules`) that must match.
    public var requiredPatterns: [String]
    /// Regex strings from `Site.rules` that reject a match.
    public var excludedPatterns: [String]

    public init(
        includeSegments: Bool = false, blockedHosts: [String] = [], requiredPatterns: [String] = [],
        excludedPatterns: [String] = []
    ) {
        self.includeSegments = includeSegments
        self.blockedHosts = blockedHosts
        self.requiredPatterns = requiredPatterns
        self.excludedPatterns = excludedPatterns
    }

    public func matches(_ candidate: SniffedMedia) -> Bool {
        if let host = URL(string: candidate.url)?.host?.lowercased(),
            blockedHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) })
        {
            return false
        }
        for pattern in excludedPatterns where candidate.url.range(of: pattern, options: .regularExpression) != nil {
            return false
        }
        if !requiredPatterns.isEmpty {
            let allMatched = requiredPatterns.allSatisfy {
                candidate.url.range(of: $0, options: .regularExpression) != nil
            }
            if !allMatched { return false }
            return true
        }
        guard SniffedMedia.looksLikeVideo(url: candidate.url, contentType: candidate.contentType) else { return false }
        if !includeSegments {
            let lower = candidate.url.lowercased()
            if lower.range(of: #"/[^/?]*\.ts(\?|$)"#, options: .regularExpression) != nil { return false }
        }
        return true
    }
}
