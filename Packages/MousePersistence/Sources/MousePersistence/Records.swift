import Foundation
import GRDB

/// The latest watched episode of a title, shown on the home screen.
public struct HistoryEntry: Sendable, Hashable, Codable {
    public var siteKey: String
    public var vodID: String
    public var name: String
    public var pic: String
    public var remarks: String
    public var typeName: String
    /// The line the user watched last.
    public var playFrom: String
    public var episodeIndex: Int
    public var episodeName: String
    public var updatedAt: Date

    public init(
        siteKey: String, vodID: String, name: String = "", pic: String = "", remarks: String = "",
        typeName: String = "",
        playFrom: String = "", episodeIndex: Int = 0, episodeName: String = "", updatedAt: Date = Date()
    ) {
        self.siteKey = siteKey
        self.vodID = vodID
        self.name = name
        self.pic = pic
        self.remarks = remarks
        self.typeName = typeName
        self.playFrom = playFrom
        self.episodeIndex = episodeIndex
        self.episodeName = episodeName
        self.updatedAt = updatedAt
    }

    init(row: Row) {
        siteKey = row["siteKey"]
        vodID = row["vodID"]
        name = row["name"]
        pic = row["pic"]
        remarks = row["remarks"]
        typeName = row["typeName"]
        playFrom = row["playFrom"]
        episodeIndex = row["episodeIndex"]
        episodeName = row["episodeName"]
        updatedAt = Date(timeIntervalSince1970: row["updatedAt"])
    }
}

/// A title the user keeps for later.
public struct FavoriteEntry: Sendable, Hashable, Codable {
    public var siteKey: String
    public var vodID: String
    public var name: String
    public var pic: String
    public var remarks: String
    public var year: String
    public var typeName: String
    public var addedAt: Date

    public init(
        siteKey: String, vodID: String, name: String = "", pic: String = "", remarks: String = "", year: String = "",
        typeName: String = "", addedAt: Date = Date()
    ) {
        self.siteKey = siteKey
        self.vodID = vodID
        self.name = name
        self.pic = pic
        self.remarks = remarks
        self.year = year
        self.typeName = typeName
        self.addedAt = addedAt
    }

    init(row: Row) {
        siteKey = row["siteKey"]
        vodID = row["vodID"]
        name = row["name"]
        pic = row["pic"]
        remarks = row["remarks"]
        year = row["year"]
        typeName = row["typeName"]
        addedAt = Date(timeIntervalSince1970: row["addedAt"])
    }
}

/// Where playback stopped, per line of a title.
///
/// A title may have several lines in progress; the most recently watched one wins when resuming.
public struct ProgressEntry: Sendable, Hashable, Codable {
    public var siteKey: String
    public var vodID: String
    public var playFrom: String
    public var episodeIndex: Int
    /// Seconds into the episode.
    public var position: Double
    /// Length of the episode in seconds; `0` when unknown.
    public var duration: Double
    public var updatedAt: Date

    public init(
        siteKey: String, vodID: String, playFrom: String, episodeIndex: Int, position: Double, duration: Double = 0,
        updatedAt: Date = Date()
    ) {
        self.siteKey = siteKey
        self.vodID = vodID
        self.playFrom = playFrom
        self.episodeIndex = episodeIndex
        self.position = position
        self.duration = duration
        self.updatedAt = updatedAt
    }

    init(row: Row) {
        siteKey = row["siteKey"]
        vodID = row["vodID"]
        playFrom = row["playFrom"]
        episodeIndex = row["episodeIndex"]
        position = row["position"]
        duration = row["duration"]
        updatedAt = Date(timeIntervalSince1970: row["updatedAt"])
    }
}
