import AppKit
import GlirCore

/// A single-column list whose first row is "All …" (nil selection), used by the Column Browser and the browse views.
@MainActor
final class ItemListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    let table = StripedTableView()
    private let columnTitle: String
    private let plural: String
    private let unknown: String
    private(set) var items: [BrowseItem] = []
    private(set) var selection: String?
    private var updating = false
    var onSelect: ((String?) -> Void)?

    init(title: String, plural: String, unknown: String) {
        self.columnTitle = title; self.plural = plural; self.unknown = unknown
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let col = NSTableColumn(identifier: .init("item"))
        col.title = columnTitle
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.style = .plain
        table.rowHeight = 17
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.backgroundColor = .white
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        view = scroll
    }

    func set(items new: [BrowseItem], selection sel: String?) {
        updating = true
        items = new
        selection = sel
        table.reloadData()
        let row = sel.flatMap { s in items.firstIndex { $0.name == s } }.map { $0 + 1 } ?? 0
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
        updating = false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count + 1 }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { AquaRowView() }
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        rowView.backgroundColor = row % 2 == 1 ? Theme.stripe : .white
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = (tableView.makeView(withIdentifier: .init("itemCell"), owner: nil) as? NSTableCellView) ?? {
            let c = NSTableCellView()
            c.identifier = .init("itemCell")
            let tf = NSTextField(labelWithString: "")
            tf.font = .systemFont(ofSize: 11)
            tf.lineBreakMode = .byTruncatingTail
            tf.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(tf)
            c.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 6),
                tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        if row == 0 {
            cell.textField?.stringValue = "All (\(items.count) \(plural))"
            cell.textField?.font = .boldSystemFont(ofSize: 11)
        } else {
            let it = items[row - 1]
            cell.textField?.stringValue = it.name.isEmpty ? unknown : it.name
            cell.textField?.font = .systemFont(ofSize: 11)
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating else { return }
        let row = table.selectedRow
        guard row >= 0 else { return }
        selection = row == 0 ? nil : items[row - 1].name
        onSelect?(selection)
    }
}

// MARK: - Column Browser

/// iTunes' Column Browser: Genre | Artist | Album panes above the song list.
@MainActor
final class ColumnBrowserController: NSViewController {
    private let genres = ItemListController(title: "Genre", plural: "Genres", unknown: "Unknown Genre")
    private let artists = ItemListController(title: "Artist", plural: "Artists", unknown: "Unknown Artist")
    private let albums = ItemListController(title: "Album", plural: "Albums", unknown: "Unknown Album")
    private(set) var selection = ColumnBrowserSelection()
    private var base: [Track] = []
    private var didSplit = false
    var onChange: ((ColumnBrowserSelection) -> Void)?

    override func loadView() {
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        for c in [genres, artists, albums] { split.addArrangedSubview(c.view) }
        view = split
        genres.onSelect = { [weak self] g in self?.pick { $0.genre = g; $0.artist = nil; $0.album = nil } }
        artists.onSelect = { [weak self] a in self?.pick { $0.artist = a; $0.album = nil } }
        albums.onSelect = { [weak self] a in self?.pick { $0.album = a } }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !didSplit, view.bounds.width > 150, let split = view as? NSSplitView else { return }
        didSplit = true
        let w = view.bounds.width
        split.setPosition(w / 3, ofDividerAt: 0)
        split.setPosition(w * 2 / 3, ofDividerAt: 1)
    }

    private func pick(_ change: (inout ColumnBrowserSelection) -> Void) {
        change(&selection)
        refresh()
        onChange?(selection)
    }

    /// The songs the panes list (the source narrowed by search, before the browser's own filter).
    func setBase(_ tracks: [Track]) {
        base = tracks
        let n = selection.normalized(in: tracks)
        let changed = n != selection
        selection = n
        refresh()
        if changed { onChange?(selection) }
    }

    func setSelection(_ s: ColumnBrowserSelection) {
        selection = s.normalized(in: base)
        refresh()
        onChange?(selection)
    }

    private func refresh() {
        _ = view
        genres.set(items: selection.genres(in: base), selection: selection.genre)
        artists.set(items: selection.artists(in: base), selection: selection.artist)
        albums.set(items: selection.albums(in: base), selection: selection.album)
    }
}

// MARK: - Artists / Genres / Composers

/// A list of artists (genres, composers) on the left; the selected item's albums, Album List style, on the right.
@MainActor
final class BrowseController: NSViewController {
    let kind: BrowseKind
    let albumList = AlbumListController()
    private let list: ItemListController
    private var tracks: [Track] = []
    private var chosen: String?

    init(kind: BrowseKind) {
        self.kind = kind
        let single = String(kind.title.dropLast())
        list = ItemListController(title: single, plural: kind.title, unknown: kind.unknown)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(list.view)
        split.addArrangedSubview(albumList.view)
        list.view.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        list.view.widthAnchor.constraint(equalToConstant: 210).withPriority(.init(300)).isActive = true
        split.setHoldingPriority(.init(260), forSubviewAt: 0)
        view = split
        list.onSelect = { [weak self] name in
            guard let self else { return }
            self.chosen = name
            self.showAlbums()
        }
    }

    func show(_ all: [Track]) {
        _ = view
        tracks = all
        let items = LibraryBrowse.items(kind, in: all)
        if let c = chosen, !items.contains(where: { $0.name == c }) { chosen = nil }
        list.set(items: items, selection: chosen)
        showAlbums()
    }

    private func showAlbums() { albumList.show(LibraryBrowse.tracks(kind, item: chosen, in: tracks)) }
}
