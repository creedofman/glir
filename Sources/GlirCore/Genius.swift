import Foundation
import GRDB

// MARK: - Similarity engine

/// How much each signal counts toward "these two songs go together". Weights are relative.
public struct SimilarityWeights: Sendable, Equatable {
    public var genre = 3.0, artist = 4.0, albumArtist = 1.0, album = 1.0
    public var era = 2.0, tags = 2.0, coPlay = 4.0, rating = 1.0, similarArtist = 3.5
    public init() {}
    var total: Double { genre + artist + albumArtist + album + era + tags + coPlay + rating + similarArtist }
}

/// Signals that don't come from the two tracks alone.
public struct SimilarityContext: Sendable {
    /// Candidate id → 0...1 co-play strength with the seed.
    public var coPlay: [Int64: Double]
    /// Normalised artist name → 0...1 similarity to the seed's artist (cached ListenBrainz data).
    public var similarArtists: [String: Double]
    public init(coPlay: [Int64: Double] = [:], similarArtists: [String: Double] = [:]) {
        self.coPlay = coPlay; self.similarArtists = similarArtists
    }
}

public enum Similarity {
    /// Case/diacritic-insensitive key for comparing names.
    public static func norm(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let genreStop: Set<String> = ["and", "the", "music", "n", "&", "of"]
    /// Words of a genre ("Hard Rock/Metal" → hard, rock, metal).
    public static func genreTokens(_ g: String) -> Set<String> {
        Set(norm(g).split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !genreStop.contains($0) && $0.count > 1 })
    }

    /// Free-form tags: the Grouping and Comment fields split on , ; / |.
    public static func tags(_ t: Track) -> Set<String> {
        var out = Set<String>()
        for field in [t.grouping, t.comment] {
            for part in field.split(whereSeparator: { ",;/|".contains($0) }) {
                let s = norm(String(part))
                if s.count >= 2 && s.count <= 30 { out.insert(s) }
            }
        }
        return out
    }

    public static func genreScore(_ a: String, _ b: String) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if norm(a) == norm(b) { return 1 }
        let ta = genreTokens(a), tb = genreTokens(b)
        guard !ta.isEmpty, !tb.isEmpty else { return 0 }
        return Double(ta.intersection(tb).count) / Double(ta.union(tb).count)
    }

    /// 1 for the same year, falling to 0 at 20 years apart.
    public static func eraScore(_ a: Int?, _ b: Int?) -> Double {
        guard let a, let b, a > 0, b > 0 else { return 0 }
        return max(0, 1 - Double(abs(a - b)) / 20)
    }

    public static func tagScore(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }

    /// 0...1 similarity of `cand` to `seed`. Unrated songs count as a neutral 0.5 for the rating signal.
    public static func score(seed: Track, candidate c: Track, context: SimilarityContext = .init(),
                             weights w: SimilarityWeights = .init(), seedTags: Set<String>? = nil) -> Double {
        var s = 0.0
        s += w.genre * genreScore(seed.genre, c.genre)
        let sa = norm(seed.artist), ca = norm(c.artist)
        if !sa.isEmpty, sa == ca { s += w.artist }
        else if !ca.isEmpty, let sim = context.similarArtists[ca] { s += w.similarArtist * sim }
        let saa = norm(seed.effectiveAlbumArtist), caa = norm(c.effectiveAlbumArtist)
        if !saa.isEmpty, saa == caa { s += w.albumArtist }
        if !seed.album.isEmpty, norm(seed.album) == norm(c.album), saa == caa { s += w.album }
        s += w.era * eraScore(seed.year, c.year)
        s += w.tags * tagScore(seedTags ?? tags(seed), tags(c))
        if let id = c.id, let cp = context.coPlay[id] { s += w.coPlay * min(1, cp) }
        s += w.rating * (c.rating == 0 ? 0.5 : Double(c.rating) / 100)
        return s / w.total
    }

    public static func rank(seed: Track, among tracks: [Track], context: SimilarityContext = .init(),
                            weights: SimilarityWeights = .init(), minimum: Double = 0.12) -> [(track: Track, score: Double)] {
        var rng = SystemRandomNumberGenerator()
        return rank(seed: seed, among: tracks, context: context, weights: weights, minimum: minimum, jitter: 0, rng: &rng)
    }

    /// Songs worth suggesting: music you can actually play.
    public static func eligible(_ t: Track) -> Bool {
        t.mediaKind == MediaKind.music && t.enabled && (t.id ?? 0) > 0
    }

    /// Candidates ranked by similarity to the seed, best first. The seed itself is left out.
    /// `jitter` (0...0.1) shakes near-ties so a Refresh can differ.
    public static func rank(seed: Track, among tracks: [Track], context: SimilarityContext = .init(),
                            weights: SimilarityWeights = .init(), minimum: Double = 0.12,
                            jitter: Double = 0, rng: inout some RandomNumberGenerator) -> [(track: Track, score: Double)] {
        let st = tags(seed)
        var out: [(Track, Double)] = []
        for c in tracks where eligible(c) && c.id != seed.id {
            var sc = score(seed: seed, candidate: c, context: context, weights: weights, seedTags: st)
            if jitter > 0 { sc += Double.random(in: 0...jitter, using: &rng) }
            if sc >= minimum { out.append((c, sc)) }
        }
        out.sort { $0.1 != $1.1 ? $0.1 > $1.1 : ($0.0.id ?? 0) < ($1.0.id ?? 0) }
        return out.map { (track: $0.0, score: $0.1) }
    }
}

// MARK: - Co-play from play history

public enum CoPlay {
    /// Plays closer together than this belong to one listening session.
    public static let sessionGap: TimeInterval = 30 * 60

    /// Strength (0...1) with which other songs were played in the same sessions as `seed`:
    /// one point per shared session plus a bonus for sitting right next to it.
    public static func scores(seed: Int64, history: [(trackId: Int64, playedAt: Date)], gap: TimeInterval = sessionGap) -> [Int64: Double] {
        let sorted = history.sorted { $0.playedAt < $1.playedAt }
        var sessions: [[Int64]] = []
        var last: Date?
        for h in sorted {
            if let l = last, h.playedAt.timeIntervalSince(l) <= gap { sessions[sessions.count - 1].append(h.trackId) }
            else { sessions.append([h.trackId]) }
            last = h.playedAt
        }
        var raw: [Int64: Double] = [:]
        for s in sessions where s.contains(seed) {
            let seedAt = s.indices.filter { s[$0] == seed }
            var seen = Set<Int64>()
            for (i, id) in s.enumerated() where id != seed {
                let d = seedAt.map { abs($0 - i) }.min() ?? s.count
                raw[id, default: 0] += (seen.insert(id).inserted ? 1 : 0) + 1.0 / Double(d)
            }
        }
        guard let m = raw.values.max(), m > 0 else { return [:] }
        return raw.mapValues { $0 / m }
    }
}

// MARK: - Genius playlist

public enum GeniusPlaylist {
    public static let sizes = [25, 50, 75, 100]

    /// The seed followed by the `count - 1` most similar songs. No artist takes over: at most
    /// `ceil(count / 4)` songs per artist unless there are too few other candidates.
    public static func build(seed: Track, library: [Track], count: Int, context: SimilarityContext = .init(),
                             weights: SimilarityWeights = .init(), jitter: Double = 0,
                             rng: inout some RandomNumberGenerator) -> [Track] {
        let ranked = Similarity.rank(seed: seed, among: library, context: context, weights: weights, jitter: jitter, rng: &rng)
        let cap = max(2, Int((Double(count) / 4).rounded(.up)))
        var perArtist: [String: Int] = [Similarity.norm(seed.artist): 1]
        var picked: [Track] = [seed], overflow: [Track] = []
        for r in ranked {
            if picked.count >= count { break }
            let a = Similarity.norm(r.track.artist)
            if perArtist[a, default: 0] < cap { perArtist[a, default: 0] += 1; picked.append(r.track) } else { overflow.append(r.track) }
        }
        for t in overflow where picked.count < count { picked.append(t) }
        return picked
    }

    public static func build(seed: Track, library: [Track], count: Int, context: SimilarityContext = .init()) -> [Track] {
        var rng = SystemRandomNumberGenerator()
        return build(seed: seed, library: library, count: count, context: context, rng: &rng)
    }
}

/// What the sidebar GENIUS "Genius" row shows; kept in `Genius.json` in the library folder.
public struct GeniusState: Codable, Equatable, Sendable {
    public var seedId: Int64
    public var count: Int
    public var trackIds: [Int64]
    public var created: Date
    public init(seedId: Int64, count: Int, trackIds: [Int64], created: Date = Date()) {
        self.seedId = seedId; self.count = count; self.trackIds = trackIds; self.created = created
    }
    public static func load(from url: URL) -> GeniusState? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(GeniusState.self, from: $0) }
    }
    public func save(to url: URL) { try? JSONEncoder().encode(self).write(to: url, options: .atomic) }
}

// MARK: - Genius Mixes

public struct GeniusMix: Equatable, Sendable, Identifiable {
    public var id: String          // stable key, e.g. "rock|1990"
    public var title: String       // "Rock 90s Mix"
    public var trackIds: [Int64]
    public var available: Int      // songs in the whole group (the mix holds a sample)
}

public enum GeniusMixes {
    public static let maxSongs = 50
    public static let minSongs = 8
    public static let maxMixes = 12

    public static func decadeLabel(_ decade: Int) -> String {
        decade >= 2000 ? "\(decade)s" : "\(decade % 100)s"
    }

    /// Mixes by genre × decade (then genre-only and decade-only for what's left), biggest groups first.
    /// `seed` changes which songs are sampled from groups larger than `maxSongs` and their order.
    public static func generate(tracks: [Track], seed: UInt64) -> [GeniusMix] {
        let music = tracks.filter(Similarity.eligible)
        struct Group { var title: String; var ids: [Int64] }
        var byGenreDecade: [String: Group] = [:], byGenre: [String: Group] = [:], byDecade: [Int: Group] = [:]
        var genreNames: [String: [String: Int]] = [:]
        for t in music {
            guard let id = t.id else { continue }
            let g = primaryGenre(t.genre)
            let gk = Similarity.norm(g)
            let decade = t.year.flatMap { $0 >= 1900 ? $0 / 10 * 10 : nil }
            if !gk.isEmpty {
                genreNames[gk, default: [:]][g, default: 0] += 1
                byGenre[gk, default: Group(title: g, ids: [])].ids.append(id)
                if let d = decade { byGenreDecade["\(gk)|\(d)", default: Group(title: g, ids: [])].ids.append(id) }
            }
            if let d = decade { byDecade[d, default: Group(title: "", ids: [])].ids.append(id) }
        }
        func display(_ key: String) -> String {   // most common spelling of the genre
            genreNames[key]?.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key ?? key
        }
        var cands: [(id: String, title: String, ids: [Int64])] = []
        var usedGenreDecade = Set<Int64>()
        for (k, g) in byGenreDecade where g.ids.count >= minSongs {
            let parts = k.split(separator: "|"), d = Int(parts[1])!
            cands.append((k, "\(display(String(parts[0]))) \(decadeLabel(d)) Mix", g.ids))
            usedGenreDecade.formUnion(g.ids)
        }
        for (k, g) in byGenre where g.ids.count >= 2 * minSongs && cands.filter({ $0.id.hasPrefix(k + "|") }).count != 1 {
            cands.append((k, "\(display(k)) Mix", g.ids))
        }
        for (d, g) in byDecade where g.ids.count >= 2 * minSongs {
            cands.append(("decade|\(d)", "\(decadeLabel(d)) Mix", g.ids))
        }
        cands.sort { $0.ids.count != $1.ids.count ? $0.ids.count > $1.ids.count : $0.id < $1.id }
        return cands.prefix(maxMixes).map { c in
            var r = SeededGenerator(seed: seed &+ stableHash(c.id))
            let ids = Array(c.ids.sorted().shuffled(using: &r).prefix(maxSongs))
            return GeniusMix(id: c.id, title: c.title, trackIds: ids, available: c.ids.count)
        }.sorted { $0.title < $1.title }
    }

    /// "Rock/Alternative" → "Rock"; numeric ID3v1 leftovers → "".
    public static func primaryGenre(_ g: String) -> String {
        let first = g.split(whereSeparator: { "/;,".contains($0) }).first.map(String.init) ?? ""
        let t = first.trimmingCharacters(in: .whitespaces)
        return t.allSatisfy({ $0.isNumber || $0 == "(" || $0 == ")" }) ? "" : t
    }

    static func stableHash(_ s: String) -> UInt64 {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return h
    }
}

/// Deterministic generator (SplitMix64) so mixes and tests are repeatable.
public struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

// MARK: - Database: play history + similar-artist cache

extension LibraryDatabase {
    static func registerGeniusMigration(_ m: inout DatabaseMigrator) {
        m.registerMigration("v8-genius") { db in
            try db.create(table: "playHistory") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("track", onDelete: .cascade).notNull()
                t.column("playedAt", .datetime).notNull().indexed()
            }
            // seed with what we know: each song's last play
            try db.execute(sql: "INSERT INTO playHistory (trackId, playedAt) SELECT id, lastPlayed FROM track WHERE lastPlayed IS NOT NULL")
            try db.create(table: "artistSimilar") { t in
                t.column("artist", .text).notNull()
                t.column("similar", .text).notNull()
                t.column("score", .double).notNull()
                t.primaryKey(["artist", "similar"])
            }
            try db.create(table: "artistSimilarFetched") { t in
                t.column("artist", .text).primaryKey()
                t.column("fetchedAt", .datetime).notNull()
                t.column("found", .integer).notNull().defaults(to: 0)
            }
        }
    }

    public func recordPlay(id: Int64, at date: Date = Date()) throws {
        try dbQueue.write { db in
            try db.execute(sql: "INSERT INTO playHistory (trackId, playedAt) VALUES (?, ?)", arguments: [id, date])
        }
    }

    public func playHistory(since: Date? = nil) throws -> [(trackId: Int64, playedAt: Date)] {
        try dbQueue.read { db in
            let rows = since == nil
                ? try Row.fetchAll(db, sql: "SELECT trackId, playedAt FROM playHistory ORDER BY playedAt")
                : try Row.fetchAll(db, sql: "SELECT trackId, playedAt FROM playHistory WHERE playedAt >= ? ORDER BY playedAt", arguments: [since])
            return rows.map { (trackId: $0["trackId"], playedAt: $0["playedAt"]) }
        }
    }

    /// Cached similar artists (normalised name → 0...1).
    public func similarArtists(of artist: String) throws -> [String: Double] {
        let key = Similarity.norm(artist)
        return try dbQueue.read { db in
            var out: [String: Double] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT similar, score FROM artistSimilar WHERE artist = ?", arguments: [key]) { out[r["similar"]] = r["score"] }
            return out
        }
    }

    public func similarArtistsFetchedAt(_ artist: String) throws -> Date? {
        try dbQueue.read { try Date.fetchOne($0, sql: "SELECT fetchedAt FROM artistSimilarFetched WHERE artist = ?", arguments: [Similarity.norm(artist)]) }
    }

    /// Stores (replacing) the similar artists of `artist`; scores are normalised to 0...1 by the best one.
    public func storeSimilarArtists(of artist: String, _ list: [(name: String, score: Double)], at date: Date = Date()) throws {
        let key = Similarity.norm(artist)
        let top = list.map(\.score).max() ?? 0
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM artistSimilar WHERE artist = ?", arguments: [key])
            for (name, score) in list where top > 0 && !name.isEmpty {
                try db.execute(sql: "INSERT OR REPLACE INTO artistSimilar (artist, similar, score) VALUES (?, ?, ?)",
                               arguments: [key, Similarity.norm(name), score / top])
            }
            try db.execute(sql: "INSERT OR REPLACE INTO artistSimilarFetched (artist, fetchedAt, found) VALUES (?, ?, ?)",
                           arguments: [key, date, list.count])
        }
    }

    /// Everything the engine needs for one seed.
    public func similarityContext(for seed: Track, useOnlineHints: Bool = true) throws -> SimilarityContext {
        var ctx = SimilarityContext()
        if let id = seed.id { ctx.coPlay = CoPlay.scores(seed: id, history: try playHistory()) }
        if useOnlineHints, !seed.artist.isEmpty { ctx.similarArtists = try similarArtists(of: seed.artist) }
        return ctx
    }
}

// MARK: - Optional online hints (ListenBrainz similar artists, via MusicBrainz ids)

public enum SimilarArtistParser {
    /// ListenBrainz Labs `similar-artists` reply: an array of `{name, score, …}`.
    public static func parseListenBrainz(_ data: Data) -> [(name: String, score: Double)]? {
        guard let any = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let arr: [[String: Any]]
        if let a = any as? [[String: Any]] { arr = a }
        else if let d = any as? [String: Any], let a = d["data"] as? [[String: Any]] { arr = a }
        else { return nil }
        return arr.compactMap { e in
            guard let n = e["name"] as? String, let s = (e["score"] as? NSNumber)?.doubleValue else { return nil }
            return (name: n, score: s)
        }
    }

    /// MusicBrainz artist search → best match id (only a confident exact-name hit).
    public static func parseArtistSearch(_ data: Data, name: String) -> String? {
        struct R: Decodable { struct A: Decodable { var id: String; var name: String; var score: Int? }; var artists: [A] }
        guard let r = try? JSONDecoder().decode(R.self, from: data) else { return nil }
        return r.artists.first { ($0.score ?? 0) >= 90 && Similarity.norm($0.name) == Similarity.norm(name) }?.id
    }

    public static func listenBrainzURL(mbid: String) -> URL? {
        URL(string: "https://labs.api.listenbrainz.org/similar-artists/json?artist_mbids=\(mbid)&algorithm=session_based_days_9000_session_300_contribution_5_threshold_15_limit_50_skip_30")
    }
}

/// Fetches similar artists lazily and caches them in the database. Offline or failing → nothing happens.
public actor SimilarArtistService {
    public static let shared = SimilarArtistService()
    private let session: URLSession
    private var nextSlot = Date.distantPast
    private var inFlight = Set<String>()
    public static let refreshAfter: TimeInterval = 60 * 24 * 3600

    public init(session: URLSession = .shared) { self.session = session }

    private func get(_ url: URL) async -> Data? {
        let now = Date(), slot = max(now, nextSlot)
        nextSlot = slot.addingTimeInterval(1.1)   // MusicBrainz etiquette: one request per second
        if slot > now { try? await Task.sleep(nanoseconds: UInt64(slot.timeIntervalSince(now) * 1_000_000_000)) }
        var req = URLRequest(url: url)
        req.setValue(MusicBrainzClient.userAgentString, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        guard let (data, resp) = try? await session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    /// Makes sure `artist` has cached hints; returns true when something new was stored.
    @discardableResult
    public func ensureHints(for artist: String, in db: LibraryDatabase) async -> Bool {
        let key = Similarity.norm(artist)
        guard !key.isEmpty, !inFlight.contains(key) else { return false }
        if let at = try? db.similarArtistsFetchedAt(artist), Date().timeIntervalSince(at) < Self.refreshAfter { return false }
        inFlight.insert(key); defer { inFlight.remove(key) }
        var c = URLComponents(string: "https://musicbrainz.org/ws/2/artist/")!
        c.queryItems = [.init(name: "query", value: "artist:\"" + artist.replacingOccurrences(of: "\"", with: "") + "\""),
                        .init(name: "limit", value: "5"), .init(name: "fmt", value: "json")]
        guard let searchURL = c.url, let sd = await get(searchURL) else { return false }   // offline: try again next time
        guard let mbid = SimilarArtistParser.parseArtistSearch(sd, name: artist) else {
            try? db.storeSimilarArtists(of: artist, []); return false
        }
        guard let u = SimilarArtistParser.listenBrainzURL(mbid: mbid), let ld = await get(u),
              let list = SimilarArtistParser.parseListenBrainz(ld) else { return false }
        try? db.storeSimilarArtists(of: artist, list)
        return !list.isEmpty
    }
}
