import Foundation

public enum SubtitleParser {
    /// Detects format from content or file extension and parses cues.
    public static func parse(data: Data, fileName: String? = nil) -> SubtitleTrack {
        let text = decodeText(data)
        return parse(text: text, fileName: fileName)
    }

    public static func parse(text: String, fileName: String? = nil) -> SubtitleTrack {
        var clean = text
        if clean.hasPrefix("\u{FEFF}") { clean.removeFirst() }
        let format = detectFormat(text: clean, fileName: fileName)
        switch format {
        case .srt: return SubtitleTrack(format: .srt, cues: parseSRT(clean))
        case .webvtt: return SubtitleTrack(format: .webvtt, cues: parseVTT(clean))
        case .ass:
            let ass = parseASS(clean)
            return SubtitleTrack(format: .ass, cues: ass.cues, playRes: ass.playRes)
        case .ttml: return SubtitleTrack(format: .ttml, cues: parseTTML(clean))
        case .unknown: return SubtitleTrack(format: .unknown, cues: parseSRT(clean))
        }
    }

    public static func detectFormat(text: String, fileName: String?) -> SubtitleFormat {
        let head = text.prefix(600).trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("WEBVTT") { return .webvtt }
        if head.contains("[Script Info]") || head.contains("[Events]") || head.contains("Dialogue:") {
            return .ass
        }
        if head.hasPrefix("<?xml") || head.lowercased().contains("<tt") || head.contains("<p ") {
            return .ttml
        }
        if let ext = fileName?.lowercased().split(separator: ".").last.map(String.init) {
            switch ext {
            case "srt": return .srt
            case "vtt": return .webvtt
            case "ass", "ssa": return .ass
            case "ttml", "xml", "dfxp": return .ttml
            default: break
            }
        }
        return .srt
    }

    /// UTF-8 (with or without BOM), UTF-16 LE/BE (via BOM), or lossy UTF-8 fallback (GBK subtitles
    /// are pre-converted by the network layer in practice).
    public static func decodeText(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]), let str = String(data: data, encoding: .utf16LittleEndian) {
            return str
        }
        if data.starts(with: [0xFE, 0xFF]), let str = String(data: data, encoding: .utf16BigEndian) {
            return str
        }
        if let str = String(data: data, encoding: .utf8) { return str }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Time helpers

    /// Parses SRT (`00:01:02,500`) or VTT (`00:01:02.500` / `01:02.500`) timestamps into seconds.
    public static func parseTimestamp(_ raw: String) -> TimeInterval? {
        var token = raw.trimmingCharacters(in: .whitespaces)
        // SRT trailing position tags after timestamp: "00:00:01,000 --> 00:00:02,000 X1:..." handled by caller.
        if let space = token.firstIndex(of: " ") {
            token = String(token[..<space])
        }
        token = token.replacingOccurrences(of: ",", with: ".")
        let parts = token.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts.count <= 3 else { return nil }
        let numbers = parts.compactMap(Double.init)
        guard numbers.count == parts.count, numbers.allSatisfy({ $0 >= 0 }) else { return nil }
        if numbers.count == 3 {
            return numbers[0] * 3600 + numbers[1] * 60 + numbers[2]
        }
        return numbers[0] * 60 + numbers[1]
    }

    /// ASS timestamps `H:MM:SS.cc` (centiseconds).
    public static func parseASSTimestamp(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2])
        else { return nil }
        return h * 3600 + m * 60 + s
    }

    static func stripTags(_ raw: String) -> String {
        var text = raw
        // HTML-style tags <i>, <font color="...">, etc.
        if let regex = try? NSRegularExpression(pattern: #"<[^>]+>"#) {
            text = regex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: "")
        }
        // ASS override blocks {\an8} and inline {\i1}.
        if let regex = try? NSRegularExpression(pattern: #"\{[^}]*\}"#) {
            text = regex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: "")
        }
        return
            text
            .replacingOccurrences(of: #"\\N"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\\n"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\\h"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - SRT

    static func parseSRT(_ text: String) -> [SubtitleCue] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []
        var autoID = 0
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            guard !lines.isEmpty else { continue }
            guard let arrowIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timeParts = lines[arrowIndex].components(separatedBy: "-->")
            guard timeParts.count >= 2,
                let start = parseTimestamp(timeParts[0]), let end = parseTimestamp(timeParts[1]), end > start
            else { continue }
            let bodyLines = lines.dropFirst(arrowIndex + 1)
            let cleaned = bodyLines.map(stripTags).filter { !$0.isEmpty }.joined(separator: "\n")
            guard !cleaned.isEmpty else { continue }
            autoID += 1
            let label = arrowIndex > 0 ? lines[0] : "\(autoID)"
            cues.append(SubtitleCue(id: label, start: start, end: end, text: cleaned))
        }
        return cues.sorted { $0.start < $1.start }
    }

    // MARK: - WebVTT

    static func parseVTT(_ text: String) -> [SubtitleCue] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []
        for block in blocks {
            var lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let first = lines.first, !first.hasPrefix("WEBVTT"), !first.hasPrefix("NOTE"),
                !first.hasPrefix("STYLE"),
                !first.hasPrefix("REGION")
            else { continue }
            var id = "\(cues.count + 1)"
            if !first.contains("-->") {
                id = first.trimmingCharacters(in: .whitespaces)
                lines.removeFirst()
            }
            guard let timingLine = lines.first(where: { $0.contains("-->") }) else { continue }
            let parts = timingLine.components(separatedBy: "-->")
            guard parts.count == 2, let start = parseTimestamp(parts[0]) else { continue }
            let rightPart = parts[1].trimmingCharacters(in: .whitespaces)
            let tokens = rightPart.split(separator: " ").map(String.init)
            guard let end = tokens.first.flatMap(parseTimestamp), end > start else { continue }
            let settings = Array(tokens.dropFirst())

            var alignment: Int? = nil
            var xPercent: Double? = nil
            var yPercent: Double? = nil
            for setting in settings {
                let kv = setting.split(separator: ":", maxSplits: 1).map(String.init)
                guard kv.count == 2 else { continue }
                switch kv[0] {
                case "align":
                    alignment = mapVTTAlign(kv[1])
                case "line":
                    let numStr = kv[1].replacingOccurrences(of: "%", with: "")
                    if let v = Double(numStr) {
                        if kv[1].hasSuffix("%") { yPercent = v }
                    }
                case "position":
                    xPercent = Double(kv[1].replacingOccurrences(of: "%", with: ""))
                default:
                    break
                }
            }
            let textLines = lines.dropFirst().map(stripTags).filter { !$0.isEmpty }
            let body = textLines.joined(separator: "\n")
            guard !body.isEmpty else { continue }
            cues.append(
                SubtitleCue(
                    id: id, start: start, end: end, text: body,
                    position: SubtitlePosition(alignment: alignment, xPercent: xPercent, yPercent: yPercent)))
        }
        return cues.sorted { $0.start < $1.start }
    }

    private static func mapVTTAlign(_ value: String) -> Int? {
        // Default bottom-center = 2. Map left/center/right within default vertical band.
        switch value {
        case "start", "left": return 1
        case "middle", "center": return 2
        case "end", "right": return 3
        default: return nil
        }
    }

    // MARK: - ASS

    static func parseASS(_ text: String) -> (cues: [SubtitleCue], playRes: (Double, Double)?) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var formatFields: [String] = []
        var width = 0.0
        var height = 0.0
        var cues: [SubtitleCue] = []

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("PlayResX:") {
                width = Double(line.dropFirst(9).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("PlayResY:") {
                height = Double(line.dropFirst(9).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("Format:") {
                formatFields = line.dropFirst(7).components(separatedBy: ",").map {
                    $0.trimmingCharacters(in: .whitespaces).lowercased()
                }
            } else if line.hasPrefix("Dialogue:") {
                let payload = String(line.dropFirst(9)).trimmingCharacters(in: .whitespaces)
                // Split into N comma-separated fields where N = formatFields.count (Text is last, may contain commas).
                let count = max(formatFields.count, 10)
                let fields = splitASSFields(payload, count: count)
                guard fields.count >= 3 else { continue }
                func field(_ name: String, default fallback: Int) -> String {
                    if let idx = formatFields.firstIndex(of: name), idx < fields.count { return fields[idx] }
                    return fields.count > fallback ? fields[fallback] : ""
                }
                guard let start = parseASSTimestamp(field("start", default: 1)),
                    let end = parseASSTimestamp(field("end", default: 2)), end > start
                else { continue }
                let rawText = field("text", default: 9)
                var position = SubtitlePosition()
                if let override = rawText.range(of: #"\\an(\d)"#, options: .regularExpression) {
                    let digits = String(rawText[override]).dropFirst(3)
                    if let value = Int(digits), (1...9).contains(value) { position.alignment = value }
                }
                if let posRange = rawText.range(of: #"\\pos\(([\d.]+),([\d.]+)\)"#, options: .regularExpression) {
                    let inside = rawText[posRange].dropFirst(5).dropLast()
                    let xy = inside.split(separator: ",").compactMap { Double($0) }
                    if xy.count == 2, width > 0, height > 0 {
                        position.xPercent = xy[0] / width * 100
                        position.yPercent = xy[1] / height * 100
                    }
                }
                let text = stripTags(rawText)
                if !text.isEmpty {
                    cues.append(
                        SubtitleCue(
                            id: "\(cues.count + 1)", start: start, end: end, text: text, position: position))
                }
            }
        }
        return (cues.sorted { $0.start < $1.start }, width > 0 && height > 0 ? (width, height) : nil)
    }

    private static func splitASSFields(_ text: String, count: Int) -> [String] {
        var fields: [String] = []
        var current = ""
        var remaining = text[...]
        var parts = 1
        while let comma = remaining.firstIndex(of: ","), parts < count {
            current = String(remaining[..<comma]).trimmingCharacters(in: .whitespaces)
            fields.append(current)
            remaining = remaining[remaining.index(after: comma)...]
            parts += 1
        }
        fields.append(remaining.trimmingCharacters(in: .whitespaces))
        return fields
    }

    // MARK: - TTML (simplified tag scanner: works cross-platform without XMLParser quirks on libxml)

    static func parseTTML(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        let nsText = text as NSString
        guard let regex = try? NSRegularExpression(pattern: #"<p\b([^>]*)>([\s\S]*?)</p>"#, options: [.caseInsensitive])
        else { return [] }
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        for match in matches {
            let attrsRaw = nsText.substring(with: match.range(at: 1))
            let innerRaw = nsText.substring(with: match.range(at: 2))
            let attrs = xmlAttributes(attrsRaw)
            let startRaw = attrs["begin"] ?? "0"
            let endRaw = attrs["end"] ?? ""
            let start = parseTTMLTime(startRaw) ?? 0
            guard let end = parseTTMLTime(endRaw), end > start else { continue }
            let cleaned = stripTags(
                innerRaw.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression))
            if !cleaned.isEmpty {
                cues.append(
                    SubtitleCue(id: attrs["xml:id"] ?? "\(cues.count + 1)", start: start, end: end, text: cleaned))
            }
        }
        return cues.sorted { $0.start < $1.start }
    }

    private static func xmlAttributes(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        guard let regex = try? NSRegularExpression(pattern: #"([\w:-]+)\s*=\s*["']([^"']*)["']"#) else { return result }
        let ns = raw as NSString
        for match in regex.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            result[ns.substring(with: match.range(at: 1))] = ns.substring(with: match.range(at: 2))
        }
        return result
    }

    private static func parseTTMLTime(_ raw: String) -> TimeInterval? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if let s = value.range(of: #"^(\d+(?:\.\d+)?)s$"#, options: .regularExpression) {
            return Double(value[s].dropLast())
        }
        if value.hasSuffix("ms") { return Double(value.dropLast(2)).map { $0 / 1000 } }
        if let frames = Double(value.replacingOccurrences(of: "f", with: "")), value.hasSuffix("f") {
            return frames / 25.0
        }
        return parseTimestamp(value)
    }
}
