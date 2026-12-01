import Foundation

/// Rockbox-style `.scrobbler.log` (AudioScrobbler portable player format 1.1):
/// `#AUDIOSCROBBLER/1.1` header lines, then tab-separated
/// artist, album, title, track number, seconds, `L`(isted)/`S`(kipped), unix time, MusicBrainz id.
/// Rockbox writes it as `/.scrobbler.log` (or `/.scrobbler-timeless.log` without a clock; time 0).
///
/// What the Innioasis Y2 does: Innioasis documents no play-count, history or scrobble log for it (its docs only
/// mention audiobook bookmarks), so the log exists only if the player runs Rockbox (or similar) with its
/// Last.fm scrobbler enabled. Glir looks for the usual file names and imports nothing when none is there.
public struct ScrobbleEntry: Equatable {
    public var artist: String
    public var album: String
    public var title: String
    public var trackNumber: Int?
    public var seconds: Int
    public var listened: Bool
    public var date: Date?          // nil when the player has no clock
}

public enum ScrobbleLog {
    public static let fileNames = [".scrobbler.log", ".scrobbler-timeless.log", ".rockbox/.scrobbler.log", ".rockbox/playback.log"]

    public static func parse(_ text: String) -> [ScrobbleEntry] {
        var out: [ScrobbleEntry] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("#") || line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let f = line.components(separatedBy: "\t")
            guard f.count >= 7 else { continue }
            let ts = Double(f[6].trimmingCharacters(in: .whitespaces)) ?? 0
            out.append(ScrobbleEntry(artist: f[0], album: f[1], title: f[2], trackNumber: Int(f[3]),
                                     seconds: Int(f[4]) ?? 0, listened: f[5].trimmingCharacters(in: .whitespaces) == "L",
                                     date: ts > 0 ? Date(timeIntervalSince1970: ts) : nil))
        }
        return out
    }

    /// Reads the first log found on a volume.
    public static func read(volume: URL) -> [ScrobbleEntry]? {
        for n in fileNames {
            let u = volume.appendingPathComponent(n)
            if let d = try? Data(contentsOf: u) { return parse(String(decoding: d, as: UTF8.self)) }
        }
        return nil
    }

    public struct Update: Equatable { public var trackId: Int64; public var plays: Int; public var lastPlayed: Date? }

    static func norm(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Play counts to add. `cursor` = entries already imported (the log only grows); a shorter log means it was reset.
    /// Returns the updates and the new cursor.
    public static func updates(entries: [ScrobbleEntry], cursor: Int, library: [Track]) -> (updates: [Update], cursor: Int) {
        let start = entries.count < cursor ? 0 : cursor
        var index: [String: [Track]] = [:]
        for t in library where t.id != nil { index[norm(t.artist) + "\u{1}" + norm(t.title), default: []].append(t) }
        var acc: [Int64: Update] = [:]
        for e in entries[start...] where e.listened {
            guard let cands = index[norm(e.artist) + "\u{1}" + norm(e.title)] else { continue }
            // several songs with the same artist/title: prefer the album, then the track number
            let t = cands.first { norm($0.album) == norm(e.album) && !e.album.isEmpty }
                ?? cands.first { $0.trackNumber == e.trackNumber && e.trackNumber != nil } ?? cands[0]
            var u = acc[t.id!] ?? Update(trackId: t.id!, plays: 0, lastPlayed: nil)
            u.plays += 1
            if let d = e.date, d > (u.lastPlayed ?? .distantPast) { u.lastPlayed = d }
            acc[t.id!] = u
        }
        return (acc.values.sorted { $0.trackId < $1.trackId }, entries.count)
    }
}
