import XCTest
@testable import GlirCore

final class MusicBrainzTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func release() throws -> MBRelease { try JSONDecoder().decode(MBRelease.self, from: fixture("release")) }

    func testDecodeRelease() throws {
        let r = try release()
        XCTAssertEqual(r.title, "OK Computer")
        XCTAssertEqual(r.artist, "Radiohead")
        XCTAssertEqual(r.year, 1997)
        let t = r.flatTracks
        XCTAssertEqual(t.count, 12)
        XCTAssertEqual(t[0].title, "Airbag")
        XCTAssertEqual(t[0].length ?? 0, 284.4, accuracy: 0.01)
        XCTAssertEqual(t[1].trackNumber, 2)
        XCTAssertEqual(t[1].trackCount, 12)
        XCTAssertEqual(t[0].discCount, 1)
        XCTAssertNotNil(r.bestGenre)
    }

    func testDecodeSearches() throws {
        let s = try JSONDecoder().decode(MBReleaseSearch.self, from: fixture("search"))
        XCTAssertFalse(s.releases.isEmpty)
        XCTAssertEqual(s.releases[0].trackCount, 12)
        let rec = try JSONDecoder().decode(MBRecordingSearch.self, from: fixture("recording"))
        XCTAssertEqual(rec.recordings.first?.title, "Karma Police")
        XCTAssertFalse(rec.recordings.first?.releases?.isEmpty ?? true)
    }

    /// Badly tagged rip: generic titles, no artist, but track numbers and lengths line up.
    func testMapsGenericTitlesByNumberAndLength() throws {
        let r = try release()
        let rts = r.flatTracks
        let local: [Track] = rts.enumerated().map { i, rt in
            var t = Track(relativePath: "x\(i)"); t.id = Int64(i + 1)
            t.title = String(format: "Track %02d", i + 1); t.trackNumber = i + 1
            t.duration = (rt.length ?? 0) + 0.7
            return t
        }
        let m = LookupMatcher.map(local: local, release: rts)
        XCTAssertEqual(m.count, 12)
        for (i, j) in m { XCTAssertEqual(i, j) }
        let edits = LookupMatcher.edits(local: local, release: r, mapping: m, options: LookupOptions(), artwork: Data([1, 2]))
        let second = edits.first { $0.0.id == 2 }!.1
        XCTAssertEqual(second.title, "Paranoid Android")
        XCTAssertEqual(second.album, "OK Computer")
        XCTAssertEqual(second.artist, "Radiohead")
        XCTAssertEqual(second.year, .some(1997))
        XCTAssertEqual(second.trackCount, .some(12))
        XCTAssertEqual(second.artwork, .set(Data([1, 2])))
    }

    /// No numbers, shuffled order, slightly misspelled titles → matched by title.
    func testMapsByTitleWithoutNumbers() throws {
        let rts = try release().flatTracks
        let names = ["Karma Police", "Airbag", "paranoid andriod", "No Surprises", "Lucky"]
        let local: [Track] = names.enumerated().map { i, n in
            var t = Track(relativePath: "y\(i)"); t.id = Int64(i); t.title = n; return t
        }
        let m = LookupMatcher.map(local: local, release: rts)
        let mapped = m.sorted { $0.key < $1.key }.map { rts[$0.value].title }
        XCTAssertEqual(mapped, ["Karma Police", "Airbag", "Paranoid Android", "No Surprises", "Lucky"])
    }

    func testOptionsLimitChanges() throws {
        let r = try release()
        var t = Track(relativePath: "z"); t.id = 1; t.title = "Airbag"; t.trackNumber = 1
        var o = LookupOptions(); o.titles = false; o.year = false; o.artwork = false
        let e = LookupMatcher.edits(local: [t], release: r, mapping: [0: 0], options: o, artwork: Data([9]))[0].1
        XCTAssertNil(e.title)
        XCTAssertTrue(e.year == nil)
        XCTAssertEqual(e.artwork, .keep)
        XCTAssertEqual(e.album, "OK Computer")
    }

    func testPhraseEscaping() {
        XCTAssertEqual(MusicBrainzClient.phrase("AC/DC \"Live\""), "\"AC/DC \\\"Live\\\"\"")
    }

    func testAlbumGroups() {
        func mk(_ id: Int64, _ album: String, _ n: Int) -> Track {
            var t = Track(relativePath: "\(id)"); t.id = id; t.artist = "A"; t.album = album; t.trackNumber = n; return t
        }
        let g = LookupMatcher.albumGroups([mk(1, "X", 2), mk(2, "Y", 1), mk(3, "X", 1), mk(4, "", 0)])
        XCTAssertEqual(g.map { $0.map(\.id!) }, [[3, 1], [2], [4]])
    }
}
