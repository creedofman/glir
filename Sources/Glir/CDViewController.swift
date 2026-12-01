import AppKit
import GlirCore

/// The page shown when an audio CD is selected: identify, edit names, import.
@MainActor
final class CDViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSComboBoxDelegate {
    let cds: CDManager
    var volume: URL? { didSet { refresh() } }
    private var session: CDSession? { volume.flatMap { cds.session($0) } }

    private let icon = NSImageView()
    private let albumField = NSTextField(string: "")
    private let artistField = NSTextField(string: "")
    private let yearField = NSTextField(string: "")
    private let genreField = NSComboBox()
    private let editionPopup = NSPopUpButton()
    private let cover = NSImageView()
    private let status = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let table = NSTableView()
    private let importButton = NSButton(title: "Import CD", target: nil, action: nil)
    private let ejectButton = NSButton(title: "Eject", target: nil, action: nil)
    private let lookupButton = NSButton(title: "Look Up Again", target: nil, action: nil)
    private let searchButton = NSButton(title: "Search by Name", target: nil, action: nil)
    private let encoderNote = NSTextField(labelWithString: "")
    private let joinButton = NSButton(title: "Join CD Tracks", target: nil, action: nil)
    private let logButton = NSButton(title: "Show Rip Log", target: nil, action: nil)

    init(cds: CDManager) {
        self.cds = cds
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.white.cgColor

        icon.image = NSImage(systemSymbolName: "opticaldisc", accessibilityDescription: "Audio CD")
        icon.symbolConfiguration = .init(pointSize: 40, weight: .light)
        icon.contentTintColor = NSColor(white: 0.35, alpha: 1)

        albumField.font = .boldSystemFont(ofSize: 18)
        for f in [albumField, artistField, yearField] {
            f.delegate = self
            f.isBordered = false
            f.drawsBackground = false
            f.focusRingType = .exterior
        }
        artistField.font = .systemFont(ofSize: 13)
        yearField.font = .systemFont(ofSize: 12)
        yearField.placeholderString = "Year"
        yearField.widthAnchor.constraint(equalToConstant: 50).isActive = true
        albumField.placeholderString = "Album"
        artistField.placeholderString = "Artist"
        genreField.delegate = self
        genreField.placeholderString = "Genre"
        genreField.addItems(withObjectValues: Genres.v1.sorted())
        genreField.font = .systemFont(ofSize: 12)
        genreField.widthAnchor.constraint(equalToConstant: 160).isActive = true
        editionPopup.target = self
        editionPopup.action = #selector(editionChanged)
        editionPopup.font = .systemFont(ofSize: 11)
        editionPopup.controlSize = .small

        let line3 = NSStackView(views: [yearField, genreField, editionPopup])
        let titles = NSStackView(views: [albumField, artistField, line3])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 4

        cover.imageFrameStyle = .grayBezel
        cover.imageScaling = .scaleProportionallyUpOrDown
        cover.widthAnchor.constraint(equalToConstant: 120).isActive = true
        cover.heightAnchor.constraint(equalToConstant: 120).isActive = true

        let header = NSStackView(views: [icon, titles, NSView(), cover])
        header.alignment = .top
        header.spacing = 14

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        for b in [lookupButton, searchButton] { b.controlSize = .small; b.bezelStyle = .rounded; b.target = self }
        lookupButton.action = #selector(lookUpAgain)
        searchButton.action = #selector(searchByName)
        let statusRow = NSStackView(views: [spinner, status, NSView(), searchButton, lookupButton])

        for (id, title, w) in [("use", "", 22.0), ("num", "#", 30.0), ("title", "Name", 200.0), ("artist", "Artist", 120.0),
                               ("time", "Time", 50.0), ("state", "", 80.0), ("verify", "Verification", 140.0)] as [(String, String, CGFloat)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = w
            table.addTableColumn(c)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 19
        table.style = .plain
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        importButton.bezelStyle = .rounded
        importButton.keyEquivalent = "\r"
        importButton.target = self
        importButton.action = #selector(importClicked)
        ejectButton.bezelStyle = .rounded
        ejectButton.target = self
        ejectButton.action = #selector(ejectClicked)
        encoderNote.font = .systemFont(ofSize: 11)
        encoderNote.textColor = .secondaryLabelColor
        for b in [joinButton, logButton] { b.bezelStyle = .rounded; b.target = self }
        joinButton.action = #selector(joinClicked)
        logButton.action = #selector(showLog)
        let buttons = NSStackView(views: [encoderNote, NSView(), logButton, joinButton, ejectButton, importButton])

        for v in [header, statusRow, scroll, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            albumField.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
            artistField.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
            statusRow.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            statusRow.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            statusRow.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: statusRow.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
            buttons.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
        view = root
        NotificationCenter.default.addObserver(self, selector: #selector(updated(_:)), name: .cdUpdated, object: nil)
    }

    @objc private func updated(_ n: Notification) {
        if (n.userInfo?["volume"] as? URL) == volume { refresh() }
    }

    func refresh() {
        guard isViewLoaded, let s = session else { return }
        func setIfIdle(_ f: NSTextField, _ v: String) { if f.currentEditor() == nil { f.stringValue = v } }
        setIfIdle(albumField, s.album.album)
        setIfIdle(artistField, s.album.albumArtist)
        setIfIdle(yearField, s.album.year.map(String.init) ?? "")
        if genreField.currentEditor() == nil { genreField.stringValue = s.album.genre }
        cover.image = s.album.artwork.flatMap { NSImage(data: $0) }
            ?? NSImage(systemSymbolName: "opticaldisc", accessibilityDescription: nil)
        editionPopup.removeAllItems()
        editionPopup.isHidden = s.releases.count < 2
        for r in s.releases {
            let bits = [r.date.map { String($0.prefix(4)) }, r.country, r.formatSummary.isEmpty ? nil : r.formatSummary]
                .compactMap { $0 }.joined(separator: " · ")
            editionPopup.addItem(withTitle: "\(r.title) — \(bits)")
        }
        if let i = s.selectedRelease, i < editionPopup.numberOfItems { editionPopup.selectItem(at: i) }
        status.stringValue = s.status
        (s.isLookingUp || s.isRipping) ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
        importButton.title = s.isRipping ? "Stop Importing" : "Import CD"
        ejectButton.isEnabled = !s.isRipping
        lookupButton.isEnabled = !s.isRipping && !s.isLookingUp
        searchButton.isEnabled = lookupButton.isEnabled
        let n = s.tracks.filter(\.include).count
        encoderNote.stringValue = "\(n) of \(s.tracks.count) songs selected · \(Prefs.encoder.shortName) · change in Settings"
        table.reloadData()
        updateJoinButton()
        logButton.isHidden = s.lastLog == nil
    }

    // MARK: Join

    /// Selected track numbers, in disc order.
    private var selectedNumbers: [Int] {
        guard let s = session else { return [] }
        return table.selectedRowIndexes.compactMap { s.tracks.indices.contains($0) ? s.tracks[$0].number : nil }.sorted()
    }

    private func updateJoinButton() {
        guard let s = session else { return }
        let sel = selectedNumbers
        let insideJoin = !sel.isEmpty && sel.allSatisfy { s.joinGroup(containing: $0) != nil }
        let consecutive = sel.count >= 2 && zip(sel, sel.dropFirst()).allSatisfy { $1 == $0 + 1 }
        joinButton.title = insideJoin ? "Unjoin CD Tracks" : "Join CD Tracks"
        joinButton.isEnabled = !s.isRipping && (insideJoin || consecutive)
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateJoinButton() }

    @objc func joinClicked() {
        guard let url = volume, let s = session else { return }
        let sel = selectedNumbers
        if sel.allSatisfy({ s.joinGroup(containing: $0) != nil }) && !sel.isEmpty {
            cds.update(url) { $0.joins.removeAll { j in !Set(j).isDisjoint(with: sel) } }
        } else if sel.count >= 2 {
            cds.update(url) { sess in
                sess.joins.removeAll { !Set($0).isDisjoint(with: sel) }
                sess.joins.append(sel)
                for i in sess.tracks.indices where sel.contains(sess.tracks[i].number) { sess.tracks[i].include = true }
            }
        }
    }

    @objc private func showLog() {
        if let u = session?.lastLog { NSWorkspace.shared.activateFileViewerSelecting([u]) }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { session?.tracks.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let s = session, s.tracks.indices.contains(row) else { return nil }
        let t = s.tracks[row]
        switch tableColumn?.identifier.rawValue {
        case "use":
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
            b.state = t.include ? .on : .off
            b.tag = row
            b.isEnabled = !s.isRipping
            return b
        case "num": return label("\(t.number)", align: .right)
        case "title":
            if let g = s.joinGroup(containing: t.number), g[0] != t.number {
                return label("↳ joined with “\(s.tracks.first { $0.number == g[0] }?.title ?? "")”", color: .secondaryLabelColor)
            }
            return editable(t.title, row: row, key: "title", enabled: !s.isRipping)
        case "artist": return editable(t.artist.isEmpty ? s.album.albumArtist : t.artist, row: row, key: "artist", enabled: !s.isRipping)
        case "time":
            let g = s.joinGroup(containing: t.number)
            if let g, g[0] != t.number { return label("") }
            return label(LCDView.format((g ?? [t.number]).reduce(0) { $0 + s.duration(of: $1) }), align: .right)
        case "state":
            if s.importedNumbers.contains(t.number) { return label("✓ Imported", color: .systemGreen) }
            if s.currentNumber == t.number { return label("Importing…", color: .systemBlue) }
            return label("")
        case "verify":
            guard let st = s.ripStatus[t.number] else { return label("") }
            let txt = st.summary
            let color: NSColor = txt.hasPrefix("✓") ? .systemGreen : (txt.hasPrefix("⚠") || txt.hasPrefix("✗") ? .systemOrange : .secondaryLabelColor)
            return label(txt, color: color)
        default: return nil
        }
    }

    private func label(_ s: String, align: NSTextAlignment = .left, color: NSColor = .labelColor) -> NSTextField {
        let f = NSTextField(labelWithString: s)
        f.font = .systemFont(ofSize: 12)
        f.alignment = align
        f.textColor = color
        return f
    }

    private func editable(_ s: String, row: Int, key: String, enabled: Bool) -> NSTextField {
        let f = NSTextField(string: s)
        f.font = .systemFont(ofSize: 12)
        f.isBordered = false
        f.drawsBackground = false
        f.isEditable = enabled
        f.delegate = self
        f.tag = row
        f.identifier = .init(key)
        f.lineBreakMode = .byTruncatingTail
        return f
    }

    @objc private func toggle(_ b: NSButton) {
        guard let url = volume else { return }
        cds.update(url) { $0.tracks[b.tag].include = b.state == .on }
    }

    // MARK: Editing

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let url = volume, let f = obj.object as? NSTextField else { return }
        let v = f.stringValue.trimmingCharacters(in: .whitespaces)
        let album = albumField, artist = artistField, year = yearField, genre = genreField
        cds.update(url) { s in
            if f === album { s.album.album = v }
            else if f === artist { s.album.albumArtist = v }
            else if f === year { s.album.year = Int(v) }
            else if f === genre { s.album.genre = v }
            else if s.tracks.indices.contains(f.tag) {
                if f.identifier?.rawValue == "title" { s.tracks[f.tag].title = v } else { s.tracks[f.tag].artist = v }
            }
        }
    }

    // MARK: Actions

    @objc private func editionChanged() {
        guard let url = volume else { return }
        let i = editionPopup.indexOfSelectedItem
        Task { await cds.select(url, index: i) }
    }

    @objc private func lookUpAgain() { if let url = volume { cds.lookUp(url) } }

    @objc private func searchByName() {
        guard let url = volume else { return }
        view.window?.makeFirstResponder(nil)
        let album = albumField.stringValue, artist = artistField.stringValue
        guard !album.isEmpty, album != "Unknown Album" else {
            status.stringValue = "Type the album name (and artist) above, then click Search by Name."
            view.window?.makeFirstResponder(albumField)
            return
        }
        cds.search(url, artist: artist, album: album)
    }

    @objc func importClicked() {
        guard let url = volume, let s = session else { return }
        view.window?.makeFirstResponder(nil)
        if s.isRipping { cds.cancelRip(url) } else { cds.rip(url) }
    }

    @objc private func ejectClicked() { if let url = volume { cds.eject(url) } }
}
