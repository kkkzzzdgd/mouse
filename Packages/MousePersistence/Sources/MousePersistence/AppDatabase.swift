import Foundation
import GRDB

/// The app's SQLite database: one migrated queue plus the stores built on it.
///
/// GRDB serialises access through ``queue``; the class itself only needs to hand the queue around,
/// which is why it is `@unchecked Sendable`.
public final class AppDatabase: @unchecked Sendable {
    public let queue: DatabaseQueue

    /// Opens (or creates) the database file at `url` and applies all migrations.
    public init(url: URL) throws {
        let queue = try DatabaseQueue(path: url.path)
        try Self.migrator.migrate(queue)
        self.queue = queue
    }

    /// An empty in-memory database, migrated to the current schema.
    public init() throws {
        let queue = try DatabaseQueue()
        try Self.migrator.migrate(queue)
        self.queue = queue
    }

    /// The schema history: every migration ever registered, in order.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(
                sql: """
                    CREATE TABLE watch_history (
                        siteKey TEXT NOT NULL,
                        vodID TEXT NOT NULL,
                        name TEXT NOT NULL,
                        pic TEXT NOT NULL,
                        remarks TEXT NOT NULL,
                        typeName TEXT NOT NULL,
                        playFrom TEXT NOT NULL,
                        episodeIndex INTEGER NOT NULL,
                        episodeName TEXT NOT NULL,
                        updatedAt DOUBLE NOT NULL,
                        PRIMARY KEY (siteKey, vodID)
                    );
                    CREATE INDEX watch_history_updatedAt ON watch_history (updatedAt DESC);

                    CREATE TABLE favorite (
                        siteKey TEXT NOT NULL,
                        vodID TEXT NOT NULL,
                        name TEXT NOT NULL,
                        pic TEXT NOT NULL,
                        remarks TEXT NOT NULL,
                        year TEXT NOT NULL,
                        typeName TEXT NOT NULL,
                        addedAt DOUBLE NOT NULL,
                        PRIMARY KEY (siteKey, vodID)
                    );
                    CREATE INDEX favorite_addedAt ON favorite (addedAt DESC);

                    CREATE TABLE playback_progress (
                        siteKey TEXT NOT NULL,
                        vodID TEXT NOT NULL,
                        playFrom TEXT NOT NULL,
                        episodeIndex INTEGER NOT NULL,
                        position DOUBLE NOT NULL,
                        duration DOUBLE NOT NULL,
                        updatedAt DOUBLE NOT NULL,
                        PRIMARY KEY (siteKey, vodID, playFrom)
                    );
                    CREATE INDEX playback_progress_updatedAt ON playback_progress (updatedAt DESC);

                    CREATE TABLE search_history (
                        term TEXT NOT NULL PRIMARY KEY,
                        searchedAt DOUBLE NOT NULL
                    );

                    CREATE TABLE setting (
                        key TEXT NOT NULL PRIMARY KEY,
                        value TEXT NOT NULL
                    );
                    """)
        }
        return migrator
    }

    public var history: HistoryStore { HistoryStore(database: self) }
    public var favorites: FavoriteStore { FavoriteStore(database: self) }
    public var progress: ProgressStore { ProgressStore(database: self) }
    public var searches: SearchHistoryStore { SearchHistoryStore(database: self) }
    public var settings: DatabaseSettingsStorage { DatabaseSettingsStorage(database: self) }
}
