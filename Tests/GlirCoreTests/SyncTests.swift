import XCTest
import CoreGraphics
import ImageIO
@testable import GlirCore

final class SyncTests: XCTestCase {
    var tmp: URL!
    var media: URL!
    var volume: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glir-sync-" + UUID().uuidString)
        media = tmp.appendingPathComponent("media")
        volume = tmp.appendingPathComponent("volume")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    /// A tiny 1x1-ish JPEG generated with ImageIO so the resizer has something real to chew on.
    func jpeg() -> Data {
        let ctx = CGContext(data: nil, width: 800, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 800))
        let out = NSMutableData()
        let d = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(d)
        return out as Data
    }

    func makeTrack(_ id: Int64, _ title: String, artist: String = "Band", album: String = "Record", n: Int) throws -> Track {
        var t = Track(relativePath: "\(artist)/\(album)/\(n) \(title).mp3")
        t.id = id; t.title = title; t.artist = artist; t.album = album; t.trackNumber = n; t.duration = 61
        var tag = t.makeTag(artwork: jpeg())
        tag.title = "stale title in file"   // device copy must use the library's metadata
        var data = ID3Writer.build(tag)
        data.append(Data([0xFF, 0xFB, 0x90, 0x64] + Array(repeating: UInt8(n), count: 100)))
        let u = media.appendingPathComponent(t.relativePath)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: u)
        t.fileSize = Int64(data.count)
        return t
    }

    func sync(_ tracks: [Track], playlists: [(Playlist, [Int64])] = [], settings: DeviceSettings) throws -> SyncPlan {
        let (desired, lists) = SyncPlanner.selection(library: tracks, playlists: playlists, settings: settings)
        let manifest = SyncManifest.read(volume: volume)
        let plan = SyncPlanner.plan(desired: desired, playlists: lists, manifest: manifest, profile: .innioasisY2, volume: volume)
        try SyncEngine().run(plan, manifest: manifest, profile: .innioasisY2, volume: volume, mediaRoot: media,
                             availableBytes: nil) { _ in }
        return plan
    }

    func testFullSyncResyncAndRemoval() throws {
        let a = try makeTrack(1, "Alpha", n: 1), b = try makeTrack(2, "Bravo", n: 2)
        let c = try makeTrack(3, "Charlie", artist: "Other", album: "Disc", n: 1)
        var pl = Playlist(name: "Road Trip"); pl.id = 9
        var s = DeviceSettings()

        // user's own file on the card at a colliding path must survive untouched
        let foreign = volume.appendingPathComponent("Music/Band/Record/01 Alpha.mp3")
        try FileManager.default.createDirectory(at: foreign.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: foreign)

        var plan = try sync([a, b, c], playlists: [(pl, [3, 1])], settings: s)
        XCTAssertEqual(plan.copies.count, 3)
        XCTAssertEqual(try String(contentsOf: foreign), "mine")
        let m = SyncManifest.read(volume: volume)
        XCTAssertEqual(m.tracks["1"]?.path, "Music/Band/Record/01 Alpha 2.mp3")
        XCTAssertEqual(m.tracks["2"]?.path, "Music/Band/Record/02 Bravo.mp3")

        // device copy carries library metadata and resized art
        let tag = ID3Reader.read(url: volume.appendingPathComponent(m.tracks["2"]!.path))!
        XCTAssertEqual(tag.title, "Bravo")
        XCTAssertEqual(tag.trackNumber, 2)
        let art = CGImageSourceCreateWithData(tag.artwork! as CFData, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(art, 0, nil) as! [CFString: Any]
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 500)

        // playlist uses paths relative to Music/
        let m3u = try String(contentsOf: volume.appendingPathComponent("Music/Road Trip.m3u"))
        XCTAssertTrue(m3u.hasPrefix("#EXTM3U\n#EXTINF:61,Other - Charlie\nOther/Disc/01 Charlie.mp3\n"), m3u)
        XCTAssertTrue(m3u.contains("Band/Record/01 Alpha 2.mp3"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: volume.appendingPathComponent(".metadata_never_index").path))

        // second sync: nothing to do
        plan = try sync([a, b, c], playlists: [(pl, [3, 1])], settings: s)
        XCTAssertTrue(plan.isEmpty)
        XCTAssertEqual(plan.keptCount, 3)

        // selected scope: only the playlist → Bravo removed, empty folder kept tidy
        s.scope = .selected
        s.playlistIds = [9]
        plan = try sync([a, b, c], playlists: [(pl, [3, 1])], settings: s)
        XCTAssertEqual(plan.deletions, ["Music/Band/Record/02 Bravo.mp3"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: volume.appendingPathComponent("Music/Band/Record/02 Bravo.mp3").path))

        // nothing + a manually dragged song; playlist file removed; user's file still there
        s.scope = .nothing
        s.manualTrackIds = [2]
        plan = try sync([a, b, c], playlists: [(pl, [3, 1])], settings: s)
        let after = SyncManifest.read(volume: volume)
        XCTAssertEqual(Set(after.tracks.keys), ["2"])
        XCTAssertTrue(after.playlists.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: volume.appendingPathComponent("Music/Road Trip.m3u").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: volume.appendingPathComponent("Music/Other").path))
        XCTAssertEqual(try String(contentsOf: foreign), "mine")
    }

    func testRetagRecopies() throws {
        var a = try makeTrack(1, "Alpha", n: 1)
        _ = try sync([a], settings: DeviceSettings())
        a.title = "Alpha (Remastered)"
        a.dateModified = Date().addingTimeInterval(10)
        let plan = try sync([a], settings: DeviceSettings())
        XCTAssertEqual(plan.copies.count, 1)
        XCTAssertEqual(plan.deletions, ["Music/Band/Record/01 Alpha.mp3"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: volume.appendingPathComponent("Music/Band/Record/01 Alpha (Remastered).mp3").path))
    }

    func testAppleDoubleSweep() throws {
        let a = try makeTrack(1, "Alpha", n: 1)
        _ = try sync([a], settings: DeviceSettings())
        let fm = FileManager.default
        // simulate macOS AppleDouble droppings, plus one for a user file that must survive
        for r in ["._Music", "Music/._Band", "Music/Band/Record/._01 Alpha.mp3", ".glir/._manifest.json", "Music/._users-song.mp3"] {
            fm.createFile(atPath: volume.appendingPathComponent(r).path, contents: Data([0]))
        }
        AppleDouble.sweep(volume: volume, manifest: SyncManifest.read(volume: volume))
        for r in ["._Music", "Music/._Band", "Music/Band/Record/._01 Alpha.mp3", ".glir/._manifest.json"] {
            XCTAssertFalse(fm.fileExists(atPath: volume.appendingPathComponent(r).path), r)
        }
        XCTAssertTrue(fm.fileExists(atPath: volume.appendingPathComponent("Music/._users-song.mp3").path))
    }

    func testLibraryOwnership() throws {
        let a = try makeTrack(1, "Alpha", n: 1)
        let (desired, lists) = SyncPlanner.selection(library: [a], playlists: [], settings: DeviceSettings())
        let plan = SyncPlanner.plan(desired: desired, playlists: lists, manifest: SyncManifest(), profile: .innioasisY2, volume: volume)
        try SyncEngine().run(plan, manifest: SyncManifest(), profile: .innioasisY2, volume: volume, mediaRoot: media,
                             availableBytes: nil, libraryID: "LIB-A") { _ in }
        let m = SyncManifest.read(volume: volume)
        XCTAssertEqual(m.libraryId, "LIB-A")
        XCTAssertFalse(m.belongsToAnotherLibrary("LIB-A"))
        XCTAssertTrue(m.belongsToAnotherLibrary("LIB-B"))
        XCTAssertFalse(SyncManifest().belongsToAnotherLibrary("LIB-B"), "an empty device belongs to nobody")
    }

    func testLegacyCrateFolderIsUsedThenMigrated() throws {
        let legacy = volume.appendingPathComponent(".crate")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try JSONEncoder.glir.encode(DeviceIdentity(name: "Old", profileId: "innioasis-y2")).write(to: legacy.appendingPathComponent("device.json"))
        XCTAssertEqual(DeviceIdentity.read(volume: volume)?.name, "Old", "pre-rename devices are still recognized")
        let a = try makeTrack(1, "Alpha", n: 1)
        _ = try sync([a], settings: DeviceSettings())
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertEqual(DeviceIdentity.read(volume: volume)?.name, "Old")
        XCTAssertEqual(SyncManifest.read(volume: volume).tracks.count, 1)
    }

    func testStaleTempFilesRemoved() throws {
        let dir = volume.appendingPathComponent("Music/Band/Record")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in [".crate-ABC.tmp", ".glir-DEF.tmp", "keep-me.tmp"] { FileManager.default.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data([1])) }
        _ = try sync([try makeTrack(1, "Alpha", n: 1)], settings: DeviceSettings())
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".crate-ABC.tmp").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".glir-DEF.tmp").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("keep-me.tmp").path))
    }

    func testOnlyChecked() {
        var a = Track(relativePath: "a"); a.id = 1
        var b = Track(relativePath: "b"); b.id = 2; b.enabled = false
        var s = DeviceSettings()
        XCTAssertEqual(SyncPlanner.selection(library: [a, b], playlists: [], settings: s).0.compactMap(\.id), [1])
        s.onlyChecked = false
        XCTAssertEqual(SyncPlanner.selection(library: [a, b], playlists: [], settings: s).0.count, 2)
    }

    func testRelativePaths() {
        XCTAssertEqual(M3U.relative("Music/A/B/x.mp3", from: "Music"), "A/B/x.mp3")
        XCTAssertEqual(M3U.relative("Music/A/B/x.mp3", from: "Playlists"), "../Music/A/B/x.mp3")
        XCTAssertEqual(M3U.relative("Music/A/B/x.mp3", from: ""), "Music/A/B/x.mp3")
    }
}
