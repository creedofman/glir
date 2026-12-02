import AppKit
import GlirCore

/// A small list of songs shown in a popover: search results, or Up Next.
@MainActor
final class MiniTrackList: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private(set) var rows: [Track] = []
    private var emptyText = ""
    var onChoose: ((Int) -> Void)?
    static let rowHeight: CGFloat = 24

    override func loadView() {
        let col = NSTableColumn(identifier: .init("t"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(choose)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.appearance = NSAppearance(named: .aqua)
        view = scroll
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 120)
    }

    func set(_ tracks: [Track], empty: String) {
        _ = view
        rows = tracks
        emptyText = empty
        table.reloadData()
        let n = max(1, min(rows.count, 10))
        preferredContentSize = NSSize(width: 400, height: CGFloat(n) * Self.rowHeight + 4)
        if !rows.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    var selectedRow: Int { table.selectedRow }
    func moveSelection(_ d: Int) {
        guard !rows.isEmpty else { return }
        let r = max(0, min(rows.count - 1, (table.selectedRow < 0 ? -1 : table.selectedRow) + d))
        table.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
        table.scrollRowToVisible(r)
    }

    @objc private func choose() { if table.clickedRow >= 0, table.clickedRow < rows.count { onChoose?(table.clickedRow) } }

    func numberOfRows(in tableView: NSTableView) -> Int { max(1, rows.count) }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let f = NSTextField(labelWithString: "")
        f.lineBreakMode = .byTruncatingTail
        if rows.isEmpty {
            f.stringValue = emptyText
            f.textColor = .secondaryLabelColor
            f.font = .systemFont(ofSize: 12)
            return f
        }
        let t = rows[row]
        let s = NSMutableAttributedString(string: t.title, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor])
        if !t.artist.isEmpty {
            s.append(NSAttributedString(string: "   " + t.artist, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        f.attributedStringValue = s
        return f
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { !rows.isEmpty }
}

/// The MiniPlayer (⌥⌘M): a compact brushed-metal strip with transport, volume, an LCD with a scrubber,
/// and search / Up Next. The main window is hidden while it shows.
@MainActor
final class MiniPlayerController: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate, NSPopoverDelegate {
    private let store: LibraryStore
    private let player: PlayerController
    weak var mainWindow: MainWindowController?

    private let lcd = LCDView()
    private let cover = NSImageView()
    private let playButton = AquaButton(glyph: .play, size: NSSize(width: 34, height: 34))
    private let prevButton = AquaButton(glyph: .previous, size: NSSize(width: 26, height: 26))
    private let nextButton = AquaButton(glyph: .next, size: NSSize(width: 26, height: 26))
    private let volume = NSSlider(value: 0.8, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let search = NSSearchField()
    private let artButton = AquaButton(glyph: .symbol("photo"), shape: .roundedRect, size: NSSize(width: 28, height: 22))
    private let upNextButton = AquaButton(glyph: .symbol("list.bullet"), shape: .roundedRect, size: NSSize(width: 28, height: 22))
    private let pinButton = AquaButton(glyph: .symbol("pin"), shape: .roundedRect, size: NSSize(width: 28, height: 22))
    private let expandButton = AquaButton(glyph: .symbol("arrow.up.left.and.arrow.down.right"), shape: .roundedRect, size: NSSize(width: 28, height: 22))
    private var coverWidth: NSLayoutConstraint!
    private var coverGap: NSLayoutConstraint!
    private let popover = NSPopover()
    private let list = MiniTrackList()
    private var popoverKind = ""     // "search" or "upnext"
    private var results: [Track] = []
    private var shownCoverId: Int64?
    private(set) var isShown = false

    static let compactHeight: CGFloat = 60, artworkHeight: CGFloat = 76

    init(store: LibraryStore, player: PlayerController) {
        self.store = store
        self.player = player
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: Self.compactHeight),
                         styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Glir MiniPlayer"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.appearance = NSAppearance(named: .aqua)
        w.standardWindowButton(.miniaturizeButton)?.isHidden = true
        w.standardWindowButton(.zoomButton)?.isHidden = true
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        build()
        if !w.setFrameUsingName("GlirMiniPlayer") { w.center() }
        w.setFrameAutosaveName("GlirMiniPlayer")
        applyMode(animated: false)
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(refresh), name: .playerStateChanged, object: nil)
        nc.addObserver(self, selector: #selector(refresh), name: .playerTick, object: nil)
        nc.addObserver(self, selector: #selector(refresh), name: .radioChanged, object: nil)
        nc.addObserver(self, selector: #selector(externalVolume), name: .volumeChangedExternally, object: nil)
        nc.addObserver(self, selector: #selector(upNextChanged), name: .upNextChanged, object: nil)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    private func build() {
        let root = MetalBackgroundView()
        window!.contentView = root
        let prev = prevButton, next = nextButton
        prev.action = { [weak self] in self?.player.previous() }
        next.action = { [weak self] in self?.player.next() }
        playButton.action = { RadioPlayer.shared.transportToggle() }
        prev.toolTipText = "Previous"; next.toolTipText = "Next"

        volume.controlSize = .small
        volume.translatesAutoresizingMaskIntoConstraints = false
        volume.target = self
        volume.action = #selector(volumeChanged)
        volume.floatValue = player.volume
        let speaker = NSImageView(image: NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: nil)!)
        speaker.translatesAutoresizingMaskIntoConstraints = false
        speaker.contentTintColor = NSColor(white: 0.25, alpha: 1)
        speaker.symbolConfiguration = .init(pointSize: 9, weight: .regular)

        cover.translatesAutoresizingMaskIntoConstraints = false
        cover.imageScaling = .scaleProportionallyUpOrDown
        cover.wantsLayer = true
        cover.layer?.cornerRadius = 3
        cover.layer?.masksToBounds = true
        cover.layer?.borderWidth = 1
        cover.layer?.borderColor = NSColor(white: 0.3, alpha: 0.8).cgColor

        lcd.translatesAutoresizingMaskIntoConstraints = false
        lcd.onSeek = { [weak self] f in self?.player.seek(toFraction: f) }

        search.translatesAutoresizingMaskIntoConstraints = false
        search.placeholderString = "Search"
        search.controlSize = .small
        search.font = .systemFont(ofSize: 11)
        search.delegate = self
        search.sendsSearchStringImmediately = true

        artButton.toolTipText = "Show Artwork"
        artButton.action = { [weak self] in self?.toggleArtwork() }
        upNextButton.toolTipText = "Up Next"
        upNextButton.action = { [weak self] in self?.toggleUpNext() }
        pinButton.toolTipText = "Keep on Top of Other Windows"
        pinButton.action = { [weak self] in self?.toggleOnTop() }
        expandButton.toolTipText = "Switch to the Full Window"
        expandButton.action = { [weak self] in self?.hide() }

        for v in [prev, playButton, next, speaker, volume, cover, lcd, search, artButton, upNextButton, pinButton, expandButton] as [NSView] { root.addSubview(v) }
        coverWidth = cover.widthAnchor.constraint(equalToConstant: 0)
        coverGap = lcd.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 0)
        let cy = root.centerYAnchor
        NSLayoutConstraint.activate([
            prev.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 38),
            prev.centerYAnchor.constraint(equalTo: cy, constant: 3),
            playButton.leadingAnchor.constraint(equalTo: prev.trailingAnchor, constant: 3),
            playButton.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
            next.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: 3),
            next.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
            speaker.leadingAnchor.constraint(equalTo: next.trailingAnchor, constant: 12),
            speaker.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
            volume.leadingAnchor.constraint(equalTo: speaker.trailingAnchor, constant: 4),
            volume.widthAnchor.constraint(equalToConstant: 64),
            volume.centerYAnchor.constraint(equalTo: prev.centerYAnchor),

            cover.leadingAnchor.constraint(equalTo: volume.trailingAnchor, constant: 14),
            cover.centerYAnchor.constraint(equalTo: cy, constant: 3),
            coverWidth,
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor),
            coverGap,
            lcd.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
            lcd.heightAnchor.constraint(equalToConstant: 50),
            lcd.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),

            search.leadingAnchor.constraint(equalTo: lcd.trailingAnchor, constant: 12),
            search.widthAnchor.constraint(equalToConstant: 120),
            search.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
            artButton.leadingAnchor.constraint(equalTo: search.trailingAnchor, constant: 10),
            upNextButton.leadingAnchor.constraint(equalTo: artButton.trailingAnchor, constant: 4),
            pinButton.leadingAnchor.constraint(equalTo: upNextButton.trailingAnchor, constant: 4),
            expandButton.leadingAnchor.constraint(equalTo: pinButton.trailingAnchor, constant: 4),
            expandButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            artButton.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
            upNextButton.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
            pinButton.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
            expandButton.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
        ])
        popover.behavior = .semitransient
        popover.delegate = self
        popover.contentViewController = list
        list.onChoose = { [weak self] i in self?.choose(i) }
    }

    /// Applies the artwork / on-top preferences to the window and controls.
    func applyMode(animated: Bool) {
        guard let w = window else { return }
        let art = Prefs.miniShowsArtwork
        let h = art ? Self.artworkHeight : Self.compactHeight
        coverWidth.constant = art ? 58 : 0
        coverGap.constant = art ? 10 : 0
        cover.isHidden = !art
        artButton.isOn = art
        pinButton.isOn = Prefs.miniOnTop
        w.minSize = NSSize(width: 700, height: h)
        w.maxSize = NSSize(width: 1400, height: h)
        var f = w.frame
        let contentH = w.contentRect(forFrameRect: f).height
        if abs(contentH - h) > 0.5 {
            let top = f.maxY
            f.size.height = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 10, height: h)).height
            f.origin.y = top - f.size.height
            w.setFrame(f, display: true, animate: animated)
        }
        w.level = Prefs.miniOnTop ? .floating : .normal
        w.collectionBehavior = Prefs.miniOnTop ? [.fullScreenAuxiliary] : []
        shownCoverId = nil
        refresh()
    }

    func toggleArtwork() { Prefs.miniShowsArtwork.toggle(); applyMode(animated: true) }
    func toggleOnTop() { Prefs.miniOnTop.toggle(); applyMode(animated: false) }

    // MARK: Showing

    func toggle() { isShown ? hide() : show() }

    func show() {
        guard !isShown, let main = mainWindow?.window else { return }
        if main.styleMask.contains(.fullScreen) { NSSound.beep(); return }
        isShown = true
        main.orderOut(nil)
        volume.floatValue = player.volume
        applyMode(animated: false)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Back to the full window.
    func hide() {
        guard isShown else { return }
        isShown = false
        popover.close()
        window?.orderOut(nil)
        mainWindow?.showWindow(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard isShown else { return }
        isShown = false
        popover.close()
        mainWindow?.showWindow(nil)
    }

    // MARK: State

    @objc private func volumeChanged() { player.volume = volume.floatValue; RadioPlayer.shared.applyVolume() }
    @objc private func externalVolume() { volume.floatValue = player.volume; RadioPlayer.shared.applyVolume() }

    @objc func refresh() {
        let radio = RadioPlayer.shared
        playButton.glyph = radio.transportIsPlaying ? .pause : .play
        prevButton.isEnabled = !radio.isActive
        nextButton.isEnabled = !radio.isActive
        if radio.isActive, let st = radio.station {
            let l = RadioLCD.lines(station: st.name, nowPlaying: radio.nowPlaying, status: radio.status)
            lcd.line1 = l.line1; lcd.line2 = l.line2
            lcd.duration = 0; lcd.elapsed = 0
            lcd.showsProgress = false
            if Prefs.miniShowsArtwork, shownCoverId != Int64.min { shownCoverId = Int64.min; cover.image = ArtworkCache.placeholder }
        } else if let t = player.currentTrack {
            lcd.line1 = t.title
            lcd.line2 = ([t.artist, t.album].filter { !$0.isEmpty } + (player.currentChapter.map { c in [ChapterLabel.text(c, player.currentChapterIndex, player.chapters.count)] } ?? [])).joined(separator: " — ")
            lcd.duration = player.duration
            lcd.elapsed = player.currentTime
            lcd.showsProgress = true
            if Prefs.miniShowsArtwork, shownCoverId != t.id {
                shownCoverId = t.id
                cover.image = CoverLoader.image(for: t, store: store) ?? ArtworkCache.placeholder
            }
        } else {
            lcd.line1 = "Glir"
            lcd.line2 = ""
            lcd.showsProgress = false
            if Prefs.miniShowsArtwork, shownCoverId != -1 { shownCoverId = -1; cover.image = ArtworkCache.placeholder }
        }
        if abs(volume.floatValue - player.volume) > 0.001 { volume.floatValue = player.volume }
    }

    // MARK: Search and Up Next

    private func showPopover(_ kind: String, anchor: NSView) {
        popoverKind = kind
        if !popover.isShown { popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY) }
    }

    func controlTextDidChange(_ obj: Notification) {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { popover.close(); return }
        results = TrackSearch.filter(store.tracks, query: q, limit: 60)
        list.set(results, empty: "No songs match “\(q)”")
        showPopover("search", anchor: search)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard popoverKind == "search", popover.isShown else { return false }
        switch sel {
        case #selector(NSResponder.moveDown(_:)): list.moveSelection(1); return true
        case #selector(NSResponder.moveUp(_:)): list.moveSelection(-1); return true
        case #selector(NSResponder.insertNewline(_:)): choose(max(0, list.selectedRow)); return true
        case #selector(NSResponder.cancelOperation(_:)): search.stringValue = ""; popover.close(); return true
        default: return false
        }
    }

    private func choose(_ i: Int) {
        if popoverKind == "search" {
            guard results.indices.contains(i) else { return }
            player.play(queue: results.compactMap(\.id), startAt: i)
            search.stringValue = ""
        } else {
            let up = player.upNextTracks
            guard up.indices.contains(i), let id = up[i].id else { return }
            player.removeFromUpNext(at: IndexSet(0...i))
            player.play(queue: [id], startAt: 0)
        }
        popover.close()
    }

    func toggleUpNext() {
        if popover.isShown, popoverKind == "upnext" { popover.close(); return }
        popover.close()
        reloadUpNext()
        showPopover("upnext", anchor: upNextButton)
    }

    private func reloadUpNext() { list.set(player.upNextTracks, empty: "Nothing in Up Next") }
    @objc private func upNextChanged() { if popover.isShown, popoverKind == "upnext" { reloadUpNext() } }

    /// For the snapshot tour: show a popover and return its window.
    var popoverWindow: NSWindow? { popover.contentViewController?.view.window }
    func demoSearch(_ text: String) { search.stringValue = text; controlTextDidChange(Notification(name: .init("x"))) }
    func demoUpNext() { toggleUpNext() }
    func demoPressPlay() { playButton.action?() }
    var demoState: String { "lcd=\(lcd.line1) | \(lcd.line2) play=\(playButton.glyph) prevEnabled=\(prevButton.isEnabled)" }
    func closePopover() { popover.close() }
}
