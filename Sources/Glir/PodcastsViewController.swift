import AppKit
import GlirCore
import UniformTypeIdentifiers

/// The Podcasts page: shows on the left, the selected show's details and episodes on the right.
@MainActor
final class PodcastsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let store: LibraryStore
    let player: PlayerController
    private var manager: PodcastManager { store.podcasts }

    private let showTable = NSTableView()
    private let epTable = NSTableView()
    private var shows: [Podcast] = []
    private var counts: [Int64: Int] = [:]
    private var episodes: [PodcastEpisode] = []
    private(set) var selectedShowId: Int64?

    private let filter = NSSegmentedControl(labels: ["All Episodes", "Unplayed"], trackingMode: .selectOne, target: nil, action: nil)
    private let art = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let authorLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(wrappingLabelWithString: "No podcasts yet.\nClick Subscribe… to add a show by its feed address, or search for one.")
    private let detail = NSStackView()
    private let settingsButton = NSButton(title: "Settings…", target: nil, action: nil)
    private let refreshButton = NSButton(title: "Refresh", target: nil, action: nil)
    private let markAllButton = NSButton(title: "Mark All Played", target: nil, action: nil)
    private let unsubscribeButton = NSButton(title: "Unsubscribe", target: nil, action: nil)
    private(set) var subscribeSheet: PodcastSubscribeSheet?
    private(set) var settingsSheet: PodcastSettingsSheet?

    init(store: LibraryStore, player: PlayerController) {
        self.store = store
        self.player = player
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Shown in the main window's status line.
    var statusText: String {
        let n = shows.count
        let unplayed = counts.values.reduce(0, +)
        return n == 0 ? "No podcasts" : "\(n) show\(n == 1 ? "" : "s"), \(unplayed) unplayed episode\(unplayed == 1 ? "" : "s")"
    }

    // MARK: Layout

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.white.cgColor

        func bar(_ title: String, _ sel: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: sel)
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.font = .systemFont(ofSize: 11)
            return b
        }
        let subscribe = bar("Subscribe…", #selector(subscribeClicked))
        let refreshAll = bar("Refresh All", #selector(refreshAllClicked))
        let importOPML = bar("Import OPML…", #selector(importOPMLClicked))
        let exportOPML = bar("Export OPML…", #selector(exportOPMLClicked))
        filter.selectedSegment = 0
        filter.controlSize = .small
        filter.target = self
        filter.action = #selector(filterChanged)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let toolbar = NSStackView(views: [subscribe, refreshAll, importOPML, exportOPML, spacer, filter])
        toolbar.spacing = 8
        toolbar.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        // shows
        let showCol = NSTableColumn(identifier: .init("show"))
        showCol.resizingMask = .autoresizingMask
        showTable.addTableColumn(showCol)
        showTable.headerView = nil
        showTable.rowHeight = 46
        showTable.style = .fullWidth
        showTable.backgroundColor = .white
        showTable.dataSource = self
        showTable.delegate = self
        let showScroll = NSScrollView()
        showScroll.documentView = showTable
        showScroll.hasVerticalScroller = true
        showScroll.borderType = .noBorder
        showScroll.translatesAutoresizingMaskIntoConstraints = false

        // detail header
        art.imageScaling = .scaleProportionallyUpOrDown
        art.wantsLayer = true
        art.layer?.cornerRadius = 4
        art.layer?.masksToBounds = true
        art.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .boldSystemFont(ofSize: 17)
        titleLabel.lineBreakMode = .byTruncatingTail
        authorLabel.font = .systemFont(ofSize: 12)
        authorLabel.textColor = .secondaryLabelColor
        summaryLabel.font = .systemFont(ofSize: 11)
        summaryLabel.maximumNumberOfLines = 3
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.textColor = NSColor(white: 0.25, alpha: 1)
        statusLabel.font = .systemFont(ofSize: 10)
        statusLabel.textColor = .secondaryLabelColor
        for b in [settingsButton, refreshButton, markAllButton, unsubscribeButton] {
            b.bezelStyle = .rounded; b.controlSize = .small; b.font = .systemFont(ofSize: 11); b.target = self
        }
        settingsButton.action = #selector(settingsClicked)
        refreshButton.action = #selector(refreshClicked)
        markAllButton.action = #selector(markAllClicked)
        unsubscribeButton.action = #selector(unsubscribeClicked)
        let buttons = NSStackView(views: [settingsButton, refreshButton, markAllButton, unsubscribeButton])
        buttons.spacing = 6
        let text = NSStackView(views: [titleLabel, authorLabel, summaryLabel, statusLabel, buttons])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        text.setCustomSpacing(8, after: statusLabel)
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        text.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(art)
        header.addSubview(text)
        NSLayoutConstraint.activate([
            art.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            art.topAnchor.constraint(equalTo: header.topAnchor, constant: 12),
            art.widthAnchor.constraint(equalToConstant: 104), art.heightAnchor.constraint(equalToConstant: 104),
            text.leadingAnchor.constraint(equalTo: art.trailingAnchor, constant: 14),
            text.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -14),
            text.topAnchor.constraint(equalTo: header.topAnchor, constant: 10),
            summaryLabel.widthAnchor.constraint(equalTo: text.widthAnchor),
            header.heightAnchor.constraint(equalToConstant: 134),
        ])

        // episodes
        func col(_ id: String, _ title: String, _ w: CGFloat, min: CGFloat? = nil, flex: Bool = false) -> NSTableColumn {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = w
            c.minWidth = min ?? w
            if flex { c.resizingMask = .autoresizingMask } else { c.maxWidth = w; c.resizingMask = [] }
            return c
        }
        for c in [col("dot", "", 22), col("title", "Episode", 200, min: 120, flex: true), col("date", "Released", 92),
                  col("time", "Time", 64), col("action", "", 100)] { epTable.addTableColumn(c) }
        epTable.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        epTable.rowHeight = 26
        epTable.usesAlternatingRowBackgroundColors = true
        epTable.gridStyleMask = .solidHorizontalGridLineMask
        epTable.gridColor = Theme.gridLine
        epTable.allowsMultipleSelection = true
        epTable.dataSource = self
        epTable.delegate = self
        epTable.target = self
        epTable.doubleAction = #selector(playClicked)
        let menu = NSMenu()
        menu.delegate = self
        epTable.menu = menu
        let epScroll = NSScrollView()
        epScroll.documentView = epTable
        epScroll.hasVerticalScroller = true
        epScroll.borderType = .noBorder
        epScroll.translatesAutoresizingMaskIntoConstraints = false

        detail.orientation = .vertical
        detail.alignment = .leading
        detail.spacing = 0
        detail.translatesAutoresizingMaskIntoConstraints = false
        detail.addArrangedSubview(header)
        detail.addArrangedSubview(epScroll)
        header.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
        epScroll.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true

        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSBox(); divider.boxType = .separator; divider.translatesAutoresizingMaskIntoConstraints = false
        let vdivider = NSBox(); vdivider.boxType = .separator; vdivider.translatesAutoresizingMaskIntoConstraints = false
        for v in [toolbar, divider, showScroll, vdivider, detail, emptyLabel] as [NSView] { root.addSubview(v) }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            divider.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            showScroll.topAnchor.constraint(equalTo: divider.bottomAnchor),
            showScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            showScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            showScroll.widthAnchor.constraint(equalToConstant: 230),
            vdivider.leadingAnchor.constraint(equalTo: showScroll.trailingAnchor),
            vdivider.topAnchor.constraint(equalTo: divider.bottomAnchor),
            vdivider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            detail.topAnchor.constraint(equalTo: divider.bottomAnchor),
            detail.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            detail.leadingAnchor.constraint(equalTo: vdivider.trailingAnchor),
            detail.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
        view = root
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(dataChanged), name: .podcastsChanged, object: nil)
        nc.addObserver(self, selector: #selector(artworkLoaded), name: .podcastArtworkLoaded, object: nil)
        nc.addObserver(self, selector: #selector(playerMoved), name: .playerStateChanged, object: nil)
        reload()
    }

    // MARK: Data

    @objc private func dataChanged() { if isViewLoaded { reload() } }
    @objc private func artworkLoaded() {
        guard isViewLoaded else { return }
        showTable.reloadData(); restoreShowSelection(); updateHeader()
    }
    @objc private func playerMoved() {
        guard isViewLoaded, !episodes.isEmpty else { return }
        epTable.reloadData(forRowIndexes: IndexSet(integersIn: 0..<episodes.count), columnIndexes: IndexSet(integer: 1))
    }

    func reload() {
        guard isViewLoaded else { return }
        shows = manager.shows
        counts = (try? store.db.unplayedCounts()) ?? [:]
        if selectedShowId == nil || !shows.contains(where: { $0.id == selectedShowId }) { selectedShowId = shows.first?.id }
        showTable.reloadData()
        restoreShowSelection()
        reloadEpisodes()
    }

    func select(showId: Int64) { selectedShowId = showId; reload() }

    private func restoreShowSelection() {
        if let id = selectedShowId, let i = shows.firstIndex(where: { $0.id == id }) {
            showTable.selectRowIndexes([i], byExtendingSelection: false)
        }
    }

    private var selectedShow: Podcast? { shows.first { $0.id == selectedShowId } }

    private func reloadEpisodes() {
        let all = selectedShowId.flatMap { try? store.db.episodes(podcastId: $0) } ?? []
        var list = PodcastPolicy.sorted(all, by: selectedShow?.sortMode ?? .newestFirst)
        if filter.selectedSegment == 1 { list = list.filter { !$0.played } }
        episodes = list
        epTable.reloadData()
        emptyLabel.isHidden = !shows.isEmpty
        detail.isHidden = shows.isEmpty
        updateHeader()
    }

    private func updateHeader() {
        guard let p = selectedShow else { return }
        titleLabel.stringValue = p.displayTitle
        authorLabel.stringValue = p.author
        summaryLabel.stringValue = p.summary
        art.image = manager.artwork(p.artworkURL) ?? NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: nil)
        let all = (try? store.db.episodes(podcastId: p.id!)) ?? []
        let f = RelativeDateTimeFormatter()
        var s = "\(all.count) episode\(all.count == 1 ? "" : "s"), \(counts[p.id!] ?? 0) unplayed · "
        if manager.refreshing.contains(p.id!) { s += "Checking for new episodes…" }
        else if !p.lastError.isEmpty { s += "Last check failed: " + p.lastError }
        else if let d = p.lastChecked { s += "Checked " + f.localizedString(for: d, relativeTo: Date()) }
        else { s += "Not checked yet" }
        statusLabel.stringValue = s
        refreshButton.isEnabled = !manager.refreshing.contains(p.id!)
    }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === showTable ? shows.count : episodes.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard (notification.object as? NSTableView) === showTable else { return }
        let row = showTable.selectedRow
        guard shows.indices.contains(row), shows[row].id != selectedShowId else { return }
        selectedShowId = shows[row].id
        reloadEpisodes()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        tableView === showTable ? showCell(row) : episodeCell(tableColumn?.identifier.rawValue ?? "", row)
    }

    private func label(_ s: String, size: CGFloat = 11, bold: Bool = false, color: NSColor = .labelColor) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
        t.textColor = color
        t.lineBreakMode = .byTruncatingTail
        t.translatesAutoresizingMaskIntoConstraints = false
        return t
    }

    private func showCell(_ row: Int) -> NSView {
        let p = shows[row]
        let cell = NSTableCellView()
        let iv = NSImageView(image: manager.artwork(p.artworkURL) ?? NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: nil) ?? NSImage())
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.wantsLayer = true
        iv.layer?.cornerRadius = 3
        iv.layer?.masksToBounds = true
        iv.translatesAutoresizingMaskIntoConstraints = false
        let n = counts[p.id ?? -1] ?? 0
        let t = label(p.displayTitle, bold: true)
        let sub = label(n > 0 ? "\(n) unplayed" : "All played", size: 10, color: n > 0 ? Theme.selection : .secondaryLabelColor)
        cell.addSubview(iv); cell.addSubview(t); cell.addSubview(sub)
        NSLayoutConstraint.activate([
            iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 36), iv.heightAnchor.constraint(equalToConstant: 36),
            t.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 8),
            t.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            t.bottomAnchor.constraint(equalTo: cell.centerYAnchor, constant: 1),
            sub.leadingAnchor.constraint(equalTo: t.leadingAnchor),
            sub.trailingAnchor.constraint(equalTo: t.trailingAnchor),
            sub.topAnchor.constraint(equalTo: cell.centerYAnchor, constant: 2),
        ])
        return cell
    }

    private static let dateFormat: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; return f
    }()

    static func durationText(_ s: Double) -> String {
        guard s > 0 else { return "" }
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    private func episodeCell(_ id: String, _ row: Int) -> NSView? {
        let e = episodes[row]
        let cell = NSTableCellView()
        switch id {
        case "dot":
            let inProgress = !e.played && e.position > 5
            let name = e.played ? nil : (inProgress ? "circle.lefthalf.filled" : "circle.fill")
            if let name, let img = NSImage(systemSymbolName: name, accessibilityDescription: e.played ? "Played" : "Unplayed") {
                let iv = NSImageView(image: img)
                iv.contentTintColor = Theme.selection
                iv.symbolConfiguration = .init(pointSize: 9, weight: .regular)
                iv.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(iv)
                NSLayoutConstraint.activate([iv.centerXAnchor.constraint(equalTo: cell.centerXAnchor), iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            }
        case "title":
            let playing = e.trackId != nil && e.trackId == player.currentTrackId
            let t = label((playing ? "▶︎ " : "") + e.title, size: 12, bold: !e.played, color: e.played ? .secondaryLabelColor : .labelColor)
            t.toolTip = e.summary.isEmpty ? nil : String(e.summary.prefix(600))
            cell.addSubview(t)
            NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                                         t.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                                         t.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        case "date":
            let t = label(e.pubDate.map { Self.dateFormat.string(from: $0) } ?? "", color: .secondaryLabelColor)
            cell.addSubview(t)
            NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                                         t.trailingAnchor.constraint(equalTo: cell.trailingAnchor), t.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        case "time":
            let t = label(Self.durationText(e.duration), color: .secondaryLabelColor)
            t.alignment = .right
            cell.addSubview(t)
            NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                                         t.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6), t.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        default:   // action
            if let eid = e.id, manager.downloading.contains(eid) {
                let t = label("Downloading…", size: 10, color: .secondaryLabelColor)
                cell.addSubview(t)
                NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), t.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            } else {
                let b = NSButton(title: e.downloaded ? "Delete" : "Download", target: self, action: #selector(actionClicked(_:)))
                b.bezelStyle = .rounded
                b.controlSize = .small
                b.font = .systemFont(ofSize: 10)
                b.tag = row
                b.setAccessibilityLabel(e.downloaded ? "Delete download" : "Download episode")
                b.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(b)
                NSLayoutConstraint.activate([b.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                                             b.widthAnchor.constraint(equalToConstant: 80), b.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            }
        }
        return cell
    }

    // MARK: Actions

    @objc private func filterChanged() { reloadEpisodes() }

    func setFilter(unplayed: Bool) { filter.selectedSegment = unplayed ? 1 : 0; reloadEpisodes() }

    @objc private func actionClicked(_ b: NSButton) {
        guard episodes.indices.contains(b.tag), let id = episodes[b.tag].id else { return }
        if episodes[b.tag].downloaded { manager.deleteDownload(id) } else { manager.enqueueDownload(id) }
    }

    @objc private func playClicked() {
        let row = epTable.clickedRow >= 0 ? epTable.clickedRow : epTable.selectedRow
        play(row: row)
    }

    func play(row: Int) {
        guard episodes.indices.contains(row), let id = episodes[row].id else { return }
        let e = episodes[row]
        if e.downloaded, e.trackId != nil {
            // this episode, then the following downloaded ones in the list's order
            var ids: [Int64] = []
            for (i, x) in episodes.enumerated() where i >= row {
                if let t = x.trackId, x.downloaded, i == row || !x.played { ids.append(t) }
            }
            player.play(queue: ids, startAt: 0)
        } else {
            manager.enqueueDownload(id) { [weak self] t in
                if let tid = t.id { self?.player.play(queue: [tid], startAt: 0) }
            }
        }
    }

    private func selectedEpisodes() -> [PodcastEpisode] {
        let rows = epTable.clickedRow >= 0 && !epTable.selectedRowIndexes.contains(epTable.clickedRow)
            ? IndexSet(integer: epTable.clickedRow) : epTable.selectedRowIndexes
        return rows.compactMap { episodes.indices.contains($0) ? episodes[$0] : nil }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let sel = selectedEpisodes()
        guard !sel.isEmpty else { return }
        func add(_ title: String, _ sel: Selector) { menu.addItem(withTitle: title, action: sel, keyEquivalent: "").target = self }
        add("Play", #selector(menuPlay))
        if sel.contains(where: { $0.downloaded }) {
            add("Play Next", #selector(menuPlayNext))
            add("Add to Up Next", #selector(menuAddToUpNext))
        }
        menu.addItem(.separator())
        let allPlayed = sel.allSatisfy(\.played)
        add(allPlayed ? "Mark as Unplayed" : "Mark as Played", #selector(menuTogglePlayed))
        if sel.contains(where: { !$0.downloaded }) { add("Download", #selector(menuDownload)) }
        if sel.contains(where: { $0.downloaded }) { add("Delete Download", #selector(menuDelete)) }
    }

    @objc private func menuPlay() { if let e = selectedEpisodes().first, let i = episodes.firstIndex(where: { $0.id == e.id }) { play(row: i) } }
    @objc private func menuPlayNext() { player.playNext(selectedEpisodes().compactMap(\.trackId)) }
    @objc private func menuAddToUpNext() { player.addToUpNext(selectedEpisodes().compactMap(\.trackId)) }
    @objc private func menuTogglePlayed() {
        let sel = selectedEpisodes()
        let makePlayed = !sel.allSatisfy(\.played)
        for e in sel { if let id = e.id { manager.setPlayed(id, makePlayed) } }
    }
    @objc private func menuDownload() { for e in selectedEpisodes() where !e.downloaded { if let id = e.id { manager.enqueueDownload(id) } } }
    @objc private func menuDelete() { for e in selectedEpisodes() where e.downloaded { if let id = e.id { manager.deleteDownload(id) } } }

    @objc private func refreshClicked() { if let id = selectedShowId { Task { await manager.refresh(id) } } }
    @objc private func refreshAllClicked() { manager.refreshAll(onlyDue: false) }
    @objc private func markAllClicked() {
        guard let id = selectedShowId else { return }
        let anyUnplayed = (counts[id] ?? 0) > 0
        manager.markAll(podcastId: id, played: anyUnplayed)
        markAllButton.title = anyUnplayed ? "Mark All Unplayed" : "Mark All Played"
    }

    func openSettingsForDemo() { settingsClicked() }

    @objc private func settingsClicked() {
        guard let p = selectedShow, let window = view.window else { return }
        let sheet = PodcastSettingsSheet(podcast: p)
        settingsSheet = sheet
        sheet.onDone = { [weak self] updated in
            guard let self else { return }
            try? self.store.db.updatePodcast(updated)
            self.settingsSheet = nil
            if let id = updated.id { self.manager.applyPolicies(podcastId: id) }
            self.reload()
        }
        window.beginSheet(sheet.window) { [weak self] _ in self?.settingsSheet = nil }
    }

    @objc private func unsubscribeClicked() {
        guard let p = selectedShow, let window = view.window else { return }
        let a = NSAlert()
        a.messageText = "Unsubscribe from “\(p.displayTitle)”?"
        let downloaded = ((try? store.db.episodes(podcastId: p.id!)) ?? []).filter(\.downloaded).count
        a.informativeText = downloaded > 0 ? "\(downloaded) downloaded episode\(downloaded == 1 ? " is" : "s are") in your library. You can keep them or delete them."
                                           : "You won't get new episodes."
        a.addButton(withTitle: "Unsubscribe")
        if downloaded > 0 { a.addButton(withTitle: "Unsubscribe and Delete Episodes") }
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { [weak self] resp in
            MainActor.assumeIsolated {
                guard let self else { return }
                if resp == .alertFirstButtonReturn { self.manager.unsubscribe(p, deleteDownloads: false) }
                else if downloaded > 0, resp == .alertSecondButtonReturn { self.manager.unsubscribe(p, deleteDownloads: true) }
            }
        }
    }

    @objc func subscribeClicked() {
        guard let window = view.window else { return }
        let sheet = PodcastSubscribeSheet(manager: manager)
        subscribeSheet = sheet
        sheet.onCancel = { [weak self] in self?.subscribeSheet = nil }
        sheet.onSubscribe = { [weak self] url in self?.subscribeSheet = nil; self?.subscribe(url) }
        window.beginSheet(sheet.window) { _ in }
    }

    func subscribe(_ url: URL) {
        statusLabel.stringValue = "Subscribing…"
        Task {
            do {
                let p = try await manager.subscribe(to: url)
                if let id = p.id { select(showId: id) }
            } catch {
                let a = NSAlert(error: error)
                a.messageText = "Couldn't subscribe"
                a.informativeText = error.localizedDescription
                if let w = view.window { a.beginSheetModal(for: w) { _ in } } else { a.runModal() }
                reload()
            }
        }
    }

    @objc private func importOPMLClicked() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.xml, .init(filenameExtension: "opml") ?? .xml]
        panel.message = "Choose an OPML file of podcast subscriptions."
        panel.prompt = "Import"
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
            MainActor.assumeIsolated { self?.importOPML(data) }
        }
    }

    func importOPML(_ data: Data) {
        statusLabel.stringValue = "Importing subscriptions…"
        Task {
            let r = await manager.importOPML(data) { [weak self] i, n in self?.statusLabel.stringValue = "Importing subscriptions… \(i) of \(n)" }
            reload()
            let a = NSAlert()
            a.messageText = "Imported \(r.added) subscription\(r.added == 1 ? "" : "s")"
            var info = r.skipped > 0 ? "\(r.skipped) were already subscribed." : ""
            if !r.failed.isEmpty { info += (info.isEmpty ? "" : "\n") + "Couldn't add: " + r.failed.prefix(5).joined(separator: ", ") }
            a.informativeText = info
            if let w = view.window { a.beginSheetModal(for: w) { _ in } } else { a.runModal() }
        }
    }

    @objc private func exportOPMLClicked() {
        guard let window = view.window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Glir Podcasts.opml"
        panel.allowedContentTypes = [.init(filenameExtension: "opml") ?? .xml]
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                do { try self?.manager.exportOPML(to: url) } catch { NSAlert(error: error).runModal() }
            }
        }
    }
}
