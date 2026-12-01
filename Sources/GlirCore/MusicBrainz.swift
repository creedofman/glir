import Foundation

// MARK: - API models (only the fields Glir uses)

public struct MBArtistCredit: Decodable, Hashable {
    public var name: String
    public var joinphrase: String?
}

public struct MBTag: Decodable, Hashable {
    public var name: String
    public var count: Int?
}

public struct MBReleaseGroup: Decodable, Hashable {
    public var id: String
    public var title: String?
    public var primaryType: String?
    public var firstReleaseDate: String?
    public var genres: [MBTag]?
    public var tags: [MBTag]?
    enum CodingKeys: String, CodingKey {
        case id, title, genres, tags
        case primaryType = "primary-type"
        case firstReleaseDate = "first-release-date"
    }
}

public struct MBRecordingRef: Decodable, Hashable {
    public var id: String
    public var title: String?
    public var genres: [MBTag]?
}

public struct MBTrack: Decodable, Hashable {
    public var id: String
    public var position: Int?
    public var number: String?
    public var title: String
    public var length: Int?
    public var artistCredit: [MBArtistCredit]?
    public var recording: MBRecordingRef?
    enum CodingKeys: String, CodingKey {
        case id, position, number, title, length, recording
        case artistCredit = "artist-credit"
    }
}

public struct MBMedium: Decodable, Hashable {
    public var position: Int?
    public var format: String?
    public var trackCount: Int?
    public var trackOffset: Int?
    public var tracks: [MBTrack]?
    public var track: [MBTrack]?          // recording-search results use "track"
    enum CodingKeys: String, CodingKey {
        case position, format, tracks, track
        case trackCount = "track-count"
        case trackOffset = "track-offset"
    }
}

public struct MBCoverArtArchive: Decodable, Hashable {
    public var front: Bool?
    public var artwork: Bool?
}

public struct MBRelease: Decodable, Hashable {
    public var id: String
    public var score: Int?
    public var title: String
    public var status: String?
    public var date: String?
    public var country: String?
    public var trackCount: Int?
    public var artistCredit: [MBArtistCredit]?
    public var releaseGroup: MBReleaseGroup?
    public var media: [MBMedium]?
    public var genres: [MBTag]?
    public var tags: [MBTag]?
    public var coverArtArchive: MBCoverArtArchive?
    enum CodingKeys: String, CodingKey {
        case id, score, title, status, date, country, media, genres, tags
        case trackCount = "track-count"
        case artistCredit = "artist-credit"
        case releaseGroup = "release-group"
        case coverArtArchive = "cover-art-archive"
    }
}

public struct MBRecording: Decodable, Hashable {
    public var id: String
    public var score: Int?
    public var title: String
    public var length: Int?
    public var artistCredit: [MBArtistCredit]?
    public var releases: [MBRelease]?
    enum CodingKeys: String, CodingKey {
        case id, score, title, length, releases
        case artistCredit = "artist-credit"
    }
}

struct MBReleaseSearch: Decodable { var releases: [MBRelease] }
struct MBRecordingSearch: Decodable { var recordings: [MBRecording] }

public func joinedCredit(_ ac: [MBArtistCredit]?) -> String {
    (ac ?? []).map { $0.name + ($0.joinphrase ?? "") }.joined()
}

/// A track on a release, flattened across discs.
public struct ReleaseTrack: Hashable {
    public var discNumber: Int
    public var discCount: Int
    public var trackNumber: Int
    public var trackCount: Int
    public var title: String
    public var artist: String
    public var length: Double?
    public var recordingId: String?
}

public extension MBRelease {
    var artist: String { joinedCredit(artistCredit) }
    var isVariousArtists: Bool { artist.lowercased() == "various artists" }

    /// Original release year (release group's first date) when known, else this release's date.
    var year: Int? {
        let s = releaseGroup?.firstReleaseDate?.isEmpty == false ? releaseGroup?.firstReleaseDate : date
        return s.flatMap { $0.count >= 4 ? Int($0.prefix(4)) : nil }
    }

    var formatSummary: String {
        let fmts = (media ?? []).compactMap(\.format)
        guard let first = fmts.first else { return "" }
        return fmts.count > 1 && Set(fmts).count == 1 ? "\(fmts.count)×\(first)" : Set(fmts).sorted().joined(separator: "+")
    }

    /// Most-voted genre from the release, its release group, or its tags, in Title Case.
    var bestGenre: String? {
        let pool = (genres ?? []) + (releaseGroup?.genres ?? [])
        let pick = pool.max { ($0.count ?? 0) < ($1.count ?? 0) }
            ?? ((tags ?? []) + (releaseGroup?.tags ?? [])).filter { ($0.count ?? 0) > 0 }.max { ($0.count ?? 0) < ($1.count ?? 0) }
        return pick.map { $0.name.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ") }
    }

    var flatTracks: [ReleaseTrack] {
        let discs = media ?? []
        var out: [ReleaseTrack] = []
        for (i, m) in discs.enumerated() {
            let list = m.tracks ?? m.track ?? []
            for (j, t) in list.enumerated() {
                let credit = joinedCredit(t.artistCredit)
                out.append(ReleaseTrack(discNumber: m.position ?? i + 1, discCount: discs.count,
                                        trackNumber: t.position ?? j + 1, trackCount: m.trackCount ?? list.count,
                                        title: t.title, artist: credit.isEmpty ? artist : credit,
                                        length: t.length.map { Double($0) / 1000 }, recordingId: t.recording?.id))
            }
        }
        return out
    }
}

// MARK: - Client

public enum MusicBrainzError: Error, LocalizedError {
    case busy, http(Int), badResponse
    public var errorDescription: String? {
        switch self {
        case .busy: return "MusicBrainz is busy right now. Try again in a minute."
        case .http(let c): return "MusicBrainz returned HTTP \(c)."
        case .badResponse: return "MusicBrainz sent a response Glir couldn't read."
        }
    }
}

/// MusicBrainz web service client. Respects the 1 request/second rule and retries when the server is busy.
public actor MusicBrainzClient {
    public static let shared = MusicBrainzClient()
    static let userAgent = "Glir/0.1 (personal music manager for macOS)"
    public static let userAgentString = userAgent
    private let session: URLSession
    private var nextSlot = Date.distantPast
    private var releaseCache: [String: MBRelease] = [:]
    private var coverCache: [String: Data] = [:]

    public init(session: URLSession = .shared) { self.session = session }

    private func waitForSlot() async {
        let now = Date()
        let slot = max(now, nextSlot)
        nextSlot = slot.addingTimeInterval(1.1)
        let wait = slot.timeIntervalSince(now)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }

    private func get(_ path: String, _ query: [URLQueryItem]) async throws -> Data {
        var c = URLComponents(string: "https://musicbrainz.org/ws/2/" + path)!
        c.queryItems = query + [URLQueryItem(name: "fmt", value: "json")]
        var req = URLRequest(url: c.url!)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        for attempt in 0..<5 {
            await waitForSlot()
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 { return data }
            if code == 503 || code == 429 {
                try? await Task.sleep(nanoseconds: UInt64(1.5 * Double(attempt + 1) * 1_000_000_000))
                continue
            }
            throw MusicBrainzError.http(code)
        }
        throw MusicBrainzError.busy
    }

    /// Escapes a value for MusicBrainz's Lucene query syntax and wraps it in quotes.
    static func phrase(_ s: String) -> String {
        var out = ""
        for ch in s where ch != "\n" {
            if "\\\"".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return "\"" + out + "\""
    }

    public func searchReleases(artist: String, album: String, limit: Int = 15) async throws -> [MBRelease] {
        var q = "release:" + Self.phrase(album)
        if !artist.isEmpty { q += " AND artist:" + Self.phrase(artist) }
        let data = try await get("release/", [URLQueryItem(name: "query", value: q), URLQueryItem(name: "limit", value: String(limit))])
        do { return try JSONDecoder().decode(MBReleaseSearch.self, from: data).releases } catch { throw MusicBrainzError.badResponse }
    }

    public func searchRecordings(artist: String, title: String, limit: Int = 15) async throws -> [MBRecording] {
        var q = "recording:" + Self.phrase(title)
        if !artist.isEmpty { q += " AND artist:" + Self.phrase(artist) }
        let data = try await get("recording/", [URLQueryItem(name: "query", value: q), URLQueryItem(name: "limit", value: String(limit))])
        do { return try JSONDecoder().decode(MBRecordingSearch.self, from: data).recordings } catch { throw MusicBrainzError.badResponse }
    }

    /// Full release with track list, artist credits, genres and release group.
    public func release(id: String) async throws -> MBRelease {
        if let r = releaseCache[id] { return r }
        let data = try await get("release/" + id, [URLQueryItem(name: "inc", value: Self.releaseIncludes)])
        guard let r = try? JSONDecoder().decode(MBRelease.self, from: data) else { throw MusicBrainzError.badResponse }
        releaseCache[id] = r
        return r
    }

    static let releaseIncludes = "recordings+artist-credits+genres+tags+release-groups"

    /// Releases matching a CD: exact Disc ID first, then a fuzzy TOC match.
    public func releases(forDisc toc: CDTOC) async throws -> [MBRelease] {
        struct Resp: Decodable { var releases: [MBRelease]? }
        let path = "discid/" + toc.musicBrainzDiscID
        do {
            let data = try await get(path, [URLQueryItem(name: "toc", value: toc.tocParameter),
                                            URLQueryItem(name: "inc", value: Self.releaseIncludes)])
            let r = (try? JSONDecoder().decode(Resp.self, from: data))?.releases ?? []
            for rel in r where rel.media?.first?.tracks != nil { releaseCache[rel.id] = rel }
            return r
        } catch MusicBrainzError.http(404) {
            return []
        }
    }

    public struct RecordingDetail: Decodable {
        public var id: String
        public var title: String
        public var length: Int?
        public var artistCredit: [MBArtistCredit]?
        public var releases: [MBRelease]?
        enum CodingKeys: String, CodingKey { case id, title, length, releases; case artistCredit = "artist-credit" }
    }

    /// A recording with the releases it appears on (each with its release group).
    public func recording(id: String) async throws -> RecordingDetail {
        let data = try await get("recording/" + id, [URLQueryItem(name: "inc", value: "releases+artist-credits+release-groups+media")])
        guard let r = try? JSONDecoder().decode(RecordingDetail.self, from: data) else { throw MusicBrainzError.badResponse }
        return r
    }

    /// All releases in a release group (editions of one album).
    public func releases(inGroup id: String) async throws -> [MBRelease] {
        let data = try await get("release/", [URLQueryItem(name: "release-group", value: id),
                                              URLQueryItem(name: "inc", value: "artist-credits+release-groups+media"),
                                              URLQueryItem(name: "limit", value: "50")])
        guard let r = try? JSONDecoder().decode(MBReleaseSearch.self, from: data) else { throw MusicBrainzError.badResponse }
        return r.releases
    }

    /// Front cover from the Cover Art Archive (500 px), falling back to the release group's cover.
    public func coverArt(releaseId: String, releaseGroupId: String?) async -> Data? {
        if let d = coverCache[releaseId] { return d }
        var urls = ["https://coverartarchive.org/release/\(releaseId)/front-500"]
        if let rg = releaseGroupId { urls.append("https://coverartarchive.org/release-group/\(rg)/front-500") }
        for u in urls {
            var req = URLRequest(url: URL(string: u)!)
            req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 30
            if let (data, resp) = try? await session.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200, data.count > 1000 {
                coverCache[releaseId] = data
                return data
            }
        }
        return nil
    }
}

// MARK: - Matching

public struct LookupOptions: Equatable {
    public var titles = true
    public var artists = true
    public var album = true
    public var year = true
    public var genre = true
    public var numbers = true
    public var artwork = true
    public init() {}
}

public enum LookupMatcher {
    public static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let kept = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// 0…1 similarity (Levenshtein ratio on normalized strings).
    public static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(normalize(a)), y = Array(normalize(b))
        if x.isEmpty || y.isEmpty { return 0 }
        if x == y { return 1 }
        var prev = Array(0...y.count), cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    /// Pairs each local track (by index) with a release track (by index). Unmatched tracks are absent.
    /// `hints` maps a local index to a MusicBrainz recording id (from audio fingerprinting): those pair up first.
    public static func map(local: [Track], release: [ReleaseTrack], hints: [Int: String] = [:]) -> [Int: Int] {
        var pairs: [(Double, Int, Int)] = []
        for (i, l) in local.enumerated() {
            for (j, r) in release.enumerated() {
                var s = similarity(l.title, r.title) * 3
                if let h = hints[i], h == r.recordingId { s += 10 }
                if let n = l.trackNumber, n == r.trackNumber, (l.discNumber ?? r.discNumber) == r.discNumber
                    || (l.discNumber == nil && r.discCount == 1) { s += 2.5 }
                if l.duration > 0, let len = r.length {
                    let d = abs(l.duration - len)
                    s += d <= 2 ? 2 : d <= 6 ? 1 : d <= 15 ? 0.3 : -1
                }
                if s >= 2 { pairs.append((s, i, j)) }
            }
        }
        pairs.sort { $0.0 > $1.0 }
        var usedL = Set<Int>(), usedR = Set<Int>(), out: [Int: Int] = [:]
        for (_, i, j) in pairs where !usedL.contains(i) && !usedR.contains(j) {
            out[i] = j; usedL.insert(i); usedR.insert(j)
        }
        return out
    }

    /// Ranks a search result before its full track list is fetched.
    public static func roughScore(_ r: MBRelease, local: [Track]) -> Double {
        var s = Double(r.score ?? 0) / 100 * 3
        let n = r.trackCount ?? (r.media ?? []).reduce(0) { $0 + ($1.trackCount ?? 0) }
        if n == local.count { s += 2 } else if n > local.count { s += max(0, 1 - Double(n - local.count) / 10) } else { s -= 1 }
        if r.status == "Official" { s += 0.5 }
        if (r.media ?? []).contains(where: { $0.format == "CD" || $0.format == "Digital Media" }) { s += 0.3 }
        if r.releaseGroup?.primaryType == "Album" { s += 0.3 }
        if let album = local.first?.album, !album.isEmpty { s += similarity(album, r.title) }
        return s
    }

    /// Fraction of local tracks that found a partner (0…1).
    public static func coverage(_ mapping: [Int: Int], localCount: Int) -> Double {
        localCount == 0 ? 0 : Double(mapping.count) / Double(localCount)
    }

    /// Per-track edits for the matched tracks, honoring the chosen options.
    public static func edits(local: [Track], release: MBRelease, mapping: [Int: Int], options o: LookupOptions,
                             artwork: Data?) -> [(Track, TrackEdit)] {
        let rts = release.flatTracks
        return mapping.keys.sorted().compactMap { i in
            guard let j = mapping[i], rts.indices.contains(j) else { return nil }
            let rt = rts[j]
            var e = TrackEdit()
            if o.titles { e.title = rt.title }
            if o.artists {
                e.artist = rt.artist
                e.albumArtist = release.artist
                e.compilation = release.isVariousArtists
            }
            if o.album { e.album = release.title }
            if o.year, let y = release.year { e.year = .some(y) }
            if o.genre, let g = release.bestGenre { e.genre = g }
            if o.numbers {
                e.trackNumber = .some(rt.trackNumber)
                e.trackCount = .some(rt.trackCount)
                e.discNumber = .some(rt.discNumber)
                e.discCount = .some(rt.discCount)
            }
            if o.artwork, let art = artwork { e.artwork = .set(art) }
            return (local[i], e)
        }
    }

    /// Groups tracks into albums (album artist + album); tracks without an album stand alone.
    public static func albumGroups(_ tracks: [Track]) -> [[Track]] {
        var order: [String] = []
        var groups: [String: [Track]] = [:]
        for t in tracks {
            let key = t.album.isEmpty ? "single:\(t.id ?? 0)" : (t.effectiveAlbumArtist + "\u{1}" + t.album).lowercased()
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(t)
        }
        return order.map { groups[$0]!.sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0) } }
    }
}
