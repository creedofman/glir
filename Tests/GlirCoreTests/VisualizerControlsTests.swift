import XCTest
@testable import GlirCore

final class VisualizerControlsTests: XCTestCase {
    func testKindFallsBackToDefault() {
        XCTAssertEqual(VisualizerKind.from(nil), .particles)
        XCTAssertEqual(VisualizerKind.from("no-such-visualizer"), .particles)
        for k in VisualizerKind.allCases { XCTAssertEqual(VisualizerKind.from(k.rawValue), k) }
    }

    func testOwnKeysDoNotClashWithSharedKeys() {
        let shared = Set(VisualizerKeys.shared.flatMap(\.chars))
        XCTAssertEqual(shared.count, VisualizerKeys.shared.flatMap(\.chars).count, "a shared key is listed twice")
        for k in VisualizerKind.allCases {
            let own = VisualizerKeys.own(k).flatMap(\.chars)
            XCTAssertEqual(Set(own).count, own.count, "\(k) lists a key twice")
            XCTAssertTrue(shared.isDisjoint(with: own), "\(k) reuses a shared key: \(shared.intersection(own))")
        }
    }

    func testVolumeSteps() {
        XCTAssertEqual(VisualizerKeys.volume(0.5, up: true), 0.6, accuracy: 1e-6)
        XCTAssertEqual(VisualizerKeys.volume(0.53, up: false), 0.4, accuracy: 1e-6)
        XCTAssertEqual(VisualizerKeys.volume(1, up: true), 1)
        XCTAssertEqual(VisualizerKeys.volume(0.04, up: false), 0)
    }

    func testInfoCardFadesInHoldsAndFadesOut() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        var c = VisualizerInfoCard()
        XCTAssertEqual(c.alpha(at: t0), 0)
        c.show(at: t0)
        XCTAssertEqual(c.alpha(at: t0), 0)
        XCTAssertEqual(c.alpha(at: t0 + VisualizerInfoCard.fadeIn / 2), 0.5, accuracy: 1e-9)
        XCTAssertEqual(c.alpha(at: t0 + 3), 1)
        let end = VisualizerInfoCard.fadeIn + VisualizerInfoCard.hold
        XCTAssertEqual(c.alpha(at: t0 + end + VisualizerInfoCard.fadeOut / 2), 0.5, accuracy: 1e-9)
        XCTAssertEqual(c.alpha(at: t0 + end + VisualizerInfoCard.fadeOut + 1), 0)
        c.hide()
        XCTAssertEqual(c.alpha(at: t0 + 3), 0)
    }

    func testShowingAgainKeepsTheCardUpWithoutFlicker() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        var c = VisualizerInfoCard()
        c.show(at: t0)
        c.show(at: t0 + 5)          // pressed I near the end of the hold
        XCTAssertEqual(c.alpha(at: t0 + 5), 1, accuracy: 1e-6)
        XCTAssertEqual(c.alpha(at: t0 + 9), 1)
        XCTAssertEqual(c.alpha(at: t0 + 30), 0)
        c.show(at: t0 + 30)         // long gone: fades in again
        XCTAssertEqual(c.alpha(at: t0 + 30), 0)
    }
}

extension VisualizerControlsTests {
    func testShiftDigitsReadAsDigits() {
        XCTAssertEqual(VisualizerKeys.digit(keyCode: 18), "1")
        XCTAssertEqual(VisualizerKeys.digit(keyCode: 29), "0")
        XCTAssertNil(VisualizerKeys.digit(keyCode: 0))   // A
    }
}
