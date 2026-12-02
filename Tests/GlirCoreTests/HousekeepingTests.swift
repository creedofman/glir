import XCTest
@testable import GlirCore

private func mk(_ id: Int64, _ title: String, _ artist: String, album: String = "A", dur: Double = 200, br: Int = 128,
                size: Int64 = 1000, art: Bool = false, path: String? = nil) -> Track {
    var t = Track(relativePath: path ?? "\(artist)/\(album)/\(title) \(id).mp3")
    t.id = id; t.title = title; t.artist = artist; t.album = album; t.duration = dur; t.bitrate = br; t.fileSize = size; t.hasArtwork = art
    return t
}

final class DuplicateTests: XCTestCase {
    func testLooseAndExactGroups() {
        let tracks = [
            mk(1, "Song", "Band", album: "One", dur: 200), mk(2, "song ", "BAND", album: "Two", dur: 230, br: 256),
            mk(3, "Song", "Band", album: "One", dur: 201, br: 320), mk(4, "Other", "Band"),
        ]
        let loose = DuplicateFinder.groups(tracks, exact: false)
        XCTAssertEqual(loose.count, 1)
        XCTAssertEqual(Set(loose[0].compactMap(\.id)), [1, 2, 3])
        let exact = DuplicateFinder.groups(tracks, exact: true)
        XCTAssertEqual(exact.count, 1)
        XCTAssertEqual(Set(exact[0].compactMap(\.id)), [1, 3])
        XCTAssertEqual(exact[0][0].id, 3)   // best first
    }

    func testBestCopyPrefersBitrateThenSizeThenArt() {
        let a = mk(1, "S", "B", br: 192, size: 5000), b = mk(2, "S", "B", br: 320, size: 4000)
        XCTAssertEqual(DuplicateFinder.best(in: [a, b])?.id, 2)
        let c = mk(3, "S", "B", br: 320, size: 4500), d = mk(4, "S", "B", br: 320, size: 4500, art: true)
        XCTAssertEqual(DuplicateFinder.best(in: [c, d])?.id, 4)
        XCTAssertEqual(DuplicateFinder.extras(in: [a, b]).map(\.id), [1])
    }
}

final class MissingFileTests: XCTestCase {
    func testRelativePathOutsideRoot() {
        let root = URL(fileURLWithPath: "/Users/x/Music/Glir/Media")
        XCTAssertEqual(MissingFiles.relativePath(of: URL(fileURLWithPath: "/Users/x/Music/Glir/Media/A/B.mp3"), from: root), "A/B.mp3")
        XCTAssertEqual(MissingFiles.relativePath(of: URL(fileURLWithPath: "/Volumes/Drive/A/B.mp3"), from: root), "../../../../../Volumes/Drive/A/B.mp3")
    }

    func testLocatingOneFixesSiblingsSharingFolderPrefix() {
        let root = URL(fileURLWithPath: "/lib/Media")
        let a = mk(1, "a", "x", path: "Old/Band/Album/01 a.mp3"), b = mk(2, "b", "x", path: "Old/Band/Album/02 b.mp3")
        let c = mk(3, "c", "x", path: "Old/Other/Album/01 c.mp3"), d = mk(4, "d", "x", path: "Elsewhere/d.mp3")
        let present: Set<String> = ["/lib/Media/New/Band/Album/02 b.mp3", "/lib/Media/New/Other/Album/01 c.mp3"]
        let fixes = MissingFiles.fixes(locating: a, at: URL(fileURLWithPath: "/lib/Media/New/Band/Album/01 a.mp3"),
                                       among: [a, b, c, d], mediaRoot: root, fileExists: { present.contains($0.path) })
        XCTAssertEqual(fixes.first, .init(trackId: 1, newRelativePath: "New/Band/Album/01 a.mp3"))
        XCTAssertEqual(Set(fixes.map(\.trackId)), [1, 2, 3])   // d has another prefix; c's file exists under the same swap
        XCTAssertEqual(fixes.first { $0.trackId == 3 }?.newRelativePath, "New/Other/Album/01 c.mp3")
    }

    func testFixesSkipMissingCandidatesAndApplyToDatabase() throws {
        let root = URL(fileURLWithPath: "/lib/Media")
        let a = mk(1, "a", "x", path: "Old/a.mp3"), b = mk(2, "b", "x", path: "Old/b.mp3")
        let fixes = MissingFiles.fixes(locating: a, at: URL(fileURLWithPath: "/lib/Media/New/a.mp3"), among: [a, b], mediaRoot: root, fileExists: { _ in false })
        XCTAssertEqual(fixes.count, 1)
        let db = try LibraryDatabase()
        let t = try db.insert(mk(0, "a", "x", path: "Old/a.mp3").withoutID())
        XCTAssertEqual(try db.applyPathFixes([.init(trackId: t.id!, newRelativePath: "New/a.mp3")]), 1)
        XCTAssertEqual(try db.track(id: t.id!)?.relativePath, "New/a.mp3")
    }

    func testSearchByNameAndSize() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glir-miss-" + UUID().uuidString)
        let sub = dir.appendingPathComponent("moved/deep"); try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(count: 500).write(to: sub.appendingPathComponent("Song.mp3"))
        try Data(count: 10).write(to: dir.appendingPathComponent("other.mp3"))
        let t = mk(7, "Song", "x", size: 500, path: "Gone/Song.mp3"), u = mk(8, "Nope", "x", size: 500, path: "Gone/Nope.mp3")
        let found = MissingFiles.search(missing: [t, u], in: dir, mediaRoot: dir)
        XCTAssertEqual(found, [.init(trackId: 7, newRelativePath: "moved/deep/Song.mp3")])
    }
}

private extension Track {
    func withoutID() -> Track { var t = self; t.id = nil; return t }
}

final class PlaylistIOTests: XCTestCase {
    let root = URL(fileURLWithPath: "/lib/Media")
    var tracks: [Track] {
        [mk(1, "One", "Ann", album: "X", dur: 100.4, path: "Ann/X/01 One.mp3"), mk(2, "Two, Too", "Bob", album: "Y", dur: 90, path: "Bob/Y/02 Two.mp3")]
    }

    func roundTrip(_ f: PlaylistFormat) -> ParsedPlaylist? {
        let data = PlaylistWriter.data(f, name: "Mix", tracks: tracks, mediaRoot: root)
        return PlaylistParser.parse(data: data, ext: f.fileExtension, name: "Mix", baseURL: nil).first
    }

    func testRoundTripsMatchBackToTracks() {
        for f in PlaylistFormat.allCases {
            guard let p = roundTrip(f) else { return XCTFail("\(f) didn't parse") }
            XCTAssertEqual(p.entries.count, 2, "\(f)")
            let m = PlaylistMatcher.match(p.entries, library: tracks, mediaRoot: root)
            XCTAssertEqual(m.matched, [1, 2], "\(f)")
            XCTAssertTrue(m.unmatched.isEmpty)
        }
    }

    func testM3UDetailsAndRelativePaths() {
        let text = "#EXTM3U\n#EXTINF:100,Ann - One\n../Media/Ann/X/01 One.mp3\n#comment\n#EXTINF:-1,Zed - Nowhere\nZ/z.mp3\n"
        let p = PlaylistParser.parse(data: Data(text.utf8), ext: "m3u", name: "n", baseURL: URL(fileURLWithPath: "/lib/Lists"))[0]
        XCTAssertEqual(p.entries[0].path, "/lib/Media/Ann/X/01 One.mp3")
        XCTAssertEqual(p.entries[0].artist, "Ann"); XCTAssertEqual(p.entries[0].title, "One"); XCTAssertEqual(p.entries[0].duration, 100)
        XCTAssertNil(p.entries[1].duration)
        let m = PlaylistMatcher.match(p.entries, library: tracks, mediaRoot: root)
        XCTAssertEqual(m.matched, [1]); XCTAssertEqual(m.unmatched.count, 1)
    }

    func testMatchByTitleArtistDurationWhenPathsDiffer() {
        let e = [PlaylistFileEntry(path: "/other/place/x.mp3", title: "one", artist: "ANN", duration: 101),
                 PlaylistFileEntry(path: "/other/y.mp3", title: "One", artist: "Ann", duration: 300),
                 PlaylistFileEntry(path: nil, title: "Two, Too", artist: "Bob", duration: nil)]
        let m = PlaylistMatcher.match(e, library: tracks, mediaRoot: root)
        XCTAssertEqual(m.matched, [1, 2]); XCTAssertEqual(m.unmatched.count, 1)
    }

    func testPLSWithFileURLs() {
        let text = "[playlist]\nFile1=file:///lib/Media/Bob/Y/02%20Two.mp3\nTitle1=Bob - Two, Too\nLength1=90\nNumberOfEntries=1\nVersion=2\n"
        let p = PlaylistParser.parse(data: Data(text.utf8), ext: "pls", name: "n", baseURL: nil)[0]
        XCTAssertEqual(p.entries.first?.path, "/lib/Media/Bob/Y/02 Two.mp3")
    }

    func testITunesXMLMultiplePlaylistsAndStructure() throws {
        var p1 = Playlist(name: "Road"); p1.id = 5
        var f = Playlist(name: "Folder"); f.id = 6; f.isFolder = true
        let data = try ITunesXML.data(tracks: tracks, playlists: [.init(playlist: p1, trackIds: [2, 1]), .init(playlist: f, trackIds: [])], mediaRoot: root)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as! [String: Any]
        let t = (plist["Tracks"] as! [String: [String: Any]])["1"]!
        XCTAssertEqual(t["Track ID"] as? Int, 1); XCTAssertEqual(t["Name"] as? String, "One")
        XCTAssertEqual(t["Total Time"] as? Int, 100400); XCTAssertEqual(t["Kind"] as? String, "MPEG audio file")
        XCTAssertEqual(t["Location"] as? String, "file://localhost/lib/Media/Ann/X/01%20One.mp3")
        XCTAssertTrue(t["Date Added"] is Date)
        let pls = plist["Playlists"] as! [[String: Any]]
        XCTAssertEqual((pls[0]["Playlist Items"] as! [[String: Int]]).map { $0["Track ID"]! }, [2, 1])
        let parsed = PlaylistParser.parse(data: data, ext: "xml", name: "x", baseURL: nil)
        XCTAssertEqual(parsed.map(\.name), ["Road"])
        XCTAssertEqual(parsed[0].entries.map(\.title), ["Two, Too", "One"])
    }
}

final class UndoSupportTests: XCTestCase {
    func testInverseRestoresOriginalValues() {
        var o = mk(1, "Old", "Art"); o.year = 1999; o.rating = 40
        var e = TrackEdit(); e.title = "New"; e.year = .some(nil); e.rating = 100
        let inv = e.inverse(restoring: o)
        XCTAssertEqual(inv.title, "Old"); XCTAssertEqual(inv.rating, 40)
        XCTAssertEqual(inv.year, .some(1999)); XCTAssertNil(inv.artist)
        XCTAssertEqual(inv.applied(to: e.applied(to: o)), o)
    }

    func testRestoreRemovedTracksWithPlaylistMembership() throws {
        let db = try LibraryDatabase()
        let a = try db.insert(mk(0, "a", "x").withoutID()), b = try db.insert(mk(0, "b", "x").withoutID())
        let pl = try db.createPlaylist(name: "P", trackIds: [a.id!, b.id!])
        let items = try db.playlistItems(forTracks: [a.id!])
        try db.deleteTracks(ids: [a.id!])
        XCTAssertEqual(try db.trackIds(inPlaylist: pl.id!), [b.id!])
        try db.restoreTracks([a], items: items)
        XCTAssertEqual(try db.track(id: a.id!)?.title, "a")
        XCTAssertEqual(Set(try db.trackIds(inPlaylist: pl.id!)), [a.id!, b.id!])
    }

    func testPlaylistSnapshotRestoresDeletedFolderTree() throws {
        let db = try LibraryDatabase()
        let t = try db.insert(mk(0, "a", "x").withoutID())
        let folder = try db.createFolder(name: "F")
        let inner = try db.createPlaylist(name: "In", trackIds: [t.id!])
        try db.movePlaylist(id: inner.id!, toParent: folder.id)
        let snap = try db.snapshotPlaylists(ids: [folder.id!])
        XCTAssertEqual(snap.playlists.count, 2)
        try db.deletePlaylist(id: folder.id!)
        XCTAssertTrue(try db.allPlaylists().isEmpty)
        try db.restore(snap)
        let all = try db.allPlaylists()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.first { $0.id == inner.id }?.parentId, folder.id)
        XCTAssertEqual(try db.trackIds(inPlaylist: inner.id!), [t.id!])
        // rename revert via snapshot
        let before = try db.snapshotPlaylists(ids: [inner.id!])
        try db.renamePlaylist(id: inner.id!, to: "Renamed")
        try db.restore(before)
        XCTAssertEqual(try db.allPlaylists().first { $0.id == inner.id }?.name, "In")
    }
}

final class LibraryPathTests: XCTestCase {
    func testCustomRootRoundTrip() {
        let saved = LibraryPaths.customRootPath
        defer { LibraryPaths.setCustomRoot(saved.map { URL(fileURLWithPath: $0) }) }
        guard !LibraryPaths.isTestMode else { return }
        LibraryPaths.setCustomRoot(URL(fileURLWithPath: "/tmp/glir-other-lib"))
        XCTAssertEqual(LibraryPaths.root.path, "/tmp/glir-other-lib")
        LibraryPaths.setCustomRoot(nil)
        XCTAssertEqual(LibraryPaths.root.path, LibraryPaths.defaultRoot.path)
    }
}

final class BackupAndWatchTests: XCTestCase {
    func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("glir-t-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func testBackupAndRestore() throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("lib.sqlite")
        let db = try LibraryDatabase(url: dbURL)
        _ = try db.insert(mk(0, "kept", "x").withoutID())
        _ = try db.createPlaylist(name: "P")
        let devices = dir.appendingPathComponent("Devices"); try FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
        try Data("{\"a\":1}".utf8).write(to: devices.appendingPathComponent("dev.json"))
        let zip = dir.appendingPathComponent("backup.zip")
        try LibraryBackup.create(db: db, devicesFolder: devices, settings: ["encoder": "v2", "crossfadeSeconds": 3], to: zip)
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path))
        try db.deleteTracks(ids: try db.allTracks().compactMap(\.id)); try db.deletePlaylist(id: try db.allPlaylists()[0].id!)
        try FileManager.default.removeItem(at: devices.appendingPathComponent("dev.json"))
        let s = try LibraryBackup.restore(from: zip, into: db, devicesFolder: devices)
        XCTAssertEqual(try db.allTracks().map(\.title), ["kept"])
        XCTAssertEqual(try db.allPlaylists().map(\.name), ["P"])
        XCTAssertEqual(s["encoder"] as? String, "v2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: devices.appendingPathComponent("dev.json").path))
        XCTAssertThrowsError(try LibraryBackup.restore(from: dir.appendingPathComponent("nope.zip"), into: db, devicesFolder: devices))
    }

    func testAutoAddImportsAndQuarantinesFailures() async throws {
        LibraryImporter.analyzeLoudnessOnImport = false
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let watch = dir.appendingPathComponent(AutoAddFolder.folderName)
        let media = dir.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: watch.appendingPathComponent("sub"), withIntermediateDirectories: true)
        var tag = ID3Tag(); tag.title = "Dropped"; tag.artist = "Someone"
        var mp3 = ID3Writer.build(tag); mp3.append(Data([0xFF, 0xFB, 0x90, 0x64, 1, 2, 3]))
        try mp3.write(to: watch.appendingPathComponent("sub/a.mp3"))
        try Data("not audio".utf8).write(to: watch.appendingPathComponent("notes.txt"))
        try Data("x".utf8).write(to: watch.appendingPathComponent("movie.part"))
        // fresh files wait until they settle
        let fresh = AutoAddFolder.scan(watch, now: Date(), settle: 60)
        XCTAssertTrue(fresh.ready.isEmpty); XCTAssertTrue(fresh.waiting)
        let scan = AutoAddFolder.scan(watch, now: Date().addingTimeInterval(10), settle: 2)
        XCTAssertEqual(Set(scan.ready.map(\.lastPathComponent)), ["a.mp3", "notes.txt"])
        XCTAssertTrue(scan.waiting)   // the .part file
        let db = try LibraryDatabase()
        let importer = LibraryImporter(db: db, mediaRoot: media)
        let out = await AutoAddFolder.process(scan.ready, folder: watch, importer: importer)
        XCTAssertEqual(out.imported.map(\.title), ["Dropped"])
        XCTAssertEqual(out.failed.map { $0.0.lastPathComponent }, ["notes.txt"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: watch.appendingPathComponent("sub/a.mp3").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: watch.appendingPathComponent("sub").path))   // emptied folder removed
        XCTAssertTrue(FileManager.default.fileExists(atPath: watch.appendingPathComponent("Not Added/notes.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: media.appendingPathComponent(out.imported[0].relativePath).path))
        // "Not Added" contents are never rescanned
        XCTAssertTrue(AutoAddFolder.scan(watch, now: Date().addingTimeInterval(10)).ready.isEmpty)
    }
}

final class LibraryLocationTests: XCTestCase {
    private var tmp: URL!
    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glir-loc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: tmp) }

    private func makeLibrary(_ name: String = "lib") throws -> URL {
        let lib = tmp.appendingPathComponent(name, isDirectory: true)
        let album = lib.appendingPathComponent("Media/Band/Record", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1000).write(to: album.appendingPathComponent("a.mp3"))
        try Data(repeating: 2, count: 500).write(to: album.appendingPathComponent("b.mp3"))
        try Data("db".utf8).write(to: lib.appendingPathComponent("Glir Library.sqlite"))
        try Data("wal".utf8).write(to: lib.appendingPathComponent("Glir Library.sqlite-wal"))
        try Data("id".utf8).write(to: lib.appendingPathComponent(".library-id"))
        return lib
    }

    func testSetCustomRootAndStatus() throws {
        let d = UserDefaults(suiteName: "glir-test-\(UUID().uuidString)")!
        XCTAssertNil(LibraryPaths.customRootPath(in: d))
        XCTAssertEqual(LibraryPaths.customRootStatus(path: nil), .notSet)
        LibraryPaths.setCustomRoot(tmp, in: d)
        XCTAssertEqual(LibraryPaths.customRootPath(in: d), tmp.standardizedFileURL.path)
        LibraryPaths.setCustomRoot(LibraryPaths.defaultRoot, in: d)
        XCTAssertNil(LibraryPaths.customRootPath(in: d), "the default location is stored as no custom root")
        LibraryPaths.setCustomRoot(tmp, in: d)
        LibraryPaths.setCustomRoot(nil, in: d)
        XCTAssertNil(LibraryPaths.customRootPath(in: d))
    }

    func testCustomRootStatus() {
        XCTAssertEqual(LibraryPaths.customRootStatus(path: tmp.path), .available(tmp.path))
        let missing = tmp.appendingPathComponent("gone").path
        XCTAssertEqual(LibraryPaths.customRootStatus(path: missing), .unavailable(path: missing, volume: nil))
        let ext = "/Volumes/GlirNoSuchDrive\(UUID().uuidString.prefix(6))/Music/Glir"
        XCTAssertEqual(LibraryPaths.customRootStatus(path: ext), .unavailable(path: ext, volume: String(ext.split(separator: "/")[1])))
        let file = tmp.appendingPathComponent("f"); FileManager.default.createFile(atPath: file.path, contents: Data([1]))
        if case .unavailable = LibraryPaths.customRootStatus(path: file.path) {} else { XCTFail("a file isn't a library folder") }
    }

    func testPlanCountsAndSkipsWal() throws {
        let lib = try makeLibrary()
        let plan = try LibraryMove.plan(source: lib, destination: tmp.appendingPathComponent("dest"))
        XCTAssertTrue(plan.createsDestination)
        XCTAssertEqual(plan.fileCount, 4)   // a, b, db, .library-id (no -wal)
        XCTAssertEqual(plan.totalBytes, 1000 + 500 + 2 + 2)
    }

    func testPlanRefusals() throws {
        let lib = try makeLibrary()
        XCTAssertThrowsError(try LibraryMove.plan(source: lib, destination: lib)) { XCTAssertEqual($0 as? LibraryMove.MoveError, .sameFolder) }
        XCTAssertThrowsError(try LibraryMove.plan(source: lib, destination: lib.appendingPathComponent("Media/x"))) { XCTAssertEqual($0 as? LibraryMove.MoveError, .destinationInsideSource) }
        XCTAssertThrowsError(try LibraryMove.plan(source: lib, destination: tmp)) { XCTAssertEqual($0 as? LibraryMove.MoveError, .sourceInsideDestination) }
        let full = tmp.appendingPathComponent("full"); try FileManager.default.createDirectory(at: full, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: full.appendingPathComponent("x").path, contents: Data([1]))
        XCTAssertThrowsError(try LibraryMove.plan(source: lib, destination: full)) { XCTAssertEqual($0 as? LibraryMove.MoveError, .destinationNotEmpty) }
        XCTAssertThrowsError(try LibraryMove.plan(source: tmp.appendingPathComponent("nope"), destination: tmp.appendingPathComponent("d"))) { XCTAssertEqual($0 as? LibraryMove.MoveError, .sourceMissing) }
        let empty = tmp.appendingPathComponent("empty"); try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertFalse(try LibraryMove.plan(source: lib, destination: empty).createsDestination)
    }

    func testFreeSpaceCheck() throws {
        XCTAssertTrue(LibraryMove.hasRoom(needed: 1000, available: 1000 + LibraryMove.spaceMargin))
        XCTAssertFalse(LibraryMove.hasRoom(needed: 1000, available: 1000 + LibraryMove.spaceMargin - 1))
        let plan = try LibraryMove.plan(source: try makeLibrary(), destination: tmp.appendingPathComponent("d"))
        XCTAssertNoThrow(try LibraryMove.checkSpace(plan, available: 10_000_000_000))
        XCTAssertThrowsError(try LibraryMove.checkSpace(plan, available: 100)) {
            XCTAssertEqual($0 as? LibraryMove.MoveError, .notEnoughSpace(needed: plan.totalBytes, available: 100))
        }
        XCTAssertNotNil(LibraryMove.availableBytes(at: tmp.appendingPathComponent("not/yet/there")))
    }

    func testCopyVerifiesAndLeavesOriginal() throws {
        let lib = try makeLibrary(), dest = tmp.appendingPathComponent("dest")
        let plan = try LibraryMove.plan(source: lib, destination: dest)
        var hooked = false, last: Int64 = 0
        try LibraryMove.copy(plan, beforeDatabaseCopy: { hooked = true }, progress: { last = $0 })
        XCTAssertTrue(hooked); XCTAssertEqual(last, plan.totalBytes)
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("Media/Band/Record/a.mp3")).count, 1000)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent(".library-id").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Glir Library.sqlite-wal").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: lib.appendingPathComponent("Media/Band/Record/a.mp3").path), "the original is untouched")
        XCTAssertTrue(LibraryPaths.isLibrary(dest))
        // Verification catches a damaged copy.
        try Data([9]).write(to: dest.appendingPathComponent("Media/Band/Record/b.mp3"))
        XCTAssertThrowsError(try LibraryMove.verify(plan))
    }

    func testCancelledCopyLeavesNothingBehind() throws {
        let lib = try makeLibrary(), dest = tmp.appendingPathComponent("dest")
        var n = 0
        XCTAssertThrowsError(try LibraryMove.copy(try LibraryMove.plan(source: lib, destination: dest), shouldCancel: { n += 1; return n > 3 })) {
            XCTAssertEqual($0 as? LibraryMove.MoveError, .cancelled)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path), "a destination we created is removed again")
        let empty = tmp.appendingPathComponent("empty"); try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        n = 0
        XCTAssertThrowsError(try LibraryMove.copy(try LibraryMove.plan(source: lib, destination: empty), shouldCancel: { n += 1; return n > 3 }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: empty.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: empty.path), [], "an existing empty destination is emptied again")
        XCTAssertEqual(try LibraryMove.plan(source: lib, destination: dest).fileCount, 4, "the original is intact")
    }
}
