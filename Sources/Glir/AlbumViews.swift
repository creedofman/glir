import AppKit
import CryptoKit
import GlirCore

extension Notification.Name {
    static let artworkLoaded = Notification.Name("GlirArtworkLoaded")   // userInfo: key
}

// MARK: - Album grouping

struct AlbumGroup {
    let key: String
    let title: String
    let artist: String
    let year: Int?
    let genre: String
    let tracks: [Track]
    var duration: Double { tracks.reduce(0) { $0 + $1.duration } }

    /// Groups tracks into albums, in order of first appearance (so the list's sort decides album order),
    /// with each album's tracks in disc/track order.
    static func make(_ list: [Track]) -> [AlbumGroup] {
        var order: [String] = []
        var map: [String: [Track]] = [:]
        for t in list {
            let k = albumKey(t)
            if map[k] == nil { order.append(k) }
            map[k, default: []].append(t)
        }
        return order.map { k in
            let ts = map[k]!.sorted {
                ($0.discNumber ?? 1, $0.trackNumber ?? 0, $0.title) < ($1.discNumber ?? 1, $1.trackNumber ?? 0, $1.title)
            }
            let f = ts[0]
            return AlbumGroup(key: k, title: f.album.isEmpty ? "Unknown Album" : f.album,
                              artist: f.effectiveAlbumArtist.isEmpty ? "Unknown Artist" : f.effectiveAlbumArtist,
                              year: ts.compactMap(\.year).max(), genre: f.genre, tracks: ts)
        }
    }
}

// MARK: - Artwork cache

/// Album cover thumbnails: memory → disk cache (~/Music/Glir/Artwork Cache) → read from the files.
@MainActor
final class ArtworkCache {
    static let shared = ArtworkCache()
    static let size: CGFloat = 320
    private var memory: [String: NSImage] = [:]
    private var missing = Set<String>()
    private var pending = Set<String>()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .utility
        return q
    }()
    var urlFor: ((Track) -> URL)?
    /// Cover art of songs from shared libraries (loaded over the network, off the main thread).
    nonisolated(unsafe) static var remoteArtwork: ((Track) -> Data?)?

    private init() {
        NotificationCenter.default.addObserver(forName: .libraryChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.memory.removeAll(); self?.missing.removeAll() }   // disk cache revalidates
        }
    }

    static let placeholder: NSImage = {
        let s = NSSize(width: 320, height: 320)
        return NSImage(size: s, flipped: false) { r in
            NSGradient(starting: NSColor(white: 0.93, alpha: 1), ending: NSColor(white: 0.80, alpha: 1))?.draw(in: r, angle: -90)
            let cfg = NSImage.SymbolConfiguration(pointSize: 110, weight: .ultraLight)
                .applying(.init(paletteColors: [NSColor(white: 0.62, alpha: 1)]))
            if let note = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
                let ns = note.size
                note.draw(in: NSRect(x: (s.width - ns.width) / 2, y: (s.height - ns.height) / 2, width: ns.width, height: ns.height))
            }
            return true
        }
    }()

    private static var diskFolder: URL { LibraryPaths.root.appendingPathComponent("Artwork Cache", isDirectory: true) }

    private static func fileName(_ key: String) -> String {
        Insecure.SHA1.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    /// Returns the cover if it's ready; otherwise starts loading it and posts `.artworkLoaded` when done.
    func image(for group: AlbumGroup) -> NSImage? {
        if let i = memory[group.key] { return i }
        if missing.contains(group.key) || pending.contains(group.key) { return nil }
        guard let urlFor, let source = group.tracks.first(where: \.hasArtwork) else { missing.insert(group.key); return nil }
        pending.insert(group.key)
        let key = group.key
        let url = urlFor(source)
        let stamp = group.tracks.map(\.dateModified).max() ?? .distantPast
        let disk = Self.diskFolder.appendingPathComponent(Self.fileName(key))
        queue.addOperation {
            var data: Data?
            if let attrs = try? FileManager.default.attributesOfItem(atPath: disk.path),
               let m = attrs[.modificationDate] as? Date, m >= stamp {
                data = try? Data(contentsOf: disk)
            }
            if data == nil, source.id ?? 0 < 0, let remote = Self.remoteArtwork?(source) {
                data = ArtworkResizer.deviceJPEG(remote, maxPixels: Int(Self.size)) ?? remote
            }
            if data == nil, source.id ?? 0 >= 0, let full = ArtworkReader.artwork(url) {
                data = ArtworkResizer.deviceJPEG(full, maxPixels: Int(Self.size)) ?? full
                try? FileManager.default.createDirectory(at: Self.diskFolder, withIntermediateDirectories: true)
                try? data?.write(to: disk)
            }
            let image = data.flatMap { NSImage(data: $0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.pending.remove(key)
                    if let image { self.memory[key] = image } else { self.missing.insert(key) }
                    NotificationCenter.default.post(name: .artworkLoaded, object: nil, userInfo: ["key": key])
                }
            }
        }
        return nil
    }
}

// MARK: - Shared behaviour

/// What the album views need from the window: playback, context menus, and drag support.
@MainActor
protocol AlbumViewHost: AnyObject {
    var player: PlayerController { get }
    func trackMenu(for tracks: [Track]) -> NSMenu
    func selectionChanged()
    func albumRating(for group: AlbumGroup) -> AlbumRating.Value
    func setAlbumRating(_ rating: Int, for group: AlbumGroup)
}

func pasteboardItems(for tracks: [Track]) -> [NSPasteboardItem] {
    tracks.compactMap { t in
        guard let id = t.id else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(id), forType: .trackID)
        return item
    }
}

// MARK: - Album List (iTunes "Album List" view)

/// Each album is a section: cover on the left, its songs on the right.
@MainActor
final class AlbumListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    weak var host: AlbumViewHost?
    private let table = AlbumTable()
    private(set) var groups: [AlbumGroup] = []
    private(set) var selectedIds = Set<Int64>()
    private var anchor: Int64?
    static let cover: CGFloat = 168
    static let rowH: CGFloat = 19

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        let col = NSTableColumn(identifier: .init("album"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.backgroundColor = .white
        table.gridStyleMask = []
        table.dataSource = self
        table.delegate = self
        table.owner = self
        scroll.documentView = table
        view = scroll
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(artworkLoaded(_:)), name: .artworkLoaded, object: nil)
        nc.addObserver(self, selector: #selector(redrawAll), name: .playerStateChanged, object: nil)
    }

    func show(_ tracks: [Track]) {
        groups = AlbumGroup.make(tracks)
        let ids = Set(tracks.compactMap(\.id))
        selectedIds = selectedIds.intersection(ids)
        table.reloadData()
    }

    func selectedTracks() -> [Track] {
        groups.flatMap(\.tracks).filter { selectedIds.contains($0.id ?? -1) }
    }

    var allTracksInOrder: [Track] { groups.flatMap(\.tracks) }

    @objc private func artworkLoaded(_ n: Notification) {
        guard let key = n.userInfo?["key"] as? String, let row = groups.firstIndex(where: { $0.key == key }) else { return }
        (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? AlbumSectionView)?.refreshCover()
    }

    @objc func redrawAll() {
        table.enumerateAvailableRowViews { rv, _ in rv.subviews.forEach { ($0 as? AlbumSectionView)?.needsDisplayAll() } }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { groups.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let n = CGFloat(groups[row].tracks.count)
        return max(Self.cover + 44, 64 + n * Self.rowH + 18)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let v = (tableView.makeView(withIdentifier: .init("section"), owner: nil) as? AlbumSectionView) ?? {
            let v = AlbumSectionView()
            v.identifier = .init("section")
            return v
        }()
        v.controller = self
        v.configure(groups[row], alternate: row % 2 == 1)
        return v
    }

    // selection & actions (called by the section views)

    func click(_ t: Track, in group: AlbumGroup, modifiers: NSEvent.ModifierFlags) {
        guard let id = t.id else { return }
        if modifiers.contains(.command) {
            if selectedIds.contains(id) { selectedIds.remove(id) } else { selectedIds.insert(id) }
        } else if modifiers.contains(.shift), let a = anchor {
            let flat = allTracksInOrder.compactMap(\.id)
            if let i = flat.firstIndex(of: a), let j = flat.firstIndex(of: id) {
                selectedIds = Set(flat[min(i, j)...max(i, j)])
            }
        } else {
            selectedIds = [id]
        }
        anchor = id
        redrawAll()
        host?.selectionChanged()
    }

    func selectAlbum(_ g: AlbumGroup) {
        selectedIds = Set(g.tracks.compactMap(\.id))
        redrawAll()
        host?.selectionChanged()
    }

    func play(_ g: AlbumGroup, from t: Track?) {
        let ids = g.tracks.compactMap(\.id)
        let start = t.flatMap { tr in ids.firstIndex(of: tr.id ?? -1) } ?? 0
        host?.player.play(queue: ids, startAt: start)
    }

    func menu(for g: AlbumGroup, track: Track?) -> NSMenu? {
        if let t = track, let id = t.id, !selectedIds.contains(id) { selectedIds = [id]; redrawAll() }
        if track == nil, !g.tracks.allSatisfy({ selectedIds.contains($0.id ?? -1) }) { selectAlbum(g) }
        return host?.trackMenu(for: selectedTracks())
    }

    /// Queue for Play when nothing is loaded: the first selected song's album, or the whole view.
    func currentQueue() -> ([Int64], Int)? {
        let all = allTracksInOrder.compactMap(\.id)
        guard !all.isEmpty else { return nil }
        let start = selectedIds.isEmpty ? 0 : (all.firstIndex { selectedIds.contains($0) } ?? 0)
        return (all, start)
    }

    /// Space plays/pauses, Return plays the selection. Returns false for keys it doesn't handle.
    func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 49: host?.player.togglePlayPause(); return true
        case 36, 76:
            if let t = selectedTracks().first, let g = groups.first(where: { $0.key == albumKey(t) }) { play(g, from: t) }
            return true
        default: return false
        }
    }

    func focus() { view.window?.makeFirstResponder(table) }

    func selectEverything() {
        selectedIds = Set(allTracksInOrder.compactMap(\.id))
        redrawAll()
        host?.selectionChanged()
    }
}

/// The album list's table: forwards Select All and the play keys to its controller
/// (rows are albums, so the table's own row selection isn't used).
final class AlbumTable: NSTableView {
    weak var owner: AlbumListController?
    override func selectAll(_ sender: Any?) { MainActor.assumeIsolated { owner?.selectEverything() } }
    override func keyDown(with event: NSEvent) {
        if MainActor.assumeIsolated({ owner?.handleKey(event) ?? false }) { return }
        super.keyDown(with: event)
    }
}

/// One album section: cover, title block, and a self-drawn track list.
final class AlbumSectionView: NSTableCellView, NSDraggingSource {
    weak var controller: AlbumListController?
    private(set) var group: AlbumGroup?
    private var alternate = false
    private let coverView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")
    private let ratingView = StarRatingView()
    private var dragStart: NSPoint?
    private var dragTrack: Track?

    override init(frame: NSRect) {
        super.init(frame: frame)
        coverView.imageScaling = .scaleProportionallyUpOrDown
        coverView.wantsLayer = true
        coverView.shadow = {
            let s = NSShadow(); s.shadowBlurRadius = 5; s.shadowOffset = NSSize(width: 0, height: -2)
            s.shadowColor = NSColor(white: 0, alpha: 0.35); return s
        }()
        titleLabel.font = .boldSystemFont(ofSize: 14)
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = NSColor(white: 0.35, alpha: 1)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        infoLabel.font = .systemFont(ofSize: 10)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.alignment = .center
        ratingView.onChange = { [weak self] r in
            guard let self, let g = self.group, let c = self.controller else { return }
            MainActor.assumeIsolated { c.host?.setAlbumRating(r, for: g) }
        }
        for v in [coverView, titleLabel, subtitleLabel, infoLabel, ratingView] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let c = AlbumListController.cover
        NSLayoutConstraint.activate([
            coverView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            coverView.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            coverView.widthAnchor.constraint(equalToConstant: c),
            coverView.heightAnchor.constraint(equalToConstant: c),
            infoLabel.topAnchor.constraint(equalTo: coverView.bottomAnchor, constant: 6),
            infoLabel.centerXAnchor.constraint(equalTo: coverView.centerXAnchor),
            infoLabel.widthAnchor.constraint(equalToConstant: c),
            titleLabel.leadingAnchor.constraint(equalTo: coverView.trailingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            ratingView.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor, constant: -2),
            ratingView.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 0),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func configure(_ g: AlbumGroup, alternate: Bool) {
        group = g
        self.alternate = alternate
        titleLabel.stringValue = g.title
        subtitleLabel.stringValue = [g.artist, g.year.map(String.init), g.genre.isEmpty ? nil : g.genre]
            .compactMap { $0 }.joined(separator: "  ·  ")
        let n = g.tracks.count
        infoLabel.stringValue = "\(n) \(g.tracks.first?.isAudiobook == true ? "part" : "song")\(n == 1 ? "" : "s"), \(Int((g.duration / 60).rounded())) min"
        refreshCover()
        if let c = controller, let v = MainActor.assumeIsolated({ c.host?.albumRating(for: g) }) {
            ratingView.rating = v.rating
            ratingView.isComputed = v.isComputed
        }
        needsDisplay = true
    }

    func refreshCover() {
        guard let g = group else { return }
        coverView.image = MainActor.assumeIsolated { ArtworkCache.shared.image(for: g) } ?? ArtworkCache.placeholder
    }

    func needsDisplayAll() { needsDisplay = true }

    private var tracksOrigin: NSPoint { NSPoint(x: AlbumListController.cover + 38, y: 70) }

    private func rowRect(_ i: Int) -> NSRect {
        NSRect(x: tracksOrigin.x, y: tracksOrigin.y + CGFloat(i) * AlbumListController.rowH,
               width: bounds.width - tracksOrigin.x - 16, height: AlbumListController.rowH)
    }

    override func draw(_ dirtyRect: NSRect) {
        (alternate ? NSColor(calibratedWhite: 0.975, alpha: 1) : NSColor.white).setFill()
        bounds.fill()
        NSColor(white: 0.86, alpha: 1).setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        guard let g = group, let c = controller else { return }
        let playing = MainActor.assumeIsolated { c.host?.player.currentTrackId }
        let isPlaying = MainActor.assumeIsolated { c.host?.player.isPlaying ?? false }
        let numAttr: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                                                      .foregroundColor: NSColor.secondaryLabelColor]
        let multiDisc = Set(g.tracks.map { $0.discNumber ?? 1 }).count > 1
        for (i, t) in g.tracks.enumerated() {
            let r = rowRect(i)
            guard r.intersects(dirtyRect) else { continue }
            let selected = MainActor.assumeIsolated { c.selectedIds.contains(t.id ?? -1) }
            if selected {
                NSGradient(starting: Theme.selectionTop, ending: Theme.selection)?.draw(in: r, angle: -90)
            } else if i % 2 == 1 {
                Theme.stripe.setFill(); r.fill()
            }
            let fg: NSColor = selected ? .white : (t.enabled ? .labelColor : .secondaryLabelColor)
            let textAttr: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: fg]
            var na = numAttr; if selected { na[.foregroundColor] = NSColor.white }
            let num = t.trackNumber.map { multiDisc ? "\(t.discNumber ?? 1)-\($0)" : "\($0)" } ?? ""
            let ns = (num as NSString).size(withAttributes: na)
            (num as NSString).draw(at: NSPoint(x: r.minX + 28 - ns.width, y: r.minY + 2), withAttributes: na)
            if t.id == playing {
                let sym = NSImage(systemSymbolName: isPlaying ? "speaker.wave.2.fill" : "speaker.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 10, weight: .regular).applying(.init(paletteColors: [fg])))
                sym?.draw(in: NSRect(x: r.minX + 34, y: r.minY + 3, width: 14, height: 12))
            }
            let time = LCDView.format(t.duration)
            let ts = (time as NSString).size(withAttributes: na)
            (time as NSString).draw(at: NSPoint(x: r.maxX - 8 - ts.width, y: r.minY + 2), withAttributes: na)
            var title = t.title
            if t.artist != g.artist && !t.artist.isEmpty { title += "  —  " + t.artist }
            let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
            var ta = textAttr; ta[.paragraphStyle] = para
            (title as NSString).draw(in: NSRect(x: r.minX + 52, y: r.minY + 1, width: r.width - 52 - ts.width - 20, height: r.height),
                                     withAttributes: ta)
            if t.rating > 0 {
                let stars = String(repeating: "★", count: t.rating / 20)
                var sa = na; sa[.font] = NSFont.systemFont(ofSize: 10)
                let ss = (stars as NSString).size(withAttributes: sa)
                (stars as NSString).draw(at: NSPoint(x: r.maxX - 8 - ts.width - 14 - ss.width, y: r.minY + 3), withAttributes: sa)
            }
        }
    }

    private func hit(_ p: NSPoint) -> (Track?, onCover: Bool) {
        guard let g = group else { return (nil, false) }
        if coverView.frame.insetBy(dx: -4, dy: -4).contains(p) { return (nil, true) }
        for (i, t) in g.tracks.enumerated() where rowRect(i).contains(p) { return (t, false) }
        return (nil, false)
    }

    override func mouseDown(with event: NSEvent) {
        guard let g = group, let c = controller else { return }
        MainActor.assumeIsolated { c.focus() }
        let p = convert(event.locationInWindow, from: nil)
        let (t, onCover) = hit(p)
        MainActor.assumeIsolated {
            if let t {
                if event.clickCount == 2 { c.play(g, from: t) } else { c.click(t, in: g, modifiers: event.modifierFlags) }
            } else if onCover {
                if event.clickCount == 2 { c.play(g, from: nil) } else { c.selectAlbum(g) }
            }
        }
        dragStart = p
        dragTrack = t
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let c = controller else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        dragStart = nil
        let tracks = MainActor.assumeIsolated { c.selectedTracks() }
        let items = pasteboardItems(for: tracks).map { item -> NSDraggingItem in
            let d = NSDraggingItem(pasteboardWriter: item)
            d.setDraggingFrame(NSRect(x: p.x, y: p.y, width: 40, height: 40), contents: coverView.image)
            return d
        }
        guard !items.isEmpty else { return }
        beginDraggingSession(with: items, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let g = group, let c = controller else { return nil }
        let (t, onCover) = hit(convert(event.locationInWindow, from: nil))
        guard t != nil || onCover else { return nil }
        return MainActor.assumeIsolated { c.menu(for: g, track: t) }
    }
}

// MARK: - Grid

/// A wall of album covers. Click selects an album; double-click plays it.
@MainActor
final class AlbumGridController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    weak var host: AlbumViewHost?
    private let collection = GridCollectionView()
    private(set) var groups: [AlbumGroup] = []

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 176, height: 226)
        layout.minimumInteritemSpacing = 14
        layout.minimumLineSpacing = 18
        layout.sectionInset = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        collection.collectionViewLayout = layout
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.backgroundColors = [NSColor(calibratedWhite: 0.97, alpha: 1)]
        collection.register(AlbumGridItem.self, forItemWithIdentifier: AlbumGridItem.id)
        collection.dataSource = self
        collection.delegate = self
        collection.setDraggingSourceOperationMask(.copy, forLocal: false)
        collection.owner = self
        scroll.documentView = collection
        view = scroll
        NotificationCenter.default.addObserver(self, selector: #selector(artworkLoaded(_:)), name: .artworkLoaded, object: nil)
    }

    func show(_ tracks: [Track]) {
        let selectedKeys = Set(collection.selectionIndexPaths.compactMap { groups.indices.contains($0.item) ? groups[$0.item].key : nil })
        groups = AlbumGroup.make(tracks)
        collection.reloadData()
        let keep = Set(groups.indices.filter { selectedKeys.contains(groups[$0].key) }.map { IndexPath(item: $0, section: 0) })
        collection.selectionIndexPaths = keep
    }

    func selectedTracks() -> [Track] {
        collection.selectionIndexPaths.sorted().compactMap { groups.indices.contains($0.item) ? groups[$0.item] : nil }.flatMap(\.tracks)
    }

    func currentQueue() -> ([Int64], Int)? {
        let sel = selectedTracks().compactMap(\.id)
        if !sel.isEmpty { return (sel, 0) }
        let all = groups.flatMap(\.tracks).compactMap(\.id)
        return all.isEmpty ? nil : (all, 0)
    }

    @objc private func artworkLoaded(_ n: Notification) {
        guard let key = n.userInfo?["key"] as? String, let i = groups.firstIndex(where: { $0.key == key }) else { return }
        (collection.item(at: IndexPath(item: i, section: 0)) as? AlbumGridItem)?.refreshCover()
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { groups.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: AlbumGridItem.id, for: indexPath) as! AlbumGridItem
        item.configure(groups[indexPath.item])
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { host?.selectionChanged() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { host?.selectionChanged() }

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        // one pasteboard item per album; it carries the first track id and the rest go along as extra items below
        let ids = groups[indexPath.item].tracks.compactMap(\.id)
        let item = NSPasteboardItem()
        item.setString(ids.map(String.init).joined(separator: ","), forType: .trackIDList)
        if let first = ids.first { item.setString(String(first), forType: .trackID) }
        return item
    }

    func playAlbum(at i: Int) {
        guard groups.indices.contains(i) else { return }
        host?.player.play(queue: groups[i].tracks.compactMap(\.id), startAt: 0)
    }

    func menuForItem(at i: Int) -> NSMenu? {
        let ip = IndexPath(item: i, section: 0)
        if !collection.selectionIndexPaths.contains(ip) { collection.selectionIndexPaths = [ip]; host?.selectionChanged() }
        return host?.trackMenu(for: selectedTracks())
    }
}

extension NSPasteboard.PasteboardType {
    /// Comma-separated track ids (whole albums dragged from the grid).
    static let trackIDList = NSPasteboard.PasteboardType("local.user.glir.track-id-list")
}

/// Reads dropped track ids from either pasteboard type.
func droppedTrackIds(_ pb: NSPasteboard) -> [Int64] {
    var out: [Int64] = []
    for item in pb.pasteboardItems ?? [] {
        if let list = item.string(forType: .trackIDList) {
            out += list.split(separator: ",").compactMap { Int64($0) }
        } else if let one = item.string(forType: .trackID), let id = Int64(one) {
            out.append(id)
        }
    }
    return out
}

final class GridCollectionView: NSCollectionView {
    weak var owner: AlbumGridController?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2, let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)) {
            MainActor.assumeIsolated { owner?.playAlbum(at: ip.item) }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        return MainActor.assumeIsolated { owner?.menuForItem(at: ip.item) }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { MainActor.assumeIsolated { owner?.host?.player.togglePlayPause() }; return }
        if event.keyCode == 36 || event.keyCode == 76, let ip = selectionIndexPaths.sorted().first {
            MainActor.assumeIsolated { owner?.playAlbum(at: ip.item) }; return
        }
        super.keyDown(with: event)
    }
}

final class AlbumGridItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("AlbumGridItem")
    private let cover = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let artistLabel = NSTextField(labelWithString: "")
    private var group: AlbumGroup?

    override func loadView() {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 6
        cover.imageScaling = .scaleProportionallyUpOrDown
        cover.shadow = {
            let s = NSShadow(); s.shadowBlurRadius = 5; s.shadowOffset = NSSize(width: 0, height: -2)
            s.shadowColor = NSColor(white: 0, alpha: 0.35); return s
        }()
        titleLabel.font = .boldSystemFont(ofSize: 12)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        artistLabel.font = .systemFont(ofSize: 11)
        artistLabel.textColor = .secondaryLabelColor
        artistLabel.alignment = .center
        artistLabel.lineBreakMode = .byTruncatingTail
        for s in [cover, titleLabel, artistLabel] as [NSView] { s.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(s) }
        NSLayoutConstraint.activate([
            cover.topAnchor.constraint(equalTo: v.topAnchor, constant: 8),
            cover.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            cover.widthAnchor.constraint(equalToConstant: 158),
            cover.heightAnchor.constraint(equalToConstant: 158),
            titleLabel.topAnchor.constraint(equalTo: cover.bottomAnchor, constant: 8),
            titleLabel.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
            titleLabel.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            artistLabel.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
            artistLabel.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
        ])
        view = v
    }

    func configure(_ g: AlbumGroup) {
        group = g
        titleLabel.stringValue = g.title
        artistLabel.stringValue = g.artist
        refreshCover()
        updateSelection()
    }

    func refreshCover() {
        guard let g = group else { return }
        cover.image = MainActor.assumeIsolated { ArtworkCache.shared.image(for: g) } ?? ArtworkCache.placeholder
    }

    override var isSelected: Bool { didSet { updateSelection() } }

    private func updateSelection() {
        view.layer?.backgroundColor = isSelected ? Theme.selection.withAlphaComponent(0.22).cgColor : NSColor.clear.cgColor
        view.layer?.borderWidth = isSelected ? 2 : 0
        view.layer?.borderColor = Theme.selection.cgColor
    }
}
