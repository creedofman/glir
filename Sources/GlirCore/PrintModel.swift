import Foundation

public enum PrintStyle: Int, CaseIterable {
    case jewelCase, songList, albumList
    public var displayName: String {
        switch self {
        case .jewelCase: return "CD Jewel Case Insert"
        case .songList: return "Song List"
        case .albumList: return "Album List"
        }
    }
}

public struct PrintAlbum {
    public var title: String
    public var artist: String
    public var year: Int?
    public var tracks: [Track]
    public init(title: String, artist: String, year: Int?, tracks: [Track]) {
        self.title = title; self.artist = artist; self.year = year; self.tracks = tracks
    }
    public var duration: Double { tracks.reduce(0) { $0 + $1.duration } }
}

/// What gets printed, independent of any drawing code.
public enum PrintModel {
    /// Groups songs by album (album artist + album), ordered like the library; songs by disc then track number.
    public static func albums(_ tracks: [Track]) -> [PrintAlbum] {
        let groups = Dictionary(grouping: tracks, by: { albumKey($0) })
        return groups.values.map { g in
            let sorted = g.sorted { a, b in
                if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return (a.discNumber ?? 1) < (b.discNumber ?? 1) }
                if (a.trackNumber ?? 0) != (b.trackNumber ?? 0) { return (a.trackNumber ?? 0) < (b.trackNumber ?? 0) }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
            let f = sorted[0]
            return PrintAlbum(title: f.album.isEmpty ? "Unknown Album" : f.album, artist: f.effectiveAlbumArtist,
                              year: sorted.compactMap(\.year).min(), tracks: sorted)
        }.sorted { a, b in
            if a.artist != b.artist { return a.artist.localizedStandardCompare(b.artist) == .orderedAscending }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    /// One insert per album, or a single "mix" insert (titled `listName`) when the songs aren't one album.
    public static func jewelCases(_ tracks: [Track], listName: String) -> [PrintAlbum] {
        let a = albums(tracks)
        if a.count <= 1 { return a }
        let ordered = tracks   // a playlist keeps its own order
        return [PrintAlbum(title: listName, artist: Set(a.map(\.artist)).count == 1 ? a[0].artist : "Various Artists",
                           year: nil, tracks: ordered)]
    }

    /// The distinct albums whose covers make up the front of a mix insert (at most `limit`).
    public static func coverAlbums(_ tracks: [Track], limit: Int = 9) -> [Track] {
        var seen = Set<String>(), out: [Track] = []
        for t in tracks where t.hasArtwork && seen.insert(albumKey(t)).inserted { out.append(t); if out.count == limit { break } }
        return out
    }

    /// Splits `items` into pages where the first page holds `first` items and later pages `rest`.
    public static func paginate<T>(_ items: [T], first: Int, rest: Int) -> [[T]] {
        guard !items.isEmpty else { return [[]] }
        var pages: [[T]] = [], i = 0
        var cap = max(1, first)
        while i < items.count {
            pages.append(Array(items[i..<min(items.count, i + cap)]))
            i += cap
            cap = max(1, rest)
        }
        return pages
    }

    /// Packs blocks of the given heights into pages of `pageHeight`, in order; an oversize block gets a page of its own.
    public static func paginateBlocks(heights: [Double], firstPageHeight: Double, pageHeight: Double) -> [[Int]] {
        var pages: [[Int]] = [[]]
        var room = firstPageHeight
        for (i, h) in heights.enumerated() {
            if h > room && !pages[pages.count - 1].isEmpty { pages.append([]); room = pageHeight }
            pages[pages.count - 1].append(i)
            room -= h
        }
        return pages
    }

    /// "1:02:03" / "4:05".
    public static func time(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
