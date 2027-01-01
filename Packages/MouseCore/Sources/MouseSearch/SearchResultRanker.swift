import Foundation
import MouseModels

/// Relevance bucket of a title against a query.
public enum SearchMatchTier: Int, Sendable, Hashable, Comparable, CaseIterable {
    /// Title equals the query after folding and removing separators.
    case exact = 0
    /// Equals once leading/trailing `[4K]`/`【1080P】` style labels are stripped.
    case decorated = 1
    /// Starts with the query.
    case prefix = 2
    /// Contains the query anywhere in the folded title.
    case contains = 3
    /// Everything else (matches found in actor/remark metadata or loose matching).
    case other = 4

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Pure title-relevance ordering shared by incremental batches and merged results.
///
/// Semantics follow xiugou-tv's `search_result_ranking.dart` (the behaviour spec):
/// full-width digits/letters are folded to ASCII, case is ignored, decorative punctuation and
/// whitespace are stripped for comparison, and only *known* quality/year bracket labels at the
/// very edges are optional (`[1080P]星球大战` matches `星球大战`, but `星球大战(新希望)` does not).
public struct SearchResultRanker: Sendable {
    private let query: String

    public init(query: String) {
        self.query = Self.titleKey(Self.fold(query.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    public var isQueryEmpty: Bool { query.isEmpty }

    public func tier(for item: VodItem) -> SearchMatchTier {
        tier(forTitle: item.name)
    }

    public func tier(forTitle name: String) -> SearchMatchTier {
        guard !query.isEmpty else { return .other }
        let title = Self.fold(name)
        let full = Self.titleKey(title)
        if full == query { return .exact }

        let stripped = Self.withoutEdgeLabels(title)
        let clean = stripped == title ? full : Self.titleKey(stripped)
        if clean == query { return .decorated }
        if full.hasPrefix(query) || clean.hasPrefix(query) { return .prefix }
        if full.contains(query) { return .contains }
        return .other
    }

    /// Stable ordering: by tier, keeping the original order within each tier.
    public func order(_ items: [VodItem]) -> [VodItem] {
        guard !query.isEmpty, items.count >= 2 else { return items }
        var buckets = [[VodItem]](repeating: [], count: SearchMatchTier.allCases.count)
        for item in items {
            buckets[tier(for: item).rawValue].append(item)
        }
        return buckets.flatMap { $0 }
    }

    /// Identity used for cross-batch deduplication.
    public static func itemKey(_ item: VodItem) -> String {
        "\(item.siteKey?.rawValue ?? "")_\(item.id)_\(item.name)"
    }

    static func fold(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(text.unicodeScalars.count)
        for rune in text.unicodeScalars {
            switch rune.value {
            case 0x3000: scalars.append(" ")
            case 0xFF01...0xFF5E: scalars.append(Unicode.Scalar(rune.value - 0xFEE0) ?? rune)
            default: scalars.append(rune)
            }
        }
        return String(scalars).lowercased()
    }

    static func titleKey(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !separators.contains($0) }))
    }

    private static let separators: Set<Unicode.Scalar> = {
        let chars = " \t\n\r\u{00A0}\u{200B}\u{FEFF}·•・:：.,，。!！?？…'\"“”‘’《》〈〉「」『』()[]【】_\\-–—"
        return Set(chars.unicodeScalars)
    }()

    private static func isLabelInner(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if ["4k", "8k", "2160p", "1080p", "720p", "hdr10+", "hdr10", "hdr", "uhd", "超清", "高清", "蓝光", "臻彩", "杜比视界"]
            .contains(lower)
        {
            return true
        }
        if let year = Int(lower.filter(\.isNumber)), lower.filter(\.isNumber).count == 4,
            year >= 1800, year <= 2099
        {
            let rest = lower.replacingOccurrences(of: "年", with: "").replacingOccurrences(of: " ", with: "")
            if Int(rest) == year { return true }
        }
        // Space/slash-separated combinations such as "4K HDR" or "1080p 蓝光".
        let parts = lower.split { $0 == " " || $0 == "/" || $0 == "\t" }.map(String.init)
        if parts.count > 1 {
            return parts.allSatisfy { isLabelInner($0) }
        }
        return false
    }

    static func withoutEdgeLabels(_ title: String) -> String {
        var value = Substring(title.trimmingCharacters(in: .whitespacesAndNewlines))
        while true {
            var changed = false
            if value.first == "[" || value.first == "(" || value.first == "【" {
                let close: Character = value.first == "[" ? "]" : (value.first == "(" ? ")" : "】")
                if let end = value.firstIndex(of: close) {
                    let inner = String(value[value.index(after: value.startIndex)..<end])
                    if isLabelInner(inner) {
                        let tail = value[value.index(after: end)...]
                        value = Substring(tail.drop(while: { $0.isWhitespace }))
                        changed = true
                    }
                }
            }
            if let last = value.last, last == "]" || last == ")" || last == "】" {
                let open: Character = last == "]" ? "[" : (last == ")" ? "(" : "【")
                if let start = value.lastIndex(of: open), start < value.index(before: value.endIndex) {
                    let inner = String(value[value.index(after: start)..<value.index(before: value.endIndex)])
                    if isLabelInner(inner) {
                        let head = Array(value[..<start].reversed().drop(while: { $0.isWhitespace }).reversed())
                        value = Substring(String(head))
                        changed = true
                    }
                }
            }
            if !changed { return String(value) }
        }
    }
}
