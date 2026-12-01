import Foundation

/// Sort keys and comparison (iTunes rules): an explicit sort field wins; otherwise the name
/// with a leading "The " / "A " / "An " ignored.
public enum SortKey {
    public static func strip(_ s: String) -> String {
        let l = s.lowercased()
        for p in ["the ", "a ", "an "] where l.hasPrefix(p) {
            let rest = String(s.dropFirst(p.count))
            return rest.trimmingCharacters(in: .whitespaces).isEmpty ? s : rest
        }
        return s
    }
    static func pick(_ override: String, _ name: String) -> String { override.isEmpty ? strip(name) : override }

    public static func title(_ t: Track) -> String { pick(t.sortTitle, t.title) }
    public static func artist(_ t: Track) -> String { pick(t.sortArtist, t.artist) }
    public static func album(_ t: Track) -> String { pick(t.sortAlbum, t.album) }
    public static func composer(_ t: Track) -> String { pick(t.sortComposer, t.composer) }
    /// What albums are grouped and sorted under: Various Artists, the album artist, else the artist.
    public static func albumArtist(_ t: Track) -> String {
        if t.compilation { return "Various Artists" }
        if !t.albumArtist.isEmpty { return pick(t.sortAlbumArtist, t.albumArtist) }
        return pick(t.sortArtist, t.artist)
    }
    /// Sort key of a bare name (genres, browse items).
    public static func name(_ s: String) -> String { strip(s) }
}

public enum TrackSorting {
    public static func cmp(_ a: String, _ b: String) -> ComparisonResult {
        if a.isEmpty != b.isEmpty { return a.isEmpty ? .orderedDescending : .orderedAscending }   // blanks last
        return a.localizedStandardCompare(b)
    }
    public static func cmp<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }

    /// iTunes-style: sorting by artist groups albums, then disc/track order within each album.
    public static func compare(_ a: Track, _ b: Track, key: String) -> ComparisonResult {
        func albumOrder() -> ComparisonResult {
            var r = cmp(SortKey.album(a), SortKey.album(b)); if r != .orderedSame { return r }
            r = cmp(a.discNumber ?? 1, b.discNumber ?? 1); if r != .orderedSame { return r }
            r = cmp(a.trackNumber ?? 0, b.trackNumber ?? 0); if r != .orderedSame { return r }
            return cmp(SortKey.title(a), SortKey.title(b))
        }
        switch key {
        case "title": return cmp(SortKey.title(a), SortKey.title(b))
        case "artist":
            let r = cmp(SortKey.albumArtist(a), SortKey.albumArtist(b))
            return r != .orderedSame ? r : albumOrder()
        case "album": return albumOrder()
        case "duration": return cmp(a.duration, b.duration)
        case "trackNumber": return cmp(a.trackNumber ?? 0, b.trackNumber ?? 0)
        case "genre": let r = cmp(a.genre, b.genre); return r != .orderedSame ? r : compare(a, b, key: "artist")
        case "year": let r = cmp(a.year ?? 0, b.year ?? 0); return r != .orderedSame ? r : compare(a, b, key: "artist")
        case "rating": return cmp(a.rating, b.rating)
        case "playCount": return cmp(a.playCount, b.playCount)
        case "skipCount": return cmp(a.skipCount, b.skipCount)
        case "bitrate": return cmp(a.bitrate, b.bitrate)
        case "dateAdded": return cmp(a.dateAdded, b.dateAdded)
        case "albumArtist": return cmp(SortKey.albumArtist(a), SortKey.albumArtist(b))
        case "composer": return cmp(SortKey.composer(a), SortKey.composer(b))
        case "lastPlayed": return cmp(a.lastPlayed ?? .distantPast, b.lastPlayed ?? .distantPast)
        default: return .orderedSame
        }
    }
}

/// The Artists / Genres / Composers browse views.
public enum BrowseKind: Int, CaseIterable {
    case artists, genres, composers
    public var title: String { ["Artists", "Genres", "Composers"][rawValue] }
    public var allTitle: String { "All " + title }
    public var unknown: String { ["Unknown Artist", "Unknown Genre", "Unknown Composer"][rawValue] }

    func value(_ t: Track) -> String {
        switch self {
        case .artists: return t.effectiveAlbumArtist
        case .genres: return t.genre
        case .composers: return t.composer
        }
    }
    func sortKey(_ t: Track) -> String {
        switch self {
        case .artists: return SortKey.albumArtist(t)
        case .genres: return SortKey.name(t.genre)
        case .composers: return SortKey.composer(t)
        }
    }
}

public struct BrowseItem: Equatable {
    public var name: String      // "" = unknown
    public var count: Int        // songs
    public var albums: Int
}

public enum LibraryBrowse {
    /// Distinct items with song/album counts, sorted by sort key; unknown last.
    public static func items(_ kind: BrowseKind, in tracks: [Track]) -> [BrowseItem] {
        var map: [String: (key: String, songs: Int, albums: Set<String>)] = [:]
        for t in tracks {
            let v = kind.value(t)
            var e = map[v] ?? (kind.sortKey(t), 0, [])
            e.songs += 1; e.albums.insert(albumKey(t))
            map[v] = e
        }
        return map.map { BrowseItem(name: $0.key, count: $0.value.songs, albums: $0.value.albums.count) }
            .sorted { a, b in
                if a.name.isEmpty != b.name.isEmpty { return b.name.isEmpty }
                let ka = map[a.name]!.key, kb = map[b.name]!.key
                let r = TrackSorting.cmp(ka, kb)
                return r == .orderedSame ? a.name < b.name : r == .orderedAscending
            }
    }

    /// Songs of one item (nil = every item), ordered artist → album → disc/track.
    public static func tracks(_ kind: BrowseKind, item: String?, in tracks: [Track]) -> [Track] {
        let list = item.map { n in tracks.filter { kind.value($0) == n } } ?? tracks
        return list.sorted { TrackSorting.compare($0, $1, key: "artist") == .orderedAscending }
    }
}

/// iTunes' Column Browser: Genre | Artist | Album panes whose selections filter the song list.
public struct ColumnBrowserSelection: Codable, Equatable {
    public var genre: String?
    public var artist: String?
    public var album: String?
    public init(genre: String? = nil, artist: String? = nil, album: String? = nil) {
        self.genre = genre; self.artist = artist; self.album = album
    }

    public func filter(_ tracks: [Track]) -> [Track] {
        tracks.filter { t in
            (genre.map { t.genre == $0 } ?? true) && (artist.map { t.effectiveAlbumArtist == $0 } ?? true)
                && (album.map { t.album == $0 } ?? true)
        }
    }

    /// Entries for each pane, each limited by the panes to its left.
    public func genres(in tracks: [Track]) -> [BrowseItem] { LibraryBrowse.items(.genres, in: tracks) }
    public func artists(in tracks: [Track]) -> [BrowseItem] {
        LibraryBrowse.items(.artists, in: ColumnBrowserSelection(genre: genre).filter(tracks))
    }
    public func albums(in tracks: [Track]) -> [BrowseItem] {
        let list = ColumnBrowserSelection(genre: genre, artist: artist).filter(tracks)
        var map: [String: (key: String, songs: Int)] = [:]
        for t in list { var e = map[t.album] ?? (SortKey.album(t), 0); e.songs += 1; map[t.album] = e }
        return map.map { BrowseItem(name: $0.key, count: $0.value.songs, albums: 1) }.sorted {
            if $0.name.isEmpty != $1.name.isEmpty { return $1.name.isEmpty }
            let r = TrackSorting.cmp(map[$0.name]!.key, map[$1.name]!.key)
            return r == .orderedSame ? $0.name < $1.name : r == .orderedAscending
        }
    }

    /// Drops selections that no longer exist after the library or an earlier pane changed.
    public func normalized(in tracks: [Track]) -> ColumnBrowserSelection {
        var s = self
        if let g = s.genre, !genres(in: tracks).contains(where: { $0.name == g }) { s.genre = nil }
        if let a = s.artist, !s.artists(in: tracks).contains(where: { $0.name == a }) { s.artist = nil }
        if let al = s.album, !s.albums(in: tracks).contains(where: { $0.name == al }) { s.album = nil }
        return s
    }
}

/// Album ratings: the user's own, else the average of the songs' ratings.
public enum AlbumRating {
    public struct Value: Equatable { public var rating: Int; public var isComputed: Bool }

    /// `rating` is 0–100 in steps of 20; `isComputed` is true when derived from song ratings.
    public static func effective(stored: Int?, tracks: [Track]) -> Value {
        if let s = stored, s > 0 { return Value(rating: s, isComputed: false) }
        let rated = tracks.map(\.rating).filter { $0 > 0 }
        guard !rated.isEmpty else { return Value(rating: 0, isComputed: true) }
        let avg = Double(rated.reduce(0, +)) / Double(rated.count)
        return Value(rating: Int((avg / 20).rounded()) * 20, isComputed: true)
    }
}

/// Technical details shown on Get Info's File tab.
public struct AudioFileInfo: Equatable {
    public var sampleRate: Int?
    public var channels: Int?

    static let sampleRates: [[Int]] = [[11025, 12000, 8000], [], [22050, 24000, 16000], [44100, 48000, 32000]]   // by MPEG version bits
    public static func readMP3Header(_ bytes: [UInt8]) -> AudioFileInfo? {
        var i = 0
        while i + 4 <= bytes.count {
            if bytes[i] == 0xFF, bytes[i + 1] & 0xE0 == 0xE0 {
                let version = Int((bytes[i + 1] >> 3) & 3), layer = (bytes[i + 1] >> 1) & 3
                let sr = Int((bytes[i + 2] >> 2) & 3)
                if version != 1, layer != 0, sr < 3, !sampleRates[version].isEmpty {
                    return AudioFileInfo(sampleRate: sampleRates[version][sr], channels: (bytes[i + 3] >> 6) == 3 ? 1 : 2)
                }
            }
            i += 1
        }
        return nil
    }

    public static func read(url: URL) -> AudioFileInfo? {
        if url.pathExtension.lowercased() == "mp3", let fh = try? FileHandle(forReadingFrom: url) {
            defer { try? fh.close() }
            let head = [UInt8](fh.readData(ofLength: 10))
            var offset = 0
            if head.count == 10, head[0] == 0x49, head[1] == 0x44, head[2] == 0x33 { offset = 10 + ID3Reader.syncsafe(head, 6) }
            try? fh.seek(toOffset: UInt64(offset))
            return readMP3Header([UInt8](fh.readData(ofLength: 8192)))
        }
        guard let probe = ExternalTools.ffprobe,
              let r = try? ExternalTools.run(probe, ["-v", "error", "-select_streams", "a:0", "-show_entries",
                                                    "stream=sample_rate,channels", "-of", "csv=p=0", url.path]),
              r.status == 0 else { return nil }
        let parts = String(decoding: r.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",")
        guard parts.count >= 2 else { return nil }
        return AudioFileInfo(sampleRate: Int(parts[0]), channels: Int(parts[1]))
    }
}
