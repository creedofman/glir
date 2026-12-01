import XCTest
@testable import GlirCore

final class EditorTests: XCTestCase {
    var tmp: URL!
    var db: LibraryDatabase!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glir-edit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        db = try LibraryDatabase()
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    let audio = Data([0xFF, 0xFB, 0x90, 0x64] + Array(repeating: UInt8(7), count: 64))

    func addTrack(title: String, artist: String, album: String, n: Int, art: Data? = nil,
                  extra: [(String, Data)] = []) throws -> Track {
        var t = Track(relativePath: "")
        t.title = title; t.artist = artist; t.album = album; t.trackNumber = n
        t.relativePath = FileNaming.relativePath(for: t)
        var data = ID3Writer.build(t.makeTag(artwork: art), extraFrames: extra)
        data.append(audio)
        let u = tmp.appendingPathComponent(t.relativePath)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: u)
        t.fileSize = Int64(data.count)
        return try db.insert(t)
    }

    func txxx(_ desc: String, _ value: String) -> Data {
        var d = Data([0]); d.append(Data(desc.utf8)); d.append(0); d.append(Data(value.utf8)); return d
    }

    func testEditRewritesTagRenamesAndPreservesOtherFrames() throws {
        let art = Data([0xFF, 0xD8, 0xFF, 0xE0, 9, 9, 9])
        let t = try addTrack(title: "Untitled 1", artist: "Unknwon", album: "Demo", n: 1, art: art,
                             extra: [("TXXX", txxx("REPLAYGAIN_TRACK_GAIN", "-6.2 dB"))])
        let editor = LibraryEditor(db: db, mediaRoot: tmp)
        var e = TrackEdit()
        e.title = "Opening Theme"
        e.artist = "Known Artist"
        e.trackCount = .some(10)
        e.year = .some(2001)
        let out = try editor.apply(e, to: [t])[0]

        XCTAssertEqual(out.relativePath, "Known Artist/Demo/01 Opening Theme.mp3")
        let url = tmp.appendingPathComponent(out.relativePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("Unknwon").path), "old folder pruned")
        let tag = ID3Reader.read(url: url)!
        XCTAssertEqual(tag.title, "Opening Theme")
        XCTAssertEqual(tag.artist, "Known Artist")
        XCTAssertEqual(tag.trackCount, 10)
        XCTAssertEqual(tag.year, 2001)
        XCTAssertEqual(tag.artwork, art, "artwork kept")
        let frames = ID3Reader.rawFrames(url: url)!.frames
        XCTAssertTrue(frames.contains { $0.0 == "TXXX" && String(decoding: $0.1, as: UTF8.self).contains("-6.2 dB") })
        XCTAssertEqual(ID3Writer.stripTags(try Data(contentsOf: url)), audio, "audio untouched")
        let stored = try db.track(id: t.id!)!
        XCTAssertEqual(stored.title, "Opening Theme")
        XCTAssertEqual(stored.relativePath, out.relativePath)
        XCTAssertGreaterThan(stored.dateModified, t.dateModified)
    }

    func testBatchEditAlbumAndArtwork() throws {
        let a = try addTrack(title: "One", artist: "X", album: "Old", n: 1)
        let b = try addTrack(title: "Two", artist: "X", album: "Old", n: 2)
        var e = TrackEdit()
        e.album = "New Album"
        e.artwork = .set(Data([0xFF, 0xD8, 1, 2]))
        let out = try LibraryEditor(db: db, mediaRoot: tmp).apply(e, to: [a, b])
        XCTAssertEqual(out.map(\.relativePath), ["X/New Album/01 One.mp3", "X/New Album/02 Two.mp3"])
        XCTAssertEqual(out.map(\.title), ["One", "Two"], "untouched fields keep per-track values")
        for t in out {
            XCTAssertTrue(t.hasArtwork)
            XCTAssertEqual(ID3Reader.read(url: tmp.appendingPathComponent(t.relativePath))?.album, "New Album")
        }
        var r = TrackEdit(); r.artwork = .remove
        let cleared = try LibraryEditor(db: db, mediaRoot: tmp).apply(r, to: [out[0]])[0]
        XCTAssertFalse(cleared.hasArtwork)
        XCTAssertNil(ID3Reader.read(url: tmp.appendingPathComponent(cleared.relativePath))?.artwork)
    }

    func testRatingOnlyDoesNotTouchFile() throws {
        let a = try addTrack(title: "One", artist: "X", album: "A", n: 1)
        let url = tmp.appendingPathComponent(a.relativePath)
        let before = try Data(contentsOf: url)
        var e = TrackEdit(); e.rating = 80
        let out = try LibraryEditor(db: db, mediaRoot: tmp).apply(e, to: [a])[0]
        XCTAssertEqual(out.rating, 80)
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testCaseOnlyRename() throws {
        let a = try addTrack(title: "one", artist: "X", album: "A", n: 1)
        var e = TrackEdit(); e.title = "One"
        let out = try LibraryEditor(db: db, mediaRoot: tmp).apply(e, to: [a])[0]
        XCTAssertEqual(out.relativePath, "X/A/01 One.mp3")
        let names = try FileManager.default.contentsOfDirectory(atPath: tmp.appendingPathComponent("X/A").path)
        XCTAssertEqual(names, ["01 One.mp3"])
    }

    /// An ID3v2.4 tag with UTF-8 text gets converted to a valid v2.3 tag, keeping extra frames.
    func testV24Conversion() throws {
        func syncsafe(_ n: Int) -> [UInt8] { [UInt8((n >> 21) & 0x7f), UInt8((n >> 14) & 0x7f), UInt8((n >> 7) & 0x7f), UInt8(n & 0x7f)] }
        func frame(_ id: String, _ payload: [UInt8]) -> [UInt8] { Array(id.utf8) + syncsafe(payload.count) + [0, 0] + payload }
        let body = frame("TIT2", [3] + Array("Café".utf8)) + frame("TXXX", [3] + Array("MOOD".utf8) + [0] + Array("Ünïcode".utf8))
            + frame("TSOP", [3] + Array("Band, The".utf8))
        var file = [0x49, 0x44, 0x33, 4, 0, 0] + syncsafe(body.count) + body
        file += Array(audio)
        let url = tmp.appendingPathComponent("X/A/01 Café.mp3")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(file).write(to: url)
        var t = Track(relativePath: "X/A/01 Café.mp3"); t.title = "Café"; t.artist = "X"; t.album = "A"; t.trackNumber = 1
        t = try db.insert(t)
        var e = TrackEdit(); e.genre = "Folk"
        let out = try LibraryEditor(db: db, mediaRoot: tmp).apply(e, to: [t])[0]
        let u = tmp.appendingPathComponent(out.relativePath)
        let raw = ID3Reader.rawFrames(url: u)!
        XCTAssertEqual(raw.major, 3)
        let tx = raw.frames.first { $0.0 == "TXXX" }!.1
        XCTAssertEqual(tx.first, 1, "re-encoded as UTF-16")
        XCTAssertTrue(ID3Reader.decode(tx[1...], encoding: 1).contains("Ünïcode"))
        XCTAssertEqual(ID3Reader.text(raw.frames.first { $0.0 == "TSOP" }!.1), "Band, The")
        XCTAssertEqual(ID3Reader.read(url: u)?.genre, "Folk")
        XCTAssertEqual(ID3Reader.read(url: u)?.title, "Café")
    }
}

final class ExtendedTagEditTests: XCTestCase {
    func testEditPreservesFileOnlySortFieldsAndWritesNew() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glir-ext-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let db = try LibraryDatabase()
        var tag = ID3Tag(); tag.title = "Song"; tag.artist = "The Band"; tag.album = "Alb"; tag.sortArtist = "Band, The"; tag.lyrics = "hello"
        var t = Track(relativePath: "The Band/Alb/Song.mp3"); t.title = "Song"; t.artist = "The Band"; t.album = "Alb"
        let u = tmp.appendingPathComponent(t.relativePath)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (ID3Writer.build(tag) + Data([0xFF, 0xFB, 0x90, 0x64] + Array(repeating: UInt8(7), count: 64))).write(to: u)
        t = try db.insert(t)   // library doesn't know the file's sort/lyrics yet
        var e = TrackEdit(); e.grouping = "Set A"; e.bpm = .some(120); e.sortAlbum = "Aaa"
        let out = try LibraryEditor(db: db, mediaRoot: tmp).apply(e, to: [t])
        let read = try XCTUnwrap(ID3Reader.read(url: tmp.appendingPathComponent(out[0].relativePath)))
        XCTAssertEqual(read.sortArtist, "Band, The")
        XCTAssertEqual(read.lyrics, "hello")
        XCTAssertEqual(read.grouping, "Set A"); XCTAssertEqual(read.bpm, 120); XCTAssertEqual(read.sortAlbum, "Aaa")
        XCTAssertEqual(try db.track(id: t.id!)?.sortArtist, "Band, The")
        XCTAssertEqual(try db.backfillExtendedTags(mediaRoot: tmp), 0)
    }

    func testBackfillReadsFiles() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glir-bf-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let db = try LibraryDatabase()
        var tag = ID3Tag(); tag.title = "S"; tag.sortTitle = "Ess"; tag.bpm = 99
        var t = Track(relativePath: "s.mp3")
        try (ID3Writer.build(tag) + Data([0xFF, 0xFB, 0x90, 0x64])).write(to: tmp.appendingPathComponent("s.mp3"))
        t = try db.insert(t)
        XCTAssertEqual(try db.backfillExtendedTags(mediaRoot: tmp), 1)
        let b = try XCTUnwrap(db.track(id: t.id!))
        XCTAssertEqual(b.sortTitle, "Ess"); XCTAssertEqual(b.bpm, 99)
    }
}
