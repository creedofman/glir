import AppKit
import GlirCore

/// Internet radio: favorites, and the radio-browser.info directory (search by name / tag / country, top clicked).
@MainActor
final class RadioViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    enum Mode { case favorites, directory }
    var mode: Mode = .favorites { didSet { if mode != oldValue || isViewLoaded { modeChanged() } } }
    let favorites: RadioFavorites
    /// Overrides the directory server (tests point this at localhost).
    var server: URL = RadioBrowser.defaultServer

    private let table = NSTableView()
    private let search = NSSearchField()
    private let scope = NSPopUpButton()
    private let top = NSButton(title: "Top Clicked", target: nil, action: nil)
    private let add = NSButton(title: "Add Stream…", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private var stations: [RadioStation] = []
    private var searchTask: Task<Void, Never>?

    init(favorites: RadioFavorites) {
        self.favorites = favorites
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private static let cols: [(String, String, CGFloat)] = [("fav", "", 24), ("name", "Station", 240), ("tags", "Genre", 200), ("country", "Country", 110), ("fmt", "Format", 90)]

    override func loadView() {
        let root = NSView()
        search.placeholderString = "Search stations"
        search.delegate = self
        search.target = self; search.action = #selector(runSearch)
        search.sendsSearchStringImmediately = false
        scope.addItems(withTitles: ["Name", "Genre / Tag", "Country"])
        scope.controlSize = .small; scope.font = .systemFont(ofSize: 11)
        scope.target = self; scope.action = #selector(runSearch)
        for b in [top, add] { b.bezelStyle = .rounded; b.controlSize = .small; b.target = self }
        top.action = #selector(showTop); add.action = #selector(addStream)
        status.font = .systemFont(ofSize: 11); status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail

        for (id, title, w) in Self.cols {
            let c = NSTableColumn(identifier: .init(id)); c.title = title; c.width = w
            c.minWidth = id == "fav" ? 24 : 50
            if id == "fav" { c.maxWidth = 24 }
            table.addTableColumn(c)
        }
        table.dataSource = self; table.delegate = self
        table.rowHeight = 20
        table.usesAlternatingRowBackgroundColors = true
        table.target = self; table.doubleAction = #selector(playClicked)
        table.style = .plain
        let menu = NSMenu(); menu.delegate = self; table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder

        let bar = NSStackView(views: [search, scope, top, add])
        bar.spacing = 8
        for v in [bar, scroll, status] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            search.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -4),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -5),
        ])
        view = root
        NotificationCenter.default.addObserver(self, selector: #selector(radioChanged), name: .radioChanged, object: nil)
        modeChanged()
    }

    private func modeChanged() {
        guard isViewLoaded else { return }
        scope.isHidden = mode == .favorites
        top.isHidden = mode == .favorites
        search.stringValue = ""
        search.placeholderString = mode == .favorites ? "Filter favorites" : "Search stations"
        if mode == .favorites { reloadFavorites() }
        else if stations.isEmpty || !stationsAreDirectory { showTop() }
        else { reloadTable() }
    }
    private var stationsAreDirectory = false

    private func reloadFavorites() {
        stationsAreDirectory = false
        let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        stations = favorites.stations.filter { q.isEmpty || ($0.name + " " + $0.tags + " " + $0.country).lowercased().contains(q) }
        reloadTable()
        status.stringValue = favorites.stations.isEmpty ? "No favorites yet. Find stations in the Station Directory, or use Add Stream… for your own." : "\(stations.count) station\(stations.count == 1 ? "" : "s")"
    }

    private func reloadTable() { table.reloadData() }

    @objc private func radioChanged() { table.reloadData() }

    func controlTextDidChange(_ obj: Notification) {
        if mode == .favorites { reloadFavorites() }
    }

    @objc private func runSearch() {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        if mode == .favorites { reloadFavorites(); return }
        guard !q.isEmpty else { showTop(); return }
        let query: RadioBrowser.Query = scope.indexOfSelectedItem == 1 ? .tag(q) : (scope.indexOfSelectedItem == 2 ? .country(q) : .name(q))
        load(query, label: "Results for “\(q)”")
    }

    @objc func showTop() {
        if mode == .favorites { return }
        load(.topClicked, label: "Most clicked stations")
    }

    func load(_ q: RadioBrowser.Query, label: String) {
        searchTask?.cancel()
        status.stringValue = "Searching…"
        let server = self.server
        searchTask = Task { @MainActor in
            do {
                let list = try await RadioBrowser.search(q, server: server)
                guard !Task.isCancelled else { return }
                self.stations = list; self.stationsAreDirectory = true
                self.reloadTable()
                self.status.stringValue = "\(label): \(list.count) station\(list.count == 1 ? "" : "s"). Double-click to play; click the star to keep one."
            } catch {
                guard !Task.isCancelled else { return }
                self.status.stringValue = "Couldn't reach the station directory (\(error.localizedDescription))."
            }
        }
    }

    @objc private func addStream() {
        let a = NSAlert()
        a.messageText = "Add a Radio Stream"
        a.informativeText = "Enter the address of a stream (direct URL, .pls or .m3u)."
        let name = NSTextField(frame: NSRect(x: 0, y: 28, width: 320, height: 22)); name.placeholderString = "Name (optional)"
        let url = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 22)); url.placeholderString = "http://…"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 54)); box.addSubview(name); box.addSubview(url)
        a.accessoryView = box
        a.addButton(withTitle: "Add"); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = url
        guard a.runModal() == .alertFirstButtonReturn else { return }
        addCustom(name: name.stringValue, address: url.stringValue)
    }

    @discardableResult
    func addCustom(name: String, address: String) -> RadioStation? {
        let addr = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: addr), let sch = u.scheme?.lowercased(), sch == "http" || sch == "https" else { NSSound.beep(); return nil }
        let n = name.trimmingCharacters(in: .whitespaces)
        let st = RadioStation(name: n.isEmpty ? (u.host ?? addr) : n, url: addr, isCustom: true)
        favorites.add(st)
        if mode == .favorites { reloadFavorites() }
        return st
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { stations.count }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        guard stations.indices.contains(row), let id = col?.identifier.rawValue else { return nil }
        let s = stations[row]
        if id == "fav" {
            let b = NSButton(image: NSImage(systemSymbolName: favorites.contains(s.id) ? "star.fill" : "star", accessibilityDescription: "Favorite")!,
                             target: self, action: #selector(starClicked(_:)))
            b.isBordered = false; b.tag = row
            b.contentTintColor = favorites.contains(s.id) ? .systemOrange : .secondaryLabelColor
            return b
        }
        let playing = RadioPlayer.shared.station?.id == s.id
        let text: String
        switch id {
        case "name": text = (playing ? "▶ " : "") + s.name
        case "tags": text = s.tags.split(separator: ",").prefix(3).joined(separator: ", ")
        case "country": text = s.country
        default: text = [s.codec, s.bitrate > 0 ? "\(s.bitrate) kbps" : ""].filter { !$0.isEmpty }.joined(separator: " ")
        }
        let tf = NSTextField(labelWithString: text)
        tf.lineBreakMode = .byTruncatingTail
        tf.font = playing && id == "name" ? .boldSystemFont(ofSize: 11) : .systemFont(ofSize: 11)
        return tf
    }

    @objc private func starClicked(_ b: NSButton) {
        guard stations.indices.contains(b.tag) else { return }
        favorites.toggle(stations[b.tag])
        if mode == .favorites { reloadFavorites() } else { table.reloadData() }
    }

    @objc private func playClicked() {
        let r = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard stations.indices.contains(r) else { return }
        play(stations[r])
    }

    func play(_ s: RadioStation) {
        RadioPlayer.shared.play(s)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let r = table.clickedRow
        guard stations.indices.contains(r) else { return }
        let s = stations[r]
        menu.addItem(withTitle: "Play", action: #selector(playClicked), keyEquivalent: "").target = self
        let fav = menu.addItem(withTitle: favorites.contains(s.id) ? "Remove from Favorites" : "Add to Favorites", action: #selector(toggleFav(_:)), keyEquivalent: "")
        fav.target = self; fav.tag = r
        if !s.homepage.isEmpty { let h = menu.addItem(withTitle: "Open Website", action: #selector(openSite(_:)), keyEquivalent: ""); h.target = self; h.tag = r }
    }
    @objc private func toggleFav(_ i: NSMenuItem) {
        guard stations.indices.contains(i.tag) else { return }
        favorites.toggle(stations[i.tag])
        if mode == .favorites { reloadFavorites() } else { table.reloadData() }
    }
    @objc private func openSite(_ i: NSMenuItem) {
        if stations.indices.contains(i.tag), let u = URL(string: stations[i.tag].homepage) { NSWorkspace.shared.open(u) }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 { playClicked() }   // Return
        else if (event.keyCode == 51 || event.keyCode == 117), mode == .favorites, stations.indices.contains(table.selectedRow) {
            favorites.remove(stations[table.selectedRow].id); reloadFavorites()
        } else { super.keyDown(with: event) }
    }

    // test hooks
    var shownStations: [RadioStation] { stations }
}
