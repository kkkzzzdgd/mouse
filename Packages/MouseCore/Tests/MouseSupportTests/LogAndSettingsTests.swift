import Foundation
@testable import MouseModels
@testable import MouseSupport
import Testing

@Suite("Logging")
struct LogTests {
    private final class CollectingSink: LogSink, @unchecked Sendable {
        private let lock = NSLock()
        private var events: [LogEvent] = []
        func write(_ event: LogEvent) {
            lock.lock()
            defer { lock.unlock() }
            events.append(event)
        }
        var all: [LogEvent] {
            lock.lock()
            defer { lock.unlock() }
            return events
        }
    }

    @Test("Events are redacted, filtered by level and formatted on one line")
    func redactionAndFiltering() {
        let sink = CollectingSink()
        Log.setClock { 1_792_310_400 }
        Log.install(sink: sink, minimumLevel: .info)
        Log.debug(.cms, "dropped")
        Log.info(.cms, "category loaded", ["site": "a", "count": "12"])
        Log.warning(
            .network, "request failed Cookie: sid=abc; https://x.example.test/a?token=secret123&b=1",
            ["url": "https://x.example.test/?key=hush"])
        Log.install(sink: nil)

        #expect(sink.all.count == 2)
        #expect(sink.all[0].text == "2026-10-18T08:00:00.000Z [info] cms: category loaded count=\"12\" site=\"a\"")
        let warning = sink.all[1]
        #expect(warning.level == .warning && warning.category == .network)
        #expect(
            !warning.message.contains("abc") && !warning.message.contains("secret123"), "secrets in messages are masked"
        )
        #expect(warning.fields["url"] == "https://x.example.test/?key=‹redacted›")
    }

    @Test("ISO 8601 formatting across months, years and leap days")
    func timestamps() {
        #expect(LogEvent.iso8601(0) == "1970-01-01T00:00:00.000Z")
        #expect(LogEvent.iso8601(951_782_400) == "2000-02-29T00:00:00.000Z", "leap day")
        #expect(LogEvent.iso8601(1_735_689_599.5) == "2024-12-31T23:59:59.500Z", "year boundary")
        #expect(LogEvent.iso8601(1_767_225_600) == "2026-01-01T00:00:00.000Z")
    }

    @Test("Memory sink keeps only the last events")
    func memorySink() {
        let sink = MemoryLogSink(capacity: 3)
        for index in 0..<5 {
            sink.write(LogEvent(level: .debug, category: .app, message: "\(index)", timestamp: 0))
        }
        #expect(sink.kept.map(\.message) == ["2", "3", "4"])
        sink.removeAll()
        #expect(sink.kept.isEmpty)
    }
}

@Suite("Settings")
struct SettingsStoreTests {
    private struct Preferences: Codable, Equatable {
        var theme = "system"
        var autoPlay = false
        var maxSearchSites: Int?
    }

    private func store(_ json: String, in storage: MemorySettingsStorage) {
        storage.set(Data(json.utf8), for: "prefs")
    }

    @Test("Round-trip, removal and missing values")
    func roundTrip() {
        let storage = MemorySettingsStorage()
        let setting = Setting<Preferences>(key: "prefs")
        #expect(setting.read(from: storage) == nil)
        var prefs = Preferences(theme: "dark", autoPlay: true, maxSearchSites: 8)
        setting.write(prefs, to: storage)
        #expect(setting.load(from: storage) == .current(prefs))
        prefs.autoPlay = false
        setting.write(prefs, to: storage)
        #expect(setting.read(from: storage) == prefs)
        setting.remove(from: storage)
        #expect(setting.load(from: storage) == .missing && storage.count == 0)
    }

    @Test("Older versions are migrated on read and written back")
    func migrations() {
        let storage = MemorySettingsStorage()
        // A version-1 value an older build may have left behind: just a theme.
        store(#"{"formatVersion":1,"value":{"theme":"light"}}"#, in: storage)
        let setting = Setting<Preferences>(
            key: "prefs", version: 3,
            migrations: [
                SettingsMigration(fromVersion: 2) { json in json["maxSearchSites"] = .int(20) },
                SettingsMigration(fromVersion: 1) { json in json["autoPlay"] = .bool(true) },
            ])
        let expected = Preferences(theme: "light", autoPlay: true, maxSearchSites: 20)
        #expect(setting.load(from: storage) == .migrated(expected, from: 1))
        #expect(setting.load(from: storage) == .current(expected), "written back at the new version")
    }

    @Test("Damaged and unreadable values are reported, not overwritten")
    func damaged() {
        let storage = MemorySettingsStorage()
        let setting = Setting<Preferences>(key: "prefs", version: 2)
        storage.set(Data("not json".utf8), for: "prefs")
        #expect(setting.load(from: storage) == .damaged)

        let newer = #"{"formatVersion":5,"value":{"theme":"x"}}"#
        store(newer, in: storage)
        #expect(setting.load(from: storage) == .unreadable(storedVersion: 5))
        #expect(storage.data(for: "prefs") == Data(newer.utf8), "left in place")

        let old = #"{"formatVersion":1,"value":{"theme":"x"}}"#
        store(old, in: storage)
        #expect(setting.load(from: storage) == .unreadable(storedVersion: 1), "no migration for version 1")
        #expect(storage.data(for: "prefs") == Data(old.utf8))

        store(#"{"formatVersion":2,"value":{"theme":7,"autoPlay":"yes"}}"#, in: storage)
        #expect(setting.load(from: storage) == .damaged, "a value that does not fit the type")
    }
}

@Suite("JSONValue mutation")
struct JSONValueMutationTests {
    @Test("Object members can be set and removed; other shapes ignore writes")
    func mutation() {
        var json: JSONValue = .object(["a": .int(1)])
        json["b"] = .string("x")
        #expect(json == .object(["a": .int(1), "b": .string("x")]))
        json["a"] = .null
        #expect(json == .object(["b": .string("x")]))
        var scalar: JSONValue = .string("s")
        scalar["a"] = .int(1)
        #expect(scalar == .string("s"))
    }
}
