import AppKit
import GlirCore

extension Prefs {
    /// Classic visualizer state: current look, mode, number-key slots, colours and frame-rate settings.
    static var classicConfig: ClassicConfig {
        get {
            guard let s = UserDefaults.standard.string(forKey: "classicVisualizerConfig"),
                  let c = try? JSONDecoder().decode(ClassicConfig.self, from: Data(s.utf8)) else { return .default }
            return c.clamped
        }
        set { UserDefaults.standard.set(String(decoding: (try? JSONEncoder().encode(newValue)) ?? Data(), as: UTF8.self), forKey: "classicVisualizerConfig") }
    }
    static var classicMode: ClassicMode {
        get { ClassicMode(rawValue: UserDefaults.standard.integer(forKey: "classicVisualizerMode")) ?? .random }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "classicVisualizerMode") }
    }
    static var classicSlots: ClassicSlots {
        get { ClassicSlots(encoded: UserDefaults.standard.string(forKey: "classicVisualizerSlots")) }
        set { UserDefaults.standard.set(newValue.encoded, forKey: "classicVisualizerSlots") }
    }
    static var classicHighContrast: Bool {
        get { UserDefaults.standard.bool(forKey: "classicVisualizerHighContrast") }
        set { UserDefaults.standard.set(newValue, forKey: "classicVisualizerHighContrast") }
    }
    /// Frame rate capped at 30 fps (on by default).
    static var classicCapped: Bool {
        get { UserDefaults.standard.object(forKey: "classicVisualizerCapped") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "classicVisualizerCapped") }
    }
}

/// Shows the classic engine's image scaled to the window, plus the frame rate when asked.
final class ClassicView: NSView {
    var image: CGImage?
    var fpsText: String?
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(bounds)
        if let image {
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: bounds)
        }
        if let fpsText {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                                                    .foregroundColor: NSColor(white: 1, alpha: 0.8)]
            (fpsText as NSString).draw(at: NSPoint(x: 10, y: bounds.maxY - 22), withAttributes: a)
        }
    }
}

/// The classic visualizer: forms, effects and color schemes on a feedback image, with saved configurations.
@MainActor
final class ClassicRenderer: VisualizerRenderer {
    let kind = VisualizerKind.classic
    private let classicView = ClassicView()
    var view: NSView { classicView }
    var showMessage: ((String) -> Void)?

    private var engine: ClassicEngine
    private var mode = Prefs.classicMode
    private var slots = Prefs.classicSlots
    private var capped = Prefs.classicCapped
    private var showFPS = false
    private var lastSwitch = Date()
    private var slideshowIndex = 0
    private var lastFrame: Date?
    private var fps: Double = 0
    private var rng = SystemRandomNumberGenerator()

    var framesPerSecond: Double { capped ? 30 : 60 }

    init() {
        engine = ClassicEngine(width: 400, height: 250)
        engine.config = Prefs.classicConfig
        engine.highContrast = Prefs.classicHighContrast
    }

    /// The engine renders at about 400 pixels across, in the window's shape; the view scales it up.
    private func resizeIfNeeded() {
        let b = classicView.bounds
        guard b.width > 0, b.height > 0 else { return }
        let w = 400, h = max(120, min(400, Int((400 * b.height / b.width).rounded())))
        guard engine.height != h else { return }
        let e = ClassicEngine(width: w, height: h)
        e.config = engine.config
        e.highContrast = engine.highContrast
        engine = e
    }

    func frame(samples: [Float], sampleRate: Double) {
        let now = Date()
        let dt = lastFrame.map { min(0.2, now.timeIntervalSince($0)) } ?? 1 / framesPerSecond
        lastFrame = now
        if dt > 0 { fps = fps == 0 ? 1 / dt : fps * 0.9 + (1 / dt) * 0.1 }
        resizeIfNeeded()
        autoSwitch(now)
        engine.step(samples: samples, bands: SpectrumAnalyzer.bands(samples: samples, sampleRate: sampleRate, count: 32), dt: dt)
        classicView.image = makeImage()
        classicView.fpsText = showFPS ? String(format: "%.0f fps%@", fps, capped ? " (capped)" : "") : nil
        classicView.needsDisplay = true
    }

    private func makeImage() -> CGImage? {
        let data = engine.pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: engine.width, height: engine.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: engine.width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Random and slideshow modes move on to another look every `ClassicMode.interval` seconds.
    private func autoSwitch(_ now: Date) {
        guard mode != .freeze, now.timeIntervalSince(lastSwitch) >= ClassicMode.interval else { return }
        nextAutomaticLook()
    }

    private func nextAutomaticLook() {
        lastSwitch = Date()
        let saved = slots.saved
        if mode == .user, !saved.isEmpty {
            slideshowIndex = (slideshowIndex + 1) % saved.count
            apply(saved[slideshowIndex])
        } else {
            apply(engine.config.randomNeighbour(using: &rng))
        }
    }

    private func apply(_ c: ClassicConfig) {
        engine.config = c
        Prefs.classicConfig = engine.config
    }

    func trackChanged(_ track: Track?) {
        if track != nil, mode != .freeze { nextAutomaticLook() }
    }

    func key(_ chars: String, shift: Bool) -> Bool {
        var c = engine.config
        switch chars {
        case "q", "w":
            c.form += chars == "w" ? 1 : -1; change(c, String(c.clamped.summary.split(separator: "·")[0]))
        case "a", "s":
            c.effect += chars == "s" ? 1 : -1; change(c, String(c.clamped.summary.split(separator: "·")[1]))
        case "z", "x":
            c.colors += chars == "x" ? 1 : -1; change(c, String(c.clamped.summary.split(separator: "·")[2]))
        case "r":
            change(c.randomNeighbour(using: &rng), "Random configuration")
        case "m":
            mode = mode.next
            Prefs.classicMode = mode
            lastSwitch = Date()
            showMessage?("Mode: \(mode.title)" + (mode == .user && slots.saved.isEmpty ? " (none saved yet, so random)" : ""))
        case "0", "1", "2", "3", "4", "5", "6", "7", "8", "9":
            let i = Int(chars)!
            if shift {
                slots[i] = engine.config
                Prefs.classicSlots = slots
                showMessage?("Saved configuration \(i)")
            } else if let saved = slots[i] {
                change(saved, "Configuration \(i)")
            } else {
                showMessage?("Nothing saved in \(i) (save with Shift-\(i))")
            }
        case "d":
            slots.clear()
            Prefs.classicSlots = slots
            engine.highContrast = false
            Prefs.classicHighContrast = false
            change(.default, "Reset to default")
        case "n":
            engine.highContrast.toggle()
            Prefs.classicHighContrast = engine.highContrast
            showMessage?(engine.highContrast ? "High-contrast colors" : "Normal colors")
        case "c":
            showMessage?(engine.config.summary + " · Mode: \(mode.title)")
        case "f":
            showFPS.toggle()
            if !showFPS { classicView.fpsText = nil; classicView.needsDisplay = true }
        case "t":
            capped.toggle()
            Prefs.classicCapped = capped
            showMessage?(capped ? "Frame rate capped at 30 fps" : "Frame rate not capped")
        default:
            return false
        }
        return true
    }

    /// A look chosen by hand: show it and restart the timer so random mode doesn't replace it straight away.
    private func change(_ c: ClassicConfig, _ message: String) {
        apply(c)
        lastSwitch = Date()
        showMessage?(message.trimmingCharacters(in: .whitespaces))
    }
}
