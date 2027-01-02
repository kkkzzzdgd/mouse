import Foundation
import MouseModels

/// How an episode's `vod_play_url` entry should be turned into a playable stream.
public enum ParseTargetKind: Sendable, Hashable {
    /// Play the URL directly (HLS / MP4 / MKV / magnet).
    case direct
    /// Inline `json:<url>` from spider output: call that parse endpoint immediately.
    case inlineJSON(endpoint: String)
    /// `parse:<name>` from spider output: pick a parse config by name.
    case namedParse(name: String)
    /// Use the subscription's default parse config when `useParse` (or flags) says so, else direct/sniff.
    case configurationDefault
}

public struct ParseTarget: Sendable, Hashable {
    public var kind: ParseTargetKind
    public var rawPlayURL: String

    public init(kind: ParseTargetKind, rawPlayURL: String) {
        self.kind = kind
        self.rawPlayURL = rawPlayURL
    }
}

/// Decides which parse path applies to a `PlayResult` from a site (port of CatTV `initParse` + `jsonParse`).
public enum ParseTargetPlanner {
    public static func plan(playResult: PlayResult, useParse: Bool) -> ParseTarget {
        let url = playResult.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if useParse {
            return ParseTarget(kind: .configurationDefault, rawPlayURL: url)
        }
        if url.lowercased().hasPrefix("json:") {
            let endpoint = String(url.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            return ParseTarget(kind: .inlineJSON(endpoint: endpoint), rawPlayURL: url)
        }
        if url.lowercased().hasPrefix("parse:") {
            let name = String(url.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            return ParseTarget(kind: .namedParse(name: name), rawPlayURL: url)
        }
        return ParseTarget(kind: .direct, rawPlayURL: url)
    }

    /// Parses a parse endpoint's JSON response (CatTV `jsonParse` semantics).
    ///
    /// - Accepts `{url, parse, header, user-agent, referer}` or a nested `{data: {...}}` wrapper.
    /// - `//host/...` becomes `http://host/...`.
    /// - `video://<url>` strips the prefix and sets `parse = true`.
    /// - Merges `header` dictionaries (outer first, `data.header` overrides) and `user-agent` / `referer` fields.
    /// - Returns `nil` for non-HTTP(S)/`data:application` results.
    public static func parseJSONResponse(_ body: String) -> PlayResult? {
        guard let root = LenientJSON.optional(body)?.objectValue else { return nil }
        let inner: [String: JSONValue]
        if let dataObject = root["data"]?.objectValue {
            inner = dataObject
        } else {
            inner = root
        }

        var url = (inner["url"]?.stringValue ?? root["url"]?.stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if url.hasPrefix("//") { url = "http:\(url)" }

        var needsParse = false
        if url.lowercased().hasPrefix("video://") {
            url = String(url.dropFirst(8))
            needsParse = true
        }

        guard url.lowercased().hasPrefix("http") || url.lowercased().hasPrefix("data:application") else {
            return nil
        }

        let rootParse = root["parse"]?.intValue ?? (root["parse"]?.stringValue.flatMap(Int.init) ?? 0)
        let innerParse = inner["parse"]?.intValue ?? (inner["parse"]?.stringValue.flatMap(Int.init) ?? rootParse)
        if innerParse == 1 { needsParse = true }

        func parseHeaders(from object: [String: JSONValue]?) -> HTTPHeaders {
            HTTPHeaders(
                sanitizing: (object ?? [:]).compactMap { key, value in
                    value.stringValue.map { (HTTPHeaders.Name(key), $0) }
                })
        }
        var headers = parseHeaders(from: root["header"]?.objectValue)
        let dataHeaders = parseHeaders(from: inner["header"]?.objectValue)
        for name in dataHeaders.names {
            if let value = dataHeaders[name] { headers.set(value, for: name) }
        }
        if let userAgent = inner["user-agent"]?.stringValue ?? root["user-agent"]?.stringValue,
            !userAgent.trimmingCharacters(in: .whitespaces).isEmpty
        {
            headers.set(userAgent, for: "User-Agent")
        }
        if let referer = inner["referer"]?.stringValue ?? root["referer"]?.stringValue,
            !referer.trimmingCharacters(in: .whitespaces).isEmpty
        {
            headers.set(referer, for: "Referer")
        }

        return PlayResult(url: url, header: headers, parse: needsParse)
    }

    /// User-facing explanation for a play URL resolution failure (xiugou-tv `playResolveFailureText`).
    public static func failureMessage(reason: String?, isTimeout: Bool = false, allLinesFailed: Bool = false)
        -> String
    {
        let trimmed = (reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return allLinesFailed ? "所有线路都无法播放：\(trimmed)" : trimmed
        }
        if isTimeout {
            return allLinesFailed ? "所有线路解析超时，请稍后重试" : "解析播放地址超时，请稍后重试或换一条线路"
        }
        return allLinesFailed ? "所有备用线路均不可用，请稍后重试" : "播放解析失败，请检查站源或解析配置"
    }
}
