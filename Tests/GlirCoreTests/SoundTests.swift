import XCTest
@testable import GlirCore

final class SoundTests: XCTestCase {
    let sample = """
    [Parsed_ebur128_0 @ 0x1] t: 3.9    TARGET:-23 LUFS    M: -41.8 S: -41.8     I: -41.8 LUFS       LRA:   0.0 LU
    [Parsed_ebur128_0 @ 0x1] Summary:

      Integrated loudness:
        I:         -18.4 LUFS
        Threshold: -28.4 LUFS

      Loudness range:
        LRA:         0.0 LU

      True peak:
        Peak:       -3.1 dBFS
    """

    func testParse() {
        let l = LoudnessAnalyzer.parse(sample)
        XCTAssertEqual(l?.lufs, -18.4)
        XCTAssertEqual(l?.peakDB, -3.1)
        XCTAssertNil(LoudnessAnalyzer.parse("nothing here"))
        XCTAssertNil(LoudnessAnalyzer.parse("Summary:\n  Integrated loudness:\n    I:         -inf LUFS\n"))
    }

    func testGain() {
        XCTAssertEqual(LoudnessAnalyzer.gainDB(lufs: -10, peakDB: -1), -6, accuracy: 0.001)       // loud: cut
        XCTAssertEqual(LoudnessAnalyzer.gainDB(lufs: -22, peakDB: -12), 6, accuracy: 0.001)       // quiet: boost
        XCTAssertEqual(LoudnessAnalyzer.gainDB(lufs: -22, peakDB: -2), 1, accuracy: 0.001)        // peak limits boost
        XCTAssertEqual(LoudnessAnalyzer.gainDB(lufs: -22, peakDB: 0), 0, accuracy: 0.001)         // no headroom
        XCTAssertEqual(LoudnessAnalyzer.gainDB(lufs: -60, peakDB: -50), 12, accuracy: 0.001)      // boost clamp
        XCTAssertEqual(LoudnessAnalyzer.gainDB(lufs: 5, peakDB: 0), -18, accuracy: 0.001)         // cut clamp
    }

    func testTrackGain() {
        var t = Track(relativePath: "a.mp3")
        XCTAssertEqual(TrackGain.linear(for: t, soundCheck: true), 1)
        t.volumeAdjustment = -50
        XCTAssertEqual(TrackGain.linear(for: t, soundCheck: false), 0.5, accuracy: 0.001)
        t.volumeAdjustment = -100
        XCTAssertEqual(TrackGain.linear(for: t, soundCheck: false), 0)
        t.volumeAdjustment = 100
        XCTAssertEqual(TrackGain.db(for: t, soundCheck: false), 12, accuracy: 0.001)
        t.volumeAdjustment = 0; t.loudness = -26; t.peak = -20
        XCTAssertEqual(TrackGain.db(for: t, soundCheck: true), 10, accuracy: 0.001)
        XCTAssertEqual(TrackGain.db(for: t, soundCheck: false), 0)
    }

    func testRangeAndTime() {
        XCTAssertEqual(PlaybackOptions.range(start: 5, stop: 20, duration: 60).start, 5)
        XCTAssertEqual(PlaybackOptions.range(start: 5, stop: 20, duration: 60).stop, 20)
        XCTAssertNil(PlaybackOptions.range(start: nil, stop: 70, duration: 60).stop)
        XCTAssertEqual(PlaybackOptions.range(start: 59.5, stop: nil, duration: 60).start, 0)
        XCTAssertEqual(PlaybackOptions.range(start: 30, stop: 20, duration: 60).start, 0)
        XCTAssertEqual(PlaybackOptions.parseTime("1:23.5"), 83.5)
        XCTAssertEqual(PlaybackOptions.parseTime("90"), 90)
        XCTAssertNil(PlaybackOptions.parseTime(""))
        XCTAssertNil(PlaybackOptions.parseTime("a:b"))
        XCTAssertEqual(PlaybackOptions.formatTime(83.5), "1:23.5")
        XCTAssertEqual(PlaybackOptions.formatTime(65), "1:05")
        XCTAssertEqual(PlaybackOptions.formatTime(nil), "")
    }

    func testPresets() {
        XCTAssertEqual(Equalizer.presets.count, 22)
        XCTAssertEqual(Equalizer.presetNames.first, "Acoustic")
        XCTAssertEqual(Set(Equalizer.presetNames).count, 22)
        for p in Equalizer.presets {
            XCTAssertEqual(p.gains.count, 10, p.name)
            XCTAssertTrue(p.gains.allSatisfy { abs($0) <= Equalizer.range }, p.name)
        }
        XCTAssertEqual(Equalizer.preset(named: "flat")?.gains, Array(repeating: 0, count: 10))
        XCTAssertEqual(Equalizer.matchingPreset(Equalizer.preset(named: "Rock")!.gains)?.name, "Rock")
        XCTAssertEqual(Equalizer.normalized([20, -20]).prefix(2), [12, -12])
        XCTAssertEqual(Equalizer.normalized([1]).count, 10)
    }

    func testEffectiveGains() {
        let global = Array(repeating: 1.0, count: 10)
        XCTAssertNil(Equalizer.effectiveGains(enabled: false, songPreset: "Rock", global: global))
        XCTAssertEqual(Equalizer.effectiveGains(enabled: true, songPreset: "Rock", global: global), Equalizer.preset(named: "Rock")!.gains)
        XCTAssertEqual(Equalizer.effectiveGains(enabled: true, songPreset: "", global: global), global)
        XCTAssertEqual(Equalizer.effectiveGains(enabled: true, songPreset: "Nope", global: global), global)
    }

    func testDatabaseOptions() throws {
        let db = try LibraryDatabase()
        var t = Track(relativePath: "x/y.mp3")
        t.volumeAdjustment = 25; t.startTime = 3.5; t.stopTime = 40; t.skipWhenShuffling = true
        t.rememberPosition = true; t.eqPreset = "Jazz"
        let saved = try db.insert(t)
        try db.setLoudness(id: saved.id!, lufs: -14.2, peak: -0.5)
        let r = try db.track(id: saved.id!)!
        XCTAssertEqual(r.volumeAdjustment, 25); XCTAssertEqual(r.startTime, 3.5); XCTAssertEqual(r.stopTime, 40)
        XCTAssertTrue(r.skipWhenShuffling); XCTAssertTrue(r.rememberPosition); XCTAssertEqual(r.eqPreset, "Jazz")
        XCTAssertEqual(r.loudness, -14.2); XCTAssertEqual(r.peak, -0.5)
        XCTAssertTrue(r.remembersPosition)
        let fresh = try db.insert(Track(relativePath: "z.mp3"))
        XCTAssertNil(try db.track(id: fresh.id!)!.loudness)
    }

    func testEditOptions() throws {
        var e = TrackEdit()
        XCTAssertTrue(e.isEmpty)
        e.stopTime = .some(nil)
        XCTAssertFalse(e.isEmpty); XCTAssertFalse(e.touchesFile)
        var t = Track(relativePath: "a.mp3"); t.stopTime = 30
        e.volumeAdjustment = 500; e.eqPreset = "Pop"
        let r = e.applied(to: t)
        XCTAssertNil(r.stopTime); XCTAssertEqual(r.volumeAdjustment, 100); XCTAssertEqual(r.eqPreset, "Pop")
    }

    func testAnalyzeGeneratedTones() throws {
        guard let ffmpeg = ExternalTools.ffmpeg else { throw XCTSkip("no ffmpeg") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glir-ld-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var gains: [Double] = []
        for vol in ["-12dB", "6dB"] {
            let f = dir.appendingPathComponent("t\(vol).wav")
            _ = try ExternalTools.run(ffmpeg, ["-nostdin", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "sine=f=440:d=4", "-af", "volume=\(vol)", f.path])
            let l = try XCTUnwrap(LoudnessAnalyzer.analyze(f))
            gains.append(LoudnessAnalyzer.gainDB(lufs: l.lufs, peakDB: l.peakDB))
        }
        XCTAssertGreaterThan(gains[0], gains[1] + 8)   // the quiet tone gets a much larger gain than the loud one
    }
}
