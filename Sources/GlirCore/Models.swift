import Foundation
import GRDB

/// A song in the library. Files live under `LibraryPaths.media`; `relativePath` is relative to it.
public struct Track: Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "track"

    public var id: Int64?
    public var relativePath: String
    public var title: String = ""
    public var artist: String = ""
    public var albumArtist: String = ""
    public var album: String = ""
    public var genre: String = ""
    public var composer: String = ""
    public var comment: String = ""
    public var year: Int?
    public var trackNumber: Int?
    public var trackCount: Int?
    public var discNumber: Int?
    public var discCount: Int?
    public var compilation: Bool = false
    public var duration: Double = 0
    public var bitrate: Int = 0          // kbps (approximate for VBR)
    public var fileSize: Int64 = 0
    public var hasArtwork: Bool = false
    public var rating: Int = 0           // 0–100, 20 per star (iTunes convention)
    public var playCount: Int = 0
    public var lastPlayed: Date?
    public var skipCount: Int = 0
    public var lastSkipped: Date?
    public var dateAdded: Date = Date()
    public var dateModified: Date = Date()
    public var enabled: Bool = true      // the classic iTunes checkbox
    public var mediaKind: String = "music"   // "music", "audiobook" or "podcast"
    /// Audiobooks: where playback stopped (seconds), for resume.
    public var bookmark: Double = 0
    /// Sound Check: integrated loudness (LUFS) and true peak (dBFS); nil until analysed.
    public var loudness: Double?
    public var peak: Double?
    /// Per-song options (Get Info ▸ Options).
    public var volumeAdjustment: Int = 0      // -100...+100 percent
    public var startTime: Double?
    public var stopTime: Double?
    public var skipWhenShuffling: Bool = false
    public var rememberPosition: Bool = false
    public var eqPreset: String = ""
    /// Sort overrides (iTunes "Sorting" tab); empty = derive from the name.
    public var sortTitle: String = ""
    public var sortArtist: String = ""
    public var sortAlbumArtist: String = ""
    public var sortAlbum: String = ""
    public var sortComposer: String = ""
    public var grouping: String = ""
    public var bpm: Int?
    public var lyrics: String = ""
    /// Audiobooks: series name and this book's number in it ("The Lord of the Rings", 1).
    public var series: String = ""
    public var seriesPart: Int?
    /// Audiobooks: who reads it (TXXX NARRATOR in MP3, `narrator` in MP4).
    public var narrator: String = ""

    public init(relativePath: String) { self.relativePath = relativePath }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    public var isAudiobook: Bool { mediaKind == MediaKind.audiobook }
    public var isPodcast: Bool { mediaKind == MediaKind.podcast }
    /// Spoken word (audiobooks and podcasts): resumes where it stopped and plays at the spoken-word speed.
    public var isSpoken: Bool { isAudiobook || isPodcast }
    /// Whether playback position is remembered (spoken word always; music when asked).
    public var remembersPosition: Bool { isSpoken || rememberPosition }
    public var fileExtension: String { (relativePath as NSString).pathExtension.lowercased() }

    /// Artist shown/sorted for album grouping: album artist, else artist.
    public var effectiveAlbumArtist: String {
        compilation ? "Various Artists" : (albumArtist.isEmpty ? artist : albumArtist)
    }

    public mutating func apply(_ tag: ID3Tag) {
        title = tag.title ?? title
        artist = tag.artist ?? ""
        albumArtist = tag.albumArtist ?? ""
        album = tag.album ?? ""
        genre = tag.genre ?? ""
        composer = tag.composer ?? ""
        comment = tag.comment ?? ""
        year = tag.year
        trackNumber = tag.trackNumber
        trackCount = tag.trackCount
        discNumber = tag.discNumber
        discCount = tag.discCount
        compilation = tag.compilation
        hasArtwork = tag.artwork != nil
        sortTitle = tag.sortTitle ?? ""; sortArtist = tag.sortArtist ?? ""
        sortAlbumArtist = tag.sortAlbumArtist ?? ""; sortAlbum = tag.sortAlbum ?? ""
        sortComposer = tag.sortComposer ?? ""
        grouping = tag.grouping ?? ""; bpm = tag.bpm; lyrics = tag.lyrics ?? ""
        narrator = tag.narrator ?? narrator
        if tag.series != nil || tag.seriesPart != nil { series = tag.series ?? ""; seriesPart = tag.seriesPart }
    }

    /// The tag that represents this track's metadata (artwork is supplied separately).
    public func makeTag(artwork: Data? = nil) -> ID3Tag {
        var t = ID3Tag()
        func n(_ s: String) -> String? { s.isEmpty ? nil : s }
        t.title = n(title); t.artist = n(artist); t.albumArtist = n(albumArtist)
        t.album = n(album); t.genre = n(genre); t.composer = n(composer); t.comment = n(comment)
        t.year = year; t.trackNumber = trackNumber; t.trackCount = trackCount
        t.discNumber = discNumber; t.discCount = discCount; t.compilation = compilation
        t.sortTitle = n(sortTitle); t.sortArtist = n(sortArtist); t.sortAlbumArtist = n(sortAlbumArtist)
        t.sortAlbum = n(sortAlbum); t.sortComposer = n(sortComposer)
        t.grouping = n(grouping); t.bpm = bpm; t.lyrics = n(lyrics)
        t.series = n(series); t.seriesPart = seriesPart; t.narrator = n(narrator)
        t.artwork = artwork
        return t
    }
}

public enum MediaKind {
    public static let music = "music"
    public static let audiobook = "audiobook"
    public static let podcast = "podcast"
}

/// Album grouping key (album artist + album), shared by the album views and audiobook sync.
public func albumKey(_ t: Track) -> String { t.effectiveAlbumArtist + " — " + t.album }

public struct Playlist: Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "playlist"
    public var id: Int64?
    public var name: String
    public var sortIndex: Int = 0
    public var dateCreated: Date = Date()
    /// Containing folder (nil = top level).
    public var parentId: Int64?
    public var isFolder: Bool = false
    /// JSON-encoded `SmartPlaylist`; nil for ordinary playlists and folders.
    public var smartRules: String?

    public init(name: String) { self.name = name }

    public var isSmart: Bool { smartRules != nil && !isFolder }
    public var smart: SmartPlaylist? {
        get { smartRules.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(SmartPlaylist.self, from: $0) } }
        set {
            smartRules = newValue.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
        }
    }
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public struct PlaylistItem: Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "playlistItem"
    public var id: Int64?
    public var playlistId: Int64
    public var trackId: Int64
    public var position: Int

    public init(playlistId: Int64, trackId: Int64, position: Int) {
        self.playlistId = playlistId; self.trackId = trackId; self.position = position
    }
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension Track {
    /// Fills the extended tag fields that are empty in the library from a file's tag
    /// (skipping any the pending edit is setting).
    mutating func fillMissing(from tag: ID3Tag, keeping edit: TrackEdit) {
        if sortTitle.isEmpty, edit.sortTitle == nil { sortTitle = tag.sortTitle ?? "" }
        if sortArtist.isEmpty, edit.sortArtist == nil { sortArtist = tag.sortArtist ?? "" }
        if sortAlbumArtist.isEmpty, edit.sortAlbumArtist == nil { sortAlbumArtist = tag.sortAlbumArtist ?? "" }
        if sortAlbum.isEmpty, edit.sortAlbum == nil { sortAlbum = tag.sortAlbum ?? "" }
        if sortComposer.isEmpty, edit.sortComposer == nil { sortComposer = tag.sortComposer ?? "" }
        if grouping.isEmpty, edit.grouping == nil { grouping = tag.grouping ?? "" }
        if bpm == nil, edit.bpm == nil { bpm = tag.bpm }
        if lyrics.isEmpty, edit.lyrics == nil { lyrics = tag.lyrics ?? "" }
        if narrator.isEmpty, edit.narrator == nil { narrator = tag.narrator ?? "" }
        if series.isEmpty, edit.series == nil { series = tag.series ?? ""; if seriesPart == nil, edit.seriesPart == nil { seriesPart = tag.seriesPart } }
    }
}
