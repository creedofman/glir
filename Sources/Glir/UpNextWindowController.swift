import AppKit
import GlirCore

private extension NSPasteboard.PasteboardType {
    static let upNextRow = NSPasteboard.PasteboardType("local.alex.glir.upnextrow")
}

/// Controls ▸ Show Up Next: the explicit queue, with drag-to-reorder and remove.
@MainActor
final class UpNextWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: LibraryStore
    private let player: PlayerController
    private let table = StripedTableView()
    private let nowPlaying = NSTextField(labelWithString: "")
    private let empty = NSTextField(labelWithString: "Nothing in Up Next.\nUse Play Next or Add to Up Next on a song.")
    private var rows: [Track] = []

    init(store: LibraryStore, player: PlayerController) {
        self.store = store
        self.player = player
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 420),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        w.title = "Up Next"
        w.isFloatingPanel = true
        w.hidesOnDeactivate = false
        w.setFrameAutosaveName("GlirUpNext")
        super.init(window: w)
        build()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(refresh), name: .upNextChanged, object: nil)
        nc.addObserver(self, selector: #selector(refresh), name: .playerStateChanged, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    func toggle() {
        if window?.isVisible == true { window?.orderOut(nil) } else { refresh(); showWindow(nil) }
    }

    private func build() {
        let col = NSTableColumn(identifier: .init("song"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 32
        table.style = .plain
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([.upNextRow])
        table.draggingDestinationFeedbackStyle = .gap
        table.onDelete = { [weak self] in self?.removeSelected() }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder

        nowPlaying.font = .systemFont(ofSize: 11)
        nowPlaying.textColor = .secondaryLabelColor
        nowPlaying.lineBreakMode = .byTruncatingTail
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        empty.maximumNumberOfLines = 2
        let clear = NSButton(title: "Clear", target: self, action: #selector(clearAll))
        clear.bezelStyle = .rounded
        clear.controlSize = .small
        let bar = NSStackView(views: [nowPlaying, clear])
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        nowPlaying.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let root = NSView()
        for v in [bar, scroll, empty] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor), bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: root.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        window!.contentView = root
        refresh()
    }

    @objc private func refresh() {
        rows = player.upNextTracks
        table.reloadData()
        empty.isHidden = !rows.isEmpty
        if let t = player.currentTrack { nowPlaying.stringValue = "Now playing: \(t.title)" } else { nowPlaying.stringValue = "Nothing playing" }
    }

    @objc private func clearAll() { player.clearUpNext() }

    private func removeSelected() {
        let sel = table.selectedRowIndexes
        if !sel.isEmpty { player.removeFromUpNext(at: sel) }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let t = rows[row]
        let cell = NSTableCellView()
        let title = NSTextField(labelWithString: t.title)
        title.font = .systemFont(ofSize: 12)
        let sub = NSTextField(labelWithString: [t.artist, t.album].filter { !$0.isEmpty }.joined(separator: " — "))
        sub.font = .systemFont(ofSize: 10)
        sub.textColor = .secondaryLabelColor
        let time = NSTextField(labelWithString: LCDView.format(t.duration))
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        time.textColor = .secondaryLabelColor
        let remove = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove")!,
                              target: self, action: #selector(removeRow(_:)))
        remove.isBordered = false
        remove.tag = row
        let text = NSStackView(views: [title, sub])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        let h = NSStackView(views: [text, time, remove])
        h.spacing = 8
        text.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        h.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(h)
        NSLayoutConstraint.activate([
            h.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            h.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            h.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    @objc private func removeRow(_ sender: NSButton) { player.removeFromUpNext(at: IndexSet(integer: sender.tag)) }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: .upNextRow)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === table else { return [] }
        tableView.setDropRow(row, dropOperation: .above)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let from = IndexSet((info.draggingPasteboard.pasteboardItems ?? []).compactMap {
            $0.string(forType: .upNextRow).flatMap { Int($0) }
        })
        guard !from.isEmpty else { return false }
        player.moveUpNext(from: from, to: row)
        return true
    }
}
