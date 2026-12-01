import Foundation

/// Finds songs that appear more than once (File ▸ Show Duplicates).
public enum DuplicateFinder {
    /// Case-, accent- and spacing-insensitive form used for comparing names.
    public static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Groups of two or more songs with the same title and artist. `exact` also needs the same album and a
    /// duration within 2 seconds. Each group lists its best-quality copy first; groups are sorted by artist, title.
    public static func groups(_ tracks: [Track], exact: Bool) -> [[Track]] {
        var buckets: [String: [Track]] = [:]
        for t in tracks where !normalize(t.title).isEmpty {
            var key = normalize(t.title) + "\u{1}" + normalize(t.artist)
            if exact { key += "\u{1}" + normalize(t.album) }
            buckets[key, default: []].append(t)
        }
        var out: [[Track]] = []
        for (_, list) in buckets where list.count > 1 {
            if exact {
                var clusters: [[Track]] = []
                for t in list.sorted(by: { $0.duration < $1.duration }) {
                    if let first = clusters.last?.first, abs(t.duration - first.duration) <= 2 { clusters[clusters.count - 1].append(t) }
                    else { clusters.append([t]) }
                }
                out += clusters.filter { $0.count > 1 }
            } else {
                out.append(list)
            }
        }
        return out.map(ranked).sorted {
            let a = ($0[0].artist.lowercased(), $0[0].title.lowercased()), b = ($1[0].artist.lowercased(), $1[0].title.lowercased())
            return a < b
        }
    }

    /// Whether `a` is a better copy than `b`: higher bit rate, then larger file, then has artwork, then added earlier.
    public static func isBetter(_ a: Track, than b: Track) -> Bool {
        if a.bitrate != b.bitrate { return a.bitrate > b.bitrate }
        if a.fileSize != b.fileSize { return a.fileSize > b.fileSize }
        if a.hasArtwork != b.hasArtwork { return a.hasArtwork }
        if a.dateAdded != b.dateAdded { return a.dateAdded < b.dateAdded }
        return (a.id ?? 0) < (b.id ?? 0)
    }

    public static func ranked(_ group: [Track]) -> [Track] { group.sorted { isBetter($0, than: $1) } }
    public static func best(in group: [Track]) -> Track? { ranked(group).first }

    /// The copies to remove when keeping only the best one.
    public static func extras(in group: [Track]) -> [Track] { Array(ranked(group).dropFirst()) }
}
