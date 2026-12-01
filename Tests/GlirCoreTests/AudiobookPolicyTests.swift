import XCTest
import ImageIO
@testable import GlirCore

/// Device format policy, DRM refusal, series layout, path inference, adopt and cleanup.
final class AudiobookPolicyTests: XCTestCase {
    var tmp: URL!, media: URL!, volume: URL!, cache: TranscodeCache!
    let fm = FileManager.default

    override func setUpWithError() throws {
        tmp = fm.temporaryDirectory.appendingPathComponent("glir-abp-" + UUID().uuidString)
        media = tmp.appendingPathComponent("media"); volume = tmp.appendingPathComponent("volume")
        for d in [media!, volume!] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        cache = TranscodeCache(folder: tmp.appendingPathComponent("cache"))
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: tmp) }

    // MARK: helpers

    @discardableResult
    func fake(_ id: Int64, _ rel: String, author: String = "Jane Author", album: String = "A Long Book", title: String? = nil,
              n: Int? = nil, of: Int? = nil, series: String = "", part: Int? = nil, duration: Double = 100) throws -> Track {
        var t = Track(relativePath: rel)
        t.id = id; t.mediaKind = MediaKind.audiobook; t.artist = author; t.albumArtist = author; t.album = album
        t.title = title ?? album; t.trackNumber = n; t.trackCount = of; t.series = series; t.seriesPart = part; t.duration = duration
        let u = media.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let d = Data("fake audio \(id) \(rel)".utf8)
        try d.write(to: u)
        t.fileSize = Int64(d.count)
        return t
    }

    func opts(combine: Bool = true, cover: Bool = true, junk: Bool = true, kbps: Int = 64) -> AudiobookOptions {
        var o = AudiobookOptions(); o.combine = combine; o.cover = cover; o.cleanJunk = junk; o.kbps = kbps; return o
    }

    @discardableResult
    func sync(_ lib: [Track], _ o: AudiobookOptions, real: Bool = false) throws -> (SyncPlan, SyncEngine) {
        let manifest = SyncManifest.read(volume: volume)
        let plan = SyncPlanner.plan(desired: lib, playlists: [], manifest: manifest, profile: .innioasisY2, volume: volume,
                                    audiobooks: o, mediaRoot: real ? media : nil)
        let engine = SyncEngine()
        try engine.run(plan, manifest: manifest, profile: .innioasisY2, volume: volume, mediaRoot: media, availableBytes: nil, cache: cache) { _ in }
        return (plan, engine)
    }

    func ffmpeg(_ args: [String]) throws {
        guard let f = ExternalTools.ffmpeg else { throw XCTSkip("ffmpeg not installed") }
        let r = try ExternalTools.run(f, ["-nostdin", "-y", "-loglevel", "error"] + args)
        XCTAssertEqual(r.status, 0, r.stderr)
    }

    func probeJSON(_ u: URL) throws -> [String: Any] {
        guard let p = ExternalTools.ffprobe else { throw XCTSkip("ffprobe not installed") }
        let r = try ExternalTools.run(p, ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", "-show_chapters", u.path])
        return try JSONSerialization.jsonObject(with: r.stdout) as! [String: Any]
    }

    // MARK: DRM

    func testDRMDetectionFromFFprobeJSON() {
        func json(codec: String, tag: String) -> Data {
            Data(#"{"streams":[{"codec_type":"audio","codec_name":"\#(codec)","codec_tag_string":"\#(tag)","channels":2}],"format":{"duration":"3600.5"}}"#.utf8)
        }
        XCTAssertNil(DRMCheck.protection(ext: "m4b", ffprobeJSON: json(codec: "aac", tag: "mp4a")))
        XCTAssertNotNil(DRMCheck.protection(ext: "m4b", ffprobeJSON: json(codec: "none", tag: "drms")))
        XCTAssertNotNil(DRMCheck.protection(ext: "m4a", ffprobeJSON: json(codec: "none", tag: "aavd")))
        XCTAssertNotNil(DRMCheck.protection(ext: "m4a", ffprobeJSON: json(codec: "aax", tag: "mp4a")))
        XCTAssertNotNil(DRMCheck.protection(ext: "aax", ffprobeJSON: json(codec: "aac", tag: "mp4a")))
        XCTAssertNotNil(DRMCheck.protection(ext: "aaxc", info: nil))
        XCTAssertNotNil(DRMCheck.protection(ext: "m4p", info: nil))
        XCTAssertNil(DRMCheck.protection(ext: "mp3", info: nil))
        XCTAssertEqual(AudioProbe.parse(json(codec: "aac", tag: "mp4a"))?.duration, 3600.5)
    }

    func testProtectedTrackIsNeverSynced() throws {
        let ok = try fake(1, "Audiobooks/A/Fine/Fine.m4a", album: "Fine")
        let bad = try fake(2, "Audiobooks/A/Locked/Locked.aax", album: "Locked")
        let (plan, _) = try sync([ok, bad], opts(cover: false))
        XCTAssertEqual(plan.protected.map(\.0.id), [2])
        XCTAssertEqual(plan.copies.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: volume.appendingPathComponent("Audiobooks/Jane Author/Locked").path))
        XCTAssertNil(SyncManifest.read(volume: volume).tracks["2"])
    }

    func testImportRefusesProtectedFiles() async throws {
        let db = try LibraryDatabase()
        let imp = LibraryImporter(db: db, mediaRoot: media)
        let f = tmp.appendingPathComponent("Locked Book.aax"); try Data("x".utf8).write(to: f)
        let ok = tmp.appendingPathComponent("a.m4b"); try Data("x".utf8).write(to: ok)
        XCTAssertTrue(LibraryImporter.collectFiles([tmp]).contains { $0.lastPathComponent == f.lastPathComponent }, "protected files are collected so they can be refused")
        let r = await imp.importFiles([f], progress: { _ in })
        XCTAssertEqual(r.protectedFiles, [f])
        XCTAssertTrue(r.protectedMessage?.contains("Locked Book.aax") == true)
        XCTAssertTrue(try db.allTracks().isEmpty)
    }

    // MARK: layout

    func testLayouts() throws {
        let p = DeviceProfile.innioasisY2
        let series = try fake(1, "x.m4a", author: "J.R.R. Tolkien", album: "The Fellowship of the Ring", series: "The Lord of the Rings", part: 1)
        XCTAssertEqual(p.devicePath(for: series, extensionOverride: "m4a", single: true),
                       "Audiobooks/J.R.R. Tolkien/The Lord of the Rings/1 - The Fellowship of the Ring/1 - The Fellowship of the Ring.m4a")
        let single = try fake(2, "y.m4a", author: "Madeleine L'Engle", album: "A Wrinkle in Time")
        XCTAssertEqual(p.devicePath(for: single, extensionOverride: "m4a", single: true), "Audiobooks/Madeleine L'Engle/A Wrinkle in Time/A Wrinkle in Time.m4a")
        XCTAssertEqual(p.devicePath(for: single, nestedBooks: false, extensionOverride: "m4a", single: true), "Audiobooks/Madeleine L'Engle - A Wrinkle in Time/A Wrinkle in Time.m4a")
        let part = try fake(3, "z.mp3", title: "The Beginning", n: 3, of: 9)
        XCTAssertEqual(p.devicePath(for: part, extensionOverride: "m4a", single: false), "Audiobooks/Jane Author/A Long Book/03 The Beginning.m4a")
        // library layout follows the same shape
        XCTAssertEqual(FileNaming.relativePath(for: series, ext: "m4b"), "Audiobooks/J.R.R. Tolkien/The Lord of the Rings/1 - The Fellowship of the Ring/1 - The Fellowship of the Ring.m4b")
        XCTAssertEqual(FileNaming.relativePath(for: single, ext: "m4a"), "Audiobooks/Madeleine L'Engle/A Wrinkle in Time/A Wrinkle in Time.m4a")
    }

    func testPlannerGroupsBooks() throws {
        let parts = try (1...3).map { try fake(Int64($0), "Audiobooks/Jane Author/A Long Book/0\($0).mp3", title: "Chapter \($0)", n: $0, of: 3) }
        let lone = try fake(10, "Audiobooks/Other/Solo/Solo.flac", author: "Other", album: "Solo")
        let aac = try fake(11, "Audiobooks/Other/Done/Done.m4b", author: "Other", album: "Done")
        let merged = SyncPlanner.plan(desired: parts + [lone, aac], playlists: [], manifest: SyncManifest(), profile: .innioasisY2, volume: volume, audiobooks: opts())
        let byPath = Dictionary(uniqueKeysWithValues: merged.copies.map { ($0.path, $0) })
        XCTAssertEqual(merged.copies.count, 3)
        XCTAssertEqual(byPath["Audiobooks/Jane Author/A Long Book/A Long Book.m4a"]?.members.count, 3)
        XCTAssertEqual(byPath["Audiobooks/Jane Author/A Long Book/A Long Book.m4a"]?.action, .merge(64))
        XCTAssertEqual(byPath["Audiobooks/Other/Solo/Solo.m4a"]?.action, .aac(64), "FLAC is converted")
        XCTAssertEqual(byPath["Audiobooks/Other/Done/Done.m4a"]?.action, .copy, "AAC M4B is copied")
        XCTAssertEqual(Set(merged.assignedPaths.filter { [1, 2, 3].contains($0.key) }.values).count, 1)
        let split = SyncPlanner.plan(desired: parts, playlists: [], manifest: SyncManifest(), profile: .innioasisY2, volume: volume, audiobooks: opts(combine: false, kbps: 96))
        XCTAssertEqual(split.copies.map(\.path).sorted(), (1...3).map { "Audiobooks/Jane Author/A Long Book/0\($0) Chapter \($0).m4a" })
        XCTAssertTrue(split.copies.allSatisfy { $0.action == .aac(96) })
        // merge key follows ids, modification times and bit rate
        let k = AudiobookPlanner.mergeKey(parts, kbps: 64)
        var touched = parts; touched[1].dateModified = Date().addingTimeInterval(500)
        XCTAssertNotEqual(k, AudiobookPlanner.mergeKey(touched, kbps: 64))
        XCTAssertNotEqual(k, AudiobookPlanner.mergeKey(parts, kbps: 96))
        XCTAssertEqual(k, AudiobookPlanner.mergeKey(parts, kbps: 64))
    }

    func testAlacIsConvertedNotCopied() {
        XCTAssertTrue(AudiobookPolicy.canCopy(ext: "m4b", info: AudioInfo(codecName: "aac")))
        XCTAssertFalse(AudiobookPolicy.canCopy(ext: "m4a", info: AudioInfo(codecName: "alac")))
        XCTAssertFalse(AudiobookPolicy.canCopy(ext: "mp3", info: nil))
        XCTAssertFalse(AudiobookPolicy.canCopy(ext: "flac", info: nil))
    }

    // MARK: series tags

    func testSeriesTagRoundTrips() throws {
        var t = Track(relativePath: "a.mp3"); t.title = "Book"; t.series = "Saga"; t.seriesPart = 4
        let u = tmp.appendingPathComponent("s.mp3")
        var d = ID3Writer.build(t.makeTag()); d.append(Data([0xFF, 0xFB, 0x90, 0x64])); try d.write(to: u)
        let tag = try XCTUnwrap(ID3Reader.read(url: u))
        XCTAssertEqual(tag.series, "Saga"); XCTAssertEqual(tag.seriesPart, 4)
        var e = t; e.series = "Other"; e.seriesPart = 5
        try ID3Writer.update(e.makeTag(), at: u)
        let again = try XCTUnwrap(ID3Reader.read(url: u))
        XCTAssertEqual(again.series, "Other"); XCTAssertEqual(again.seriesPart, 5)
        XCTAssertEqual(ID3Reader.rawFrames(url: u)!.frames.filter { $0.0 == "TXXX" }.count, 2, "no duplicate TXXX frames after an edit")
        XCTAssertEqual(MP4Series.parse("The Expanse #3")?.0, "The Expanse"); XCTAssertEqual(MP4Series.parse("The Expanse #3")?.1, 3)
        XCTAssertNil(MP4Series.parse("Just a grouping"))
        t.seriesPart = 2
        XCTAssertEqual(MP4Series.grouping(for: t), "Saga #2")
    }

    func testSeriesColumnsPersistAndEdit() throws {
        let db = try LibraryDatabase()
        var t = Track(relativePath: "Audiobooks/A/B/B.m4a"); t.mediaKind = MediaKind.audiobook; t.title = "B"; t.album = "B"; t.artist = "A"
        t.series = "Saga"; t.seriesPart = 2
        let saved = try db.insert(t)
        XCTAssertEqual(try db.track(id: saved.id!)?.series, "Saga")
        XCTAssertEqual(try db.track(id: saved.id!)?.seriesPart, 2)
        var e = TrackEdit(); e.seriesPart = .some(7)
        XCTAssertEqual(e.applied(to: saved).seriesPart, 7)
        XCTAssertEqual(e.inverse(restoring: saved).seriesPart, .some(2))
        XCTAssertTrue(e.touchesFile)
    }

    // MARK: inference

    func testPathInference() {
        let a = PathInference.infer(url: URL(fileURLWithPath: "/Volumes/X/Audiobooks/J.R.R. Tolkien/The Lord of the Rings/1 - The Fellowship of the Ring/The Fellowship of the Ring.m4a"))
        XCTAssertEqual(a.author, "J.R.R. Tolkien"); XCTAssertEqual(a.series, "The Lord of the Rings")
        XCTAssertEqual(a.seriesPart, 1); XCTAssertEqual(a.album, "The Fellowship of the Ring")
        let b = PathInference.infer(url: URL(fileURLWithPath: "/Users/me/Audiobooks/Madeleine L'Engle/A Wrinkle in Time/A Wrinkle in Time.m4a"))
        XCTAssertEqual(b.author, "Madeleine L'Engle"); XCTAssertEqual(b.album, "A Wrinkle in Time"); XCTAssertNil(b.series); XCTAssertEqual(b.title, "A Wrinkle in Time")
        let c = PathInference.infer(url: URL(fileURLWithPath: "/Users/me/Audiobooks/Author/Series/2 - Second Book.m4a"))
        XCTAssertEqual(c.series, "Series"); XCTAssertEqual(c.seriesPart, 2); XCTAssertEqual(c.album, "Second Book")
        let d = PathInference.infer(url: URL(fileURLWithPath: "/tmp/Someone/Some Book/part.mp3"))
        XCTAssertEqual(d.author, "Someone"); XCTAssertEqual(d.album, "Some Book"); XCTAssertEqual(d.title, "part")
        XCTAssertNil(PathInference.numbered("2001 - A Space Odyssey"))
        XCTAssertEqual(PathInference.numbered("03. Chapter")?.0, 3)
        // fills only what the tags left empty
        var t = Track(relativePath: ""); t.album = "Tagged Album"
        PathInference.fill(&t, from: URL(fileURLWithPath: "/m/Audiobooks/Au/Se/4 - Bk/Bk.m4a"), tagHadTitle: false)
        XCTAssertEqual(t.album, "Tagged Album"); XCTAssertEqual(t.artist, "Au"); XCTAssertEqual(t.series, "Se"); XCTAssertEqual(t.seriesPart, 4)
    }

    func testAudiobookDetection() {
        XCTAssertTrue(AudiobookDetector.isUnderAudiobooksFolder(URL(fileURLWithPath: "/Volumes/D/Audiobooks/A/B/B.m4a")))
        XCTAssertTrue(AudiobookDetector.isUnderAudiobooksFolder(URL(fileURLWithPath: "/x/Audiobooks/A/B/01.mp3")))
        XCTAssertFalse(AudiobookDetector.isUnderAudiobooksFolder(URL(fileURLWithPath: "/x/Music/A/B/01.mp3")))
        XCTAssertFalse(AudiobookDetector.isUnderAudiobooksFolder(URL(fileURLWithPath: "/x/Audiobooks/A/B/01.flac")))
        XCTAssertTrue(LibraryImporter.looksLikeAudiobook(ext: "m4a", genre: nil, url: URL(fileURLWithPath: "/x/Audiobooks/A/B/B.m4a")))
        XCTAssertFalse(LibraryImporter.looksLikeAudiobook(ext: "m4a", genre: nil, url: URL(fileURLWithPath: "/x/Music/A/B/B.m4a")))
        XCTAssertTrue(AudiobookDetector.isCandidate(ext: "m4a", chapters: 3, duration: 3601))
        XCTAssertFalse(AudiobookDetector.isCandidate(ext: "m4a", chapters: 2, duration: 9000))
        XCTAssertFalse(AudiobookDetector.isCandidate(ext: "m4a", chapters: 9, duration: 1800))
        XCTAssertFalse(AudiobookDetector.isCandidate(ext: "mp3", chapters: 9, duration: 9000))
    }

    // MARK: cleanup and clashes

    func testJunkNames() {
        for n in [".DS_Store", "._Book.m4a", "Thumbs.db", "desktop.ini", ".glir-ABC.tmp", ".crate-1.tmp"] { XCTAssertTrue(JunkCleaner.isJunk(n), n) }
        for n in ["Book.m4a", "cover.jpg", "Book.chapters.txt", ".hidden", "notes.tmp"] { XCTAssertFalse(JunkCleaner.isJunk(n), n) }
    }

    func testCleanupAndClashesNeverTouchUserFiles() throws {
        let b = try fake(1, "Audiobooks/Jane Author/A Long Book/A Long Book.m4a")
        let book = volume.appendingPathComponent("Audiobooks/Jane Author/A Long Book")
        try fm.createDirectory(at: book, withIntermediateDirectories: true)
        try Data("USER BOOK".utf8).write(to: book.appendingPathComponent("A Long Book.m4a"))
        try Data("chapters".utf8).write(to: book.appendingPathComponent("A Long Book.chapters.txt"))
        try Data("USER COVER".utf8).write(to: book.appendingPathComponent("cover.jpg"))
        for n in [".DS_Store", "._A Long Book.m4a", "Thumbs.db"] { try Data("j".utf8).write(to: book.appendingPathComponent(n)) }
        let emptyJunk = volume.appendingPathComponent("Audiobooks/Old Author/Old Book")
        try fm.createDirectory(at: emptyJunk, withIntermediateDirectories: true)
        try Data("j".utf8).write(to: emptyJunk.appendingPathComponent(".DS_Store"))
        let userEmpty = volume.appendingPathComponent("Audiobooks/Mine/Untouched/Folder")
        try fm.createDirectory(at: userEmpty, withIntermediateDirectories: true)

        let (plan, engine) = try sync([b], opts(cover: true))
        XCTAssertEqual(plan.clashes.count, 1)
        XCTAssertEqual(plan.clashes[0].1, "Audiobooks/Jane Author/A Long Book/A Long Book 2.m4a")
        XCTAssertEqual(try String(contentsOf: book.appendingPathComponent("A Long Book.m4a")), "USER BOOK")
        XCTAssertTrue(fm.fileExists(atPath: book.appendingPathComponent("A Long Book 2.m4a").path))
        XCTAssertEqual(try String(contentsOf: book.appendingPathComponent("A Long Book.chapters.txt")), "chapters")
        XCTAssertEqual(try String(contentsOf: book.appendingPathComponent("cover.jpg")), "USER COVER")
        for n in [".DS_Store", "._A Long Book.m4a", "Thumbs.db"] { XCTAssertFalse(fm.fileExists(atPath: book.appendingPathComponent(n).path), n) }
        XCTAssertFalse(fm.fileExists(atPath: emptyJunk.path), "folder left empty after junk removal is removed")
        XCTAssertFalse(fm.fileExists(atPath: volume.appendingPathComponent("Audiobooks/Old Author").path))
        XCTAssertTrue(fm.fileExists(atPath: userEmpty.path), "the user's own empty folders are not touched")
        XCTAssertEqual(engine.report.junkRemoved, 4)
        XCTAssertTrue(engine.report.notes.contains { $0.contains("A Long Book 2.m4a") })

        // second sync keeps the renamed file (no churn, no overwrite)
        let (plan2, _) = try sync([b], opts(cover: true))
        XCTAssertTrue(plan2.isEmpty)
        XCTAssertEqual(try String(contentsOf: book.appendingPathComponent("A Long Book.m4a")), "USER BOOK")

        // deselecting removes only the file Glir wrote
        _ = try sync([], opts())
        XCTAssertFalse(fm.fileExists(atPath: book.appendingPathComponent("A Long Book 2.m4a").path))
        XCTAssertEqual(try String(contentsOf: book.appendingPathComponent("A Long Book.m4a")), "USER BOOK")
        XCTAssertTrue(fm.fileExists(atPath: book.appendingPathComponent("cover.jpg").path))
    }

    func testJunkCleanupCanBeSwitchedOff() throws {
        let b = try fake(1, "Audiobooks/A/B/B.m4a", author: "A", album: "B")
        let dir = volume.appendingPathComponent("Audiobooks/Elsewhere")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("j".utf8).write(to: dir.appendingPathComponent(".DS_Store"))
        try sync([b], opts(junk: false))
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent(".DS_Store").path))
        try sync([b], opts(junk: true))
        XCTAssertFalse(fm.fileExists(atPath: dir.path))
    }

    // MARK: adopt

    func testAdoptExistingDrive() throws {
        let fellowship = try fake(1, "Audiobooks/T/LOTR/1 - Fellowship/f.m4b", author: "J.R.R. Tolkien", album: "The Fellowship of the Ring", series: "The Lord of the Rings", part: 1, duration: 1000)
        let wrinkle = try fake(2, "Audiobooks/M/W/w.m4b", author: "Madeleine L'Engle", album: "A Wrinkle in Time", duration: 500)
        let mystery = try fake(3, "Audiobooks/X/Y/y.m4b", author: "Someone", album: "Hidden Title", duration: 777)
        let extra = try fake(4, "Audiobooks/Z/Z/z.m4b", author: "Zed", album: "Not On Drive", duration: 100)
        let lib = [fellowship, wrinkle, mystery, extra]
        func put(_ rel: String, _ s: String = "device bytes") throws {
            let u = volume.appendingPathComponent(rel)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(s.utf8).write(to: u)
        }
        try put("Audiobooks/J.R.R. Tolkien/The Lord of the Rings/1 - The Fellowship of the Ring/The Fellowship of the Ring.m4a")
        try put("Audiobooks/Madeleine L'Engle/A Wrinkle in Time/A Wrinkle in Time.m4a")
        try put("Audiobooks/Misc/Odd Name/odd.m4a")                        // matches only by duration
        try put("Audiobooks/Nobody/Unknown Book/Unknown Book.m4a")        // unmatched
        try put("Audiobooks/Madeleine L'Engle/A Wrinkle in Time/cover.jpg")
        try put("Audiobooks/Madeleine L'Engle/A Wrinkle in Time/A Wrinkle in Time.chapters.txt")
        try put("Audiobooks/.DS_Store")
        let before = try fm.subpathsOfDirectory(atPath: volume.path).sorted()

        let files = AdoptScanner.scan(volume: volume, profile: .innioasisY2, manifest: SyncManifest()) { u in
            u.lastPathComponent == "odd.m4a" ? 776.2 : nil
        }
        XCTAssertEqual(files.count, 4, "only audio files; no cover, chapters text or junk")
        let r = AdoptScanner.match(files: files, library: lib)
        XCTAssertEqual(r.matched.count, 3)
        XCTAssertEqual(r.unmatched.map(\.path), ["Audiobooks/Nobody/Unknown Book/Unknown Book.m4a"])
        XCTAssertEqual(Set(r.matched.map(\.reason)), ["series", "title", "length"])
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: volume.path).sorted(), before, "scanning and matching are read-only")

        var m = SyncManifest()
        AdoptScanner.commit(r, into: &m)
        try m.write(volume: volume)
        XCTAssertEqual(m.tracks.count, 3)
        XCTAssertEqual(m.tracks["1"]?.variant, "adopted")

        // sync with adopted books selected: nothing is copied and nothing is moved or duplicated
        let (plan, _) = try sync([fellowship, wrinkle, mystery], opts(cover: false))
        XCTAssertTrue(plan.isEmpty, "adopted files are not copied again")
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: volume.path).filter { !$0.hasPrefix(".glir") && $0 != ".metadata_never_index" }.sorted(),
                       before.filter { !$0.hasSuffix(".DS_Store") }.sorted() , "the user's layout is untouched (junk .DS_Store aside)")
        // unselecting a book removes only its adopted file
        _ = try sync([fellowship, mystery], opts(cover: false))
        XCTAssertFalse(fm.fileExists(atPath: volume.appendingPathComponent("Audiobooks/Madeleine L'Engle/A Wrinkle in Time/A Wrinkle in Time.m4a").path))
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("Audiobooks/Madeleine L'Engle/A Wrinkle in Time/cover.jpg").path), "user's cover stays")
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("Audiobooks/Nobody/Unknown Book/Unknown Book.m4a").path), "unmatched files untouched")
    }

    func testAdoptPairsMultiFileBooksAndSingleMergedFile() throws {
        let parts = try (1...2).map { try fake(Int64($0), "p\($0).mp3", title: "Part \($0)", n: $0, of: 2, duration: 50) }
        func f(_ p: String) -> DeviceBookFile { DeviceBookFile(path: p, size: 5, duration: nil, inferred: PathInference.infer(dirs: ["Jane Author", "A Long Book"], stem: ((p as NSString).lastPathComponent as NSString).deletingPathExtension)) }
        let two = AdoptScanner.match(files: [f("Audiobooks/Jane Author/A Long Book/01.m4a"), f("Audiobooks/Jane Author/A Long Book/02.m4a")], library: parts)
        XCTAssertEqual(two.matched.map { $0.tracks.map { $0.id! } }, [[1], [2]])
        let one = AdoptScanner.match(files: [f("Audiobooks/Jane Author/A Long Book/A Long Book.m4a")], library: parts)
        XCTAssertEqual(one.matched.first?.tracks.count, 2)
        var m = SyncManifest(); AdoptScanner.commit(one, into: &m)
        XCTAssertEqual(m.tracks["1"]?.members, [1, 2])
        let ambiguous = AdoptScanner.match(files: (1...3).map { f("Audiobooks/Jane Author/A Long Book/\($0).m4a") }, library: parts)
        XCTAssertTrue(ambiguous.matched.isEmpty); XCTAssertEqual(ambiguous.unmatched.count, 3)
    }

    // MARK: real audio (ffmpeg)

    func makeMP3(_ rel: String, seconds: Double = 2, title: String? = nil, cover: Bool = false, id: Int64, n: Int? = nil, of: Int? = nil,
                 author: String = "Jane Author", album: String = "A Long Book", series: String = "", part: Int? = nil) throws -> Track {
        let u = media.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        var args = ["-f", "lavfi", "-i", "sine=frequency=\(300 + Int(id) * 50):duration=\(seconds)"]
        if cover {
            let art = tmp.appendingPathComponent("art.jpg")
            if !fm.fileExists(atPath: art.path) { try ffmpeg(["-f", "lavfi", "-i", "color=c=blue:s=1400x1400", "-frames:v", "1", art.path]) }
            args += ["-i", art.path, "-map", "0:a", "-map", "1:v", "-c:v", "copy", "-disposition:v", "attached_pic"]
        }
        try ffmpeg(args + ["-c:a", "libmp3lame", "-b:a", "64k", "-id3v2_version", "3", u.path])
        var t = Track(relativePath: rel)
        t.id = id; t.mediaKind = MediaKind.audiobook; t.artist = author; t.albumArtist = author; t.album = album
        t.title = title ?? "Chapter \(n ?? 1)"; t.trackNumber = n; t.trackCount = of; t.duration = seconds; t.hasArtwork = cover
        t.series = series; t.seriesPart = part
        t.fileSize = Int64((try fm.attributesOfItem(atPath: u.path)[.size] as! NSNumber).intValue)
        return t
    }

    func testMergedBookHasChaptersCoverAndIsCached() throws {
        guard ExternalTools.ffmpeg != nil else { throw XCTSkip("ffmpeg not installed") }
        let parts = [try makeMP3("a/1.mp3", title: "The Beginning", cover: true, id: 1, n: 1, of: 3),
                     try makeMP3("a/2.mp3", title: "A Long Book", id: 2, n: 2, of: 3),
                     try makeMP3("a/3.mp3", title: "The End", id: 3, n: 3, of: 3)]
        let (plan, _) = try sync(parts, opts(), real: true)
        XCTAssertEqual(plan.copies.count, 1)
        let dev = volume.appendingPathComponent("Audiobooks/Jane Author/A Long Book/A Long Book.m4a")
        XCTAssertTrue(fm.fileExists(atPath: dev.path))
        let j = try probeJSON(dev)
        let chapters = j["chapters"] as! [[String: Any]]
        XCTAssertEqual(chapters.count, 3)
        XCTAssertEqual(chapters.map { ($0["tags"] as! [String: String])["title"]! }, ["The Beginning", "Part 2", "The End"])
        let streams = j["streams"] as! [[String: Any]]
        XCTAssertEqual(streams.first { ($0["codec_type"] as? String) == "audio" }?["codec_name"] as? String, "aac")
        XCTAssertTrue(streams.contains { ($0["codec_type"] as? String) == "video" }, "embedded cover")
        let tags = (j["format"] as! [String: Any])["tags"] as! [String: String]
        XCTAssertEqual(tags["album"], "A Long Book"); XCTAssertEqual(tags["album_artist"], "Jane Author")
        XCTAssertEqual(Double((j["format"] as! [String: Any])["duration"] as! String)!, 6, accuracy: 0.6)
        // cover.jpg: resized, manifest-owned
        let cover = volume.appendingPathComponent("Audiobooks/Jane Author/A Long Book/cover.jpg")
        let img = try XCTUnwrap(CGImageSourceCreateWithData(try Data(contentsOf: cover) as CFData, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(img, 0, nil) as! [CFString: Any]
        XCTAssertLessThanOrEqual(props[kCGImagePropertyPixelWidth] as! Int, 600)
        XCTAssertEqual(SyncManifest.read(volume: volume).covers, ["Audiobooks/Jane Author/A Long Book/cover.jpg"])
        // cached: the merged file exists in the cache and a second sync does nothing
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: cache.folder.path).filter { $0.hasPrefix("abm-") }.count, 1)
        let (again, _) = try sync(parts, opts(), real: true)
        XCTAssertTrue(again.isEmpty)
        // turning merge off replaces it with three converted parts
        let (split, _) = try sync(parts, opts(combine: false), real: true)
        XCTAssertEqual(split.copies.count, 3)
        XCTAssertFalse(fm.fileExists(atPath: dev.path))
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("Audiobooks/Jane Author/A Long Book/02 A Long Book.m4a").path))
        // removing the book prunes its cover and folders
        _ = try sync([], opts(), real: true)
        XCTAssertFalse(fm.fileExists(atPath: volume.appendingPathComponent("Audiobooks/Jane Author").path))
        XCTAssertNil(SyncManifest.read(volume: volume).covers)
    }

    func testCoverCanBeDisabledAndSeriesLayoutConverts() throws {
        guard ExternalTools.ffmpeg != nil else { throw XCTSkip("ffmpeg not installed") }
        let t = try makeMP3("s/1.mp3", title: "Volume One", cover: true, id: 1, author: "Au Thor", album: "Volume One", series: "The Saga", part: 1)
        try sync([t], opts(cover: false), real: true)
        let dir = volume.appendingPathComponent("Audiobooks/Au Thor/The Saga/1 - Volume One")
        let dev = dir.appendingPathComponent("1 - Volume One.m4a")
        XCTAssertTrue(fm.fileExists(atPath: dev.path))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("cover.jpg").path))
        let j = try probeJSON(dev)
        let streams = j["streams"] as! [[String: Any]]
        XCTAssertEqual(streams.first { ($0["codec_type"] as? String) == "audio" }?["codec_name"] as? String, "aac")
        XCTAssertEqual(streams.first { ($0["codec_type"] as? String) == "audio" }?["channels"] as? Int, 1, "64 kbps is mono")
        XCTAssertEqual(SyncManifest.read(volume: volume).tracks["1"]?.variant, "aac-64")
    }

    func testRealAACIsCopiedBitForBit() throws {
        guard ExternalTools.ffmpeg != nil else { throw XCTSkip("ffmpeg not installed") }
        let rel = "Audiobooks/Other/Done/Done.m4b"
        let u = media.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ffmpeg(["-f", "lavfi", "-i", "sine=duration=2", "-c:a", "aac", "-f", "ipod", u.path])
        var t = Track(relativePath: rel); t.id = 5; t.mediaKind = MediaKind.audiobook; t.artist = "Other"; t.album = "Done"; t.title = "Done"
        t.fileSize = Int64((try fm.attributesOfItem(atPath: u.path)[.size] as! NSNumber).intValue)
        // ALAC next to it is converted instead
        let rel2 = "Audiobooks/Other/Lossless/Lossless.m4a"
        let u2 = media.appendingPathComponent(rel2)
        try fm.createDirectory(at: u2.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ffmpeg(["-f", "lavfi", "-i", "sine=duration=2", "-c:a", "alac", u2.path])
        var t2 = Track(relativePath: rel2); t2.id = 6; t2.mediaKind = MediaKind.audiobook; t2.artist = "Other"; t2.album = "Lossless"; t2.title = "Lossless"
        t2.fileSize = Int64((try fm.attributesOfItem(atPath: u2.path)[.size] as! NSNumber).intValue)
        let (plan, _) = try sync([t, t2], opts(cover: false), real: true)
        XCTAssertEqual(plan.copies.first { $0.track.id == 5 }?.action, .copy)
        XCTAssertEqual(plan.copies.first { $0.track.id == 6 }?.action, .aac(64))
        XCTAssertEqual(try Data(contentsOf: volume.appendingPathComponent("Audiobooks/Other/Done/Done.m4a")), try Data(contentsOf: u))
        let lossless = try probeJSON(volume.appendingPathComponent("Audiobooks/Other/Lossless/Lossless.m4a"))
        XCTAssertEqual((lossless["streams"] as! [[String: Any]]).first?["codec_name"] as? String, "aac")
    }

    func testImportFillsSeriesFromFolders() async throws {
        guard ExternalTools.ffmpeg != nil else { throw XCTSkip("ffmpeg not installed") }
        let dir = tmp.appendingPathComponent("Audiobooks/J.R.R. Tolkien/The Lord of the Rings/1 - The Fellowship of the Ring")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("The Fellowship of the Ring.m4a")
        try ffmpeg(["-f", "lavfi", "-i", "sine=duration=2", "-c:a", "aac", "-f", "ipod", f.path])
        let db = try LibraryDatabase()
        let imp = LibraryImporter(db: db, mediaRoot: media)
        LibraryImporter.analyzeLoudnessOnImport = false
        let t = try await imp.importOne(f)
        XCTAssertTrue(t.isAudiobook, "m4a under an Audiobooks folder is an audiobook")
        XCTAssertEqual(t.albumArtist, "J.R.R. Tolkien"); XCTAssertEqual(t.series, "The Lord of the Rings")
        XCTAssertEqual(t.seriesPart, 1); XCTAssertEqual(t.album, "The Fellowship of the Ring")
        XCTAssertEqual(t.relativePath, "Audiobooks/J.R.R. Tolkien/The Lord of the Rings/1 - The Fellowship of the Ring/1 - The Fellowship of the Ring.m4a")
    }
}
