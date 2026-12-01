import AppKit
import AVKit
import GlirCore

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate, AlbumViewHost, NSMenuItemValidation {
    let store: LibraryStore
    let player: PlayerController
    let devices: DeviceManager
    let cds: CDManager
    let cdView: CDViewController
    let sourceList: SourceListController
    let trackList: TrackListController
    let deviceView: DeviceViewController
    let podcastsView: PodcastsViewController
    let radioView: RadioViewController
    let albumList = AlbumListController()
    let albumGrid = AlbumGridController()
    let browseViews = BrowseKind.allCases.map { BrowseController(kind: $0) }
    let columnBrowser = ColumnBrowserController()
    private let listSplit = NSSplitView()
    private(set) var columnBrowserVisible = !LibraryPaths.isTestMode && UserDefaults.standard.bool(forKey: "columnBrowserVisible")
    private let contentHost = NSView()
    private let contentWrapper = NSView()
    private let geniusContainer = NSView()
    private let geniusBar = GeniusBarView()
    private lazy var relatedPanel = RelatedPanelController(store: store, player: player)
    private var hostTrailingToWrapper: NSLayoutConstraint!, hostTrailingToPanel: NSLayoutConstraint!
    private(set) var geniusSidebarVisible = !LibraryPaths.isTestMode && UserDefaults.standard.bool(forKey: "geniusSidebarVisible")
    private var isGeniusSource: Bool { switch sourceList.selected { case .genius, .mix: return true; default: return false } }
    /// The view mode actually in effect (Genius lists always show as songs).
    private var effectiveViewMode: Int { isGeniusSource ? 0 : viewMode }
    private let viewSwitch = NSSegmentedControl()
    /// 0 = song list, 1 = album list, 2 = grid, 3 = artists, 4 = genres, 5 = composers
    private var viewMode = LibraryPaths.isTestMode ? 0 : UserDefaults.standard.integer(forKey: "viewMode")
    private var showingTracks = true

    private let lcd = LCDView()
    private let searchField = NSSearchField()
    private let statusLabel = Theme.etchedLabel()
    private let playButton = AquaButton(glyph: .play, size: NSSize(width: 40, height: 40))
    private let shuffleButton = AquaButton(glyph: .symbol("shuffle"), shape: .roundedRect, size: NSSize(width: 30, height: 22))
    private let repeatButton = AquaButton(glyph: .symbol("repeat"), shape: .roundedRect, size: NSSize(width: 30, height: 22))
    private let volume = NSSlider(value: 0.8, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let split = NSSplitView()
    private var importStatus: String?
    var onMiniPlayer: (() -> Void)?
    let duplicatesView: DuplicatesViewController
    /// The source that was selected when the duplicates list opened (nil when it isn't showing).
    private var duplicatesSource: Source?
    lazy var housekeeping: Housekeeping = {
        let h = Housekeeping(store: store, window: { [weak self] in self?.window })
        h.currentSource = { [weak self] in self?.sourceList.selected ?? .library }
        h.onSelectPlaylist = { [weak self] id in self?.sourceList.select(.playlist(id)) }
        return h
    }()

    lazy var burnController = BurnController(store: store, window: { [weak self] in self?.window })
    lazy var printController = PrintController(store: store, window: { [weak self] in self?.window })

    init(store: LibraryStore, player: PlayerController, devices: DeviceManager, cds: CDManager) {
        self.store = store
        self.player = player
        self.devices = devices
        self.cds = cds
        cdView = CDViewController(cds: cds)
        sourceList = SourceListController(store: store, devices: devices, cds: cds)
        trackList = TrackListController(store: store, player: player)
        deviceView = DeviceViewController(devices: devices, store: store)
        podcastsView = PodcastsViewController(store: store, player: player)
        radioView = RadioViewController(favorites: RadioFavorites(file: LibraryPaths.root.appendingPathComponent("Radio Stations.json")))
        RadioPlayer.shared.player = player
        duplicatesView = DuplicatesViewController(store: store)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Glir"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 820, height: 420)
        window.collectionBehavior = [.fullScreenPrimary]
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
        playButton.action = { [weak self] in self?.playPause(nil) }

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

        viewSwitch.segmentCount = 6
        viewSwitch.trackingMode = .selectOne
        viewSwitch.segmentStyle = .texturedRounded
        viewSwitch.controlSize = .small
        for (i, (sym, tip)) in [("list.bullet", "Songs"), ("rectangle.grid.1x2", "Album List"), ("square.grid.3x3", "Grid"),
                                         ("person.2", "Artists"), ("guitars", "Genres"), ("pianokeys", "Composers")].enumerated() {
            viewSwitch.setImage(NSImage(systemSymbolName: sym, accessibilityDescription: tip), forSegment: i)
            viewSwitch.setWidth(27, forSegment: i)
            viewSwitch.setToolTip(tip, forSegment: i)
        }
        viewSwitch.selectedSegment = viewMode
        viewSwitch.target = self
        viewSwitch.action = #selector(viewSwitchChanged)
        viewSwitch.translatesAutoresizingMaskIntoConstraints = false
        let viewLabel = Theme.etchedLabel("View", size: 10)

        // middle: inset split view
        let frame = InsetBorderView()
        frame.translatesAutoresizingMaskIntoConstraints = false
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.translatesAutoresizingMaskIntoConstraints = false
        split.addArrangedSubview(sourceList.view)
        split.addArrangedSubview(contentWrapper)
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentWrapper.addSubview(contentHost)
        relatedPanel.view.translatesAutoresizingMaskIntoConstraints = false
        contentWrapper.addSubview(relatedPanel.view)
        hostTrailingToWrapper = contentHost.trailingAnchor.constraint(equalTo: contentWrapper.trailingAnchor)
        hostTrailingToPanel = contentHost.trailingAnchor.constraint(equalTo: relatedPanel.view.leadingAnchor)
        NSLayoutConstraint.activate([
            contentHost.topAnchor.constraint(equalTo: contentWrapper.topAnchor),
            contentHost.bottomAnchor.constraint(equalTo: contentWrapper.bottomAnchor),
            contentHost.leadingAnchor.constraint(equalTo: contentWrapper.leadingAnchor),
            relatedPanel.view.topAnchor.constraint(equalTo: contentWrapper.topAnchor),
            relatedPanel.view.bottomAnchor.constraint(equalTo: contentWrapper.bottomAnchor),
            relatedPanel.view.trailingAnchor.constraint(equalTo: contentWrapper.trailingAnchor),
            relatedPanel.view.widthAnchor.constraint(equalToConstant: 230),
        ])
        relatedPanel.onClose = { [weak self] in self?.toggleGeniusSidebar(nil) }
        applyGeniusSidebar()
        albumList.host = self
        albumGrid.host = self
        browseViews.forEach { $0.albumList.host = self }
        listSplit.isVertical = false
        listSplit.dividerStyle = .thin
        showLibraryView()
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
        let miniButton = AquaButton(glyph: .symbol("rectangle.compress.vertical"), shape: .roundedRect, size: NSSize(width: 30, height: 22))
        miniButton.toolTipText = "Switch to MiniPlayer (⌥⌘M)"
        miniButton.action = { [weak self] in self?.onMiniPlayer?() }

        for v in [prev, playButton, next, volLow, volume, volHigh, lcd, searchField, searchLabel, viewSwitch, viewLabel, frame,
                  plus, shuffleButton, repeatButton, miniButton, statusLabel] as [NSView] { root.addSubview(v) }

        if ProcessInfo.processInfo.environment["GLIR_AIRPLAY_PICKER"] == "1" {   // prototype: system route picker
            let picker = AVRoutePickerView()
            picker.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(picker)
            NSLayoutConstraint.activate([
                picker.leadingAnchor.constraint(equalTo: volHigh.trailingAnchor, constant: 6),
                picker.centerYAnchor.constraint(equalTo: prev.centerYAnchor),
                picker.widthAnchor.constraint(equalToConstant: 24), picker.heightAnchor.constraint(equalToConstant: 24),
            ])
        }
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
            lcd.trailingAnchor.constraint(lessThanOrEqualTo: viewSwitch.leadingAnchor, constant: -16),
            viewSwitch.trailingAnchor.constraint(equalTo: searchField.leadingAnchor, constant: -14),
            viewSwitch.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            viewLabel.centerXAnchor.constraint(equalTo: viewSwitch.centerXAnchor),
            viewLabel.topAnchor.constraint(equalTo: searchLabel.topAnchor),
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
            contentWrapper.widthAnchor.constraint(greaterThanOrEqualToConstant: 400),

            plus.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            plus.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -19),
            shuffleButton.leadingAnchor.constraint(equalTo: plus.trailingAnchor, constant: 6),
            shuffleButton.centerYAnchor.constraint(equalTo: plus.centerYAnchor),
            repeatButton.leadingAnchor.constraint(equalTo: shuffleButton.trailingAnchor, constant: 6),
            repeatButton.centerYAnchor.constraint(equalTo: plus.centerYAnchor),
            miniButton.leadingAnchor.constraint(equalTo: repeatButton.trailingAnchor, constant: 6),
            miniButton.centerYAnchor.constraint(equalTo: plus.centerYAnchor),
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

    func sourceSelected(_ s: Source) {
        switch s {
        case .device(let url):
            showingTracks = false
            viewSwitch.isEnabled = false
            show(deviceView.view)
            deviceView.volume = url
            searchField.isEnabled = false
            statusLabel.stringValue = ""
        case .podcasts:
            showingTracks = false
            viewSwitch.isEnabled = false
            searchField.isEnabled = false
            show(podcastsView.view)
            podcastsView.reload()
            statusLabel.stringValue = podcastsView.statusText
        case .genius, .mix:
            showingTracks = true
            viewSwitch.isEnabled = false
            searchField.isEnabled = true
            trackList.source = s
            showLibraryView()
            trackList.updateStatus()
        case .radioFavorites, .radioDirectory:
            showingTracks = false
            viewSwitch.isEnabled = false
            searchField.isEnabled = false
            show(radioView.view)
            radioView.mode = s == .radioFavorites ? .favorites : .directory
            statusLabel.stringValue = ""
        case .shared(let id):
            showingTracks = true
            viewSwitch.isEnabled = true
            searchField.isEnabled = true
            if let lib = store.shared.library(id), lib.state != .connected, lib.state != .connecting { store.shared.connect(id) }
            trackList.source = s
            showLibraryView()
            trackList.updateStatus()
        case .cd(let url):
            showingTracks = false
            viewSwitch.isEnabled = false
            show(cdView.view)
            cdView.volume = url
            searchField.isEnabled = false
            statusLabel.stringValue = ""
        default:
            showingTracks = true
            viewSwitch.isEnabled = true
            searchField.isEnabled = true
            trackList.source = s
            showLibraryView()
            trackList.updateStatus()
        }
    }

    private func wire() {
        sourceList.onSelect = { [weak self] s in
            guard let self else { return }
            // a playlist refresh re-selects the same source; that shouldn't close the duplicates list
            if self.duplicatesSource == s { return }
            self.duplicatesSource = nil
            self.sourceSelected(s)
        }
        wireGenius()
        sourceList.onEditSmart = { [weak self] id in self?.editSmartPlaylist(id) }
        trackList.onLocate = { [weak self] t in self?.housekeeping.locate(t) }
        duplicatesView.onDone = { [weak self] in
            guard let self else { return }
            self.duplicatesSource = nil
            self.sourceSelected(self.sourceList.selected)
        }
        trackList.onStatusChange = { [weak self] s in self?.statusLabel.stringValue = s }
        trackList.onGetInfo = { [weak self] in self?.getInfo(nil) }
        trackList.onIdentify = { [weak self] in self?.identifyBySound(nil) }
        cds.onNewDisc = { [weak self] url in self?.sourceList.select(.cd(url)) }
        trackList.onLookUp = { [weak self] in self?.lookUpOnline(nil) }
        trackList.onLookUpBook = { [weak self] in self?.lookUpAudiobook(nil) }
        trackList.onGetArtwork = { [weak self] in self?.getAlbumArtwork(nil) }
        trackList.onDisplayedChange = { [weak self] list in self?.displayedChanged(list) }
        trackList.onBrowserBaseChange = { [weak self] base in
            guard let self, self.columnBrowserVisible else { return }
            self.columnBrowser.setBase(base)
        }
        columnBrowser.onChange = { [weak self] sel in self?.columnSelectionChanged(sel) }
        if columnBrowserVisible {
            columnBrowser.setBase(trackList.browserBase)
            if let d = UserDefaults.standard.data(forKey: "columnBrowserSelection"),
               let sel = try? JSONDecoder().decode(ColumnBrowserSelection.self, from: d) { columnBrowser.setSelection(sel) }
            trackList.columnFilter = columnBrowser.selection
            showLibraryView()
        }
        trackList.updateStatus()
        displayedChanged(trackList.displayedTracks)
        ArtworkCache.shared.urlFor = { [weak self] t in self?.store.url(for: t) ?? URL(fileURLWithPath: "/") }
        player.queueProvider = { [weak self] in
            guard let self else { return nil }
            switch self.effectiveViewMode {
            case 1: return self.albumList.currentQueue()
            case 2: return self.albumGrid.currentQueue()
            case 3...5: return self.browseViews[self.viewMode - 3].albumList.currentQueue()
            default: return self.trackList.currentQueue()
            }
        }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(refreshLCD), name: .playerStateChanged, object: nil)
        nc.addObserver(self, selector: #selector(refreshLCD), name: .playerTick, object: nil)
        nc.addObserver(self, selector: #selector(refreshLCD), name: .radioChanged, object: nil)
        nc.addObserver(self, selector: #selector(sharedStatusChanged(_:)), name: .sharedStatus, object: nil)
        nc.addObserver(self, selector: #selector(sharedLibraryChanged(_:)), name: .sharedChanged, object: nil)
        nc.addObserver(forName: .volumeChangedExternally, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { self.volume.floatValue = self.player.volume; RadioPlayer.shared.applyVolume() } }
        }
        let sharedLibs = store.shared
        ArtworkCache.remoteArtwork = { t in sharedLibs.artworkData(for: t) }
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
        let radio = RadioPlayer.shared
        if radio.isActive, let st = radio.station {
            playButton.glyph = radio.isPlaying ? .pause : .play
            let np = radio.nowPlaying.isEmpty ? nil : Icy.split(radio.nowPlaying)
            lcd.line1 = np.map { $0.title } ?? st.name
            lcd.line2 = np.map { ($0.artist.isEmpty ? "" : $0.artist + " — ") + st.name } ?? (radio.status.isEmpty ? "Internet Radio" : radio.status)
            lcd.duration = 0; lcd.elapsed = 0
            lcd.showsProgress = false
            return
        }
        if let t = player.currentTrack {
            lcd.line1 = t.title
            lcd.line2 = ([t.artist, t.album].filter { !$0.isEmpty } + (player.currentChapter.map { c in [ChapterLabel.text(c, player.currentChapterIndex, player.chapters.count)] } ?? [])).joined(separator: " — ")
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

    @objc func volumeChanged() { player.volume = volume.floatValue; RadioPlayer.shared.applyVolume() }

    @objc private func sharedStatusChanged(_ n: Notification) {
        let t = n.userInfo?["text"] as? String ?? ""
        if t.isEmpty { trackList.updateStatus() } else { statusLabel.stringValue = t }
    }
    @objc private func sharedLibraryChanged(_ n: Notification) {
        if case .shared(let id) = sourceList.selected {
            trackList.reload(keepSelection: true)
            if let lib = store.shared.library(id) {
                switch lib.state {
                case .failed(let why): statusLabel.stringValue = "Couldn't open “\(lib.name)”: \(why)"
                case .connecting: statusLabel.stringValue = "Connecting to “\(lib.name)”…"
                default: trackList.updateStatus()
                }
            }
        }
    }

    @objc func connectToSharedLibrary(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = "Connect to a Shared Library"
        a.informativeText = "Enter the address shown in the other Mac's Settings ▸ Sharing, for example 192.168.1.20:52480. Libraries on your network normally appear in the sidebar by themselves."
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22)); f.placeholderString = "host:port"
        a.accessoryView = f
        a.addButton(withTitle: "Connect"); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn, !f.stringValue.isEmpty else { return }
        store.shared.addManual(f.stringValue) { [weak self] id in if let id { self?.sourceList.select(.shared(id)) } }
    }

    @objc func copySelectionToLibrary(_ sender: Any?) {
        let ids = activeSelection().compactMap(\.id).filter { $0 < 0 }
        if ids.isEmpty { NSSound.beep() } else { store.shared.copyToLibrary(ids) }
    }
    @objc func searchChanged() { trackList.searchText = searchField.stringValue }
    func setSearch(_ text: String) { searchField.stringValue = text; searchChanged() }
    @objc func focusSearch(_ sender: Any?) { window?.makeFirstResponder(searchField) }
    @objc func playPause(_ sender: Any?) { if RadioPlayer.shared.isActive { RadioPlayer.shared.toggle() } else { player.togglePlayPause() } }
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

    @objc func newPlaylistFolder(_ sender: Any?) {
        var parent: Int64?
        if case .playlist(let id) = sourceList.selected, let p = store.playlist(id), p.isFolder { parent = id }
        if let id = store.createFolder(parentId: parent)?.id { sourceList.beginRename(playlist: id) }
    }

    @objc func newSmartPlaylist(_ sender: Any?) { editSmartPlaylist(nil) }

    /// Rule editor sheet; `id` nil creates a new smart playlist.
    func editSmartPlaylist(_ id: Int64?) {
        guard let window else { return }
        let existing = id.flatMap { store.playlist($0) }
        let editor = SmartPlaylistEditor(store: store, name: existing?.name ?? "untitled smart playlist",
                                         smart: existing?.smart ?? SmartPlaylistEditor.starter, editingId: id)
        smartEditor = editor
        editor.onDone = { [weak self] name, smart in
            guard let self else { return }
            if let id { self.store.updateSmartPlaylist(id, name: name, smart: smart) }
            else if let p = self.store.createSmartPlaylist(name: name, smart: smart, parentId: self.selectedFolderId()) {
                self.sourceList.select(.playlist(p.id!))
            }
            self.smartEditor = nil
        }
        editor.onCancel = { [weak self] in self?.smartEditor = nil }
        window.beginSheet(editor.window) { _ in }
    }
    var smartEditor: SmartPlaylistEditor?
    var viewOptionsSheet: ViewOptionsSheet?

    private func selectedFolderId() -> Int64? {
        if case .playlist(let id) = sourceList.selected, let p = store.playlist(id), p.isFolder { return id }
        return nil
    }

    @objc func showViewOptions(_ sender: Any?) {
        guard showingTracks, let window else { NSSound.beep(); return }
        let sheet = ViewOptionsSheet(current: trackList.currentOptions(), grouping: trackList.grouping)
        viewOptionsSheet = sheet
        sheet.onDone = { [weak self] o in self?.trackList.setOptions(o); self?.viewOptionsSheet = nil }
        sheet.onCancel = { [weak self] in self?.viewOptionsSheet = nil }
        window.beginSheet(sheet.window) { _ in }
    }

    @objc func newPlaylistFromSelection(_ sender: Any?) {
        let ids = activeSelection().compactMap(\.id)
        if let id = store.createPlaylist(name: "untitled playlist", trackIds: ids)?.id { sourceList.beginRename(playlist: id) }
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
                if case .playlist(let pid) = self.trackList.source, self.store.playlist(pid)?.isFolder == false, self.store.playlist(pid)?.isSmart == false {
                    self.store.importURLs(panel.urls, addTo: pid)
                } else {
                    self.store.importURLs(panel.urls)
                }
            }
        }
    }

    @objc func showInFinder(_ sender: Any?) {
        if viewMode == 0 { trackList.showInFinder(); return }
        NSWorkspace.shared.activateFileViewerSelecting(activeSelection().map { store.url(for: $0) })
    }

    @objc func addAudiobooks(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose audiobook files or folders (M4B, M4A, MP3). M4B and M4A files are kept as they are, so chapters survive."
        panel.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .OK else { return }
            MainActor.assumeIsolated {
                self?.store.importURLs(panel.urls, kind: .audiobook)
                self?.sourceList.select(.audiobooks)
            }
        }
    }

    // MARK: Views (List / Album List / Grid)

    @objc private func viewSwitchChanged() { applyViewMode(viewSwitch.selectedSegment) }
    @objc func setViewMode(_ sender: NSMenuItem) { applyViewMode(sender.tag) }

    private func applyViewMode(_ m: Int) {
        viewMode = m
        viewSwitch.selectedSegment = m
        if !LibraryPaths.isTestMode { UserDefaults.standard.set(m, forKey: "viewMode") }
        if showingTracks { showLibraryView() }
    }

    func setViewModeForDemo(_ m: Int) { applyViewMode(m) }
    var relatedItemsForDemo: [Track] { relatedPanel.items }
    /// Tour helper: selects one song in the song list.
    func activeSelectionForDemo(select id: Int64) {
        if let row = trackList.displayedTracks.firstIndex(where: { $0.id == id }) { trackList.table.selectRowIndexes([row], byExtendingSelection: false) }
    }
    var lcdTextForDemo: String { lcd.line1 + " | " + lcd.line2 }

    private func showLibraryView() {
        if isGeniusSource { showGeniusContainer(); return }
        switch viewMode {
        case 1: albumList.show(trackList.displayedTracks); show(albumList.view)
        case 2: albumGrid.show(trackList.displayedTracks); show(albumGrid.view)
        case 3...5:
            let b = browseViews[viewMode - 3]
            b.show(trackList.displayedTracks)
            show(b.view)
        default:
            if columnBrowserVisible { showListWithBrowser() } else { show(trackList.view) }
        }
    }

    private func showGeniusContainer() {
        if trackList.view.superview !== geniusContainer {
            geniusBar.translatesAutoresizingMaskIntoConstraints = false
            trackList.view.translatesAutoresizingMaskIntoConstraints = false
            geniusContainer.subviews.forEach { $0.removeFromSuperview() }
            geniusContainer.addSubview(geniusBar)
            geniusContainer.addSubview(trackList.view)
            NSLayoutConstraint.activate([
                geniusBar.topAnchor.constraint(equalTo: geniusContainer.topAnchor),
                geniusBar.leadingAnchor.constraint(equalTo: geniusContainer.leadingAnchor),
                geniusBar.trailingAnchor.constraint(equalTo: geniusContainer.trailingAnchor),
                trackList.view.topAnchor.constraint(equalTo: geniusBar.bottomAnchor),
                trackList.view.bottomAnchor.constraint(equalTo: geniusContainer.bottomAnchor),
                trackList.view.leadingAnchor.constraint(equalTo: geniusContainer.leadingAnchor),
                trackList.view.trailingAnchor.constraint(equalTo: geniusContainer.trailingAnchor),
            ])
        }
        show(geniusContainer)
        refreshGeniusBar()
    }

    private func refreshGeniusBar() {
        let g = store.genius
        switch sourceList.selected {
        case .genius:
            if let seed = g.seedTrack, let st = g.state {
                geniusBar.configure(mode: .genius, title: "Genius: \(seed.title)",
                                    subtitle: "\(seed.artist.isEmpty ? "Unknown Artist" : seed.artist) · \(st.trackIds.count) similar songs from your library",
                                    count: st.count, hasSongs: !st.trackIds.isEmpty)
            } else {
                geniusBar.configure(mode: .genius, title: "Genius",
                                    subtitle: "Select a song and choose Start Genius (⌥⌘G) to build a playlist of similar songs.",
                                    count: nil, hasSongs: false)
            }
        case .mix(let k):
            if let m = g.mix(k) {
                geniusBar.configure(mode: .mix, title: m.title,
                                    subtitle: "\(m.trackIds.count) of \(m.available) songs · Regenerate for a different selection",
                                    count: nil, hasSongs: !m.trackIds.isEmpty)
            }
        default: break
        }
    }

    private func wireGenius() {
        let g = store.genius
        geniusBar.onRefresh = { [weak self] in
            guard let self else { return }
            if case .mix = self.sourceList.selected { g.regenerateMixes() } else { g.refresh() }
        }
        geniusBar.onSize = { g.setCount($0) }
        geniusBar.onPlay = { [weak self] in self?.playGenerated(shuffle: false) }
        geniusBar.onShuffle = { [weak self] in self?.playGenerated(shuffle: true) }
        geniusBar.onSave = { [weak self] in self?.saveGeneratedAsPlaylist() }
        sourceList.onGeniusSave = { [weak self] in self?.sourceList.select(.genius); self?.saveGeneratedAsPlaylist() }
        sourceList.onMixPlay = { [weak self] k, sh in self?.sourceList.select(.mix(k)); self?.playGenerated(shuffle: sh) }
        trackList.onStartGenius = { [weak self] in self?.startGenius(nil) }
        NotificationCenter.default.addObserver(forName: .geniusChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.isGeniusSource { self.refreshGeniusBar() } }
        }
    }

    private func generatedTracks() -> [Track] {
        switch sourceList.selected {
        case .genius: return store.genius.tracks
        case .mix(let k): return store.genius.mixTracks(k)
        default: return []
        }
    }

    func playGenerated(shuffle: Bool) {
        let ids = generatedTracks().compactMap(\.id)
        guard !ids.isEmpty else { return }
        player.shuffle = shuffle
        player.play(queue: ids, startAt: shuffle ? Int.random(in: 0..<ids.count) : 0)
    }

    func saveGeneratedAsPlaylist() {
        let ids = generatedTracks().compactMap(\.id)
        guard !ids.isEmpty else { return }
        let name: String
        switch sourceList.selected {
        case .mix(let k): name = store.genius.mix(k)?.title ?? "Genius Mix"
        default: name = store.genius.geniusTitle
        }
        if let p = store.genius.saveAsPlaylist(name: name, ids: ids), let id = p.id { sourceList.select(.playlist(id)) }
    }

    /// Genius ▸ Start Genius (⌥⌘G): a playlist of library songs similar to the selected (or playing) one.
    @objc func startGenius(_ sender: Any?) {
        var seed = activeSelection().first(where: { ($0.id ?? 0) > 0 && Similarity.eligible($0) })
        if seed == nil { seed = player.currentTrack.flatMap { Similarity.eligible($0) ? $0 : nil } }
        guard let seed else { NSSound.beep(); return }
        store.genius.start(seed: seed)
        sourceList.select(.genius)
    }

    @objc func toggleGeniusSidebar(_ sender: Any?) {
        geniusSidebarVisible.toggle()
        if !LibraryPaths.isTestMode { UserDefaults.standard.set(geniusSidebarVisible, forKey: "geniusSidebarVisible") }
        applyGeniusSidebar()
    }

    @objc func toggleGeniusOnlineHints(_ sender: Any?) { store.genius.onlineHints.toggle() }

    private func applyGeniusSidebar() {
        relatedPanel.view.isHidden = !geniusSidebarVisible
        hostTrailingToWrapper.isActive = !geniusSidebarVisible
        hostTrailingToPanel.isActive = geniusSidebarVisible
        if geniusSidebarVisible { relatedPanel.update(force: true) }
    }

    private func showListWithBrowser() {
        if listSplit.arrangedSubviews.count != 2 || listSplit.superview !== contentHost {
            listSplit.arrangedSubviews.forEach { listSplit.removeArrangedSubview($0); $0.removeFromSuperview() }
            listSplit.addArrangedSubview(columnBrowser.view)
            listSplit.addArrangedSubview(trackList.view)
            columnBrowser.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true
            trackList.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
            listSplit.setHoldingPriority(.init(260), forSubviewAt: 0)
        }
        show(listSplit)
        columnBrowser.setBase(trackList.browserBase)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.columnBrowserVisible else { return }
            self.listSplit.layoutSubtreeIfNeeded()
            self.listSplit.setPosition(130, ofDividerAt: 0)
        }
    }

    @objc func toggleColumnBrowser(_ sender: Any?) {
        guard showingTracks, !isGeniusSource else { NSSound.beep(); return }
        columnBrowserVisible.toggle()
        if !LibraryPaths.isTestMode { UserDefaults.standard.set(columnBrowserVisible, forKey: "columnBrowserVisible") }
        if columnBrowserVisible {
            if viewMode != 0 { applyViewMode(0) }
            trackList.columnFilter = columnBrowser.selection
        } else {
            trackList.columnFilter = nil   // like iTunes, hiding the browser stops filtering
        }
        showLibraryView()
    }

    private func columnSelectionChanged(_ sel: ColumnBrowserSelection) {
        guard columnBrowserVisible else { return }
        if !LibraryPaths.isTestMode, let d = try? JSONEncoder().encode(sel) { UserDefaults.standard.set(d, forKey: "columnBrowserSelection") }
        trackList.columnFilter = sel
    }

    private func displayedChanged(_ list: [Track]) {
        switch viewMode {
        case 1: albumList.show(list)
        case 2: albumGrid.show(list)
        case 3...5: browseViews[viewMode - 3].show(list)
        default: break
        }
    }

    // Album ratings (AlbumViewHost)
    func albumRating(for group: AlbumGroup) -> AlbumRating.Value { store.albumRating(key: group.key, tracks: group.tracks) }
    func setAlbumRating(_ rating: Int, for group: AlbumGroup) { store.setAlbumRating(rating, key: group.key) }

    /// The selected songs in whichever view is showing.
    func activeSelection() -> [Track] {
        switch effectiveViewMode {
        case 1: return albumList.selectedTracks()
        case 2: return albumGrid.selectedTracks()
        case 3...5: return browseViews[viewMode - 3].albumList.selectedTracks()
        default: return trackList.selectedTracks()
        }
    }

    func selectionChanged() {}

    /// Context menu for the album views.
    func trackMenu(for tracks: [Track]) -> NSMenu {
        let m = NSMenu()
        func add(_ title: String, _ sel: Selector) { m.addItem(withTitle: title, action: sel, keyEquivalent: "").target = self }
        if tracks.contains(where: { ($0.id ?? 0) < 0 }) {   // songs of a shared library: play or copy only
            add("Play", #selector(playSelection(_:)))
            add("Play Next", #selector(playSelectionNext(_:)))
            add("Add to Up Next", #selector(addSelectionToUpNext(_:)))
            m.addItem(.separator())
            add("Copy to Library", #selector(copySelectionToLibrary(_:)))
            return m
        }
        add("Play", #selector(playSelection(_:)))
        add("Play Next", #selector(playSelectionNext(_:)))
        add("Add to Up Next", #selector(addSelectionToUpNext(_:)))
        m.addItem(.separator())
        add("Start Genius", #selector(startGenius(_:)))
        m.addItem(.separator())
        add("Get Info", #selector(getInfo(_:)))
        add("Look Up Online…", #selector(lookUpOnline(_:)))
        add("Identify by Sound…", #selector(identifyBySound(_:)))
        add("Get Album Artwork", #selector(getAlbumArtwork(_:)))
        m.addItem(.separator())
        add("New Playlist from Selection", #selector(newPlaylistFromSelection(_:)))
        let pl = NSMenuItem(title: "Add to Playlist", action: nil, keyEquivalent: "")
        pl.submenu = NSMenu()
        for p in store.manualPlaylists {
            let i = pl.submenu!.addItem(withTitle: p.name, action: #selector(addSelectionToPlaylist(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = p.id
        }
        pl.isEnabled = !store.manualPlaylists.isEmpty
        m.addItem(pl)
        let allBooks = !tracks.isEmpty && tracks.allSatisfy(\.isAudiobook)
        let k = m.addItem(withTitle: allBooks ? "Mark as Music" : "Mark as Audiobook", action: #selector(markKind(_:)), keyEquivalent: "")
        k.target = self
        k.representedObject = allBooks ? MediaKind.music : MediaKind.audiobook
        m.addItem(.separator())
        add("Show in Finder", #selector(showInFinder(_:)))
        return m
    }

    @objc func playSelection(_ sender: Any?) {
        let ids = activeSelection().compactMap(\.id)
        if !ids.isEmpty { player.play(queue: ids, startAt: 0) }
    }

    @objc func playSelectionNext(_ sender: Any?) { player.playNext(activeSelection().compactMap(\.id)) }
    @objc func addSelectionToUpNext(_ sender: Any?) { player.addToUpNext(activeSelection().compactMap(\.id)) }
    @objc func clearUpNext(_ sender: Any?) { player.clearUpNext() }
    @objc func showUpNext(_ sender: Any?) { upNextWindow.toggle() }
    @objc func showEqualizer(_ sender: Any?) { equalizerWindow.toggle() }
    private lazy var equalizerWindow = EqualizerWindowController()
    private lazy var upNextWindow = UpNextWindowController(store: store, player: player)

    @objc private func addSelectionToPlaylist(_ item: NSMenuItem) {
        guard let pid = item.representedObject as? Int64 else { return }
        store.add(activeSelection().compactMap(\.id), toPlaylist: pid)
    }

    @objc private func markKind(_ item: NSMenuItem) {
        guard let kind = item.representedObject as? String else { return }
        var e = TrackEdit(); e.mediaKind = kind
        store.applyEdit(e, to: activeSelection())
    }

    // MARK: Audiobook speed

    static let speeds: [Float] = [0.75, 1, 1.25, 1.5, 1.75, 2]
    static func speedLabel(_ r: Float) -> String {
        r == 1 ? "Normal (1×)" : String(format: "%g×", r)
    }
    @objc func setSpeed(_ sender: NSMenuItem) { player.setAudiobookSpeed(Float(sender.tag) / 100) }

    // MARK: Convert, burn, print

    /// The setting a "Create <Format> Version" item uses: the Import Using choice when it is in that format, else a sensible default.
    static func versionSetting(_ index: Int) -> EncoderSetting {
        let base = EncoderSetting.versionChoices[min(max(0, index), EncoderSetting.versionChoices.count - 1)]
        return Prefs.encoder.formatName == base.formatName ? Prefs.encoder : base
    }

    @objc func createVersion(_ sender: NSMenuItem) {
        let sel = activeSelection()
        guard !sel.isEmpty else { NSSound.beep(); return }
        let setting = Self.versionSetting(sender.tag)
        let a = NSAlert()
        a.messageText = "Create \(setting.formatName) version\(sel.count == 1 ? "" : "s") of \(sel.count == 1 ? "“\(sel[0].title)”" : "\(sel.count) songs")?"
        a.informativeText = "\(setting.displayName). Tags and cover art are kept. The new songs are added to your library next to the originals."
        a.addButton(withTitle: "Add Versions")
        a.addButton(withTitle: "Replace Originals…")
        a.addButton(withTitle: "Cancel")
        var replace = false
        switch a.runModal() {
        case .alertFirstButtonReturn: break
        case .alertSecondButtonReturn:
            let c = NSAlert()
            c.messageText = "Replace the originals?"
            c.informativeText = "The original file\(sel.count == 1 ? "" : "s") will be moved to the Trash and the new \(setting.formatName) version\(sel.count == 1 ? "" : "s") will take \(sel.count == 1 ? "its" : "their") place in your playlists."
            c.alertStyle = .warning
            c.addButton(withTitle: "Replace")
            c.addButton(withTitle: "Cancel")
            guard c.runModal() == .alertFirstButtonReturn else { return }
            replace = true
        default: return
        }
        store.createVersions(of: sel, setting: setting, replace: replace)
    }

    /// The name and songs that Burn and Print work on: the selection if there is one, else everything showing.
    func listForActions() -> (String, [Track]) {
        var name = "Library"
        switch sourceList.selected {
        case .playlist(let id): name = store.playlist(id)?.name ?? "Playlist"
        case .audiobooks: name = "Audiobooks"
        default: break
        }
        let sel = activeSelection()
        if sel.count > 1 { return (name, sel) }
        return (name, trackList.displayed)
    }

    @objc func burnPlaylist(_ sender: Any?) {
        let (name, list) = listForActions()
        burnController.burnPlaylist(name: name, tracks: list)
    }

    @objc func printList(_ sender: Any?) {
        let (name, list) = listForActions()
        printController.present(tracks: list, listName: name)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(setViewMode(_:)):
            item.state = item.tag == viewMode ? .on : .off
            return showingTracks && !isGeniusSource
        case #selector(startGenius(_:)):
            return showingTracks && (activeSelection().contains { Similarity.eligible($0) } || player.currentTrack.map(Similarity.eligible) == true)
        case #selector(toggleGeniusSidebar(_:)):
            item.title = geniusSidebarVisible ? "Hide Genius Sidebar" : "Show Genius Sidebar"
            return true
        case #selector(toggleGeniusOnlineHints(_:)):
            item.state = store.genius.onlineHints ? .on : .off
            return true
        case #selector(copySelectionToLibrary(_:)):
            return showingTracks && activeSelection().contains { ($0.id ?? 0) < 0 }
        case #selector(toggleColumnBrowser(_:)):
            item.state = columnBrowserVisible ? .on : .off
            return showingTracks
        case #selector(setSpeed(_:)):
            item.state = item.tag == Int((Prefs.audiobookSpeed * 100).rounded()) ? .on : .off
            return true
        case #selector(createVersion(_:)):
            let s = Self.versionSetting(item.tag)
            item.title = "Create \(s.formatName) Version"
            return showingTracks && !activeSelection().isEmpty
        case #selector(burnPlaylist(_:)):
            return showingTracks && !(listForActions().1.isEmpty)
        case #selector(printList(_:)):
            return showingTracks && !(listForActions().1.isEmpty)
        default:
            return true
        }
    }

    lazy var infoWindow: InfoWindowController = {
        let w = InfoWindowController(store: store)
        w.navigate = { [weak self] id, delta in self?.trackList.neighbor(of: id, delta: delta) }
        w.onLookUpBook = { [weak self] tracks in self?.bookLookupWindow.start(tracks) }
        return w
    }()

    lazy var lookupWindow = LookupWindowController(store: store)
    lazy var bookLookupWindow = BookLookupWindowController(store: store)

    @objc func lookUpAudiobook(_ sender: Any?) {
        let sel = activeSelection()
        guard !sel.isEmpty else { NSSound.beep(); return }
        bookLookupWindow.start(sel)
    }

    @objc func lookUpOnline(_ sender: Any?) {
        let sel = activeSelection()
        guard !sel.isEmpty else { NSSound.beep(); return }
        lookupWindow.start(sel)
    }

    lazy var settingsWindow = SettingsWindowController(store: store)
    @objc func showSettings(_ sender: Any?) { settingsWindow.showWindow(nil) }

    /// Fingerprints the selected files, identifies them with AcoustID, groups them into albums,
    /// and opens the lookup window on the result.
    @objc func identifyBySound(_ sender: Any?) {
        let sel = activeSelection()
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
        let sel = activeSelection()
        store.fetchArtwork(for: sel.isEmpty ? store.tracks : sel, onlyMissing: sel.isEmpty)
    }

    @objc func getInfo(_ sender: Any?) {
        let sel = activeSelection()
        guard !sel.isEmpty else { NSSound.beep(); return }
        if sel.count == 1, let id = sel[0].id, store.missingIds.contains(id) {
            let a = NSAlert()
            a.messageText = "The song “\(sel[0].title)” could not be found."
            a.informativeText = "Locate its file to reconnect it, or open Get Info anyway."
            a.addButton(withTitle: "Locate…")
            a.addButton(withTitle: "Get Info")
            a.addButton(withTitle: "Cancel")
            switch a.runModal() {
            case .alertFirstButtonReturn: housekeeping.locate(sel[0]); return
            case .alertSecondButtonReturn: break
            default: return
            }
        }
        infoWindow.show(sel)
    }

    // MARK: Library housekeeping

    /// File ▸ Show Duplicates (Option: exact duplicates).
    @objc func showDuplicates(_ sender: Any?) { presentDuplicates(exact: (sender as? NSMenuItem)?.tag == 1) }

    func presentDuplicates(exact: Bool) {
        showingTracks = false
        viewSwitch.isEnabled = false
        searchField.isEnabled = false
        statusLabel.stringValue = ""
        duplicatesSource = sourceList.selected
        duplicatesView.show(exact: exact)
        show(duplicatesView.view)
    }

    @objc func findMissingFiles(_ sender: Any?) { housekeeping.findMissing() }
    @objc func exportPlaylist(_ sender: Any?) { housekeeping.exportPlaylist() }
    @objc func importPlaylist(_ sender: Any?) { housekeeping.importPlaylist() }
    @objc func exportLibrary(_ sender: Any?) { housekeeping.exportLibrary() }
    @objc func backUpLibrary(_ sender: Any?) { housekeeping.backup() }
    @objc func restoreLibrary(_ sender: Any?) { housekeeping.restore() }

    // MARK: Split view

    /// Resizing (including full screen) only changes the song list; the sidebar keeps its width.
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        let side = min(360, max(140, sourceList.view.frame.width))
        let h = splitView.bounds.height, div = splitView.dividerThickness
        sourceList.view.frame = NSRect(x: 0, y: 0, width: side, height: h)
        contentWrapper.frame = NSRect(x: side + div, y: 0, width: max(0, splitView.bounds.width - side - div), height: h)
    }
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { 140 }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { 360 }
}

extension NSLayoutConstraint {
    func withPriority(_ p: NSLayoutConstraint.Priority) -> NSLayoutConstraint { priority = p; return self }
}
