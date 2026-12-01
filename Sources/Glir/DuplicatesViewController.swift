import AppKit
import GlirCore

/// File ▸ Show Duplicates: songs that appear more than once, grouped, with the best-quality copy marked.
@MainActor
final class DuplicatesViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    let store: LibraryStore
    var onDone: (() -> Void)?
    private(set) var exact = false
    private(set) var groups: [[Track]] = []
    private enum Row { case header(String), track(Track, best: Bool) }
    private var rows: [Row] = []
    let table = StripedTableView()
    private let heading = NSTextField(labelWithString: "")
    private let summary = Theme.etchedLabel()
    private let removeExtras = NSButton(title: "Remove Extras…", target: nil, action: nil)
    private let removeSelected = NSButton(title: "Remove Selected…", target: nil, action: nil)
    private let doneButton = NSButton(title: "Done", target: nil, action: nil)

    private static let columns: [(id: String, title: String, width: CGFloat, align: NSTextAlignment)] = [
        ("title", "Name", 190, .left), ("artist", "Artist", 130, .left), ("album", "Album", 140, .left),
        ("duration", "Time", 55, .right), ("bitrate", "Bit Rate", 75, .right), ("size", "Size", 70, .right),
        ("art", "Art", 40, .center), ("kind", "Kind", 50, .left), ("keep", "", 90, .left),
    ]

    init(store: LibraryStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        heading.font = .boldSystemFont(ofSize: 12)
        heading.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        table.style = .plain
        table.rowHeight = 17
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.floatsGroupRows = false
        table.backgroundColor = .white
        table.gridColor = Theme.gridLine
        table.gridStyleMask = [.solidVerticalGridLineMask]
        for c in Self.columns {
            let col = NSTableColumn(identifier: .init(c.id))
            col.title = c.title; col.width = c.width; col.minWidth = 30
            col.headerCell.alignment = c.align
            table.addTableColumn(col)
        }
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        for (b, a) in [(removeExtras, #selector(removeExtrasClicked)), (removeSelected, #selector(removeSelectedClicked)), (doneButton, #selector(doneClicked))] {
            b.target = self; b.action = a; b.bezelStyle = .rounded
        }
        doneButton.keyEquivalent = "\r"
        let bar = NSStackView(views: [summary, NSView(), removeExtras, removeSelected, doneButton])
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 8, right: 12)
        root.addSubview(heading); root.addSubview(scroll); root.addSubview(bar)
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            heading.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        NotificationCenter.default.addObserver(self, selector: #selector(libraryChanged), name: .libraryChanged, object: nil)
    }

    func show(exact: Bool) {
        _ = view
        self.exact = exact
        reload()
    }

    @objc private func libraryChanged() { if view.superview != nil { reload() } }

    private func reload() {
        groups = DuplicateFinder.groups(store.tracks, exact: exact)
        rows = []
        for g in groups {
            let best = g[0]
            rows.append(.header("\(best.title) — \(best.artist.isEmpty ? "Unknown Artist" : best.artist)  (\(g.count) copies)"))
            for (i, t) in g.enumerated() { rows.append(.track(t, best: i == 0)) }
        }
        heading.stringValue = exact ? "Exact duplicates: same name, artist and album, and nearly the same length"
                                    : "Duplicates: songs with the same name and artist"
        let extras = groups.reduce(0) { $0 + $1.count - 1 }
        summary.stringValue = groups.isEmpty ? "No duplicates found." : "\(groups.count) song\(groups.count == 1 ? "" : "s") with duplicates, \(extras) extra cop\(extras == 1 ? "y" : "ies")"
        removeExtras.isEnabled = !groups.isEmpty
        removeSelected.isEnabled = !groups.isEmpty
        table.reloadData()
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { if case .header = rows[row] { return true } else { return false } }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { if case .track = rows[row] { return true } else { return false } }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { AquaRowView() }
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        if case .header = rows[row] { rowView.backgroundColor = NSColor(calibratedRed: 0.86, green: 0.89, blue: 0.94, alpha: 1) }
        else { rowView.backgroundColor = .white }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let tf = NSTextField(labelWithString: "")
        tf.font = .systemFont(ofSize: 11)
        tf.lineBreakMode = .byTruncatingTail
        switch rows[row] {
        case .header(let s):
            tf.stringValue = s
            tf.font = .boldSystemFont(ofSize: 11)
            return tf
        case .track(let t, let best):
            guard let id = tableColumn?.identifier.rawValue else { return nil }
            switch id {
            case "title": tf.stringValue = t.title
            case "artist": tf.stringValue = t.artist
            case "album": tf.stringValue = t.album
            case "duration": tf.stringValue = LCDView.format(t.duration); tf.alignment = .right
            case "bitrate": tf.stringValue = t.bitrate > 0 ? "\(t.bitrate) kbps" : ""; tf.alignment = .right
            case "size": tf.stringValue = ByteCountFormatter.string(fromByteCount: t.fileSize, countStyle: .file); tf.alignment = .right
            case "art": tf.stringValue = t.hasArtwork ? "✓" : "–"; tf.alignment = .center
            case "kind": tf.stringValue = t.fileExtension.uppercased()
            case "keep":
                tf.stringValue = best ? "Best copy" : "Extra"
                tf.textColor = best ? NSColor(calibratedRed: 0.1, green: 0.5, blue: 0.2, alpha: 1) : .secondaryLabelColor
                tf.font = best ? .boldSystemFont(ofSize: 11) : .systemFont(ofSize: 11)
            default: break
            }
            return tf
        }
    }

    // MARK: Removing

    private var selectedTracks: [Track] {
        table.selectedRowIndexes.compactMap { if case .track(let t, _) = rows[$0] { return t } else { return nil } }
    }

    /// Everything but the best copy of each group; limited to the groups the selection touches, if any.
    func extrasToRemove(limitedTo selection: [Track]) -> [Track] {
        let ids = Set(selection.compactMap(\.id))
        return groups.filter { ids.isEmpty || $0.contains { t in t.id.map(ids.contains) ?? false } }.flatMap { DuplicateFinder.extras(in: $0) }
    }

    /// The selected songs, never including the last remaining copy in a group.
    func selectedKeepingBest(_ selection: [Track]) -> [Track] {
        let ids = Set(selection.compactMap(\.id))
        return groups.flatMap { g -> [Track] in
            let chosen = g.filter { $0.id.map(ids.contains) ?? false }
            return chosen.count == g.count ? Array(chosen.dropFirst()) : chosen   // g[0] is the best copy
        }
    }

    @objc private func removeExtrasClicked() { confirmRemove(extrasToRemove(limitedTo: selectedTracks), note: "The best-quality copy of each song is kept.") }
    @objc private func removeSelectedClicked() {
        let sel = selectedTracks
        guard !sel.isEmpty else { NSSound.beep(); return }
        confirmRemove(selectedKeepingBest(sel), note: "If you selected every copy of a song, its best-quality copy is kept.")
    }
    @objc private func doneClicked() { onDone?() }

    private func confirmRemove(_ list: [Track], note: String) {
        let ids = list.compactMap(\.id)
        guard !ids.isEmpty else { NSSound.beep(); return }
        let a = NSAlert()
        a.messageText = ids.count == 1 ? "Remove 1 duplicate from your library?" : "Remove \(ids.count) duplicates from your library?"
        a.informativeText = note + " Do you want to move the files to the Trash, or keep them in your Glir folder?"
        a.addButton(withTitle: "Move to Trash")
        a.addButton(withTitle: "Keep Files")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: store.remove(ids: ids, moveFilesToTrash: true)
        case .alertSecondButtonReturn: store.remove(ids: ids, moveFilesToTrash: false)
        default: break
        }
    }
}
