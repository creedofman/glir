import XCTest
@testable import GlirCore

final class VisualizerTests: XCTestCase {
    func sine(_ hz: Double, rate: Double = 44100, n: Int = 1024, amp: Float = 1) -> [Float] {
        (0..<n).map { amp * Float(sin(2 * .pi * hz * Double($0) / rate)) }
    }

    func testSilenceIsZero() {
        XCTAssertEqual(SpectrumAnalyzer.bands(samples: [Float](repeating: 0, count: 1024), sampleRate: 44100, count: 16), [Float](repeating: 0, count: 16))
        XCTAssertEqual(SpectrumAnalyzer.bands(samples: [], sampleRate: 44100, count: 4), [0, 0, 0, 0])
    }

    func testSinePeaksInTheRightBand() {
        let count = 32
        let b = SpectrumAnalyzer.bands(samples: sine(1000), sampleRate: 44100, count: count)
        let peak = b.indices.max { b[$0] < b[$1] }!
        // band edges are log-spaced from 40 Hz to ~16 kHz
        let lo = 40 * pow(16000.0 / 40, Double(peak) / Double(count)), hi = 40 * pow(16000.0 / 40, Double(peak + 1) / Double(count))
        XCTAssertTrue(lo - 100 <= 1000 && 1000 <= hi + 100, "peak band \(peak) covers \(lo)-\(hi)")
        XCTAssertGreaterThan(b[peak], 0.85)
        XCTAssertLessThan(b[(peak + 12) % count], 0.5)
    }

    func testQuieterSignalReadsLower() {
        let loud = SpectrumAnalyzer.bands(samples: sine(440), sampleRate: 44100, count: 24).max()!
        let quiet = SpectrumAnalyzer.bands(samples: sine(440, amp: 0.05), sampleRate: 44100, count: 24).max()!
        XCTAssertGreaterThan(loud, quiet + 0.2)
    }

    func testWaveformKeepsExtremes() {
        let s: [Float] = [0, 0.1, -0.9, 0.2, 0.3, 0.8, 0, 0]
        XCTAssertEqual(SpectrumAnalyzer.waveform(samples: s, count: 2), [-0.9, 0.8])
        XCTAssertEqual(SpectrumAnalyzer.waveform(samples: [], count: 3), [0, 0, 0])
    }

    func testSmootherDecaysAndHoldsPeaks() {
        var sm = SpectrumSmoother(decay: 0.5, peakFall: 0.1)
        sm.update([1, 0])
        XCTAssertEqual(sm.values, [1, 0])
        sm.update([0, 0.4])
        XCTAssertEqual(sm.values, [0.5, 0.4])
        XCTAssertEqual(sm.peaks[0], 0.9, accuracy: 1e-6)
    }

    func testTrackSearch() {
        func t(_ title: String, _ artist: String, enabled: Bool = true) -> Track {
            var x = Track(relativePath: title); x.title = title; x.artist = artist; x.enabled = enabled; return x
        }
        let all = [t("Blue Room", "Ezra Cole Trio"), t("Room Service", "Static"), t("Zebra", "Room Nine"), t("Hidden Room", "A", enabled: false)]
        XCTAssertEqual(TrackSearch.filter(all, query: "room").map(\.title), ["Room Service", "Blue Room", "Zebra"])   // title prefix first, disabled skipped
        XCTAssertEqual(TrackSearch.filter(all, query: "ezra blue").map(\.title), ["Blue Room"])
        XCTAssertEqual(TrackSearch.filter(all, query: "  ").count, 0)
        XCTAssertEqual(TrackSearch.filter(all, query: "room", limit: 1).count, 1)
    }
}
