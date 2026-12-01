import XCTest
@testable import GlirCore

final class DiscsAndFormatsTests: XCTestCase {
    var tmp: URL!
    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glir-m5-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        LibraryImporter.analyzeLoudnessOnImport = false
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    let okc = CDTOC(firstTrack: 1, lastTrack: 12, leadout: 242387,
                    offsets: [150, 21636, 50551, 70783, 90795, 113395, 133171, 142126, 159578, 181123, 198419, 218045])

    func tone(_ name: String, seconds: Double = 2) throws -> URL {
        guard let ff = ExternalTools.ffmpeg else { throw XCTSkip("ffmpeg not installed") }
        let u = tmp.appendingPathComponent(name)
        let r = try ExternalTools.run(ff, ["-nostdin", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=\(seconds)",
                                           "-ac", "2", "-ar", "44100", u.path])
        XCTAssertEqual(r.status, 0, r.stderr)
        return u
    }

    // MARK: 1. formats

    func testEncoderSettingFormats() {
        XCTAssertEqual(EncoderSetting.v0.fileExtension, "mp3")
        XCTAssertEqual(EncoderSetting.aac256.fileExtension, "m4a")
        XCTAssertEqual(EncoderSetting.alac.fileExtension, "m4a")
        XCTAssertEqual(EncoderSetting.aiff.fileExtension, "aiff")
        XCTAssertEqual(EncoderSetting.wav.fileExtension, "wav")
        XCTAssertTrue(EncoderSetting.allCases.contains(.aac128) && EncoderSetting.allCases.contains(.aac320))
        XCTAssertFalse(EncoderSetting.wav.supportsArtwork)
        XCTAssertEqual(EncoderSetting(rawValue: "v0"), .v0)   // stored preferences keep working
        let a = Transcoder.arguments(source: URL(fileURLWithPath: "/a.flac"), out: URL(fileURLWithPath: "/o.m4a"), setting: .aac192, tag: ID3Tag())
        XCTAssertTrue(a.contains("192k"))
        var tag = ID3Tag(); tag.title = "T"; tag.trackNumber = 3; tag.trackCount = 9
        let w = Transcoder.arguments(source: URL(fileURLWithPath: "/a.flac"), out: URL(fileURLWithPath: "/o.wav"), setting: .wav, tag: tag)
        XCTAssertTrue(w.contains("title=T") && w.contains("track=3/9") && w.contains("pcm_s16le"))
    }

    func testImportEachFormatWithTags() async throws {
        let src = try tone("song.wav")
        var tag = ID3Tag(); tag.title = "Hum"; tag.artist = "Tuner"; tag.album = "Pitch"; tag.trackNumber = 1
        for (setting, ext) in [(EncoderSetting.v0, "mp3"), (.aac128, "m4a"), (.alac, "m4a"), (.aiff, "aiff"), (.wav, "wav")] {
            let media = tmp.appendingPathComponent("media-" + setting.rawValue)
            let imp = LibraryImporter(db: try LibraryDatabase(), mediaRoot: media)
            imp.encoder = setting
            let t = try await imp.importOne(src, overrideTag: tag)
            XCTAssertEqual(t.fileExtension, ext, setting.rawValue)
            XCTAssertEqual(t.relativePath, "Tuner/Pitch/01 Hum." + ext)
            XCTAssertEqual(t.duration, 2, accuracy: 0.2, setting.rawValue)
            // tags really are in the file
            if let probe = ExternalTools.ffprobe {
                let r = try ExternalTools.run(probe, ["-v", "error", "-show_entries", "format_tags=title,artist", "-of", "default=nw=1",
                                                      media.appendingPathComponent(t.relativePath).path])
                let out = r.stderr + String(decoding: r.stdout, as: UTF8.self)
                XCTAssertTrue(out.lowercased().contains("hum"), "\(setting.rawValue): \(out)")
            }
        }
    }

    func testAACKeepsCoverArt() async throws {
        let src = try tone("song.wav")
        var tag = ID3Tag(); tag.title = "Art"; tag.artist = "A"; tag.album = "B"
        tag.artwork = SyncTests().jpeg()
        let imp = LibraryImporter(db: try LibraryDatabase(), mediaRoot: tmp.appendingPathComponent("m"))
        imp.encoder = .aac256
        let t = try await imp.importOne(src, overrideTag: tag)
        XCTAssertTrue(t.hasArtwork)
        XCTAssertNotNil(ArtworkReader.artwork(tmp.appendingPathComponent("m/" + t.relativePath)))
    }

    func testDeviceProfileSyncsOnlySupportedFormats() {
        var mp3 = Track(relativePath: "A/B/01 x.mp3"); mp3.id = 1; mp3.artist = "A"; mp3.album = "B"; mp3.title = "x"
        var m4a = Track(relativePath: "A/B/02 y.m4a"); m4a.id = 2; m4a.artist = "A"; m4a.album = "B"; m4a.title = "y"
        var flac = Track(relativePath: "A/B/03 z.flac"); flac.id = 3; flac.artist = "A"; flac.album = "B"; flac.title = "z"
        let vol = tmp.appendingPathComponent("vol")
        let plan = SyncPlanner.plan(desired: [mp3, m4a, flac], playlists: [PlaylistContent(name: "P", trackIds: [1, 2, 3])],
                                    manifest: SyncManifest.read(volume: vol), profile: .innioasisY2, volume: vol)
        XCTAssertEqual(plan.copies.map(\.track.id), [1])
        XCTAssertEqual(Set(plan.unsupported.compactMap(\.id)), [2, 3])
        XCTAssertEqual(plan.playlists[0].trackIds, [1])
        // a profile that lists more formats syncs them, with their own extension
        var wider = DeviceProfile.innioasisY2
        wider.musicFormats = ["mp3", "m4a", "flac"]
        let plan2 = SyncPlanner.plan(desired: [mp3, m4a, flac], playlists: [], manifest: SyncManifest.read(volume: vol), profile: wider, volume: vol)
        XCTAssertEqual(plan2.copies.count, 3)
        XCTAssertEqual(Set(plan2.copies.map { ($0.path as NSString).pathExtension }), ["mp3", "m4a", "flac"])
        XCTAssertTrue(plan2.unsupported.isEmpty)
        XCTAssertEqual(DeviceProfile.innioasisY2.musicFormats, ["mp3"])
    }

    // MARK: 2. Create Version

    func testCreateVersionKeepsTagsAndAddsOrReplaces() async throws {
        let src = try tone("song.wav")
        let db = try LibraryDatabase()
        let media = tmp.appendingPathComponent("media")
        let imp = LibraryImporter(db: db, mediaRoot: media)
        var tag = ID3Tag(); tag.title = "Orig"; tag.artist = "Band"; tag.album = "LP"; tag.trackNumber = 2; tag.artwork = SyncTests().jpeg()
        var orig = try await imp.importOne(src, overrideTag: tag)
        orig.rating = 80; try db.update(orig)
        let pl = try db.createPlaylist(name: "Mix", trackIds: [orig.id!])

        let add = try await VersionCreator.create(from: orig, setting: .aac256, importer: imp, db: db, mediaRoot: media, replace: false)
        XCTAssertEqual(add.fileExtension, "m4a")
        XCTAssertEqual(add.title, "Orig"); XCTAssertEqual(add.trackNumber, 2); XCTAssertEqual(add.rating, 80)
        XCTAssertTrue(add.hasArtwork)
        XCTAssertEqual(try db.allTracks().count, 2)
        XCTAssertEqual(imp.encoder, .v0)   // the preference is untouched

        // MP3 → MP3 re-encodes into a separate file
        let again = try await VersionCreator.create(from: orig, setting: .v2, importer: imp, db: db, mediaRoot: media, replace: false)
        XCTAssertNotEqual(again.relativePath, orig.relativePath)
        XCTAssertEqual(try db.allTracks().count, 3)

        let rep = try await VersionCreator.create(from: add, setting: .alac, importer: imp, db: db, mediaRoot: media, replace: true)
        XCTAssertEqual(try db.allTracks().count, 3)
        XCTAssertNil(try db.track(id: add.id!))
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.appendingPathComponent(add.relativePath).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: media.appendingPathComponent(rep.relativePath).path))
        _ = pl
    }

    // MARK: 3. secure rip + AccurateRip

    func testSecureReaderAgreesAfterRetry() {
        var n = 0
        let good = Data([1, 2, 3, 4]), bad = Data([9, 9, 9, 9])
        let (d, o) = SecureReader.readSecurely { n += 1; return n == 2 ? bad : good }   // good, bad, good
        XCTAssertEqual(d, good)
        XCTAssertEqual(o, .consistent(attempts: 3))
    }

    func testSecureReaderGivesUpAndFlags() {
        var n = 0
        let (d, o) = SecureReader.readSecurely(maxAttempts: 4) { n += 1; return Data([UInt8(n)]) }
        XCTAssertEqual(d, Data([1]))
        XCTAssertEqual(o, .inconsistent(attempts: 4))
        XCTAssertFalse(o.isGood)
        let (d2, o2) = SecureReader.readSecurely { throw CocoaError(.fileReadUnknown) }
        XCTAssertNil(d2)
        if case .failed = o2 {} else { XCTFail() }
        XCTAssertEqual(SecureReader.readSecurely { Data([5]) }.outcome, .consistent(attempts: 2))
    }

    func testAIFFRoundTrip() throws {
        let pcm = Data((0..<4000).map { UInt8($0 & 255) })
        let aiff = CDAudio.aiff(wrappingPCM: pcm)
        XCTAssertEqual(try CDAudio.pcm(ofAIFF: aiff), pcm)
        // ffmpeg agrees it is a valid 44.1 kHz stereo file
        if let probe = ExternalTools.ffprobe {
            let u = tmp.appendingPathComponent("w.aiff"); try aiff.write(to: u)
            let r = try ExternalTools.run(probe, ["-v", "error", "-show_entries", "stream=sample_rate,channels", "-of", "csv=p=0", u.path])
            XCTAssertEqual(String(decoding: r.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), "44100,2")
        }
        XCTAssertThrowsError(try CDAudio.pcm(ofAIFF: Data("nope".utf8)))
    }

    func testAccurateRipDiscIDsAndURL() {
        let ids = AccurateRip.discIDs(okc)
        XCTAssertEqual(ids.id1, 0x18b8f1)
        XCTAssertEqual(ids.id2, 0xe2d538)
        XCTAssertEqual(ids.cddb, 0xa60c9d0c)
        XCTAssertEqual(AccurateRip.url(for: okc).absoluteString,
                       "http://www.accuraterip.com/accuraterip/1/f/8/dBAR-012-0018b8f1-00e2d538-a60c9d0c.bin")
    }

    /// A real disc (4 tracks) and its real dBAR response from accuraterip.com, so IDs, URL and parsing are checked against the service.
    func testAccurateRipRealDiscVector() throws {
        let toc = CDTOC(firstTrack: 1, lastTrack: 4, leadout: 0xD84A, offsets: [0x96, 0x2D2B, 0x6256, 0xB327])
        let ids = AccurateRip.discIDs(toc)
        XCTAssertEqual(String(format: "%08x-%08x-%08x", ids.id1, ids.id2, ids.cddb), "0002189a-00087f33-1f02e004")
        XCTAssertEqual(AccurateRip.url(for: toc).absoluteString,
                       "http://www.accuraterip.com/accuraterip/a/9/8/dBAR-004-0002189a-00087f33-1f02e004.bin")
        let data = try XCTUnwrap(Data(base64Encoded: "BJoYAgAzfwgABOACHwWnYCvz6DXvUgUFypOpP+ju6gWa2xVPdzol/gU6FAqDg08fKQSaGAIAM38IAATgAh8DmpXRkQAAAAADxG/vuAAAAAAD889z6QAAAAADRRZriwAAAAA="))
        let p = AccurateRip.parse(data)
        XCTAssertEqual(p.count, 2)
        XCTAssertEqual(p[0].trackCount, 4)
        XCTAssertEqual(p[0].id1, 0x0002189a)
        XCTAssertEqual(p[0].tracks.count, 4)
        XCTAssertEqual(p[0].tracks[0].confidence, 5)
        XCTAssertEqual(p[0].tracks.map(\.crc), [0xf32b60a7, 0xa993ca05, 0x4f15db9a, 0x830a143a])
        XCTAssertEqual(p[1].tracks.map(\.confidence), [3, 3, 3, 3])
    }

    /// Synthetic samples: left = 3i, right = 7i (16-bit), stored big-endian like the AIFF from a CD.
    func syntheticPCM(frames: Int = 10000) -> Data {
        var d = Data()
        for i in 0..<frames {
            let l = UInt16(truncatingIfNeeded: i * 3), r = UInt16(truncatingIfNeeded: i * 7)
            d.append(contentsOf: [UInt8(l >> 8), UInt8(l & 255), UInt8(r >> 8), UInt8(r & 255)])
        }
        return d
    }

    func testAccurateRipChecksumsKnownAnswers() {
        let pcm = syntheticPCM()
        XCTAssertEqual(AccurateRip.checksums(pcm: pcm, isFirst: false, isLast: false).v1, 0x9ed4e8f0)
        XCTAssertEqual(AccurateRip.checksums(pcm: pcm, isFirst: false, isLast: false).v2, 0xa0960072)
        XCTAssertEqual(AccurateRip.checksums(pcm: pcm, isFirst: true, isLast: false).v1, 0x5fc95668)
        XCTAssertEqual(AccurateRip.checksums(pcm: pcm, isFirst: false, isLast: true).v1, 0x69dbebac)
        XCTAssertEqual(AccurateRip.checksums(pcm: pcm, isFirst: true, isLast: true).v2, 0x2b81b3ae)
    }

    func dbar(_ pressings: [[(Int, UInt32)]], id: (UInt32, UInt32, UInt32) = (1, 2, 3)) -> Data {
        var d = Data()
        func le(_ v: UInt32) { d.append(contentsOf: [UInt8(v & 255), UInt8(v >> 8 & 255), UInt8(v >> 16 & 255), UInt8(v >> 24)]) }
        for p in pressings {
            d.append(UInt8(p.count)); le(id.0); le(id.1); le(id.2)
            for (conf, crc) in p { d.append(UInt8(conf)); le(crc); le(0xDEAD) }
        }
        return d
    }

    func testAccurateRipParseAndVerdicts() {
        let pcm = syntheticPCM()
        let c = AccurateRip.checksums(pcm: pcm, isFirst: false, isLast: false)
        let data = dbar([[(3, 0x1111), (5, c.v1)], [(12, 0x2222), (40, 0x3333)]])
        let presses = AccurateRip.parse(data)
        XCTAssertEqual(presses.count, 2)
        XCTAssertEqual(presses[0].tracks[1], AccurateRipEntry(confidence: 5, crc: c.v1, crc450: 0xDEAD))
        XCTAssertEqual(AccurateRip.verdict(trackIndex: 1, checksums: c, pressings: presses), .verified(confidence: 5))
        XCTAssertEqual(AccurateRip.verdict(trackIndex: 0, checksums: c, pressings: presses), .mismatch)
        XCTAssertEqual(AccurateRip.verdict(trackIndex: 1, checksums: c, pressings: []), .notInDatabase)
        XCTAssertEqual(AccurateRip.verdict(trackIndex: 1, checksums: c, pressings: presses).text, "verified (confidence 5)")
        // v2 checksums match too, and the best confidence across pressings wins
        let both = AccurateRip.parse(dbar([[(7, c.v2)], [(9, c.v1)]]))
        XCTAssertEqual(AccurateRip.verdict(trackIndex: 0, checksums: c, pressings: both), .verified(confidence: 9))
        XCTAssertTrue(AccurateRip.parse(Data([5, 1, 2])).isEmpty)   // truncated
    }

    func testRipLogAndStatus() throws {
        var a = TrackRipStatus(number: 1, title: "One"); a.read = .consistent(attempts: 2); a.accurate = .verified(confidence: 4); a.crc1 = 0xAB; a.crc2 = 0xCD
        var b = TrackRipStatus(number: 2, title: "Two"); b.read = .inconsistent(attempts: 5); b.accurate = .mismatch
        var c = TrackRipStatus(number: 3, title: "Three"); c.read = .consistent(attempts: 2); c.accurate = .unavailable("offline")
        XCTAssertEqual(a.summary, "✓ verified (4)")
        XCTAssertEqual(b.summary, "⚠︎ reads differed")
        XCTAssertEqual(c.summary, "✓ secure")
        let text = RipLog.render(album: "LP", artist: "Band", discID: "XYZ", secure: true, accurateRipNote: "not reachable", tracks: [a, b, c])
        XCTAssertTrue(text.contains("Track 01  One") && text.contains("verified (confidence 4)") && text.contains("INCONSISTENT after 5"))
        XCTAssertTrue(text.contains("1 of 3 tracks verified"))
        let url = try RipLog.write(text, album: "A/B: LP", to: tmp.appendingPathComponent("Rip Logs"))
        XCTAssertTrue(url.lastPathComponent.hasPrefix("A_B_ LP ") && url.pathExtension == "log")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text)
    }

    func testAccurateRipFetchDegradesWhenOffline() async {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [FailingProtocol.self]
        do { _ = try await AccurateRip.fetch(okc, session: URLSession(configuration: cfg)); XCTFail("should throw") } catch {}
    }

    // MARK: 4. join

    func testJoinUnits() {
        let ts = (1...6).map { RipTrack(number: $0, title: "T\($0)", artist: "") }
        XCTAssertEqual(RipPlanner.units(tracks: ts, joins: [[2, 3, 4]]).map(\.numbers), [[1], [2, 3, 4], [5], [6]])
        // not consecutive, single, or overlapping joins are ignored / trimmed
        XCTAssertEqual(RipPlanner.units(tracks: ts, joins: [[1, 3], [5], [5, 6], [6, 5]]).map(\.numbers), [[1], [2], [3], [4], [5, 6]])
        var skipped = ts; skipped[2].include = false     // an unchecked track breaks the join
        XCTAssertEqual(RipPlanner.units(tracks: skipped, joins: [[2, 3]]).map(\.numbers), [[1], [2], [4], [5], [6]])
        let joined = RipPlanner.concatenate([Data([1, 2]), Data([3]), Data([4, 5])])
        XCTAssertEqual(joined, Data([1, 2, 3, 4, 5]))
    }

    // MARK: 5. burn planning and dry-run staging

    func songs(_ n: Int, seconds: Double, size: Int64 = 4_000_000) -> [Track] {
        (1...n).map { i in
            var t = Track(relativePath: "A/B/\(i).mp3"); t.id = Int64(i); t.title = "Song \(i)"; t.artist = "A"; t.album = "B"
            t.trackNumber = i; t.duration = seconds; t.fileSize = size
            return t
        }
    }

    func testAudioCapacityAndSplit() {
        var o = DiscOptions(); o.kind = .audioCD; o.gapSeconds = 2
        let twenty = songs(20, seconds: 240)       // 80 min + gaps: too long
        XCTAssertFalse(DiscPlanner.fits(twenty, options: o))
        XCTAssertTrue(DiscPlanner.fits(Array(twenty.prefix(19)), options: o))   // 76 min + 36 s of gaps
        o.gapSeconds = 0
        XCTAssertTrue(DiscPlanner.fits(Array(twenty), options: o))   // exactly 80:00 with no gaps
        o.gapSeconds = 2
        let discs = DiscPlanner.split(twenty, options: o)
        XCTAssertEqual(discs.map(\.count), [19, 1])
        XCTAssertEqual(discs.flatMap { $0 }.map(\.id), twenty.map(\.id))   // order kept
        o.capacity = .cd74
        XCTAssertEqual(DiscPlanner.split(twenty, options: o).count, 2)
        XCTAssertEqual(DiscPlanner.split(songs(100, seconds: 10), options: DiscOptions()).map(\.count), [99, 1])   // 99-track limit
    }

    func testMP3AndDataCapacity() {
        var o = DiscOptions(); o.kind = .mp3CD
        let big = songs(200, seconds: 300, size: 5_000_000)       // 1 GB
        XCTAssertEqual(DiscPlanner.split(big, options: o).map(\.count), [147, 53])
        o.kind = .dataDisc; o.capacity = .dvd
        XCTAssertTrue(DiscPlanner.fits(big, options: o))
        var flac = songs(1, seconds: 300)[0]; flac.relativePath = "x.flac"
        o.kind = .mp3CD; o.capacity = .cd80
        XCTAssertEqual(DiscPlanner.bytes(flac, kind: .mp3CD), 9_600_000)   // converted to 256 kbps
    }

    func testLayoutGapsSoundCheckAndCue() {
        var ts = songs(3, seconds: 10)
        ts[1].loudness = -26; ts[1].peak = -20
        var o = DiscOptions(); o.gapSeconds = 2; o.soundCheck = true
        let l = DiscPlanner.layout(ts, options: o)
        XCTAssertEqual(l.map(\.startSector), [0, 750 + 150, 750 + 150 + 750 + 150])
        XCTAssertEqual(l.map(\.pregapSectors), [0, 150, 150])
        XCTAssertEqual(l[0].gainDB, 0)
        XCTAssertEqual(l[1].gainDB, 10, accuracy: 0.01)
        o.gapSeconds = 0
        XCTAssertEqual(DiscPlanner.layout(ts, options: o).map(\.startSector), [0, 750, 1500])
        let cue = DiscPlanner.cueSheet(layout: l, title: "Mix", performer: "Various", cdText: true, file: "d.cdr")
        XCTAssertTrue(cue.contains("TITLE \"Mix\"") && cue.contains("TRACK 02 AUDIO") && cue.contains("INDEX 01 00:12:00"))
        XCTAssertFalse(DiscPlanner.cueSheet(layout: l, title: "Mix", performer: "V", cdText: false, file: "d.cdr").contains("PERFORMER"))
        XCTAssertEqual(DiscPlanner.minutes(sectors: 4800 * 75), "80:00")
    }

    func testDryRunStagesAudioDiscImage() throws {
        let wav = try tone("a.wav", seconds: 1.5)
        let media = tmp.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media.appendingPathComponent("A/B"), withIntermediateDirectories: true)
        var ts: [Track] = []
        for i in 1...3 {
            try FileManager.default.copyItem(at: wav, to: media.appendingPathComponent("A/B/\(i).wav"))
            var t = Track(relativePath: "A/B/\(i).wav"); t.id = Int64(i); t.title = "S\(i)"; t.artist = "A"; t.duration = 1.5; ts.append(t)
        }
        var o = DiscOptions(); o.gapSeconds = 2
        let r = try DiscStager.stage(ts, options: o, mediaRoot: media, into: tmp.appendingPathComponent("out"), title: "Mix", artist: "A")
        XCTAssertEqual(r.files.count, 3)
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: r.image!.path)[.size] as? Int)
        XCTAssertEqual(size % CDAudio.bytesPerSector, 0)
        let sectors = ts.count * 113 /* 1.5 s = 112.5 → whole sectors of the decoded PCM */ + 2 * 150
        XCTAssertEqual(Double(size / CDAudio.bytesPerSector), Double(sectors), accuracy: 6)
        XCTAssertTrue(try String(contentsOf: r.cue!, encoding: .utf8).contains("PERFORMER \"A\""))
        let pcm = try CDAudio.pcm(ofAIFF: Data(contentsOf: r.files[0]))
        XCTAssertEqual(pcm.count % CDAudio.bytesPerSector, 0)
    }

    func testDryRunStagesMP3CDImage() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil") else { throw XCTSkip("hdiutil is macOS-only") }
        let media = tmp.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media.appendingPathComponent("A/B"), withIntermediateDirectories: true)
        let src = try tone("a.wav", seconds: 1)
        try FileManager.default.copyItem(at: src, to: media.appendingPathComponent("A/B/1.wav"))
        var t = Track(relativePath: "A/B/1.wav"); t.id = 1; t.title = "S"; t.artist = "A"; t.album = "B"; t.duration = 1; t.fileSize = 1
        var o = DiscOptions(); o.kind = .mp3CD
        let r = try DiscStager.stage([t], options: o, mediaRoot: media, into: tmp.appendingPathComponent("out"), title: "Mix", artist: "A")
        XCTAssertEqual(r.files.map(\.pathExtension), ["mp3"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(r.image).path))
    }
}

final class FailingProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

final class PrintModelTests: XCTestCase {
    func t(_ title: String, _ artist: String, _ album: String, _ n: Int, disc: Int? = nil, art: Bool = true) -> Track {
        var x = Track(relativePath: "\(title).mp3"); x.title = title; x.artist = artist; x.album = album
        x.trackNumber = n; x.discNumber = disc; x.duration = 100; x.hasArtwork = art
        return x
    }

    func testAlbumsGroupAndSort() {
        let ts = [t("B2", "Bee", "Hive", 2), t("A2", "Ay", "Alpha", 2), t("B1", "Bee", "Hive", 1), t("A1", "Ay", "Alpha", 1, disc: 1), t("A3", "Ay", "Alpha", 1, disc: 2)]
        let a = PrintModel.albums(ts)
        XCTAssertEqual(a.map(\.title), ["Alpha", "Hive"])
        XCTAssertEqual(a[0].tracks.map(\.title), ["A1", "A2", "A3"])
        XCTAssertEqual(a[0].duration, 300)
    }

    func testJewelCasesOnePerAlbumOrOneMix() {
        let one = [t("x", "A", "L", 1), t("y", "A", "L", 2)]
        XCTAssertEqual(PrintModel.jewelCases(one, listName: "Mix").map(\.title), ["L"])
        let many = [t("x", "A", "L", 1), t("y", "B", "M", 1), t("z", "A", "L", 2)]
        let mix = PrintModel.jewelCases(many, listName: "Road Trip")
        XCTAssertEqual(mix.count, 1)
        XCTAssertEqual(mix[0].title, "Road Trip")
        XCTAssertEqual(mix[0].artist, "Various Artists")
        XCTAssertEqual(mix[0].tracks.map(\.title), ["x", "y", "z"])   // playlist order kept
        XCTAssertEqual(PrintModel.coverAlbums(many).count, 2)
    }

    func testPagination() {
        XCTAssertEqual(PrintModel.paginate(Array(1...10), first: 3, rest: 4), [[1, 2, 3], [4, 5, 6, 7], [8, 9, 10]])
        XCTAssertEqual(PrintModel.paginate([Int](), first: 3, rest: 4), [[]])
        XCTAssertEqual(PrintModel.paginateBlocks(heights: [40, 40, 40, 40, 200], firstPageHeight: 100, pageHeight: 150), [[0, 1], [2, 3], [4]])
        XCTAssertEqual(PrintModel.time(65), "1:05")
        XCTAssertEqual(PrintModel.time(3725), "1:02:05")
    }
}
