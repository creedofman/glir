import XCTest
@testable import GlirCore

final class PlaybackTests: XCTestCase {
    /// MPEG1 Layer III, 44.1 kHz, stereo frame header + Xing/Info + LAME tag, as ffmpeg/LAME write them.
    func lameFile(delay: Int, padding: Int, frames: UInt32, id3Size: Int = 0, tag: String = "Info") -> Data {
        var d = Data()
        if id3Size > 0 {
            d += Data([0x49, 0x44, 0x33, 4, 0, 0, 0, 0, UInt8((id3Size >> 7) & 0x7F), UInt8(id3Size & 0x7F)])
            d += Data(count: id3Size)
        }
        d += Data([0xFF, 0xFB, 0x90, 0x04])
        d += Data(count: 32)
        d += Data(tag.utf8)
        d += Data([0, 0, 0, 1])                         // flags: frames only
        d += withUnsafeBytes(of: frames.bigEndian) { Data($0) }
        var lame = Data("LAME3.100".utf8) + Data(count: 12)
        lame += Data([UInt8(delay >> 4), UInt8((delay & 0xF) << 4 | padding >> 8), UInt8(padding & 0xFF)])
        d += lame + Data(count: 200)
        return d
    }

    func testParsesLameTag() {
        let g = GaplessInfo.parse(lameFile(delay: 576, padding: 1260, frames: 193))
        XCTAssertEqual(g, GaplessInfo(delay: 576, padding: 1260, source: .lame, rawSamples: 193 * 1152))
    }

    func testParsesLameTagBehindID3AndXingId() {
        let g = GaplessInfo.parse(lameFile(delay: 1105, padding: 2000, frames: 10, id3Size: 700, tag: "Xing"))
        XCTAssertEqual(g?.delay, 1105)
        XCTAssertEqual(g?.padding, 2000)
    }

    func testNoTagMeansNoInfo() {
        XCTAssertNil(GaplessInfo.parse(Data([0xFF, 0xFB, 0x90, 0x04]) + Data(count: 500)))
        XCTAssertNil(GaplessInfo.parse(Data()))
    }

    func testParsesITunSMPBInID3() {
        let text = " 00000000 00000210 000004CB 00000000000F5B0A 00000000 00000000"
        var body = Data([0])
        body.append(Data("eng".utf8)); body.append(Data("iTunSMPB".utf8)); body.append(Data([0])); body.append(Data(text.utf8))
        var frame = Data("COMM".utf8)
        frame.append(Data([0, 0, UInt8(body.count >> 8), UInt8(body.count & 0xFF), 0, 0]))
        frame.append(body)
        var d = Data([0x49, 0x44, 0x33, 3, 0, 0, 0, 0, UInt8(frame.count >> 7), UInt8(frame.count & 0x7F)])
        d.append(frame)
        d.append(Data([0xFF, 0xFB, 0x90, 0x04])); d.append(Data(count: 100))
        let g = GaplessInfo.parse(d)
        XCTAssertEqual(g, GaplessInfo(delay: 0x210, padding: 0x4CB, source: .iTunSMPB, validSamples: 0xF5B0A))
        XCTAssertEqual(g?.trim(decodedFrames: 0xF5B0A + 0x210 + 0x4CB).start, 0x210)
        XCTAssertEqual(g?.trim(decodedFrames: 0xF5B0A + 0x210 + 0x4CB).count, 0xF5B0A)
    }

    func testTrimLeavesAlreadyTrimmedDecoderAlone() {
        let g = GaplessInfo(delay: 576, padding: 1260, source: .lame, rawSamples: 193 * 1152)
        let t = g.trim(decodedFrames: 220_500)
        XCTAssertEqual(t.start, 0); XCTAssertEqual(t.count, 220_500)
    }

    func testTrimUntrimmedDecode() {
        let g = GaplessInfo(delay: 576, padding: 1260, source: .lame, rawSamples: 193 * 1152)
        let t = g.trim(decodedFrames: 193 * 1152)
        let raw: Int64 = 193 * 1152
        XCTAssertEqual(t.start, Int64(1105))
        XCTAssertEqual(t.count, raw - 1105 - 731)
    }

    func testUpNextOrdering() {
        var u = UpNextList()
        u.append([1, 2]); u.playNext([8, 9]); u.append([3])
        XCTAssertEqual(u.ids, [8, 9, 1, 2, 3])
        u.move(from: IndexSet(integer: 4), to: 0)
        XCTAssertEqual(u.ids, [3, 8, 9, 1, 2])
        u.move(from: IndexSet(integer: 0), to: 3)       // drop between rows 2 and 3
        XCTAssertEqual(u.ids, [8, 9, 3, 1, 2])
        u.remove(at: IndexSet([0, 4]))
        XCTAssertEqual(u.ids, [9, 3, 1])
        XCTAssertEqual(u.removeFirst(), 9)
        u.clear()
        XCTAssertTrue(u.ids.isEmpty)
    }

    func testHistoryIsBounded() {
        var h = PlayHistory(limit: 100)
        for i in 0..<150 { h.push(Int64(i)) }
        XCTAssertEqual(h.ids.count, 100)
        XCTAssertEqual(h.pop(), 149)
        XCTAssertEqual(h.ids.first, 50)
    }

    func testSkipRule() {
        XCTAssertTrue(PlaybackRules.isSkip(elapsed: 3, isAudiobook: false))
        XCTAssertFalse(PlaybackRules.isSkip(elapsed: 25, isAudiobook: false))
        XCTAssertFalse(PlaybackRules.isSkip(elapsed: 3, isAudiobook: true))
    }

    func testSkipColumnsMigrate() throws {
        let db = try LibraryDatabase()
        let t = try db.insert(Track(relativePath: "a.mp3"))
        try db.markSkipped(id: t.id!)
        try db.markSkipped(id: t.id!)
        let r = try db.track(id: t.id!)!
        XCTAssertEqual(r.skipCount, 2)
        XCTAssertNotNil(r.lastSkipped)
    }

    func testCrossfadeRules() {
        var a = Track(relativePath: "a"); a.album = "X"; a.artist = "A"
        var b = Track(relativePath: "b"); b.album = "X"; b.artist = "A"
        var c = Track(relativePath: "c"); c.album = "Y"; c.artist = "A"
        let sr = 44100.0
        func f(_ x: Track, _ y: Track, _ g1: Bool, _ g2: Bool, secs: Int = 6) -> Int64 {
            PlaybackRules.crossfadeFrames(seconds: secs, sampleRate: sr, current: x, next: y, currentGapless: g1, nextGapless: g2,
                                          currentFrames: 44100 * 200, nextFrames: 44100 * 200)
        }
        XCTAssertEqual(f(a, b, true, true), 0)                  // same album, gapless data
        XCTAssertEqual(f(a, b, false, true), 6 * 44100)         // no gapless data → crossfade
        XCTAssertEqual(f(a, c, true, true), 6 * 44100)          // different album
        XCTAssertEqual(f(a, c, true, true, secs: 0), 0)
        c.mediaKind = MediaKind.audiobook
        XCTAssertEqual(f(a, c, false, false), 0)
        XCTAssertEqual(PlaybackRules.crossfadeFrames(seconds: 12, sampleRate: sr, current: a, next: Track(relativePath: "z"),
                                                     currentGapless: false, nextGapless: false, currentFrames: 44100 * 10, nextFrames: 44100 * 100), 5 * 44100)
    }
}
