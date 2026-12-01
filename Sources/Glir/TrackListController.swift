import AppKit
import GlirCore

/// NSTableView with the classic white/blue stripes running through the empty area too,
/// and iTunes keyboard behaviour (Space = play/pause, Return = play, Delete = remove).
final class StripedTableView: NSTableView {
    var onSpace: (() -> Void)?
    var onReturn: (() -> Void)?
    var onDelete: (() -> Void)?

    override func drawBackground(inClipRect clipRect: NSRect) {
        NSColor.white.setFill()
        clipRect.fill()
        let step = rowHeight + intercellSpacing.height
        guard step > 0 else { return }
        Theme.stripe.setFill()
        var i = Int(floor(clipRect.minY / step))
        while CGFloat(i) * step < clipRect.maxY {
            if i % 2 == 1 { NSRect(x: clipRect.minX, y: CGFloat(i) * step, width: clipRect.width, height: step).fill() }
            i += 1
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49: onSpace?()
        case 36, 76: onReturn?()
        case 51, 117: onDelete?()
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        return super.menu(for: event)
    }
}

@MainActor
final class TrackListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let store: LibraryStore
    let player: PlayerController
    let table = StripedTableView()
    var onStatusChange: ((String) -> Void)?
    var onGetInfo: (() -> Void)?
    var onLookUp: (() -> Void)?
    var onIdentify: (() -> Void)?
    /// Called after every reload with the filtered, sorted list (drives the album views).
    var onDisplayedChange: (([Track]) -> Void)?
    var onGetArtwork: (() -> Void)?

    private(set) var displayed: [Track] = []
    private var unfilteredCount = 0
    var source: Source = .library {
        didSet {
            guard source != oldValue else { return }
            applyingSort = true
            table.sortDescriptors = isPlaylist ? playlistSort : librarySort
            applyingSort = false
            reload(keepSelection: false)
            table.scrollRowToVisible(0)
        }
    }
    var searchText = "" { didSet { reload(keepSelection: true) } }
    private var librarySort = [NSSortDescriptor(key: "artist", ascending: true)]
    private var playlistSort: [NSSortDescriptor] = []
    private var applyingSort = false
    private var isPlaylist: Bool { if case .playlist = source { return true } else { return false } }

    struct ColumnSpec { let id: String; let title: String; let width: CGFloat; let align: NSTextAlignment; let sortable: Bool }
    static let columns: [ColumnSpec] = [
        .init(id: "playing", title: "", width: 18, align: .center, sortable: false),
        .init(id: "enabled", title: "", width: 20, align: .center, sortable: false),
        .init(id: "title", title: "Name", width: 230, align: .left, sortable: true),
        .init(id: "duration", title: "Time", width: 50, align: .right, sortable: true),
        .init(id: "artist", title: "Artist", width: 170, align: .left, sortable: true),
        .init(id: "album", title: "Album", width: 190, align: .left, sortable: true),
        .init(id: "trackNumber", title: "Track #", width: 55, align: .right, sortable: true),
        .init(id: "genre", title: "Genre", width: 90, align: .left, sortable: true),
        .init(id: "year", title: "Year", width: 45, align: .right, sortable: true),
        .init(id: "rating", title: "My Rating", width: 75, align: .left, sortable: true),
        .init(id: "playCount", title: "Play Count", width: 70, align: .right, sortable: true),
        .init(id: "skipCount", title: "Skips", width: 50, align: .right, sortable: true),
        .init(id: "bitrate", title: "Bit Rate", width: 70, align: .right, sortable: true),
        .init(id: "dateAdded", title: "Date Added", width: 120, align: .left, sortable: true),
    ]
    static let hiddenByDefault: Set<String> = ["trackNumber", "bitrate", "dateAdded", "skipCount"]

    init(store: LibraryStore, player: PlayerController) {
        self.store = store
        self.player = player
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        table.style = .plain
        table.rowHeight = 17
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.gridStyleMask = [.solidVerticalGridLineMask]
        table.gridColor = Theme.gridLine
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .white
        for spec in Self.columns {
            let c = NSTableColumn(identifier: .init(spec.id))
            c.title = spec.title
            c.width = spec.width
            c.minWidth = spec.id == "playing" || spec.id == "enabled" ? spec.width : 30
            if spec.id == "playing" || spec.id == "enabled" { c.maxWidth = spec.width; c.resizingMask = [] }
            c.headerCell.alignment = spec.align
            c.isHidden = Self.hiddenByDefault.contains(spec.id)
            if spec.sortable { c.sortDescriptorPrototype = NSSortDescriptor(key: spec.id, ascending: true) }
            table.addTableColumn(c)
        }
        table.autosaveName = "GlirTrackTable"
        table.autosaveTableColumns = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(playClicked)
        table.registerForDraggedTypes([.trackID, .trackIDList, .fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.onSpace = { [weak self] in self?.player.togglePlayPause() }
        table.onReturn = { [weak self] in self?.playClicked() }
        table.onDelete = { [weak self] in self?.removeSelected() }

        let headerMenu = NSMenu()
        headerMenu.delegate = self
        table.headerView?.menu = headerMenu
        let rowMenu = NSMenu()
        rowMenu.delegate = self
        table.menu = rowMenu

        scroll.documentView = table
        view = scroll
        table.sortDescriptors = librarySort

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(libraryChanged), name: .libraryChanged, object: nil)
        nc.addObserver(self, selector: #selector(playlistsChanged(_:)), name: .playlistsChanged, object: nil)
        nc.addObserver(self, selector: #selector(playerChanged), name: .playerStateChanged, object: nil)
        reload(keepSelection: false)
    }

    // MARK: Data

    @objc private func libraryChanged() { reload(keepSelection: true) }
    @objc private func playlistsChanged(_ n: Notification) {
        if case .playlist(let id) = source, (n.userInfo?["contents"] as? Int64) == id { reload(keepSelection: true) }
    }
    @objc private func playerChanged() {
        guard !displayed.isEmpty, let col = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "playing" }) else { return }
        table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<displayed.count), columnIndexes: [col])
    }

    func reload(keepSelection: Bool) {
        let selectedIds = keepSelection ? Set(selectedTracks().compactMap(\.id)) : []
        var list: [Track]
        switch source {
        case .library: list = store.tracks.filter { $0.mediaKind == MediaKind.music }
        case .audiobooks: list = store.tracks.filter(\.isAudiobook)
        case .playlist(let id): list = store.tracks(inPlaylist: id)
        case .device, .cd: list = []
        }
        unfilteredCount = list.count
        let terms = searchText.split(separator: " ").map(String.init)
        if !terms.isEmpty {
            list = list.filter { t in
                let hay = [t.title, t.artist, t.album, t.albumArtist, t.genre, t.composer].joined(separator: " ")
                return terms.allSatisfy { hay.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }
        }
        let sorts = table.sortDescriptors
        if !sorts.isEmpty {
            list.sort { a, b in
                for sd in sorts {
                    let r = Self.compare(a, b, key: sd.key ?? "")
                    if r != .orderedSame { return sd.ascending ? r == .orderedAscending : r == .orderedDescending }
                }
                return false
            }
        }
        displayed = list
        table.reloadData()
        if !selectedIds.isEmpty {
            let rows = IndexSet(displayed.indices.filter { selectedIds.contains(displayed[$0].id ?? -1) })
            table.selectRowIndexes(rows, byExtendingSelection: false)
        }
        updateStatus()
        onDisplayedChange?(displayed)
    }

    static func sortName(_ s: String) -> String {
        let l = s.lowercased()
        for p in ["the ", "a ", "an "] where l.hasPrefix(p) { return String(s.dropFirst(p.count)) }
        return s
    }

    static func cmp(_ a: String, _ b: String) -> ComparisonResult {
        if a.isEmpty != b.isEmpty { return a.isEmpty ? .orderedDescending : .orderedAscending }   // blanks last
        return a.localizedStandardCompare(b)
    }
    static func cmp<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }

    /// iTunes-style: sorting by artist groups albums, then disc/track order within each album.
    static func compare(_ a: Track, _ b: Track, key: String) -> ComparisonResult {
        func albumOrder() -> ComparisonResult {
            var r = cmp(sortName(a.album), sortName(b.album)); if r != .orderedSame { return r }
            r = cmp(a.discNumber ?? 1, b.discNumber ?? 1); if r != .orderedSame { return r }
            r = cmp(a.trackNumber ?? 0, b.trackNumber ?? 0); if r != .orderedSame { return r }
            return cmp(a.title, b.title)
        }
        switch key {
        case "title": return cmp(sortName(a.title), sortName(b.title))
        case "artist":
            let r = cmp(sortName(a.effectiveAlbumArtist), sortName(b.effectiveAlbumArtist))
            return r != .orderedSame ? r : albumOrder()
        case "album":
            let r = albumOrder()
            return r
        case "duration": return cmp(a.duration, b.duration)
        case "trackNumber": return cmp(a.trackNumber ?? 0, b.trackNumber ?? 0)
        case "genre": let r = cmp(a.genre, b.genre); return r != .orderedSame ? r : compare(a, b, key: "artist")
        case "year": let r = cmp(a.year ?? 0, b.year ?? 0); return r != .orderedSame ? r : compare(a, b, key: "artist")
        case "rating": return cmp(a.rating, b.rating)
        case "playCount": return cmp(a.playCount, b.playCount)
        case "skipCount": return cmp(a.skipCount, b.skipCount)
        case "bitrate": return cmp(a.bitrate, b.bitrate)
        case "dateAdded": return cmp(a.dateAdded, b.dateAdded)
        default: return .orderedSame
        }
    }

    var displayedTracks: [Track] { displayed }

    func selectedTracks() -> [Track] {
        table.selectedRowIndexes.compactMap { displayed.indices.contains($0) ? displayed[$0] : nil }
    }

    private func targetRows() -> IndexSet {
        let clicked = table.clickedRow
        if clicked >= 0, !table.selectedRowIndexes.contains(clicked) { return [clicked] }
        return table.selectedRowIndexes
    }

    func updateStatus() {
        let list = selectedTracks().count > 1 ? selectedTracks() : displayed
        let n = list.count
        let secs = list.reduce(0) { $0 + $1.duration }
        let bytes = list.reduce(Int64(0)) { $0 + $1.fileSize }
        let time: String
        if secs >= 86400 { time = String(format: "%.1f days", secs / 86400) }
        else if secs >= 3600 { time = String(format: "%.1f hours", secs / 3600) }
        else { time = "\(Int(secs / 60)) minutes" }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        onStatusChange?(n == 0 ? "" : "\(n.formatted()) song\(n == 1 ? "" : "s"), \(time), \(size)")
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { displayed.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { AquaRowView() }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        rowView.backgroundColor = row % 2 == 1 ? Theme.stripe : .white
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, displayed.indices.contains(row) else { return nil }
        let t = displayed[row]
        let id = col.identifier.rawValue
        if id == "enabled" {
            let b = (tableView.makeView(withIdentifier: col.identifier, owner: nil) as? NSButton) ?? {
                let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleEnabled(_:)))
                b.identifier = col.identifier
                b.controlSize = .small
                return b
            }()
            b.state = t.enabled ? .on : .off
            b.tag = row
            return b
        }
        if id == "playing" {
            let iv = (tableView.makeView(withIdentifier: col.identifier, owner: nil) as? NSImageView) ?? {
                let iv = NSImageView()
                iv.identifier = col.identifier
                iv.contentTintColor = NSColor(white: 0.2, alpha: 1)
                return iv
            }()
            iv.image = t.id == player.currentTrackId
                ? NSImage(systemSymbolName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill", accessibilityDescription: nil)
                : nil
            return iv
        }
        let cell = (tableView.makeView(withIdentifier: col.identifier, owner: nil) as? NSTableCellView) ?? {
            let c = NSTableCellView()
            c.identifier = col.identifier
            let tf = NSTextField(labelWithString: "")
            tf.font = .systemFont(ofSize: 11)
            tf.lineBreakMode = .byTruncatingTail
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.alignment = Self.columns.first { $0.id == id }?.align ?? .left
            c.addSubview(tf)
            c.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 4),
                tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        cell.textField?.stringValue = Self.text(for: t, column: id)
        cell.textField?.textColor = t.enabled ? .labelColor : .secondaryLabelColor
        return cell
    }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short; return f
    }()

    static func text(for t: Track, column: String) -> String {
        switch column {
        case "title": return t.title
        case "duration": return LCDView.format(t.duration)
        case "artist": return t.artist
        case "album": return t.album
        case "trackNumber":
            guard let n = t.trackNumber else { return "" }
            return t.trackCount.map { "\(n) of \($0)" } ?? "\(n)"
        case "genre": return t.genre
        case "year": return t.year.map(String.init) ?? ""
        case "rating": return String(repeating: "★", count: t.rating / 20)
        case "playCount": return t.playCount > 0 ? "\(t.playCount)" : ""
        case "skipCount": return t.skipCount > 0 ? "\(t.skipCount)" : ""
        case "bitrate": return t.bitrate > 0 ? "\(t.bitrate) kbps" : ""
        case "dateAdded": return dateFormatter.string(from: t.dateAdded)
        default: return ""
        }
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !applyingSort else { return }
        if isPlaylist { playlistSort = tableView.sortDescriptors } else { librarySort = tableView.sortDescriptors }
        reload(keepSelection: true)
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateStatus() }

    @objc private func toggleEnabled(_ sender: NSButton) {
        guard displayed.indices.contains(sender.tag) else { return }
        var t = displayed[sender.tag]
        t.enabled = sender.state == .on
        store.update(t)
    }

    // MARK: Actions

    @objc func playClicked() {
        let row = table.clickedRow >= 0 ? table.clickedRow : (table.selectedRowIndexes.first ?? 0)
        guard displayed.indices.contains(row) else { return }
        player.play(queue: displayed.compactMap(\.id), startAt: row)
    }

    /// Queue for the Play button when nothing is loaded: selection (or top of list).
    func currentQueue() -> ([Int64], Int)? {
        guard !displayed.isEmpty else { return nil }
        return (displayed.compactMap(\.id), table.selectedRowIndexes.first ?? 0)
    }

    @objc func delete(_ sender: Any?) { removeSelected() }

    @objc private func getInfoClicked() { onGetInfo?() }
    @objc private func lookUpClicked() { onLookUp?() }
    @objc private func identifyClicked() { onIdentify?() }
    @objc private func artworkClicked() { onGetArtwork?() }

    /// For Get Info's Previous/Next: moves the selection and returns the new track.
    func neighbor(of id: Int64, delta: Int) -> Track? {
        guard let i = displayed.firstIndex(where: { $0.id == id }) else { return nil }
        let j = i + delta
        guard displayed.indices.contains(j) else { NSSound.beep(); return nil }
        table.selectRowIndexes([j], byExtendingSelection: false)
        table.scrollRowToVisible(j)
        return displayed[j]
    }

    func removeSelected() {
        let rows = targetRows()
        let ids = rows.compactMap { displayed.indices.contains($0) ? displayed[$0].id : nil }
        guard !ids.isEmpty else { return }
        switch source {
        case .playlist(let pid):
            let removing = Set(rows)
            let remaining = store.tracks(inPlaylist: pid).compactMap(\.id)
            // remove by occurrence when unsorted/unfiltered (duplicates allowed), else by id
            if table.sortDescriptors.isEmpty && searchText.isEmpty {
                store.setTracks(remaining.enumerated().filter { !removing.contains($0.offset) }.map(\.element), inPlaylist: pid)
            } else {
                let idSet = Set(ids)
                store.setTracks(remaining.filter { !idSet.contains($0) }, inPlaylist: pid)
            }
        case .library, .audiobooks:
            let a = NSAlert()
            a.messageText = ids.count == 1 ? "Remove “\(displayed[rows.first!].title)” from your library?"
                                           : "Remove \(ids.count) songs from your library?"
            a.informativeText = "They'll also be removed from any playlists. Do you want to move the files to the Trash, or keep them in your Glir folder?"
            a.addButton(withTitle: "Move to Trash")
            a.addButton(withTitle: "Keep Files")
            a.addButton(withTitle: "Cancel")
            switch a.runModal() {
            case .alertFirstButtonReturn: store.remove(ids: ids, moveFilesToTrash: true)
            case .alertSecondButtonReturn: store.remove(ids: ids, moveFilesToTrash: false)
            default: break
            }
        case .device, .cd: break
        }
    }

    @objc private func playNextClicked() { player.playNext(selectedTracks().compactMap(\.id)) }
    @objc private func addToUpNextClicked() { player.addToUpNext(selectedTracks().compactMap(\.id)) }

    @objc func showInFinder() {
        let urls = targetRows().compactMap { displayed.indices.contains($0) ? store.url(for: displayed[$0]) : nil }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func newPlaylistFromSelection() -> Int64? {
        let ids = selectedTracks().compactMap(\.id)
        return store.createPlaylist(name: "untitled playlist", trackIds: ids)?.id
    }

    @objc private func addToPlaylist(_ item: NSMenuItem) {
        let ids = targetRows().compactMap { displayed.indices.contains($0) ? displayed[$0].id : nil }
        store.add(ids, toPlaylist: Int64(item.tag))
    }

    @objc private func setRating(_ item: NSMenuItem) {
        var e = TrackEdit()
        e.rating = item.tag * 20
        store.applyEdit(e, to: targetRows().compactMap { displayed.indices.contains($0) ? displayed[$0] : nil })
    }

    @objc private func toggleKind(_ item: NSMenuItem) {
        guard let kind = item.representedObject as? String else { return }
        var e = TrackEdit(); e.mediaKind = kind
        store.applyEdit(e, to: targetRows().compactMap { displayed.indices.contains($0) ? displayed[$0] : nil })
    }

    @objc private func toggleColumn(_ item: NSMenuItem) {
        guard let c = item.representedObject as? NSTableColumn else { return }
        c.isHidden.toggle()
    }

    // MARK: Menus

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === table.headerView?.menu {
            for c in table.tableColumns where !c.title.isEmpty {
                let i = menu.addItem(withTitle: c.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = c
                i.state = c.isHidden ? .off : .on
            }
            return
        }
        guard !targetRows().isEmpty else { return }
        menu.addItem(withTitle: "Play", action: #selector(playClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Play Next", action: #selector(playNextClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Add to Up Next", action: #selector(addToUpNextClicked), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Get Info", action: #selector(getInfoClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Look Up Online…", action: #selector(lookUpClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Identify by Sound…", action: #selector(identifyClicked), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Get Album Artwork", action: #selector(artworkClicked), keyEquivalent: "").target = self
        let addTo = NSMenuItem(title: "Add to Playlist", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for p in store.playlists {
            let i = sub.addItem(withTitle: p.name, action: #selector(addToPlaylist(_:)), keyEquivalent: "")
            i.target = self
            i.tag = Int(p.id!)
        }
        if store.playlists.isEmpty { sub.addItem(withTitle: "No Playlists", action: nil, keyEquivalent: "") }
        addTo.submenu = sub
        menu.addItem(addTo)
        let rating = NSMenuItem(title: "My Rating", action: nil, keyEquivalent: "")
        let rs = NSMenu()
        for n in 0...5 {
            let i = rs.addItem(withTitle: n == 0 ? "None" : String(repeating: "★", count: n),
                               action: #selector(setRating(_:)), keyEquivalent: "")
            i.target = self
            i.tag = n
        }
        rating.submenu = rs
        menu.addItem(rating)
        let targets = targetRows().compactMap { displayed.indices.contains($0) ? displayed[$0] : nil }
        let allBooks = !targets.isEmpty && targets.allSatisfy(\.isAudiobook)
        let kind = menu.addItem(withTitle: allBooks ? "Mark as Music" : "Mark as Audiobook", action: #selector(toggleKind(_:)), keyEquivalent: "")
        kind.target = self
        kind.representedObject = allBooks ? MediaKind.music : MediaKind.audiobook
        menu.addItem(.separator())
        menu.addItem(withTitle: "Show in Finder", action: #selector(showInFinder), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: isPlaylist ? "Remove from Playlist" : "Remove from Library…",
                     action: #selector(delete(_:)), keyEquivalent: "").target = self
    }

    // MARK: Drag & drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard displayed.indices.contains(row), let id = displayed[row].id else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(id), forType: .trackID)
        item.setString(store.url(for: displayed[row]).absoluteString, forType: .fileURL)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        let fromSelf = (info.draggingSource as? NSTableView) === table
        let types = info.draggingPasteboard.types ?? []
        let hasTracks = types.contains(.trackID) || types.contains(.trackIDList)
        if fromSelf {
            // reorder: only in an unsorted, unfiltered playlist
            guard isPlaylist, table.sortDescriptors.isEmpty, searchText.isEmpty else { return [] }
            tableView.setDropRow(row, dropOperation: .above)
            return .move
        }
        if hasTracks { return isPlaylist ? .copy : [] }
        tableView.setDropRow(-1, dropOperation: .on)   // whole-table highlight for file imports
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let pb = info.draggingPasteboard
        let ids = droppedTrackIds(pb)
        let fromSelf = (info.draggingSource as? NSTableView) === table
        if fromSelf, case .playlist(let pid) = source {
            let moving = table.selectedRowIndexes
            var order = displayed.compactMap(\.id)
            let movingIds = moving.map { order[$0] }
            let insertAt = row - moving.filter { $0 < row }.count
            for i in moving.reversed() { order.remove(at: i) }
            order.insert(contentsOf: movingIds, at: max(0, min(insertAt, order.count)))
            store.setTracks(order, inPlaylist: pid)
            return true
        }
        if !ids.isEmpty, case .playlist(let pid) = source { store.add(ids, toPlaylist: pid); return true }
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        switch source {
        case .playlist(let pid): store.importURLs(urls, addTo: pid)
        case .audiobooks: store.importURLs(urls, kind: .audiobook)
        default: store.importURLs(urls)
        }
        return true
    }
}
