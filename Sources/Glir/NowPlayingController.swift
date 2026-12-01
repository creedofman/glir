import AppKit
import GlirCore

/// A seek bar for the dark Now Playing screen.
final class DarkScrubber: NSView {
    var elapsed: Double = 0 { didSet { needsDisplay = true } }
    var duration: Double = 0 { didSet { needsDisplay = true } }
    var onSeek: ((Double) -> Void)?
    var scale: CGFloat = 1 { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var bar: NSRect { NSRect(x: 0, y: 4 * scale, width: bounds.width, height: 6 * scale) }

    override func draw(_ dirtyRect: NSRect) {
        let b = bar
        let track = NSBezierPath(roundedRect: b, xRadius: b.height / 2, yRadius: b.height / 2)
        NSColor(white: 1, alpha: 0.22).setFill(); track.fill()
        let frac = duration > 0 ? min(1, max(0, elapsed / duration)) : 0
        let fill = NSBezierPath(roundedRect: NSRect(x: b.minX, y: b.minY, width: max(b.height, b.width * frac), height: b.height), xRadius: b.height / 2, yRadius: b.height / 2)
        NSColor(calibratedRed: 0.45, green: 0.72, blue: 1, alpha: 1).setFill(); fill.fill()
        let ta: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12 * scale, weight: .regular),
                                                 .foregroundColor: NSColor(white: 1, alpha: 0.7)]
        let l = LCDView.format(elapsed), r = "-" + LCDView.format(max(0, duration - elapsed))
        (l as NSString).draw(at: NSPoint(x: 0, y: 16 * scale), withAttributes: ta)
        let rs = (r as NSString).size(withAttributes: ta)
        (r as NSString).draw(at: NSPoint(x: bounds.width - rs.width, y: 16 * scale), withAttributes: ta)
    }

    override func mouseDown(with event: NSEvent) {
        guard duration > 0 else { return }
        func seek(_ e: NSEvent) {
            let p = convert(e.locationInWindow, from: nil)
            let f = max(0, min(1, p.x / max(1, bounds.width)))
            elapsed = duration * f
            onSeek?(f)
        }
        seek(event)
        while let e = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            seek(e)
            if e.type == .leftMouseUp { break }
        }
    }
}

/// Dark background; clicking it (or pressing Esc) leaves Now Playing.
final class NowPlayingView: NSView {
    var onExit: (() -> Void)?
    var onSpace: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    var backdrop: NSImage? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.05, alpha: 1).setFill()
        bounds.fill()
        if let backdrop {   // heavily scaled-up, dimmed cover as a soft colour wash
            backdrop.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 0.55, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.low])
        }
        NSGradient(colors: [NSColor(white: 0, alpha: 0.55), NSColor(white: 0, alpha: 0.78), NSColor(white: 0, alpha: 0.9)])?.draw(in: bounds, angle: -90)
    }

    override func mouseDown(with event: NSEvent) { onExit?() }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onExit?()                      // esc
        case 49: onSpace?()                     // space
        default: super.keyDown(with: event)
        }
    }
}

/// View ▸ Show Now Playing: big artwork, title, artist, album, scrubber and transport, in full screen.
@MainActor
final class NowPlayingController: NSWindowController, NSWindowDelegate {
    private let store: LibraryStore
    private let player: PlayerController
    private let root = NowPlayingView()
    private let art = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let artistLabel = NSTextField(labelWithString: "")
    private let albumLabel = NSTextField(labelWithString: "")
    private let scrubber = DarkScrubber()
    private let playButton = AquaButton(glyph: .play, size: NSSize(width: 56, height: 56))
    private var shownId: Int64?
    private var leavingFullScreen = false

    init(store: LibraryStore, player: PlayerController) {
        self.store = store
        self.player = player
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Now Playing"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.appearance = NSAppearance(named: .darkAqua)
        w.collectionBehavior = [.fullScreenPrimary]
        w.minSize = NSSize(width: 520, height: 540)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        build()
        w.center()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(refresh), name: .playerStateChanged, object: nil)
        nc.addObserver(self, selector: #selector(refresh), name: .playerTick, object: nil)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        window!.contentView = root
        root.onExit = { [weak self] in self?.exit() }
        root.onSpace = { [weak self] in self?.player.togglePlayPause() }
        art.translatesAutoresizingMaskIntoConstraints = false
        art.imageScaling = .scaleProportionallyUpOrDown
        art.wantsLayer = true
        art.layer?.cornerRadius = 6
        art.layer?.masksToBounds = true
        art.layer?.shadowOpacity = 0.6
        for l in [titleLabel, artistLabel, albumLabel] {
            l.translatesAutoresizingMaskIntoConstraints = false
            l.alignment = .center
            l.lineBreakMode = .byTruncatingTail
            l.textColor = .white
        }
        artistLabel.textColor = NSColor(white: 1, alpha: 0.85)
        albumLabel.textColor = NSColor(white: 1, alpha: 0.55)
        scrubber.translatesAutoresizingMaskIntoConstraints = false
        scrubber.onSeek = { [weak self] f in self?.player.seek(toFraction: f) }
        let prev = AquaButton(glyph: .previous, size: NSSize(width: 44, height: 44))
        let next = AquaButton(glyph: .next, size: NSSize(width: 44, height: 44))
        prev.action = { [weak self] in self?.player.previous() }
        next.action = { [weak self] in self?.player.next() }
        playButton.action = { [weak self] in self?.player.togglePlayPause() }
        let buttons = NSStackView(views: [prev, playButton, next])
        buttons.spacing = 14
        buttons.translatesAutoresizingMaskIntoConstraints = false
        for v in [art, titleLabel, artistLabel, albumLabel, scrubber, buttons] as [NSView] { root.addSubview(v) }
        NSLayoutConstraint.activate([
            art.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            art.topAnchor.constraint(equalTo: root.topAnchor, constant: 48),
            art.heightAnchor.constraint(equalTo: root.heightAnchor, multiplier: 0.5),
            art.widthAnchor.constraint(equalTo: art.heightAnchor),
            titleLabel.topAnchor.constraint(equalTo: art.bottomAnchor, constant: 26),
            titleLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, multiplier: 0.8),
            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            artistLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            artistLabel.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, multiplier: 0.8),
            albumLabel.topAnchor.constraint(equalTo: artistLabel.bottomAnchor, constant: 2),
            albumLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            albumLabel.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, multiplier: 0.8),
            scrubber.topAnchor.constraint(equalTo: albumLabel.bottomAnchor, constant: 22),
            scrubber.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            scrubber.widthAnchor.constraint(equalTo: root.widthAnchor, multiplier: 0.5),
            scrubber.heightAnchor.constraint(equalToConstant: 34),
            buttons.topAnchor.constraint(equalTo: scrubber.bottomAnchor, constant: 10),
            buttons.centerXAnchor.constraint(equalTo: root.centerXAnchor),
        ])
    }

    func windowDidResize(_ notification: Notification) { applyScale() }

    private func applyScale() {
        let h = root.bounds.height
        let s = max(0.8, min(2.2, h / 640))
        titleLabel.font = .systemFont(ofSize: 28 * s, weight: .bold)
        artistLabel.font = .systemFont(ofSize: 20 * s)
        albumLabel.font = .systemFont(ofSize: 16 * s)
        scrubber.scale = s
        art.layer?.shadowRadius = 20 * s
    }

    var isShown: Bool { window?.isVisible == true }

    func toggle() { isShown ? exit() : show(fullScreen: true) }

    func show(fullScreen: Bool) {
        refresh()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(root)
        applyScale()
        if fullScreen, window?.styleMask.contains(.fullScreen) == false { window?.toggleFullScreen(nil) }
    }

    func exit() {
        guard let w = window else { return }
        if w.styleMask.contains(.fullScreen) { leavingFullScreen = true; w.toggleFullScreen(nil) } else { w.orderOut(nil) }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        if leavingFullScreen { leavingFullScreen = false; window?.orderOut(nil) }
    }

    @objc func refresh() {
        playButton.glyph = player.isPlaying ? .pause : .play
        guard let t = player.currentTrack else {
            titleLabel.stringValue = "Nothing Playing"
            artistLabel.stringValue = ""; albumLabel.stringValue = ""
            scrubber.duration = 0; scrubber.elapsed = 0
            if shownId != -1 { shownId = -1; art.image = ArtworkCache.placeholder; root.backdrop = nil }
            return
        }
        titleLabel.stringValue = t.title
        artistLabel.stringValue = t.artist
        albumLabel.stringValue = ([t.album].filter { !$0.isEmpty } + (player.currentChapter.map { [ChapterLabel.text($0, player.currentChapterIndex, player.chapters.count)] } ?? [])).joined(separator: " — ")
        scrubber.duration = player.duration
        scrubber.elapsed = player.currentTime
        if shownId != t.id {
            shownId = t.id
            let img = CoverLoader.image(for: t, store: store)
            art.image = img ?? ArtworkCache.placeholder
            root.backdrop = img
        }
    }
}
