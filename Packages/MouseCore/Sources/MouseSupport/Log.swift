import Foundation

/// Severity of a log event.
public enum LogLevel: Int, Sendable, Hashable, Comparable, Codable {
    case debug, info, warning, error

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .debug: "debug"
        case .info: "info"
        case .warning: "warning"
        case .error: "error"
        }
    }
}

/// Where an event comes from; the app groups by it when exporting diagnostics.
public enum LogCategory: String, Sendable, Hashable, Codable, CaseIterable {
    case app, config, cms, spider, player, proxy, network, persistence, live
}

/// One structured event, already redacted.
public struct LogEvent: Sendable, Hashable, Codable {
    public var level: LogLevel
    public var category: LogCategory
    public var message: String
    /// Named values; keys are sorted on output so lines are comparable.
    public var fields: [String: String]
    /// Seconds since the Unix epoch, UTC.
    public var timestamp: Double

    public init(
        level: LogLevel, category: LogCategory, message: String, fields: [String: String] = [:], timestamp: Double
    ) {
        self.level = level
        self.category = category
        self.message = message
        self.fields = fields
        self.timestamp = timestamp
    }

    /// One line: `2027-01-01T08:00:00.123Z [warning] cms: message key=value …`.
    public var text: String {
        var line = "\(Self.iso8601(timestamp)) [\(level.label)] \(category.rawValue): \(message)"
        for key in fields.keys.sorted() {
            line += " \(key)=\"\(fields[key] ?? "")\""
        }
        return line
    }

    /// ISO 8601 to the millisecond, computed by hand so every platform formats alike.
    static func iso8601(_ timestamp: Double) -> String {
        let whole = Int(timestamp.rounded(.down))
        let millis = Int(((timestamp - Double(whole)) * 1000).rounded(.down))
        let days = whole / 86_400
        let secondsOfDay = whole % 86_400
        let hour = secondsOfDay / 3_600
        let minute = secondsOfDay % 3_600 / 60
        let second = secondsOfDay % 60
        let date = civil(fromDays: days)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", date.year, date.month, date.day, hour, minute, second, millis
        )
    }

    /// A Gregorian calendar date.
    private struct CivilDate {
        var year: Int
        var month: Int
        var day: Int
    }

    /// Days since 1970-01-01 to a Gregorian date (Howard Hinnant's algorithm).
    private static func civil(fromDays days: Int) -> CivilDate {
        let dayNumber = days + 719_468
        let era = (dayNumber >= 0 ? dayNumber : dayNumber - 146_096) / 146_097
        let dayOfEra = dayNumber - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        return CivilDate(year: yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month: month, day: day)
    }
}

/// Receives events; the app installs one that bridges to the system log.
public protocol LogSink: Sendable {
    func write(_ event: LogEvent)
}

/// Keeps the last events in memory so the user can export them from the diagnostics screen.
public final class MemoryLogSink: LogSink, @unchecked Sendable {
    private let lock = NSLock()
    private var events: [LogEvent] = []
    public let capacity: Int

    public init(capacity: Int = 2_000) {
        self.capacity = max(capacity, 1)
    }

    public func write(_ event: LogEvent) {
        lock.lock()
        defer { lock.unlock() }
        events.append(event)
        if events.count > capacity { events.removeFirst(events.count - capacity) }
    }

    /// The kept events, oldest first.
    public var kept: [LogEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        events.removeAll()
    }
}

/// The process-wide logger.
///
/// Everything goes through here so one place decides what is kept and what is redacted before a
/// line can reach the console, a file or the system log. Secrets are masked with
/// ``SecretRedactor`` at the door; callers never have to remember to.
public enum Log {
    private typealias Fields = [String: String]

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var sink: LogSink?
        var minimumLevel: LogLevel = .debug
        var redactor = SecretRedactor()
        var clock: @Sendable () -> Double = { Date().timeIntervalSince1970 }
    }

    private static let state = State()

    /// Installs the sink; `nil` silences logging.
    ///
    /// Events below `minimumLevel` are dropped.
    public static func install(
        sink: LogSink?, minimumLevel: LogLevel = .debug, redactor: SecretRedactor = SecretRedactor()
    ) {
        state.lock.lock()
        defer { state.lock.unlock() }
        state.sink = sink
        state.minimumLevel = minimumLevel
        state.redactor = redactor
    }

    /// Replaces the clock, for tests.
    static func setClock(_ clock: @escaping @Sendable () -> Double) {
        state.lock.lock()
        defer { state.lock.unlock() }
        state.clock = clock
    }

    public static func debug(_ category: LogCategory, _ message: String, _ fields: [String: String] = [:]) {
        emit(.debug, category, message, fields)
    }

    public static func info(_ category: LogCategory, _ message: String, _ fields: [String: String] = [:]) {
        emit(.info, category, message, fields)
    }

    public static func warning(_ category: LogCategory, _ message: String, _ fields: [String: String] = [:]) {
        emit(.warning, category, message, fields)
    }

    public static func error(_ category: LogCategory, _ message: String, _ fields: [String: String] = [:]) {
        emit(.error, category, message, fields)
    }

    private static func emit(_ level: LogLevel, _ category: LogCategory, _ message: String, _ fields: Fields) {
        state.lock.lock()
        guard let sink = state.sink, level >= state.minimumLevel else {
            state.lock.unlock()
            return
        }
        let redactor = state.redactor
        let now = state.clock()
        state.lock.unlock()
        sink.write(
            LogEvent(
                level: level, category: category, message: redactor.redact(message),
                fields: fields.mapValues(redactor.redact), timestamp: now))
    }
}
