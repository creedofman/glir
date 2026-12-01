import XCTest
@testable import GlirCore

final class GeniusTests: XCTestCase {
    func track(_ id: Int64, _ title: String, artist: String, album: String = "", genre: String = "", year: Int? = nil,
               rating: Int = 0, grouping: String = "") -> Track {
        var t = Track(relativePath: "\(id).mp3")
        t.id = id; t.title = title; t.artist = artist; t.album = album; t.genre = genre; t.year = year
        t.rating = rating; t.grouping = grouping
        return t
    }

    func testGenreEraTagScores() {
        XCTAssertEqual(Similarity.genreScore("Rock", "rock"), 1)
        XCTAssertEqual(Similarity.genreScore("Hard Rock", "Rock"), 0.5)
        XCTAssertEqual(Similarity.genreScore("Jazz", "Rock"), 0)
        XCTAssertEqual(Similarity.genreScore("", "Rock"), 0)
        XCTAssertEqual(Similarity.eraScore(1990, 1990), 1)
        XCTAssertEqual(Similarity.eraScore(1990, 2000), 0.5, accuracy: 1e-9)
        XCTAssertEqual(Similarity.eraScore(1960, 2000), 0)
        XCTAssertEqual(Similarity.eraScore(nil, 2000), 0)
        let t = track(1, "a", artist: "x", grouping: "Chill, Late Night")
        XCTAssertEqual(Similarity.tags(t), ["chill", "late night"])
        XCTAssertEqual(Similarity.tagScore(["a", "b"], ["b", "c"]), 1.0 / 3, accuracy: 1e-9)
    }

    func testRankingPrefersGenreArtistEra() {
        let seed = track(1, "Seed", artist: "Band", album: "A", genre: "Rock", year: 1994)
        let sameArtist = track(2, "Same Artist", artist: "band", album: "B", genre: "Rock", year: 1996)
        let sameGenreEra = track(3, "Same Genre", artist: "Other", genre: "Rock", year: 1995)
        let sameGenreOld = track(4, "Old", artist: "Other", genre: "Rock", year: 1965)
        let jazz = track(5, "Jazz", artist: "Third", genre: "Jazz", year: 1994)
        var audiobook = track(6, "Book", artist: "Band", genre: "Rock", year: 1994); audiobook.mediaKind = "audiobook"
        let ranked = Similarity.rank(seed: seed, among: [seed, jazz, sameGenreOld, sameGenreEra, sameArtist, audiobook]).map { $0.track.id }
        XCTAssertEqual(ranked.first, 2)
        XCTAssertEqual(Array(ranked.prefix(3)), [2, 3, 4])
        XCTAssertFalse(ranked.contains(1), "seed excluded")
        XCTAssertFalse(ranked.contains(6), "audiobooks excluded")
        XCTAssertFalse(ranked.contains(5), "below the minimum score")
    }

    func testTagsRatingAndSimilarArtistsBoost() {
        let seed = track(1, "Seed", artist: "Band", genre: "Pop", grouping: "chill")
        let plain = track(2, "Plain", artist: "A", genre: "Pop")
        let tagged = track(3, "Tagged", artist: "B", genre: "Pop", grouping: "Chill")
        XCTAssertEqual(Similarity.rank(seed: seed, among: [plain, tagged]).first?.track.id, 3)
        let loved = track(4, "Loved", artist: "C", genre: "Pop", rating: 100)
        let hated = track(5, "Hated", artist: "D", genre: "Pop", rating: 20)
        XCTAssertEqual(Similarity.rank(seed: seed, among: [hated, loved]).map { $0.track.id }, [4, 5])
        let ctx = SimilarityContext(similarArtists: [Similarity.norm("Neighbour"): 1])
        let near = track(6, "Near", artist: "Neighbour", genre: "Pop")
        XCTAssertEqual(Similarity.rank(seed: seed, among: [plain, near], context: ctx).first?.track.id, 6)
    }

    func testCoPlaySessions() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        func at(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }
        let h: [(trackId: Int64, playedAt: Date)] = [
            (1, at(0)), (2, at(4)), (3, at(8)),       // session A: 1,2,3
            (1, at(200)), (2, at(204)),               // session B: 1,2
            (9, at(400)), (3, at(404))                // session C without the seed
        ]
        let s = CoPlay.scores(seed: 1, history: h)
        XCTAssertEqual(s[2], 1)
        XCTAssertNotNil(s[3]); XCTAssertLessThan(s[3]!, s[2]!)
        XCTAssertNil(s[9])
        XCTAssertTrue(CoPlay.scores(seed: 77, history: h).isEmpty)
        // co-play lifts an otherwise unrelated song above a weakly related one
        let seed = track(1, "S", artist: "A", genre: "Rock")
        let weak = track(10, "W", artist: "Z", genre: "Rock")
        let friend = track(11, "F", artist: "Y", genre: "Pop")
        let ranked = Similarity.rank(seed: seed, among: [weak, friend], context: SimilarityContext(coPlay: [11: 1]))
        XCTAssertEqual(ranked.count, 2)
        XCTAssertEqual(ranked.first?.track.id, 11)
    }

    func testPlaylistBuildSeedFirstSizeAndArtistCap() {
        var lib = [track(1, "Seed", artist: "Seed Artist", genre: "Rock", year: 1990)]
        for i in 2...60 { lib.append(track(Int64(i), "S\(i)", artist: "Hog", genre: "Rock", year: 1990)) }
        for i in 61...90 { lib.append(track(Int64(i), "O\(i)", artist: "Other\(i % 10)", genre: "Rock", year: 1985)) }
        let list = GeniusPlaylist.build(seed: lib[0], library: lib, count: 25)
        XCTAssertEqual(list.count, 25)
        XCTAssertEqual(list.first?.id, 1)
        XCTAssertLessThanOrEqual(list.filter { $0.artist == "Hog" }.count, 7)
        XCTAssertEqual(Set(list.compactMap(\.id)).count, 25)
        // a tiny library just returns what exists
        XCTAssertEqual(GeniusPlaylist.build(seed: lib[0], library: Array(lib.prefix(4)), count: 50).count, 4)
        // jitter changes order between seeds but never the seed's position
        var r1 = SeededGenerator(seed: 1), r2 = SeededGenerator(seed: 2)
        let a = GeniusPlaylist.build(seed: lib[0], library: lib, count: 50, jitter: 0.08, rng: &r1)
        let b = GeniusPlaylist.build(seed: lib[0], library: lib, count: 50, jitter: 0.08, rng: &r2)
        XCTAssertEqual(a.first?.id, 1); XCTAssertEqual(b.first?.id, 1)
        XCTAssertNotEqual(a.compactMap(\.id), b.compactMap(\.id))
    }

    func testMixesByGenreAndDecade() {
        var lib: [Track] = []
        var id: Int64 = 1
        func add(_ n: Int, genre: String, year: Int) { for _ in 0..<n { lib.append(track(id, "t\(id)", artist: "a", genre: genre, year: year)); id += 1 } }
        add(70, genre: "Rock", year: 1994)
        add(10, genre: "Rock", year: 1975)
        add(9, genre: "Jazz", year: 1959)
        add(3, genre: "Folk", year: 2005)
        let mixes = GeniusMixes.generate(tracks: lib, seed: 1)
        let titles = mixes.map(\.title)
        XCTAssertTrue(titles.contains("Rock 90s Mix"), "\(titles)")
        XCTAssertTrue(titles.contains("Rock 70s Mix"))
        XCTAssertTrue(titles.contains("Jazz 50s Mix"))
        XCTAssertFalse(titles.contains { $0.hasPrefix("Folk") }, "too few songs")
        let rock90 = mixes.first { $0.title == "Rock 90s Mix" }!
        XCTAssertEqual(rock90.trackIds.count, GeniusMixes.maxSongs)
        XCTAssertEqual(rock90.available, 70)
        XCTAssertEqual(GeniusMixes.generate(tracks: lib, seed: 1), mixes, "deterministic per seed")
        let again = GeniusMixes.generate(tracks: lib, seed: 2).first { $0.title == "Rock 90s Mix" }!
        XCTAssertNotEqual(again.trackIds, rock90.trackIds, "regenerate resamples")
        XCTAssertEqual(GeniusMixes.decadeLabel(2010), "2010s")
        XCTAssertEqual(GeniusMixes.primaryGenre("Rock/Alternative"), "Rock")
        XCTAssertEqual(GeniusMixes.primaryGenre("(17)"), "")
    }

    func testPlayHistoryRecordedAndCascades() throws {
        let db = try LibraryDatabase()
        let a = try db.insert(Track(relativePath: "a.mp3")), b = try db.insert(Track(relativePath: "b.mp3"))
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        try db.markPlayed(id: a.id!, at: t0)
        try db.markPlayed(id: b.id!, at: t0.addingTimeInterval(60))
        try db.markPlayed(id: a.id!, at: t0.addingTimeInterval(120))
        let h = try db.playHistory()
        XCTAssertEqual(h.map(\.trackId), [a.id!, b.id!, a.id!])
        XCTAssertEqual(try db.track(id: a.id!)?.playCount, 2)
        let ctx = try db.similarityContext(for: a)
        XCTAssertEqual(ctx.coPlay[b.id!], 1)
        try db.deleteTracks(ids: [b.id!])
        XCTAssertEqual(try db.playHistory().count, 2)
    }

    func testSimilarArtistCacheAndParsers() throws {
        let db = try LibraryDatabase()
        XCTAssertNil(try db.similarArtistsFetchedAt("Led Zeppelin"))
        let json = """
        [{"artist_mbid":"1","name":"The Beatles","comment":"","type":"Group","gender":null,"score":11455,"reference_mbid":"x"},
         {"artist_mbid":"2","name":"Queen","score":9805,"reference_mbid":"x"},
         {"artist_mbid":"3","score":1}]
        """.data(using: .utf8)!
        let list = SimilarArtistParser.parseListenBrainz(json)!
        XCTAssertEqual(list.map(\.name), ["The Beatles", "Queen"])
        XCTAssertNil(SimilarArtistParser.parseListenBrainz("nope".data(using: .utf8)!))
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        try db.storeSimilarArtists(of: "Led Zeppelin", list, at: d)
        XCTAssertEqual(try db.similarArtistsFetchedAt("led zeppelin"), d)
        let got = try db.similarArtists(of: "LED ZEPPELIN")
        XCTAssertEqual(got["the beatles"], 1)
        XCTAssertEqual(got["queen"]!, 9805.0 / 11455, accuracy: 1e-9)
        // an empty answer is remembered too (no refetch storms)
        try db.storeSimilarArtists(of: "Nobody", [])
        XCTAssertNotNil(try db.similarArtistsFetchedAt("Nobody"))
        let search = #"{"artists":[{"id":"abc","name":"Metallica","score":100},{"id":"def","name":"Metallica Tribute","score":80}]}"#.data(using: .utf8)!
        XCTAssertEqual(SimilarArtistParser.parseArtistSearch(search, name: "metallica"), "abc")
        XCTAssertNil(SimilarArtistParser.parseArtistSearch(search, name: "Slayer"))
        XCTAssertTrue(SimilarArtistParser.listenBrainzURL(mbid: "abc")!.absoluteString.contains("artist_mbids=abc"))
    }

    func testGeniusStateRoundTrip() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("genius-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: u) }
        let s = GeniusState(seedId: 3, count: 50, trackIds: [3, 4, 5], created: Date(timeIntervalSince1970: 1_700_000_000))
        s.save(to: u)
        XCTAssertEqual(GeniusState.load(from: u), s)
        XCTAssertNil(GeniusState.load(from: u.appendingPathExtension("x")))
    }
}
