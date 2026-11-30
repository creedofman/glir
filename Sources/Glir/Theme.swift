import AppKit

/// Classic iTunes 4-era look: brushed metal, aqua blue, LCD green.
@MainActor
enum Theme {
    static let stripe = NSColor(calibratedRed: 0.929, green: 0.953, blue: 0.996, alpha: 1)   // #EDF3FE
    static let selection = NSColor(calibratedRed: 0.22, green: 0.46, blue: 0.84, alpha: 1)
    static let selectionTop = NSColor(calibratedRed: 0.40, green: 0.61, blue: 0.91, alpha: 1)
    static let selectionInactive = NSColor(calibratedWhite: 0.78, alpha: 1)
    static let sourceListBackground = NSColor(calibratedRed: 0.86, green: 0.88, blue: 0.91, alpha: 1)
    static let gridLine = NSColor(calibratedWhite: 0.85, alpha: 1)
    static let lcdTop = NSColor(calibratedRed: 0.91, green: 0.94, blue: 0.84, alpha: 1)
    static let lcdBottom = NSColor(calibratedRed: 0.79, green: 0.84, blue: 0.69, alpha: 1)
    static let lcdText = NSColor(calibratedWhite: 0.12, alpha: 1)
    static let etchedText = NSColor(calibratedWhite: 0.20, alpha: 1)

    /// Procedurally generated, horizontally tileable brushed-aluminium texture.
    static let metalImage: NSImage = {
        let w = 640, h = 480, r = 40
        var noise = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let rowBias = Float.random(in: -0.025...0.025)
            for x in 0..<w { noise[y * w + x] = 0.70 + rowBias + Float.random(in: -0.40...0.40) }
        }
        var pixels = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = y * w
            var sum: Float = 0
            for k in -r...r { sum += noise[row + (k + w) % w] }
            for x in 0..<w {
                let v = sum / Float(2 * r + 1)
                pixels[row + x] = UInt8(max(0, min(255, v * 255)))
                sum -= noise[row + (x - r + w) % w]
                sum += noise[row + (x + r + 1) % w]
            }
        }
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let cg = ctx.makeImage()!
        return NSImage(cgImage: cg, size: NSSize(width: w, height: h))
    }()

    static func etchedLabel(_ text: String = "", size: CGFloat = 11, bold: Bool = false) -> NSTextField {
        let f = NSTextField(labelWithString: text)
        f.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
        f.textColor = etchedText
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 1, alpha: 0.7)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 0
        f.shadow = shadow
        f.translatesAutoresizingMaskIntoConstraints = false
        return f
    }
}

/// Window background: tiled brushed metal with a soft top-to-bottom light falloff.
final class MetalBackgroundView: NSView {
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(patternImage: Theme.metalImage).setFill()
        dirtyRect.fill()
        NSGradient(colors: [NSColor(white: 1, alpha: 0.28), NSColor(white: 1, alpha: 0.05),
                            NSColor(white: 0, alpha: 0.10)])?
            .draw(in: bounds, angle: -90)
    }
}

/// A recessed panel (the inset look around the source list and track list).
final class InsetBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.35, alpha: 1).setStroke()
        let p = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        p.lineWidth = 1
        p.stroke()
    }
}
