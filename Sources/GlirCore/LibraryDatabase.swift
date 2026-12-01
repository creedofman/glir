import Foundation
import GRDB

public enum LibraryPaths {
    /// True when running against a throwaway library (GLIR_LIBRARY_ROOT); test runs leave real settings alone.
    public static var isTestMode: Bool { ProcessInfo.processInfo.environment["GLIR_LIBRARY_ROOT"] != nil }
    /// `GLIR_LIBRARY_ROOT` overrides the location (used for testing with a throwaway library).
    public static var root: URL {
        if let p = ProcessInfo.processInfo.environment["GLIR_LIBRARY_ROOT"], !p.isEmpty {
            return URL(fileURLWithPath: p, isDirectory: true)
        }
        if let p = customRootPath { return URL(fileURLWithPath: p, isDirectory: true) }
        return defaultRoot
    }
    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Glir", isDirectory: true)
    }

    // MARK: Multiple libraries

    /// Preference key holding the library folder chosen at launch (Option held); absent = the default.
    public static let customRootKey = "libraryRoot"
    public static var customRootPath: String? {
        guard let p = UserDefaults.standard.string(forKey: customRootKey), !p.isEmpty else { return nil }
        return p
    }
    /// Remembers a library folder for next launch (nil returns to the default).
    public static func setCustomRoot(_ url: URL?) {
        if let u = url, u.standardizedFileURL.path != defaultRoot.standardizedFileURL.path {
            UserDefaults.standard.set(u.standardizedFileURL.path, forKey: customRootKey)
        } else {
            UserDefaults.standard.removeObject(forKey: customRootKey)
        }
    }
    /// Whether a folder already holds a Glir library.
    public static func isLibrary(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("Glir Library.sqlite").path)
    }
    public static var devicesFolder: URL { root.appendingPathComponent("Devices", isDirectory: true) }
    public static var autoAddFolder: URL { root.appendingPathComponent(AutoAddFolder.folderName, isDirectory: true) }
    public static var libraryXML: URL { root.appendingPathComponent("Glir Library.xml") }
    public static var media: URL { root.appendingPathComponent("Media", isDirectory: true) }
    /// Rip logs written by CD imports.
    public static var ripLogs: URL { root.appendingPathComponent("Rip Logs", isDirectory: true) }
    public static var database: URL { root.appendingPathComponent("Glir Library.sqlite") }

    /// Stable identity of this library, recorded on devices it syncs so another library
    /// can't silently replace a device's music.
    public static var libraryID: String {
        let u = root.appendingPathComponent(".library-id")
        if let s = try? String(contentsOf: u, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
        let id = UUID().uuidString
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? id.write(to: u, atomically: true, encoding: .utf8)
        return id
    }

    public static func ensureExists() throws {
        migrateFromCrate()
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
    }

    /// One-time move of a library created when the app was called Crate (~/Music/Crate).
    public static func migrateFromCrate() {
        guard ProcessInfo.processInfo.environment["GLIR_LIBRARY_ROOT"] == nil, customRootPath == nil else { return }
        let fm = FileManager.default
        let old = fm.homeDirectoryForCurrentUser.appendingPathComponent("Music/Crate", isDirectory: true)
        if !fm.fileExists(atPath: root.path), fm.fileExists(atPath: old.path) {
            try? fm.moveItem(at: old, to: root)
        }
        for suffix in ["", "-wal", "-shm"] {
            let o = root.appendingPathComponent("Crate Library.sqlite" + suffix)
            let n = root.appendingPathComponent("Glir Library.sqlite" + suffix)
            if fm.fileExists(atPath: o.path), !fm.fileExists(atPath: n.path) { try? fm.moveItem(at: o, to: n) }
        }
    }
}

/// SQLite-backed library. Thread-safe (DatabaseQueue serializes access).
public final class LibraryDatabase: @unchecked Sendable {
    public let dbQueue: DatabaseQueue

    public init(url: URL) throws {
        var config = Configuration()
        config.foreignKeysEnabled = true
        dbQueue = try DatabaseQueue(path: url.path, configuration: config)
        try Self.migrator.migrate(dbQueue)
    }

    /// In-memory database, for tests.
    public init() throws {
        var config = Configuration()
        config.foreignKeysEnabled = true
        dbQueue = try DatabaseQueue(configuration: config)
        try Self.migrator.migrate(dbQueue)
    }

    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.create(table: "track") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("relativePath", .text).notNull().unique()
                for c in ["title", "artist", "albumArtist", "album", "genre", "composer", "comment"] {
                    t.column(c, .text).notNull().defaults(to: "")
                }
                for c in ["year", "trackNumber", "trackCount", "discNumber", "discCount"] {
                    t.column(c, .integer)
                }
                t.column("compilation", .boolean).notNull().defaults(to: false)
                t.column("duration", .double).notNull().defaults(to: 0)
                t.column("bitrate", .integer).notNull().defaults(to: 0)
                t.column("fileSize", .integer).notNull().defaults(to: 0)
                t.column("hasArtwork", .boolean).notNull().defaults(to: false)
                t.column("rating", .integer).notNull().defaults(to: 0)
                t.column("playCount", .integer).notNull().defaults(to: 0)
                t.column("lastPlayed", .datetime)
                t.column("dateAdded", .datetime).notNull()
                t.column("dateModified", .datetime).notNull()
                t.column("enabled", .boolean).notNull().defaults(to: true)
                t.column("mediaKind", .text).notNull().defaults(to: "music")
            }
            try db.create(table: "playlist") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("sortIndex", .integer).notNull().defaults(to: 0)
                t.column("dateCreated", .datetime).notNull()
            }
            try db.create(table: "playlistItem") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("playlist", onDelete: .cascade).notNull()
                t.belongsTo("track", onDelete: .cascade).notNull()
                t.column("position", .integer).notNull()
            }
        }
        m.registerMigration("v2-audiobooks") { db in
            try db.alter(table: "track") { t in
                t.add(column: "bookmark", .double).notNull().defaults(to: 0)
            }
        }
        m.registerMigration("v3-skips") { db in
            try db.alter(table: "track") { t in
                t.add(column: "skipCount", .integer).notNull().defaults(to: 0)
                t.add(column: "lastSkipped", .datetime)
            }
        }
        m.registerMigration("v4-playback-options") { db in
            try db.alter(table: "track") { t in
                t.add(column: "loudness", .double)
                t.add(column: "peak", .double)
                t.add(column: "volumeAdjustment", .integer).notNull().defaults(to: 0)
                t.add(column: "startTime", .double)
                t.add(column: "stopTime", .double)
                t.add(column: "skipWhenShuffling", .boolean).notNull().defaults(to: false)
                t.add(column: "rememberPosition", .boolean).notNull().defaults(to: false)
                t.add(column: "eqPreset", .text).notNull().defaults(to: "")
            }
        }
        m.registerMigration("v5-smart-playlists-folders") { db in
            try db.alter(table: "playlist") { t in
                t.add(column: "parentId", .integer)
                t.add(column: "isFolder", .boolean).notNull().defaults(to: false)
                t.add(column: "smartRules", .text)
            }
        }
        m.registerMigration("v6-sort-fields-album-ratings") { db in
            try db.alter(table: "track") { t in
                for c in ["sortTitle", "sortArtist", "sortAlbumArtist", "sortAlbum", "sortComposer", "grouping", "lyrics"] {
                    t.add(column: c, .text).notNull().defaults(to: "")
                }
                t.add(column: "bpm", .integer)
            }
            try db.create(table: "albumRating") { t in
                t.column("albumKey", .text).primaryKey()
                t.column("rating", .integer).notNull()
            }
        }
        registerPodcastMigration(&m)
        registerGeniusMigration(&m)
        m.registerMigration("v9-series") { db in
            try db.alter(table: "track") { t in
                t.add(column: "series", .text).notNull().defaults(to: "")
                t.add(column: "seriesPart", .integer)
            }
        }
        m.registerMigration("v10-narrator") { db in
            try db.alter(table: "track") { t in t.add(column: "narrator", .text).notNull().defaults(to: "") }
        }
        return m
    }

    // MARK: Album ratings

    /// Ratings the user set on whole albums (0–100), keyed by `albumKey`.
    public func albumRatings() throws -> [String: Int] {
        try dbQueue.read { db in
            var out: [String: Int] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT albumKey, rating FROM albumRating") { out[r["albumKey"]] = r["rating"] }
            return out
        }
    }

    /// Sets (or with 0, clears) an album's own rating.
    public func setAlbumRating(_ key: String, _ rating: Int) throws {
        try dbQueue.write { db in
            if rating <= 0 { try db.execute(sql: "DELETE FROM albumRating WHERE albumKey = ?", arguments: [key]) }
            else { try db.execute(sql: "INSERT OR REPLACE INTO albumRating (albumKey, rating) VALUES (?, ?)", arguments: [key, min(100, rating)]) }
        }
    }

    /// Reads sort fields, grouping, BPM and lyrics from MP3 files into the library (for tracks added before they existed).
    /// Quiet: no dateModified change. Returns how many tracks were updated.
    @discardableResult
    public func backfillExtendedTags(mediaRoot: URL) throws -> Int {
        let tracks = try allTracks().filter { $0.fileExtension == "mp3" }
        var n = 0
        for var t in tracks {
            guard let tag = ID3Reader.read(url: mediaRoot.appendingPathComponent(t.relativePath)) else { continue }
            let before = t
            t.fillMissing(from: tag, keeping: TrackEdit())
            if t != before {
                try dbQueue.write { db in
                    try db.execute(sql: """
                        UPDATE track SET sortTitle=?, sortArtist=?, sortAlbumArtist=?, sortAlbum=?, sortComposer=?,
                        grouping=?, bpm=?, lyrics=? WHERE id=?
                        """, arguments: [t.sortTitle, t.sortArtist, t.sortAlbumArtist, t.sortAlbum, t.sortComposer,
                                         t.grouping, t.bpm, t.lyrics, t.id])
                }
                n += 1
            }
        }
        return n
    }

    // MARK: Tracks

    public func allTracks() throws -> [Track] {
        try dbQueue.read { try Track.fetchAll($0) }
    }

    public func track(id: Int64) throws -> Track? {
        try dbQueue.read { try Track.fetchOne($0, key: id) }
    }

    public func pathExists(_ relativePath: String) throws -> Bool {
        try dbQueue.read { db in
            try Track.filter(Column("relativePath") == relativePath).fetchCount(db) > 0
        }
    }

    @discardableResult
    public func insert(_ track: Track) throws -> Track {
        var t = track
        try dbQueue.write { try t.insert($0) }
        return t
    }

    public func update(_ track: Track) throws {
        try dbQueue.write { try track.update($0) }
    }

    public func deleteTracks(ids: [Int64]) throws {
        _ = try dbQueue.write { try Track.deleteAll($0, keys: ids) }
    }

    /// Saves an audiobook's resume position. Doesn't touch dateModified (that would trigger a re-sync).
    public func setBookmark(id: Int64, seconds: Double) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE track SET bookmark = ? WHERE id = ?", arguments: [seconds, id])
            try db.execute(sql: "UPDATE podcastEpisode SET position = ? WHERE trackId = ?", arguments: [seconds, id])
        }
    }

    /// Stores a Sound Check measurement quietly (no dateModified change).
    public func setLoudness(id: Int64, lufs: Double, peak: Double) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE track SET loudness = ?, peak = ? WHERE id = ?", arguments: [lufs, peak, id])
        }
    }

    public func markPlayed(id: Int64, at date: Date = Date()) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE track SET playCount = playCount + 1, lastPlayed = ? WHERE id = ?",
                           arguments: [date, id])
            try db.execute(sql: "INSERT INTO playHistory (trackId, playedAt) SELECT id, ? FROM track WHERE id = ?", arguments: [date, id])
        }
    }

    /// Adds plays counted on a device; lastPlayed only moves forward.
    public func addPlays(id: Int64, count: Int, lastPlayed: Date?) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE track SET playCount = playCount + ?, lastPlayed = CASE WHEN ? IS NOT NULL AND (lastPlayed IS NULL OR lastPlayed < ?) THEN ? ELSE lastPlayed END WHERE id = ?",
                           arguments: [count, lastPlayed, lastPlayed, lastPlayed, id])
        }
    }

    public func markSkipped(id: Int64, at date: Date = Date()) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE track SET skipCount = skipCount + 1, lastSkipped = ? WHERE id = ?",
                           arguments: [date, id])
        }
    }

    // MARK: Playlists

    public func allPlaylists() throws -> [Playlist] {
        try dbQueue.read { try Playlist.order(Column("sortIndex"), Column("name")).fetchAll($0) }
    }

    @discardableResult
    public func createPlaylist(name: String, trackIds: [Int64] = []) throws -> Playlist {
        try dbQueue.write { db in
            var p = Playlist(name: name)
            p.sortIndex = (try Int.fetchOne(db, sql: "SELECT MAX(sortIndex) FROM playlist") ?? 0) + 1
            try p.insert(db)
            for (i, tid) in trackIds.enumerated() {
                var item = PlaylistItem(playlistId: p.id!, trackId: tid, position: i)
                try item.insert(db)
            }
            return p
        }
    }

    public func renamePlaylist(id: Int64, to name: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE playlist SET name = ? WHERE id = ?", arguments: [name, id])
        }
    }

    /// Deletes a playlist; for a folder, everything inside it goes too.
    public func deletePlaylist(id: Int64) throws {
        let all = try allPlaylists()
        let doomed = [id] + PlaylistResolver.descendants(of: id, in: all)
        _ = try dbQueue.write { db in try Playlist.deleteAll(db, keys: doomed) }
    }

    @discardableResult
    public func createFolder(name: String, parentId: Int64? = nil) throws -> Playlist {
        try dbQueue.write { db in
            var p = Playlist(name: name)
            p.sortIndex = (try Int.fetchOne(db, sql: "SELECT MAX(sortIndex) FROM playlist") ?? 0) + 1
            p.isFolder = true
            p.parentId = parentId
            try p.insert(db)
            return p
        }
    }

    @discardableResult
    public func createSmartPlaylist(name: String, smart: SmartPlaylist, parentId: Int64? = nil) throws -> Playlist {
        try dbQueue.write { db in
            var p = Playlist(name: name)
            p.sortIndex = (try Int.fetchOne(db, sql: "SELECT MAX(sortIndex) FROM playlist") ?? 0) + 1
            p.parentId = parentId
            p.smart = smart
            try p.insert(db)
            return p
        }
    }

    public func updateSmartPlaylist(id: Int64, smart: SmartPlaylist) throws {
        try dbQueue.write { db in
            guard var p = try Playlist.fetchOne(db, key: id), !p.isFolder else { return }
            p.smart = smart
            try p.update(db)
        }
    }

    /// Moves a playlist/folder into a folder (nil = top level). Refuses cycles and non-folder parents.
    @discardableResult
    public func movePlaylist(id: Int64, toParent parent: Int64?) throws -> Bool {
        let all = try allPlaylists()
        guard PlaylistResolver.canMove(id, toParent: parent, in: all) else { return false }
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE playlist SET parentId = ? WHERE id = ?", arguments: [parent, id])
        }
        return true
    }

    public func trackIds(inPlaylist id: Int64) throws -> [Int64] {
        try dbQueue.read { db in
            try Int64.fetchAll(db, sql: "SELECT trackId FROM playlistItem WHERE playlistId = ? ORDER BY position",
                               arguments: [id])
        }
    }

    /// Stored contents of every playlist, in order.
    public func allPlaylistContents() throws -> [Int64: [Int64]] {
        try dbQueue.read { db in
            var out: [Int64: [Int64]] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT playlistId, trackId FROM playlistItem ORDER BY playlistId, position") {
                out[row["playlistId"], default: []].append(row["trackId"])
            }
            return out
        }
    }

    public func addTracks(_ ids: [Int64], toPlaylist pid: Int64) throws {
        try dbQueue.write { db in
            var pos = (try Int.fetchOne(db, sql: "SELECT MAX(position) FROM playlistItem WHERE playlistId = ?",
                                        arguments: [pid]) ?? -1) + 1
            for tid in ids {
                var item = PlaylistItem(playlistId: pid, trackId: tid, position: pos)
                try item.insert(db)
                pos += 1
            }
        }
    }

    /// Replace a playlist's contents with the given order (used for removal and reordering).
    public func setTracks(_ ids: [Int64], inPlaylist pid: Int64) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM playlistItem WHERE playlistId = ?", arguments: [pid])
            for (i, tid) in ids.enumerated() {
                var item = PlaylistItem(playlistId: pid, trackId: tid, position: i)
                try item.insert(db)
            }
        }
    }
}

// MARK: Undo support

/// Playlists (with any folder contents) and their items, captured so they can be put back.
public struct PlaylistSnapshot {
    public var playlists: [Playlist]
    public var items: [PlaylistItem]
    public init(playlists: [Playlist], items: [PlaylistItem]) { self.playlists = playlists; self.items = items }
}

extension LibraryDatabase {
    /// Captures the given playlists, everything inside folders among them, and their items.
    public func snapshotPlaylists(ids: [Int64]) throws -> PlaylistSnapshot {
        let all = try allPlaylists()
        var wanted = Set(ids)
        for id in ids { wanted.formUnion(PlaylistResolver.descendants(of: id, in: all)) }
        return try dbQueue.read { db in
            let items = try PlaylistItem.filter(wanted.contains(Column("playlistId"))).order(Column("playlistId"), Column("position")).fetchAll(db)
            return PlaylistSnapshot(playlists: all.filter { $0.id.map(wanted.contains) ?? false }, items: items)
        }
    }

    /// Puts a snapshot back: playlists are re-created (or reverted) with their original ids, and their items replaced.
    /// Items whose track no longer exists are dropped.
    public func restore(_ snap: PlaylistSnapshot) throws {
        try dbQueue.write { db in
            for var p in snap.playlists { try p.save(db) }
            let pids = snap.playlists.compactMap(\.id)
            for pid in pids { try db.execute(sql: "DELETE FROM playlistItem WHERE playlistId = ?", arguments: [pid]) }
            let live = Set(try Int64.fetchAll(db, sql: "SELECT id FROM track"))
            for var item in snap.items where live.contains(item.trackId) { try item.insert(db) }
        }
    }

    /// Playlist items that point at any of these tracks (captured before deleting them).
    public func playlistItems(forTracks ids: [Int64]) throws -> [PlaylistItem] {
        try dbQueue.read { db in try PlaylistItem.filter(ids.contains(Column("trackId"))).fetchAll(db) }
    }

    /// Re-inserts removed tracks (keeping their ids) and their playlist items.
    public func restoreTracks(_ tracks: [Track], items: [PlaylistItem]) throws {
        try dbQueue.write { db in
            for var t in tracks { try t.insert(db) }
            let playlists = Set(try Int64.fetchAll(db, sql: "SELECT id FROM playlist"))
            for var i in items where playlists.contains(i.playlistId) { try i.insert(db) }
        }
    }

    /// Playlist ids → ordered items, for the library XML writer and exports.
    public func replacePlaylist(_ p: Playlist) throws {
        try dbQueue.write { db in var p = p; try p.save(db) }
    }
}
