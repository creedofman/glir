import Foundation

/// One of the particle visualizer's modes (M cycles them): how many glowing cores there are and how particles leave them.
public struct ParticleMode: Sendable {
    public let name: String
    /// Number of cores (1…4).
    let cores: Int
    /// Rays per core: particles leave along these directions.
    let rays: Int
    /// How strongly particles swirl around the vertical axis.
    let swirl: Float
    /// Outward speed.
    let speed: Float
    /// Particle size in world units.
    let size: Float
    /// Particle life in seconds.
    let life: Float
    /// Pull back towards the centre (makes ribbons and loops).
    let gravity: Float
    /// How far the cores wander from the centre.
    let orbit: Float
}

/// Colours for cores, particles and the nebula (P cycles them).
public struct ParticlePalette: Sendable {
    public let name: String
    let core: SIMD3<Float>
    let particles: [SIMD3<Float>]
    let nebula: [SIMD3<Float>]

    /// Nebula colour `i` (0…2) for the shader.
    public func nebulaColor(_ i: Int) -> SIMD3<Float> { nebula[((i % nebula.count) + nebula.count) % nebula.count] }
}

/// What the particle visualizer remembers between launches.
public struct ParticleSettings: Codable, Equatable, Sendable {
    public var mode = 0
    public var palette = 0
    /// A different mode for each song.
    public var autoCycle = true
    public var nebula = true
    /// A and S: 1…10, 250 particles per step.
    public var density = 4
    /// + and -: 1…5.
    public var brightness = 3
    public init() {}

    public var clamped: ParticleSettings {
        var s = self
        s.mode = ((mode % ParticleField.modes.count) + ParticleField.modes.count) % ParticleField.modes.count
        s.palette = ((palette % ParticleField.palettes.count) + ParticleField.palettes.count) % ParticleField.palettes.count
        s.density = max(1, min(10, density))
        s.brightness = max(1, min(5, brightness))
        return s
    }
}

/// A small, fast, seedable generator so tests are repeatable.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// One point to draw: position and size, then colour (premultiplied by its fade). Matches the Metal shader's layout.
public struct ParticleVertex: Equatable, Sendable {
    public var positionSize: SIMD4<Float>
    public var color: SIMD4<Float>
}

/// The particle visualizer's simulation: glowing cores that wander with the music, throwing out rays of light particles.
/// Pure Swift (no Metal), so it is testable; the app draws `vertices()` with additive blending.
public final class ParticleField {
    public static let modes: [ParticleMode] = {
        let names = ["Halo", "Twin Stars", "Pinwheel", "Fountain", "Galaxy", "Comets", "Lantern", "Bloom", "Orbits", "Tide",
                     "Spindle", "Corona", "Drift", "Weave", "Starfall", "Vortex", "Chorus", "Ember Field", "Lattice", "Pulse"]
        let coreCounts: [Int] = [1, 2, 3, 4, 2, 3]
        let rayCounts: [Int] = [3, 5, 6, 8, 12, 4, 7]
        let swirls: [Float] = [0, 0.6, 1.4, 0.3, 2.2]
        let gravities: [Float] = [0, 0, 0.6, 0, 1.4, 0.2]
        var out: [ParticleMode] = []
        for (i, name) in names.enumerated() {
            let speed: Float = 0.35 + 0.05 * Float(i % 4)
            let size: Float = 0.025 + 0.006 * Float(i % 3)
            let life: Float = 1.6 + 0.25 * Float(i % 5)
            let orbit: Float = 0.35 + 0.1 * Float(i % 4)
            out.append(ParticleMode(name: name, cores: coreCounts[i % coreCounts.count], rays: rayCounts[i % rayCounts.count],
                                    swirl: swirls[i % swirls.count], speed: speed, size: size, life: life,
                                    gravity: gravities[i % gravities.count], orbit: orbit))
        }
        return out
    }()

    public static let palettes: [ParticlePalette] = [
        ParticlePalette(name: "Electric", core: [0.9, 0.95, 1], particles: [[0.3, 0.6, 1], [0.6, 0.3, 1], [0.2, 1, 0.9]],
                        nebula: [[0.05, 0.1, 0.35], [0.25, 0.05, 0.4], [0.1, 0.4, 0.6]]),
        ParticlePalette(name: "Solar", core: [1, 0.95, 0.8], particles: [[1, 0.5, 0.1], [1, 0.8, 0.2], [1, 0.3, 0.2]],
                        nebula: [[0.35, 0.08, 0.02], [0.5, 0.2, 0.02], [0.6, 0.35, 0.1]]),
        ParticlePalette(name: "Aurora", core: [0.85, 1, 0.9], particles: [[0.2, 1, 0.5], [0.2, 0.7, 1], [0.7, 0.4, 1]],
                        nebula: [[0.02, 0.25, 0.15], [0.05, 0.15, 0.35], [0.25, 0.1, 0.35]]),
        ParticlePalette(name: "Rose", core: [1, 0.9, 0.95], particles: [[1, 0.4, 0.7], [1, 0.6, 0.5], [0.8, 0.4, 1]],
                        nebula: [[0.35, 0.05, 0.2], [0.4, 0.15, 0.1], [0.25, 0.05, 0.4]]),
        ParticlePalette(name: "Ocean", core: [0.85, 0.95, 1], particles: [[0.1, 0.6, 0.9], [0.1, 0.9, 0.8], [0.4, 0.8, 1]],
                        nebula: [[0.0, 0.12, 0.3], [0.0, 0.3, 0.35], [0.1, 0.2, 0.5]]),
        ParticlePalette(name: "Forest", core: [0.95, 1, 0.85], particles: [[0.4, 0.9, 0.3], [0.8, 0.9, 0.2], [0.2, 0.7, 0.5]],
                        nebula: [[0.05, 0.2, 0.05], [0.2, 0.25, 0.02], [0.02, 0.2, 0.18]]),
        ParticlePalette(name: "Mono", core: [1, 1, 1], particles: [[0.9, 0.9, 0.95], [0.6, 0.65, 0.75], [1, 1, 1]],
                        nebula: [[0.12, 0.12, 0.15], [0.2, 0.2, 0.25], [0.3, 0.3, 0.35]]),
        ParticlePalette(name: "Candy", core: [1, 0.95, 1], particles: [[1, 0.4, 0.9], [0.4, 0.9, 1], [1, 0.95, 0.3]],
                        nebula: [[0.3, 0.05, 0.3], [0.05, 0.25, 0.4], [0.4, 0.35, 0.05]]),
    ]

    public static let particlesPerLevel = 250

    public struct Particle {
        var p: SIMD3<Float>
        var v: SIMD3<Float>
        var age: Float
        var life: Float
        var color: SIMD3<Float>
        var size: Float
    }

    public var settings: ParticleSettings { didSet { settings = settings.clamped } }
    public private(set) var particles: [Particle] = []
    public private(set) var cores: [SIMD3<Float>] = []
    public private(set) var coreGlow: [Float] = []
    /// F: stop the particles where they are while the camera moves slowly round them.
    public var frozen = false
    /// L: stop the camera moving.
    public var cameraLocked = false
    public private(set) var cameraAngle: Float = 0
    /// 0…1, how loud the mids are (drives the nebula).
    public private(set) var nebulaLevel: Float = 0
    public private(set) var time: Float = 0
    private var simTime: Float = 0
    private var spawnDebt: Float = 0
    private var bassSmooth: Float = 0
    private var rng: SplitMix64

    public init(settings: ParticleSettings = ParticleSettings(), seed: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)) {
        self.settings = settings.clamped
        rng = SplitMix64(seed: seed)
    }

    public var mode: ParticleMode { Self.modes[settings.mode] }
    public var palette: ParticlePalette { Self.palettes[settings.palette] }
    public var maxParticles: Int { settings.density * Self.particlesPerLevel }

    private func rand(_ lo: Float, _ hi: Float) -> Float { Float.random(in: lo...hi, using: &rng) }

    /// Advance by `dt` seconds. `bands` are spectrum levels (0…1, low to high), `level` the overall loudness (0…1).
    public func step(bands: [Float], level: Float, dt: Float) {
        time += dt
        if !cameraLocked { cameraAngle += dt * (frozen ? 0.25 : 0.04) }
        guard !frozen else { return }
        simTime += dt

        func avg(_ r: Range<Int>) -> Float {
            let r = r.clamped(to: 0..<bands.count)
            return r.isEmpty ? 0 : bands[r].reduce(0, +) / Float(r.count)
        }
        let n = bands.count
        let bass = avg(0..<max(1, n / 6)), mids = avg(n / 6..<n / 2), treble = avg(n / 2..<n)
        bassSmooth = max(bass, bassSmooth * 0.9)
        nebulaLevel = nebulaLevel * 0.95 + mids * 0.05

        let m = mode
        cores = (0..<m.cores).map { k -> SIMD3<Float> in
            let phase: Float = Float(k) / Float(m.cores) * 2 * .pi
            let kf = Float(k)
            let x: Float = m.orbit * sin(simTime * 0.31 * (1 + 0.1 * kf) + phase)
            let y: Float = 0.6 * m.orbit * sin(simTime * 0.23 + phase * 1.3)
            let z: Float = m.orbit * cos(simTime * 0.27 + phase)
            return SIMD3(x, y, z)
        }
        coreGlow = (0..<m.cores).map { _ in 0.6 + 1.6 * bassSmooth }

        // Spawn: louder music, more particles, up to the A/S limit.
        let loud: Float = 0.15 + 1.6 * min(1, level)
        let rate: Float = Float(maxParticles) / m.life * loud
        spawnDebt = min(spawnDebt + rate * dt, Float(maxParticles))
        while spawnDebt >= 1 {
            spawnDebt -= 1
            guard particles.count < maxParticles, !cores.isEmpty else { spawnDebt = 0; break }
            spawn(bass: bassSmooth, treble: treble)
        }

        // Move.
        let damping = 1 - 0.35 * dt
        var i = 0
        while i < particles.count {
            particles[i].age += dt
            if particles[i].age >= particles[i].life {
                particles.swapAt(i, particles.count - 1)
                particles.removeLast()
                continue
            }
            let p = particles[i].p
            let swirl = SIMD3<Float>(-p.z, 0, p.x) * m.swirl
            particles[i].v += (swirl - p * m.gravity) * dt
            particles[i].v *= damping
            particles[i].p += particles[i].v * dt
            i += 1
        }
    }

    private func spawn(bass: Float, treble: Float) {
        let m = mode
        let k = Int.random(in: 0..<cores.count, using: &rng)
        let ray = Int.random(in: 0..<m.rays, using: &rng)
        let jitter1 = rand(-0.08, 0.08), jitter2 = rand(-0.08, 0.08)
        let theta: Float = Float(ray) / Float(m.rays) * 2 * .pi + simTime * 0.2 + Float(k) * 0.7 + jitter1
        let phi: Float = sin(simTime * 0.13 + Float(k)) * 0.8 + jitter2
        let dir = SIMD3<Float>(cos(theta) * cos(phi), sin(phi), sin(theta) * cos(phi))
        let speed: Float = m.speed * (0.6 + 0.9 * bass) * rand(0.8, 1.2)
        let colors = palette.particles
        let shade: Float = 0.7 + 0.6 * min(1, treble * 2)
        let c = colors[ray % colors.count] * shade
        particles.append(Particle(p: cores[k] + dir * 0.03, v: dir * speed, age: 0, life: m.life * rand(0.7, 1.3),
                                  color: c, size: m.size * rand(0.7, 1.3)))
    }

    /// Points to draw: particles (faded in and out over their life), then the cores as large glows.
    public func vertices() -> [ParticleVertex] {
        var out: [ParticleVertex] = []
        out.reserveCapacity(particles.count + cores.count)
        for q in particles {
            let a: Float = min(1, q.age * 5) * (1 - q.age / q.life)
            out.append(ParticleVertex(positionSize: SIMD4(q.p, q.size), color: SIMD4(q.color * a, 1)))
        }
        for (k, c) in cores.enumerated() {
            let g = coreGlow.indices.contains(k) ? coreGlow[k] : 1
            let glow: Float = min(1.2, 0.5 + 0.4 * g)
            out.append(ParticleVertex(positionSize: SIMD4(c, 0.12 * g), color: SIMD4(palette.core * glow, 1)))
        }
        return out
    }

    /// + and -: overall brightness multiplier for the shader.
    public var brightnessScale: Float {
        let scales: [Float] = [0.45, 0.7, 1, 1.35, 1.8]
        return scales[settings.brightness - 1]
    }

    /// Column-major 4×4 view-projection matrix for a camera circling the centre at `cameraAngle`.
    public func viewProjection(aspect: Float) -> [Float] {
        let ex: Float = 3.2 * sin(cameraAngle), ey: Float = 0.6 + 0.3 * sin(cameraAngle * 0.7), ez: Float = 3.2 * cos(cameraAngle)
        let eye = SIMD3<Float>(ex, ey, ez)
        return Self.multiply(Self.perspective(fovY: .pi / 3, aspect: max(0.1, aspect), near: 0.1, far: 20),
                             Self.lookAt(eye: eye, target: .zero, up: [0, 1, 0]))
    }

    static func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> [Float] {
        let f = 1 / tan(fovY / 2)
        return [f / aspect, 0, 0, 0,
                0, f, 0, 0,
                0, 0, far / (near - far), -1,
                0, 0, far * near / (near - far), 0]
    }

    static func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) -> [Float] {
        func normalize(_ v: SIMD3<Float>) -> SIMD3<Float> { v / max(1e-6, (v * v).sum().squareRoot()) }
        func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        }
        func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { (a * b).sum() }
        let z = normalize(eye - target), x = normalize(cross(up, z)), y = cross(z, x)
        return [x.x, y.x, z.x, 0,
                x.y, y.y, z.y, 0,
                x.z, y.z, z.z, 0,
                -dot(x, eye), -dot(y, eye), -dot(z, eye), 1]
    }

    static func multiply(_ a: [Float], _ b: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: 16)
        for c in 0..<4 {
            for r in 0..<4 {
                var s: Float = 0
                for k in 0..<4 { s += a[k * 4 + r] * b[c * 4 + k] }
                out[c * 4 + r] = s
            }
        }
        return out
    }

    /// Applies a column-major matrix to a point (for tests): returns clip coordinates.
    static func transform(_ m: [Float], _ p: SIMD3<Float>) -> SIMD4<Float> {
        let v: [Float] = [p.x, p.y, p.z, 1]
        var out = SIMD4<Float>(repeating: 0)
        for r in 0..<4 { out[r] = (0..<4).reduce(0) { $0 + m[$1 * 4 + r] * v[$1] } }
        return out
    }
}
