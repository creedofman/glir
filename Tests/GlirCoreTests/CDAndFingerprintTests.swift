import XCTest
@testable import GlirCore

final class CDTests: XCTestCase {
    /// OK Computer (US CD) — Disc ID and TOC straight from MusicBrainz.
    let okc = CDTOC(firstTrack: 1, lastTrack: 12, leadout: 242387,
                    offsets: [150, 21636, 50551, 70783, 90795, 113395, 133171, 142126, 159578, 181123, 198419, 218045])

    func testDiscIDMatchesMusicBrainz() {
        XCTAssertEqual(okc.musicBrainzDiscID, ".JJK27a.2SuhFenNvxzYSrWdrPI-")
        XCTAssertTrue(okc.tocParameter.hasPrefix("1 12 242387 150 21636"))
        XCTAssertEqual(okc.durations[0], (21636 - 150) / 75.0, accuracy: 0.001)
        XCTAssertEqual(okc.durations.count, 12)
    }

    func testTOCPlistRoundTripAndFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fakecd-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try okc.plistData().write(to: dir.appendingPathComponent(".TOC.plist"))
        for n in 1...12 { FileManager.default.createFile(atPath: dir.appendingPathComponent("\(n) Audio Track.aiff").path, contents: Data()) }
        let cd = try XCTUnwrap(AudioCD.open(dir))
        XCTAssertEqual(cd.toc, okc)
        XCTAssertEqual(cd.files.count, 12)
        XCTAssertEqual(cd.files[10]?.lastPathComponent, "10 Audio Track.aiff")
    }

    /// Enhanced CD: a data track in a second session is left out, and the lead-out moves back 11400 sectors.
    func testEnhancedCDExcludesDataTrack() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ecd-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let s1: [String: Any] = ["Leadout Block": 30000, "Track Array": [
            ["Point": 1, "Start Block": 0, "Data": false], ["Point": 2, "Start Block": 15000, "Data": false]]]
        let s2: [String: Any] = ["Leadout Block": 60000, "Track Array": [["Point": 3, "Start Block": 41400, "Data": true]]]
        try PropertyListSerialization.data(fromPropertyList: ["Sessions": [s1, s2]], format: .xml, options: 0)
            .write(to: dir.appendingPathComponent(".TOC.plist"))
        let toc = try XCTUnwrap(CDTOC.read(volume: dir))
        XCTAssertEqual(toc.lastTrack, 2)
        XCTAssertEqual(toc.offsets, [150, 15150])
        XCTAssertEqual(toc.leadout, 41400 - 11400 + 150)
    }

    func testRipMetadataFromRelease() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "release", withExtension: "json", subdirectory: "Fixtures"))
        let r = try JSONDecoder().decode(MBRelease.self, from: Data(contentsOf: url))
        let (album, tracks) = RipAlbum.from(release: r, discID: okc.musicBrainzDiscID, trackCount: 12)
        XCTAssertEqual(album.album, "OK Computer")
        XCTAssertEqual(album.albumArtist, "Radiohead")
        XCTAssertEqual(album.year, 1997)
        XCTAssertNil(album.discNumber)
        XCTAssertEqual(tracks.count, 12)
        XCTAssertEqual(tracks[5].title, "Karma Police")
        let tag = album.tag(for: tracks[5], trackCount: 12)
        XCTAssertEqual(tag.trackNumber, 6)
        XCTAssertEqual(tag.trackCount, 12)
        XCTAssertEqual(tag.artist, "Radiohead")
    }
}

final class FingerprintTests: XCTestCase {
    let sample = """
    {"status": "ok", "results": [
      {"id": "a1", "score": 0.97, "recordings": [
        {"id": "rec-karma", "title": "Karma Police", "artists": [{"id": "x", "name": "Radiohead"}],
         "releasegroups": [{"id": "rg-okc", "title": "OK Computer", "type": "Album"}, {"id": "rg-best", "title": "The Best Of"}]}]},
      {"id": "a2", "score": 0.41, "recordings": [{"id": "rec-other", "title": "Karma Police (live)"}]}
    ]}
    """

    func testParse() throws {
        let m = try AcoustIDClient.parse(Data(sample.utf8))
        XCTAssertEqual(m.count, 2)
        XCTAssertEqual(m[0].recordingId, "rec-karma")
        XCTAssertEqual(m[0].artist, "Radiohead")
        XCTAssertEqual(m[0].releaseGroupIds, ["rg-okc", "rg-best"])
    }

    func testParseError() {
        let err = #"{"status": "error", "error": {"code": 4, "message": "invalid API key"}}"#
        XCTAssertThrowsError(try AcoustIDClient.parse(Data(err.utf8))) { e in
            XCTAssertTrue(e.localizedDescription.contains("invalid API key"))
        }
    }

    func testResolvePrefersSharedAlbum() {
        func m(_ rec: String, _ score: Double, _ rgs: [String]) -> AcoustIDMatch {
            AcoustIDMatch(score: score, recordingId: rec, title: rec, artist: "A", releaseGroupIds: rgs, releaseGroupTitles: [])
        }
        // track 1's top hit is from a compilation, but tracks 0 and 2 agree on the studio album
        let per: [Int: [AcoustIDMatch]] = [
            0: [m("r0", 0.95, ["album"])],
            1: [m("r1-comp", 0.96, ["comp"]), m("r1", 0.93, ["album"])],
            2: [m("r2", 0.9, ["album", "comp"])],
            3: [m("junk", 0.2, ["x"])],
        ]
        let r = IdentifyResult.resolve(per)
        XCTAssertEqual(r.dominantReleaseGroup, "album")
        XCTAssertEqual(r.hints[1], "r1")
        XCTAssertNil(r.hints[3])
    }

    func testGroupingSplitsAlbums() {
        func m(_ rec: String, _ rgs: [String], _ score: Double = 0.9) -> AcoustIDMatch {
            AcoustIDMatch(score: score, recordingId: rec, title: rec, artist: "A", releaseGroupIds: rgs, releaseGroupTitles: [])
        }
        let per: [Int: [AcoustIDMatch]] = [
            0: [m("a1", ["A", "Hits"])], 1: [m("a2", ["A"])], 2: [m("a3", ["A", "Hits"])],
            3: [m("b1", ["B"])], 4: [m("b2", ["B", "Hits"])],
            5: [m("loner", [])], 6: [m("nope", ["A"], 0.3)],
        ]
        let g = IdentifyGrouping.groups(per)
        XCTAssertEqual(g.count, 3)
        XCTAssertEqual(g[0].releaseGroup, "A"); XCTAssertEqual(g[0].indices, [0, 1, 2])
        XCTAssertEqual(g[1].releaseGroup, "B"); XCTAssertEqual(g[1].indices, [3, 4])
        XCTAssertNil(g[2].releaseGroup); XCTAssertEqual(g[2].hints, [5: "loner"])
    }

    func testHintsDriveMapping() {
        var a = Track(relativePath: "a"); a.title = "01 unknown"
        let rel = [ReleaseTrack(discNumber: 1, discCount: 1, trackNumber: 1, trackCount: 2, title: "Song A", artist: "X", length: 200, recordingId: "ra"),
                   ReleaseTrack(discNumber: 1, discCount: 1, trackNumber: 2, trackCount: 2, title: "Song B", artist: "X", length: 200, recordingId: "rb")]
        XCTAssertEqual(LookupMatcher.map(local: [a], release: rel, hints: [0: "rb"]), [0: 1])
    }

    func testFpcalcIfInstalled() throws {
        let vendor = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("vendor").path
        ExternalTools.extraDirs = [vendor]
        try XCTSkipIf(Fingerprinter.fpcalc == nil || ExternalTools.ffmpeg == nil, "fpcalc/ffmpeg not installed")
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("fp-\(UUID().uuidString).mp3")
        defer { try? FileManager.default.removeItem(at: u) }
        let r = try ExternalTools.run(ExternalTools.ffmpeg!, ["-nostdin", "-loglevel", "error", "-f", "lavfi", "-i",
                                                              "sine=frequency=440:duration=12", "-c:a", "libmp3lame", u.path])
        XCTAssertEqual(r.status, 0)
        let fp = try Fingerprinter.fingerprint(u)
        XCTAssertEqual(fp.duration, 12, accuracy: 1)
        XCTAssertFalse(fp.fingerprint.isEmpty)
    }
}
