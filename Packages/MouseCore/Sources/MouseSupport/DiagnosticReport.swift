import Foundation

/// A `LogSink` that forwards events to a closure, for bridging into the OS log or a file writer
/// without making `MouseSupport` depend on any platform framework.
public struct ClosureLogSink: LogSink {
    private let handler: @Sendable (LogEvent) -> Void

    public init(_ handler: @escaping @Sendable (LogEvent) -> Void) {
        self.handler = handler
    }

    public func write(_ event: LogEvent) {
        handler(event)
    }
}

/// Fans every event out to several sinks.
///
/// Example: memory ring buffer plus a system log bridge.
public struct FanoutLogSink: LogSink {
    private let sinks: [any LogSink]

    public init(_ sinks: [any LogSink]) {
        self.sinks = sinks
    }

    public func write(_ event: LogEvent) {
        for sink in sinks {
            sink.write(event)
        }
    }
}

/// Everything exported when the user taps “导出诊断日志” in Settings.
///
/// Pure value type and platform-agnostic: the caller supplies the device/OS strings (collected by
/// the app layer from `UIDevice`/`ProcessInfo`) and the log buffer. Every string is passed through
/// ``SecretRedactor`` a second time on render — even if something bypassed `Log` — and output is
/// bounded by ``maxBytes`` by dropping the oldest log lines first, then non-essential fields.
public struct DiagnosticReport: Sendable {
    public var build: AppBuildInfo
    /// Device and OS facts.
    ///
    /// Examples: `osVersion`, `deviceModel`, `locale`.
    public var system: [String: String]
    /// User-supplied context.
    ///
    /// Examples: active subscription URL (redacted) or runtime mode flags.
    public var context: [String: String]
    /// Oldest first.
    public var events: [LogEvent]
    public var maxBytes: Int
    public var redactor: SecretRedactor

    /// Minimum budget floor: header metadata and truncation notices always fit.
    static let minimumBudget = 4_096

    public init(
        build: AppBuildInfo,
        system: [String: String] = [:],
        context: [String: String] = [:],
        events: [LogEvent] = [],
        maxBytes: Int = 512 * 1024,
        redactor: SecretRedactor = .default
    ) {
        self.build = build
        self.system = system
        self.context = context
        self.events = events
        self.maxBytes = max(Self.minimumBudget, maxBytes)
        self.redactor = redactor
    }

    private func clean(_ value: String) -> String {
        redactor.redact(value)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func cleanEvent(_ event: LogEvent) -> LogEvent {
        LogEvent(
            level: event.level, category: event.category, message: clean(event.message),
            fields: event.fields.mapValues(clean), timestamp: event.timestamp)
    }

    private func line(_ event: LogEvent) -> String {
        var result =
            "\(LogEvent.iso8601(event.timestamp)) [\(event.level.label)] \(event.category.rawValue): \(clean(event.message))"
        for key in event.fields.keys.sorted() {
            result += " \(clean(key))=\"\(clean(event.fields[key] ?? ""))\""
        }
        return result
    }

    private func headerLines() -> [String] {
        var lines = [
            "# Mouse Diagnostics",
            "version=\(clean(build.version)) build=\(clean(build.build)) commit=\(clean(build.commit)) buildID=\(clean(build.buildID)) isDebug=\(build.isDebug)",
        ]
        for key in system.keys.sorted() {
            lines.append("\(clean(key))=\(clean(system[key] ?? ""))")
        }
        if !context.isEmpty { lines.append("--- context ---") }
        for key in context.keys.sorted() {
            lines.append("\(clean(key))=\(clean(context[key] ?? ""))")
        }
        return lines
    }

    private func notice(omitted: Int) -> String {
        omitted > 0 ? "# Notice: \(omitted) oldest log lines omitted to fit \(maxBytes)-byte budget\n\n" : ""
    }

    /// Human-readable bundle, safe to paste into an issue.
    public func renderText() -> String {
        let header = headerLines().joined(separator: "\n") + "\n\n# Logs\n"
        let logs = events.map(line)
        // Prefix sums of byte sizes so total cost of any suffix `logs[start...]` is O(1).
        var suffixBytes = [Int](repeating: 0, count: logs.count + 1)
        for index in stride(from: logs.count - 1, through: 0, by: -1) {
            suffixBytes[index] = suffixBytes[index + 1] + logs[index].utf8.count + 1
        }

        func fits(_ start: Int) -> Bool {
            let size = header.utf8.count + notice(omitted: start).utf8.count + suffixBytes[start]
            return size <= maxBytes
        }

        var low = 0
        var high = logs.count
        while low < high {
            let mid = (low + high) / 2
            if fits(mid) {
                high = mid
            } else {
                low = mid + 1
            }
        }

        let kept = logs[low...]
        if kept.isEmpty {
            let base = notice(omitted: logs.count) + header
            if base.utf8.count <= maxBytes { return base }
            // Metadata alone exceeds budget (only possible with huge `system` fields): hard-cap by bytes.
            return String(decoding: Array(base.utf8.prefix(maxBytes)), as: UTF8.self)
        }
        return notice(omitted: low) + header + kept.joined(separator: "\n") + "\n"
    }

    private struct Payload: Codable {
        var formatVersion: Int
        var build: AppBuildInfo
        var system: [String: String]
        var context: [String: String]
        var events: [LogEvent]
        var omittedLogLines: Int
    }

    private func payload(events: [LogEvent], omitted: Int, context: [String: String], system: [String: String])
        -> Payload
    {
        Payload(
            formatVersion: 1, build: build, system: system, context: context,
            events: events.map(cleanEvent), omittedLogLines: omitted)
    }

    private func encoded(_ payload: Payload, encoder: JSONEncoder) throws -> Data {
        try encoder.encode(payload)
    }

    /// Structured JSON (sorted keys, stable order); shrinks events, then context, then system facts.
    public func renderJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        var context = context.mapValues { redactor.redact($0) }
        var system = system.mapValues { redactor.redact($0) }
        let cleanEvents = events.map { cleanEvent($0) }
        // Encoded size is monotonically non-increasing in `start`; binary search the first fitting suffix.
        var low = 0
        var high = cleanEvents.count
        while low < high {
            let mid = (low + high) / 2
            let data = try encoded(
                payload(events: Array(cleanEvents[mid...]), omitted: mid, context: context, system: system),
                encoder: encoder)
            if data.count <= maxBytes {
                high = mid
            } else {
                low = mid + 1
            }
        }
        let candidate = try encoded(
            payload(
                events: Array(cleanEvents[low...]), omitted: low, context: context, system: system),
            encoder: encoder)
        if candidate.count <= maxBytes { return candidate }

        while !context.isEmpty {
            context.removeValue(forKey: context.keys.sorted()[0])
            let data = try encoded(
                payload(events: [], omitted: cleanEvents.count, context: context, system: system),
                encoder: encoder)
            if data.count <= maxBytes { return data }
        }

        while !system.isEmpty {
            system.removeValue(forKey: system.keys.sorted()[0])
            let data = try encoded(
                payload(events: [], omitted: cleanEvents.count, context: context, system: system),
                encoder: encoder)
            if data.count <= maxBytes { return data }
        }
        return try encoded(payload(events: [], omitted: cleanEvents.count, context: [:], system: [:]), encoder: encoder)
    }
}
