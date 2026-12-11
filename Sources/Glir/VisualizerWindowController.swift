import AppKit
import GlirCore

/// One visualizer that the window can show. It draws in `view` and gets a frame of samples 30 times a second.
@MainActor
protocol VisualizerRenderer: AnyObject {
    var kind: VisualizerKind { get }
    var view: NSView { get }
    /// Called once per frame with the latest output samples (mono, oldest first).
    func frame(samples: [Float], sampleRate: Double)
    /// The renderer's own keys (see `VisualizerKeys.own`). Return false to let the window handle it.
    func key(_ chars: String, shift: Bool) -> Bool
    /// The song changed (nil when playback stopped).
    func trackChanged(_ track: Track?)
    /// Lets the renderer flash a short message ("Style: Waveform").
    var showMessage: ((String) -> Void)? { get set }
    /// How often `frame` should be called.
    var framesPerSecond: Double { get }
}

extension VisualizerRenderer {
    func trackChanged(_ track: Track?) {}
    var framesPerSecond: Double { 30 }
}

/// Draws the spectrum and/or waveform of what is being played (Core Graphics).
final class SpectrumView: NSView {
    var style = 0 { didSet { needsDisplay = true } }      // 0 spectrum, 1 waveform, 2 both
    var spectrum = SpectrumSmoother()
    var wave: [Float] = []
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        NSGradient(colors: [NSColor(calibratedRed: 0.02, green: 0.03, blue: 0.08, alpha: 1), NSColor(calibratedRed: 0.05, green: 0.08, blue: 0.18, alpha: 1)])?
            .draw(in: bounds, angle: -90)
        let area = bounds.insetBy(dx: bounds.width * 0.04, dy: bounds.height * 0.08)
        if style == 0 || style == 2 { drawSpectrum(ctx, in: area, dim: style == 2) }
        if style == 1 || style == 2 { drawWave(ctx, in: area) }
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

/// The original Glir visualizer: a spectrum analyzer, an oscilloscope, or both.
@MainActor
final class SpectrumRenderer: VisualizerRenderer {
    static let styleNames = ["Spectrum", "Waveform", "Both"]
    let kind = VisualizerKind.spectrum
    private let spectrumView = SpectrumView()
    var view: NSView { spectrumView }
    var showMessage: ((String) -> Void)?
    var onStyle: ((Int) -> Void)?
    private let bands = 48

    init() { spectrumView.style = Prefs.visualizerStyle }

    var style: Int { spectrumView.style }
    func setStyle(_ s: Int) {
        Prefs.visualizerStyle = s
        spectrumView.style = s
        onStyle?(s)
    }

    func frame(samples: [Float], sampleRate: Double) {
        spectrumView.spectrum.update(SpectrumAnalyzer.bands(samples: samples, sampleRate: sampleRate, count: bands))
        spectrumView.wave = SpectrumAnalyzer.waveform(samples: samples, count: 256)
        spectrumView.needsDisplay = true
    }

    func key(_ chars: String, shift: Bool) -> Bool {
        let s: Int
        switch chars {
        case "1": s = 0
        case "2": s = 1
        case "3": s = 2
        case "m": s = (style + 1) % 3
        default: return false
        }
        setStyle(s)
        showMessage?("Style: \(Self.styleNames[s])")
        return true
    }
}

/// Help, the song-info card and short messages, drawn over the visualizer. Lets clicks through.
final class VisualizerOverlayView: NSView {
    var help: [(title: String, lines: [VisualizerKeyHelp])] = []
    var showsHelp = false { didSet { needsDisplay = true } }
    var card = VisualizerInfoCard()
    var cardTitle = "", cardLines: [String] = [], cardArt: NSImage?
    var message: String?
    var messageUntil = Date.distantPast

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }

    /// Whether anything is visible (so the window only redraws the overlay when it needs to).
    func isActive(at t: Date) -> Bool { showsHelp || card.alpha(at: t) > 0 || t < messageUntil.addingTimeInterval(0.5) }

    override func draw(_ dirtyRect: NSRect) {
        let now = Date()
        let scale = max(1, min(2.2, bounds.height / 500))
        drawCard(alpha: card.alpha(at: now), scale: scale)
        if let m = message, now < messageUntil.addingTimeInterval(0.5) {
            let a = min(1, messageUntil.addingTimeInterval(0.5).timeIntervalSince(now) / 0.5)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13 * scale, weight: .medium),
                                                        .foregroundColor: NSColor(white: 1, alpha: 0.9 * a)]
            let s = m as NSString, size = s.size(withAttributes: attrs)
            let box = NSRect(x: bounds.maxX - size.width - 28 * scale, y: bounds.maxY - size.height - 44 * scale,
                             width: size.width + 16 * scale, height: size.height + 8 * scale)
            NSColor(white: 0, alpha: 0.45 * a).setFill()
            NSBezierPath(roundedRect: box, xRadius: 6 * scale, yRadius: 6 * scale).fill()
            s.draw(at: NSPoint(x: box.minX + 8 * scale, y: box.minY + 4 * scale), withAttributes: attrs)
        }
        if showsHelp { drawHelp(scale: scale) }
    }

    private func drawCard(alpha: Double, scale: CGFloat) {
        guard alpha > 0, !cardTitle.isEmpty else { return }
        let pad = 14 * scale, art = 96 * scale
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 18 * scale, weight: .semibold),
                                                         .foregroundColor: NSColor(white: 1, alpha: alpha)]
        let lineAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14 * scale),
                                                        .foregroundColor: NSColor(white: 1, alpha: 0.75 * alpha)]
        let maxText = min(bounds.width * 0.6, 520 * scale)
        let textW = min(maxText, ([cardTitle.size(withAttributes: titleAttrs).width]
                                  + cardLines.map { $0.size(withAttributes: lineAttrs).width }).max() ?? 0)
        let hasArt = cardArt != nil
        let box = NSRect(x: bounds.minX + 24 * scale, y: bounds.minY + 24 * scale,
                         width: pad * 2 + textW + (hasArt ? art + pad : 0), height: art + pad * 2)
        NSColor(white: 0, alpha: 0.55 * alpha).setFill()
        NSBezierPath(roundedRect: box, xRadius: 10 * scale, yRadius: 10 * scale).fill()
        var x = box.minX + pad
        if let img = cardArt {
            img.draw(in: NSRect(x: x, y: box.minY + pad, width: art, height: art), from: .zero, operation: .sourceOver, fraction: CGFloat(alpha))
            x += art + pad
        }
        let opts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        var y = box.maxY - pad - 24 * scale
        (cardTitle as NSString).draw(with: NSRect(x: x, y: y, width: textW, height: 24 * scale), options: opts, attributes: titleAttrs)
        for l in cardLines {
            y -= 22 * scale
            (l as NSString).draw(with: NSRect(x: x, y: y, width: textW, height: 20 * scale), options: opts, attributes: lineAttrs)
        }
    }

    private func drawHelp(scale: CGFloat) {
        let font = NSFont.systemFont(ofSize: 13 * scale), bold = NSFont.systemFont(ofSize: 13 * scale, weight: .bold)
        let keyAttrs: [NSAttributedString.Key: Any] = [.font: bold, .foregroundColor: NSColor(white: 1, alpha: 0.95)]
        let textAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(white: 1, alpha: 0.85)]
        let headAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11 * scale, weight: .semibold),
                                                        .foregroundColor: NSColor(calibratedRed: 0.55, green: 0.8, blue: 1, alpha: 1)]
        let rowH = 20 * scale, keyW = 170 * scale, pad = 18 * scale
        let rows = help.reduce(0) { $0 + $1.lines.count + 1 } + help.count - 1
        let textW = help.flatMap(\.lines).map { $0.text.size(withAttributes: textAttrs).width }.max() ?? 0
        let w = pad * 2 + keyW + textW, h = pad * 2 + CGFloat(rows) * rowH
        let box = NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        NSColor(white: 0, alpha: 0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: 12 * scale, yRadius: 12 * scale).fill()
        var y = box.maxY - pad - rowH
        for (i, section) in help.enumerated() {
            if i > 0 { y -= rowH }
            (section.title.uppercased() as NSString).draw(at: NSPoint(x: box.minX + pad, y: y + 3 * scale), withAttributes: headAttrs)
            y -= rowH
            for l in section.lines {
                (l.keys as NSString).draw(at: NSPoint(x: box.minX + pad, y: y), withAttributes: keyAttrs)
                (l.text as NSString).draw(at: NSPoint(x: box.minX + pad + keyW, y: y), withAttributes: textAttrs)
                y -= rowH
            }
        }
    }
}

/// The window's content: hosts the current renderer's view under the overlay and takes the keyboard.
final class VisualizerHostView: NSView {
    var onKey: ((NSEvent) -> Bool)?
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { window?.toggleFullScreen(nil) } }
}

/// View ▸ Show Visualizer (⌘T). Feeds from an audio tap on the engine output; full-screen capable.
@MainActor
final class VisualizerWindowController: NSWindowController, NSWindowDelegate {
    private let player: PlayerController
    private let store: LibraryStore
    private let host = VisualizerHostView()
    private let overlay = VisualizerOverlayView()
    private let styleControl = NSSegmentedControl(labels: SpectrumRenderer.styleNames, trackingMode: .selectOne, target: nil, action: nil)
    private(set) var renderer: VisualizerRenderer
    private var timer: Timer?
    private var timerFPS: Double = 0
    private var tapping = false
    private var lastTrackId: Int64?? = .none
    private var closeAfterFullScreen = false

    init(player: PlayerController, store: LibraryStore) {
        self.player = player
        self.store = store
        renderer = VisualizerWindowController.makeRenderer(Prefs.visualizerKind)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 420),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Visualizer"
        w.appearance = NSAppearance(named: .darkAqua)
        w.collectionBehavior = [.fullScreenPrimary]
        w.minSize = NSSize(width: 360, height: 220)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        w.contentView = host
        overlay.autoresizingMask = [.width, .height]
        styleControl.target = self
        styleControl.action = #selector(styleChanged)
        styleControl.controlSize = .small
        styleControl.translatesAutoresizingMaskIntoConstraints = false
        install(renderer)
        host.onKey = { [weak self] e in self?.key(e) ?? false }
        w.center()
        w.setFrameAutosaveName("GlirVisualizer")
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func makeRenderer(_ kind: VisualizerKind) -> VisualizerRenderer {
        switch kind {
        case .particles: return ParticleRenderer.make() ?? ClassicRenderer()   // no Metal: fall back
        case .classic: return ClassicRenderer()
        case .spectrum: return SpectrumRenderer()
        }
    }

    private func install(_ r: VisualizerRenderer) {
        host.subviews.forEach { $0.removeFromSuperview() }
        r.view.frame = host.bounds
        r.view.autoresizingMask = [.width, .height]
        host.addSubview(r.view)
        overlay.frame = host.bounds
        host.addSubview(overlay)
        r.showMessage = { [weak self] m in self?.flash(m) }
        overlay.help = [(r.kind.title, VisualizerKeys.own(r.kind)), ("All visualizers", VisualizerKeys.shared)]
        if let s = r as? SpectrumRenderer {
            styleControl.selectedSegment = s.style
            s.onStyle = { [weak self] i in self?.styleControl.selectedSegment = i }
            host.addSubview(styleControl)
            NSLayoutConstraint.activate([
                styleControl.topAnchor.constraint(equalTo: host.topAnchor, constant: 8),
                styleControl.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -10),
            ])
            styleControl.isHidden = window?.styleMask.contains(.fullScreen) == true
        }
    }

    var kind: VisualizerKind { renderer.kind }
    func setKind(_ k: VisualizerKind) {
        Prefs.visualizerKind = k
        guard k != renderer.kind else { return }
        renderer = VisualizerWindowController.makeRenderer(k)
        install(renderer)
        window?.makeFirstResponder(host)
    }

    var isShown: Bool { window?.isVisible == true }
    func toggle() { isShown ? close() : show() }

    func show(fullScreen: Bool = false) {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(host)
        startTapping()
        if fullScreen, window?.styleMask.contains(.fullScreen) == false { window?.toggleFullScreen(nil) }
    }

    /// Esc, or ⌘T while shown. Leaves full screen first so the next ⌘T opens a normal window.
    override func close() {
        if window?.styleMask.contains(.fullScreen) == true {
            closeAfterFullScreen = true
            window?.toggleFullScreen(nil)
        } else {
            window?.close()
        }
    }

    /// The spectrum style (MiniTour screenshots).
    func setStyle(_ s: Int) {
        if !(renderer is SpectrumRenderer) { setKind(.spectrum) }
        (renderer as? SpectrumRenderer)?.setStyle(s)
    }
    @objc private func styleChanged() { (renderer as? SpectrumRenderer)?.setStyle(styleControl.selectedSegment) }

    private func flash(_ m: String) {
        overlay.message = m
        overlay.messageUntil = Date().addingTimeInterval(1.5)
        overlay.needsDisplay = true
    }

    private func showInfoCard() {
        let now = Date()
        guard let t = player.currentTrack else { overlay.card.hide(); flash("Nothing playing"); return }
        overlay.cardTitle = t.title.isEmpty ? store.url(for: t).deletingPathExtension().lastPathComponent : t.title
        overlay.cardLines = [t.artist, t.album].filter { !$0.isEmpty }
        overlay.cardArt = CoverLoader.image(for: t, store: store)
        overlay.card.show(at: now)
        overlay.needsDisplay = true
    }

    private func key(_ e: NSEvent) -> Bool {
        let shift = e.modifierFlags.contains(.shift)
        // Shift-digit arrives as "!", "@", ...; the classic visualizer saves configurations with it.
        let chars = (shift ? VisualizerKeys.digit(keyCode: e.keyCode) : nil) ?? (e.charactersIgnoringModifiers ?? "").lowercased()
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        guard mods.isEmpty else { return false }
        if renderer.key(chars, shift: shift) { return true }
        switch chars {
        case "?", "/", "h": overlay.showsHelp.toggle()
        case "i": showInfoCard()
        case " ": player.togglePlayPause()
        case VisualizerKeys.left: player.previous()
        case VisualizerKeys.right: player.next()
        case VisualizerKeys.up, VisualizerKeys.down:
            player.volume = VisualizerKeys.volume(player.volume, up: chars == VisualizerKeys.up)
            flash("Volume \(Int((player.volume * 100).rounded())) %")
        case VisualizerKeys.escape:
            if overlay.showsHelp { overlay.showsHelp = false } else { close() }
        default: return false
        }
        return true
    }

    private func startTapping() {
        guard !tapping else { return }
        tapping = true
        lastTrackId = .none
        player.addTapUser()
        startTimer()
    }

    private func startTimer() {
        timer?.invalidate()
        timerFPS = renderer.framesPerSecond
        let t = Timer(timeInterval: 1.0 / timerFPS, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTapping() {
        guard tapping else { return }
        tapping = false
        timer?.invalidate(); timer = nil
        player.removeTapUser()
    }

    /// One frame: hand the latest samples to the renderer, notice song changes, and keep the overlay fading.
    func step() {
        let tap = player.audioTap
        renderer.frame(samples: tap.snapshot(SpectrumAnalyzer.fftSize), sampleRate: tap.sampleRate)
        let id = player.currentTrackId
        if lastTrackId != .some(id) {
            let first = lastTrackId == .none
            lastTrackId = .some(id)
            renderer.trackChanged(player.currentTrack)
            if id != nil { showInfoCard() } else if !first { overlay.card.hide() }
        }
        if overlay.isActive(at: Date()) { overlay.needsDisplay = true }
        if tapping, renderer.framesPerSecond != timerFPS { startTimer() }
    }

    func windowWillClose(_ notification: Notification) { stopTapping(); overlay.showsHelp = false }
    func windowDidEnterFullScreen(_ notification: Notification) { styleControl.isHidden = true; NSCursor.setHiddenUntilMouseMoves(true) }
    func windowDidExitFullScreen(_ notification: Notification) {
        styleControl.isHidden = false
        if closeAfterFullScreen { closeAfterFullScreen = false; window?.close() }
    }
}
