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
    public var mediaKind: String = "music"   // "music" or "audiobook"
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

    public init(relativePath: String) { self.relativePath = relativePath }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    public var isAudiobook: Bool { mediaKind == MediaKind.audiobook }
    /// Whether playback position is remembered (audiobooks always; music when asked).
    public var remembersPosition: Bool { isAudiobook || rememberPosition }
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
    }

    /// The tag that represents this track's metadata (artwork is supplied separately).
    public func makeTag(artwork: Data? = nil) -> ID3Tag {
        var t = ID3Tag()
        func n(_ s: String) -> String? { s.isEmpty ? nil : s }
        t.title = n(title); t.artist = n(artist); t.albumArtist = n(albumArtist)
        t.album = n(album); t.genre = n(genre); t.composer = n(composer); t.comment = n(comment)
        t.year = year; t.trackNumber = trackNumber; t.trackCount = trackCount
        t.discNumber = discNumber; t.discCount = discCount; t.compilation = compilation
        t.artwork = artwork
        return t
    }
}

public enum MediaKind {
    public static let music = "music"
    public static let audiobook = "audiobook"
}

/// Album grouping key (album artist + album), shared by the album views and audiobook sync.
public func albumKey(_ t: Track) -> String { t.effectiveAlbumArtist + " — " + t.album }

public struct Playlist: Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "playlist"
    public var id: Int64?
    public var name: String
    public var sortIndex: Int = 0
    public var dateCreated: Date = Date()

    public init(name: String) { self.name = name }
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
