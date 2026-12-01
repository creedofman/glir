import AppKit
import GlirCore

/// The strip above the song list for GENIUS rows: title, size, Refresh / Regenerate, Shuffle, Save as Playlist.
@MainActor
final class GeniusBarView: NSView {
    enum Mode { case genius, mix }
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    let sizePopup = NSPopUpButton()
    let playButton = NSButton(), shuffleButton = NSButton(), refreshButton = NSButton(), saveButton = NSButton()
    var onPlay: (() -> Void)?, onShuffle: (() -> Void)?, onRefresh: (() -> Void)?, onSave: (() -> Void)?
    var onSize: ((Int) -> Void)?
    private(set) var mode: Mode = .genius

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .boldSystemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingTail
        subtitle.font = .systemFont(ofSize: 10)
        subtitle.textColor = NSColor(white: 0.35, alpha: 1)
        subtitle.lineBreakMode = .byTruncatingTail
        let text = NSStackView(views: [title, subtitle])
        text.orientation = .vertical; text.alignment = .leading; text.spacing = 0
        sizePopup.controlSize = .small; sizePopup.font = .systemFont(ofSize: 11)
        sizePopup.addItems(withTitles: GeniusPlaylist.sizes.map { "\($0) songs" })
        sizePopup.target = self; sizePopup.action = #selector(sizeChanged)
        for (b, t, sym, sel) in [(playButton, "Play", "play.fill", #selector(play)), (shuffleButton, "Shuffle", "shuffle", #selector(shuffle)),
                                 (refreshButton, "Refresh", "arrow.clockwise", #selector(refresh)), (saveButton, "Save as Playlist", "plus.rectangle.on.rectangle", #selector(save))] {
            b.title = t; b.image = NSImage(systemSymbolName: sym, accessibilityDescription: t)
            b.imagePosition = .imageLeading
            b.bezelStyle = .texturedRounded; b.controlSize = .small; b.font = .systemFont(ofSize: 11)
            b.target = self; b.action = sel
        }
        let row = NSStackView(views: [text, NSView(), sizePopup, playButton, shuffleButton, refreshButton, saveButton])
        row.orientation = .horizontal; row.spacing = 6; row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 40),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSGradient(starting: NSColor(white: 0.96, alpha: 1), ending: NSColor(white: 0.86, alpha: 1))?.draw(in: bounds, angle: -90)
        NSColor(white: 0.62, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    func configure(mode: Mode, title t: String, subtitle s: String, count: Int?, hasSongs: Bool) {
        self.mode = mode
        title.stringValue = t; subtitle.stringValue = s
        sizePopup.isHidden = mode != .genius
        if let c = count, let i = GeniusPlaylist.sizes.firstIndex(of: c) { sizePopup.selectItem(at: i) }
        refreshButton.title = mode == .genius ? "Refresh" : "Regenerate"
        shuffleButton.isHidden = false
        saveButton.title = "Save as Playlist"
        for b in [playButton, shuffleButton, saveButton] { b.isEnabled = hasSongs }
        refreshButton.isEnabled = mode == .mix || hasSongs
    }

    @objc private func play() { onPlay?() }
    @objc private func shuffle() { onShuffle?() }
    @objc private func refresh() { onRefresh?() }
    @objc private func save() { onSave?() }
    @objc private func sizeChanged() { onSize?(GeniusPlaylist.sizes[max(0, sizePopup.indexOfSelectedItem)]) }
}

/// "Related" panel: library songs similar to the one playing. Click plays, drag adds to a playlist.
@MainActor
final class RelatedPanelController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    let store: LibraryStore
    let player: PlayerController
    private let table = StripedTableView()
    private let header = NSTextField(labelWithString: "Related")
    private let sub = NSTextField(labelWithString: "")
    private let empty = NSTextField(wrappingLabelWithString: "Play a song to see related songs from your library.")
    private(set) var items: [Track] = []
    private var seedId: Int64?
    var onClose: (() -> Void)?

    init(store: LibraryStore, player: PlayerController) {
        self.store = store; self.player = player
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = Theme.sourceListBackground.cgColor
        header.font = .boldSystemFont(ofSize: 10); header.textColor = NSColor(white: 0.40, alpha: 1)
        header.stringValue = "RELATED"
        sub.font = .systemFont(ofSize: 10); sub.textColor = NSColor(white: 0.35, alpha: 1)
        sub.lineBreakMode = .byTruncatingTail
        let close = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Hide Genius Sidebar")!,
                             target: self, action: #selector(closeClicked))
        close.isBordered = false; close.contentTintColor = NSColor(white: 0.45, alpha: 1)
        close.toolTip = "Hide Genius Sidebar"
        let col = NSTableColumn(identifier: .init("song")); col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 34
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.dataSource = self; table.delegate = self
        table.target = self; table.action = #selector(rowClicked)
        table.style = .plain
        table.allowsMultipleSelection = false
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let scroll = NSScrollView()
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        empty.font = .systemFont(ofSize: 11); empty.textColor = .secondaryLabelColor; empty.alignment = .center
        for v in [header, sub, close, scroll, empty] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            close.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            close.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            close.widthAnchor.constraint(equalToConstant: 16), close.heightAnchor.constraint(equalToConstant: 16),
            sub.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 1),
            sub.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            sub.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: sub.bottomAnchor, constant: 5),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: root.centerXAnchor), empty.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16), empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
        ])
        view = root
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(playerChanged), name: .playerStateChanged, object: nil)
        nc.addObserver(self, selector: #selector(libraryChanged), name: .libraryChanged, object: nil)
        update(force: true)
    }

    @objc private func closeClicked() { onClose?() }
    @objc private func playerChanged() { update(force: false) }
    @objc private func libraryChanged() { if items.isEmpty { update(force: true) } }

    /// Recomputes when the playing song changes (or when asked to).
    func update(force: Bool) {
        guard isViewLoaded else { return }
        let t = player.currentTrack
        if !force, t?.id == seedId { return }
        seedId = t?.id
        guard let t, Similarity.eligible(t) else {
            items = []; table.reloadData()
            empty.isHidden = false
            sub.stringValue = t.map { "“\($0.title)” has no related songs" } ?? ""
            return
        }
        items = store.genius.related(to: t, limit: 25)
        table.reloadData()
        empty.isHidden = true
        sub.stringValue = "to “\(t.title)”" + (t.artist.isEmpty ? "" : " — \(t.artist)")
        if items.isEmpty { empty.stringValue = "Nothing similar in your library yet."; empty.isHidden = false }
        let id = t.id
        store.genius.warmHints(for: t) { [weak self] in
            if let self, self.seedId == id { self.update(force: true) }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { AquaRowView() }
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        rowView.backgroundColor = row % 2 == 1 ? Theme.stripe : .white
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let t = items[row]
        let cell = NSTableCellView()
        let a = NSTextField(labelWithString: t.title), b = NSTextField(labelWithString: [t.artist, t.album].filter { !$0.isEmpty }.joined(separator: " — "))
        a.font = .systemFont(ofSize: 11, weight: .medium); b.font = .systemFont(ofSize: 10); b.textColor = .secondaryLabelColor
        for f in [a, b] { f.lineBreakMode = .byTruncatingTail; f.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(f) }
        NSLayoutConstraint.activate([
            a.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8), a.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            a.topAnchor.constraint(equalTo: cell.topAnchor, constant: 3),
            b.leadingAnchor.constraint(equalTo: a.leadingAnchor), b.trailingAnchor.constraint(equalTo: a.trailingAnchor),
            b.topAnchor.constraint(equalTo: a.bottomAnchor, constant: 0),
        ])
        return cell
    }

    @objc private func rowClicked() {
        let r = table.clickedRow
        guard items.indices.contains(r) else { return }
        player.play(queue: items.compactMap(\.id), startAt: r)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard items.indices.contains(row), let id = items[row].id else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(id), forType: .trackID)
        item.setString(store.url(for: items[row]).absoluteString, forType: .fileURL)
        return item
    }
}
