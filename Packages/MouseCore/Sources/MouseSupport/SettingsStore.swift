import Foundation
import MouseModels

/// A key-value store for settings; the app backs it with a file or `UserDefaults`.
public protocol SettingsStorage: Sendable {
    func data(for key: String) -> Data?
    func set(_ data: Data?, for key: String)
}

/// In-memory storage, for tests and previews.
public final class MemorySettingsStorage: SettingsStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    public init() {}

    public func data(for key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    public func set(_ data: Data?, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        values[key] = data
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return values.count
    }

    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return values.isEmpty
    }
}

/// One step that lifts a stored value from one version to the next.
public struct SettingsMigration: Sendable {
    /// The version the stored value is at before this step.
    public let fromVersion: Int
    /// Transforms the stored JSON from `fromVersion` to `fromVersion + 1`.
    public let transform: @Sendable (inout JSONValue) -> Void

    public init(fromVersion: Int, _ transform: @Sendable @escaping (inout JSONValue) -> Void) {
        self.fromVersion = fromVersion
        self.transform = transform
    }
}

/// What a settings read produced.
public enum SettingsRead<Value> {
    /// Nothing stored yet.
    case missing
    /// Stored at the current version.
    case current(Value)
    /// Stored at an older version and migrated; the migrated form has been written back.
    case migrated(Value, from: Int)
    /// The stored bytes are not a settings envelope; they are left in place for diagnosis.
    case damaged
    /// Stored by a newer build, or no migration covers the stored version.
    case unreadable(storedVersion: Int)
}

extension SettingsRead: Equatable where Value: Equatable {}
extension SettingsRead: Sendable where Value: Sendable {}

/// A Codable value kept in a settings store under a key, with a format version and a
/// chain of migrations.
///
/// Stored as `{"formatVersion": n, "value": …}`. Reading walks the stored value through
/// every migration from its version to the current one, so an upgrade never loses the
/// user's choices; anything that cannot be migrated is reported rather than replaced.
public struct Setting<Value: Codable> {
    public let key: String
    public let version: Int
    public let migrations: [SettingsMigration]

    /// - Parameters:
    ///   - key: The store key.
    ///   - version: The current format version; starts at 1.
    ///   - migrations: One step per earlier version, in any order.
    public init(key: String, version: Int = 1, migrations: [SettingsMigration] = []) {
        self.key = key
        self.version = version
        self.migrations = migrations
    }

    private struct Envelope: Codable {
        var formatVersion: Int
        var value: JSONValue
    }

    public func load(from storage: SettingsStorage) -> SettingsRead<Value> {
        guard let data = storage.data(for: key) else { return .missing }
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else { return .damaged }
        if envelope.formatVersion == version {
            return decode(envelope.value, with: decoder).map(SettingsRead.current) ?? .damaged
        }
        guard envelope.formatVersion < version,
            let json = migrate(envelope.value, from: envelope.formatVersion, to: version)
        else {
            return .unreadable(storedVersion: envelope.formatVersion)
        }
        guard let value = decode(json, with: decoder) else { return .damaged }
        // Write the migrated form back so the next launch reads it at the current version.
        if let migrated = try? JSONEncoder().encode(Envelope(formatVersion: version, value: json)) {
            storage.set(migrated, for: key)
        }
        return .migrated(value, from: envelope.formatVersion)
    }

    /// The stored value, or `nil` when there is none or it cannot be read.
    public func read(from storage: SettingsStorage) -> Value? {
        switch load(from: storage) {
        case .current(let value), .migrated(let value, _): value
        case .missing, .damaged, .unreadable: nil
        }
    }

    public func write(_ value: Value, to storage: SettingsStorage) {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(value),
            let json = try? JSONDecoder().decode(JSONValue.self, from: data),
            let stored = try? encoder.encode(Envelope(formatVersion: version, value: json))
        else { return }
        storage.set(stored, for: key)
    }

    public func remove(from storage: SettingsStorage) {
        storage.set(nil, for: key)
    }

    private func decode(_ json: JSONValue, with decoder: JSONDecoder) -> Value? {
        guard let data = try? JSONEncoder().encode(json) else { return nil }
        return try? decoder.decode(Value.self, from: data)
    }

    private func migrate(_ json: JSONValue, from start: Int, to end: Int) -> JSONValue? {
        var json = json
        for step in start..<end {
            guard let migration = migrations.first(where: { $0.fromVersion == step }) else { return nil }
            migration.transform(&json)
        }
        return json
    }
}
