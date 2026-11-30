import AppKit
import GlirCore

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate {
    let store: LibraryStore
    let player: PlayerController
    let devices: DeviceManager
    let cds: CDManager
    let cdView: CDViewController
    let sourceList: SourceListController
    let trackList: TrackListController
    let deviceView: DeviceViewController
    private let contentHost = NSView()

    private let lcd = LCDView()
    private let searchField = NSSearchField()
    private let statusLabel = Theme.etchedLabel()
    private let playButton = AquaButton(glyph: .play, size: NSSize(width: 40, height: 40))
    private let shuffleButton = AquaButton(glyph: .symbol("shuffle"), shape: .roundedRect, size: NSSize(width: 30, height: 22))
    private let repeatButton = AquaButton(glyph: .symbol("repeat"), shape: .roundedRect, size: NSSize(width: 30, height: 22))
    private let volume = NSSlider(value: 0.8, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let split = NSSplitView()
    private var importStatus: String?

    init(store: LibraryStore, player: PlayerController, devices: DeviceManager, cds: CDManager) {
        self.store = store
        self.player = player
        self.devices = devices
        self.cds = cds
        cdView = CDViewController(cds: cds)
        sourceList = SourceListController(store: store, devices: devices, cds: cds)
        trackList = TrackListController(store: store, player: player)
        deviceView = DeviceViewController(devices: devices, store: store)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Glir"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 820, height: 420)
        window.appearance = NSAppearance(named: .aqua)
        super.init(window: window)
        window.delegate = self
        buildLayout()
        wire()
        window.setFrameAutosaveName("GlirMainWindow")
        if !window.setFrameUsingName("GlirMainWindow") { window.center() }
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    private func buildLayout() {
        let root = MetalBackgroundView()
        window!.contentView = root

        // top bar: transport, volume, LCD, search
        let prev = AquaButton(glyph: .previous, size: NSSize(width: 30, height: 30))
        let next = AquaButton(glyph: .next, size: NSSize(width: 30, height: 30))
        prev.action = { [weak self] in self?.player.previous() }
        next.action = { [weak self] in self?.player.next() }
        playButton.action = { [weak self] in self?.player.togglePlayPause() }

        volume.controlSize = .small
        volume.translatesAutoresizingMaskIntoConstraints = false
        volume.target = self
        volume.action = #selector(volumeChanged)
        volume.floatValue = player.volume
        let volLow = NSImageView(image: NSImage(systemSymbolName: "speaker.fill", accessibilityDescription: nil)!)
        let volHigh = NSImageView(image: NSImage(systemSymbolName: "speaker.wave.3.fill", accessibilityDescription: nil)!)
        for v in [volLow, volHigh] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.contentTintColor = NSColor(white: 0.25, alpha: 1)
            v.symbolConfiguration = .init(pointSize: 9, weight: .regular)
        }

        lcd.translatesAutoresizingMaskIntoConstraints = false
        lcd.onSeek = { [weak self] f in self?.player.seek(toFraction: f) }

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Search"
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.controlSize = .small
        searchField.font = .systemFont(ofSize: 11)
        let searchLabel = Theme.etchedLabel("Search", size: 10)

        // middle: inset split view
        let frame = InsetBorderView()
        frame.translatesAutoresizingMaskIntoConstraints = false
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.translatesAutoresizingMaskIntoConstraints = false
        split.addArrangedSubview(sourceList.view)
        split.addArrangedSubview(contentHost)
        show(trackList.view)
        split.setHoldingPriority(.init(260), forSubviewAt: 0)
        frame.addSubview(split)

        // bottom bar
        let plus = AquaButton(glyph: .symbol("plus"), shape: .roundedRect, size: NSSize(width: 30, height: 22))
        plus.toolTipText = "New Playlist"
        plus.action = { [weak self] in self?.newPlaylist(nil) }
        shuffleButton.toolTipText = "Shuffle"
        shuffleButton.action = { [weak self] in self?.toggleShuffle(nil) }
        repeatButton.toolTipText = "Repeat"
        repeatButton.action = { [weak self] in self?.cycleRepeat(nil) }
        statusLabel.alignment = .center

        for v in [prev, playButton, next, volLow, volume, volHigh, lcd, searchField, searchLabel, frame,
                  plus, shuffleButton, repeatButton, statusLabel] as [NSView] { root.addSubview(v) }

        let topCenter: CGFloat = 46
        NSLayoutConstraint.activate([
            prev.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            prev.centerYAnchor.constraint(equalTo: root.topAnchor, constant: topCenter),
            playButton.leadingAnchor.constraint(equalTo: prev.trailingAnchor, constant: 4),
            playButton.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
            next.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: 4),
            next.centerYAnchor.constraint(equalTo: prev.centerYAnchor),

            volLow.leadingAnchor.constraint(equalTo: next.trailingAnchor, constant: 14),
            volLow.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
            volume.leadingAnchor.constraint(equalTo: volLow.trailingAnchor, constant: 3),
            volume.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
            volume.widthAnchor.constraint(equalToConstant: 80),
            volHigh.leadingAnchor.constraint(equalTo: volume.trailingAnchor, constant: 3),
            volHigh.centerYAnchor.constraint(equalTo: prev.centerYAnchor),

            lcd.centerXAnchor.constraint(equalTo: root.centerXAnchor).withPriority(.defaultLow),
            lcd.leadingAnchor.constraint(greaterThanOrEqualTo: volHigh.trailingAnchor, constant: 16),
            lcd.trailingAnchor.constraint(lessThanOrEqualTo: searchField.leadingAnchor, constant: -16),
            lcd.widthAnchor.constraint(equalToConstant: 440).withPriority(.init(600)),
            lcd.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
            lcd.heightAnchor.constraint(equalToConstant: 52),
            lcd.centerYAnchor.constraint(equalTo: root.topAnchor, constant: topCenter + 2),

            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            searchField.centerYAnchor.constraint(equalTo: prev.centerYAnchor, constant: -4),
            searchField.widthAnchor.constraint(equalToConstant: 170),
            searchLabel.centerXAnchor.constraint(equalTo: searchField.centerXAnchor),
            searchLabel.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 2),

            frame.topAnchor.constraint(equalTo: root.topAnchor, constant: 84),
            frame.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            frame.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            frame.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -38),
            split.topAnchor.constraint(equalTo: frame.topAnchor, constant: 1),
            split.leadingAnchor.constraint(equalTo: frame.leadingAnchor, constant: 1),
            split.trailingAnchor.constraint(equalTo: frame.trailingAnchor, constant: -1),
            split.bottomAnchor.constraint(equalTo: frame.bottomAnchor, constant: -1),
            sourceList.view.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            contentHost.widthAnchor.constraint(greaterThanOrEqualToConstant: 400),

            plus.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            plus.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -19),
            shuffleButton.leadingAnchor.constraint(equalTo: plus.trailingAnchor, constant: 6),
            shuffleButton.centerYAnchor.constraint(equalTo: plus.centerYAnchor),
            repeatButton.leadingAnchor.constraint(equalTo: shuffleButton.trailingAnchor, constant: 6),
            repeatButton.centerYAnchor.constraint(equalTo: plus.centerYAnchor),
            statusLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: plus.centerYAnchor),
        ])
    }

    private var didSetInitialSplit = false

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeFirstResponder(trackList.table)
        guard !didSetInitialSplit else { return }
        didSetInitialSplit = true
        let saved = UserDefaults.standard.double(forKey: "sidebarWidth")
        window?.contentView?.layoutSubtreeIfNeeded()
        split.setPosition(saved > 0 ? saved : 190, ofDividerAt: 0)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard didSetInitialSplit else { return }
        UserDefaults.standard.set(Double(sourceList.view.frame.width), forKey: "sidebarWidth")
    }

    private func show(_ v: NSView) {
        guard v.superview !== contentHost else { return }
        contentHost.subviews.forEach { $0.removeFromSuperview() }
        v.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: contentHost.topAnchor),
            v.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
        ])
    }

    private func sourceSelected(_ s: Source) {
        switch s {
        case .device(let url):
            show(deviceView.view)
            deviceView.volume = url
            searchField.isEnabled = false
            statusLabel.stringValue = ""
        case .cd(let url):
            show(cdView.view)
            cdView.volume = url
            searchField.isEnabled = false
            statusLabel.stringValue = ""
        default:
            show(trackList.view)
            searchField.isEnabled = true
            trackList.source = s
            trackList.updateStatus()
        }
    }

    private func wire() {
        sourceList.onSelect = { [weak self] s in self?.sourceSelected(s) }
        trackList.onStatusChange = { [weak self] s in self?.statusLabel.stringValue = s }
        trackList.onGetInfo = { [weak self] in self?.getInfo(nil) }
        trackList.onIdentify = { [weak self] in self?.identifyBySound(nil) }
        cds.onNewDisc = { [weak self] url in self?.sourceList.select(.cd(url)) }
        trackList.onLookUp = { [weak self] in self?.lookUpOnline(nil) }
        trackList.onGetArtwork = { [weak self] in self?.getAlbumArtwork(nil) }
        trackList.updateStatus()
        player.queueProvider = { [weak self] in self?.trackList.currentQueue() }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(refreshLCD), name: .playerStateChanged, object: nil)
        nc.addObserver(self, selector: #selector(refreshLCD), name: .playerTick, object: nil)
        nc.addObserver(self, selector: #selector(importProgress(_:)), name: .importProgress, object: nil)
        nc.addObserver(self, selector: #selector(importFinished), name: .importFinished, object: nil)
        nc.addObserver(self, selector: #selector(syncProgress(_:)), name: .syncProgress, object: nil)
        nc.addObserver(self, selector: #selector(importFinished), name: .syncFinished, object: nil)
        refreshLCD()
    }

    // MARK: LCD

    @objc private func refreshLCD() {
        playButton.glyph = player.isPlaying ? .pause : .play
        shuffleButton.isOn = player.shuffle
        repeatButton.isOn = player.repeatMode != .off
        repeatButton.glyph = .symbol(player.repeatMode == .one ? "repeat.1" : "repeat")
        if importStatus != nil { return }   // import progress owns the LCD
        if let t = player.currentTrack {
            lcd.line1 = t.title
            lcd.line2 = [t.artist, t.album].filter { !$0.isEmpty }.joined(separator: " — ")
            lcd.duration = player.duration
            lcd.elapsed = player.currentTime
            lcd.showsProgress = true
        } else {
            lcd.line1 = "Glir"
            lcd.line2 = store.tracks.isEmpty ? "Drag music here, or choose File ▸ Add to Library…" : ""
            lcd.showsProgress = false
        }
    }

    @objc private func importProgress(_ n: Notification) {
        guard let i = n.userInfo?["index"] as? Int, let total = n.userInfo?["total"] as? Int,
              let name = n.userInfo?["name"] as? String else { return }
        importStatus = name
        lcd.line1 = "\(n.userInfo?["verb"] as? String ?? "Importing") “\(name)”"
        lcd.line2 = "\(i) of \(total)"
        lcd.activity = Double(i - 1) / Double(max(total, 1))
    }

    @objc private func syncProgress(_ n: Notification) {
        guard let done = n.userInfo?["done"] as? Int, let total = n.userInfo?["total"] as? Int else { return }
        let device = n.userInfo?["device"] as? String ?? "device"
        importStatus = device
        lcd.line1 = "Syncing “\(device)”"
        lcd.line2 = total > 1 ? "\(done) of \(total) — \(n.userInfo?["name"] as? String ?? "")" : (n.userInfo?["name"] as? String ?? "")
        lcd.activity = Double(done) / Double(max(total, 1))
    }

    @objc private func importFinished() {
        importStatus = nil
        lcd.activity = nil
        refreshLCD()
    }

    // MARK: Actions (also targets of the main menu)

    @objc func volumeChanged() { player.volume = volume.floatValue }
    @objc func searchChanged() { trackList.searchText = searchField.stringValue }
    func setSearch(_ text: String) { searchField.stringValue = text; searchChanged() }
    @objc func focusSearch(_ sender: Any?) { window?.makeFirstResponder(searchField) }
    @objc func playPause(_ sender: Any?) { player.togglePlayPause() }
    @objc func nextTrack(_ sender: Any?) { player.next() }
    @objc func previousTrack(_ sender: Any?) { player.previous() }
    @objc func toggleShuffle(_ sender: Any?) { player.shuffle.toggle() }
    @objc func cycleRepeat(_ sender: Any?) {
        switch player.repeatMode {
        case .off: player.repeatMode = .all
        case .all: player.repeatMode = .one
        case .one: player.repeatMode = .off
        }
    }
    @objc func volumeUp(_ sender: Any?) { volume.floatValue = min(1, volume.floatValue + 0.1); volumeChanged() }
    @objc func volumeDown(_ sender: Any?) { volume.floatValue = max(0, volume.floatValue - 0.1); volumeChanged() }

    @objc func newPlaylist(_ sender: Any?) {
        if let id = store.createPlaylist(name: "untitled playlist")?.id { sourceList.beginRename(playlist: id) }
    }

    @objc func newPlaylistFromSelection(_ sender: Any?) {
        if let id = trackList.newPlaylistFromSelection() { sourceList.beginRename(playlist: id) }
    }

    @objc func addToLibrary(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose music files or folders. Non-MP3 files will be converted to MP3."
        panel.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .OK else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                if case .playlist(let pid) = self.trackList.source {
                    self.store.importURLs(panel.urls, addTo: pid)
                } else {
                    self.store.importURLs(panel.urls)
                }
            }
        }
    }

    @objc func showInFinder(_ sender: Any?) { trackList.showInFinder() }

    private lazy var infoWindow: InfoWindowController = {
        let w = InfoWindowController(store: store)
        w.navigate = { [weak self] id, delta in self?.trackList.neighbor(of: id, delta: delta) }
        return w
    }()

    lazy var lookupWindow = LookupWindowController(store: store)

    @objc func lookUpOnline(_ sender: Any?) {
        let sel = trackList.selectedTracks()
        guard !sel.isEmpty else { NSSound.beep(); return }
        lookupWindow.start(sel)
    }

    lazy var settingsWindow = SettingsWindowController()
    @objc func showSettings(_ sender: Any?) { settingsWindow.showWindow(nil) }

    /// Fingerprints the selected files, identifies them with AcoustID, groups them into albums,
    /// and opens the lookup window on the result.
    @objc func identifyBySound(_ sender: Any?) {
        let sel = trackList.selectedTracks()
        guard !sel.isEmpty else { NSSound.beep(); return }
        guard Fingerprinter.fpcalc != nil else {
            let a = NSAlert(); a.messageText = "Identify by Sound needs Chromaprint's fpcalc tool, which wasn't found."; a.runModal(); return
        }
        guard !Prefs.acoustIDKey.isEmpty else {
            let a = NSAlert()
            a.messageText = "Add your AcoustID key first"
            a.informativeText = "Identifying songs by sound uses the free AcoustID service. Register an application at acoustid.org and paste its key into Settings."
            a.addButton(withTitle: "Open Settings")
            a.addButton(withTitle: "Cancel")
            if a.runModal() == .alertFirstButtonReturn { showSettings(nil) }
            return
        }
        let key = Prefs.acoustIDKey
        let urls = sel.map { store.url(for: $0) }
        Task {
            var per: [Int: [AcoustIDMatch]] = [:]
            var failed: [String] = []
            for (i, url) in urls.enumerated() {
                NotificationCenter.default.post(name: .importProgress, object: nil, userInfo:
                    ["index": i + 1, "total": urls.count, "name": sel[i].title, "verb": "Identifying"])
                do {
                    let fp = try await Task.detached { try Fingerprinter.fingerprint(url) }.value
                    per[i] = try await AcoustIDClient.shared.lookup(fp, apiKey: key)
                } catch let e as AcoustIDError {
                    NotificationCenter.default.post(name: .importFinished, object: nil)
                    NSAlert(error: e).runModal()
                    return
                } catch {
                    failed.append("\(sel[i].title): \(error.localizedDescription)")
                }
            }
            NotificationCenter.default.post(name: .importFinished, object: nil)
            let groups = IdentifyGrouping.groups(per)
            let identified = Set(groups.flatMap(\.indices))
            let unknown = sel.indices.filter { !identified.contains($0) }.map { sel[$0].title }
            log("identify: \(identified.count) of \(sel.count) identified in \(groups.count) group(s)")
            if groups.isEmpty {
                let a = NSAlert()
                a.messageText = "Couldn't identify these songs"
                a.informativeText = "AcoustID had no confident match. You can still use Look Up Online to search by name."
                    + (failed.isEmpty ? "" : "\n\n" + failed.prefix(5).joined(separator: "\n"))
                a.runModal()
                return
            }
            let jobs = groups.map { g in
                LookupJob(tracks: g.indices.map { sel[$0] },
                          hints: Dictionary(uniqueKeysWithValues: g.indices.enumerated().compactMap { pos, i in g.hints[i].map { (pos, $0) } }),
                          releaseGroup: g.releaseGroup,
                          recording: g.indices.count == 1 ? g.hints[g.indices[0]] : nil)
            }
            self.lookupWindow.start(jobs: jobs)
            if !unknown.isEmpty {
                log("not identified: \(unknown.joined(separator: ", "))")
            }
        }
    }

    @objc func getAlbumArtwork(_ sender: Any?) {
        let sel = trackList.selectedTracks()
        store.fetchArtwork(for: sel.isEmpty ? store.tracks : sel, onlyMissing: sel.isEmpty)
    }

    @objc func getInfo(_ sender: Any?) {
        let sel = trackList.selectedTracks()
        guard !sel.isEmpty else { NSSound.beep(); return }
        infoWindow.show(sel)
    }

    // MARK: Split view

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { 140 }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { 360 }
}

extension NSLayoutConstraint {
    func withPriority(_ p: NSLayoutConstraint.Priority) -> NSLayoutConstraint { priority = p; return self }
}
