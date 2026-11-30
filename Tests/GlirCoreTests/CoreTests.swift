import XCTest
@testable import GlirCore

final class ID3Tests: XCTestCase {
    func testRoundTripASCIIAndUnicode() {
        var t = ID3Tag()
        t.title = "Café Über"; t.artist = "Sigur Rós"; t.albumArtist = "Various Artists"
        t.album = "Plain Album"; t.genre = "Rock"; t.composer = "Someone"; t.comment = "Ünïcode comment"
        t.year = 1999; t.trackNumber = 3; t.trackCount = 12; t.discNumber = 2; t.discCount = 2
        t.compilation = true
        t.artwork = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 0, 0, 4])
        let data = ID3Writer.build(t)
        guard let r = ID3Reader.read(data: data) else { return XCTFail("no tag") }
        XCTAssertEqual(r.title, t.title)
        XCTAssertEqual(r.artist, t.artist)
        XCTAssertEqual(r.albumArtist, t.albumArtist)
        XCTAssertEqual(r.album, t.album)
        XCTAssertEqual(r.genre, "Rock")
        XCTAssertEqual(r.composer, "Someone")
        XCTAssertEqual(r.comment, "Ünïcode comment")
        XCTAssertEqual(r.year, 1999)
        XCTAssertEqual(r.trackNumber, 3); XCTAssertEqual(r.trackCount, 12)
        XCTAssertEqual(r.discNumber, 2); XCTAssertEqual(r.discCount, 2)
        XCTAssertTrue(r.compilation)
        XCTAssertEqual(r.artwork, t.artwork)
        XCTAssertEqual(r.artworkMIME, "image/jpeg")
    }

    func testStripTagsKeepsAudio() {
        let audio = Data([0xFF, 0xFB, 0x90, 0x64, 9, 9, 9])
        var file = ID3Writer.build(ID3Tag())
        file.append(audio)
        var v1 = Data("TAG".utf8); v1.append(Data(count: 125))
        file.append(v1)
        XCTAssertEqual(ID3Writer.stripTags(file), audio)
    }

    func testWriteToFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp3")
        try Data([0xFF, 0xFB, 0x90, 0x64, 1, 2, 3]).write(to: url)
        var t = ID3Tag(); t.title = "First"
        try ID3Writer.write(t, to: url)
        t.title = "Second"
        try ID3Writer.write(t, to: url)
        XCTAssertEqual(ID3Reader.read(url: url)?.title, "Second")
        XCTAssertEqual(ID3Writer.stripTags(try Data(contentsOf: url)), Data([0xFF, 0xFB, 0x90, 0x64, 1, 2, 3]))
    }

    func testGenreResolve() {
        XCTAssertEqual(Genres.resolve("(17)"), "Rock")
        XCTAssertEqual(Genres.resolve("(17)Rock & Roll"), "Rock & Roll")
        XCTAssertEqual(Genres.resolve("8"), "Jazz")
        XCTAssertEqual(Genres.resolve("Shoegaze"), "Shoegaze")
    }
}

final class NamingTests: XCTestCase {
    func testSanitize() {
        XCTAssertEqual(FileNaming.sanitize("AC/DC: Live?"), "AC_DC_ Live_")
        XCTAssertEqual(FileNaming.sanitize("..hidden. "), "hidden")
        XCTAssertEqual(FileNaming.sanitize(""), "_")
    }

    func testRelativePath() {
        var t = Track(relativePath: "")
        t.title = "Song"; t.artist = "Band"; t.album = "Record"; t.trackNumber = 4
        XCTAssertEqual(FileNaming.relativePath(for: t), "Band/Record/04 Song.mp3")
        t.discNumber = 2; t.discCount = 2
        XCTAssertEqual(FileNaming.relativePath(for: t), "Band/Record/2-04 Song.mp3")
        t.compilation = true
        XCTAssertEqual(FileNaming.relativePath(for: t), "Compilations/Record/2-04 Song.mp3")
    }

    func testUnique() {
        let taken: Set = ["A/B/01 X.mp3", "A/B/01 X 2.mp3"]
        XCTAssertEqual(FileNaming.unique("A/B/01 X.mp3") { taken.contains($0) }, "A/B/01 X 3.mp3")
    }
}

final class DatabaseTests: XCTestCase {
    func testPlaylists() throws {
        let db = try LibraryDatabase()
        var ids: [Int64] = []
        for i in 1...3 {
            var t = Track(relativePath: "a/\(i).mp3"); t.title = "T\(i)"
            ids.append(try db.insert(t).id!)
        }
        let p = try db.createPlaylist(name: "Mix", trackIds: [ids[2], ids[0]])
        try db.addTracks([ids[1]], toPlaylist: p.id!)
        XCTAssertEqual(try db.trackIds(inPlaylist: p.id!), [ids[2], ids[0], ids[1]])
        try db.deleteTracks(ids: [ids[0]])
        XCTAssertEqual(try db.trackIds(inPlaylist: p.id!), [ids[2], ids[1]])
        try db.markPlayed(id: ids[1])
        XCTAssertEqual(try db.track(id: ids[1])?.playCount, 1)
    }
}
