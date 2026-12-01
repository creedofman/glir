import XCTest
@testable import GlirCore

final class AudiobookTests: XCTestCase {
    var tmp: URL!
    var media: URL!
    var volume: URL!
    var db: LibraryDatabase!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glir-ab-" + UUID().uuidString)
        media = tmp.appendingPathComponent("media")
        volume = tmp.appendingPathComponent("volume")
        for d in [media!, volume!] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        db = try LibraryDatabase()
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    func book(_ id: Int64, chapter n: Int, ext: String = "mp3", author: String = "Jane Author", title: String = "A Long Book") throws -> Track {
        var t = Track(relativePath: "")
        t.id = id; t.mediaKind = MediaKind.audiobook
        t.title = "Chapter \(n)"; t.artist = author; t.album = title; t.trackNumber = n; t.trackCount = 3
        t.relativePath = FileNaming.relativePath(for: t, ext: ext)
        let u = media.appendingPathComponent(t.relativePath)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = ext == "mp3" ? ID3Writer.build(t.makeTag()) : Data("ftypM4B fake mp4 \(n)".utf8)
        if ext == "mp3" { data.append(Data([0xFF, 0xFB, 0x90, 0x64, UInt8(n)])) }
        try data.write(to: u)
        t.fileSize = Int64(data.count)
        return t
    }

    func testBookPaths() throws {
        let t = try book(1, chapter: 2)
        XCTAssertEqual(t.relativePath, "Audiobooks/Jane Author/A Long Book/02 Chapter 2.mp3")
        XCTAssertEqual(DeviceProfile.innioasisY2.devicePath(for: t), "Audiobooks/Jane Author/A Long Book/02 Chapter 2.mp3")
        XCTAssertEqual(DeviceProfile.innioasisY2.devicePath(for: t, nestedBooks: false), "Audiobooks/Jane Author - A Long Book/02 Chapter 2.mp3")
        var m = t; m.mediaKind = MediaKind.music
        XCTAssertEqual(DeviceProfile.innioasisY2.devicePath(for: m), "Music/Jane Author/A Long Book/02 Chapter 2.mp3")
    }

    func testDetection() {
        XCTAssertTrue(LibraryImporter.looksLikeAudiobook(ext: "m4b", genre: nil))
        XCTAssertTrue(LibraryImporter.looksLikeAudiobook(ext: "mp3", genre: "Audiobook"))
        XCTAssertTrue(LibraryImporter.looksLikeAudiobook(ext: "mp3", genre: "Spoken Word"))
        XCTAssertFalse(LibraryImporter.looksLikeAudiobook(ext: "mp3", genre: "Rock"))
    }

    /// Books land in /Audiobooks (the only place the Y2 treats as audiobooks); M4B is copied byte-for-byte.
    func testSyncAudiobooks() throws {
        let c1 = try book(1, chapter: 1, ext: "m4a"), c2 = try book(2, chapter: 2, ext: "m4a")
        let m4b = try book(3, chapter: 1, ext: "m4b", author: "Other Author", title: "Single File Book")
        var song = Track(relativePath: "Band/Album/01 Song.mp3"); song.id = 9; song.title = "Song"; song.artist = "Band"; song.album = "Album"; song.trackNumber = 1
        let su = media.appendingPathComponent(song.relativePath)
        try FileManager.default.createDirectory(at: su.deletingLastPathComponent(), withIntermediateDirectories: true)
        var sd = ID3Writer.build(song.makeTag()); sd.append(Data([0xFF, 0xFB, 1])); try sd.write(to: su); song.fileSize = Int64(sd.count)
        let lib = [c1, c2, m4b, song]

        func run(_ s: DeviceSettings) throws -> SyncPlan {
            let (desired, lists) = SyncPlanner.selection(library: lib, playlists: [], settings: s)
            let manifest = SyncManifest.read(volume: volume)
            var opts = AudiobookOptions(); opts.combine = false; opts.cover = false
            let plan = SyncPlanner.plan(desired: desired, playlists: lists, manifest: manifest, profile: .innioasisY2,
                                        volume: volume, nestedBooks: s.nestedBooks, audiobooks: opts)
            try SyncEngine().run(plan, manifest: manifest, profile: .innioasisY2, volume: volume, mediaRoot: media, availableBytes: nil) { _ in }
            return plan
        }
        var s = DeviceSettings()
        let plan = try run(s)
        XCTAssertEqual(plan.copies.count, 4)
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("Audiobooks/Jane Author/A Long Book/01 Chapter 1.m4a").path))
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("Music/Band/Album/01 Song.mp3").path))
        let devM4B = volume.appendingPathComponent("Audiobooks/Other Author/Single File Book/Single File Book.m4a")
        XCTAssertEqual(try Data(contentsOf: devM4B), try Data(contentsOf: media.appendingPathComponent(m4b.relativePath)), "M4B (AAC) copied bit-for-bit, named .m4a")
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("Audiobooks/Jane Author/A Long Book/02 Chapter 2.m4a").path), "AAC M4A copied, named .m4a")

        // only one selected book; music untouched; the other book's folder is cleaned up
        s.audiobookScope = .selected
        s.books = [albumKey(m4b)]
        _ = try run(s)
        XCTAssertFalse(fm.fileExists(atPath: volume.appendingPathComponent("Audiobooks/Jane Author").path))
        XCTAssertTrue(fm.fileExists(atPath: devM4B.path))
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("Music/Band/Album/01 Song.mp3").path))
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("Audiobooks").path))

        // no audiobooks at all
        s.audiobookScope = .nothing
        _ = try run(s)
        XCTAssertFalse(fm.fileExists(atPath: devM4B.path))
        XCTAssertEqual(Set(SyncManifest.read(volume: volume).tracks.keys), ["9"])
    }

    /// Settings saved before audiobook support still load, with audiobooks defaulting to "all".
    func testLegacySettingsDecode() throws {
        let old = #"{"autoSync":true,"scope":"selected","onlyChecked":false,"playlistIds":[3],"artists":["A"],"albums":[],"genres":[],"manualTrackIds":[5]}"#
        let s = try JSONDecoder().decode(DeviceSettings.self, from: Data(old.utf8))
        XCTAssertTrue(s.autoSync)
        XCTAssertEqual(s.scope, .selected)
        XCTAssertEqual(s.playlistIds, [3])
        XCTAssertEqual(s.audiobookScope, .everything)
        XCTAssertTrue(s.nestedBooks)
    }

    /// Marking an MP3 as an audiobook moves it into Audiobooks/Author/Book/ (and back).
    func testChangeKindMovesFile() throws {
        var t = Track(relativePath: "")
        t.title = "Chapter 1"; t.artist = "Jane Author"; t.album = "A Long Book"; t.trackNumber = 1
        t.relativePath = FileNaming.relativePath(for: t)
        let u = media.appendingPathComponent(t.relativePath)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        var d = ID3Writer.build(t.makeTag()); d.append(Data([0xFF, 0xFB, 7])); try d.write(to: u)
        t = try db.insert(t)
        var e = TrackEdit(); e.mediaKind = MediaKind.audiobook
        let moved = try LibraryEditor(db: db, mediaRoot: media).apply(e, to: [t])[0]
        XCTAssertEqual(moved.relativePath, "Audiobooks/Jane Author/A Long Book/01 Chapter 1.mp3")
        XCTAssertTrue(moved.isAudiobook)
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.appendingPathComponent("Jane Author").path))
        try db.setBookmark(id: moved.id!, seconds: 123.5)
        let stored = try db.track(id: moved.id!)!
        XCTAssertEqual(stored.bookmark, 123.5)
        XCTAssertEqual(stored.dateModified.timeIntervalSince1970, moved.dateModified.timeIntervalSince1970, accuracy: 0.01,
                       "saving a resume position must not trigger a re-sync")
    }

    /// Real M4B with a chapter: tag edit keeps audio + chapters (needs ffmpeg).
    func testM4BTagEditKeepsChapters() throws {
        guard let ffmpeg = ExternalTools.ffmpeg, let ffprobe = ExternalTools.ffprobe else { throw XCTSkip("ffmpeg not installed") }
        let meta = tmp.appendingPathComponent("chapters.txt")
        try ";FFMETADATA1\ntitle=Old Title\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=2000\ntitle=Intro\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=2000\nEND=4000\ntitle=Part One\n"
            .write(to: meta, atomically: true, encoding: .utf8)
        let u = tmp.appendingPathComponent("book.m4b")
        let r = try ExternalTools.run(ffmpeg, ["-nostdin", "-loglevel", "error", "-f", "lavfi", "-i", "sine=duration=4",
                                               "-i", meta.path, "-map_metadata", "1", "-map_chapters", "1", "-c:a", "aac", u.path])
        XCTAssertEqual(r.status, 0, r.stderr)
        let coverURL = tmp.appendingPathComponent("c.jpg")
        _ = try ExternalTools.run(ffmpeg, ["-nostdin", "-loglevel", "error", "-f", "lavfi", "-i", "color=red:s=64x64",
                                           "-frames:v", "1", coverURL.path])
        var t = Track(relativePath: "book.m4b"); t.title = "New Title"; t.artist = "Jane Author"; t.album = "The Book"; t.trackNumber = 1
        try MP4Tagger.write(t, artwork: .set(try Data(contentsOf: coverURL)), to: u)
        let probe = try ExternalTools.run(ffprobe, ["-v", "error", "-print_format", "json", "-show_format", "-show_chapters", "-show_streams", u.path])
        let j = try JSONSerialization.jsonObject(with: probe.stdout) as! [String: Any]
        let tags = (j["format"] as! [String: Any])["tags"] as! [String: Any]
        XCTAssertEqual(tags["title"] as? String, "New Title")
        XCTAssertEqual(tags["album"] as? String, "The Book")
        XCTAssertEqual((j["chapters"] as! [Any]).count, 2, "chapters survive")
        XCTAssertTrue((j["streams"] as! [[String: Any]]).contains { ($0["codec_type"] as? String) == "video" }, "cover attached")
        XCTAssertNotNil(ArtworkReader.artwork(u))
    }
}
