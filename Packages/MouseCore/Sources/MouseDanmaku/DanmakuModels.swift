import Foundation

public enum DanmakuMode: Sendable, Hashable, Codable {
    case scroll, top, bottom, advanced

    public static func from(raw: String) -> DanmakuMode {
        switch Int(raw) ?? 1 {
        case 1, 2, 3: return .scroll
        case 4: return .bottom
        case 5: return .top
        default: return .advanced
        }
    }
}

public struct DanmakuItem: Sendable, Hashable {
    public var time: TimeInterval
    public var text: String
    public var mode: DanmakuMode
    /// 24-bit RGB (`0x000000`...`0xFFFFFF`).
    public var color: Int

    public init(time: TimeInterval, text: String, mode: DanmakuMode = .scroll, color: Int = 0xFFFFFF) {
        self.time = time
        self.text = text
        self.mode = mode
        self.color = color
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.time < rhs.time
    }
}

extension DanmakuItem: Comparable {}

public struct DanmakuTrack: Sendable, Hashable {
    public let items: [DanmakuItem]

    public init(items: [DanmakuItem]) {
        self.items = items.sorted()
    }

    public var isEmpty: Bool { items.isEmpty }

    public func lowerBound(_ time: TimeInterval) -> Int {
        var low = 0
        var high = items.count
        while low < high {
            let mid = (low + high) / 2
            if items[mid].time < time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}

/// Parses danmaku colors in all forms found in the wild:
/// decimal int, `#RGB` / `#RRGGBB` / `#AARRGGBB` / `0x...`, signed/unsigned 32-bit ARGB, and `rgb(...)`.
private func colorFromInt64(_ value: Int64, zeroAsNull: Bool) -> Int? {
    if value == 0 { return zeroAsNull ? nil : 0 }
    if value > 0, value <= 0xFF_FFFF { return Int(value) }
    let unsigned = UInt64(bitPattern: value) & 0xFFFF_FFFF
    if value < 0 {
        guard value >= Int64(Int32.min) else { return nil }
        let alpha = (unsigned >> 24) & 0xFF
        if alpha == 0 && zeroAsNull { return nil }
        let rgb = unsigned & 0xFF_FFFF
        return (rgb == 0 && zeroAsNull) ? nil : Int(rgb)
    }
    guard value <= 0xFFFF_FFFF else { return nil }
    let alpha = (unsigned >> 24) & 0xFF
    if alpha == 0 && zeroAsNull { return nil }
    let rgb = unsigned & 0xFF_FFFF
    return (rgb == 0 && zeroAsNull) ? nil : Int(rgb)
}

public func parseDanmakuColor(_ raw: String?, zeroAsNull: Bool = true) -> Int? {
    guard let raw else { return nil }
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.count <= 48 else { return nil }

    func fromInt(_ value: Int64) -> Int? {
        colorFromInt64(value, zeroAsNull: zeroAsNull)
    }

    if let number = Int64(text) { return fromInt(number) }

    if text.hasPrefix("#") {
        let hex = String(text.dropFirst())
        if hex.count == 3, let red = Int(hex.prefix(1), radix: 16),
            let green = Int(hex.dropFirst(1).prefix(1), radix: 16), let blue = Int(hex.suffix(1), radix: 16)
        {
            // CSS-style #f00 expands each nibble (`f` -> `ff` = 15*17 = 255).
            return fromInt(Int64(((red * 17) << 16) | ((green * 17) << 8) | (blue * 17)))
        }
        if hex.count == 6 || hex.count == 8, let hexValue = Int64(hex, radix: 16) {
            return fromInt(hexValue)
        }
        return nil
    }

    if text.lowercased().hasPrefix("0x") {
        let hex = String(text.dropFirst(2))
        guard !hex.isEmpty, hex.count <= 8, let hexValue = Int64(hex, radix: 16) else { return nil }
        return fromInt(hexValue)
    }

    let lower = text.lowercased()
    if lower.hasPrefix("rgb") {
        guard let open = text.firstIndex(of: "("), let close = text.firstIndex(of: ")"), open < close else {
            return nil
        }
        let parts = text[text.index(after: open)..<close].components(separatedBy: ",").compactMap {
            Int($0.trimmingCharacters(in: .whitespaces))
        }
        guard parts.count >= 3 else { return nil }
        let red = min(255, max(0, parts[0]))
        let green = min(255, max(0, parts[1]))
        let blue = min(255, max(0, parts[2]))
        return fromInt(Int64((red << 16) | (green << 8) | blue))
    }

    if let hex = Int64(text, radix: 16), text.contains(where: { $0.isLetter }) {
        return fromInt(hex)
    }
    return nil
}

public enum DanmakuParser {
    private static func cleanText(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter {
            $0.value != 0x200B && $0.value != 0x200C && $0.value != 0x200D && $0.value != 0xFEFF
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func makeItem(param: String, body: String) -> DanmakuItem? {
        let text = cleanText(body)
        guard !text.isEmpty else { return nil }
        let fields = param.components(separatedBy: ",")
        guard fields.count >= 3, let seconds = Double(fields[0]), seconds.isFinite, seconds >= 0 else { return nil }
        let mode = DanmakuMode.from(raw: fields[1])
        // 8-field dandanplay format puts font size in index 2 and color in index 3.
        let colorIndex = fields.count >= 8 ? 3 : 2
        let color = parseDanmakuColor(fields[colorIndex]) ?? 0xFF_FFFF
        return DanmakuItem(time: seconds, text: text, mode: mode, color: color)
    }

    /// Parses JSON (`{"comments":[{"p":...,"m":...}]}` or a bare array) or Bilibili XML (`<d p="...">...</d>`).
    public static func parseResponse(body: String, strict: Bool = false) throws -> DanmakuTrack {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<") {
            if strict, !trimmed.contains("<d ") { throw DanmakuParseError.invalidPayload }
            return parseXML(trimmed)
        }
        guard let data = trimmed.data(using: .utf8),
            let root = try? JSONSerialization.jsonObject(with: data)
        else { throw DanmakuParseError.invalidPayload }

        if let dict = root as? [String: Any] {
            if strict, (dict["success"] as? Bool) == false {
                throw DanmakuParseError.serviceFailure
            }
            if let code = (dict["errorCode"] as? NSNumber)?.intValue, strict, code != 0 {
                throw DanmakuParseError.serviceFailure
            }
            guard let list = dict["comments"] as? [[String: Any]] else {
                if strict { throw DanmakuParseError.invalidPayload }
                return DanmakuTrack(items: [])
            }
            return DanmakuTrack(items: parseDictionaries(list))
        }
        if let list = root as? [[String: Any]] {
            return DanmakuTrack(items: parseDictionaries(list))
        }
        throw DanmakuParseError.invalidPayload
    }

    private static func parseDictionaries(_ list: [[String: Any]]) -> [DanmakuItem] {
        list.compactMap { entry in
            let param: String? = (entry["p"] as? String) ?? (entry["p"] as? NSNumber)?.stringValue
            let body: String? = (entry["m"] as? String) ?? (entry["m"] as? NSNumber)?.stringValue
            guard let param, let body else { return nil }
            return makeItem(param: param, body: body)
        }
    }

    public static func parseXML(_ xml: String) -> DanmakuTrack {
        var items: [DanmakuItem] = []
        let nsXml = xml as NSString
        let pattern = #"<d\b[^>]*\bp=(?:"([^"]*)"|'([^']*)')[^>]*>([\s\S]*?)</d>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return DanmakuTrack(items: [])
        }
        for match in regex.matches(in: xml, range: NSRange(location: 0, length: nsXml.length)) {
            let param =
                match.range(at: 1).location != NSNotFound
                ? nsXml.substring(with: match.range(at: 1)) : nsXml.substring(with: match.range(at: 2))
            let rawM = nsXml.substring(with: match.range(at: 3))
            if let item = makeItem(param: param, body: decodeEntities(rawM)) {
                items.append(item)
            }
        }
        return DanmakuTrack(items: items)
    }

    static func decodeEntities(_ text: String) -> String {
        var out = text
        for (entity, replacement) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")] {
            out = out.replacingOccurrences(of: entity, with: replacement)
        }
        // Numeric character references
        while let openRange = out.range(of: "&#"), let closeRange = out[openRange.upperBound...].range(of: ";") {
            let token = String(out[openRange.upperBound..<closeRange.lowerBound])
            var code: UInt32?
            if token.lowercased().hasPrefix("x") {
                code = UInt32(token.dropFirst(), radix: 16)
            } else {
                code = UInt32(token)
            }
            let scalar = code.flatMap { Unicode.Scalar($0) } ?? Unicode.Scalar(0xFFFD)!
            out.replaceSubrange(out.index(before: openRange.lowerBound)..<closeRange.upperBound, with: String(scalar))
            if out.count > 50_000 { break }
        }
        return out
    }

    public enum DanmakuParseError: Error {
        case invalidPayload
        case serviceFailure
    }
}
