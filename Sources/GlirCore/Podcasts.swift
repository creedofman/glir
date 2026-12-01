import Foundation
import GRDB

// MARK: - Settings enums

public enum PodcastRefresh: String, CaseIterable, Sendable {
    case manual, hourly, daily, weekly
    public var label: String {
        switch self {
        case .manual: return "Manually"
        case .hourly: return "Every hour"
        case .daily: return "Every day"
        case .weekly: return "Every week"
        }
    }
    public var interval: TimeInterval? {
        switch self {
        case .manual: return nil
        case .hourly: return 3600
        case .daily: return 86_400
        case .weekly: return 7 * 86_400
        }
    }
}

public enum PodcastDownloadPolicy: String, CaseIterable, Sendable {
    case manual, newest, allUnplayed
    public var label: String {
        switch self {
        case .manual: return "Manually"
        case .newest: return "The newest episodes"
        case .allUnplayed: return "All unplayed episodes"
        }
    }
}

public enum PodcastDeleteRule: String, CaseIterable, Sendable {
    case never, afterPlayed, afterWeek
    public var label: String {
        switch self {
        case .never: return "Never"
        case .afterPlayed: return "After it's played"
        case .afterWeek: return "A week after it's played"
        }
    }
}

public enum PodcastSort: String, CaseIterable, Sendable {
    case newestFirst, oldestFirst
    public var label: String { self == .newestFirst ? "Newest first" : "Oldest first" }
}

// MARK: - Records

/// A subscribed show. Settings are stored as plain strings/ints (typed accessors below).
public struct Podcast: Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "podcast"
    public var id: Int64?
    public var feedURL: String
    public var title: String = ""
    public var author: String = ""
    public var artworkURL: String = ""
    public var summary: String = ""
    public var siteURL: String = ""
    public var category: String = ""
    public var dateSubscribed: Date = Date()
    public var lastChecked: Date?
    /// Conditional-GET validators from the last successful fetch.
    public var etag: String = ""
    public var lastModified: String = ""
    public var lastError: String = ""
    // settings
    public var refresh: String = PodcastRefresh.daily.rawValue
    public var downloadPolicy: String = PodcastDownloadPolicy.newest.rawValue
    public var downloadCount: Int = 1
    public var deleteRule: String = PodcastDeleteRule.never.rawValue
    public var episodeSort: String = PodcastSort.newestFirst.rawValue

    public init(feedURL: String) { self.feedURL = feedURL }
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    public var refreshMode: PodcastRefresh {
        get { PodcastRefresh(rawValue: refresh) ?? .daily }
        set { refresh = newValue.rawValue }
    }
    public var downloadMode: PodcastDownloadPolicy {
        get { PodcastDownloadPolicy(rawValue: downloadPolicy) ?? .manual }
        set { downloadPolicy = newValue.rawValue }
    }
    public var deleteMode: PodcastDeleteRule {
        get { PodcastDeleteRule(rawValue: deleteRule) ?? .never }
        set { deleteRule = newValue.rawValue }
    }
    public var sortMode: PodcastSort {
        get { PodcastSort(rawValue: episodeSort) ?? .newestFirst }
        set { episodeSort = newValue.rawValue }
    }
    public var displayTitle: String { title.isEmpty ? feedURL : title }
}

public struct PodcastEpisode: Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "podcastEpisode"
    public var id: Int64?
    public var podcastId: Int64
    public var guid: String
    public var title: String = ""
    public var summary: String = ""
    public var pubDate: Date?
    public var duration: Double = 0
    public var enclosureURL: String = ""
    public var enclosureType: String = ""
    public var enclosureLength: Int64 = 0
    public var imageURL: String = ""
    /// The library track once downloaded (nil = not downloaded) and its path under the media folder.
    public var trackId: Int64?
    public var localPath: String?
    public var played: Bool = false
    public var playedDate: Date?
    public var downloaded: Bool = false
    /// Resume position in seconds (mirrors the track's bookmark).
    public var position: Double = 0
    /// The user deleted the download by hand, so automatic downloading leaves it alone.
    public var userDeleted: Bool = false
    public var dateAdded: Date = Date()

    public init(podcastId: Int64, guid: String) { self.podcastId = podcastId; self.guid = guid }
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// What the device planner needs to know about a podcast track.
public struct PodcastSyncInfo: Equatable, Sendable {
    public var feedURL: String
    public var played: Bool
    public init(feedURL: String, played: Bool) { self.feedURL = feedURL; self.played = played }
}

// MARK: - Policies (pure)

public enum PodcastPolicy {
    /// An episode counts as played from this fraction of its length.
    public static let playedFraction = 0.95

    public static func isFinished(position: Double, duration: Double) -> Bool {
        duration > 0 && position / duration >= playedFraction
    }

    public static func sorted(_ eps: [PodcastEpisode], by sort: PodcastSort) -> [PodcastEpisode] {
        eps.sorted { a, b in
            let da = a.pubDate ?? .distantPast, db = b.pubDate ?? .distantPast
            if da != db { return sort == .newestFirst ? da > db : da < db }
            let ia = a.id ?? 0, ib = b.id ?? 0
            return sort == .newestFirst ? ia > ib : ia < ib
        }
    }

    /// Episodes to fetch automatically after a refresh.
    public static func toDownload(podcast: Podcast, episodes: [PodcastEpisode]) -> [PodcastEpisode] {
        let newestFirst = sorted(episodes, by: .newestFirst)
        let pool: [PodcastEpisode]
        switch podcast.downloadMode {
        case .manual: return []
        case .newest: pool = Array(newestFirst.prefix(max(0, podcast.downloadCount)))
        case .allUnplayed: pool = newestFirst
        }
        return pool.filter { !$0.played && !$0.downloaded && !$0.userDeleted && !$0.enclosureURL.isEmpty }
    }

    /// Downloaded episodes the show's delete rule says to remove now. `keeping` (e.g. what is playing) is spared.
    public static func toDelete(podcast: Podcast, episodes: [PodcastEpisode], now: Date = Date(),
                                keeping: Set<Int64> = []) -> [PodcastEpisode] {
        episodes.filter { e in
            guard e.downloaded, e.played, let t = e.trackId, !keeping.contains(t) else { return false }
            switch podcast.deleteMode {
            case .never: return false
            case .afterPlayed: return true
            case .afterWeek: return now.timeIntervalSince(e.playedDate ?? now) >= 7 * 86_400
            }
        }
    }

    public static func isDue(_ p: Podcast, now: Date = Date()) -> Bool {
        guard let every = p.refreshMode.interval else { return false }
        guard let last = p.lastChecked else { return true }
        return now.timeIntervalSince(last) >= every
    }
}

// MARK: - File naming

public enum PodcastFiles {
    public static func fileExtension(url: String, type: String) -> String {
        let ext = (URL(string: url)?.pathExtension ?? "").lowercased()
        if ["mp3", "m4a", "aac", "ogg", "opus", "wav", "mp4"].contains(ext) { return ext == "mp4" ? "m4a" : ext }
        switch type.lowercased() {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/x-m4a", "audio/mp4", "audio/m4a", "video/mp4": return "m4a"
        case "audio/aac": return "aac"
        case "audio/ogg": return "ogg"
        case "audio/wav", "audio/x-wav": return "wav"
        default: return "mp3"
        }
    }

    static func day(_ d: Date?) -> String {
        guard let d else { return "0000-00-00" }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// `Podcasts/<Show>/<yyyy-MM-dd> <Title>.<ext>` under the media folder.
    public static func relativePath(show: String, episode e: PodcastEpisode) -> String {
        let ext = fileExtension(url: e.enclosureURL, type: e.enclosureType)
        let name = FileNaming.sanitize(day(e.pubDate) + " " + (e.title.isEmpty ? "Episode" : e.title), maxLength: 100)
        return "Podcasts/" + FileNaming.sanitize(show.isEmpty ? "Unknown Show" : show) + "/" + name + "." + ext
    }
}

// MARK: - Database

extension LibraryDatabase {
    static func registerPodcastMigration(_ m: inout DatabaseMigrator) {
        m.registerMigration("v7-podcasts") { db in
            try db.create(table: "podcast") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("feedURL", .text).notNull().unique()
                for c in ["title", "author", "artworkURL", "summary", "siteURL", "category", "etag", "lastModified", "lastError"] {
                    t.column(c, .text).notNull().defaults(to: "")
                }
                t.column("dateSubscribed", .datetime).notNull()
                t.column("lastChecked", .datetime)
                t.column("refresh", .text).notNull().defaults(to: "daily")
                t.column("downloadPolicy", .text).notNull().defaults(to: "newest")
                t.column("downloadCount", .integer).notNull().defaults(to: 1)
                t.column("deleteRule", .text).notNull().defaults(to: "never")
                t.column("episodeSort", .text).notNull().defaults(to: "newestFirst")
            }
            try db.create(table: "podcastEpisode") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("podcast", onDelete: .cascade).notNull()
                t.column("guid", .text).notNull()
                t.column("title", .text).notNull().defaults(to: "")
                t.column("summary", .text).notNull().defaults(to: "")
                t.column("pubDate", .datetime)
                t.column("duration", .double).notNull().defaults(to: 0)
                t.column("enclosureURL", .text).notNull().defaults(to: "")
                t.column("enclosureType", .text).notNull().defaults(to: "")
                t.column("enclosureLength", .integer).notNull().defaults(to: 0)
                t.column("imageURL", .text).notNull().defaults(to: "")
                t.column("trackId", .integer).references("track", onDelete: .setNull)
                t.column("localPath", .text)
                t.column("played", .boolean).notNull().defaults(to: false)
                t.column("playedDate", .datetime)
                t.column("downloaded", .boolean).notNull().defaults(to: false)
                t.column("position", .double).notNull().defaults(to: 0)
                t.column("userDeleted", .boolean).notNull().defaults(to: false)
                t.column("dateAdded", .datetime).notNull()
                t.uniqueKey(["podcastId", "guid"])
            }
        }
    }

    public func podcasts() throws -> [Podcast] {
        try dbQueue.read { try Podcast.fetchAll($0).sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending } }
    }
    public func podcast(id: Int64) throws -> Podcast? { try dbQueue.read { try Podcast.fetchOne($0, key: id) } }
    public func podcast(feedURL: String) throws -> Podcast? {
        try dbQueue.read { try Podcast.filter(Column("feedURL") == feedURL).fetchOne($0) }
    }

    @discardableResult
    public func insertPodcast(_ p: Podcast) throws -> Podcast {
        var p = p
        try dbQueue.write { try p.insert($0) }
        return p
    }
    public func updatePodcast(_ p: Podcast) throws { try dbQueue.write { try p.update($0) } }
    public func deletePodcast(id: Int64) throws { _ = try dbQueue.write { try Podcast.deleteOne($0, key: id) } }

    /// Episodes of one show (tidies the downloaded flag if a track was removed from the library).
    public func episodes(podcastId: Int64) throws -> [PodcastEpisode] {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE podcastEpisode SET downloaded = 0, localPath = NULL WHERE downloaded = 1 AND trackId IS NULL AND podcastId = ?",
                           arguments: [podcastId])
            return try PodcastEpisode.filter(Column("podcastId") == podcastId).fetchAll(db)
        }
    }
    public func episode(id: Int64) throws -> PodcastEpisode? { try dbQueue.read { try PodcastEpisode.fetchOne($0, key: id) } }
    public func episode(trackId: Int64) throws -> PodcastEpisode? {
        try dbQueue.read { try PodcastEpisode.filter(Column("trackId") == trackId).fetchOne($0) }
    }

    /// Unplayed episode counts per show.
    public func unplayedCounts() throws -> [Int64: Int] {
        try dbQueue.read { db in
            var out: [Int64: Int] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT podcastId, COUNT(*) AS n FROM podcastEpisode WHERE played = 0 GROUP BY podcastId") {
                out[r["podcastId"]] = r["n"]
            }
            return out
        }
    }

    /// Downloaded-track info for the device planner: track id → show and played state.
    public func podcastSyncInfo() throws -> [Int64: PodcastSyncInfo] {
        try dbQueue.read { db in
            var out: [Int64: PodcastSyncInfo] = [:]
            let rows = try Row.fetchAll(db, sql: """
                SELECT e.trackId AS trackId, e.played AS played, p.feedURL AS feedURL
                FROM podcastEpisode e JOIN podcast p ON p.id = e.podcastId WHERE e.trackId IS NOT NULL
                """)
            for r in rows { out[r["trackId"]] = PodcastSyncInfo(feedURL: r["feedURL"], played: r["played"]) }
            return out
        }
    }

    /// Merges a parsed feed into the database: updates show details, inserts new episodes, refreshes existing ones.
    /// Returns the ids of episodes that are new.
    @discardableResult
    public func apply(feed: ParsedFeed, toPodcast pid: Int64, etag: String = "", lastModified: String = "",
                      now: Date = Date()) throws -> [Int64] {
        try dbQueue.write { db in
            guard var p = try Podcast.fetchOne(db, key: pid) else { return [] }
            if !feed.title.isEmpty { p.title = feed.title }
            if !feed.author.isEmpty { p.author = feed.author }
            if !feed.imageURL.isEmpty { p.artworkURL = feed.imageURL }
            if !feed.summary.isEmpty { p.summary = feed.summary }
            if !feed.link.isEmpty { p.siteURL = feed.link }
            if let c = feed.categories.first { p.category = c }
            p.lastChecked = now
            p.etag = etag
            p.lastModified = lastModified
            p.lastError = ""
            try p.update(db)
            var added: [Int64] = []
            for item in feed.items {
                if var e = try PodcastEpisode.filter(Column("podcastId") == pid && Column("guid") == item.guid).fetchOne(db) {
                    e.title = item.title; e.summary = item.summary
                    if item.pubDate != nil { e.pubDate = item.pubDate }
                    if item.duration > 0 { e.duration = item.duration }
                    e.enclosureURL = item.enclosureURL; e.enclosureType = item.enclosureType
                    e.enclosureLength = item.enclosureLength
                    if !item.imageURL.isEmpty { e.imageURL = item.imageURL }
                    try e.update(db)
                } else {
                    var e = PodcastEpisode(podcastId: pid, guid: item.guid)
                    e.title = item.title; e.summary = item.summary; e.pubDate = item.pubDate
                    e.duration = item.duration; e.enclosureURL = item.enclosureURL
                    e.enclosureType = item.enclosureType; e.enclosureLength = item.enclosureLength
                    e.imageURL = item.imageURL; e.dateAdded = now
                    try e.insert(db)
                    if let id = e.id { added.append(id) }
                }
            }
            return added
        }
    }

    public func recordFetchFailure(podcastId: Int64, message: String, at date: Date = Date()) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE podcast SET lastError = ?, lastChecked = ? WHERE id = ?", arguments: [message, date, podcastId])
        }
    }

    public func linkEpisode(id: Int64, trackId: Int64, path: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE podcastEpisode SET trackId = ?, localPath = ?, downloaded = 1, userDeleted = 0 WHERE id = ?",
                           arguments: [trackId, path, id])
        }
    }

    /// Forgets a download (the file and library track are removed by the caller).
    public func unlinkEpisode(id: Int64, byUser: Bool) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE podcastEpisode SET trackId = NULL, localPath = NULL, downloaded = 0, userDeleted = ? WHERE id = ?",
                           arguments: [byUser, id])
        }
    }

    public func setEpisodePlayed(id: Int64, played: Bool, at date: Date = Date()) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE podcastEpisode SET played = ?, playedDate = ?, position = CASE WHEN ? THEN 0 ELSE position END WHERE id = ?",
                           arguments: [played, played ? date : nil, played, id])
        }
    }

    public func setAllPlayed(podcastId: Int64, played: Bool, at date: Date = Date()) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE podcastEpisode SET played = ?, playedDate = ? WHERE podcastId = ? AND played != ?",
                           arguments: [played, played ? date : nil, podcastId, played])
        }
    }

    /// Marks the episode behind a library track played (idempotent). Returns whether anything changed.
    @discardableResult
    public func markEpisodePlayed(trackId: Int64, at date: Date = Date()) throws -> Bool {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE podcastEpisode SET played = 1, playedDate = ?, position = 0 WHERE trackId = ? AND played = 0",
                           arguments: [date, trackId])
            return db.changesCount > 0
        }
    }
}
