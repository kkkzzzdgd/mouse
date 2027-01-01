import Foundation
@testable import MousePersistence
@testable import MouseSupport
import Testing

@Suite("Persistence")
struct PersistenceTests {
    @Test("A fresh database starts empty and all stores answer")
    func freshDatabase() async throws {
        let database = try AppDatabase()
        #expect(try await database.history.count() == 0)
        #expect(try await database.history.entries().isEmpty)
        #expect(try await database.favorites.entries().isEmpty)
        #expect(try await database.favorites.contains(siteKey: "s", vodID: "1") == false)
        #expect(try await database.progress.latest(siteKey: "s", vodID: "1") == nil)
        #expect(try await database.searches.terms().isEmpty)
    }

    @Test("History keeps one entry per site and title, newest first")
    func history() async throws {
        let database = try AppDatabase()
        let history = database.history
        let first = HistoryEntry(
            siteKey: "s", vodID: "1", name: "甲", playFrom: "qiyi", episodeIndex: 0, episodeName: "第1集",
            updatedAt: Date(timeIntervalSince1970: 100))
        let second = HistoryEntry(
            siteKey: "s", vodID: "2", name: "乙", playFrom: "qq", episodeIndex: 1, episodeName: "第2集",
            updatedAt: Date(timeIntervalSince1970: 200))
        try await history.record(first)
        try await history.record(second)
        #expect(try await history.count() == 2)
        #expect(try await history.entries().map(\.vodID) == ["2", "1"])
        #expect(try await history.entries(limit: 1).map(\.vodID) == ["2"])

        // The same title watched again replaces its entry and moves it to the top.
        var again = first
        again.name = "甲·新版"
        again.episodeIndex = 3
        again.updatedAt = Date(timeIntervalSince1970: 300)
        try await history.record(again)
        #expect(try await history.count() == 2)
        #expect(try await history.entries().map(\.vodID) == ["1", "2"])
        #expect(try await history.entry(siteKey: "s", vodID: "1") == again)
        #expect(try await history.entry(siteKey: "other", vodID: "1") == nil)

        try await history.remove(siteKey: "s", vodID: "1")
        #expect(try await history.entries().map(\.vodID) == ["2"])
        try await history.removeAll()
        #expect(try await history.count() == 0)
    }

    @Test("Favorites add, update details without touching the add date, and list newest first")
    func favorites() async throws {
        let database = try AppDatabase()
        let favorites = database.favorites
        try await favorites.add(
            FavoriteEntry(
                siteKey: "s", vodID: "1", name: "甲", remarks: "HD", addedAt: Date(timeIntervalSince1970: 100)))
        try await favorites.add(
            FavoriteEntry(
                siteKey: "s", vodID: "2", name: "乙", addedAt: Date(timeIntervalSince1970: 200)))
        #expect(try await favorites.contains(siteKey: "s", vodID: "1"))
        #expect(try await favorites.entries().map(\.vodID) == ["2", "1"])

        try await favorites.add(
            FavoriteEntry(
                siteKey: "s", vodID: "1", name: "甲·导演剪辑版", remarks: "BD", year: "2024",
                addedAt: Date(timeIntervalSince1970: 999)))
        let updated = try #require(try await favorites.entries().first { $0.vodID == "1" })
        #expect(updated.name == "甲·导演剪辑版" && updated.remarks == "BD" && updated.year == "2024")
        #expect(updated.addedAt == Date(timeIntervalSince1970: 100), "re-adding keeps the original add date")
        #expect(try await favorites.entries().map(\.vodID) == ["2", "1"])

        try await favorites.remove(siteKey: "s", vodID: "1")
        #expect(try await favorites.contains(siteKey: "s", vodID: "1") == false)
        try await favorites.removeAll()
        #expect(try await favorites.entries().isEmpty)
    }

    @Test("Progress is kept per line, and latest picks the most recent one")
    func progress() async throws {
        let database = try AppDatabase()
        let progress = database.progress
        try await progress.record(
            ProgressEntry(
                siteKey: "s", vodID: "1", playFrom: "qiyi", episodeIndex: 0, position: 30, duration: 600,
                updatedAt: Date(timeIntervalSince1970: 100)))
        try await progress.record(
            ProgressEntry(
                siteKey: "s", vodID: "1", playFrom: "qq", episodeIndex: 2, position: 50, duration: 600,
                updatedAt: Date(timeIntervalSince1970: 200)))
        try await progress.record(
            ProgressEntry(
                siteKey: "s", vodID: "1", playFrom: "qiyi", episodeIndex: 1, position: 10, duration: 600,
                updatedAt: Date(timeIntervalSince1970: 300)))

        let latest = try #require(try await progress.latest(siteKey: "s", vodID: "1"))
        #expect(latest.playFrom == "qiyi" && latest.episodeIndex == 1 && latest.position == 10)
        let lines = try await progress.entries(siteKey: "s", vodID: "1")
        #expect(lines.map(\.playFrom) == ["qiyi", "qq"])
        #expect(lines.map(\.episodeIndex) == [1, 2])

        try await progress.remove(siteKey: "s", vodID: "1", playFrom: "qiyi")
        #expect(try await progress.entries(siteKey: "s", vodID: "1").map(\.playFrom) == ["qq"])
        try await progress.record(ProgressEntry(siteKey: "s", vodID: "2", playFrom: "x", episodeIndex: 0, position: 5))
        #expect(try await progress.latest(siteKey: "s", vodID: "1")?.playFrom == "qq")
        #expect(try await progress.latest(siteKey: "s", vodID: "2")?.vodID == "2")
        try await progress.removeAll()
        #expect(try await progress.latest(siteKey: "s", vodID: "1") == nil)
    }

    @Test("Search history dedupes, keeps recency and ignores blank terms")
    func searchHistory() async throws {
        let database = try AppDatabase()
        let searches = database.searches
        try await searches.record(term: "  流浪地球 ")
        try await searches.record(term: "三体", at: Date(timeIntervalSince1970: 100))
        try await searches.record(term: "流浪地球", at: Date(timeIntervalSince1970: 200))
        try await searches.record(term: "   ")
        #expect(try await searches.terms() == ["流浪地球", "三体"])
        #expect(try await searches.terms(limit: 1) == ["流浪地球"])
        try await searches.remove(term: "流浪地球")
        #expect(try await searches.terms() == ["三体"])
        try await searches.removeAll()
        #expect(try await searches.terms().isEmpty)
    }

    @Test("The settings store backs Setting from MouseSupport")
    func settingsStorage() throws {
        struct Preferences: Codable, Equatable {
            var theme: String
            var autoPlay: Bool
        }
        let database = try AppDatabase()
        let setting = Setting<Preferences>(key: "prefs")
        let storage = database.settings
        #expect(setting.load(from: storage) == .missing)
        let prefs = Preferences(theme: "dark", autoPlay: true)
        setting.write(prefs, to: storage)
        #expect(setting.load(from: storage) == .current(prefs))
        setting.write(Preferences(theme: "light", autoPlay: false), to: storage)
        #expect(setting.read(from: storage) == Preferences(theme: "light", autoPlay: false))
        setting.remove(from: storage)
        #expect(setting.load(from: storage) == .missing)
    }

    @Test("Records survive closing and reopening the database file")
    func filePersistence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mouse-persistence-tests")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mouse.sqlite")

        do {
            let database = try AppDatabase(url: url)
            try await database.history.record(HistoryEntry(siteKey: "s", vodID: "7", name: "丙"))
            try await database.favorites.add(FavoriteEntry(siteKey: "s", vodID: "7", name: "丙"))
            try await database.progress.record(
                ProgressEntry(siteKey: "s", vodID: "7", playFrom: "a", episodeIndex: 4, position: 120, duration: 1800))
            try await database.searches.record(term: "丙")
        }

        let reopened = try AppDatabase(url: url)
        #expect(try await reopened.history.entry(siteKey: "s", vodID: "7")?.name == "丙")
        #expect(try await reopened.favorites.contains(siteKey: "s", vodID: "7"))
        #expect(try await reopened.progress.latest(siteKey: "s", vodID: "7")?.position == 120)
        #expect(try await reopened.searches.terms() == ["丙"])
    }
}
