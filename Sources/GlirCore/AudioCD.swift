import Foundation
import CryptoKit

/// The table of contents of an audio CD, as macOS exposes it in `/Volumes/<disc>/.TOC.plist`.
public struct CDTOC: Equatable {
    public var firstTrack: Int
    public var lastTrack: Int
    /// Lead-out position in sectors, MusicBrainz style (LBA + 150).
    public var leadout: Int
    /// Start of each audio track in sectors, MusicBrainz style (LBA + 150).
    public var offsets: [Int]

    public init(firstTrack: Int, lastTrack: Int, leadout: Int, offsets: [Int]) {
        self.firstTrack = firstTrack; self.lastTrack = lastTrack; self.leadout = leadout; self.offsets = offsets
    }

    /// MusicBrainz Disc ID: SHA-1 of the TOC, base64 with MusicBrainz's URL-safe alphabet.
    public var musicBrainzDiscID: String {
        var s = String(format: "%02X%02X%08X", firstTrack, lastTrack, leadout)
        for i in 0..<99 { s += String(format: "%08X", i < offsets.count ? offsets[i] : 0) }
        let digest = Insecure.SHA1.hash(data: Data(s.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: ".")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "-")
    }

    /// `toc` parameter for MusicBrainz fuzzy lookups.
    public var tocParameter: String {
        ([firstTrack, lastTrack, leadout] + offsets).map(String.init).joined(separator: " ")
    }

    /// Track lengths in seconds (75 sectors per second).
    public var durations: [Double] {
        offsets.enumerated().map { i, o in Double((i + 1 < offsets.count ? offsets[i + 1] : leadout) - o) / 75 }
    }

    /// Parses macOS's `.TOC.plist`. Data tracks (enhanced CDs) are excluded the way MusicBrainz expects.
    public static func read(volume: URL) -> CDTOC? {
        guard let data = try? Data(contentsOf: volume.appendingPathComponent(".TOC.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let sessions = plist["Sessions"] as? [[String: Any]], !sessions.isEmpty else { return nil }
        var audio: [(Int, Int)] = []          // (track number, start LBA)
        var firstDataAfterAudio: Int?
        var leadoutLBA: Int?
        for session in sessions {
            for t in (session["Track Array"] as? [[String: Any]]) ?? [] {
                guard let point = t["Point"] as? Int, let start = t["Start Block"] as? Int else { continue }
                if (t["Data"] as? Bool) == true {
                    if !audio.isEmpty, firstDataAfterAudio == nil { firstDataAfterAudio = start }
                } else {
                    audio.append((point, start))
                }
            }
            if leadoutLBA == nil, let lo = session["Leadout Block"] as? Int { leadoutLBA = lo }
        }
        guard !audio.isEmpty, var lo = leadoutLBA else { return nil }
        audio.sort { $0.0 < $1.0 }
        if let data = firstDataAfterAudio { lo = data - 11400 }   // enhanced CD: audio session ends before the gap
        return CDTOC(firstTrack: audio.first!.0, lastTrack: audio.last!.0, leadout: lo + 150,
                     offsets: audio.map { $0.1 + 150 })
    }

    /// Writes a `.TOC.plist` in macOS's format (used to simulate a disc in tests).
    public func plistData() throws -> Data {
        let tracks: [[String: Any]] = offsets.enumerated().map { i, o in
            ["Point": firstTrack + i, "Start Block": o - 150, "Data": false, "Session Number": 1]
        }
        let session: [String: Any] = ["First Track": firstTrack, "Last Track": lastTrack, "Leadout Block": leadout - 150,
                                      "Session Number": 1, "Track Array": tracks]
        return try PropertyListSerialization.data(fromPropertyList: ["Sessions": [session]], format: .xml, options: 0)
    }
}

/// A mounted audio CD: its TOC and the per-track AIFF files macOS presents.
public struct AudioCD {
    public var volume: URL
    public var name: String
    public var toc: CDTOC
    /// Track number → AIFF file ("1 Audio Track.aiff").
    public var files: [Int: URL]

    public static func open(_ volume: URL) -> AudioCD? {
        guard let toc = CDTOC.read(volume: volume) else { return nil }
        var files: [Int: URL] = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: volume.path)) ?? []
        for n in names where !n.hasPrefix(".") && ["aiff", "aif", "aifc"].contains((n as NSString).pathExtension.lowercased()) {
            if let num = Int(n.prefix { $0.isNumber }) { files[num] = volume.appendingPathComponent(n) }
        }
        return AudioCD(volume: volume, name: volume.lastPathComponent, toc: toc, files: files)
    }

    public var trackNumbers: [Int] { Array(toc.firstTrack...toc.lastTrack) }
}

/// One track's metadata for ripping.
public struct RipTrack {
    public var number: Int
    public var title: String
    public var artist: String
    public var include: Bool = true
    public init(number: Int, title: String, artist: String) { self.number = number; self.title = title; self.artist = artist }
}

/// Album-level metadata for ripping.
public struct RipAlbum {
    public var album = ""
    public var albumArtist = ""
    public var year: Int?
    public var genre = ""
    public var discNumber: Int?
    public var discCount: Int?
    public var compilation = false
    public var artwork: Data?
    public init() {}

    /// Builds album + per-track metadata from a MusicBrainz release, choosing the medium that matches the disc.
    public static func from(release r: MBRelease, discID: String?, trackCount: Int) -> (RipAlbum, [RipTrack]) {
        var a = RipAlbum()
        a.album = r.title
        a.albumArtist = r.artist
        a.year = r.year
        a.genre = r.bestGenre ?? ""
        a.compilation = r.isVariousArtists
        let all = r.flatTracks
        let discCount = all.first?.discCount ?? 1
        // pick the disc whose track count matches (first match), so multi-disc sets land on the right medium
        let discs = Dictionary(grouping: all, by: \.discNumber)
        let chosen = discs.keys.sorted().first { discs[$0]!.count == trackCount } ?? discs.keys.sorted().first ?? 1
        if discCount > 1 { a.discNumber = chosen; a.discCount = discCount }
        let tracks = (discs[chosen] ?? []).sorted { $0.trackNumber < $1.trackNumber }
            .map { RipTrack(number: $0.trackNumber, title: $0.title, artist: $0.artist) }
        return (a, tracks)
    }

    public func tag(for t: RipTrack, trackCount: Int) -> ID3Tag {
        var tag = ID3Tag()
        tag.title = t.title.isEmpty ? "Track \(t.number)" : t.title
        tag.artist = t.artist.isEmpty ? (albumArtist.isEmpty ? nil : albumArtist) : t.artist
        tag.albumArtist = albumArtist.isEmpty ? nil : albumArtist
        tag.album = album.isEmpty ? nil : album
        tag.year = year
        tag.genre = genre.isEmpty ? nil : genre
        tag.trackNumber = t.number
        tag.trackCount = trackCount
        tag.discNumber = discNumber
        tag.discCount = discCount
        tag.compilation = compilation
        tag.artwork = artwork
        return tag
    }
}
