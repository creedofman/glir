import AppKit
import GlirCore

/// Draws the spectrum and/or waveform of what is being played (Core Graphics).
final class VisualizerView: NSView {
    var style = 0 { didSet { needsDisplay = true } }      // 0 spectrum, 1 waveform, 2 both
    var spectrum = SpectrumSmoother()
    var wave: [Float] = []
    var onKey: ((NSEvent) -> Bool)?
    var onStyle: ((Int) -> Void)?
    var title = "" { didSet { needsDisplay = true } }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { window?.toggleFullScreen(nil) } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        NSGradient(colors: [NSColor(calibratedRed: 0.02, green: 0.03, blue: 0.08, alpha: 1), NSColor(calibratedRed: 0.05, green: 0.08, blue: 0.18, alpha: 1)])?
            .draw(in: bounds, angle: -90)
        let area = bounds.insetBy(dx: bounds.width * 0.04, dy: bounds.height * 0.08)
        if style == 0 || style == 2 { drawSpectrum(ctx, in: area, dim: style == 2) }
        if style == 1 || style == 2 { drawWave(ctx, in: area) }
        if !title.isEmpty {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: max(11, bounds.height * 0.022)), .foregroundColor: NSColor(white: 1, alpha: 0.55)]
            (title as NSString).draw(at: NSPoint(x: bounds.width * 0.04, y: 8), withAttributes: a)
        }
    }

    private func drawSpectrum(_ ctx: CGContext, in r: NSRect, dim: Bool) {
        let n = spectrum.values.count
        guard n > 0 else { return }
        let gap = r.width / CGFloat(n) * 0.22
        let w = (r.width - gap * CGFloat(n - 1)) / CGFloat(n)
        let cs = CGColorSpaceCreateDeviceRGB()
        let colors = [CGColor(red: 0.2, green: 0.55, blue: 1, alpha: dim ? 0.55 : 1), CGColor(red: 0.2, green: 0.95, blue: 0.7, alpha: dim ? 0.55 : 1),
                      CGColor(red: 1, green: 0.85, blue: 0.25, alpha: dim ? 0.55 : 1)] as CFArray
        let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 0.6, 1])!
        for i in 0..<n {
            let x = r.minX + CGFloat(i) * (w + gap)
            let h = max(2, r.height * CGFloat(spectrum.values[i]))
            ctx.saveGState()
            ctx.clip(to: CGRect(x: x, y: r.minY, width: w, height: h))
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: r.maxY), options: [])
            ctx.restoreGState()
            let py = r.minY + r.height * CGFloat(spectrum.peaks[i])
            ctx.setFillColor(CGColor(gray: 1, alpha: dim ? 0.5 : 0.85))
            ctx.fill(CGRect(x: x, y: py + 2, width: w, height: max(2, r.height * 0.008)))
        }
    }

    private func drawWave(_ ctx: CGContext, in r: NSRect) {
        guard wave.count > 1 else { return }
        let path = CGMutablePath()
        for (i, s) in wave.enumerated() {
            let p = CGPoint(x: r.minX + r.width * CGFloat(i) / CGFloat(wave.count - 1), y: r.midY + r.height * 0.45 * CGFloat(max(-1, min(1, s * 1.6))))
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(CGColor(red: 0.4, green: 0.8, blue: 1, alpha: 0.25)); ctx.setLineWidth(max(6, r.height * 0.02))
        ctx.addPath(path); ctx.strokePath()
        ctx.setStrokeColor(CGColor(red: 0.8, green: 0.95, blue: 1, alpha: 1)); ctx.setLineWidth(max(2, r.height * 0.005))
        ctx.addPath(path); ctx.strokePath()
    }
}

/// View ▸ Show Visualizer (⌘T). Feeds from an audio tap on the engine output; full-screen capable.
@MainActor
final class VisualizerWindowController: NSWindowController, NSWindowDelegate {
    private let player: PlayerController
    private let view = VisualizerView()
    private let styleControl = NSSegmentedControl(labels: ["Spectrum", "Waveform", "Both"], trackingMode: .selectOne, target: nil, action: nil)
    private var timer: Timer?
    private var tapping = false
    private let bands = 48

    init(player: PlayerController) {
        self.player = player
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 420),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Visualizer"
        w.appearance = NSAppearance(named: .darkAqua)
        w.collectionBehavior = [.fullScreenPrimary]
        w.minSize = NSSize(width: 360, height: 220)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        w.contentView = view
        view.style = Prefs.visualizerStyle
        styleControl.selectedSegment = Prefs.visualizerStyle
        styleControl.target = self
        styleControl.action = #selector(styleChanged)
        styleControl.controlSize = .small
        styleControl.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(styleControl)
        NSLayoutConstraint.activate([
            styleControl.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            styleControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
        ])
        view.onKey = { [weak self] e in self?.key(e) ?? false }
        w.center()
        w.setFrameAutosaveName("GlirVisualizer")
    }
    required init?(coder: NSCoder) { fatalError() }

    var isShown: Bool { window?.isVisible == true }
    func toggle() { isShown ? window?.close() : show() }

    func show(fullScreen: Bool = false) {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(view)
        startTapping()
        if fullScreen, window?.styleMask.contains(.fullScreen) == false { window?.toggleFullScreen(nil) }
    }

    func setStyle(_ s: Int) { Prefs.visualizerStyle = s; view.style = s; styleControl.selectedSegment = s }
    @objc private func styleChanged() { setStyle(styleControl.selectedSegment) }

    private func key(_ e: NSEvent) -> Bool {
        switch e.charactersIgnoringModifiers ?? "" {
        case "1": setStyle(0)
        case "2": setStyle(1)
        case "3": setStyle(2)
        case "f": window?.toggleFullScreen(nil)
        case " ": player.togglePlayPause()
        case "\u{1b}": if window?.styleMask.contains(.fullScreen) == true { window?.toggleFullScreen(nil) } else { return false }
        default: return false
        }
        return true
    }

    private func startTapping() {
        guard !tapping else { return }
        tapping = true
        player.addTapUser()
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTapping() {
        guard tapping else { return }
        tapping = false
        timer?.invalidate(); timer = nil
        player.removeTapUser()
    }

    /// One frame: read the latest samples, update the smoothed spectrum and redraw.
    func step() {
        let tap = player.audioTap
        let samples = tap.snapshot(SpectrumAnalyzer.fftSize)
        view.spectrum.update(SpectrumAnalyzer.bands(samples: samples, sampleRate: tap.sampleRate, count: bands))
        view.wave = SpectrumAnalyzer.waveform(samples: samples, count: 256)
        if let t = player.currentTrack { view.title = [t.title, t.artist].filter { !$0.isEmpty }.joined(separator: " — ") } else { view.title = "" }
        view.needsDisplay = true
    }

    func windowWillClose(_ notification: Notification) { stopTapping() }
    func windowDidEnterFullScreen(_ notification: Notification) { styleControl.isHidden = true; NSCursor.setHiddenUntilMouseMoves(true) }
    func windowDidExitFullScreen(_ notification: Notification) { styleControl.isHidden = false }
}
