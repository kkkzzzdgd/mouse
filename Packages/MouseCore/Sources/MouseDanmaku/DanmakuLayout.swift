import Foundation

public struct PlacedDanmaku: Sendable, Hashable {
    public var item: DanmakuItem
    /// Lane index from 0 (top-down for scroll/top, bottom-up for bottom).
    public var lane: Int
    public var width: Double

    public init(item: DanmakuItem, lane: Int, width: Double) {
        self.item = item
        self.lane = lane
        self.width = width
    }
}

public struct DanmakuLayoutConfig: Sendable {
    public var width: Double
    public var height: Double
    public var lineHeight: Double
    public var areaFraction: Double
    public var maxLines: Int
    public var scrollDuration: TimeInterval
    public var fixedDuration: TimeInterval
    public var maxPerSecond: Int
    public var gap: Double

    public init(
        width: Double, height: Double, lineHeight: Double = 30, areaFraction: Double = 0.75,
        maxLines: Int = 0, scrollDuration: TimeInterval = 8.0, fixedDuration: TimeInterval = 4.0,
        maxPerSecond: Int = 12, gap: Double = 24
    ) {
        self.width = width
        self.height = height
        self.lineHeight = lineHeight
        self.areaFraction = areaFraction
        self.maxLines = maxLines
        self.scrollDuration = scrollDuration
        self.fixedDuration = fixedDuration
        self.maxPerSecond = maxPerSecond
        self.gap = gap
    }

    public var lanes: Int {
        if maxLines > 0 {
            return max(1, min(maxLines, Int((height / lineHeight).rounded(.down))))
        }
        return max(1, Int((height * areaFraction / lineHeight).rounded(.down)))
    }

    public func speedFor(textWidth: Double) -> Double {
        (width + textWidth) / max(0.1, scrollDuration)
    }
}

/// Incremental, non-overlapping danmaku layout engine (port of xiugou-tv `danmaku_layout.dart`).
///
/// Pure logic, independent of any drawing framework; callers supply a `measure` closure returning
/// text width in points and draw ``advance(_:)``'s results (position from ``positionX(_:at:)`` and lane).
public final class DanmakuLayout {
    public private(set) var track: DanmakuTrack
    public var config: DanmakuLayoutConfig
    public var measure: @Sendable (DanmakuItem) -> Double
    public var filter: (@Sendable (DanmakuItem) -> Bool)?

    private var cursor = 0
    private var lastTime: TimeInterval = -1
    private var active: [PlacedDanmaku] = []
    private var scrollTail: [PlacedDanmaku?]
    private var topUntil: [TimeInterval]
    private var bottomUntil: [TimeInterval]
    private var bucketSecond = -1
    private var bucketCount = 0

    public init(
        track: DanmakuTrack, config: DanmakuLayoutConfig,
        measure: @escaping @Sendable (DanmakuItem) -> Double,
        filter: (@Sendable (DanmakuItem) -> Bool)? = nil
    ) {
        self.track = track
        self.config = config
        self.measure = measure
        self.filter = filter
        self.scrollTail = [PlacedDanmaku?](repeating: nil, count: config.lanes)
        self.topUntil = [TimeInterval](repeating: -1, count: config.lanes)
        self.bottomUntil = [TimeInterval](repeating: -1, count: config.lanes)
    }

    public func reset(config next: DanmakuLayoutConfig, at time: TimeInterval) {
        config = next
        scrollTail = [PlacedDanmaku?](repeating: nil, count: next.lanes)
        topUntil = [TimeInterval](repeating: -1, count: next.lanes)
        bottomUntil = [TimeInterval](repeating: -1, count: next.lanes)
        seek(time)
    }

    public func seek(_ time: TimeInterval) {
        active.removeAll()
        scrollTail = [PlacedDanmaku?](repeating: nil, count: config.lanes)
        topUntil = [TimeInterval](repeating: -1, count: config.lanes)
        bottomUntil = [TimeInterval](repeating: -1, count: config.lanes)
        bucketSecond = -1
        bucketCount = 0
        cursor = track.lowerBound(time)
        lastTime = time
    }

    private func scrolls(_ item: DanmakuItem) -> Bool {
        item.mode == .scroll || item.mode == .advanced
    }

    private func visible(_ placed: PlacedDanmaku, at time: TimeInterval) -> Bool {
        let age = time - placed.item.time
        if scrolls(placed.item) {
            return age <= (config.width + placed.width) / config.speedFor(textWidth: placed.width)
        }
        return age <= config.fixedDuration
    }

    public func positionX(_ placed: PlacedDanmaku, at time: TimeInterval) -> Double {
        config.width - (time - placed.item.time) * config.speedFor(textWidth: placed.width)
    }

    public func laneY(_ placed: PlacedDanmaku) -> Double {
        if placed.item.mode == .bottom {
            return config.height - Double(placed.lane + 1) * config.lineHeight
        }
        return Double(placed.lane) * config.lineHeight
    }

    /// Advances to playback time `time` (seconds) and returns visible danmaku.
    @discardableResult
    public func advance(_ time: TimeInterval) -> [PlacedDanmaku] {
        if lastTime < 0 || time < lastTime - 0.05 || time - lastTime > 1.5 {
            seek(time)
        }
        lastTime = time

        while cursor < track.items.count && track.items[cursor].time <= time {
            place(track.items[cursor])
            cursor += 1
        }
        active.removeAll { !visible($0, at: time) }
        return active
    }

    private func place(_ item: DanmakuItem) {
        if let filter, !filter(item) { return }
        let second = Int(item.time.rounded(.down))
        if second != bucketSecond {
            bucketSecond = second
            bucketCount = 0
        }
        if bucketCount >= config.maxPerSecond { return }

        if scrolls(item) {
            let width = measure(item)
            guard let lane = scrollLane(item: item, width: width) else { return }
            let placed = PlacedDanmaku(item: item, lane: lane, width: width)
            scrollTail[lane] = placed
            active.append(placed)
        } else {
            let until: [TimeInterval] = item.mode == .top ? topUntil : bottomUntil
            guard let lane = fixedLane(until: until, at: item.time) else { return }
            if item.mode == .top {
                topUntil[lane] = item.time + config.fixedDuration
            } else {
                bottomUntil[lane] = item.time + config.fixedDuration
            }
            active.append(PlacedDanmaku(item: item, lane: lane, width: measure(item)))
        }
        bucketCount += 1
    }

    private func fixedLane(until: [TimeInterval], at time: TimeInterval) -> Int? {
        for lane in 0..<min(until.count, config.lanes) where until[lane] <= time {
            return lane
        }
        return nil
    }

    private func scrollLane(item: DanmakuItem, width: Double) -> Int? {
        let time = item.time
        for lane in 0..<min(scrollTail.count, config.lanes) {
            guard let prev = scrollTail[lane] else { return lane }
            let prevRight = positionX(prev, at: time) + prev.width
            // Previous tail must be fully on-screen with a gap before the next head enters.
            if prevRight + config.gap > config.width { continue }
            // Faster new comments must not catch up with the tail before it exits.
            let speedPrev = config.speedFor(textWidth: prev.width)
            let speedNew = config.speedFor(textWidth: width)
            if speedNew > speedPrev {
                let prevRemaining = (positionX(prev, at: time) + prev.width) / speedPrev
                let newHeadAtExit = config.width - speedNew * prevRemaining
                if newHeadAtExit < config.gap { continue }
            }
            return lane
        }
        return nil
    }
}
