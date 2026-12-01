import XCTest
@testable import GlirCore

final class BookLookupTests: XCTestCase {
    // MARK: fixtures (canned; no network)
    static let audible = """
    {"products":[
     {"asin":"B002V0QK4C","title":"The Way of Kings (Unabridged)","subtitle":"Book One of the Stormlight Archive",
      "authors":[{"asin":"B001IGFHW6","name":"Brandon Sanderson"}],
      "narrators":[{"name":"Michael Kramer"},{"name":"Kate Reading"}],
      "series":[{"asin":"B0","sequence":"1","title":"The Stormlight Archive"}],
      "release_date":"2010-08-31","publisher_summary":"<p>Roshar &amp; storms.</p><p>Second.</p>",
      "product_images":{"500":"https://m.media-amazon.com/images/I/a500.jpg","1024":"https://m.media-amazon.com/images/I/a1024.jpg"}},
     {"asin":"B0OTHER000","title":"Words of Radiance","authors":[{"name":"Brandon Sanderson"}],"series":[{"title":"The Stormlight Archive","sequence":"2"}],"release_date":"2014-03-04"},
     {"title":null}
    ]}
    """
    static let audnexus = """
    {"asin":"B002V0QK4C","title":"The Way of Kings","authors":[{"asin":"x","name":"Brandon Sanderson"}],
     "narrators":[{"name":"Michael Kramer"},{"name":"Kate Reading"}],
     "seriesPrimary":{"name":"The Stormlight Archive","position":"1"},
     "releaseDate":"2010-08-31T00:00:00.000Z","summary":"<p>Full summary here.</p>","image":"https://m.media-amazon.com/images/I/full.jpg"}
    """
    static let openLibrary = """
    {"numFound":2,"docs":[{"key":"/works/OL1","title":"The Way of Kings","author_name":["Brandon Sanderson"],"first_publish_year":2010,"cover_i":8231856},
                          {"key":"/works/OL2","title":"Odd Book","author_name":["Someone Else"]}]}
    """
    static let hardcover = """
    {"data":{"search":{"results":{"hits":[{"document":{"title":"The Way of Kings","author_names":["Brandon Sanderson"],
      "release_year":2010,"description":"Hardcover blurb","image":{"url":"https://assets.hardcover.app/x.jpg"},
      "series_names":["The Stormlight Archive"],"featured_series_position":1}}]}}}}
    """
    func d(_ s: String) -> Data { Data(s.utf8) }
    func fetcher() -> CannedFetcher {
        CannedFetcher([("api.audible.com", 200, d(Self.audible)), ("audnex.us/books/B002V0QK4C", 200, d(Self.audnexus)),
                       ("openlibrary.org/search.json", 200, d(Self.openLibrary)), ("api.hardcover.app", 200, d(Self.hardcover))])
    }

    // MARK: parsers
    func testAudibleParser() throws {
        let c = try AudibleProvider.parseSearch(d(Self.audible))
        XCTAssertEqual(c.count, 2)   // the title-less product is dropped
        let b = c[0]
        XCTAssertEqual(b.title, "The Way of Kings")
        XCTAssertEqual(b.authors, ["Brandon Sanderson"]); XCTAssertEqual(b.narrators, ["Michael Kramer", "Kate Reading"])
        XCTAssertEqual(b.series, "The Stormlight Archive"); XCTAssertEqual(b.seriesPart, 1); XCTAssertEqual(b.year, 2010)
        XCTAssertEqual(b.summary, "Roshar & storms.\nSecond.")
        XCTAssertEqual(b.coverURL?.lastPathComponent, "a1024.jpg")
        XCTAssertEqual(b.asin, "B002V0QK4C")
        XCTAssertThrowsError(try AudibleProvider.parseSearch(d("[]")))
    }
    func testAudnexusDetailMerges() throws {
        var c = try AudibleProvider.parseSearch(d(Self.audible))[0]
        c.summary = nil
        let m = try AudibleProvider.mergeAudnexus(d(Self.audnexus), into: c)
        XCTAssertEqual(m.summary, "Full summary here."); XCTAssertEqual(m.coverURL?.lastPathComponent, "full.jpg")
        XCTAssertTrue(m.sources.contains(.audnexus))
    }
    func testOpenLibraryParser() throws {
        let c = try OpenLibraryProvider.parse(d(Self.openLibrary))
        XCTAssertEqual(c.count, 2)
        XCTAssertEqual(c[0].coverURL?.absoluteString, "https://covers.openlibrary.org/b/id/8231856-L.jpg")
        XCTAssertEqual(c[0].year, 2010); XCTAssertNil(c[1].coverURL)
    }
    func testHardcoverParser() throws {
        let c = try HardcoverProvider.parse(d(Self.hardcover))
        XCTAssertEqual(c.count, 1); XCTAssertEqual(c[0].series, "The Stormlight Archive"); XCTAssertEqual(c[0].seriesPart, 1)
        XCTAssertEqual(c[0].year, 2010)
        XCTAssertThrowsError(try HardcoverProvider.parse(d(#"{"errors":[{"message":"x"}]}"#)))
    }
    func testFractionalSeriesPartIsDropped() {
        XCTAssertNil(BookJSON.part("1.5")); XCTAssertEqual(BookJSON.part("03"), 3); XCTAssertEqual(BookJSON.part("Book 2"), 2)
    }

    // MARK: merge / ranking / similarity
    func testMergeDedupesAndRanks() async throws {
        let svc = BookLookupService.standard(fetcher: fetcher(), secretStore: nil, env: [:], interval: 0)
        let out = await svc.search(BookQuery(title: "The Way of Kings", author: "Brandon Sanderson"))
        XCTAssertEqual(out.statuses.map(\.source), [.audible, .openLibrary])   // no Hardcover without a key
        XCTAssertEqual(out.summary, "Audible: 2 · Open Library: 2")
        XCTAssertEqual(out.candidates.first?.title, "The Way of Kings")
        XCTAssertEqual(out.candidates.first?.sources, [.audible, .openLibrary])   // merged into one
        XCTAssertEqual(out.candidates.filter { $0.title == "The Way of Kings" }.count, 1)
        XCTAssertEqual(out.candidates.last?.title, "Odd Book")
    }
    func testProviderFailureIsNonFatalAndShown() async {
        let f = CannedFetcher([("api.audible.com", 503, Data()), ("openlibrary.org", 200, d(Self.openLibrary))])
        let out = await BookLookupService.standard(fetcher: f, secretStore: nil, env: [:], interval: 0).search(BookQuery(title: "The Way of Kings"))
        XCTAssertFalse(out.candidates.isEmpty)
        XCTAssertNotNil(out.statuses[0].error); XCTAssertTrue(out.summary.contains("Audible: Audible answered HTTP 503"))
    }
    func testAutoPickThresholdAndAuthor() throws {
        let c = try AudibleProvider.parseSearch(d(Self.audible))
        XCTAssertNotNil(BookRanking.autoPick(BookQuery(title: "Way of Kings", author: "Sanderson, Brandon"), c))
        XCTAssertNotNil(BookRanking.autoPick(BookQuery(title: "The Way of Kings", author: "Brandon Sanderson"), c))
        XCTAssertNil(BookRanking.autoPick(BookQuery(title: "The Way of Kings", author: "Terry Pratchett"), c))   // author mismatch
        XCTAssertNil(BookRanking.autoPick(BookQuery(title: "The Way of Kings", author: ""), c))                    // no author to match
        XCTAssertNil(BookRanking.autoPick(BookQuery(title: "Mistborn", author: "Brandon Sanderson"), c))          // title too different
    }
    func testSimilarityThresholdBoundary() {
        var c = BookCandidate(title: "abcdefghij", authors: ["A B"], source: .audible)
        XCTAssertEqual(BookRanking.titleSimilarity("abcdefghij", c), 1)
        c.title = "abcdefghxx"   // 0.8
        XCTAssertLessThan(BookRanking.titleSimilarity("abcdefghij", c), BookRanking.autoThreshold)
        c.title = "abcdefghix"   // 0.9
        XCTAssertGreaterThanOrEqual(BookRanking.titleSimilarity("abcdefghij", c), BookRanking.autoThreshold)
    }

    // MARK: hardcover key
    func testKeyNormalisation() {
        XCTAssertEqual(HardcoverKey.normalize("  Bearer TESTKEY_NOT_REAL \n"), "TESTKEY_NOT_REAL")
        XCTAssertEqual(HardcoverKey.normalize("bearer   TESTKEY_NOT_REAL"), "TESTKEY_NOT_REAL")
        XCTAssertEqual(HardcoverKey.header("TESTKEY_NOT_REAL"), "Bearer TESTKEY_NOT_REAL")
        XCTAssertNil(HardcoverKey.header("   "))
    }
    func testHardcoverOnlyWithKeyAndSendsHeader() async {
        let store = InMemorySecretStore(); store.set("Bearer TESTKEY_NOT_REAL", for: SecretKeys.hardcover)
        let f = fetcher()
        let svc = BookLookupService.standard(fetcher: f, secretStore: store, env: [:], interval: 0)
        XCTAssertEqual(svc.providers.map(\.source), [.audible, .hardcover, .openLibrary])
        _ = await svc.search(BookQuery(title: "The Way of Kings"))
        let hc = f.requests.first { $0.url.host == "api.hardcover.app" }
        XCTAssertEqual(hc?.headers["Authorization"], "Bearer TESTKEY_NOT_REAL")
        XCTAssertEqual(hc?.method, "POST")
        // other providers never see it
        XCTAssertTrue(f.requests.filter { $0.url.host != "api.hardcover.app" }.allSatisfy { $0.headers["Authorization"] == nil })
    }
    func testKeyNeverPersistedOutsideSecretStore() throws {
        let key = "TESTKEY_NOT_REAL"
        let store = InMemorySecretStore(); store.set(key, for: SecretKeys.hardcover)
        let defaults = UserDefaults(suiteName: "glir-test-" + UUID().uuidString)!
        XCTAssertNil(defaults.string(forKey: SecretKeys.hardcover))
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { "\($0)".contains(key) })
        let db = try LibraryDatabase()
        var t = Track(relativePath: "a.mp3"); t.title = "x"; _ = try db.insert(t)
        let xml = try ITunesXML.data(tracks: try db.allTracks(), playlists: [], mediaRoot: URL(fileURLWithPath: "/tmp"))
        XCTAssertFalse(String(decoding: xml, as: UTF8.self).contains(key))
        // migration of old UserDefaults secrets doesn't invent a Hardcover key
        XCTAssertTrue(SecretMigration.migrate(defaults: defaults, into: InMemorySecretStore()).isEmpty)
        // removing clears it
        store.set(nil, for: SecretKeys.hardcover)
        XCTAssertNil(HardcoverKey.current(store: store, env: [:]))
        // env override is read-only
        XCTAssertEqual(HardcoverKey.current(store: store, env: ["GLIR_HARDCOVER_KEY": "Bearer " + key]), key)
        XCTAssertNil(store.get(SecretKeys.hardcover))
    }
    func testErrorsAreMasked() async {
        let key = "TESTKEY_NOT_REAL"
        let masked = Redact.mask("failed with Authorization: Bearer \(key) and \(key)", secrets: [key])
        XCTAssertFalse(masked.contains(key))
        let store = InMemorySecretStore(); store.set(key, for: SecretKeys.hardcover)
        let f = CannedFetcher([("api.hardcover.app", 401, Data("bad token \(key)".utf8)), ("api.audible.com", 200, d(Self.audible))])
        let out = await BookLookupService.standard(fetcher: f, secretStore: store, env: [:], interval: 0).search(BookQuery(title: "x"))
        XCTAssertFalse(out.summary.contains(key))
        XCTAssertNotNil(out.statuses.first { $0.source == .hardcover }?.error)
    }

    // MARK: diff / apply
    func testDiffComputation() throws {
        var t = Track(relativePath: "Audiobooks/x.m4b"); t.album = "way of kings"; t.artist = "B Sanderson"; t.series = "The Stormlight Archive"; t.seriesPart = 1
        let c = try AudibleProvider.parseSearch(d(Self.audible))[0]
        let diffs = BookDiff.compute(track: t, candidate: c, currentHasCover: false, newCover: true)
        func f(_ k: BookField) -> FieldDiff { diffs.first { $0.field == k }! }
        XCTAssertTrue(f(.title).changed); XCTAssertEqual(f(.title).after, "The Way of Kings")
        XCTAssertTrue(f(.author).changed); XCTAssertTrue(f(.narrator).changed)
        XCTAssertFalse(f(.series).changed); XCTAssertFalse(f(.seriesPart).changed)
        XCTAssertTrue(f(.cover).changed)
        let none = BookCandidate(title: "T", source: .openLibrary)
        XCTAssertFalse(BookDiff.compute(track: t, candidate: none, currentHasCover: false, newCover: false).first { $0.field == .narrator }!.available)
    }

    var tmp: URL!
    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glir-bl-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    func makeBook() throws -> (LibraryDatabase, LibraryEditor, Track) {
        let db = try LibraryDatabase()
        var t = Track(relativePath: "")
        t.title = "way of kings"; t.album = "way of kings"; t.artist = "Unknown"; t.albumArtist = "Unknown"; t.mediaKind = MediaKind.audiobook
        t.relativePath = FileNaming.relativePath(for: t, ext: "mp3")
        var data = ID3Writer.build(t.makeTag()); data.append(Data([0xFF, 0xFB, 0x90, 0x64] + Array(repeating: UInt8(7), count: 64)))
        let u = tmp.appendingPathComponent(t.relativePath)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: u)
        return (db, LibraryEditor(db: db, mediaRoot: tmp), try db.insert(t))
    }

    func testApplyToTrackWritesFileAndLibrary() throws {
        let (db, ed, t) = try makeBook()
        let c = try AudibleProvider.parseSearch(d(Self.audible))[0]
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0] + Array(repeating: UInt8(1), count: 40))
        let e = BookDiff.edit(for: t, candidate: c, fields: Set(BookField.allCases), cover: jpeg, singleFile: true, relocate: false)
        let out = try ed.apply(e, to: [t])[0]
        XCTAssertEqual(out.relativePath, t.relativePath, "not re-pathed unless asked")
        XCTAssertEqual(out.title, "The Way of Kings"); XCTAssertEqual(out.album, "The Way of Kings")
        XCTAssertEqual(out.narrator, "Michael Kramer, Kate Reading"); XCTAssertEqual(out.series, "The Stormlight Archive")
        XCTAssertEqual(out.seriesPart, 1); XCTAssertEqual(out.year, 2010); XCTAssertTrue(out.hasArtwork)
        let tag = ID3Reader.read(url: tmp.appendingPathComponent(out.relativePath))!
        XCTAssertEqual(tag.narrator, "Michael Kramer, Kate Reading"); XCTAssertEqual(tag.album, "The Way of Kings")
        XCTAssertEqual(tag.artwork, jpeg); XCTAssertEqual(tag.series, "The Stormlight Archive")
        XCTAssertEqual(try db.track(id: t.id!)?.narrator, "Michael Kramer, Kate Reading")
        // undo = the inverse edit restores it
        let back = try ed.apply(e.inverse(restoring: t), to: [out])[0]
        XCTAssertEqual(back.title, "way of kings"); XCTAssertEqual(back.narrator, ""); XCTAssertEqual(back.relativePath, t.relativePath)
    }

    func testApplyRelocatesOnlyWhenAsked() throws {
        let (_, ed, t) = try makeBook()
        let c = try AudibleProvider.parseSearch(d(Self.audible))[0]
        let e = BookDiff.edit(for: t, candidate: c, fields: [.title, .author], cover: nil, singleFile: true, relocate: true)
        let out = try ed.apply(e, to: [t])[0]
        XCTAssertNotEqual(out.relativePath, t.relativePath)
        XCTAssertTrue(out.relativePath.contains("Brandon Sanderson"), out.relativePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.appendingPathComponent(out.relativePath).path))
    }

    func testMultiFileBookKeepsPartTitles() throws {
        var t = Track(relativePath: "p.mp3"); t.title = "Part 3"; t.album = "way of kings"
        let c = try AudibleProvider.parseSearch(d(Self.audible))[0]
        let e = BookDiff.edit(for: t, candidate: c, fields: [.title], cover: nil, singleFile: false, relocate: false)
        XCTAssertEqual(e.album, "The Way of Kings"); XCTAssertNil(e.title)
    }

    func testBooksGroupingAndQueryInference() {
        var a = Track(relativePath: "Audiobooks/Brandon Sanderson/The Way of Kings/01 P1.m4b"); a.album = "Kings"; a.artist = "BS"
        var b = a; b.relativePath = "x2"
        var c = Track(relativePath: "Audiobooks/Terry Pratchett/Mort/Mort.m4b"); c.mediaKind = MediaKind.audiobook
        XCTAssertEqual(BookDiff.books([a, c, b]).map(\.count), [2, 1])
        let q = BookDiff.query(for: c, mediaRoot: URL(fileURLWithPath: "/lib"))
        XCTAssertEqual(q.author, "Terry Pratchett"); XCTAssertEqual(q.title, "Mort")
    }

    func testFixtureFetcherServesStubFolder() async throws {
        try d(Self.audible).write(to: tmp.appendingPathComponent("audible.json"))
        let f = FixtureFetcher(directory: tmp)
        let r = try await f.fetch(LookupRequest(url: AudibleProvider.searchURL(BookQuery(title: "x"))))
        XCTAssertEqual(r.status, 200)
        let miss = try await f.fetch(LookupRequest(url: URL(string: "https://api.hardcover.app/v1/graphql")!))
        XCTAssertEqual(miss.status, 404)
    }

    func testServiceOverFixtureFolder() async throws {
        try d(Self.audible).write(to: tmp.appendingPathComponent("audible.json"))
        try d(Self.openLibrary).write(to: tmp.appendingPathComponent("openlibrary.json"))
        let svc = BookLookupService.standard(fetcher: FixtureFetcher(directory: tmp), secretStore: nil, env: [:], interval: 0)
        let out = await svc.search(BookQuery(title: "The Way of Kings", author: "Brandon Sanderson"))
        XCTAssertEqual(out.summary, "Audible: 2 · Open Library: 2")
        XCTAssertEqual(out.candidates.first?.sources, [.audible, .openLibrary])
    }

    func testThrottleSpacesRequests() async throws {
        let t = ThrottledFetcher(CannedFetcher([("x", 200, Data())]), minInterval: 0.2)
        let start = Date()
        for _ in 0..<3 { _ = try await t.fetch(LookupRequest(url: URL(string: "https://x.test/")!)) }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.38)
    }
}

// MARK: - secrets in the repo

final class NoSecretsInRepoTests: XCTestCase {
    /// Patterns are assembled from pieces so this file never matches itself.
    static var patterns: [(String, NSRegularExpression)] {
        let eyJ = "ey" + "J"
        return [
            ("bearer token", try! NSRegularExpression(pattern: "Bearer " + eyJ)),
            ("jwt", try! NSRegularExpression(pattern: eyJ + #"[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\."#)),
            ("hardcover key assignment", try! NSRegularExpression(pattern: #"(?i)hardcover\w*\s*[:=]\s*["']?[A-Za-z0-9_\-]{40,}"#)),
        ]
    }

    static func scan(_ text: String) -> [String] {
        let r = NSRange(text.startIndex..., in: text)
        return patterns.filter { $0.1.firstMatch(in: text, range: r) != nil }.map(\.0)
    }

    func testScannerCatchesThings() {
        let jwt = "ey" + "JhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.abcdefghijklmnopqrstuvwxyz0123." + "sig"
        XCTAssertTrue(Self.scan("Authorization: Bearer " + jwt).contains("bearer token"))
        XCTAssertTrue(Self.scan("x = \"" + jwt + "\"").contains("jwt"))
        XCTAssertTrue(Self.scan("let hardcoverKey = \"" + String(repeating: "a1", count: 25) + "\"").contains("hardcover key assignment"))
        XCTAssertTrue(Self.scan("hardcover key: TESTKEY_NOT_REAL and Bearer prefix handling").isEmpty)
    }

    func testRepoHasNoSecrets() throws {
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path), root.path != "/" {
            root.deleteLastPathComponent()
        }
        try XCTSkipIf(root.path == "/", "repo root not found")
        let exts: Set<String> = ["swift", "md", "sh", "json", "txt", "plist", "yml", "yaml"]
        var hits: [String] = []
        for dir in ["Sources", "Tests", "scripts", "docs", "README.md"] {
            let u = root.appendingPathComponent(dir)
            var files: [URL] = []
            if u.pathExtension == "md" { files = [u] } else if let en = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil) {
                for case let f as URL in en where exts.contains(f.pathExtension.lowercased()) { files.append(f) }
            }
            for f in files {
                guard let s = try? String(contentsOf: f, encoding: .utf8) else { continue }
                let found = Self.scan(s)
                if !found.isEmpty { hits.append("\(f.path.replacingOccurrences(of: root.path + "/", with: "")): \(found.joined(separator: ", "))") }
            }
        }
        XCTAssertTrue(hits.isEmpty, "possible secrets committed: \(hits)")
    }
}
