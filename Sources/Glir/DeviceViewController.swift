import AppKit
import GlirCore

/// iTunes-style capacity bar: Music / Other / Free.
final class CapacityBar: NSView {
    var total: Int64 = 1 { didSet { needsDisplay = true } }
    var music: Int64 = 0 { didSet { needsDisplay = true } }
    var other: Int64 = 0 { didSet { needsDisplay = true } }
    static let musicColor = NSColor(calibratedRed: 0.29, green: 0.55, blue: 0.91, alpha: 1)
    static let otherColor = NSColor(calibratedRed: 0.97, green: 0.66, blue: 0.20, alpha: 1)

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        NSGradient(starting: NSColor(white: 0.97, alpha: 1), ending: NSColor(white: 0.85, alpha: 1))?.draw(in: path, angle: -90)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        let t = Double(max(total, 1))
        var x = r.minX
        for (bytes, color) in [(music, Self.musicColor), (other, Self.otherColor)] {
            let w = r.width * CGFloat(Double(bytes) / t)
            guard w > 0 else { continue }
            let seg = NSRect(x: x, y: r.minY, width: w, height: r.height)
            NSGradient(colorsAndLocations: (color.blended(withFraction: 0.45, of: .white)!, 0), (color, 0.5),
                       (color.blended(withFraction: 0.2, of: .black)!, 1))?.draw(in: seg, angle: -90)
            x += w
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 0.45, alpha: 1).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// A one-column table of checkboxes (Playlists / Artists / Albums / Genres).
final class CheckList: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var items: [(key: String, title: String)] = [] { didSet { table.reloadData() } }
    var checked: Set<String> = [] { didSet { table.reloadData() } }
    var onToggle: ((String, Bool) -> Void)?
    var isEnabled = true { didSet { table.reloadData(); table.alphaValue = isEnabled ? 1 : 0.5 } }
    private let table = NSTableView()

    init(title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: title)
        label.font = .boldSystemFont(ofSize: 11)
        label.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let col = NSTableColumn(identifier: .init("c"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 18
        table.usesAlternatingRowBackgroundColors = true
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        addSubview(label)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            scroll.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let b = (tableView.makeView(withIdentifier: .init("cb"), owner: nil) as? NSButton) ?? {
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggled(_:)))
            b.identifier = .init("cb")
            b.font = .systemFont(ofSize: 11)
            b.lineBreakMode = .byTruncatingTail
            return b
        }()
        let item = items[row]
        b.title = item.title
        b.state = checked.contains(item.key) ? .on : .off
        b.tag = row
        b.isEnabled = isEnabled
        return b
    }

    @objc private func toggled(_ b: NSButton) {
        guard items.indices.contains(b.tag) else { return }
        let key = items[b.tag].key
        if b.state == .on { checked.insert(key) } else { checked.remove(key) }
        onToggle?(key, b.state == .on)
    }
}

/// The device page shown when a player is selected in the source list.
@MainActor
final class DeviceViewController: NSViewController {
    let devices: DeviceManager
    let store: LibraryStore
    var volume: URL? { didSet { refresh() } }

    private let icon = NSImageView()
    private let nameLabel = NSTextField(string: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let syncButton = NSButton(title: "Sync", target: nil, action: nil)
    private let ejectButton = NSButton(title: "Eject", target: nil, action: nil)

    // setup panel
    private let setupBox = NSStackView()
    private let setupName = NSTextField(string: "")
    private let setupProfile = NSPopUpButton()

    // settings panel
    private let settingsBox = NSStackView()
    private var settingsScroll: NSScrollView?
    private let autoSync = NSButton(checkboxWithTitle: "Sync automatically when this device is connected", target: nil, action: nil)
    private let onlyChecked = NSButton(checkboxWithTitle: "Sync only checked songs", target: nil, action: nil)
    private let scopeEverything = NSButton(radioButtonWithTitle: "Entire music library", target: nil, action: nil)
    private let scopeSelected = NSButton(radioButtonWithTitle: "Selected playlists, artists, albums, and genres", target: nil, action: nil)
    private let scopeNothing = NSButton(radioButtonWithTitle: "Nothing automatically — I'll drag songs onto it myself", target: nil, action: nil)
    private let playlistsList = CheckList(title: "Playlists")
    private let artistsList = CheckList(title: "Artists")
    private let albumsList = CheckList(title: "Albums")
    private let genresList = CheckList(title: "Genres")
    private let booksAll = NSButton(radioButtonWithTitle: "All audiobooks", target: nil, action: nil)
    private let booksSelected = NSButton(radioButtonWithTitle: "Selected books", target: nil, action: nil)
    private let booksNone = NSButton(radioButtonWithTitle: "No audiobooks", target: nil, action: nil)
    private let booksList = CheckList(title: "Books")
    private let bookLayout = NSPopUpButton()
    private let combineCheck = NSButton(checkboxWithTitle: "Combine multi-part books into one file", target: nil, action: nil)
    private let junkCheck = NSButton(checkboxWithTitle: "Clean up junk files (.DS_Store etc.) on sync", target: nil, action: nil)
    private let adoptButton = NSButton(title: "Adopt Existing Audiobooks…", target: nil, action: nil)
    private let notesLabel = NSTextField(wrappingLabelWithString: "")
    private let podsAll = NSButton(radioButtonWithTitle: "All unplayed episodes", target: nil, action: nil)
    private let podsSelected = NSButton(radioButtonWithTitle: "Selected shows", target: nil, action: nil)
    private let podsNone = NSButton(radioButtonWithTitle: "No podcasts", target: nil, action: nil)
    private let podsList = CheckList(title: "Shows")
    private let podsFolder = NSTextField(string: "")
    private let convertCheck = NSButton(checkboxWithTitle: "Convert higher bit rate songs to", target: nil, action: nil)
    private let convertRate = NSPopUpButton()
    private let fillSource = NSPopUpButton()
    private let fillReserve = NSTextField(string: "")
    private let fillAuto = NSButton(checkboxWithTitle: "Also fill on every automatic sync", target: nil, action: nil)
    private let fillButton = NSButton(title: "Autofill", target: nil, action: nil)
    private let countsBack = NSButton(checkboxWithTitle: "Sync play counts back from the player (Rockbox scrobbler log)", target: nil, action: nil)
    private let profileNameField = NSTextField(string: "")
    private let syncAllButton = NSButton(title: "Sync All Devices", target: nil, action: nil)
    private let queueLabel = NSTextField(labelWithString: "")
    private let queueBar = NSProgressIndicator()
    private let manualLabel = NSTextField(labelWithString: "")
    private let manualClear = NSButton(title: "Clear", target: nil, action: nil)
    private let planLabel = NSTextField(labelWithString: "")
    private let capacity = CapacityBar()
    private let legend = NSTextField(labelWithString: "")

    init(devices: DeviceManager, store: LibraryStore) {
        self.devices = devices
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.white.cgColor

        icon.image = NSImage(systemSymbolName: "ipod", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "externaldrive.fill", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 44, weight: .light)
        icon.contentTintColor = NSColor(white: 0.3, alpha: 1)
        nameLabel.font = .boldSystemFont(ofSize: 18)
        nameLabel.isBordered = false
        nameLabel.drawsBackground = false
        nameLabel.focusRingType = .exterior
        nameLabel.toolTip = "Click to rename"
        nameLabel.target = self
        nameLabel.action = #selector(nameEdited)
        nameLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        for b in [syncButton, ejectButton] { b.bezelStyle = .rounded; b.target = self }
        syncButton.action = #selector(syncClicked)
        syncButton.keyEquivalent = ""
        ejectButton.action = #selector(ejectClicked)

        let titles = NSStackView(views: [nameLabel, detailLabel])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 2
        syncAllButton.bezelStyle = .rounded
        syncAllButton.target = self
        syncAllButton.action = #selector(syncAllClicked)
        let header = NSStackView(views: [icon, titles, NSView(), syncAllButton, syncButton, ejectButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12

        // --- setup panel
        let setupText = NSTextField(wrappingLabelWithString:
            "This looks like a music player or memory card. Set it up for Glir to sync music to it.\n" +
            "Glir keeps its own records in a hidden “.glir” folder and only ever changes files it put there itself — anything already on the device is left alone.")
        setupText.font = .systemFont(ofSize: 12)
        setupProfile.addItems(withTitles: DeviceProfile.all.map(\.displayName))
        let setupButton = NSButton(title: "Set Up", target: self, action: #selector(setUpClicked))
        setupButton.bezelStyle = .rounded
        setupButton.keyEquivalent = "\r"
        let nameRow = NSStackView(views: [NSTextField(labelWithString: "Name:"), setupName,
                                          NSTextField(labelWithString: "Device type:"), setupProfile, setupButton])
        setupName.widthAnchor.constraint(equalToConstant: 200).isActive = true
        setupBox.orientation = .vertical
        setupBox.alignment = .leading
        setupBox.spacing = 14
        setupBox.addArrangedSubview(setupText)
        setupBox.addArrangedSubview(nameRow)
        setupText.widthAnchor.constraint(lessThanOrEqualToConstant: 640).isActive = true

        // --- settings panel
        for b in [autoSync, onlyChecked, scopeEverything, scopeSelected, scopeNothing, booksAll, booksSelected, booksNone, podsAll, podsSelected, podsNone] {
            b.target = self
            b.action = #selector(settingChanged(_:))
            b.font = .systemFont(ofSize: 12)
        }
        let syncHeading = NSTextField(labelWithString: "Sync music:")
        syncHeading.font = .boldSystemFont(ofSize: 12)
        let lists = NSStackView(views: [playlistsList, artistsList, albumsList, genresList])
        lists.orientation = .horizontal
        lists.distribution = .fillEqually
        lists.spacing = 12
        lists.heightAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        playlistsList.onToggle = { [weak self] k, on in self?.toggle(\.playlistIds, Int64(k)!, on) }
        artistsList.onToggle = { [weak self] k, on in self?.toggle(\.artists, k, on) }
        albumsList.onToggle = { [weak self] k, on in self?.toggle(\.albums, k, on) }
        genresList.onToggle = { [weak self] k, on in self?.toggle(\.genres, k, on) }
        booksList.onToggle = { [weak self] k, on in self?.toggle(\.books, k, on) }
        let bookHeading = NSTextField(labelWithString: "Sync audiobooks:")
        bookHeading.font = .boldSystemFont(ofSize: 12)
        bookLayout.controlSize = .small
        bookLayout.font = .systemFont(ofSize: 11)
        bookLayout.addItems(withTitles: ["Audiobooks/Author/Book/", "Audiobooks/Author - Book/"])
        bookLayout.target = self
        bookLayout.action = #selector(layoutChanged)
        let layoutLabel = NSTextField(labelWithString: "Folders on the device:")
        layoutLabel.font = .systemFont(ofSize: 11)
        for b in [combineCheck, junkCheck] { b.target = self; b.action = #selector(bookOptionChanged); b.font = .systemFont(ofSize: 11) }
        adoptButton.bezelStyle = .rounded; adoptButton.controlSize = .small
        adoptButton.target = self; adoptButton.action = #selector(adoptClicked)
        notesLabel.font = .systemFont(ofSize: 10); notesLabel.textColor = .secondaryLabelColor
        notesLabel.preferredMaxLayoutWidth = 260
        notesLabel.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let bookNote = NSTextField(wrappingLabelWithString: "Books go in the player's Audiobooks folder as M4A with chapters (AAC is copied as it is, other formats are converted), so it remembers your place and lets you change speed. Series use Author/Series/N - Title/.")
        bookNote.font = .systemFont(ofSize: 10)
        bookNote.textColor = .secondaryLabelColor
        bookNote.preferredMaxLayoutWidth = 260
        bookNote.setContentCompressionResistancePriority(.required, for: .vertical)
        bookNote.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let bookRadios = NSStackView(views: [bookHeading, booksAll, booksSelected, booksNone,
                                             NSStackView(views: [layoutLabel, bookLayout]), combineCheck, junkCheck, bookNote, adoptButton, notesLabel])
        bookRadios.orientation = .vertical
        bookRadios.alignment = .leading
        bookRadios.spacing = 6
        bookRadios.setCustomSpacing(10, after: booksNone)
        let booksRow = NSStackView(views: [bookRadios, booksList])
        booksRow.orientation = .horizontal
        booksRow.alignment = .top
        booksRow.spacing = 16
        booksList.heightAnchor.constraint(equalToConstant: 150).isActive = true
        podsList.onToggle = { [weak self] k, on in self?.toggle(\.podcastShows, k, on) }
        let podHeading = NSTextField(labelWithString: "Sync podcasts:")
        podHeading.font = .boldSystemFont(ofSize: 12)
        podsFolder.controlSize = .small
        podsFolder.font = .systemFont(ofSize: 11)
        podsFolder.placeholderString = DeviceProfile.innioasisY2.podcastFolder
        podsFolder.target = self
        podsFolder.action = #selector(podcastFolderEdited)
        podsFolder.widthAnchor.constraint(equalToConstant: 150).isActive = true
        let podFolderLabel = NSTextField(labelWithString: "Folder on the device:")
        podFolderLabel.font = .systemFont(ofSize: 11)
        let podNote = NSTextField(wrappingLabelWithString: "Only downloaded episodes you haven't played are copied. Played episodes are removed on the next sync. The folder can be nested, like Audiobooks/Podcasts.")
        podNote.font = .systemFont(ofSize: 10)
        podNote.textColor = .secondaryLabelColor
        podNote.preferredMaxLayoutWidth = 260
        podNote.setContentCompressionResistancePriority(.required, for: .vertical)
        podNote.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let podRadios = NSStackView(views: [podHeading, podsAll, podsSelected, podsNone,
                                            NSStackView(views: [podFolderLabel, podsFolder]), podNote])
        podRadios.orientation = .vertical
        podRadios.alignment = .leading
        podRadios.spacing = 6
        podRadios.setCustomSpacing(10, after: podsNone)
        let podsRow = NSStackView(views: [podRadios, podsList])
        podsRow.orientation = .horizontal
        podsRow.alignment = .top
        podsRow.spacing = 16
        podsList.heightAnchor.constraint(equalToConstant: 130).isActive = true
        // --- options: conversion, autofill, play counts, profile name
        let optHeading = NSTextField(labelWithString: "Options:")
        optHeading.font = .boldSystemFont(ofSize: 12)
        convertCheck.target = self; convertCheck.action = #selector(optionChanged(_:)); convertCheck.font = .systemFont(ofSize: 12)
        convertRate.addItems(withTitles: DeviceSettings.convertChoices.map { "\($0) kbps MP3" })
        convertRate.controlSize = .small; convertRate.font = .systemFont(ofSize: 11)
        convertRate.target = self; convertRate.action = #selector(optionChanged(_:))
        let convertRow = NSStackView(views: [convertCheck, convertRate])
        convertRow.spacing = 6
        let convertNote = NSTextField(wrappingLabelWithString: "Converted copies are kept in the Sync Cache (in your Glir folder), so later syncs are fast. Your library files aren't changed.")
        convertNote.font = .systemFont(ofSize: 10); convertNote.textColor = .secondaryLabelColor
        convertNote.preferredMaxLayoutWidth = 520
        fillSource.addItems(withTitles: AutofillSource.allCases.map(\.title))
        fillSource.controlSize = .small; fillSource.font = .systemFont(ofSize: 11)
        fillSource.target = self; fillSource.action = #selector(optionChanged(_:))
        fillReserve.controlSize = .small; fillReserve.font = .systemFont(ofSize: 11)
        fillReserve.alignment = .right
        fillReserve.widthAnchor.constraint(equalToConstant: 56).isActive = true
        fillReserve.target = self; fillReserve.action = #selector(optionChanged(_:))
        fillAuto.target = self; fillAuto.action = #selector(optionChanged(_:)); fillAuto.font = .systemFont(ofSize: 12)
        fillButton.bezelStyle = .rounded; fillButton.controlSize = .small
        fillButton.target = self; fillButton.action = #selector(autofillClicked)
        let fillLabel = NSTextField(labelWithString: "Fill remaining space with:")
        fillLabel.font = .systemFont(ofSize: 12)
        let reserveLabel = NSTextField(labelWithString: "Keep free (MB):")
        reserveLabel.font = .systemFont(ofSize: 11)
        let fillRow = NSStackView(views: [fillLabel, fillSource, reserveLabel, fillReserve, fillButton])
        fillRow.spacing = 8
        countsBack.target = self; countsBack.action = #selector(optionChanged(_:)); countsBack.font = .systemFont(ofSize: 12)
        profileNameField.controlSize = .small; profileNameField.font = .systemFont(ofSize: 11)
        profileNameField.widthAnchor.constraint(equalToConstant: 200).isActive = true
        profileNameField.target = self; profileNameField.action = #selector(optionChanged(_:))
        let profLabel = NSTextField(labelWithString: "Player profile name:")
        profLabel.font = .systemFont(ofSize: 11)
        let profRow = NSStackView(views: [profLabel, profileNameField])
        queueLabel.font = .systemFont(ofSize: 11); queueLabel.textColor = .secondaryLabelColor
        queueBar.style = .bar; queueBar.isIndeterminate = false; queueBar.minValue = 0; queueBar.maxValue = 1
        queueBar.widthAnchor.constraint(equalToConstant: 300).isActive = true
        queueLabel.isHidden = true; queueBar.isHidden = true
        let optBox = NSStackView(views: [optHeading, convertRow, convertNote, fillRow, fillAuto, countsBack, profRow, queueLabel, queueBar])
        optBox.orientation = .vertical; optBox.alignment = .leading; optBox.spacing = 6
        optBox.setCustomSpacing(10, after: convertNote)
        optBox.setCustomSpacing(10, after: fillAuto)
        manualLabel.font = .systemFont(ofSize: 11)
        manualClear.bezelStyle = .rounded
        manualClear.controlSize = .small
        manualClear.target = self
        manualClear.action = #selector(clearManual)
        let manualRow = NSStackView(views: [manualLabel, manualClear])
        planLabel.font = .systemFont(ofSize: 11)
        planLabel.textColor = .secondaryLabelColor

        settingsBox.orientation = .vertical
        settingsBox.alignment = .leading
        settingsBox.spacing = 8
        for v in [autoSync, onlyChecked, syncHeading, scopeEverything, scopeSelected, scopeNothing] as [NSView] {
            settingsBox.addArrangedSubview(v)
        }
        settingsBox.setCustomSpacing(16, after: onlyChecked)
        settingsBox.addArrangedSubview(lists)
        settingsBox.addArrangedSubview(booksRow)
        settingsBox.addArrangedSubview(podsRow)
        settingsBox.addArrangedSubview(optBox)
        settingsBox.setCustomSpacing(12, after: optBox)
        settingsBox.setCustomSpacing(16, after: lists)
        settingsBox.setCustomSpacing(12, after: booksRow)
        settingsBox.setCustomSpacing(12, after: podsRow)
        settingsBox.addArrangedSubview(manualRow)
        settingsBox.addArrangedSubview(planLabel)
        lists.widthAnchor.constraint(equalTo: settingsBox.widthAnchor).isActive = true
        booksRow.widthAnchor.constraint(equalTo: settingsBox.widthAnchor).isActive = true
        podsRow.widthAnchor.constraint(equalTo: settingsBox.widthAnchor).isActive = true

        capacity.translatesAutoresizingMaskIntoConstraints = false
        legend.font = .systemFont(ofSize: 11)
        legend.textColor = .secondaryLabelColor

        let settingsScroll = NSScrollView()
        settingsScroll.drawsBackground = false
        settingsScroll.hasVerticalScroller = true
        settingsScroll.autohidesScrollers = true
        settingsScroll.borderType = .noBorder
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        settingsBox.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(settingsBox)
        settingsScroll.documentView = doc
        self.settingsScroll = settingsScroll
        NSLayoutConstraint.activate([
            doc.leadingAnchor.constraint(equalTo: settingsScroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: settingsScroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: settingsScroll.contentView.topAnchor),
            settingsBox.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            settingsBox.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -14),
            settingsBox.topAnchor.constraint(equalTo: doc.topAnchor),
            settingsBox.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -8),
        ])
        for v in [header, setupBox, settingsScroll, capacity, legend] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            setupBox.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 22),
            setupBox.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            setupBox.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor),
            settingsScroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 18),
            settingsScroll.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            settingsScroll.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: 14),
            settingsScroll.bottomAnchor.constraint(equalTo: capacity.topAnchor, constant: -14),
            capacity.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            capacity.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            capacity.heightAnchor.constraint(equalToConstant: 20),
            capacity.bottomAnchor.constraint(equalTo: legend.topAnchor, constant: -6),
            legend.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            legend.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
        view = root

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(refreshFromNotification), name: .devicesChanged, object: nil)
        nc.addObserver(self, selector: #selector(refreshFromNotification), name: .syncFinished, object: nil)
        nc.addObserver(self, selector: #selector(refreshFromNotification), name: .libraryChanged, object: nil)
        nc.addObserver(self, selector: #selector(refreshFromNotification), name: .playlistsChanged, object: nil)
        nc.addObserver(self, selector: #selector(refreshFromNotification), name: .podcastsChanged, object: nil)
        nc.addObserver(self, selector: #selector(syncProgress), name: .syncProgress, object: nil)
    }

    // MARK: Refresh

    @objc private func refreshFromNotification() { if volume != nil { refresh() } }

    /// Playlists as checklist rows, folders first-class with their children indented beneath them.
    static func playlistRows(_ all: [Playlist]) -> [(key: String, title: String)] {
        var out: [(key: String, title: String)] = []
        func walk(_ parent: Int64?, _ depth: Int) {
            for p in PlaylistResolver.children(of: parent, in: all) {
                let tag = p.isFolder ? " (folder)" : (p.isSmart ? " (smart)" : "")
                out.append((String(p.id!), String(repeating: "    ", count: depth) + p.name + tag))
                if p.isFolder { walk(p.id, depth + 1) }
            }
        }
        walk(nil, 0)
        return out
    }

    func refresh() {
        guard isViewLoaded, let url = volume, let d = devices.device(at: url) else { return }
        if nameLabel.currentEditor() == nil { nameLabel.stringValue = d.displayName }
        nameLabel.isEditable = d.isSetUp
        let f = ByteCountFormatter()
        var detail = "\(d.isSetUp ? d.profile.displayName : "Not set up") · \(f.string(fromByteCount: d.totalBytes)) · \(d.format) · \(url.path)"
        if let last = d.settings.lastSync {
            detail += "\nLast synced " + (Date().timeIntervalSince(last) < 60 ? "just now"
                : RelativeDateTimeFormatter().localizedString(for: last, relativeTo: Date()))
        }
        detailLabel.stringValue = detail
        setupBox.isHidden = d.isSetUp
        settingsScroll?.isHidden = !d.isSetUp
        syncButton.isHidden = !d.isSetUp
        syncAllButton.isHidden = devices.setUpDeviceCount < 2
        let busy = devices.syncingVolume == url
        let waiting = devices.queue.isQueued(url.path) && !busy
        syncButton.title = busy ? "Cancel Sync" : (waiting ? "Waiting…" : "Sync")
        syncButton.isEnabled = !waiting
        ejectButton.isEnabled = !busy
        if !d.isSetUp {
            if setupName.stringValue.isEmpty { setupName.stringValue = d.volumeName }
        } else {
            let s = d.settings
            autoSync.state = s.autoSync ? .on : .off
            onlyChecked.state = s.onlyChecked ? .on : .off
            scopeEverything.state = s.scope == .everything ? .on : .off
            scopeSelected.state = s.scope == .selected ? .on : .off
            scopeNothing.state = s.scope == .nothing ? .on : .off
            let enabled = s.scope == .selected
            let music = store.tracks.filter { $0.mediaKind == "music" }
            playlistsList.items = Self.playlistRows(store.playlists)
            playlistsList.checked = Set(s.playlistIds.map(String.init))
            let artistNames = Set(music.map(\.effectiveAlbumArtist).filter { !$0.isEmpty })
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            artistsList.items = artistNames.map { ($0, $0) }
            artistsList.checked = s.artists
            let albumKeys = Set(music.filter { !$0.album.isEmpty }.map(DeviceSettings.albumKey))
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            albumsList.items = albumKeys.map { ($0, $0) }
            albumsList.checked = s.albums
            let genres = Set(music.map(\.genre).filter { !$0.isEmpty }).sorted()
            genresList.items = genres.map { ($0, $0) }
            genresList.checked = s.genres
            for l in [playlistsList, artistsList, albumsList, genresList] { l.isEnabled = enabled }
            booksAll.state = s.audiobookScope == .everything ? .on : .off
            booksSelected.state = s.audiobookScope == .selected ? .on : .off
            booksNone.state = s.audiobookScope == .nothing ? .on : .off
            let bookKeys = Set(store.tracks.filter(\.isAudiobook).map(DeviceSettings.albumKey))
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            booksList.items = bookKeys.map { ($0, $0) }
            booksList.checked = s.books
            booksList.isEnabled = s.audiobookScope == .selected
            bookLayout.selectItem(at: s.nestedBooks ? 0 : 1)
            let ab = AudiobookOptions.resolved(for: s)
            combineCheck.state = ab.combine ? .on : .off
            junkCheck.state = ab.cleanJunk ? .on : .off
            adoptButton.isEnabled = !busy
            notesLabel.stringValue = busy ? "" : devices.lastNotes.joined(separator: "\n")
            notesLabel.isHidden = notesLabel.stringValue.isEmpty
            podsAll.state = s.podcastScope == .everything ? .on : .off
            podsSelected.state = s.podcastScope == .selected ? .on : .off
            podsNone.state = s.podcastScope == .nothing ? .on : .off
            podsList.items = store.podcasts.shows.map { ($0.feedURL, $0.displayTitle) }
            podsList.checked = s.podcastShows
            podsList.isEnabled = s.podcastScope == .selected
            if podsFolder.currentEditor() == nil { podsFolder.stringValue = s.podcastFolder ?? "" }
            convertCheck.state = s.convertKbps != nil ? .on : .off
            convertRate.selectItem(at: DeviceSettings.convertChoices.firstIndex(of: s.convertKbps ?? 128) ?? 0)
            convertRate.isEnabled = s.convertKbps != nil
            fillSource.selectItem(at: AutofillSource.allCases.firstIndex(of: s.autofill.source) ?? 0)
            if fillReserve.currentEditor() == nil { fillReserve.stringValue = String(s.autofill.reserveMB) }
            fillAuto.state = s.autofill.onAutoSync ? .on : .off
            countsBack.state = s.syncPlayCountsBack ? .on : .off
            if profileNameField.currentEditor() == nil { profileNameField.stringValue = s.profileName ?? "" }
            profileNameField.placeholderString = DeviceProfile.named(d.identity?.profileId ?? "").displayName
            fillButton.isEnabled = !busy
            let q = devices.queue
            let others = q.pending.count + (q.current == nil || q.current == url.path ? 0 : 1)
            queueLabel.isHidden = q.isIdle || q.batchTotal < 2
            queueBar.isHidden = queueLabel.isHidden
            if !queueLabel.isHidden {
                queueLabel.stringValue = "Sync queue: \(q.batchDone) of \(q.batchTotal) devices done" + (others > 0 ? ", \(others) waiting" : "")
                queueBar.doubleValue = q.fraction(currentFraction: 0)
            }
            manualLabel.stringValue = s.manualTrackIds.isEmpty
                ? "Tip: drag songs onto the device in the sidebar to add them to it."
                : "\(s.manualTrackIds.count) song\(s.manualTrackIds.count == 1 ? "" : "s") added by dragging (always synced)."
            manualClear.isHidden = s.manualTrackIds.isEmpty
            if !busy { updatePlanSummary(d) }
        }
        let music = d.manifest.bytesOnDevice
        let used = max(0, d.totalBytes - d.freeBytes)
        capacity.total = d.totalBytes
        capacity.music = min(music, used)
        capacity.other = max(0, used - music)
        let legendText = NSMutableAttributedString()
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        func add(_ swatch: NSColor, _ text: String) {
            legendText.append(NSAttributedString(string: "● ", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: swatch]))
            legendText.append(NSAttributedString(string: text + "       ", attributes: base))
        }
        add(CapacityBar.musicColor, "Music \(f.string(fromByteCount: music)) (\(d.manifest.tracks.count) songs)")
        add(CapacityBar.otherColor, "Other \(f.string(fromByteCount: max(0, used - music)))")
        add(NSColor(white: 0.8, alpha: 1), "Free \(f.string(fromByteCount: d.freeBytes))")
        legend.attributedStringValue = legendText
    }

    private func updatePlanSummary(_ d: DeviceInfo) {
        let plan = devices.plan(for: d)
        let f = ByteCountFormatter()
        if plan.isEmpty {
            let books = Set(plan.desired.filter(\.isAudiobook).map(DeviceSettings.albumKey)).count
            let songs = plan.desired.filter { !$0.isSpoken }.count
            let pods = plan.desired.filter(\.isPodcast).count
            planLabel.stringValue = "Up to date: \(songs) songs, \(books) book\(books == 1 ? "" : "s"), \(pods) podcast episode\(pods == 1 ? "" : "s"), \(plan.playlists.filter { !$0.trackIds.isEmpty }.count) playlists."
        } else {
            var parts: [String] = []
            if !plan.copies.isEmpty {
                let bookFiles = plan.copies.filter(\.track.isAudiobook).count
                let podFiles = plan.copies.filter(\.track.isPodcast).count
                let songs = plan.copies.count - bookFiles - podFiles
                var what: [String] = []
                if songs > 0 { what.append("\(songs) song\(songs == 1 ? "" : "s")") }
                if bookFiles > 0 { what.append("\(bookFiles) audiobook file\(bookFiles == 1 ? "" : "s")") }
                if podFiles > 0 { what.append("\(podFiles) podcast episode\(podFiles == 1 ? "" : "s")") }
                parts.append("copy " + what.joined(separator: " and ") + " (\(f.string(fromByteCount: plan.bytesToCopy)))")
            }
            let fills = plan.copies.filter { plan.autofillIds.contains($0.track.id ?? -1) }.count
            if fills > 0 { parts[parts.count - 1] += ", \(fills) of them autofill" }
            let conv = plan.copies.filter { $0.convertKbps != nil }.count
            if conv > 0 { parts[parts.count - 1] += ", \(conv) converted" }
            if !plan.deletions.isEmpty { parts.append("remove \(plan.deletions.count)") }
            planLabel.stringValue = "Next sync will " + parts.joined(separator: " and ") + "."
            if plan.bytesToCopy - plan.bytesToFree > d.freeBytes {
                planLabel.stringValue += "  ⚠️ Not enough free space."
            }
        }
    }

    @objc private func syncProgress(_ n: Notification) {
        guard let url = volume, devices.syncingVolume == url,
              let done = n.userInfo?["done"] as? Int, let total = n.userInfo?["total"] as? Int else { return }
        syncButton.title = "Cancel Sync"
        ejectButton.isEnabled = false
        let dev = (n.userInfo?["queueTotal"] as? Int).map { "device \(n.userInfo?["queueIndex"] as? Int ?? 1) of \($0), " } ?? ""
        planLabel.stringValue = "Syncing… \(dev)\(done) of \(total): \(n.userInfo?["name"] as? String ?? "")"
        if let f = n.userInfo?["queueFraction"] as? Double { queueBar.doubleValue = f; queueBar.isHidden = false; queueLabel.isHidden = false
            queueLabel.stringValue = "Syncing \(dev)\(n.userInfo?["device"] as? String ?? "")" }
    }

    // MARK: Actions

    @objc private func nameEdited() {
        guard let url = volume else { return }
        devices.rename(url, to: nameLabel.stringValue)
        view.window?.makeFirstResponder(nil)
    }

    @objc private func setUpClicked() {
        guard let url = volume else { return }
        let name = setupName.stringValue.trimmingCharacters(in: .whitespaces)
        let profile = DeviceProfile.all[max(0, setupProfile.indexOfSelectedItem)]
        do {
            try devices.setUp(url, name: name.isEmpty ? url.lastPathComponent : name, profile: profile)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func settingChanged(_ sender: NSButton) {
        guard let url = volume else { return }
        devices.updateSettings(url) { s in
            switch sender {
            case autoSync: s.autoSync = sender.state == .on
            case onlyChecked: s.onlyChecked = sender.state == .on
            case scopeEverything: s.scope = .everything
            case scopeSelected: s.scope = .selected
            case scopeNothing: s.scope = .nothing
            case booksAll: s.audiobookScope = .everything
            case booksSelected: s.audiobookScope = .selected
            case booksNone: s.audiobookScope = .nothing
            case podsAll: s.podcastScope = .everything
            case podsSelected: s.podcastScope = .selected
            case podsNone: s.podcastScope = .nothing
            default: break
            }
        }
        refresh()
    }

    func scrollToBooksForDemo() {
        guard let doc = settingsScroll?.documentView else { return }
        doc.layoutSubtreeIfNeeded()
        let r = adoptButton.convert(adoptButton.bounds, to: doc).union(notesLabel.convert(notesLabel.bounds, to: doc))
        doc.scrollToVisible(r.insetBy(dx: 0, dy: -60))
    }

    func scrollToBottomForDemo() {
        guard let sv = settingsScroll, let doc = sv.documentView else { return }
        doc.scroll(NSPoint(x: 0, y: max(0, doc.bounds.height - sv.contentView.bounds.height)))
    }

    @objc private func podcastFolderEdited() {
        guard let url = volume else { return }
        let raw = podsFolder.stringValue.trimmingCharacters(in: .whitespaces)
        let clean = raw.isEmpty ? nil : DeviceProfile.cleanFolder(raw)
        devices.updateSettings(url) { $0.podcastFolder = (clean == DeviceProfile.innioasisY2.podcastFolder) ? nil : clean }
        view.window?.makeFirstResponder(nil)
        refresh()
    }

    @objc private func optionChanged(_ sender: Any?) {
        guard let url = volume else { return }
        let rate = DeviceSettings.convertChoices[max(0, convertRate.indexOfSelectedItem)]
        let mb = Int(fillReserve.stringValue.trimmingCharacters(in: .whitespaces)) ?? 500
        devices.updateSettings(url) { s in
            s.convertKbps = self.convertCheck.state == .on ? rate : nil
            s.autofill.source = AutofillSource.allCases[max(0, self.fillSource.indexOfSelectedItem)]
            s.autofill.reserveMB = min(max(mb, 0), 100_000)
            s.autofill.onAutoSync = self.fillAuto.state == .on
            s.syncPlayCountsBack = self.countsBack.state == .on
            let n = self.profileNameField.stringValue.trimmingCharacters(in: .whitespaces)
            s.profileName = n.isEmpty ? nil : n
        }
        view.window?.makeFirstResponder(nil)
        refresh()
    }

    @objc private func autofillClicked() {
        guard let url = volume else { return }
        optionChanged(nil)
        devices.autofill(url)
        refresh()
    }

    @objc private func syncAllClicked() {
        devices.syncAll()
        refresh()
    }

    @objc private func bookOptionChanged() {
        guard let url = volume else { return }
        devices.updateSettings(url) { s in
            s.combineMultipart = self.combineCheck.state == .on
            s.cleanJunk = self.junkCheck.state == .on
        }
        refresh()
    }

    @objc private func adoptClicked() {
        guard let url = volume, let d = devices.device(at: url), let window = view.window else { return }
        if d.manifest.belongsToAnotherLibrary(LibraryPaths.libraryID) {
            let a = NSAlert(); a.messageText = "This device belongs to another Glir library"
            a.informativeText = "Sync it from that library, or replace its contents with a normal sync first."
            a.beginSheetModal(for: window); return
        }
        adoptButton.isEnabled = false
        adoptButton.title = "Scanning…"
        Task { @MainActor in
            let result = await devices.scanForAdoption(url)
            adoptButton.title = "Adopt Existing Audiobooks…"
            adoptButton.isEnabled = true
            guard let result else { return }
            let a = NSAlert()
            if result.matched.isEmpty && result.unmatched.isEmpty {
                a.messageText = "No unmanaged audiobooks found"
                a.informativeText = "Everything in the device's Audiobooks folder is already managed by Glir, or the folder is empty."
                _ = await a.beginSheetModal(for: window); return
            }
            a.messageText = "Adopt existing audiobooks"
            a.informativeText = "\(result.matched.count) file\(result.matched.count == 1 ? "" : "s") match books in your library and \(result.unmatched.count) don't. Adopted files stay exactly where they are; Glir just remembers them as its own so they aren't copied again (and removes them only if you later deselect the book). Unmatched files are left alone."
            var text = "MATCHED (\(result.matched.count))\n"
            for m in result.matched { text += "  \(m.file.path)  ->  \(FileNaming.bookTitle(m.tracks[0])) [\(m.reason)]\n" }
            text += "\nNOT MATCHED (\(result.unmatched.count))\n"
            for f in result.unmatched { text += "  \(f.path)\n" }
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 220))
            tv.isEditable = false; tv.font = .monospacedSystemFont(ofSize: 10, weight: .regular); tv.string = text
            let sv = NSScrollView(frame: tv.frame); sv.documentView = tv; sv.hasVerticalScroller = true; sv.borderType = .bezelBorder
            a.accessoryView = sv
            if !result.matched.isEmpty { a.addButton(withTitle: "Adopt \(result.matched.count) File\(result.matched.count == 1 ? "" : "s")") }
            a.addButton(withTitle: result.matched.isEmpty ? "OK" : "Cancel")
            a.beginSheetModal(for: window) { resp in
                if resp == .alertFirstButtonReturn, !result.matched.isEmpty { self.devices.adopt(result, on: url); self.refresh() }
            }
        }
    }

    @objc private func layoutChanged() {
        guard let url = volume else { return }
        devices.updateSettings(url) { $0.nestedBooks = self.bookLayout.indexOfSelectedItem == 0 }
        refresh()
    }

    private func toggle<T: Hashable>(_ kp: WritableKeyPath<DeviceSettings, Set<T>>, _ value: T, _ on: Bool) {
        guard let url = volume else { return }
        devices.updateSettings(url) { s in
            if on { s[keyPath: kp].insert(value) } else { s[keyPath: kp].remove(value) }
        }
        if let d = devices.device(at: url) { updatePlanSummary(d) }
    }

    @objc private func clearManual() {
        guard let url = volume else { return }
        devices.updateSettings(url) { $0.manualTrackIds = [] }
        refresh()
    }

    @objc private func syncClicked() {
        guard let url = volume else { return }
        if devices.syncingVolume == url { devices.cancelSync() } else { devices.sync(url) }
        refresh()
    }

    @objc private func ejectClicked() {
        guard let url = volume else { return }
        devices.eject(url)
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }
