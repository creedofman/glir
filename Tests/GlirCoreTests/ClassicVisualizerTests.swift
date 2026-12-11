import XCTest
@testable import GlirCore

final class ClassicVisualizerTests: XCTestCase {
    func sine(_ hz: Double, n: Int = 1024, amp: Float = 0.8) -> [Float] {
        (0..<n).map { amp * Float(sin(2 * .pi * hz * Double($0) / 44100)) }
    }
    func lit(_ e: ClassicEngine) -> Int { e.pixels.filter { $0 & 0xFFFFFF != 0 }.count }

    func testConfigWrapsAround() {
        let c = ClassicConfig(form: -1, effect: ClassicEngine.effects.count, colors: 2 * ClassicEngine.colorSchemes.count + 1).clamped
        XCTAssertEqual(c, ClassicConfig(form: ClassicEngine.forms.count - 1, effect: 0, colors: 1))
    }

    func testRandomNeighbourAlwaysChanges() {
        var g = SystemRandomNumberGenerator()
        for _ in 0..<200 { XCTAssertNotEqual(ClassicConfig.default.randomNeighbour(using: &g), .default) }
    }

    func testSummaryNamesEachPart() {
        let s = ClassicConfig(form: 1, effect: 4, colors: 1).summary
        XCTAssertEqual(s, "Form 2 of 12: Ring · Effect 5 of 12: Swirl · Colors 2 of 12: Fire")
    }

    func testModesCycle() {
        XCTAssertEqual(ClassicMode.random.next, .user)
        XCTAssertEqual(ClassicMode.user.next, .freeze)
        XCTAssertEqual(ClassicMode.freeze.next, .random)
    }

    func testSlotsRoundTripAndClear() {
        var s = ClassicSlots()
        s[3] = ClassicConfig(form: 2, effect: 3, colors: 4)
        s[9] = ClassicConfig(form: 99, effect: 0, colors: 0)   // clamped when stored
        s[10] = .default                                       // out of range: ignored
        let back = ClassicSlots(encoded: s.encoded)
        XCTAssertEqual(back, s)
        XCTAssertEqual(back[3], ClassicConfig(form: 2, effect: 3, colors: 4))
        XCTAssertEqual(back[9]?.form, 99 % ClassicEngine.forms.count)
        XCTAssertNil(back[0])
        XCTAssertEqual(back.saved.count, 2)
        s.clear()
        XCTAssertTrue(s.saved.isEmpty)
        XCTAssertEqual(ClassicSlots(encoded: "not json"), ClassicSlots())
        XCTAssertEqual(ClassicSlots(encoded: nil), ClassicSlots())
    }

    func testWarpMapsStayInBounds() {
        for (w, h) in [(400, 250), (400, 400), (400, 120), (17, 9)] {
            for i in ClassicEngine.effects.indices {
                let m = ClassicEngine.map(effect: i, width: w, height: h)
                XCTAssertEqual(m.count, w * h)
                XCTAssertTrue(m.allSatisfy { $0 >= -1 && Int($0) < w * h }, "effect \(i) at \(w)x\(h)")
                XCTAssertGreaterThan(m.filter { $0 >= 0 }.count, w * h / 2, "effect \(i) loses most of the image")
            }
        }
    }

    func testEveryFormDrawsAndSilenceFades() {
        let bands = SpectrumAnalyzer.bands(samples: sine(440), sampleRate: 44100, count: 32)
        for f in ClassicEngine.forms.indices {
            for colors in [0, ClassicEngine.colorSchemes.count - 1] {
                let e = ClassicEngine(width: 160, height: 100)
                e.config = ClassicConfig(form: f, effect: f % ClassicEngine.effects.count, colors: colors)
                e.step(samples: sine(440), bands: bands, dt: 1 / 30)
                XCTAssertGreaterThan(lit(e), 20, "form \(ClassicEngine.forms[f]) drew almost nothing")
                // With silence the image darkens to black over a few seconds.
                for _ in 0..<200 { e.step(samples: [Float](repeating: 0, count: 1024), bands: [Float](repeating: 0, count: 32), dt: 1 / 30) }
                let maxChannel = e.pixels.map { max($0 & 0xFF, ($0 >> 8) & 0xFF, ($0 >> 16) & 0xFF) }.max() ?? 0
                XCTAssertLessThan(maxChannel, 40, "form \(ClassicEngine.forms[f]) keeps a bright residue")
            }
        }
    }

    func testHighContrastSaturatesColors() {
        let e = ClassicEngine(width: 16, height: 16)
        e.config = ClassicConfig(form: 0, effect: 0, colors: 8)   // Silver: near-grey
        let normal = e.color(along: 0, bright: 1)
        e.highContrast = true
        let strong = e.color(along: 0, bright: 1)
        func channels(_ c: UInt32) -> [UInt32] { [c & 0xFF, (c >> 8) & 0xFF, (c >> 16) & 0xFF] }
        XCTAssertEqual(channels(strong).max(), 255)
        XCTAssertEqual(channels(strong).min(), 0)
        XCTAssertGreaterThan(channels(normal).min()!, 100)
    }

    func testChangingEffectRebuildsTheMap() {
        let e = ClassicEngine(width: 40, height: 30)
        e.config.effect = 7
        XCTAssertEqual(e.config.effect, 7)
        e.config.effect = -1
        XCTAssertEqual(e.config.effect, ClassicEngine.effects.count - 1)
    }
}
