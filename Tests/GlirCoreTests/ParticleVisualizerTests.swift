import XCTest
@testable import GlirCore

final class ParticleVisualizerTests: XCTestCase {
    let loud: [Float] = (0..<32).map { $0 < 6 ? 0.9 : 0.5 }
    let quiet: [Float] = [Float](repeating: 0, count: 32)

    func run(_ f: ParticleField, seconds: Float, bands: [Float], level: Float) {
        for _ in 0..<Int(seconds * 60) { f.step(bands: bands, level: level, dt: 1 / 60) }
    }

    func testTwentyModesAndSeveralPalettes() {
        XCTAssertEqual(ParticleField.modes.count, 20)
        XCTAssertEqual(Set(ParticleField.modes.map(\.name)).count, 20)
        XCTAssertGreaterThanOrEqual(ParticleField.palettes.count, 6)
        for m in ParticleField.modes { XCTAssertTrue((1...4).contains(m.cores)); XCTAssertGreaterThan(m.life, 0) }
    }

    func testSettingsClampAndWrap() {
        var s = ParticleSettings()
        s.mode = -1; s.palette = ParticleField.palettes.count; s.density = 99; s.brightness = 0
        let c = s.clamped
        XCTAssertEqual(c.mode, ParticleField.modes.count - 1)
        XCTAssertEqual(c.palette, 0)
        XCTAssertEqual(c.density, 10)
        XCTAssertEqual(c.brightness, 1)
        let f = ParticleField(settings: ParticleSettings(), seed: 1)
        f.settings.density = 0
        XCTAssertEqual(f.settings.density, 1)
    }

    func testParticlesNeverExceedTheLimit() {
        var s = ParticleSettings(); s.density = 2
        let f = ParticleField(settings: s, seed: 7)
        run(f, seconds: 6, bands: loud, level: 1)
        XCTAssertGreaterThan(f.particles.count, f.maxParticles / 2)
        XCTAssertLessThanOrEqual(f.particles.count, f.maxParticles)
        XCTAssertEqual(f.vertices().count, f.particles.count + f.cores.count)
    }

    func testLouderMusicMakesMoreParticles() {
        let a = ParticleField(seed: 3), b = ParticleField(seed: 3)
        run(a, seconds: 1, bands: loud, level: 1)
        run(b, seconds: 1, bands: quiet, level: 0)
        XCTAssertGreaterThan(a.particles.count, b.particles.count * 3)
    }

    func testParticlesDieAfterTheirLife() {
        let f = ParticleField(seed: 5)
        run(f, seconds: 2, bands: loud, level: 1)
        XCTAssertGreaterThan(f.particles.count, 0)
        var s = f.settings; s.density = 1; f.settings = s
        // Silence still spawns a trickle, but everything older than the longest life must be gone.
        run(f, seconds: 6, bands: quiet, level: 0)
        XCTAssertTrue(f.particles.allSatisfy { $0.age < $0.life })
        XCTAssertLessThanOrEqual(f.particles.count, f.maxParticles)
    }

    func testFreezeStopsParticlesButTheCameraMoves() {
        let f = ParticleField(seed: 9)
        run(f, seconds: 1, bands: loud, level: 1)
        f.frozen = true
        let before = f.particles.map(\.p), angle = f.cameraAngle
        run(f, seconds: 1, bands: loud, level: 1)
        XCTAssertEqual(f.particles.map(\.p), before)
        XCTAssertGreaterThan(f.cameraAngle, angle + 0.2)
        f.cameraLocked = true
        let locked = f.cameraAngle
        run(f, seconds: 1, bands: loud, level: 1)
        XCTAssertEqual(f.cameraAngle, locked)
    }

    func testBrightnessSteps() {
        var s = ParticleSettings()
        var last: Float = 0
        for b in 1...5 {
            s.brightness = b
            let v = ParticleField(settings: s, seed: 1).brightnessScale
            XCTAssertGreaterThan(v, last)
            last = v
        }
    }

    func testCameraLooksAtTheCentre() {
        let f = ParticleField(seed: 1)
        let m = f.viewProjection(aspect: 16 / 9)
        let c = ParticleField.transform(m, .zero)
        XCTAssertEqual(c.x / c.w, 0, accuracy: 1e-4)
        XCTAssertEqual(c.y / c.w, 0, accuracy: 1e-4)
        XCTAssertGreaterThan(c.w, 0)   // in front of the camera
        let z = c.z / c.w
        XCTAssertTrue((0...1).contains(z), "depth \(z) outside Metal's 0…1")
    }

    func testSeededRunsRepeat() {
        let a = ParticleField(seed: 42), b = ParticleField(seed: 42)
        run(a, seconds: 1, bands: loud, level: 0.8)
        run(b, seconds: 1, bands: loud, level: 0.8)
        XCTAssertEqual(a.vertices(), b.vertices())
    }
}
