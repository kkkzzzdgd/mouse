import Foundation
import GRDB
import MouseSupport

/// The titles the user has watched, most recent first, one entry per site and title.
public struct HistoryStore: Sendable {
    let database: AppDatabase

    private static let columns =
        "siteKey, vodID, name, pic, remarks, typeName, playFrom, episodeIndex, episodeName, updatedAt"

    /// Inserts the entry or updates the existing one for the same site and title.
    public func record(_ entry: HistoryEntry) async throws {
        try await database.queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO watch_history (\(Self.columns))
                    VALUES (:siteKey, :vodID, :name, :pic, :remarks, :typeName, :playFrom, :episodeIndex, :episodeName, :updatedAt)
                    ON CONFLICT (siteKey, vodID) DO UPDATE SET
                        name = excluded.name, pic = excluded.pic, remarks = excluded.remarks,
                        typeName = excluded.typeName, playFrom = excluded.playFrom,
                        episodeIndex = excluded.episodeIndex, episodeName = excluded.episodeName,
                        updatedAt = excluded.updatedAt
                    """,
                arguments: [
                    "siteKey": entry.siteKey, "vodID": entry.vodID, "name": entry.name, "pic": entry.pic,
                    "remarks": entry.remarks, "typeName": entry.typeName, "playFrom": entry.playFrom,
                    "episodeIndex": entry.episodeIndex, "episodeName": entry.episodeName,
                    "updatedAt": entry.updatedAt.timeIntervalSince1970,
                ])
        }
    }

    /// Entries from most recently watched to least, at most `limit`.
    public func entries(limit: Int = 100) async throws -> [HistoryEntry] {
        try await database.queue.read { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT \(Self.columns) FROM watch_history ORDER BY updatedAt DESC LIMIT :limit",
                arguments: ["limit": limit])
            return rows.map(HistoryEntry.init(row:))
        }
    }

    public func entry(siteKey: String, vodID: String) async throws -> HistoryEntry? {
        try await database.queue.read { db in
            let row = try Row.fetchOne(
                db, sql: "SELECT \(Self.columns) FROM watch_history WHERE siteKey = :siteKey AND vodID = :vodID",
                arguments: ["siteKey": siteKey, "vodID": vodID])
            return row.map(HistoryEntry.init(row:))
        }
    }

    public func remove(siteKey: String, vodID: String) async throws {
        try await database.queue.write { db in
            try db.execute(
                sql: "DELETE FROM watch_history WHERE siteKey = :siteKey AND vodID = :vodID",
                arguments: ["siteKey": siteKey, "vodID": vodID])
        }
    }

    public func removeAll() async throws {
        try await database.queue.write { db in
            try db.execute(sql: "DELETE FROM watch_history")
        }
    }

    public func count() async throws -> Int {
        try await database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM watch_history") ?? 0
        }
    }
}

/// Titles kept for later, most recently added first.
public struct FavoriteStore: Sendable {
    let database: AppDatabase

    private static let columns = "siteKey, vodID, name, pic, remarks, year, typeName, addedAt"

    /// Adds the title; adding an existing one refreshes its details but keeps `addedAt`.
    public func add(_ entry: FavoriteEntry) async throws {
        try await database.queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO favorite (\(Self.columns))
                    VALUES (:siteKey, :vodID, :name, :pic, :remarks, :year, :typeName, :addedAt)
                    ON CONFLICT (siteKey, vodID) DO UPDATE SET
                        name = excluded.name, pic = excluded.pic, remarks = excluded.remarks,
                        year = excluded.year, typeName = excluded.typeName
                    """,
                arguments: [
                    "siteKey": entry.siteKey, "vodID": entry.vodID, "name": entry.name, "pic": entry.pic,
                    "remarks": entry.remarks, "year": entry.year, "typeName": entry.typeName,
                    "addedAt": entry.addedAt.timeIntervalSince1970,
                ])
        }
    }

    public func remove(siteKey: String, vodID: String) async throws {
        try await database.queue.write { db in
            try db.execute(
                sql: "DELETE FROM favorite WHERE siteKey = :siteKey AND vodID = :vodID",
                arguments: ["siteKey": siteKey, "vodID": vodID])
        }
    }

    public func contains(siteKey: String, vodID: String) async throws -> Bool {
        try await database.queue.read { db in
            let count =
                try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM favorite WHERE siteKey = :siteKey AND vodID = :vodID",
                    arguments: ["siteKey": siteKey, "vodID": vodID]) ?? 0
            return count > 0
        }
    }

    public func entries(limit: Int = 200) async throws -> [FavoriteEntry] {
        try await database.queue.read { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT \(Self.columns) FROM favorite ORDER BY addedAt DESC LIMIT :limit",
                arguments: ["limit": limit])
            return rows.map(FavoriteEntry.init(row:))
        }
    }

    public func removeAll() async throws {
        try await database.queue.write { db in
            try db.execute(sql: "DELETE FROM favorite")
        }
    }
}

/// Playback positions, one per line of a title.
public struct ProgressStore: Sendable {
    let database: AppDatabase

    private static let columns = "siteKey, vodID, playFrom, episodeIndex, position, duration, updatedAt"

    /// Records where playback stopped; a later record for the same line replaces the earlier one.
    public func record(_ entry: ProgressEntry) async throws {
        try await database.queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO playback_progress (\(Self.columns))
                    VALUES (:siteKey, :vodID, :playFrom, :episodeIndex, :position, :duration, :updatedAt)
                    ON CONFLICT (siteKey, vodID, playFrom) DO UPDATE SET
                        episodeIndex = excluded.episodeIndex, position = excluded.position,
                        duration = excluded.duration, updatedAt = excluded.updatedAt
                    """,
                arguments: [
                    "siteKey": entry.siteKey, "vodID": entry.vodID, "playFrom": entry.playFrom,
                    "episodeIndex": entry.episodeIndex, "position": entry.position, "duration": entry.duration,
                    "updatedAt": entry.updatedAt.timeIntervalSince1970,
                ])
        }
    }

    /// The most recently updated position of a title, whichever line it was on.
    public func latest(siteKey: String, vodID: String) async throws -> ProgressEntry? {
        try await database.queue.read { db in
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT \(Self.columns) FROM playback_progress
                    WHERE siteKey = :siteKey AND vodID = :vodID ORDER BY updatedAt DESC LIMIT 1
                    """, arguments: ["siteKey": siteKey, "vodID": vodID])
            return row.map(ProgressEntry.init(row:))
        }
    }

    /// Every line's position for a title, most recent first.
    public func entries(siteKey: String, vodID: String) async throws -> [ProgressEntry] {
        try await database.queue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT \(Self.columns) FROM playback_progress
                    WHERE siteKey = :siteKey AND vodID = :vodID ORDER BY updatedAt DESC
                    """, arguments: ["siteKey": siteKey, "vodID": vodID])
            return rows.map(ProgressEntry.init(row:))
        }
    }

    public func remove(siteKey: String, vodID: String, playFrom: String) async throws {
        try await database.queue.write { db in
            try db.execute(
                sql: """
                    DELETE FROM playback_progress
                    WHERE siteKey = :siteKey AND vodID = :vodID AND playFrom = :playFrom
                    """, arguments: ["siteKey": siteKey, "vodID": vodID, "playFrom": playFrom])
        }
    }

    public func removeAll() async throws {
        try await database.queue.write { db in
            try db.execute(sql: "DELETE FROM playback_progress")
        }
    }
}

/// Search terms typed by the user, most recent first; recording a term moves it to the top.
public struct SearchHistoryStore: Sendable {
    let database: AppDatabase

    public func record(term: String, at date: Date = Date()) async throws {
        let trimmed = term.trimmingWhitespace
        guard !trimmed.isEmpty else { return }
        try await database.queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO search_history (term, searchedAt) VALUES (:term, :searchedAt)
                    ON CONFLICT (term) DO UPDATE SET searchedAt = excluded.searchedAt
                    """, arguments: ["term": trimmed, "searchedAt": date.timeIntervalSince1970])
        }
    }

    public func terms(limit: Int = 20) async throws -> [String] {
        try await database.queue.read { db in
            try String.fetchAll(
                db, sql: "SELECT term FROM search_history ORDER BY searchedAt DESC LIMIT :limit",
                arguments: ["limit": limit])
        }
    }

    public func remove(term: String) async throws {
        try await database.queue.write { db in
            try db.execute(sql: "DELETE FROM search_history WHERE term = :term", arguments: ["term": term])
        }
    }

    public func removeAll() async throws {
        try await database.queue.write { db in
            try db.execute(sql: "DELETE FROM search_history")
        }
    }
}

/// Settings storage backed by the database's `setting` table; feeds `Setting` in MouseSupport.
public struct DatabaseSettingsStorage: SettingsStorage {
    let database: AppDatabase

    public func data(for key: String) -> Data? {
        do {
            let value = try database.queue.read { db in
                try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = :key", arguments: ["key": key])
            }
            return value.map { Data($0.utf8) }
        } catch {
            return nil
        }
    }

    public func set(_ data: Data?, for key: String) {
        try? database.queue.write { db in
            if let data {
                try db.execute(
                    sql: """
                        INSERT INTO setting (key, value) VALUES (:key, :value)
                        ON CONFLICT (key) DO UPDATE SET value = excluded.value
                        """, arguments: ["key": key, "value": String(decoding: data, as: UTF8.self)])
            } else {
                try db.execute(sql: "DELETE FROM setting WHERE key = :key", arguments: ["key": key])
            }
        }
    }
}
