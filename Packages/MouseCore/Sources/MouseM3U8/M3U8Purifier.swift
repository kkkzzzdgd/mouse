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
        guard let playlist = M3U8Parser.parse(baseURL: baseURL, content: cleanInput), !playlist.isMaster,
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

        var remove = cueRemoved.union(ruleRemoved).union(structural.indices)
        if total > 0, Double(remove.count) > Double(total) * rules.maxRemovalRatio, remove.count > 3 {
            // If CUE or explicit rules alone look sane, keep only those; otherwise bail out entirely.
            let explicit = cueRemoved.union(ruleRemoved)
            if explicit.count <= total / 2 {
                remove = explicit
            } else {
                return M3U8PurifyResult(
                    content: cleanInput, removedCount: 0, originalSegmentCount: total,
                    reasons: ["疑似误删 \(remove.count)/\(total)，已回退原始清单"],
                    fellBackToOriginal: true)
            }
        }

        let kept = segments.enumerated().filter { !remove.contains($0.offset) }.map(\.element)
        guard !kept.isEmpty, kept.count == total || playlist.hasEndList || !cleanInput.contains("#EXT-X-PLAYLIST-TYPE")
        else {
            return M3U8PurifyResult(
                content: cleanInput, removedCount: 0, originalSegmentCount: total,
                reasons: ["净化后清单不可播，已回退"], fellBackToOriginal: true)
        }

        // Preserve non-segment header tags (MEDIA-SEQUENCE, PLAYLIST-TYPE, INDEPENDENT-SEGMENTS, etc.).
        var headerExtras: [String] = []
        for raw in cleanInput.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("#") else { continue }
            if line == "#EXTM3U" || line.hasPrefix("#EXT-X-TARGETDURATION") || line == "#EXT-X-ENDLIST" { continue }
            if line.hasPrefix("#EXTINF") || line == "#EXT-X-DISCONTINUITY" || line.hasPrefix("#EXT-X-CUE") { continue }
            if line.hasPrefix("#EXT-X-KEY") || line.hasPrefix("#EXT-X-MAP") || line.hasPrefix("#EXT-X-BYTERANGE") {
                continue
            }
            if line.hasPrefix("#EXT-X-STREAM-INF") || line.hasPrefix("#EXT-X-I-FRAME") { continue }
            if !headerExtras.contains(line) { headerExtras.append(line) }
        }

        let keptText = M3U8Parser.renderMedia(
            M3U8Playlist(
                baseURL: playlist.baseURL, isMaster: false, variants: [], segments: kept,
                targetDuration: playlist.targetDuration, hasEndList: playlist.hasEndList),
            headerExtras: headerExtras)

        // Re-parse guard: output must remain a valid playlist with the expected segment count.
        guard let reparsed = M3U8Parser.parse(baseURL: baseURL, content: keptText),
            reparsed.segments.count == kept.count, !kept.isEmpty
        else {
            return M3U8PurifyResult(
                content: cleanInput, removedCount: 0, originalSegmentCount: total,
                reasons: ["净化结果校验失败，已回退"], fellBackToOriginal: true)
        }

        return M3U8PurifyResult(
            content: keptText, removedCount: total - kept.count, originalSegmentCount: total,
            reasons: reasons, fellBackToOriginal: false)
    }

    // MARK: - CUE markers

    private func cueMarkedIndices(in text: String, segments: [M3U8Segment]) -> [Int] {
        // Walk raw lines; count segment URIs to map CUE ranges onto segment indices.
        var index = -1
        var cueStart: Int? = nil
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
                        let r = NSRange(single.startIndex..<single.endIndex, in: single)
                        if regexes.contains(where: { $0.firstMatch(in: single, range: r) != nil }) {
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
        var uriCounts: [String: Int] = [:]
        for seg in segments { uriCounts[seg.absoluteURI, default: 0] += 1 }
        let totalDuration = segments.reduce(0) { $0 + $1.duration }

        // Host occurrences (for ad-domain detection).
        func host(_ seg: M3U8Segment) -> String {
            URL(string: seg.absoluteURI)?.host?.lowercased() ?? ""
        }
        func isAdHost(_ h: String) -> Bool {
            rules.adDomainKeywords.contains { h.contains($0) }
        }

        // Precompute repeated whole-block fingerprints (same URIs and durations appearing ≥2 times).
        var fingerprintBlocks: [String: [[M3U8Segment]]] = [:]
        for block in blocks where block.count <= 30 {
            let fp = block.map { "\($0.absoluteURI)|\($0.duration)" }.joined(separator: ";")
            fingerprintBlocks[fp, default: []].append(block)
        }

        for i in 1..<(blocks.count - 1) {
            let before = blocks[i - 1]
            let block = blocks[i]
            let after = blocks[i + 1]
            let duration = block.reduce(0.0) { $0 + $1.duration }
            guard !block.isEmpty, before.count >= 2, after.count >= 2,
                duration <= 90, duration * 5 <= totalDuration
            else { continue }

            let leftRun = runs[i - 1]
            let middleRun = runs[i]
            let rightRun = runs[i + 1]
            let resumes =
                leftRun != nil && rightRun != nil && leftRun?.prefix == rightRun?.prefix
                && (leftRun!.last + 1) == rightRun!.first
            let pathAd = block.allSatisfy { Self.matchesAdPath($0.absoluteURI) }
            let urls = block.map(\.absoluteURI)
            let unique = Set(urls).count == urls.count
            let neverInMain = !urls.contains { uri in
                before.contains { $0.absoluteURI == uri } || after.contains { $0.absoluteURI == uri }
            }
            let middleIndependent = middleRun != nil && middleRun?.prefix != leftRun?.prefix

            var indices: [Int] = []
            for item in block {
                if let idx = segments.firstIndex(of: item) { indices.append(idx) }
            }

            if resumes, !block.contains(where: { uriCounts[$0.absoluteURI, default: 0] > 1 }), pathAd, unique {
                remove.formUnion(indices)
                reasons.insert("结构判定：不连续边界闭合且分片路径含广告标识 (\(block.count) 段)")
                continue
            }

            let adHostOnly =
                !host(block[0]).isEmpty && block.allSatisfy { isAdHost(host($0)) }
                && !before.contains { isAdHost(host($0)) } && !after.contains { isAdHost(host($0)) }
            if resumes, adHostOnly, unique, neverInMain {
                remove.formUnion(indices)
                reasons.insert("闭合插段匹配广告域名 (\(block.count) 段)")
                continue
            }

            if middleIndependent, pathAd, unique, resumes {
                remove.formUnion(indices)
                reasons.insert("插段独立起号且全部命中广告路径 (\(block.count) 段)")
                continue
            }

            // Repeated identical ad break inserted multiple times (series may differ slightly).
            let fp = block.map { "\($0.absoluteURI)|\($0.duration)" }.joined(separator: ";")
            if let group = fingerprintBlocks[fp], group.count >= 2, pathAd || adHostOnly, unique {
                remove.formUnion(indices)
                reasons.insert("重复插段切除 (\(block.count) 段 × \(group.count))")
            }
        }
        return (remove, reasons.sorted().joined(separator: "；"))
    }
}
