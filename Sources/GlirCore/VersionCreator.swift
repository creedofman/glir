import Foundation

/// File ▸ Convert ▸ Create <Format> Version: re-encodes songs into another format, keeping tags and cover art.
public enum VersionCreator {
    public struct Outcome {
        public var created: [(original: Track, version: Track)] = []
        public var failures: [(Track, String)] = []
    }

    /// Creates one version. With `replace`, the original leaves the library (and goes to the Trash) and the
    /// new song takes its place in every playlist.
    @discardableResult
    public static func create(from t: Track, setting: EncoderSetting, importer: LibraryImporter, db: LibraryDatabase,
                              mediaRoot: URL, replace: Bool) async throws -> Track {
        let src = mediaRoot.appendingPathComponent(t.relativePath)
        guard FileManager.default.fileExists(atPath: src.path) else { throw CocoaError(.fileNoSuchFile) }
        let tag = t.makeTag(artwork: ArtworkReader.artwork(src))
        let saved = importer.encoder
        importer.encoder = setting
        defer { importer.encoder = saved }
        var v = try await importer.importOne(src, overrideTag: tag, kind: t.isAudiobook ? .audiobook : .music, forceConvert: true)
        v.rating = t.rating
        v.volumeAdjustment = t.volumeAdjustment
        v.eqPreset = t.eqPreset
        v.startTime = t.startTime; v.stopTime = t.stopTime
        v.skipWhenShuffling = t.skipWhenShuffling
        v.rememberPosition = t.rememberPosition
        v.bookmark = t.bookmark
        v.enabled = t.enabled
        if v.loudness == nil { v.loudness = t.loudness; v.peak = t.peak }
        if replace {
            v.playCount = t.playCount; v.lastPlayed = t.lastPlayed
            v.skipCount = t.skipCount; v.lastSkipped = t.lastSkipped
            v.dateAdded = t.dateAdded
        }
        try db.update(v)
        if replace, let oldID = t.id, let newID = v.id {
            let pids = Set(try db.playlistItems(forTracks: [oldID]).map(\.playlistId))
            for pid in pids {
                let ids = try db.trackIds(inPlaylist: pid).map { $0 == oldID ? newID : $0 }
                try db.setTracks(ids, inPlaylist: pid)
            }
            try db.deleteTracks(ids: [oldID])
            try? FileManager.default.trashItem(at: src, resultingItemURL: nil)
        }
        return v
    }

    public static func createAll(_ tracks: [Track], setting: EncoderSetting, importer: LibraryImporter, db: LibraryDatabase,
                                 mediaRoot: URL, replace: Bool, progress: (Int, Int, String) -> Void = { _, _, _ in }) async -> Outcome {
        var out = Outcome()
        for (i, t) in tracks.enumerated() {
            progress(i + 1, tracks.count, t.title)
            do { out.created.append((t, try await create(from: t, setting: setting, importer: importer, db: db, mediaRoot: mediaRoot, replace: replace))) }
            catch { out.failures.append((t, error.localizedDescription)) }
        }
        return out
    }
}
