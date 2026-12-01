import Foundation

/// Writes an "iTunes Music Library.xml"-compatible property list.
public enum ITunesXML {
    public struct PlaylistEntry {
        public var playlist: Playlist
        public var trackIds: [Int64]
        public init(playlist: Playlist, trackIds: [Int64]) { self.playlist = playlist; self.trackIds = trackIds }
    }

    public static func fileURLString(_ url: URL) -> String {
        let escaped = url.path.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "!$&'()*+,-./0123456789:=@ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghijklmnopqrstuvwxyz~")) ?? url.path
        return "file://localhost" + escaped
    }

    public static func kind(of t: Track) -> String {
        if t.isAudiobook { return "Audiobook" }
        switch t.fileExtension {
        case "mp3": return "MPEG audio file"
        case "m4a", "m4b", "aac": return "AAC audio file"
        case "wav": return "WAV audio file"
        case "aif", "aiff": return "AIFF audio file"
        default: return "Audio file"
        }
    }

    static func persistentID(_ n: Int64, salt: UInt64 = 0) -> String { String(format: "%016llX", UInt64(bitPattern: n) &* 0x9E3779B97F4A7C15 ^ salt) }

    public static func trackDict(_ t: Track, mediaRoot: URL) -> [String: Any] {
        var d: [String: Any] = [:]
        let id = Int(t.id ?? 0)
        d["Track ID"] = id
        d["Name"] = t.title
        if !t.artist.isEmpty { d["Artist"] = t.artist }
        if !t.albumArtist.isEmpty { d["Album Artist"] = t.albumArtist }
        if !t.composer.isEmpty { d["Composer"] = t.composer }
        if !t.album.isEmpty { d["Album"] = t.album }
        if !t.genre.isEmpty { d["Genre"] = t.genre }
        if !t.comment.isEmpty { d["Comments"] = t.comment }
        if !t.grouping.isEmpty { d["Grouping"] = t.grouping }
        d["Kind"] = kind(of: t)
        d["Size"] = Int(t.fileSize)
        d["Total Time"] = Int((t.duration * 1000).rounded())
        if let v = t.discNumber { d["Disc Number"] = v }
        if let v = t.discCount { d["Disc Count"] = v }
        if let v = t.trackNumber { d["Track Number"] = v }
        if let v = t.trackCount { d["Track Count"] = v }
        if let v = t.year { d["Year"] = v }
        if let v = t.bpm { d["BPM"] = v }
        d["Date Modified"] = t.dateModified
        d["Date Added"] = t.dateAdded
        if t.bitrate > 0 { d["Bit Rate"] = t.bitrate }
        if t.playCount > 0 { d["Play Count"] = t.playCount }
        if let v = t.lastPlayed { d["Play Date UTC"] = v }
        if t.skipCount > 0 { d["Skip Count"] = t.skipCount }
        if let v = t.lastSkipped { d["Skip Date"] = v }
        if t.rating > 0 { d["Rating"] = t.rating }
        if t.compilation { d["Compilation"] = true }
        if !t.enabled { d["Disabled"] = true }
        if t.isAudiobook { d["Audiobook"] = true }
        if t.volumeAdjustment != 0 { d["Volume Adjustment"] = Int((Double(t.volumeAdjustment) * 2.55).rounded()) }
        if let v = t.startTime { d["Start Time"] = Int(v * 1000) }
        if let v = t.stopTime { d["Stop Time"] = Int(v * 1000) }
        if !t.sortTitle.isEmpty { d["Sort Name"] = t.sortTitle }
        if !t.sortArtist.isEmpty { d["Sort Artist"] = t.sortArtist }
        if !t.sortAlbum.isEmpty { d["Sort Album"] = t.sortAlbum }
        if !t.sortAlbumArtist.isEmpty { d["Sort Album Artist"] = t.sortAlbumArtist }
        if !t.sortComposer.isEmpty { d["Sort Composer"] = t.sortComposer }
        d["Persistent ID"] = persistentID(Int64(id))
        d["Track Type"] = "File"
        d["Location"] = fileURLString(mediaRoot.appendingPathComponent(t.relativePath))
        return d
    }

    /// The whole library (`playlists` empty and `onlyTracksIn` nil) or a subset: only the tracks the given playlists use.
    public static func data(tracks: [Track], playlists: [PlaylistEntry], mediaRoot: URL, date: Date = Date()) throws -> Data {
        var trackDict: [String: Any] = [:]
        for t in tracks { if let id = t.id { trackDict[String(id)] = Self.trackDict(t, mediaRoot: mediaRoot) } }
        var pl: [[String: Any]] = []
        for e in playlists {
            let p = e.playlist
            let pid = p.id ?? 0
            var d: [String: Any] = ["Name": p.name, "Playlist ID": Int(pid), "Playlist Persistent ID": persistentID(pid, salt: 0xA5A5),
                                    "All Items": true]
            if let parent = p.parentId { d["Parent Persistent ID"] = persistentID(parent, salt: 0xA5A5) }
            if p.isFolder { d["Folder"] = true }
            if p.isSmart { d["Smart Info"] = Data(); d["Smart Criteria"] = Data() }
            if !p.isFolder { d["Playlist Items"] = e.trackIds.filter { trackDict[String($0)] != nil }.map { ["Track ID": Int($0)] } }
            pl.append(d)
        }
        let root: [String: Any] = [
            "Major Version": 1, "Minor Version": 1, "Date": date, "Application Version": "Glir",
            "Features": 5, "Show Content Ratings": true,
            "Music Folder": fileURLString(mediaRoot) + "/",
            "Library Persistent ID": persistentID(Int64(tracks.count), salt: 0x5A5A),
            "Tracks": trackDict, "Playlists": pl,
        ]
        return try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }

    /// Atomically writes the library XML.
    public static func write(tracks: [Track], playlists: [PlaylistEntry], mediaRoot: URL, to url: URL) throws {
        let data = try data(tracks: tracks, playlists: playlists, mediaRoot: mediaRoot)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
