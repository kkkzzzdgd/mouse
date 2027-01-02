import Foundation

/// Rules that decide which segments of an HLS media playlist are inserted ads.
public struct M3U8PurifyRules: Sendable {
    /// Per-host custom regex rules from the subscription's `rules[].hosts` / `exclude` lists.
    public var hostRules: [String: [String]]
    /// Ad domain keywords, matched against segment hosts.
    ///
    /// For example: `doubleclick`, `googlesyndication`, `moatads`.
    public var adDomainKeywords: [String]
    /// Maximum share of segments that may be removed by structure/pattern heuristics before
    /// deciding the match is suspicious and falling back to the untouched playlist.
    public var maxRemovalRatio: Double

    public init(
        hostRules: [String: [String]] = [:],
        adDomainKeywords: [String] = [
            "adservice", "adserver", "adsystem", "doubleclick", "googlesyndication",
            "advertising", "2mdn.net", "moatads", "scorecardresearch", "quantserve",
        ],
        maxRemovalRatio: Double = 0.5
    ) {
        self.hostRules = hostRules
        self.adDomainKeywords = adDomainKeywords
        self.maxRemovalRatio = maxRemovalRatio
    }

    public static let `default` = M3U8PurifyRules()
}

public struct M3U8PurifyResult: Sendable {
    public var content: String
    public var removedCount: Int
    public var originalSegmentCount: Int
    public var reasons: [String]
    public var fellBackToOriginal: Bool
}

/// HLS ad segment purifier combining CatTV's rule-based cleaning (`M3u8.kt`) with
/// xiugou-tv's structural closed-break detection (`hls_ad_analysis.dart`).
///
/// Safety first: never removes content if the input is not a valid media playlist, if the
/// purifier would remove more than ``M3U8PurifyRules/maxRemovalRatio`` of segments, or if the
/// result would contain zero segments.
public struct M3U8Purifier: Sendable {
    public var rules: M3U8PurifyRules

    public init(rules: M3U8PurifyRules = .default) {
        self.rules = rules
    }

    public func purify(baseURL: String, content: String) -> M3U8PurifyResult {
        var cleanInput = content
        if cleanInput.hasPrefix("\u{FEFF}") { cleanInput.removeFirst() }
        guard let playlist = M3U8Parser.parse(baseURL: baseURL, content: cleanInput), !playlist.isMultiVariant,
            !playlist.segments.isEmpty
        else {
            return M3U8PurifyResult(
                content: cleanInput, removedCount: 0, originalSegmentCount: 0, reasons: [],
                fellBackToOriginal: false)
        }

        let segments = playlist.segments
        let total = segments.count
        var reasons: [String] = []

        // 1. CUE-OUT .. CUE-IN marker ranges (explicit ad-break signalling).
        let cueRemoved = Set(cueMarkedIndices(in: cleanInput, segments: segments))
        if !cueRemoved.isEmpty {
            reasons.append("CUE-OUT/CUE-IN 标记区间 (\(cueRemoved.count) 段)")
        }

        // 2. Subscription regex rules (matching lines inside the discontinuity block).
        let ruleRemoved = Set(ruleMatchedIndices(baseURL: baseURL, segments: segments, total: total))
        if !ruleRemoved.isEmpty {
            reasons.append("自定义规则命中 (\(ruleRemoved.count) 段)")
        }

        // 3. Structural closed-break analysis on discontinuity-separated blocks.
        let structural = structuralAdIndices(segments: segments, baseURL: baseURL, total: total)
        if !structural.indices.isEmpty {
            reasons.append(structural.reason)
        }

        let remove = safeRemovalSet(
            candidate: cueRemoved.union(ruleRemoved).union(structural.indices),
            explicit: cueRemoved.union(ruleRemoved), total: total)
        guard let remove else {
            return fallbackResult(cleanInput: cleanInput, total: total, reason: "疑似误删，已回退原始清单")
        }
        let kept = segments.enumerated().filter { !remove.contains($0.offset) }.map(\.element)
        guard !kept.isEmpty else {
            return fallbackResult(cleanInput: cleanInput, total: total, reason: "净化后清单为空，已回退")
        }

        let headerExtras = headerTagLines(from: cleanInput)
        let keptText = M3U8Parser.renderMedia(
            M3U8Playlist(
                baseURL: playlist.baseURL, isMultiVariant: false, variants: [], segments: kept,
                targetDuration: playlist.targetDuration, hasEndList: playlist.hasEndList),
            headerExtras: headerExtras)

        // Re-parse guard: output must remain a valid playlist with the expected segment count.
        guard let reparsed = M3U8Parser.parse(baseURL: baseURL, content: keptText),
            reparsed.segments.count == kept.count, !kept.isEmpty
        else {
            return fallbackResult(cleanInput: cleanInput, total: total, reason: "净化结果校验失败，已回退")
        }

        return M3U8PurifyResult(
            content: keptText, removedCount: total - kept.count, originalSegmentCount: total,
            reasons: reasons, fellBackToOriginal: false)
    }

    private func safeRemovalSet(candidate: Set<Int>, explicit: Set<Int>, total: Int) -> Set<Int>? {
        guard total > 0, Double(candidate.count) > Double(total) * rules.maxRemovalRatio, candidate.count > 3 else {
            return candidate
        }
        return explicit.count <= total / 2 ? explicit : nil
    }

    private func fallbackResult(cleanInput: String, total: Int, reason: String) -> M3U8PurifyResult {
        M3U8PurifyResult(
            content: cleanInput, removedCount: 0, originalSegmentCount: total, reasons: [reason],
            fellBackToOriginal: true)
    }

    private func headerTagLines(from text: String) -> [String] {
        let prefixes = [
            "#EXTM3U", "#EXT-X-TARGETDURATION", "#EXT-X-ENDLIST", "#EXTINF", "#EXT-X-DISCONTINUITY",
            "#EXT-X-CUE", "#EXT-X-KEY", "#EXT-X-MAP", "#EXT-X-BYTERANGE", "#EXT-X-STREAM-INF", "#EXT-X-I-FRAME",
        ]
        var extras: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("#"), !prefixes.contains(where: { line.hasPrefix($0) }) else { continue }
            if !extras.contains(line) { extras.append(line) }
        }
        return extras
    }

    // MARK: - CUE markers

    private func cueMarkedIndices(in text: String, segments: [M3U8Segment]) -> [Int] {
        // Walk raw lines; count segment URIs to map CUE ranges onto segment indices.
        var index = -1
        var cueStart: Int?
        var result: Set<Int> = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXT-X-CUE-OUT") || line.hasPrefix("#EXT-OATCLS-SCTE35") {
                // `index` is the last segment already emitted; the ad break starts at `index + 1`.
                if cueStart == nil { cueStart = index + 1 }
            } else if line.hasPrefix("#EXT-X-CUE-IN") {
                if let start = cueStart {
                    let upper = index
                    if start <= upper { for idx in start...upper { result.insert(idx) } }
                }
                cueStart = nil
            } else if !line.hasPrefix("#"), !line.isEmpty {
                index += 1
            }
        }
        return Array(result)
    }

    // MARK: - Rule matching

    private func ruleMatchedIndices(baseURL: String, segments: [M3U8Segment], total: Int) -> [Int] {
        var patterns: [String] = []
        for (host, list) in rules.hostRules where baseURL.contains(host) {
            patterns.append(contentsOf: list)
        }
        guard !patterns.isEmpty else { return [] }
        let regexes = patterns.compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
        guard !regexes.isEmpty else { return [] }

        // Group segments into discontinuity-delimited runs and test each run's serialized tags + URI.
        let blocks = discontiguityBlocks(segments)
        var remove: Set<Int> = []
        for block in blocks {
            let blockText = block.map { $0.tags.joined(separator: "\n") + "\n" + $0.uri }.joined(
                separator: "\n#EXT-X-DISCONTINUITY\n")
            let fullRange = NSRange(blockText.startIndex..<blockText.endIndex, in: blockText)
            if regexes.contains(where: { $0.firstMatch(in: blockText, range: fullRange) != nil }) {
                // Rule matched the block: if the block is a small minority (<15% of the playlist),
                // drop just that block; else drop only the directly matching segments.
                if block.count * 20 < total, total >= 40 {
                    for seg in block {
                        if let idx = segments.firstIndex(of: seg) { remove.insert(idx) }
                    }
                } else {
                    for seg in block {
                        let single = seg.tags.joined(separator: "\n") + "\n" + seg.uri
                        let singleRange = NSRange(single.startIndex..<single.endIndex, in: single)
                        if regexes.contains(where: { $0.firstMatch(in: single, range: singleRange) != nil }) {
                            if let idx = segments.firstIndex(of: seg) { remove.insert(idx) }
                        }
                    }
                }
            }
        }
        return Array(remove)
    }

    // MARK: - Structural detection (discontinuity blocks)

    private func discontiguityBlocks(_ segments: [M3U8Segment]) -> [[M3U8Segment]] {
        var blocks: [[M3U8Segment]] = [[]]
        for segment in segments {
            if segment.discontinuityBefore, !blocks[blocks.count - 1].isEmpty {
                blocks.append([])
            }
            blocks[blocks.count - 1].append(segment)
        }
        return blocks.filter { !$0.isEmpty }
    }

    private struct SeriesRun {
        let prefix: String
        let first: Int
        let last: Int
    }

    /// Extracts numbered filename run (`..._123.ts` -> (`..._`, 123)) for continuity comparison.
    private func numberedRun(_ block: [M3U8Segment]) -> SeriesRun? {
        guard let firstSeg = block.first, let lastSeg = block.last else { return nil }
        func split(_ uri: String) -> (String, Int)? {
            guard let slash = uri.lastIndex(of: "/") else { return nil }
            let file = uri[uri.index(after: slash)...]
            let stem = file.split(separator: "?").first.map(String.init) ?? String(file)
            guard let dot = stem.lastIndex(of: ".") else { return nil }
            let name = stem[..<dot]
            var digits = ""
            var idx = name.endIndex
            while idx > name.startIndex {
                let prev = name.index(before: idx)
                if name[prev].isNumber {
                    digits.insert(name[prev], at: digits.startIndex)
                    idx = prev
                } else {
                    break
                }
            }
            guard !digits.isEmpty, let value = Int(digits) else { return nil }
            let prefix = String(name[..<idx])
            return ("\(uri[..<uri.index(after: slash)])\(prefix)", value)
        }
        guard let left = split(firstSeg.uri), let right = split(lastSeg.uri), left.0 == right.0 else { return nil }
        return SeriesRun(prefix: left.0, first: left.1, last: right.1)
    }

    private static func matchesAdPath(_ uriString: String) -> Bool {
        guard let url = URL(string: uriString) else { return false }
        let path = url.path.lowercased()
        let tokens = path.components(separatedBy: CharacterSet(charactersIn: "/_.-"))
        let keywords: Set<String> = [
            "ad", "ads", "advert", "adverts", "advertisement", "commercial", "preroll", "prerolls",
            "midroll", "postroll", "adbreak", "sponsor", "sponsored", "promo", "promos",
            "interstitial", "bumper", "vast", "scte", "spot",
        ]
        return !Set(tokens).isDisjoint(with: keywords)
            || path.range(of: #"(^|[/_.-])pre[-_]?roll|[/_.-]mid[-_]?roll"#, options: .regularExpression) != nil
    }

    private func structuralAdIndices(
        segments: [M3U8Segment], baseURL: String, total: Int
    ) -> (indices: Set<Int>, reason: String) {
        let blocks = discontiguityBlocks(segments)
        guard blocks.count >= 3, total >= 15 else { return ([], "") }
        let runs = blocks.map(numberedRun)
        var remove: Set<Int> = []
        var reasons: Set<String> = []
        let uriCounts = segments.reduce(into: [String: Int]()) { $0[$1.absoluteURI, default: 0] += 1 }
        let totalDuration = segments.reduce(0) { $0 + $1.duration }
        var fingerprints: [String: Int] = [:]
        for block in blocks where block.count <= 30 {
            fingerprints[blockFingerprint(block), default: 0] += 1
        }

        for index in 1..<(blocks.count - 1) {
            let hit = evaluateBreak(
                blocks[index], neighbors: (blocks[index - 1], blocks[index + 1]),
                runs: RunTriple(left: runs[index - 1], middle: runs[index], right: runs[index + 1]),
                context: BreakContext(
                    all: segments, uriCounts: uriCounts, totalDuration: totalDuration, repeats: fingerprints))
            guard !hit.indices.isEmpty else { continue }
            remove.formUnion(hit.indices)
            reasons.insert(hit.reason)
        }
        return (remove, reasons.sorted().joined(separator: "；"))
    }

    private func blockFingerprint(_ block: [M3U8Segment]) -> String {
        block.map { "\($0.absoluteURI)|\($0.duration)" }.joined(separator: ";")
    }

    private struct BreakContext {
        let all: [M3U8Segment]
        let uriCounts: [String: Int]
        let totalDuration: Double
        let repeats: [String: Int]
    }

    private struct RunTriple {
        let left: SeriesRun?
        let middle: SeriesRun?
        let right: SeriesRun?
    }

    private func evaluateBreak(
        _ block: [M3U8Segment], neighbors: (before: [M3U8Segment], after: [M3U8Segment]),
        runs: RunTriple,
        context: BreakContext
    ) -> (indices: Set<Int>, reason: String) {
        let before = neighbors.before
        let after = neighbors.after
        let duration = block.reduce(0.0) { $0 + $1.duration }
        guard !block.isEmpty, before.count >= 2, after.count >= 2,
            duration <= 90, duration * 5 <= context.totalDuration
        else { return ([], "") }

        let resumes =
            runs.left != nil && runs.right != nil && runs.left?.prefix == runs.right?.prefix
            && (runs.left!.last + 1) == runs.right!.first
        let pathAd = block.allSatisfy { Self.matchesAdPath($0.absoluteURI) }
        let urls = block.map(\.absoluteURI)
        let unique = Set(urls).count == urls.count
        let neverInMain = !urls.contains { uri in
            before.contains { $0.absoluteURI == uri } || after.contains { $0.absoluteURI == uri }
        }
        let middleIndependent = runs.middle != nil && runs.middle?.prefix != runs.left?.prefix
        let indices = Set(block.compactMap { item in context.all.firstIndex(of: item) })

        func hostOf(_ seg: M3U8Segment) -> String {
            URL(string: seg.absoluteURI)?.host?.lowercased() ?? ""
        }
        func isAdHost(_ hostName: String) -> Bool {
            rules.adDomainKeywords.contains { hostName.contains($0) }
        }

        if resumes, !block.contains(where: { context.uriCounts[$0.absoluteURI, default: 0] > 1 }), pathAd, unique {
            return (indices, "结构判定：不连续边界闭合且分片路径含广告标识 (\(block.count) 段)")
        }
        let adHostOnly =
            !hostOf(block[0]).isEmpty && block.allSatisfy { isAdHost(hostOf($0)) }
            && !before.contains { isAdHost(hostOf($0)) } && !after.contains { isAdHost(hostOf($0)) }
        if resumes, adHostOnly, unique, neverInMain {
            return (indices, "闭合插段匹配广告域名 (\(block.count) 段)")
        }
        if middleIndependent, pathAd, unique, resumes {
            return (indices, "插段独立起号且全部命中广告路径 (\(block.count) 段)")
        }
        if let groupCount = context.repeats[blockFingerprint(block)], groupCount >= 2, pathAd || adHostOnly, unique {
            return (indices, "重复插段切除 (\(block.count) 段 × \(groupCount))")
        }
        return ([], "")
    }
}
