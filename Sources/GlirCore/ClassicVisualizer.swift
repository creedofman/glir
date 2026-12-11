import Foundation

/// One look of the classic visualizer: what is drawn (form), how the previous frames move (effect) and the colours.
public struct ClassicConfig: Codable, Equatable, Sendable {
    public var form: Int
    public var effect: Int
    public var colors: Int
    public init(form: Int, effect: Int, colors: Int) { self.form = form; self.effect = effect; self.colors = colors }

    public static let `default` = ClassicConfig(form: 0, effect: 0, colors: 0)

    /// Keeps every index in range (saved configs from a build with more choices still load).
    public var clamped: ClassicConfig {
        func wrap(_ v: Int, _ n: Int) -> Int { ((v % n) + n) % n }
        return ClassicConfig(form: wrap(form, ClassicEngine.forms.count), effect: wrap(effect, ClassicEngine.effects.count),
                             colors: wrap(colors, ClassicEngine.colorSchemes.count))
    }

    /// "Form 2 of 12: Ring · Effect 5 of 12: Swirl · Colors 2 of 12: Fire"
    public var summary: String {
        let c = clamped
        return "Form \(c.form + 1) of \(ClassicEngine.forms.count): \(ClassicEngine.forms[c.form])"
            + " · Effect \(c.effect + 1) of \(ClassicEngine.effects.count): \(ClassicEngine.effects[c.effect].name)"
            + " · Colors \(c.colors + 1) of \(ClassicEngine.colorSchemes.count): \(ClassicEngine.colorSchemes[c.colors].name)"
    }

    /// A random config that differs from `self` in at least one part.
    public func randomNeighbour<G: RandomNumberGenerator>(using g: inout G) -> ClassicConfig {
        var c = self
        while c == self {
            c = ClassicConfig(form: Int.random(in: 0..<ClassicEngine.forms.count, using: &g),
                              effect: Int.random(in: 0..<ClassicEngine.effects.count, using: &g),
                              colors: Int.random(in: 0..<ClassicEngine.colorSchemes.count, using: &g))
        }
        return c
    }
}

/// M cycles these, like the classic iTunes visualizer.
public enum ClassicMode: Int, CaseIterable, Sendable {
    /// A new random look every so often.
    case random
    /// A slideshow of the looks saved with Shift-0 to Shift-9 (random when none are saved).
    case user
    /// Keep the current look until you change it.
    case freeze

    public var title: String {
        switch self {
        case .random: return "Random"
        case .user: return "Saved Configurations"
        case .freeze: return "Freeze"
        }
    }
    public var next: ClassicMode { ClassicMode(rawValue: (rawValue + 1) % ClassicMode.allCases.count)! }
    /// How long one look stays up in the random and slideshow modes.
    public static let interval: TimeInterval = 20
}

/// The ten number-key slots. Stored as JSON so it fits in user defaults.
public struct ClassicSlots: Equatable, Sendable {
    public private(set) var configs: [ClassicConfig?] = Array(repeating: nil, count: 10)
    public init() {}

    public subscript(i: Int) -> ClassicConfig? {
        get { configs.indices.contains(i) ? configs[i] : nil }
        set { if configs.indices.contains(i) { configs[i] = newValue?.clamped } }
    }
    public var saved: [ClassicConfig] { configs.compactMap { $0 } }
    public mutating func clear() { configs = Array(repeating: nil, count: 10) }

    public var encoded: String {
        let data = (try? JSONEncoder().encode(configs)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
    public init(encoded: String?) {
        guard let s = encoded, let list = try? JSONDecoder().decode([ClassicConfig?].self, from: Data(s.utf8)) else { return }
        for (i, c) in list.prefix(10).enumerated() { configs[i] = c?.clamped }
    }
}

/// The classic visualizer: a feedback image. Each frame the previous image is moved by the effect and darkened,
/// then the form is drawn on top from the waveform and spectrum. Pure Swift so it is testable.
public final class ClassicEngine {
    public struct Effect: Sendable {
        public let name: String
        /// Darkening per frame, out of 256.
        let keep: UInt32
        /// Where a destination point (centred, -1…1 with aspect) takes its colour from in the previous frame.
        let source: @Sendable (_ x: Double, _ y: Double, _ aspect: Double) -> (Double, Double)
    }

    public struct ColorScheme: Sendable {
        public let name: String
        /// Colour stops; the colour at a point slides along them with time and the position along the form.
        let stops: [(Double, Double, Double)]
        /// How fast the colours drift (stops per second).
        let speed: Double
    }

    public static let forms = ["Scope", "Ring", "Mirror", "Spectrum Bars", "Spokes", "Spiral", "Lissajous",
                               "Sparks", "Cross", "Rotor", "Rings", "Twin Rings"]

    public static let effects: [Effect] = [
        Effect(name: "Zoom In", keep: 236) { x, y, _ in (x * 0.96, y * 0.96) },
        Effect(name: "Zoom Out", keep: 236) { x, y, _ in (x * 1.04, y * 1.04) },
        Effect(name: "Turn Left", keep: 238) { x, y, _ in ClassicEngine.rotate(x, y, 0.03, scale: 0.985) },
        Effect(name: "Turn Right", keep: 238) { x, y, _ in ClassicEngine.rotate(x, y, -0.03, scale: 0.985) },
        Effect(name: "Swirl", keep: 240) { x, y, _ in
            let r = (x * x + y * y).squareRoot(); return ClassicEngine.rotate(x, y, 0.08 * (1 - min(1, r)), scale: 0.99)
        },
        Effect(name: "Tunnel", keep: 234) { x, y, _ in
            let r = (x * x + y * y).squareRoot(); let f = 0.92 + 0.06 * min(1, r); return (x * f, y * f)
        },
        Effect(name: "Ripple", keep: 236) { x, y, _ in
            let r = (x * x + y * y).squareRoot(); let f = 0.97 + 0.02 * sin(r * 18); return (x * f, y * f)
        },
        Effect(name: "Rise", keep: 232) { x, y, _ in (x * 0.995, y - 0.025) },
        Effect(name: "Kaleidoscope", keep: 236) { x, y, _ in (abs(x) * 0.97, abs(y) * 0.97) },
        Effect(name: "Spiral Out", keep: 238) { x, y, _ in ClassicEngine.rotate(x, y, 0.05, scale: 1.03) },
        Effect(name: "Wave", keep: 236) { x, y, _ in (x * 0.98 + 0.012 * sin(y * 9), y * 0.98 + 0.012 * sin(x * 9)) },
        Effect(name: "Spread", keep: 234) { x, y, aspect in (x * 0.95, y * (abs(y) < 0.02 ? 1 : 1.03)) },
    ]

    public static let colorSchemes: [ColorScheme] = [
        ColorScheme(name: "Spectrum", stops: [(1, 0.2, 0.2), (1, 0.8, 0.1), (0.2, 1, 0.3), (0.1, 0.6, 1), (0.7, 0.2, 1)], speed: 0.25),
        ColorScheme(name: "Fire", stops: [(1, 0.15, 0), (1, 0.55, 0.05), (1, 0.9, 0.3)], speed: 0.4),
        ColorScheme(name: "Ice", stops: [(0.3, 0.6, 1), (0.7, 0.95, 1), (0.2, 0.3, 0.9)], speed: 0.3),
        ColorScheme(name: "Neon", stops: [(1, 0.1, 0.8), (0.1, 1, 0.9), (0.9, 1, 0.1)], speed: 0.6),
        ColorScheme(name: "Sunset", stops: [(1, 0.4, 0.2), (0.9, 0.2, 0.5), (0.4, 0.2, 0.8)], speed: 0.2),
        ColorScheme(name: "Forest", stops: [(0.2, 0.8, 0.3), (0.7, 0.9, 0.2), (0.1, 0.5, 0.4)], speed: 0.2),
        ColorScheme(name: "Ocean", stops: [(0, 0.4, 0.8), (0, 0.8, 0.8), (0.3, 0.9, 0.7)], speed: 0.25),
        ColorScheme(name: "Ember", stops: [(0.8, 0.1, 0.05), (1, 0.35, 0.1), (0.4, 0.05, 0.05)], speed: 0.15),
        ColorScheme(name: "Silver", stops: [(0.9, 0.9, 0.95), (0.5, 0.55, 0.65)], speed: 0.2),
        ColorScheme(name: "Candy", stops: [(1, 0.5, 0.7), (0.6, 0.8, 1), (1, 0.95, 0.5)], speed: 0.5),
        ColorScheme(name: "Aurora", stops: [(0.1, 1, 0.5), (0.2, 0.5, 1), (0.8, 0.3, 1)], speed: 0.35),
        ColorScheme(name: "Gold", stops: [(1, 0.8, 0.2), (0.8, 0.5, 0.1), (1, 0.95, 0.6)], speed: 0.3),
    ]

    static func rotate(_ x: Double, _ y: Double, _ a: Double, scale: Double) -> (Double, Double) {
        let c = cos(a) * scale, s = sin(a) * scale
        return (x * c - y * s, x * s + y * c)
    }

    public let width: Int
    public let height: Int
    /// RGBX bytes, one UInt32 per pixel (red in the low byte on little-endian Macs).
    public private(set) var pixels: [UInt32]
    private var back: [UInt32]
    public var config = ClassicConfig.default { didSet { config = config.clamped; if config.effect != oldValue.effect { warp = Self.map(effect: config.effect, width: width, height: height) } } }
    public var highContrast = false
    private var warp: [Int32]
    private var time: Double = 0
    private var level: Float = 0

    public init(width: Int, height: Int) {
        self.width = max(8, width); self.height = max(8, height)
        pixels = Array(repeating: 0, count: self.width * self.height)
        back = pixels
        warp = Self.map(effect: 0, width: self.width, height: self.height)
    }

    /// For every destination pixel, the index of the pixel it takes its colour from, or -1 for black.
    static func map(effect: Int, width: Int, height: Int) -> [Int32] {
        let e = effects[effect]
        let aspect = Double(width) / Double(height)
        var out = [Int32](repeating: -1, count: width * height)
        for j in 0..<height {
            let y = (Double(j) + 0.5) / Double(height) * 2 - 1
            for i in 0..<width {
                let x = ((Double(i) + 0.5) / Double(width) * 2 - 1) * aspect
                let (sx, sy) = e.source(x, y, aspect)
                let si = Int(((sx / aspect + 1) / 2 * Double(width)).rounded(.down))
                let sj = Int(((sy + 1) / 2 * Double(height)).rounded(.down))
                if si >= 0, si < width, sj >= 0, sj < height { out[j * width + i] = Int32(sj * width + si) }
            }
        }
        return out
    }

    /// Advance one frame. `samples` is the latest waveform (any length), `bands` spectrum levels in 0…1.
    public func step(samples: [Float], bands: [Float], dt: Double) {
        time += dt
        let keep = Self.effects[config.effect].keep
        // Move and darken the previous frame.
        swap(&pixels, &back)
        pixels.withUnsafeMutableBufferPointer { dst in
            back.withUnsafeBufferPointer { src in
                warp.withUnsafeBufferPointer { w in
                    for k in 0..<dst.count {
                        let s = w[k]
                        guard s >= 0 else { dst[k] = 0; continue }
                        let p = src[Int(s)]
                        let rb = (((p & 0x00FF00FF) &* keep) >> 8) & 0x00FF00FF
                        let g = ((((p >> 8) & 0x000000FF) &* keep) >> 8) & 0x000000FF
                        dst[k] = rb | g << 8
                    }
                }
            }
        }
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        level = max(peak, level * 0.9)
        // When playback has been paused or stopped for a moment, stop drawing so the image fades to black.
        if level > 0.001 { drawForm(samples: samples, bands: bands) }
    }

    // MARK: Drawing

    /// Colour along the form (`along` 0…1) for the current scheme and time; `bright` 0…1 scales it.
    func color(along: Double, bright: Double) -> UInt32 {
        let s = Self.colorSchemes[config.colors]
        let n = s.stops.count
        var pos = (along * Double(n) + time * s.speed).truncatingRemainder(dividingBy: Double(n))
        if pos < 0 { pos += Double(n) }
        let i = Int(pos) % n, f = pos - Double(Int(pos))
        let a = s.stops[i], b = s.stops[(i + 1) % n]
        var r = a.0 + (b.0 - a.0) * f, g = a.1 + (b.1 - a.1) * f, bl = a.2 + (b.2 - a.2) * f
        if highContrast {
            // Push each colour to full strength and pull the weakest channel down.
            let m = max(r, g, bl)
            if m > 0 { r /= m; g /= m; bl /= m }
            let lo = min(r, g, bl)
            if r == lo { r = 0 } else if g == lo { g = 0 } else { bl = 0 }
        }
        let k = max(0, min(1, bright)) * 255
        return UInt32(r * k) | UInt32(g * k) << 8 | UInt32(bl * k) << 16
    }

    @inline(__always) private func plot(_ x: Int, _ y: Int, _ c: UInt32) {
        guard x >= 0, x < width, y >= 0, y < height else { return }
        let k = y * width + x, p = pixels[k]
        pixels[k] = max(p & 0xFF, c & 0xFF) | max(p & 0xFF00, c & 0xFF00) | max(p & 0xFF0000, c & 0xFF0000)
    }

    private func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ c: UInt32) {
        var x0 = Int(x0.rounded()), y0 = Int(y0.rounded())
        let x1 = Int(x1.rounded()), y1 = Int(y1.rounded())
        let dx = abs(x1 - x0), sx = x0 < x1 ? 1 : -1, dy = -abs(y1 - y0), sy = y0 < y1 ? 1 : -1
        var err = dx + dy, guardSteps = 0
        while guardSteps < 4096 {
            plot(x0, y0, c)
            if x0 == x1 && y0 == y1 { break }
            let e2 = 2 * err
            if e2 >= dy { err += dy; x0 += sx }
            if e2 <= dx { err += dx; y0 += sy }
            guardSteps += 1
        }
    }

    /// Centred coordinates (-1…1, y up, x scaled by aspect) to pixels.
    private func px(_ x: Double, _ y: Double) -> (Double, Double) {
        let aspect = Double(width) / Double(height)
        return ((x / aspect + 1) / 2 * Double(width), (1 - (y + 1) / 2) * Double(height))
    }

    private func polyline(_ pts: [(Double, Double)], bright: Double, closed: Bool = false) {
        guard pts.count > 1 else { return }
        var prev = px(pts[0].0, pts[0].1)
        for i in 1..<pts.count + (closed ? 1 : 0) {
            let p = px(pts[i % pts.count].0, pts[i % pts.count].1)
            line(prev.0, prev.1, p.0, p.1, color(along: Double(i) / Double(pts.count), bright: bright))
            prev = p
        }
    }

    private func drawForm(samples: [Float], bands: [Float]) {
        let w = SpectrumAnalyzer.waveform(samples: samples, count: 128).map { Double(max(-1, min(1, $0 * 1.5))) }
        let b = bands.map(Double.init)
        let n = w.count
        let aspect = Double(width) / Double(height)
        let bright = 0.75 + 0.25 * Double(min(1, level))
        guard n > 1 else { return }
        /// Position along a horizontal or vertical scope: -0.9…0.9.
        func along(_ i: Int) -> Double { Double(i) / Double(n - 1) * 1.8 - 0.9 }
        func scope(_ height: Double) -> [(Double, Double)] {
            var pts: [(Double, Double)] = []
            for i in 0..<n { pts.append((aspect * along(i), w[i] * height)) }
            return pts
        }
        switch config.form {
        case 0: // Scope
            polyline(scope(0.6), bright: bright)
        case 1: // Ring
            polyline((0..<n).map { i -> (Double, Double) in
                let a: Double = Double(i) / Double(n) * 2 * .pi
                let r: Double = 0.45 + 0.25 * w[i]
                return (cos(a) * r, sin(a) * r)
            }, bright: bright, closed: true)
        case 2: // Mirror
            var pts: [(Double, Double)] = []
            for i in 0..<n { pts.append((aspect * along(i), abs(w[i]) * 0.7 + 0.02)) }
            polyline(pts, bright: bright)
            polyline(pts.map { p -> (Double, Double) in (p.0, -p.1) }, bright: bright)
        case 3: // Spectrum bars, from the centre line up and down
            for (i, v) in b.enumerated() {
                let x: Double = aspect * (Double(i) / Double(max(1, b.count - 1)) * 1.8 - 0.9)
                let p0 = px(x, -v * 0.8), p1 = px(x, v * 0.8)
                line(p0.0, p0.1, p1.0, p1.1, color(along: Double(i) / Double(b.count), bright: 0.5 + 0.5 * v))
            }
        case 4: // Spokes
            for (i, v) in b.enumerated() {
                let a: Double = Double(i) / Double(b.count) * 2 * .pi + time * 0.3
                let len: Double = 0.1 + v * 0.85
                let p0 = px(cos(a) * 0.1, sin(a) * 0.1), p1 = px(cos(a) * len, sin(a) * len)
                line(p0.0, p0.1, p1.0, p1.1, color(along: Double(i) / Double(b.count), bright: 0.4 + 0.6 * v))
            }
        case 5: // Spiral
            polyline((0..<n).map { i -> (Double, Double) in
                let t: Double = Double(i) / Double(n)
                let a: Double = t * 6 * .pi + time
                let r: Double = 0.05 + t * 0.8 + 0.08 * w[i]
                return (cos(a) * r, sin(a) * r)
            }, bright: bright)
        case 6: // Lissajous: the waveform against itself a quarter of the way along
            let lag = n / 4
            polyline((0..<(n - lag)).map { i -> (Double, Double) in (w[i] * 0.8, w[i + lag] * 0.8) }, bright: bright)
        case 7: // Sparks
            for i in stride(from: 0, to: n, by: 2) where abs(w[i]) > 0.05 {
                let a: Double = Double(i) / Double(n) * 2 * .pi + time * 0.7
                let r: Double = abs(w[i]) * 0.9
                let p = px(cos(a) * r, sin(a) * r)
                let c = color(along: Double(i) / Double(n), bright: 1)
                for (dx, dy) in [(0, 0), (1, 0), (0, 1), (-1, 0), (0, -1)] { plot(Int(p.0) + dx, Int(p.1) + dy, c) }
            }
        case 8: // Cross: horizontal and vertical scopes
            let horizontal = scope(0.4)
            polyline(horizontal, bright: bright)
            polyline(horizontal.map { p -> (Double, Double) in (p.1, p.0 / aspect) }, bright: bright)
        case 9: // Rotor: a scope that turns
            let a = time * 0.8
            polyline((0..<n).map { i -> (Double, Double) in
                let x = along(i), y = w[i] * 0.4
                return ClassicEngine.rotate(x, y, a, scale: 1)
            }, bright: bright)
        case 10: // Rings: one circle per band group, radius by level
            let groups = 6
            for g in 0..<groups {
                let lo: Int = g * b.count / groups
                let hi: Int = max(lo + 1, (g + 1) * b.count / groups)
                let v: Double = b.isEmpty ? 0 : (b[lo..<min(hi, b.count)].max() ?? 0)
                let r: Double = 0.1 + Double(g) * 0.13 + v * 0.06
                polyline((0..<48).map { i -> (Double, Double) in let a = Double(i) / 48 * 2 * .pi; return (cos(a) * r, sin(a) * r) },
                         bright: 0.3 + 0.7 * v, closed: true)
            }
        default: // Twin Rings
            for side in [-1.0, 1.0] {
                let cx: Double = side * 0.45 * aspect
                polyline((0..<n).map { i -> (Double, Double) in
                    let a: Double = Double(i) / Double(n) * 2 * .pi, r: Double = 0.3 + 0.18 * w[i]
                    return (cx + cos(a) * r, sin(a) * r)
                }, bright: bright, closed: true)
            }
        }
    }
}
