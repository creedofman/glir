import AppKit
import GlirCore

enum Source: Equatable {
    case library
    case audiobooks
    case podcasts
    case playlist(Int64)
    case device(URL)
    case cd(URL)
    case shared(String)
    case radioFavorites
    case radioDirectory
    case genius
    case mix(String)
}

extension NSPasteboard.PasteboardType {
    static let trackID = NSPasteboard.PasteboardType("local.user.glir.track-id")
    static let playlistID = NSPasteboard.PasteboardType("local.user.glir.playlist-id")
}

final class SourceNode: NSObject {
    enum Kind: Equatable { case header, library, audiobooks, podcasts, playlist(Int64), device(URL), cd(URL), shared(String), radioFavorites, radioDirectory, genius, mix(String) }
    let kind: Kind
    var title: String
    var children: [SourceNode] = []
    var playlist: Playlist?
    var isFolder: Bool { playlist?.isFolder == true }
    var isSmart: Bool { playlist?.isSmart == true }
    init(_ kind: Kind, _ title: String) { self.kind = kind; self.title = title }
}

/// Classic row selection: blue gradient when active, gray when not.
final class AquaRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let r = bounds
        if isEmphasized {
            NSGradient(starting: Theme.selectionTop, ending: Theme.selection)?.draw(in: r, angle: -90)
            NSColor(white: 1, alpha: 0.25).setFill()
            NSRect(x: r.minX, y: r.minY, width: r.width, height: 1).fill()
        } else {
            Theme.selectionInactive.setFill()
            r.fill()
        }
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { isSelected && isEmphasized ? .emphasized : .normal }
}

@MainActor
final class SourceListController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    let store: LibraryStore
    let devices: DeviceManager
    let cds: CDManager
    var onSelect: ((Source) -> Void)?
    let outline = NSOutlineView()
    private let libraryHeader = SourceNode(.header, "LIBRARY")
    private let musicNode = SourceNode(.library, "Music")
    private let audiobooksNode = SourceNode(.audiobooks, "Audiobooks")
    private let podcastsNode = SourceNode(.podcasts, "Podcasts")
    private let playlistsHeader = SourceNode(.header, "PLAYLISTS")
    private let devicesHeader = SourceNode(.header, "DEVICES")
    private let sharedHeader = SourceNode(.header, "SHARED")
    private let radioHeader = SourceNode(.header, "RADIO")
    private let geniusHeader = SourceNode(.header, "GENIUS")
    private let geniusNode = SourceNode(.genius, "Genius")
    private var roots: [SourceNode] {
        var r = [libraryHeader, geniusHeader, radioHeader]
        if !sharedHeader.children.isEmpty { r.append(sharedHeader) }
        if !devicesHeader.children.isEmpty { r.append(devicesHeader) }
        r.append(playlistsHeader)
        return r
    }
    private(set) var selected: Source = .library
    var onEditSmart: ((Int64) -> Void)?
    /// Folders the user collapsed (everything else is expanded).
    private var collapsedFolders: Set<Int64> = []
    private var rebuilding = false

    init(store: LibraryStore, devices: DeviceManager, cds: CDManager) {
        self.store = store
        self.devices = devices
        self.cds = cds
        super.init(nibName: nil, bundle: nil)
        libraryHeader.children = [musicNode, audiobooksNode, podcastsNode]
        geniusHeader.children = [geniusNode]
        radioHeader.children = [SourceNode(.radioFavorites, "Favorites"), SourceNode(.radioDirectory, "Station Directory")]
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.sourceListBackground
        let col = NSTableColumn(identifier: .init("main"))
        col.resizingMask = .autoresizingMask
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.style = .plain
        outline.backgroundColor = Theme.sourceListBackground
        outline.rowHeight = 20
        outline.indentationPerLevel = 6
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.dataSource = self
        outline.delegate = self
        outline.floatsGroupRows = false
        outline.registerForDraggedTypes([.trackID, .trackIDList, .fileURL, .playlistID])
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        scroll.documentView = outline
        view = scroll
        NotificationCenter.default.addObserver(self, selector: #selector(playlistsChanged(_:)), name: .playlistsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(geniusChanged), name: .geniusChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(geniusChanged), name: .libraryChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(devicesChanged(_:)), name: .devicesChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cdsChanged), name: .cdsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cdUpdated(_:)), name: .cdUpdated, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sharedListChanged(_:)), name: .sharedChanged, object: nil)
        rebuild()
        outline.expandItem(nil, expandChildren: true)
        select(.library)
    }

    @objc private func playlistsChanged(_ n: Notification) {
        if n.userInfo?["contents"] != nil { return }   // membership change only
        rebuild()
    }

    /// Mixes appeared, vanished or were regenerated.
    @objc private func geniusChanged() {
        let mixes = store.genius.mixes
        let have = geniusHeader.children.compactMap { n -> String? in if case .mix(let k) = n.kind { return k + "|" + n.title } else { return nil } }
        if have != mixes.map({ $0.id + "|" + $0.title }) { rebuild() }
    }

    @objc private func devicesChanged(_ n: Notification) {
        if n.userInfo?["settingsOnly"] != nil { return }
        rebuild()
    }

    @objc private func cdsChanged() { rebuild() }

    /// A shared library appeared, vanished, or changed state.
    @objc private func sharedListChanged(_ n: Notification) {
        let ids = store.shared.libraries.map(\.id)
        let have = sharedHeader.children.compactMap { node -> String? in if case .shared(let i) = node.kind { return i } else { return nil } }
        if ids != have { rebuild(); return }
        for node in sharedHeader.children {   // retitle / refresh the busy marker
            if case .shared(let id) = node.kind, let lib = store.shared.library(id) {
                node.title = lib.name
                outline.reloadItem(node)
            }
        }
    }

    /// Retitle a disc's row when its album name becomes known.
    @objc private func cdUpdated(_ n: Notification) {
        guard let url = n.userInfo?["volume"] as? URL, let s = cds.session(url),
              let node = devicesHeader.children.first(where: { $0.kind == .cd(url) }) else { return }
        let title = cdTitle(s)
        if node.title != title { node.title = title; outline.reloadItem(node) }
    }

    private func cdTitle(_ s: CDSession) -> String {
        s.album.album.isEmpty || s.album.album == "Unknown Album" ? s.cd.name : s.album.album
    }

    private func rebuild() {
        func nodes(_ parent: Int64?) -> [SourceNode] {
            PlaylistResolver.children(of: parent, in: store.playlists).map { p in
                let n = SourceNode(.playlist(p.id!), p.name)
                n.playlist = p
                if p.isFolder { n.children = nodes(p.id) }
                return n
            }
        }
        rebuilding = true
        defer { rebuilding = false }
        geniusHeader.children = [geniusNode] + store.genius.mixes.map { SourceNode(.mix($0.id), $0.title) }
        sharedHeader.children = store.shared.libraries.map { SourceNode(.shared($0.id), $0.name) }
        playlistsHeader.children = nodes(nil)
        devicesHeader.children = cds.orderedVolumes.compactMap { url in cds.session(url).map { SourceNode(.cd(url), cdTitle($0)) } }
            + devices.devices.map { SourceNode(.device($0.volume), $0.displayName) }
        outline.reloadData()
        expandAll(playlistsHeader.children)
        for h in roots { outline.expandItem(h) }
        // keep selection (or fall back to library if the playlist/device vanished)
        switch selected {
        case .playlist(let id) where !store.playlists.contains(where: { $0.id == id }): select(.library)
        case .device(let url) where devices.device(at: url) == nil: select(.library)
        case .cd(let url) where cds.session(url) == nil: select(.library)
        case .shared(let id) where store.shared.library(id) == nil: select(.library)
        case .mix(let k) where store.genius.mix(k) == nil: select(.genius)
        default: select(selected, notify: false)
        }
    }

    private func expandAll(_ nodes: [SourceNode]) {
        for n in nodes where n.isFolder {
            if case .playlist(let id) = n.kind, !collapsedFolders.contains(id) {
                expandAll(n.children)   // children first isn't needed; expansion is by item
            }
        }
        for n in nodes where n.isFolder {
            if case .playlist(let id) = n.kind, !collapsedFolders.contains(id) { outline.expandItem(n) }
        }
    }

    func outlineViewItemDidExpand(_ n: Notification) {
        guard !rebuilding, let node = n.userInfo?["NSObject"] as? SourceNode, case .playlist(let id) = node.kind else { return }
        collapsedFolders.remove(id)
    }
    func outlineViewItemDidCollapse(_ n: Notification) {
        guard !rebuilding, let node = n.userInfo?["NSObject"] as? SourceNode, case .playlist(let id) = node.kind else { return }
        collapsedFolders.insert(id)
    }

    private func findNode(_ id: Int64, in nodes: [SourceNode]) -> SourceNode? {
        for n in nodes {
            if n.kind == .playlist(id) { return n }
            if let f = findNode(id, in: n.children) { return f }
        }
        return nil
    }

    func select(_ s: Source, notify: Bool = true) {
        let node: SourceNode? = {
            switch s {
            case .library: return musicNode
            case .audiobooks: return audiobooksNode
            case .podcasts: return podcastsNode
            case .playlist(let id): return findNode(id, in: playlistsHeader.children)
            case .device(let url): return devicesHeader.children.first { $0.kind == .device(url) }
            case .cd(let url): return devicesHeader.children.first { $0.kind == .cd(url) }
            case .shared(let id): return sharedHeader.children.first { $0.kind == .shared(id) }
            case .radioFavorites: return radioHeader.children.first { $0.kind == .radioFavorites }
            case .radioDirectory: return radioHeader.children.first { $0.kind == .radioDirectory }
            case .genius: return geniusNode
            case .mix(let k): return geniusHeader.children.first { $0.kind == .mix(k) }
            }
        }()
        guard let node else { return }
        // reveal the row if it sits inside a collapsed folder
        if case .playlist(let id) = s, let p = store.playlist(id) {
            var parent = p.parentId
            while let pid = parent, let pn = findNode(pid, in: playlistsHeader.children) {
                collapsedFolders.remove(pid); outline.expandItem(pn)
                parent = store.playlist(pid)?.parentId
            }
        }
        let row = outline.row(forItem: node)
        if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) }
        selected = s
        if notify { onSelect?(s) }
    }

    func beginRename(playlist id: Int64) {
        select(.playlist(id))
        guard let node = findNode(id, in: playlistsHeader.children) else { return }
        let row = outline.row(forItem: node)
        if row >= 0 { outline.editColumn(0, row: row, with: nil, select: true) }
    }

    // MARK: Data source

    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? SourceNode)?.children.count ?? roots.count
    }
    func outlineView(_ o: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? SourceNode)?.children[index] ?? roots[index]
    }
    func outlineView(_ o: NSOutlineView, isItemExpandable item: Any) -> Bool {
        let n = item as! SourceNode
        return n.kind == .header || n.isFolder
    }
    func outlineView(_ o: NSOutlineView, isGroupItem item: Any) -> Bool { (item as! SourceNode).kind == .header }
    func outlineView(_ o: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as! SourceNode).kind != .header }
    func outlineView(_ o: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { (item as! SourceNode).isFolder }
    func outlineView(_ o: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { AquaRowView() }
    func outlineView(_ o: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        (item as! SourceNode).kind == .header ? 22 : 20
    }

    func outlineView(_ o: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let node = item as! SourceNode
        let cell = NSTableCellView()
        let tf = NSTextField(labelWithString: node.title)
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.lineBreakMode = .byTruncatingTail
        cell.addSubview(tf)
        cell.textField = tf
        if node.kind == .header {
            tf.font = .boldSystemFont(ofSize: 10)
            tf.textColor = NSColor(white: 0.40, alpha: 1)
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                tf.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -3),
            ])
            return cell
        }
        var symbol = node.kind == .library ? "music.note" : "music.note.list"
        if node.isFolder { symbol = "folder" }
        if node.isSmart { symbol = "gearshape" }
        if case .device = node.kind { symbol = NSImage(systemSymbolName: "ipod", accessibilityDescription: nil) != nil ? "ipod" : "externaldrive.fill" }
        if case .cd = node.kind { symbol = "opticaldisc" }
        if node.kind == .audiobooks { symbol = "book.closed" }
        if node.kind == .podcasts { symbol = "dot.radiowaves.left.and.right" }
        if node.kind == .genius { symbol = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil) != nil ? "wand.and.stars" : "sparkles" }
        if case .mix = node.kind { symbol = "sparkles" }
        if node.kind == .radioFavorites { symbol = "star" }
        if node.kind == .radioDirectory { symbol = "antenna.radiowaves.left.and.right" }
        if case .shared(let sid) = node.kind {
            symbol = store.shared.library(sid)?.state == .connected ? "music.note.house.fill" : "music.note.house"
            if NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil { symbol = "network" }
        }
        let iv = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.contentTintColor = node.kind == .library ? Theme.selection : NSColor(white: 0.35, alpha: 1)
        cell.addSubview(iv)
        cell.imageView = iv
        tf.font = .systemFont(ofSize: 11)
        if case .playlist = node.kind {
            tf.isEditable = true
            tf.delegate = self
        }
        if case .device(let url) = node.kind, devices.device(at: url)?.isSetUp == true {
            tf.isEditable = true
            tf.delegate = self
        }
        var trailing = cell.trailingAnchor
        var ejectURL: URL?
        var busy = false
        if node.isSmart, case .playlist(let pid) = node.kind {
            let gear = NSButton(image: NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: "Edit Smart Playlist")!,
                                target: self, action: #selector(gearClicked(_:)))
            gear.isBordered = false
            gear.toolTip = "Edit Smart Playlist…"
            gear.translatesAutoresizingMaskIntoConstraints = false
            gear.contentTintColor = NSColor(white: 0.3, alpha: 1)
            gear.tag = Int(pid)
            cell.addSubview(gear)
            NSLayoutConstraint.activate([
                gear.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                gear.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                gear.widthAnchor.constraint(equalToConstant: 16),
            ])
            trailing = gear.leadingAnchor
        }
        if case .device(let url) = node.kind { ejectURL = url; busy = devices.syncingVolume == url }
        if case .cd(let url) = node.kind { ejectURL = url; busy = cds.session(url)?.isRipping ?? false }
        if let url = ejectURL {
            let b = NSButton(image: NSImage(systemSymbolName: busy ? "arrow.triangle.2.circlepath" : "eject.fill",
                                            accessibilityDescription: busy ? "Syncing" : "Eject")!,
                             target: self, action: #selector(ejectClicked(_:)))
            b.isBordered = false
            b.toolTip = busy ? "Syncing…" : "Eject"
            b.translatesAutoresizingMaskIntoConstraints = false
            b.contentTintColor = NSColor(white: 0.3, alpha: 1)
            b.identifier = .init(url.path)
            cell.addSubview(b)
            NSLayoutConstraint.activate([
                b.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                b.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                b.widthAnchor.constraint(equalToConstant: 16),
            ])
            trailing = b.leadingAnchor
        }
        NSLayoutConstraint.activate([
            iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 16),
            tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 4),
            tf.trailingAnchor.constraint(equalTo: trailing, constant: -4),
            tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard let node = outline.item(atRow: outline.selectedRow) as? SourceNode else { return }
        switch node.kind {
        case .library: selected = .library
        case .audiobooks: selected = .audiobooks
        case .podcasts: selected = .podcasts
        case .playlist(let id): selected = .playlist(id)
        case .device(let url): selected = .device(url)
        case .cd(let url): selected = .cd(url)
        case .shared(let id): selected = .shared(id)
        case .radioFavorites: selected = .radioFavorites
        case .radioDirectory: selected = .radioDirectory
        case .genius: selected = .genius
        case .mix(let k): selected = .mix(k)
        case .header: return
        }
        onSelect?(selected)
    }

    @objc private func gearClicked(_ b: NSButton) { onEditSmart?(Int64(b.tag)) }
    @objc private func editSmartMenu() { if let id = clickedPlaylist() { onEditSmart?(id) } }

    @objc private func ejectClicked(_ b: NSButton) {
        guard let path = b.identifier?.rawValue else { return }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        if cds.session(url) != nil { cds.eject(url) } else { devices.eject(url) }
    }

    // MARK: Rename / delete

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let tf = obj.object as? NSTextField else { return }
        let row = outline.row(for: tf)
        guard row >= 0, let node = outline.item(atRow: row) as? SourceNode else { return }
        let name = tf.stringValue.trimmingCharacters(in: .whitespaces)
        if name.isEmpty || name == node.title { tf.stringValue = node.title; return }
        switch node.kind {
        case .playlist(let id): store.renamePlaylist(id, to: name)
        case .device(let url): devices.rename(url, to: name)
        default: break
        }
    }

    func beginRename(device url: URL) {
        guard let node = devicesHeader.children.first(where: { $0.kind == .device(url) }) else { return }
        let row = outline.row(forItem: node)
        if row >= 0 { outline.editColumn(0, row: row, with: nil, select: true) }
    }

    @objc private func renameDeviceMenu(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { beginRename(device: url) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        guard let node = outline.item(atRow: row) as? SourceNode else { return }
        switch node.kind {
        case .playlist:
            if node.isSmart { menu.addItem(withTitle: "Edit Smart Playlist…", action: #selector(editSmartMenu), keyEquivalent: "").target = self }
            menu.addItem(withTitle: "Rename", action: #selector(renameClicked), keyEquivalent: "").target = self
            menu.addItem(withTitle: node.isFolder ? "Delete Folder" : "Delete Playlist", action: #selector(deleteClicked), keyEquivalent: "").target = self
        case .genius:
            menu.addItem(withTitle: "Refresh", action: #selector(geniusRefreshMenu), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Save as Playlist…", action: #selector(geniusSaveMenu), keyEquivalent: "").target = self
        case .mix(let k):
            let play = menu.addItem(withTitle: "Play", action: #selector(mixPlayMenu(_:)), keyEquivalent: "")
            play.target = self; play.representedObject = (k, false)
            let sh = menu.addItem(withTitle: "Shuffle", action: #selector(mixPlayMenu(_:)), keyEquivalent: "")
            sh.target = self; sh.representedObject = (k, true)
            menu.addItem(.separator())
            menu.addItem(withTitle: "Regenerate Mixes", action: #selector(mixRegenerateMenu), keyEquivalent: "").target = self
        case .cd(let url):
            let imp = menu.addItem(withTitle: "Import CD", action: #selector(importCDMenu(_:)), keyEquivalent: "")
            imp.target = self
            imp.representedObject = url
            let ej = menu.addItem(withTitle: "Eject", action: #selector(ejectCDMenu(_:)), keyEquivalent: "")
            ej.target = self
            ej.representedObject = url
        case .shared(let id):
            let connected = store.shared.library(id)?.state == .connected
            let c = menu.addItem(withTitle: connected ? "Refresh" : "Connect", action: #selector(sharedConnectMenu(_:)), keyEquivalent: "")
            c.target = self; c.representedObject = id
            if connected {
                let d = menu.addItem(withTitle: "Disconnect", action: #selector(sharedDisconnectMenu(_:)), keyEquivalent: "")
                d.target = self; d.representedObject = id
            }
        case .device(let url):
            guard devices.device(at: url)?.isSetUp == true else { return }
            let sync = menu.addItem(withTitle: devices.syncingVolume == url ? "Cancel Sync" : "Sync",
                                    action: #selector(syncMenu(_:)), keyEquivalent: "")
            sync.target = self
            sync.representedObject = url
            let rn = menu.addItem(withTitle: "Rename", action: #selector(renameDeviceMenu(_:)), keyEquivalent: "")
            rn.target = self
            rn.representedObject = url
            let ej = menu.addItem(withTitle: "Eject", action: #selector(ejectMenu(_:)), keyEquivalent: "")
            ej.target = self
            ej.representedObject = url
        default: break
        }
    }

    var onGeniusSave: (() -> Void)?
    var onMixPlay: ((String, Bool) -> Void)?
    @objc private func geniusRefreshMenu() { store.genius.refresh() }
    @objc private func geniusSaveMenu() { onGeniusSave?() }
    @objc private func mixPlayMenu(_ item: NSMenuItem) { if let (k, sh) = item.representedObject as? (String, Bool) { onMixPlay?(k, sh) } }
    @objc private func mixRegenerateMenu() { store.genius.regenerateMixes() }

    @objc private func sharedConnectMenu(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        store.shared.connect(id)
    }
    @objc private func sharedDisconnectMenu(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { store.shared.disconnect(id) }
    }

    @objc private func syncMenu(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        if devices.syncingVolume == url { devices.cancelSync() } else { devices.sync(url) }
    }

    @objc private func importCDMenu(_ item: NSMenuItem) { if let url = item.representedObject as? URL { cds.rip(url) } }
    @objc private func ejectCDMenu(_ item: NSMenuItem) { if let url = item.representedObject as? URL { cds.eject(url) } }

    @objc private func ejectMenu(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { devices.eject(url) }
    }

    private func clickedPlaylist() -> Int64? {
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        guard let node = outline.item(atRow: row) as? SourceNode, case .playlist(let id) = node.kind else { return nil }
        return id
    }

    @objc func renameClicked() {
        if let id = clickedPlaylist() { beginRename(playlist: id) }
    }

    @objc func deleteClicked() {
        guard let id = clickedPlaylist(), let p = store.playlists.first(where: { $0.id == id }) else { return }
        let a = NSAlert()
        a.messageText = p.isFolder ? "Delete the folder “\(p.name)” and everything in it?" : "Delete the playlist “\(p.name)”?"
        a.informativeText = "The songs stay in your library."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { store.deletePlaylist(id) }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { deleteClicked() } else { super.keyDown(with: event) }
    }

    // MARK: Drags

    func outlineView(_ o: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? SourceNode, case .playlist(let id) = node.kind else { return nil }
        let pi = NSPasteboardItem()
        pi.setString(String(id), forType: .playlistID)
        return pi
    }

    private func draggedPlaylistId(_ pb: NSPasteboard) -> Int64? {
        pb.pasteboardItems?.lazy.compactMap { $0.string(forType: .playlistID) }.compactMap { Int64($0) }.first
    }

    // MARK: Drops

    func outlineView(_ o: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard let node = item as? SourceNode else { return [] }
        let types = info.draggingPasteboard.types ?? []
        let hasTracks = types.contains(.trackID) || types.contains(.trackIDList)
        if types.contains(.playlistID) {   // a playlist or folder being dragged
            guard let dragged = draggedPlaylistId(info.draggingPasteboard) else { return [] }
            switch node.kind {
            case .playlist(let target) where node.isFolder:
                guard PlaylistResolver.canMove(dragged, toParent: target, in: store.playlists) else { return [] }
                o.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
                return .move
            case .header where node === playlistsHeader:
                o.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
                return .move
            case .device(let url):
                guard devices.device(at: url)?.isSetUp == true else { return [] }
                o.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
                return .copy
            default: return []
            }
        }
        switch node.kind {
        case .audiobooks:   // files → import as audiobooks; songs → mark them as audiobooks
            if hasTracks, droppedTrackIds(info.draggingPasteboard).contains(where: { $0 < 0 }) { return [] }
            o.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .copy
        case .shared, .radioFavorites, .radioDirectory, .genius, .mix: return []
        case .playlist:
            guard !node.isFolder, !node.isSmart else { return [] }   // only hand-made playlists take songs
            o.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .copy
        case .library:
            if hasTracks { return droppedTrackIds(info.draggingPasteboard).allSatisfy { $0 < 0 } ? copyDrop(o, node) : [] }   // shared songs are copied; own songs are already here
            o.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .copy
        case .cd, .podcasts: return []
        case .device(let url):
            guard hasTracks, devices.device(at: url)?.isSetUp == true, !droppedTrackIds(info.draggingPasteboard).contains(where: { $0 < 0 }) else { return [] }
            o.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .copy
        case .header:
            if node === playlistsHeader {   // drop on "PLAYLISTS" → new playlist
                o.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
                return .copy
            }
            return []
        }
    }

    private func copyDrop(_ o: NSOutlineView, _ node: SourceNode) -> NSDragOperation {
        o.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .copy
    }

    func outlineView(_ o: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let node = item as? SourceNode else { return false }
        let pb = info.draggingPasteboard
        if let dragged = draggedPlaylistId(pb) {
            switch node.kind {
            case .playlist(let target): return store.movePlaylist(dragged, toParent: target)
            case .header: return store.movePlaylist(dragged, toParent: nil)
            case .device(let url):   // a smart playlist / folder dropped on a device → its current songs
                let ids = store.trackIds(inPlaylist: dragged)
                guard !ids.isEmpty else { return false }
                devices.addManually(ids, to: url)
                return true
            default: return false
            }
        }
        let ids = droppedTrackIds(pb)
        let urls = ids.isEmpty ? (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []) : []
        var target: Int64?
        switch node.kind {
        case .audiobooks:
            if !ids.isEmpty {
                var e = TrackEdit(); e.mediaKind = MediaKind.audiobook
                store.applyEdit(e, to: ids.compactMap { store.tracksById[$0] })
                return true
            }
            if !urls.isEmpty { store.importURLs(urls, kind: .audiobook); return true }
            return false
        case .shared, .radioFavorites, .radioDirectory, .genius, .mix: return false
        case .playlist(let id): target = id
        case .header: target = store.createPlaylist(name: "untitled playlist")?.id
        case .library: break
        case .device(let url):
            guard !ids.isEmpty else { return false }
            devices.addManually(ids, to: url)
            return true
        case .cd, .podcasts: return false
        }
        if !ids.isEmpty, ids.allSatisfy({ $0 < 0 }) { store.shared.copyToLibrary(ids, addTo: target); return true }   // songs from a shared library
        if !ids.isEmpty, let t = target { store.add(ids, toPlaylist: t); return true }
        if !urls.isEmpty { store.importURLs(urls, addTo: target); return true }
        return false
    }
}
