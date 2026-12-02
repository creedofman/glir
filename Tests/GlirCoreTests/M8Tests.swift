import XCTest
@testable import GlirCore

final class M8Tests: XCTestCase {
    var tmp: URL!, media: URL!, volume: URL!, cache: TranscodeCache!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glir-m8-" + UUID().uuidString)
        media = tmp.appendingPathComponent("media"); volume = tmp.appendingPathComponent("volume")
        cache = TranscodeCache(folder: tmp.appendingPathComponent("cache"))
        for u in [media!, volume!] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        ExternalTools.extraDirs = ["/usr/local/bin", "/opt/homebrew/bin"]
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    // MARK: secrets

    func testSecretMigrationMovesAndClears() {
        let d = UserDefaults(suiteName: "glir-m8-" + UUID().uuidString)!
        d.set("hunter2", forKey: SecretKeys.sharePassword)
        d.set("KEY123", forKey: SecretKeys.acoustID)
        let store = InMemorySecretStore()
        let moved = SecretMigration.migrate(defaults: d, into: store)
        XCTAssertEqual(Set(moved), Set(SecretKeys.all))
        XCTAssertEqual(store.get(SecretKeys.sharePassword), "hunter2")
        XCTAssertNil(d.string(forKey: SecretKeys.sharePassword))
        // an existing keychain value wins over a stale default
        d.set("old", forKey: SecretKeys.acoustID)
        SecretMigration.migrate(defaults: d, into: store)
        XCTAssertEqual(store.get(SecretKeys.acoustID), "KEY123")
        XCTAssertNil(d.string(forKey: SecretKeys.acoustID))
        store.set("", for: SecretKeys.acoustID)
        XCTAssertNil(store.get(SecretKeys.acoustID))
    }

    func testKeychainRoundTrip() {
        let k = KeychainSecretStore(service: "local.user.glir.test-" + UUID().uuidString)
        k.set("abc", for: "x")
        XCTAssertEqual(k.get("x"), "abc")
        k.set("def", for: "x")
        XCTAssertEqual(k.get("x"), "def")
        k.set(nil, for: "x")
        XCTAssertNil(k.get("x"))
    }

    // MARK: conversion

    func makeMP3(_ id: Int64, kbps: Int, seconds: Int = 8) throws -> Track {
        guard let ffmpeg = ExternalTools.ffmpeg else { throw XCTSkip("ffmpeg not installed") }
        var t = Track(relativePath: "Band/Record/\(id) Song\(id).mp3")
        t.id = id; t.title = "Song\(id)"; t.artist = "Band"; t.album = "Record"; t.trackNumber = Int(id)
        let u = media.appendingPathComponent(t.relativePath)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let r = try ExternalTools.run(ffmpeg, ["-nostdin", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "anoisesrc=d=\(seconds):a=0.3",
                                               "-c:a", "libmp3lame", "-b:a", "\(kbps)k", u.path])
        XCTAssertEqual(r.status, 0, r.stderr)
        t.fileSize = (try FileManager.default.attributesOfItem(atPath: u.path)[.size] as! NSNumber).int64Value
        t.duration = Double(seconds); t.bitrate = kbps
        return t
    }

    func runSync(_ tracks: [Track], kbps: Int?, autofill: Set<Int64> = [], profile: DeviceProfile = .innioasisY2) throws -> SyncPlan {
        let manifest = SyncManifest.read(volume: volume)
        let plan = SyncPlanner.plan(desired: tracks, playlists: [], manifest: manifest, profile: profile, volume: volume,
                                    convertKbps: kbps, autofillIds: autofill, cache: cache)
        try SyncEngine().run(plan, manifest: manifest, profile: profile, volume: volume, mediaRoot: media, availableBytes: nil, cache: cache) { _ in }
        return plan
    }

    func testDownConvertAndCache() throws {
        let hi = try makeMP3(1, kbps: 320), lo = try makeMP3(2, kbps: 96)
        let plan = try runSync([hi, lo], kbps: 128)
        XCTAssertEqual(plan.copies.first { $0.track.id == 1 }?.convertKbps, 128)
        XCTAssertNil(plan.copies.first { $0.track.id == 2 }?.convertKbps, "already below the limit")
        let m = SyncManifest.read(volume: volume)
        XCTAssertEqual(m.tracks["1"]?.variant, "mp3-128")
        XCTAssertNil(m.tracks["2"]?.variant)
        XCTAssertLessThan(m.tracks["1"]!.deviceSize, hi.fileSize / 2)
        XCTAssertGreaterThan(m.tracks["1"]!.deviceSize, 8 * 128 * 100)
        XCTAssertEqual(plan.bytesToCopy, Conversion.estimatedSize(hi, kbps: 128, cache: nil) + lo.fileSize, "estimate before the cache exists")
        // re-sync is a no-op and a second plan uses the real cached size
        let again = try runSync([hi, lo], kbps: 128)
        XCTAssertTrue(again.isEmpty)
        XCTAssertEqual(Conversion.deviceSize(hi, kbps: 128, cache: cache), cache.cachedSize(for: hi, kbps: 128))
        // changing the setting converts again from a different cache entry; turning it off restores the original
        let p192 = try runSync([hi, lo], kbps: 192)
        XCTAssertEqual(p192.copies.count, 1)
        XCTAssertEqual(SyncManifest.read(volume: volume).tracks["1"]?.variant, "mp3-192")
        let off = try runSync([hi, lo], kbps: nil)
        XCTAssertEqual(off.copies.count, 1)
        XCTAssertNil(SyncManifest.read(volume: volume).tracks["1"]?.variant)
        // a converted cache file is reused (same file, not rewritten)
        let u = cache.url(for: hi, kbps: 128)
        _ = try cache.ensure(track: hi, kbps: 128, mediaRoot: media)
        let t1 = (try FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as! Date)
        _ = try cache.ensure(track: hi, kbps: 128, mediaRoot: media)
        XCTAssertEqual(t1, try FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as! Date)
        // an edited source gets a new cache key and the stale file goes away
        var edited = hi; edited.dateModified = hi.dateModified.addingTimeInterval(60)
        _ = try cache.ensure(track: edited, kbps: 128, mediaRoot: media)
        XCTAssertFalse(FileManager.default.fileExists(atPath: u.path))
    }

    func testConvertedFormatBecomesPlayable() {
        var t = Track(relativePath: "a/b/c.flac"); t.id = 5; t.bitrate = 900; t.duration = 100
        var plan = SyncPlanner.plan(desired: [t], playlists: [], manifest: SyncManifest(), profile: .innioasisY2, volume: volume)
        XCTAssertEqual(plan.unsupported.count, 1)
        plan = SyncPlanner.plan(desired: [t], playlists: [], manifest: SyncManifest(), profile: .innioasisY2, volume: volume, convertKbps: 192)
        XCTAssertTrue(plan.unsupported.isEmpty)
        XCTAssertTrue(plan.copies[0].path.hasSuffix(".mp3"))
        XCTAssertEqual(plan.bytesToCopy, Int64(100.0 * 192 * 125) + 4_000)
    }

    // MARK: autofill

    func lib(_ n: Int) -> [Track] {
        (1...n).map { i in
            var t = Track(relativePath: "A/B/\(i).mp3"); t.id = Int64(i); t.fileSize = 10_000_000
            t.rating = i % 5 * 20; t.playCount = (n - i) % 4; t.dateAdded = Date(timeIntervalSince1970: Double(i) * 1000)
            return t
        }
    }

    func testAutofillRespectsBudgetAndSources() {
        let l = lib(20)
        let size: (Track) -> Int64 = { $0.fileSize }
        let r = Autofiller.choose(library: l, base: [], existing: [], mode: .replace, source: .recentlyAdded, budget: 55_000_000, sizeOf: size)
        XCTAssertEqual(r.compactMap(\.id), [20, 19, 18, 17, 16])
        let rated = Autofiller.choose(library: l, base: [], existing: [], mode: .replace, source: .highestRated, budget: 35_000_000, sizeOf: size)
        XCTAssertTrue(rated.allSatisfy { $0.rating == 80 }); XCTAssertEqual(rated.count, 3)
        let least = Autofiller.choose(library: l, base: [], existing: [], mode: .replace, source: .leastPlayed, budget: 40_000_000, sizeOf: size)
        XCTAssertTrue(least.allSatisfy { $0.playCount == 0 })
        let a = Autofiller.choose(library: l, base: [], existing: [], mode: .replace, source: .random, budget: 100_000_000, sizeOf: size, seed: 7)
        let b = Autofiller.choose(library: l, base: [], existing: [], mode: .replace, source: .random, budget: 100_000_000, sizeOf: size, seed: 7)
        let c = Autofiller.choose(library: l, base: [], existing: [], mode: .replace, source: .random, budget: 100_000_000, sizeOf: size, seed: 8)
        XCTAssertEqual(a.map(\.id), b.map(\.id)); XCTAssertNotEqual(a.map(\.id), c.map(\.id))
        XCTAssertEqual(a.count, 10)
        XCTAssertEqual(Autofiller.choose(library: l, base: [], existing: [], mode: .replace, source: .random, budget: -5, sizeOf: size).count, 0)
    }

    func testAutofillKeepTopUpReplaceAndBase() {
        var l = lib(10)
        l[2].enabled = false
        let size: (Track) -> Int64 = { $0.fileSize }
        let base = [l[9]]   // id 10 already chosen
        let kept = Autofiller.choose(library: l, base: base, existing: [1, 2, 3, 10], mode: .keep, source: .random, budget: 100_000_000, sizeOf: size)
        XCTAssertEqual(kept.compactMap(\.id), [1, 2], "disabled and base songs are not kept")
        let tight = Autofiller.choose(library: l, base: base, existing: [1, 2], mode: .keep, source: .random, budget: 15_000_000, sizeOf: size)
        XCTAssertEqual(tight.compactMap(\.id), [1], "shrinks when space is short")
        let top = Autofiller.choose(library: l, base: base, existing: [1, 2], mode: .topUp, source: .recentlyAdded, budget: 40_000_000, sizeOf: size)
        XCTAssertEqual(Set(top.compactMap(\.id)), [1, 2, 9, 8])
        let rep = Autofiller.choose(library: l, base: base, existing: [1, 2], mode: .replace, source: .recentlyAdded, budget: 20_000_000, sizeOf: size)
        XCTAssertEqual(rep.compactMap(\.id), [9, 8])
        XCTAssertEqual(Autofiller.budget(freeBytes: 100, bytesFreedByPlan: 50, bytesNeededByPlan: 30, reserveBytes: 20), 100)
    }

    func testAutofillTrackedInManifestAndReplaceable() throws {
        let a = try makeMP3(1, kbps: 128, seconds: 2), b = try makeMP3(2, kbps: 128, seconds: 2), c = try makeMP3(3, kbps: 128, seconds: 2)
        _ = try runSync([a, b], kbps: nil, autofill: [2])
        var m = SyncManifest.read(volume: volume)
        XCTAssertEqual(m.autofilledIds, [2])
        XCTAssertGreaterThan(m.autofilledBytes, 0)
        // replace: 2 leaves, 3 arrives; 1 is untouched
        let p = try runSync([a, c], kbps: nil, autofill: [3])
        XCTAssertEqual(p.copies.map(\.track.id), [3]); XCTAssertEqual(p.deletions.count, 1)
        m = SyncManifest.read(volume: volume)
        XCTAssertEqual(m.autofilledIds, [3]); XCTAssertNil(m.tracks["1"]?.autofill)
        // 3 moves into the normal selection: no longer replaceable, nothing re-copied
        let q = try runSync([a, c], kbps: nil, autofill: [])
        XCTAssertTrue(q.isEmpty)
        XCTAssertTrue(SyncManifest.read(volume: volume).autofilledIds.isEmpty)
    }

    // MARK: scrobble log

    let log = """
    #AUDIOSCROBBLER/1.1
    #TZ/UNKNOWN
    #CLIENT/Rockbox y1 Revision
    Band\tRecord\tSong One\t1\t200\tL\t1700000100\t
    Band\tRecord\tSong One\t1\t200\tL\t1700000900\t
    Band\tRecord\tSong One\t1\t200\tS\t1700001000\t
    Ünknown\t\tNothing\t\t10\tL\t1700001100\t
    band\trecord\tsong TWO\t\t100\tL\t1700002000\t
    """

    func testScrobbleParseAndUpdates() {
        let es = ScrobbleLog.parse(log)
        XCTAssertEqual(es.count, 5)
        XCTAssertEqual(es[0].title, "Song One"); XCTAssertEqual(es[0].trackNumber, 1); XCTAssertTrue(es[0].listened)
        XCTAssertFalse(es[2].listened); XCTAssertNil(es[3].trackNumber)
        XCTAssertEqual(es[1].date, Date(timeIntervalSince1970: 1700000900))
        var t1 = Track(relativePath: "1.mp3"); t1.id = 1; t1.artist = "Band"; t1.album = "Record"; t1.title = "Song One"
        var t2 = Track(relativePath: "2.mp3"); t2.id = 2; t2.artist = "Band"; t2.title = "Song Two"
        let r = ScrobbleLog.updates(entries: es, cursor: 0, library: [t1, t2])
        XCTAssertEqual(r.cursor, 5)
        XCTAssertEqual(r.updates, [.init(trackId: 1, plays: 2, lastPlayed: Date(timeIntervalSince1970: 1700000900)),
                                   .init(trackId: 2, plays: 1, lastPlayed: Date(timeIntervalSince1970: 1700002000))])
        // only new entries after the cursor count; a shorter (reset) log starts over
        let again = ScrobbleLog.updates(entries: es, cursor: 5, library: [t1, t2])
        XCTAssertTrue(again.updates.isEmpty)
        XCTAssertEqual(ScrobbleLog.updates(entries: Array(es.prefix(2)), cursor: 5, library: [t1]).updates.first?.plays, 2)
        XCTAssertEqual(ScrobbleLog.updates(entries: es, cursor: 1, library: [t1]).updates.first?.plays, 1)
    }

    func testScrobbleReadFromVolumeAndDatabase() throws {
        try Data(log.utf8).write(to: volume.appendingPathComponent(".scrobbler.log"))
        XCTAssertEqual(ScrobbleLog.read(volume: volume)?.count, 5)
        XCTAssertNil(ScrobbleLog.read(volume: tmp.appendingPathComponent("media")))
        let db = try LibraryDatabase()
        var t = Track(relativePath: "x.mp3"); t.title = "Song One"; t.artist = "Band"
        t = try db.insert(t)
        try db.addPlays(id: t.id!, count: 2, lastPlayed: Date(timeIntervalSince1970: 100))
        try db.addPlays(id: t.id!, count: 1, lastPlayed: Date(timeIntervalSince1970: 50))
        let got = try db.track(id: t.id!)!
        XCTAssertEqual(got.playCount, 3); XCTAssertEqual(got.lastPlayed, Date(timeIntervalSince1970: 100))
    }

    // MARK: profiles

    func testProfilePresets() throws {
        XCTAssertEqual(DeviceProfile.all.map(\.id), ["innioasis-y2", "rockbox", "generic-usb", "fiio-hiby"])
        XCTAssertEqual(DeviceProfile.named("rockbox").playlistExtension, "m3u8")
        XCTAssertEqual(DeviceProfile.named("nope").id, "innioasis-y2")
        XCTAssertTrue(DeviceProfile.rockbox.musicFormats.contains("flac"))
        XCTAssertFalse(DeviceProfile.fiioHiby.musicFormats.contains("dsf"))
        XCTAssertEqual(DeviceProfile.genericUSB.musicFormats, ["mp3"])
        var flac = Track(relativePath: "x/y.flac"); flac.id = 1; flac.title = "F"; flac.artist = "A"; flac.album = "B"; flac.trackNumber = 1
        XCTAssertTrue(DeviceProfile.rockbox.supportsMusic(flac)); XCTAssertFalse(DeviceProfile.innioasisY2.supportsMusic(flac))
        XCTAssertTrue(DeviceProfile.rockbox.devicePath(for: flac).hasSuffix(".flac"))
        // end to end: Rockbox gets the FLAC copied untouched and a .m3u8 in Playlists/
        let src = media.appendingPathComponent(flac.relativePath)
        try FileManager.default.createDirectory(at: src.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3, 4]).write(to: src); flac.fileSize = 4
        let pl = PlaylistContent(name: "Mix", trackIds: [1])
        let plan = SyncPlanner.plan(desired: [flac], playlists: [pl], manifest: SyncManifest(), profile: .rockbox, volume: volume)
        try SyncEngine().run(plan, manifest: SyncManifest(), profile: .rockbox, volume: volume, mediaRoot: media, availableBytes: nil) { _ in }
        let text = try String(contentsOf: volume.appendingPathComponent("Playlists/Mix.m3u8"), encoding: .utf8)
        XCTAssertTrue(text.contains("../Music/A/B/01 F.flac"), text)
        // settings decode tolerantly and profile name override round-trips
        var s = DeviceSettings(); s.profileName = "My Hiby"; s.convertKbps = 192; s.autofill.source = .leastPlayed; s.syncPlayCountsBack = true
        let back = try JSONDecoder().decode(DeviceSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
        XCTAssertEqual(try JSONDecoder().decode(DeviceSettings.self, from: Data("{}".utf8)).convertKbps, nil)
    }

    // MARK: chapters

    func chplBox(_ chs: [(String, Double)], version: UInt8 = 1) -> Data {
        var p = Data([version, 0, 0, 0])
        if version == 1 { p += Data([0, 0, 0, 0]) }
        p.append(UInt8(chs.count))
        for (t, s) in chs {
            var v = UInt64(s * 10_000_000).bigEndian
            p += Data(bytes: &v, count: 8)
            p.append(UInt8(t.utf8.count)); p += Data(t.utf8)
        }
        func box(_ name: String, _ body: Data) -> Data {
            var len = UInt32(body.count + 8).bigEndian
            return Data(bytes: &len, count: 4) + Data(name.utf8) + body
        }
        return box("moov", box("mvhd", Data(count: 20)) + box("udta", box("chpl", p)))
    }

    func testChplParsing() throws {
        let file = tmp.appendingPathComponent("book.m4b")
        var data = chplBox([("Intro", 0), ("Chapter 1", 65.5), ("Épilogue", 3700)])
        // ftyp + free box in front, mdat after: the walker must skip boxes
        var ftyp = Data([0, 0, 0, 16]) + Data("ftypM4B ".utf8) + Data([0, 0, 0, 0])
        ftyp += Data([0, 0, 0, 12]) + Data("free".utf8) + Data([0, 0, 0, 0])
        data = ftyp + data + Data([0, 0, 0, 12]) + Data("mdat".utf8) + Data([9, 9, 9, 9])
        try data.write(to: file)
        let ch = ChapterReader.read(url: file, duration: 4000)
        XCTAssertEqual(ch.map(\.title), ["Intro", "Chapter 1", "Épilogue"])
        XCTAssertEqual(ch[1].start, 65.5, accuracy: 0.001)
        XCTAssertEqual(ch[0].end, 65.5); XCTAssertEqual(ch[2].end, 4000)
        // version 0 layout
        let v0 = ChapterReader.parseChpl(inMoov: chplBox([("A", 1)], version: 0).dropFirst(8))
        XCTAssertEqual(v0?.first?.title, "A")
        XCTAssertNil(ChapterReader.parseChplPayload(Data([1, 0])))
    }

    func testFFprobeChapters() {
        let json = """
        {"chapters":[{"id":0,"time_base":"1/1000","start":0,"start_time":"0.000000","end":60000,"end_time":"60.000000","tags":{"title":"Opening"}},
        {"id":1,"start_time":"60.000000","end_time":"120.5","tags":{}},
        {"id":2,"start_time":"120.5","end_time":"200.0","tags":{"TITLE":"Third"}}]}
        """
        let ch = ChapterReader.parseFFprobe(Data(json.utf8))
        XCTAssertEqual(ch.map(\.title), ["Opening", "Chapter 2", "Third"])
        XCTAssertEqual(ch[1].end, 120.5)
        XCTAssertTrue(ChapterReader.parseFFprobe(Data("{}".utf8)).isEmpty)
    }

    func testRealM4BChapters() throws {
        guard let ffmpeg = ExternalTools.ffmpeg else { throw XCTSkip("no ffmpeg") }
        let meta = tmp.appendingPathComponent("meta.txt")
        try """
        ;FFMETADATA1
        [CHAPTER]
        TIMEBASE=1/1000
        START=0
        END=3000
        title=One
        [CHAPTER]
        TIMEBASE=1/1000
        START=3000
        END=6000
        title=Two
        """.write(to: meta, atomically: true, encoding: .utf8)
        let out = tmp.appendingPathComponent("b.m4b")
        let r = try ExternalTools.run(ffmpeg, ["-nostdin", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "sine=d=6", "-i", meta.path,
                                               "-map_metadata", "1", "-c:a", "aac", out.path])
        guard r.status == 0 else { throw XCTSkip("ffmpeg couldn't make an m4b: \(r.stderr)") }
        let ch = ChapterReader.read(url: out, duration: 6)
        XCTAssertEqual(ch.map(\.title), ["One", "Two"])
        XCTAssertEqual(ch[1].start, 3, accuracy: 0.05)
    }

    func testChapterNavigation() {
        let ch = [Chapter(title: "A", start: 0), Chapter(title: "B", start: 100), Chapter(title: "C", start: 250)]
        XCTAssertEqual(ChapterList.index(at: 99.9, in: ch), 0)
        XCTAssertEqual(ChapterList.index(at: 100, in: ch), 1)
        XCTAssertEqual(ChapterList.index(at: 9999, in: ch), 2)
        XCTAssertEqual(ChapterList.next(after: 10, in: ch), 100)
        XCTAssertNil(ChapterList.next(after: 300, in: ch))
        XCTAssertEqual(ChapterList.previous(before: 130, in: ch), 100, "restart the current chapter")
        XCTAssertEqual(ChapterList.previous(before: 101, in: ch), 0, "just started: go back one")
        XCTAssertEqual(ChapterList.previous(before: 1, in: ch), 0)
        XCTAssertEqual(ChapterList.formatTime(3725), "1:02:05"); XCTAssertEqual(ChapterList.formatTime(65), "1:05")
        XCTAssertNil(ChapterList.index(at: 5, in: []))
    }

    // MARK: queue

    func testSyncQueue() {
        var q = SyncQueue()
        XCTAssertTrue(q.isIdle)
        XCTAssertEqual(q.enqueue(["a", "b", "a", "c"]), 3)
        XCTAssertEqual(q.startNext(), "a")
        XCTAssertNil(q.startNext(), "one at a time")
        XCTAssertEqual(q.enqueue(["b", "d"]), 1, "already waiting is not queued twice")
        XCTAssertEqual(q.position?.index, 1); XCTAssertEqual(q.position?.of, 4)
        XCTAssertEqual(q.fraction(currentFraction: 0.5), 0.5 / 4, accuracy: 1e-9)
        q.finishCurrent()
        XCTAssertEqual(q.startNext(), "b")
        q.finishCurrent(error: "disk full")
        XCTAssertEqual(q.failures, ["b": "disk full"])
        XCTAssertEqual(q.fraction(currentFraction: 0), 0.5, accuracy: 1e-9)
        q.remove("d")
        XCTAssertEqual(q.startNext(), "c"); q.finishCurrent()
        XCTAssertTrue(q.isIdle)
        XCTAssertEqual(q.batchDone, 3)
        XCTAssertEqual(q.enqueue(["a"]), 1)
        XCTAssertEqual(q.batchTotal, 1, "a new batch starts when idle"); XCTAssertTrue(q.failures.isEmpty)
    }
}
