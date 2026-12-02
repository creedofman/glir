import AppKit

/// Round (or pill) gel button in the style of the iTunes 4 transport controls.
final class AquaButton: NSView {
    enum Glyph { case previous, play, pause, next, symbol(String) }
    enum Shape { case circle, roundedRect }

    var glyph: Glyph { didSet { needsDisplay = true } }
    var shape: Shape
    var isOn = false { didSet { needsDisplay = true } }
    var action: (() -> Void)?
    /// A disabled button is dimmed and ignores clicks.
    var isEnabled = true { didSet { alphaValue = isEnabled ? 1 : 0.4 } }
    var toolTipText: String? { didSet { toolTip = toolTipText } }
    private var pressed = false { didSet { needsDisplay = true } }

    init(glyph: Glyph, shape: Shape = .circle, size: NSSize) {
        self.glyph = glyph
        self.shape = shape
        super.init(frame: NSRect(origin: .zero, size: size))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size.width).isActive = true
        heightAnchor.constraint(equalToConstant: size.height).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1.5)
        let path: NSBezierPath = shape == .circle
            ? NSBezierPath(ovalIn: r)
            : NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        // drop shadow / bevel
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor(white: 1, alpha: 0.6)
        sh.shadowOffset = NSSize(width: 0, height: -1)
        sh.set()
        NSColor(white: 0.5, alpha: 1).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        let top = pressed || isOn ? NSColor(white: 0.62, alpha: 1) : NSColor(white: 0.99, alpha: 1)
        let mid = pressed || isOn ? NSColor(white: 0.52, alpha: 1) : NSColor(white: 0.84, alpha: 1)
        let bottom = pressed || isOn ? NSColor(white: 0.70, alpha: 1) : NSColor(white: 0.93, alpha: 1)
        NSGradient(colorsAndLocations: (top, 0), (mid, 0.55), (bottom, 1))?.draw(in: path, angle: -90)
        NSColor(white: 0.30, alpha: 1).setStroke()
        path.lineWidth = 1
        path.stroke()

        let ink = isOn ? NSColor(calibratedRed: 0.1, green: 0.35, blue: 0.8, alpha: 1) : NSColor(white: 0.15, alpha: 1)
        ink.setFill()
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        let s = min(bounds.width, bounds.height) * 0.20
        switch glyph {
        case .play:
            tri(NSPoint(x: c.x - s * 0.8, y: c.y - s * 1.1), NSPoint(x: c.x - s * 0.8, y: c.y + s * 1.1),
                NSPoint(x: c.x + s * 1.2, y: c.y))
        case .pause:
            NSBezierPath(rect: NSRect(x: c.x - s * 0.9, y: c.y - s, width: s * 0.65, height: s * 2)).fill()
            NSBezierPath(rect: NSRect(x: c.x + s * 0.25, y: c.y - s, width: s * 0.65, height: s * 2)).fill()
        case .next, .previous:
            let dir: CGFloat = { if case .next = glyph { return 1 } else { return -1 } }()
            for off in [-0.85, 0.15] as [CGFloat] {
                let x0 = c.x + dir * s * off, x1 = c.x + dir * s * (off + 1)
                tri(NSPoint(x: x0, y: c.y - s * 0.8), NSPoint(x: x0, y: c.y + s * 0.8), NSPoint(x: x1, y: c.y))
            }
            let barX = dir > 0 ? c.x + s * 1.15 : c.x - s * 1.4
            NSBezierPath(rect: NSRect(x: barX, y: c.y - s * 0.8, width: s * 0.25, height: s * 1.6)).fill()
        case .symbol(let name):
            let cfg = NSImage.SymbolConfiguration(pointSize: min(bounds.height * 0.5, 13), weight: .semibold)
                .applying(.init(paletteColors: [ink]))
            if let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg) {
                let sz = img.size
                img.draw(in: NSRect(x: c.x - sz.width / 2, y: c.y - sz.height / 2, width: sz.width, height: sz.height))
            }
        }
    }

    private func tri(_ a: NSPoint, _ b: NSPoint, _ c: NSPoint) {
        let p = NSBezierPath()
        p.move(to: a); p.line(to: b); p.line(to: c); p.close(); p.fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
        var inside = true
        while let e = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            inside = bounds.contains(convert(e.locationInWindow, from: nil))
            pressed = inside
            if e.type == .leftMouseUp { break }
        }
        pressed = false
        if inside { action?() }
    }
}

/// The iTunes "LCD": now-playing text plus a seekable progress bar.
final class LCDView: NSView {
    var line1 = "Glir" { didSet { needsDisplay = true } }
    var line2 = "" { didSet { needsDisplay = true } }
    var elapsed: Double = 0 { didSet { needsDisplay = true } }
    var duration: Double = 0 { didSet { needsDisplay = true } }
    var showsProgress = false { didSet { needsDisplay = true } }
    /// Indeterminate-free activity bar (0…1) used for import progress.
    var activity: Double? { didSet { needsDisplay = true } }
    var onSeek: ((Double) -> Void)?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var barRect: NSRect {
        NSRect(x: 52, y: bounds.height - 17, width: bounds.width - 104, height: 9)
    }

    override func draw(_ dirtyRect: NSRect) {
        let outer = bounds.insetBy(dx: 0.5, dy: 0.5)
        // light bevel below
        NSColor(white: 1, alpha: 0.65).setStroke()
        NSBezierPath(roundedRect: outer.offsetBy(dx: 0, dy: 1), xRadius: 7, yRadius: 7).stroke()
        let path = NSBezierPath(roundedRect: outer, xRadius: 7, yRadius: 7)
        NSGradient(starting: Theme.lcdTop, ending: Theme.lcdBottom)?.draw(in: path, angle: 90)
        // inner shadow
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        let inner = NSBezierPath(roundedRect: outer.insetBy(dx: -4, dy: -4).offsetBy(dx: 0, dy: -2), xRadius: 9, yRadius: 9)
        let sh = NSShadow()
        sh.shadowColor = NSColor(white: 0, alpha: 0.45)
        sh.shadowBlurRadius = 4
        sh.shadowOffset = NSSize(width: 0, height: -1)
        sh.set()
        NSColor.black.setStroke()
        inner.lineWidth = 4
        inner.stroke()
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 0.30, alpha: 1).setStroke()
        path.lineWidth = 1
        path.stroke()

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        let a1: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 12),
                                                 .foregroundColor: Theme.lcdText, .paragraphStyle: para]
        let a2: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11),
                                                 .foregroundColor: Theme.lcdText, .paragraphStyle: para]
        let textInset = bounds.insetBy(dx: 12, dy: 0)
        let showBar = showsProgress || activity != nil
        let y1: CGFloat = showBar ? 5 : (line2.isEmpty ? bounds.height / 2 - 8 : 11)
        (line1 as NSString).draw(in: NSRect(x: textInset.minX, y: y1, width: textInset.width, height: 16), withAttributes: a1)
        if !line2.isEmpty {
            (line2 as NSString).draw(in: NSRect(x: textInset.minX, y: y1 + 15, width: textInset.width, height: 15), withAttributes: a2)
        }
        guard showBar else { return }

        let bar = barRect
        let frac: Double = activity ?? (duration > 0 ? min(1, elapsed / duration) : 0)
        NSColor(white: 0.25, alpha: 1).setStroke()
        let bp = NSBezierPath(rect: bar.insetBy(dx: 0.5, dy: 0.5))
        bp.lineWidth = 1
        bp.stroke()
        NSColor(white: 0.25, alpha: 0.85).setFill()
        NSRect(x: bar.minX + 2, y: bar.minY + 2, width: max(0, (bar.width - 4) * frac), height: bar.height - 4).fill()
        if activity == nil {
            let kx = bar.minX + 2 + (bar.width - 4) * frac
            let k = NSBezierPath()
            k.move(to: NSPoint(x: kx, y: bar.minY - 2))
            k.line(to: NSPoint(x: kx + 5, y: bar.midY))
            k.line(to: NSPoint(x: kx, y: bar.maxY + 2))
            k.line(to: NSPoint(x: kx - 5, y: bar.midY))
            k.close()
            NSColor(white: 0.15, alpha: 1).setFill()
            k.fill()
            let ta: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                                                     .foregroundColor: Theme.lcdText]
            let left = Self.format(elapsed), right = "-" + Self.format(max(0, duration - elapsed))
            (left as NSString).draw(at: NSPoint(x: 10, y: bar.minY - 3), withAttributes: ta)
            let rs = (right as NSString).size(withAttributes: ta)
            (right as NSString).draw(at: NSPoint(x: bounds.width - 10 - rs.width, y: bar.minY - 3), withAttributes: ta)
        }
    }

    static func format(_ t: Double) -> String {
        guard t.isFinite else { return "0:00" }
        let s = Int(t.rounded(.down))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    override func mouseDown(with event: NSEvent) {
        guard showsProgress, activity == nil, duration > 0 else { return }
        let hit = barRect.insetBy(dx: -4, dy: -6)
        var p = convert(event.locationInWindow, from: nil)
        guard hit.contains(p) else { return }
        func seek() {
            let f = max(0, min(1, (p.x - barRect.minX) / barRect.width))
            elapsed = duration * f
            onSeek?(f)
        }
        seek()
        while let e = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            p = convert(e.locationInWindow, from: nil)
            seek()
            if e.type == .leftMouseUp { break }
        }
    }
}

/// Five clickable stars. `rating` is 0–100 (20 per star); a computed value is drawn lighter.
final class StarRatingView: NSView {
    var rating = 0 { didSet { needsDisplay = true } }
    var isComputed = false { didSet { needsDisplay = true } }
    var onChange: ((Int) -> Void)?
    var starSize: CGFloat = 13 { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var isEnabled = true { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: starSize * 5 + 8, height: starSize + 4) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let on = isComputed ? NSColor(calibratedRed: 0.62, green: 0.72, blue: 0.88, alpha: 1) : NSColor(white: 0.22, alpha: 1)
        let off = NSColor(white: 0.80, alpha: 1)
        for i in 0..<5 {
            let filled = rating >= (i + 1) * 20
            let color = (filled ? on : off).withAlphaComponent(isEnabled ? 1 : 0.5)
            let cfg = NSImage.SymbolConfiguration(pointSize: starSize, weight: .regular).applying(.init(paletteColors: [color]))
            guard let img = NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { continue }
            let s = img.size
            img.draw(in: NSRect(x: 2 + CGFloat(i) * starSize + (starSize - s.width) / 2, y: (bounds.height - s.height) / 2,
                                width: s.width, height: s.height))
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let x = convert(event.locationInWindow, from: nil).x - 2
        let n = max(0, min(5, Int(ceil(x / starSize))))
        let new = n * 20
        let value = (new == rating && !isComputed) ? 0 : new   // clicking the current rating clears it
        rating = value
        isComputed = false
        onChange?(value)
    }
}
