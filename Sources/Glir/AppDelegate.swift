import AppKit
import GlirCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    var store: LibraryStore!
    var player: PlayerController!
    var devices: DeviceManager!
    var cds: CDManager!
    var mainWindow: MainWindowController!
    private var scanner: LoudnessScanner!
    private var outputMenu: OutputMenuDelegate!
    private var xmlUpdater: LibraryXMLUpdater!
    private var autoAdd: AutoAddWatcher!
    var mini: MiniPlayerController!
    var nowPlaying: NowPlayingController!
    var visualizer: VisualizerWindowController!
    private var notifier: SongNotifier!
    var statusItem: StatusItemController!

    @objc func nextChapter(_ sender: Any?) { player.nextChapter() }
    @objc func previousChapter(_ sender: Any?) { player.previousChapter() }
    @objc func showChapters(_ sender: Any?) {
        let win = NSApp.keyWindow ?? mainWindow.window
        ChapterListController.toggle(player: player, in: win)
    }

    @objc func syncAllDevices(_ sender: Any?) { devices.syncAll() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Holding Option at launch chooses another library (not while testing with GLIR_LIBRARY_ROOT).
        if !LibraryPaths.isTestMode, NSEvent.modifierFlags.contains(.option) { Housekeeping.chooseLibraryAtLaunch() }
        if !LibraryPaths.isTestMode, !Housekeeping.resolveUnavailableCustomRoot() { NSApp.terminate(nil); return }
        log("launch; library root = \(LibraryPaths.root.path)")
        NSApp.appearance = NSAppearance(named: .aqua)
        do {
            store = try LibraryStore()
            // One-time: read sort fields / grouping / BPM / lyrics from files added before the library stored them.
            if !LibraryPaths.isTestMode, !UserDefaults.standard.bool(forKey: "extendedTagsBackfilled") {
                let db = store.db
                Task.detached {
                    let n = (try? db.backfillExtendedTags(mediaRoot: LibraryPaths.media)) ?? -1
                    await MainActor.run {
                        if n >= 0 { UserDefaults.standard.set(true, forKey: "extendedTagsBackfilled") }
                        if n > 0 { self.store.reloadTracks() }
                        log("extended tag backfill: \(n) tracks")
                    }
                }
            }
        } catch {
            log("library open failed: \(error)")
            let a = NSAlert(error: error)
            a.messageText = "Glir couldn't open its library at \(LibraryPaths.root.path)"
            a.runModal()
            NSApp.terminate(nil)
            return
        }
        player = PlayerController(store: store)
        store.podcasts.playingTrackId = { [weak player] in player?.currentTrackId }
        store.podcasts.startBackgroundRefresh()
        devices = DeviceManager(store: store)
        cds = CDManager(store: store)
        mainWindow = MainWindowController(store: store, player: player, devices: devices, cds: cds)
        scanner = LoudnessScanner(store: store)
        mini = MiniPlayerController(store: store, player: player)
        mini.mainWindow = mainWindow
        mainWindow.onMiniPlayer = { [weak self] in self?.mini.show() }
        nowPlaying = NowPlayingController(store: store, player: player)
        visualizer = VisualizerWindowController(player: player, store: store)
        notifier = SongNotifier(store: store, player: player)
        statusItem = StatusItemController(player: player)
        statusItem.onShowMain = { [weak self] in self?.showMainWindow(nil) }
        statusItem.onMini = { [weak self] in NSApp.activate(ignoringOtherApps: true); self?.mini.show() }
        outputMenu = OutputMenuDelegate(player: player)
        buildMenu()
        mainWindow.showWindow(nil)
        // Demo: open Settings (GLIR_SETTINGS_TAB=<tab>, or GLIR_DEMO_SETTINGS_LIBRARY=1 for the Library tab with a made-up path) and snapshot it to GLIR_DEMO_SNAPSHOT.
        let envv = ProcessInfo.processInfo.environment
        if envv["GLIR_DEMO_SETTINGS_LIBRARY"] == "1" || envv["GLIR_SETTINGS_TAB"] != nil, let out = envv["GLIR_DEMO_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.mainWindow.showSettings(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if let w = self.mainWindow.settingsWindow.window { self.snapshot(w, to: URL(fileURLWithPath: out)) }
                    log("demo done")
                }
            }
        }
        xmlUpdater = LibraryXMLUpdater(store: store)
        mainWindow.housekeeping.xmlUpdater = xmlUpdater
        xmlUpdater.start()
        autoAdd = AutoAddWatcher(store: store)
        autoAdd.apply()
        store.sharing.player = player
        store.sharing.apply()          // starts the server only if the user has opted in
        store.shared.startBrowsing()   // finds libraries shared on the network
        if let a = ProcessInfo.processInfo.environment["GLIR_SHARED_CONNECT"], LibraryPaths.isTestMode {
            let parts = a.split(separator: ",", maxSplits: 1).map(String.init)
            store.shared.addManual(parts[0], password: parts.count > 1 ? parts[1] : "")
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.refreshMissing() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { MainActor.assumeIsolated { self.scanner.scan() } }
        NSApp.activate(ignoringOtherApps: true)
        runDebugHooks()
        if ExternalTools.ffmpeg == nil {
            let a = NSAlert()
            a.messageText = "ffmpeg not found"
            a.informativeText = "MP3 files will import fine, but converting other formats needs ffmpeg. Install it with:\n\nbrew install ffmpeg"
            a.runModal()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { if mini.isShown { mini.window?.makeKeyAndOrderFront(nil) } else { mainWindow.showWindow(nil) } }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) { store?.importURLs(urls) }

    @objc func showMainWindow(_ sender: Any?) {
        if mini.isShown { mini.hide() } else { mainWindow.showWindow(nil) }
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: MiniPlayer, Now Playing, Visualizer

    @objc func toggleMiniPlayer(_ sender: Any?) { mini.toggle() }
    @objc func toggleMiniArtwork(_ sender: Any?) { mini.toggleArtwork() }
    @objc func toggleMiniOnTop(_ sender: Any?) { mini.toggleOnTop() }
    @objc func showNowPlaying(_ sender: Any?) { nowPlaying.toggle() }
    @objc func showVisualizer(_ sender: Any?) { visualizer.toggle() }
    /// View ▸ Visualizer ▸ (a visualizer): picks it and shows the window, like iTunes.
    @objc func selectVisualizer(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let k = VisualizerKind(rawValue: raw) else { return }
        visualizer.setKind(k)
        if !visualizer.isShown { visualizer.show() }
    }

    // MARK: Dock menu

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu()
        func add(_ t: String, _ a: Selector, to menu: NSMenu = m) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; menu.addItem(i); return i
        }
        guard store != nil, player != nil else { return m }
        let radio = RadioPlayer.shared
        let t = radio.isActive ? nil : player.currentTrack
        let head = NSMenuItem(title: radio.station.map { r in radio.nowPlaying.isEmpty ? r.name : "\(radio.nowPlaying) — \(r.name)" } ?? t.map { $0.artist.isEmpty ? $0.title : "\($0.title) — \($0.artist)" } ?? "Not Playing", action: nil, keyEquivalent: "")
        head.isEnabled = false
        m.addItem(head)
        m.addItem(.separator())
        _ = add(radio.transportIsPlaying ? "Pause" : "Play", #selector(dockPlayPause))
        _ = add("Next", #selector(dockNext))
        _ = add("Previous", #selector(dockPrevious))
        if let t {
            let rating = NSMenuItem(title: "Rating", action: nil, keyEquivalent: "")
            let rm = NSMenu(title: "Rating")
            for stars in (0...5).reversed() {
                let title = stars == 0 ? "None" : String(repeating: "★", count: stars) + String(repeating: "☆", count: 5 - stars)
                let i = add(title, #selector(dockSetRating(_:)), to: rm)
                i.tag = stars * 20
                i.state = t.rating / 20 == stars ? .on : .off
            }
            rating.submenu = rm
            m.addItem(.separator())
            m.addItem(rating)
        }
        m.addItem(.separator())
        _ = add("Show Up Next", #selector(dockShowUpNext))
        return m
    }
    @objc private func dockPlayPause() { RadioPlayer.shared.transportToggle() }
    @objc private func dockNext() { player.next() }
    @objc private func dockPrevious() { player.previous() }
    @objc private func dockShowUpNext() { NSApp.activate(ignoringOtherApps: true); mainWindow.showUpNext(nil) }
    @objc private func dockSetRating(_ item: NSMenuItem) {
        guard let t = player.currentTrack else { return }
        var e = TrackEdit(); e.rating = item.tag
        store.applyEdit(e, to: [t])
    }

    /// Development hooks driven by environment variables:
    ///   GLIR_IMPORT=<path>          import a file/folder at launch
    ///   GLIR_PLAY=1                 start playing the first song after a moment
    ///   GLIR_SNAPSHOT=<file.png>    save an image of ONLY Glir's window (no other screen content)
    ///   GLIR_SNAPSHOT_DELAY=<sec>   delay before the snapshot (default 4)
    private func runDebugHooks() {
        let env = ProcessInfo.processInfo.environment
        NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { log("import finished; library has \(self?.store.tracks.count ?? -1) tracks") }
        }
        if let p = env["GLIR_IMPORT"] { store.importURLs([URL(fileURLWithPath: p)]) }
        let delay = Double(env["GLIR_SNAPSHOT_DELAY"] ?? "") ?? 4
        if env["GLIR_PLAY"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.5, delay - 2)) { [weak self] in
                MainActor.assumeIsolated { self?.player.togglePlayPause() }
            }
        }
        if let sp = env["GLIR_DEMO_SCRIPT"] { scriptTour(sp) }
        if let dir = env["GLIR_DEMO_DIR"] { runDemo(snapshotsTo: dir) }
        if let out = env["GLIR_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self?.snapshotWindow(to: URL(fileURLWithPath: out)) }
            }
        }
    }

    /// Screenshot tour against a test library: importing → library playing → playlist → search.
    private func runDemo(snapshotsTo dir: String) {
        let base = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        func shot(_ name: String) { snapshotWindow(to: base.appendingPathComponent(name)) }
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        if env("GLIR_DEMO_ABOUT") != nil {   // standard About panel (shows Resources/Credits.html): GLIR_DEMO_ABOUT=1 GLIR_DEMO_DIR=<out>
            later(1.5) {
                NSApp.orderFrontStandardAboutPanel(nil)
                later(1.5) {
                    if let win = NSApp.windows.first(where: { $0.isVisible && $0.className.contains("About") }) ?? NSApp.windows.first(where: { $0.isVisible && $0.title.isEmpty && $0 !== self.mainWindow.window }) {
                        self.snapshot(win, to: base.appendingPathComponent("about.png"))
                    } else { log("no About window found") }
                    log("demo done")
                }
            }
            return
        }
        if env("GLIR_DEMO_LOOKUP") == "1" { lookupTour(base); return }
        if env("GLIR_DEMO_BOOKLOOKUP") != nil { bookLookupTour(base); return }
        if env("GLIR_DEMO_CD") != nil { cdTour(base); return }
        if env("GLIR_DEMO_ALBUMS") != nil { albumsTour(base); return }
        if env("GLIR_DEMO_MINI_RADIO") != nil { miniRadioTour(base); return }
        if env("GLIR_DEMO_MINI") != nil { miniTour(base); return }
        if env("GLIR_DEMO_M8") != nil { m8Tour(base); return }
        if env("GLIR_DEMO_AB") != nil { audiobookTour(base); return }
        if env("GLIR_DEMO_M9") != nil { m9Tour(base); return }
        if env("GLIR_DEMO_M5") != nil { m5Tour(base); return }
        if env("GLIR_DEMO_PODCASTS") != nil { podcastTour(base); return }
        if env("GLIR_DEMO_SHARE") != nil { shareTour(base); return }
        if env("GLIR_DEMO_RADIO") != nil { radioTour(base); return }
        if env("GLIR_DEMO_SMART") != nil { smartTour(base); return }
        if env("GLIR_DEMO_PLAYBACK") != nil { playbackTour(base); return }
        if env("GLIR_DEMO_SOUND") != nil { soundTour(base); return }
        if env("GLIR_DEMO_ORG") != nil { orgTour(base); return }
        if env("GLIR_DEMO_HOUSE") != nil { houseTour(base); return }
        later(1.2) { shot("1-importing.png") }
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let token { NotificationCenter.default.removeObserver(token) }
                // realistic ratings & play counts (test library only)
                for (i, var t) in self.store.tracks.enumerated() {
                    t.playCount = (i * 7) % 23
                    t.rating = [0, 60, 80, 100, 0, 80, 40][i % 7]
                    try? self.store.db.update(t)
                }
                self.store.reloadTracks()
                let ids = self.store.tracks.compactMap(\.id)
                let road = self.store.createPlaylist(name: "Road Trip", trackIds: stride(from: 0, to: ids.count, by: 3).map { ids[$0] })
                self.store.createPlaylist(name: "Sunday Morning", trackIds: Array(ids.suffix(8)))
                self.store.createPlaylist(name: "Workout", trackIds: Array(ids.prefix(10)))
                let w = self.mainWindow!
                let list = w.trackList
                list.player.play(queue: list.displayed.compactMap(\.id), startAt: 9)
                list.table.selectRowIndexes(IndexSet(14...16), byExtendingSelection: false)
                later(3) { self.player.seek(toSeconds: 74); }
                later(4) { shot("2-library-playing.png")
                    if let id = road?.id { w.sourceList.select(.playlist(id)) }
                }
                later(5.5) { shot("3-playlist.png")
                    w.sourceList.select(.library)
                    w.setSearch("summer")
                }
                later(7) { shot("4-search.png")
                    w.setSearch("")
                    if ProcessInfo.processInfo.environment["GLIR_DEMO_INFO"] == "1" { self.infoTour(w, shot: { name, win in
                        self.snapshot(win, to: base.appendingPathComponent(name)) }); return }
                    guard let dev = ProcessInfo.processInfo.environment["GLIR_DEMO_DEVICE"] else { log("demo done"); return }
                    // Only ever touches the explicitly named test volume.
                    let url = URL(fileURLWithPath: dev, isDirectory: true)
                    self.devices.rescan()
                    w.sourceList.select(.device(url))
                    later(1) { shot("5-device-setup.png")
                        do { try self.devices.setUp(url, name: "Test Y2", profile: .innioasisY2) } catch { log("setup failed \(error)") }
                        self.devices.updateSettings(url) { $0.scope = .selected; $0.playlistIds = Set(self.store.playlists.prefix(2).compactMap(\.id)); $0.albums = ["Ezra Cole Trio — Late Set"] }
                        w.sourceList.select(.device(url))
                        later(1) { shot("6-device-settings.png")
                            var done: NSObjectProtocol?
                            done = NotificationCenter.default.addObserver(forName: .syncFinished, object: nil, queue: .main) { _ in
                                MainActor.assumeIsolated {
                                    if let done { NotificationCenter.default.removeObserver(done) }
                                    log("sync finished: \(self.devices.lastError ?? "ok")")
                                    later(1) { shot("8-device-synced.png"); log("demo done") }
                                }
                            }
                            self.devices.sync(url)
                            later(0.4) { shot("7-syncing.png") }
                        }
                    }
                }
            }
        }
    }

    /// Playback engine check: GLIR_IMPORT=<dir with "Gapless Album" + xf> GLIR_DEMO_PLAYBACK=1 GLIR_PROBE=1 (logs only, plus snapshots).
    private func playbackTour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        let t0 = Probe.start
        func at() -> String { String(format: "%5.2fs", Date().timeIntervalSince(t0)) }
        var lastId: Int64?
        NotificationCenter.default.addObserver(forName: .playerStateChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if self.player.currentTrackId != lastId {
                    lastId = self.player.currentTrackId
                    log("[\(at())] now playing: \(self.player.currentTrack?.title ?? "(none)") pos=\(String(format: "%.2f", self.player.currentTime))")
                }
            }
        }
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let token { NotificationCenter.default.removeObserver(token) }
                let byTitle = { (t: String) in self.store.tracks.first { $0.title == t }!.id! }
                let p = self.player!
                log("library: \(self.store.tracks.count) tracks")
                later(0.5) {
                    p.play(queue: [byTitle("Tone 1"), byTitle("Tone 2"), byTitle("Tone 3")], startAt: 0)
                    log("[\(at())] play: playing=\(p.isPlaying) dur=\(String(format: "%.3f", p.duration))")
                }
                later(2) { log("[\(at())] pos=\(String(format: "%.2f", p.currentTime)) playing=\(p.isPlaying)"); p.togglePlayPause() }
                later(3) { log("[\(at())] paused: pos=\(String(format: "%.2f", p.currentTime)) playing=\(p.isPlaying)"); p.togglePlayPause() }
                later(3.6) { log("[\(at())] resumed: pos=\(String(format: "%.2f", p.currentTime)) playing=\(p.isPlaying)"); p.seek(toSeconds: 4.5)
                    log("[\(at())] seek 4.5 -> pos=\(String(format: "%.2f", p.currentTime))") }
                later(6) {
                    p.playNext([byTitle("Fade 1")]); p.addToUpNext([byTitle("Fade 2")])
                    log("[\(at())] up next: \(p.upNextTracks.map(\.title))")
                    self.mainWindow.showUpNext(nil)
                    later(0.5) { if let w = NSApp.windows.first(where: { $0.title == "Up Next" }) { self.snapshot(w, to: base.appendingPathComponent("up-next.png")) } }
                    p.seek(toSeconds: 4.2)
                }
                later(9) { p.seek(toSeconds: 6.0) }
                later(12) { p.seek(toSeconds: 6.0) }
                later(18) {
                    log("[\(at())] playing=\(p.isPlaying) skips: \(self.store.tracks.map { "\($0.title)=\($0.skipCount)/\($0.playCount)" })")
                    p.next()   // skip test on whatever is playing, if anything
                    Prefs.crossfadeSeconds = 3
                    p.play(queue: [byTitle("Fade 1"), byTitle("Fade 2")], startAt: 0)
                    later(0.5) { p.seek(toSeconds: 4.0) }
                }
                later(27) {
                    p.next()
                    log("[\(at())] after next, skips: \(self.store.tracks.map { "\($0.title)=\($0.skipCount)" })")
                }
                later(29) { Prefs.crossfadeSeconds = 0; p.stop(); log("probe: \(p.probe?.summary ?? "off")"); log("demo done") }
            }
        }
    }

    /// Sound features: GLIR_IMPORT=<dir with Quiet, Loud, Bass64, Opts tones> GLIR_DEMO_SOUND=1 GLIR_PROBE=1 (logs only).
    private func soundTour(_ base: URL) {
        var clock = 0.0
        func step(_ dt: Double, _ f: @escaping @MainActor () -> Void) {
            clock += dt
            DispatchQueue.main.asyncAfter(deadline: .now() + clock) { MainActor.assumeIsolated { f() } }
        }
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let token { NotificationCenter.default.removeObserver(token) }
                let p = self.player!
                @MainActor func id(_ t: String) -> Int64 { self.store.tracks.first { $0.title == t }!.id! }
                @MainActor func level(_ label: String) {
                    step(1.0) { p.probe?.resetLevel() }
                    step(1.5) { log("LEVEL \(label): \(String(format: "%.1f", p.probe?.levelDB ?? 0)) dB RMS") }
                }
                step(0.5) {
                    for t in self.store.tracks {
                        log("LOUDNESS \(t.title): \(t.loudness.map { String(format: "%.1f LUFS", $0) } ?? "nil") peak \(t.peak.map { String(format: "%.1f", $0) } ?? "nil") gain \(String(format: "%+.1f", TrackGain.db(for: t, soundCheck: true))) dB")
                    }
                }
                // Sound Check on vs off
                for (name, on) in [("on", true), ("off", false)] {
                    for t in ["Quiet", "Loud"] {
                        step(0.3) { Prefs.soundCheck = on; NotificationCenter.default.post(name: .soundSettingsChanged, object: nil); p.play(queue: [id(t)], startAt: 0) }
                        level("\(t) soundcheck \(name)")
                    }
                }
                step(0.2) { Prefs.soundCheck = true; NotificationCenter.default.post(name: .soundSettingsChanged, object: nil) }
                // Equalizer on a 64 Hz tone
                step(0.3) { p.play(queue: [id("Bass64")], startAt: 0) }
                level("64Hz EQ off")
                for name in ["Bass Booster", "Bass Reducer", "Flat"] {
                    step(0.2) { Prefs.eqGains = Equalizer.preset(named: name)!.gains; Prefs.eqEnabled = true
                        NotificationCenter.default.post(name: .soundSettingsChanged, object: nil) }
                    level("64Hz EQ \(name)")
                }
                // per-song preset beats the window curve
                step(0.2) {
                    Prefs.eqGains = Equalizer.preset(named: "Bass Booster")!.gains
                    var e = TrackEdit(); e.eqPreset = "Bass Reducer"
                    self.store.applyEdit(e, to: [self.store.tracksById[id("Bass64")]!])
                    p.play(queue: [id("Bass64")], startAt: 0)
                }
                level("64Hz window=Bass Booster, song=Bass Reducer")
                step(0.2) { Prefs.eqEnabled = false; NotificationCenter.default.post(name: .soundSettingsChanged, object: nil) }
                // start/stop times
                step(0.3) {
                    var e = TrackEdit(); e.startTime = .some(2); e.stopTime = .some(5)
                    self.store.applyEdit(e, to: [self.store.tracksById[id("Opts")]!])
                    p.play(queue: [id("Opts"), id("Bass64")], startAt: 0)
                    log("OPTS start: pos=\(String(format: "%.2f", p.currentTime)) duration=\(String(format: "%.2f", p.duration)) track=\(p.currentTrack?.title ?? "-")")
                }
                step(1.5) { log("OPTS +1.5s: pos=\(String(format: "%.2f", p.currentTime)) track=\(p.currentTrack?.title ?? "-")") }
                step(2.5) { log("OPTS +4.0s: pos=\(String(format: "%.2f", p.currentTime)) track=\(p.currentTrack?.title ?? "-") (expected Bass64 after stop at 5s)") }
                // output devices
                step(0.5) {
                    log("OUTPUTS: " + AudioOutput.devices().map { "\($0.name)\($0.isAirPlay ? " [AirPlay]" : "")" }.joined(separator: ", "))
                    p.stop(); log("demo done")
                }
            }
        }
    }

    private func env(_ k: String) -> String? { ProcessInfo.processInfo.environment[k] }

    /// Library housekeeping (M3): GLIR_IMPORT=<music> GLIR_DEMO_HOUSE=1 GLIR_DEMO_DIR=<out> GLIR_LIBRARY_ROOT=/tmp/x
    /// Makes duplicates and missing files, snapshots them, and checks undo, watch folder, XML, playlists and backup (see the log).
    private func houseTour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        func shot(_ n: String) { snapshotWindow(to: base.appendingPathComponent(n)) }
        func check(_ name: String, _ ok: Bool, _ extra: String = "") { log("CHECK \(ok ? "PASS" : "FAIL") \(name) \(extra)") }
        let w = mainWindow!, st = store!, fm = FileManager.default
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let token { NotificationCenter.default.removeObserver(token) }
                let media = LibraryPaths.media
                // 1. duplicates: a better and a worse copy of one song, and a same-name song on another album
                let src = st.tracks.filter { $0.album == "Harbor Lights" }.sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
                let a = src[0], b = src[1]
                @MainActor func dup(_ t: Track, rel: String, bitrate: Int, album: String? = nil, art: Bool? = nil) {
                    let dest = media.appendingPathComponent(rel)
                    try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.copyItem(at: st.url(for: t), to: dest)
                    var c = t; c.id = nil; c.relativePath = rel; c.bitrate = bitrate
                    c.fileSize = Int64(Double(t.fileSize) * Double(bitrate) / Double(max(t.bitrate, 1)))
                    if let album { c.album = album }
                    if let art { c.hasArtwork = art }
                    _ = try? st.db.insert(c)
                }
                dup(a, rel: "Copies/\(a.title) (copy).mp3", bitrate: 320)
                dup(a, rel: "Copies/\(a.title) (old rip).mp3", bitrate: 96, art: false)
                dup(b, rel: "Copies/\(b.title) (single).mp3", bitrate: 192, album: "Singles")
                // 2. missing files: a moved album folder (6 songs) and one deleted file
                let moved = media.appendingPathComponent("Marisol Vega")
                let movedTo = media.appendingPathComponent("Moved Away/Marisol Vega")
                try? fm.createDirectory(at: movedTo.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.moveItem(at: moved, to: movedTo)
                if let gone = st.tracks.first(where: { $0.album == "Slow Thaw" }) { try? fm.removeItem(at: st.url(for: gone)) }
                st.reloadTracks()
                later(1.5) {
                    check("missing detected", st.missingIds.count == 7, "count=\(st.missingIds.count)")
                    w.trackList.table.scrollRowToVisible(0)
                    shot("60-missing-marks.png")
                    // Locate one Marisol song → the other five are fixed automatically
                    let m = st.missingTracks.first { $0.artist == "Marisol Vega" }!
                    let located = movedTo.appendingPathComponent(m.relativePath.split(separator: "/").dropFirst().joined(separator: "/"))
                    let fixes = MissingFiles.fixes(locating: m, at: located, among: st.missingTracks, mediaRoot: media)
                    st.applyPathFixes(fixes)
                    later(1.5) {
                        check("locate fixes siblings", fixes.count == 6 && st.missingIds.count == 1, "fixes=\(fixes.count) missing=\(st.missingIds.count)")
                        shot("61-after-locate.png")
                        w.presentDuplicates(exact: false)
                        later(1) {
                            shot("62-duplicates.png")
                            check("duplicate groups", w.duplicatesView.groups.count == 2, "groups=\(w.duplicatesView.groups.count)")
                            w.presentDuplicates(exact: true)
                            later(1) {
                                shot("63-duplicates-exact.png")
                                check("exact groups", w.duplicatesView.groups.count == 1, "groups=\(w.duplicatesView.groups.count)")
                                w.presentDuplicates(exact: false)
                                let extras = w.duplicatesView.extrasToRemove(limitedTo: [])
                                let before = st.tracks.count
                                st.remove(ids: extras.compactMap(\.id), moveFilesToTrash: false)
                                later(1) {
                                    check("extras removed keeping best", st.tracks.count == before - 3 && w.duplicatesView.groups.isEmpty, "tracks=\(st.tracks.count)")
                                    shot("64-duplicates-removed.png")
                                    st.undoManager.undo()
                                    later(1) {
                                        check("undo remove restores", st.tracks.count == before && w.duplicatesView.groups.count == 2, "tracks=\(st.tracks.count)")
                                        shot("65-duplicates-undone.png")
                                        w.duplicatesView.onDone?()
                                        self.houseTour2(base, later: later, check: { check($0, $1, $2) }, shot: shot)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func houseTour2(_ base: URL, later: @escaping (Double, @escaping @MainActor () -> Void) -> Void,
                            check checkFn: @escaping (String, Bool, String) -> Void, shot: @escaping (String) -> Void) {
        func check(_ n: String, _ ok: Bool, _ e: String = "") { checkFn(n, ok, e) }
        let st = store!, fm = FileManager.default, w = mainWindow!
        // Undo: tag edit, playlists
        let t0 = st.tracks.first { $0.artist == "Northbound Static" }!
        var e = TrackEdit(); e.title = "Renamed By Test"; e.rating = 100
        st.applyEdit(e, to: [t0])
        later(1.5) {
            check("edit applied", st.tracksById[t0.id!]?.title == "Renamed By Test")
            check("undo menu title", st.undoManager.undoMenuItemTitle == "Undo Edit Info", st.undoManager.undoMenuItemTitle)
            st.undoManager.undo()
            later(1.5) {
                let u = st.tracksById[t0.id!]!
                check("undo tag edit restores title/rating", u.title == t0.title && u.rating == t0.rating, "\(u.title) \(u.rating)")
                check("undo wrote file tag back", ID3Reader.read(url: st.url(for: u))?.title == t0.title)
                st.undoManager.redo()
                later(1.5) {
                    check("redo tag edit", st.tracksById[t0.id!]?.title == "Renamed By Test")
                    st.undoManager.undo()
                    later(1.5) {
                        let p = st.createPlaylist(name: "Undo Test", trackIds: Array(st.tracks.prefix(4).compactMap(\.id)))!
                        later(0.5) {
                          st.renamePlaylist(p.id!, to: "Renamed List")
                          later(0.5) {
                            st.undoManager.undo(); later(0.5) {
                                check("undo rename playlist", st.playlist(p.id!)?.name == "Undo Test", "name=\(st.playlist(p.id!)?.name ?? "nil") undoTitle=\(st.undoManager.undoMenuItemTitle) redoTitle=\(st.undoManager.redoMenuItemTitle) all=\(st.playlists.map(\.name))")
                                st.setTracks(Array(st.trackIds(inPlaylist: p.id!).prefix(2)), inPlaylist: p.id!, actionName: "Remove from Playlist")
                                later(0.5) {
                                    st.undoManager.undo(); later(0.5) {
                                        check("undo playlist remove", st.trackIds(inPlaylist: p.id!).count == 4, "n=\(st.trackIds(inPlaylist: p.id!).count)")
                                        st.deletePlaylist(p.id!)
                                        later(0.5) {
                                            check("playlist deleted", st.playlist(p.id!) == nil)
                                            st.undoManager.undo(); later(0.5) {
                                                check("undo delete playlist", st.playlist(p.id!) != nil && st.trackIds(inPlaylist: p.id!).count == 4)
                                                // delete + trash: file returns from Trash
                                                let victim = st.tracks.first { $0.artist == "Northbound Static" }!
                                                let vurl = st.url(for: victim)
                                                st.remove(ids: [victim.id!], moveFilesToTrash: true)
                                                later(0.5) {
                                                    check("trashed", !fm.fileExists(atPath: vurl.path) && st.tracksById[victim.id!] == nil)
                                                    st.undoManager.undo(); later(0.8) {
                                                        check("undo trash restores file and row", fm.fileExists(atPath: vurl.path) && st.tracksById[victim.id!] != nil)
                                                        self.houseTour3(base, p.id!, later: later, check: checkFn, shot: shot)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                          }
                        }
                    }
                }
            }
        }
        _ = w
    }

    private func houseTour3(_ base: URL, _ pid: Int64, later: @escaping (Double, @escaping @MainActor () -> Void) -> Void,
                            check checkFn: @escaping (String, Bool, String) -> Void, shot: @escaping (String) -> Void) {
        func check(_ n: String, _ ok: Bool, _ e: String = "") { checkFn(n, ok, e) }
        let st = store!, fm = FileManager.default, w = mainWindow!
        // Playlist export / import round trip through every format
        let ids = st.trackIds(inPlaylist: pid)
        let tracks = ids.compactMap { st.tracksById[$0] }
        var imported = 0
        for f in PlaylistFormat.allCases {
            let url = base.appendingPathComponent("export-\(f.rawValue).\(f.fileExtension)")
            try? PlaylistWriter.data(f, name: "Undo Test", tracks: tracks, mediaRoot: LibraryPaths.media).write(to: url)
            let parsed = PlaylistParser.parse(data: (try? Data(contentsOf: url)) ?? Data(), ext: f.fileExtension, name: "x", baseURL: url.deletingLastPathComponent())
            let m = PlaylistMatcher.match(parsed.first?.entries ?? [], library: st.tracks, mediaRoot: LibraryPaths.media)
            if m.matched == ids { imported += 1 }
        }
        check("playlist formats round-trip", imported == PlaylistFormat.allCases.count, "\(imported)/\(PlaylistFormat.allCases.count)")
        w.housekeeping.importPlaylists(from: [base.appendingPathComponent("export-m3u8.m3u8")])
        check("import playlist creates list", st.playlists.contains { $0.name.hasPrefix("export-m3u8") && st.trackIds(inPlaylist: $0.id!).count == ids.count })
        // Library XML (debounced) and manual export
        later((Double(ProcessInfo.processInfo.environment["GLIR_XML_DELAY"] ?? "") ?? 5) + 2.5) {
            let x = LibraryPaths.libraryXML
            let plist = (try? PropertyListSerialization.propertyList(from: (try? Data(contentsOf: x)) ?? Data(), options: [], format: nil)) as? [String: Any]
            check("library xml written", ((plist?["Tracks"] as? [String: Any])?.count ?? 0) == st.tracks.count, "tracks=\((plist?["Tracks"] as? [String: Any])?.count ?? -1) playlists=\((plist?["Playlists"] as? [Any])?.count ?? -1)")
            // Watch folder: one good file, one bad
            let watch = LibraryPaths.autoAddFolder
            let any = st.tracks.first { $0.artist == "Juniper & Ash" && !(st.missingIds.contains($0.id!)) }!
            let n0 = st.tracks.count
            try? fm.copyItem(at: st.url(for: any), to: watch.appendingPathComponent("dropped song.mp3"))
            try? Data("nope".utf8).write(to: watch.appendingPathComponent("readme.txt"))
            later(9) {
                check("watch folder imported", st.tracks.count == n0 + 1 && !fm.fileExists(atPath: watch.appendingPathComponent("dropped song.mp3").path), "tracks \(n0)->\(st.tracks.count)")
                check("watch folder quarantined bad file", fm.fileExists(atPath: watch.appendingPathComponent("Not Added/readme.txt").path))
                // Backup + restore
                let zip = base.appendingPathComponent("backup.zip")
                w.housekeeping.backup(to: zip) { err in
                    check("backup written", err == nil && fm.fileExists(atPath: zip.path), "\(err.map { "\($0)" } ?? "")")
                    let count = st.tracks.count
                    let victim = st.tracks.last!
                    st.remove(ids: [victim.id!], moveFilesToTrash: false)
                    later(0.5) {
                        w.housekeeping.restore(from: zip) { err in
                            check("restore", err == nil && st.tracks.count == count, "tracks=\(st.tracks.count) \(err.map { "\($0)" } ?? "")")
                            log("house tour done")
                        }
                    }
                }
            }
        }
    }

    /// Library organisation (M2b): GLIR_IMPORT=<music> GLIR_DEMO_ORG=1 GLIR_DEMO_DIR=<out>
    private func orgTour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        func shot(_ n: String) { snapshotWindow(to: base.appendingPathComponent(n)) }
        func infoShot(_ n: String) {
            if let win = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }) { snapshot(win, to: base.appendingPathComponent(n)) }
        }
        let w = mainWindow!
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let token { NotificationCenter.default.removeObserver(token) }
                // sort fields, BPM, lyrics, ratings
                if let first = self.store.tracks.first(where: { $0.artist == "The Paper Lanterns" }) {
                    var e = TrackEdit()
                    e.sortArtist = "Zz Lanterns, The Paper"; e.grouping = "Harbor Suite"; e.bpm = .some(96)
                    e.lyrics = "Verse one\nThe light goes round\n\nVerse two\nAnd we come home"
                    self.store.applyEdit(e, to: [first])
                }
                let signal = self.store.tracks.filter { $0.album == "Signal Fires" }
                if let k = signal.first.map({ albumKey($0) }) { self.store.setAlbumRating(80, key: k) }
                var r = TrackEdit(); r.rating = 60
                self.store.applyEdit(r, to: self.store.tracks.filter { $0.album == "Harbor Lights" }.prefix(3).map { $0 })
                later(2) {
                    log("sorted artists: " + Array(self.store.tracks.sorted { TrackSorting.compare($0, $1, key: "artist") == .orderedAscending }.map(\.artist).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }).joined(separator: " | "))
                    w.setViewModeForDemo(3)
                    later(1) {
                        shot("30-artists.png"); w.setViewModeForDemo(4)
                        later(1) {
                            shot("31-genres.png"); w.setViewModeForDemo(0)
                            w.toggleColumnBrowser(nil)
                            later(1) {
                                shot("32-column-browser.png")
                                w.columnBrowser.setSelection(.init(genre: "Indie Rock", artist: "The Paper Lanterns"))
                                later(1) {
                                    shot("33-column-browser-filtered.png")
                                    log("column browser filtered rows: \(w.trackList.displayedTracks.count)")
                                    w.toggleColumnBrowser(nil)
                                    w.setViewModeForDemo(1)
                                    later(1) {
                                        shot("34-album-list-ratings.png")
                                        w.setViewModeForDemo(0)
                                        let list = w.trackList
                                        let row = list.displayed.firstIndex { $0.grouping == "Harbor Suite" } ?? 0
                                        list.table.selectRowIndexes([row], byExtendingSelection: false)
                                        w.getInfo(nil)
                                        let tabs = ["Details", "Artwork", "Lyrics", "Options", "Sorting", "File"]
                                        for (i, t) in tabs.enumerated() {
                                            later(1 + Double(i) * 1.2) { w.infoWindow.select(tab: t); later(0.5) { infoShot("40-info-\(i)-\(t.lowercased()).png") } }
                                        }
                                        later(1 + Double(tabs.count) * 1.2 + 0.5) {
                                            let album = list.displayed.indices.filter { list.displayed[$0].album == "Signal Fires" }
                                            list.table.selectRowIndexes(IndexSet(album), byExtendingSelection: false)
                                            w.getInfo(nil)
                                            w.infoWindow.select(tab: "Details")
                                            later(1) { infoShot("47-info-multi.png"); log("demo done") }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Smart playlists, folders, View Options: GLIR_IMPORT=<music> GLIR_DEMO_SMART=1
    private func smartTour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        let w = mainWindow!
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let token { NotificationCenter.default.removeObserver(token) }
                for (i, var t) in self.store.tracks.enumerated() {
                    t.playCount = (i * 7) % 23
                    t.rating = [0, 60, 80, 100, 0, 80, 40][i % 7]
                    t.dateAdded = Date().addingTimeInterval(-Double(i % 40) * 86400)
                    try? self.store.db.update(t)
                }
                self.store.reloadTracks()
                let ids = self.store.tracks.compactMap(\.id)
                let folder = self.store.createFolder(name: "Mixes")!
                let road = self.store.createPlaylist(name: "Road Trip", trackIds: stride(from: 0, to: ids.count, by: 3).map { ids[$0] })!
                self.store.movePlaylist(road.id!, toParent: folder.id)
                var top = SmartPlaylist(rules: SmartGroup(matchAll: true, nodes: [
                    .rule(.number(.rating, .greaterThan, 60)),
                    .group(SmartGroup(matchAll: false, nodes: [.rule(.last(.dateAdded, 4, .weeks)), .rule(.number(.playCount, .greaterThan, 10))])),
                ]), limit: SmartLimit(value: 25, unit: .songs, selectedBy: .mostPlayed))
                top.matchOnlyChecked = true
                let smart = self.store.createSmartPlaylist(name: "Top Rated", smart: top, parentId: folder.id)!
                let recent = self.store.createSmartPlaylist(name: "Recently Added", smart: SmartPlaylist(
                    rules: SmartGroup(nodes: [.rule(.last(.dateAdded, 2, .weeks))])))!
                self.store.createFolder(name: "Empty Folder")
                log("smart 'Top Rated' = \(self.store.trackIds(inPlaylist: smart.id!).count) songs; 'Recently Added' = \(self.store.trackIds(inPlaylist: recent.id!).count); folder Mixes = \(self.store.trackIds(inPlaylist: folder.id!).count) (road \(self.store.trackIds(inPlaylist: road.id!).count))")
                w.sourceList.select(.playlist(folder.id!))
                later(1.5) {
                    log("folder shows \(w.trackList.displayedTracks.count) rows")
                    self.snapshotWindow(to: base.appendingPathComponent("30-sidebar-folder-smart.png"))
                    w.editSmartPlaylist(smart.id!)
                    later(1) {
                        let ed = w.smartEditor!.window
                        self.snapshot(ed, to: base.appendingPathComponent("31-rule-editor.png"))
                        w.window?.endSheet(ed)
                        w.smartEditor = nil
                        w.sourceList.select(.playlist(smart.id!))
                        later(0.5) {
                            w.showViewOptions(nil)
                            later(0.8) {
                                let vo = w.viewOptionsSheet!.window
                                self.snapshot(vo, to: base.appendingPathComponent("32-view-options.png"))
                                w.window?.endSheet(vo)
                                log("demo done")
                            }
                        }
                    }
                }
            }
        }
    }

    /// Album views + audiobooks: GLIR_IMPORT=<music> GLIR_DEMO_ALBUMS=<books dir> [GLIR_DEMO_DEVICE=/Volumes/GLIRTEST]
    private func albumsTour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        func shot(_ n: String) { snapshotWindow(to: base.appendingPathComponent(n)) }
        let w = mainWindow!
        var imports = 0
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                imports += 1
                if imports == 1 {   // music done → books
                    self.store.importURLs([URL(fileURLWithPath: self.env("GLIR_DEMO_ALBUMS")!)], kind: .audiobook)
                    return
                }
                if let token { NotificationCenter.default.removeObserver(token) }
                let books = self.store.tracks.filter(\.isAudiobook)
                log("audiobooks imported: \(books.count): " + books.map { "\($0.relativePath) [\(Int($0.duration))s art=\($0.hasArtwork)]" }.joined(separator: "; "))
                w.sourceList.select(.library)
                w.setViewModeForDemo(1)
                let ids = self.store.tracks.filter { $0.album == "Signal Fires" }.compactMap(\.id)
                if !ids.isEmpty { self.player.play(queue: ids, startAt: 2) }
                later(2.5) { shot("20-album-list.png"); w.setViewModeForDemo(2) }
                later(4.5) { shot("21-grid.png"); w.sourceList.select(.audiobooks); w.setViewModeForDemo(1) }
                later(6.5) { shot("22-audiobooks.png")
                    // resume check: bookmark a book part, reload, play → should seek
                    if let b = self.store.tracks.first(where: { $0.isAudiobook && $0.fileExtension == "m4b" }), let id = b.id {
                        self.store.setBookmark(id, 600)
                        self.player.play(queue: [id], startAt: 0)
                        later(1.5) { log("resume: bookmark 600 → playing at \(Int(self.player.currentTime))s")
                            let p0 = self.player.currentTime
                            self.player.setAudiobookSpeed(2)
                            later(2) { log("speed 2x: advanced \(String(format: "%.2f", self.player.currentTime - p0))s of song time in 2s wall"); self.player.setAudiobookSpeed(1) }
                        }
                    }
                }
                later(9) {
                    w.setViewModeForDemo(0)
                    guard let dev = self.env("GLIR_DEMO_DEVICE") else { log("demo done"); return }
                    let url = URL(fileURLWithPath: dev, isDirectory: true)
                    self.devices.rescan()
                    do { try self.devices.setUp(url, name: "Test Y2", profile: .innioasisY2) } catch { log("setup failed \(error)") }
                    self.devices.updateSettings(url) { $0.scope = .selected; $0.albums = ["Ezra Cole Trio — Late Set"]; $0.audiobookScope = .everything }
                    w.sourceList.select(.device(url))
                    later(1) { shot("23-device-audiobooks.png")
                        var done: NSObjectProtocol?
                        done = NotificationCenter.default.addObserver(forName: .syncFinished, object: nil, queue: .main) { _ in
                            MainActor.assumeIsolated {
                                if let done { NotificationCenter.default.removeObserver(done) }
                                log("sync finished: \(self.devices.lastError ?? "ok")")
                                later(1) { shot("24-device-synced.png"); log("demo done") }
                            }
                        }
                        self.devices.sync(url)
                    }
                }
            }
        }
    }

    /// Simulated disc: identify by Disc ID, snapshot, import, verify.
    private func cdTour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        let url = URL(fileURLWithPath: env("GLIR_DEMO_CD")!, isDirectory: true)
        later(9) {
            self.snapshot(self.mainWindow.window!, to: base.appendingPathComponent("14-cd.png"))
            log("cd status: \(self.cds.session(url)?.status ?? "-")")
            if self.env("GLIR_DEMO_CDJOIN") != nil {
                self.cds.update(url) { $0.joins = [[2, 3]] }
                self.mainWindow.cdView.view.layoutSubtreeIfNeeded()
                self.snapshot(self.mainWindow.window!, to: base.appendingPathComponent("14b-cd-join.png"))
            }
            self.cds.rip(url)
            later(2.5) { self.snapshot(self.mainWindow.window!, to: base.appendingPathComponent("15-cd-importing.png")) }
            var token: NSObjectProtocol?
            token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard self.cds.session(url)?.isRipping == false else { return }
                    if let token { NotificationCenter.default.removeObserver(token) }
                    let got = self.store.tracks.sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
                    let tag = got.first.flatMap { ID3Reader.read(url: self.store.url(for: $0)) }
                    log("ripped \(got.count) tracks; first: \(got.first?.relativePath ?? "-"); tag: \(tag?.title ?? "-") / \(tag?.album ?? "-") / track \(tag?.trackNumber ?? 0)/\(tag?.trackCount ?? 0) / art \(tag?.artwork?.count ?? 0) bytes; bitrate \(got.first?.bitrate ?? 0)")
                    later(1) { self.snapshot(self.mainWindow.window!, to: base.appendingPathComponent("16-cd-done.png")); log("demo done") }
                }
            }
        }
    }

    /// Live MusicBrainz tour against a badly-tagged test set.
    /// GLIR_LIBRARY_ROOT=/tmp/x GLIR_DEMO_BOOKLOOKUP=1 GLIR_LOOKUP_STUB=<fixtures> GLIR_IMPORT=<audiobook dir> GLIR_DEMO_DIR=<out>
    private func bookLookupTour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let token { NotificationCenter.default.removeObserver(token) }
                let w = self.mainWindow!
                let list = w.trackList
                guard let book = self.store.tracks.first(where: { $0.isAudiobook }) ?? self.store.tracks.first else { log("book tour: nothing imported"); return }
                _ = list
                w.bookLookupWindow.start([book])
                later(1) { w.bookLookupWindow.demoLookUp() }
                later(4) {
                    self.snapshot(w.bookLookupWindow.window!, to: base.appendingPathComponent("20-book-lookup.png"))
                    w.bookLookupWindow.demoApply()
                    later(3) {
                        let t = self.store.tracks.first { $0.id == book.id }
                        log("book lookup applied: title=\(t?.title ?? "-") author=\(t?.artist ?? "-") narrator=\(t?.narrator ?? "-") series=\(t?.series ?? "-") #\(t?.seriesPart ?? 0) year=\(t?.year ?? 0) art=\(t?.hasArtwork ?? false) path=\(t?.relativePath ?? "-")")
                        w.sourceList.select(.audiobooks); w.setViewModeForDemo(0)
                        later(0.8) {
                            if let id = book.id { w.activeSelectionForDemo(select: id) }
                            w.getInfo(nil)
                            later(1) {
                                if let win = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible && $0.title != "Glir Settings" }) { self.snapshot(win, to: base.appendingPathComponent("22-info-audiobook.png")); win.close() }
                                w.showSettings(nil)
                                later(1) { self.snapshot(w.settingsWindow.window!, to: base.appendingPathComponent("21-settings-lookup.png")); log("demo done") }
                            }
                        }
                    }
                }
            }
        }
    }

    private func lookupTour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let token { NotificationCenter.default.removeObserver(token) }
                let w = self.mainWindow!
                let list = w.trackList
                let rows = list.displayed.indices.filter { list.displayed[$0].album == "ok computer" }
                list.table.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
                w.lookUpOnline(nil)
                later(12) {
                    self.snapshot(w.lookupWindow.window!, to: base.appendingPathComponent("12-lookup.png"))
                    w.lookupWindow.apply()
                    later(5) {
                        let fixed = self.store.tracks.filter { $0.album == "OK Computer" }.sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
                        let inFile = fixed.first.flatMap { ID3Reader.read(url: self.store.url(for: $0)) }
                        log("lookup applied: \(fixed.count) tracks; first = \(fixed.first?.title ?? "-") / \(fixed.first?.artist ?? "-") / \(fixed.first?.year ?? 0) / genre \(fixed.first?.genre ?? "-"); file tag title = \(inFile?.title ?? "-"), art = \(inFile?.artwork?.count ?? 0) bytes; path = \(fixed.first?.relativePath ?? "-")")
                        let nev = self.store.tracks.filter { $0.album == "Nevermind" }
                        list.table.selectRowIndexes(IndexSet(list.displayed.indices.filter { list.displayed[$0].album == "Nevermind" }), byExtendingSelection: false)
                        w.getAlbumArtwork(nil)
                        later(10) {
                            let withArt = self.store.tracks.filter { $0.album == "Nevermind" && $0.hasArtwork }.count
                            log("artwork: \(withArt) of \(nev.count) Nevermind tracks have art")
                            if let win = NSApp.windows.first(where: { $0.isVisible && $0 !== w.window && $0.className.contains("Panel") }) { win.close() }
                            NSApp.abortModal()
                            later(1) {
                                w.trackList.table.deselectAll(nil)
                                self.snapshot(w.window!, to: base.appendingPathComponent("13-after-lookup.png"))
                                log("demo done")
                            }
                        }
                    }
                }
            }
        }
    }

    /// Get Info tour: single song, then a whole album, then a real batch edit.
    private func infoTour(_ w: MainWindowController, shot: @escaping (String, NSWindow) -> Void) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        let list = w.trackList
        list.table.selectRowIndexes([9], byExtendingSelection: false)
        w.getInfo(nil)
        later(1) {
            if let win = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }) { shot("9-info-single.png", win) }
            let album = list.displayed.indices.filter { list.displayed[$0].album == "Signal Fires" }
            list.table.selectRowIndexes(IndexSet(album), byExtendingSelection: false)
            w.getInfo(nil)
            later(1) {
                if let win = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }) { shot("10-info-multi.png", win); win.close() }
                // a real batch edit: retitle the album + set year, then check the files
                var e = TrackEdit()
                e.album = "Signal Fires (Deluxe)"
                e.year = .some(2003)
                let targets = album.map { list.displayed[$0] }
                self.store.applyEdit(e, to: targets)
                later(3) {
                    let edited = self.store.tracks.filter { $0.album == "Signal Fires (Deluxe)" }
                    let ok = edited.allSatisfy { t in
                        let tag = ID3Reader.read(url: self.store.url(for: t))
                        return tag?.album == "Signal Fires (Deluxe)" && tag?.year == 2003
                    }
                    log("batch edit: \(edited.count) tracks, files updated: \(ok); sample path: \(edited.first?.relativePath ?? "-")")
                    self.snapshot(w.window!, to: URL(fileURLWithPath: ProcessInfo.processInfo.environment["GLIR_DEMO_DIR"]!)
                        .appendingPathComponent("11-after-edit.png"))
                    log("demo done")
                }
            }
        }
    }

    func snapshot(_ win: NSWindow, to url: URL) {
        guard let frameView = win.contentView?.superview else { return }
        win.layoutIfNeeded(); win.displayIfNeeded()
        let b = frameView.bounds
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: b) else { return }
        frameView.cacheDisplay(in: b, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        log("snapshot written: \(url.path)")
    }

    func snapshotWindow(to url: URL) {
        guard let frameView = mainWindow.window?.contentView?.superview else { return }
        let b = frameView.bounds
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: b) else { return }
        frameView.cacheDisplay(in: b, to: rep)
        do {
            try rep.representation(using: .png, properties: [:])?.write(to: url)
            log("snapshot written: \(url.path)")
        } catch { log("snapshot failed: \(error)") }
    }

    // MARK: Menu

    // MARK: Undo / Redo

    /// A text field being edited undoes its own typing; otherwise Undo goes to the library's undo manager.
    private func fieldEditor() -> NSTextView? {
        guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.isFieldEditor || tv.isEditable else { return nil }
        return tv
    }
    private var activeUndo: UndoManager { fieldEditor()?.undoManager ?? store.undoManager }
    @objc func undoAction(_ sender: Any?) { activeUndo.undo() }
    @objc func redoAction(_ sender: Any?) { activeUndo.redo() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard store != nil else { return true }
        switch item.action {
        case #selector(nextChapter(_:)), #selector(previousChapter(_:)), #selector(showChapters(_:)):
            return !player.chapters.isEmpty
        case #selector(syncAllDevices(_:)):
            return devices.setUpDeviceCount > 0
        case #selector(undoAction(_:)):
            let u = activeUndo
            item.title = u.undoMenuItemTitle
            return u.canUndo
        case #selector(redoAction(_:)):
            let u = activeUndo
            item.title = u.redoMenuItemTitle
            return u.canRedo
        case #selector(toggleMiniPlayer(_:)):
            item.title = mini.isShown ? "Switch to Full Window" : "Switch to MiniPlayer"
            return true
        case #selector(toggleMiniArtwork(_:)):
            item.state = Prefs.miniShowsArtwork ? .on : .off
            return true
        case #selector(toggleMiniOnTop(_:)):
            item.state = Prefs.miniOnTop ? .on : .off
            return true
        case #selector(showNowPlaying(_:)):
            item.title = nowPlaying.isShown ? "Hide Now Playing" : "Show Now Playing"
            return true
        case #selector(showVisualizer(_:)):
            item.title = visualizer.isShown ? "Hide Visualizer" : "Show Visualizer"
            return true
        case #selector(selectVisualizer(_:)):
            item.state = (item.representedObject as? String) == visualizer.kind.rawValue ? .on : .off
            return true
        default: return true
        }
    }

    private func convertMenu(_ w: MainWindowController) -> NSMenuItem {
        let top = NSMenuItem(title: "Convert", action: nil, keyEquivalent: "")
        let m = NSMenu(title: "Convert")
        for (i, f) in EncoderSetting.versionChoices.enumerated() {
            let it = NSMenuItem(title: "Create \(f.formatName) Version", action: #selector(MainWindowController.createVersion(_:)), keyEquivalent: "")
            it.target = w
            it.tag = i
            m.addItem(it)
        }
        top.submenu = m
        return top
    }

    private func libraryMenu(_ w: MainWindowController) -> NSMenuItem {
        func it(_ t: String, _ a: Selector) -> NSMenuItem { let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = w; return i }
        let top = NSMenuItem(title: "Library", action: nil, keyEquivalent: "")
        let m = NSMenu(title: "Library")
        [it("Export Playlist…", #selector(MainWindowController.exportPlaylist(_:))),
         it("Import Playlist…", #selector(MainWindowController.importPlaylist(_:))),
         it("Export Library…", #selector(MainWindowController.exportLibrary(_:))),
         .separator(),
         it("Find Missing Files", #selector(MainWindowController.findMissingFiles(_:))),
         .separator(),
         it("Back Up Library…", #selector(MainWindowController.backUpLibrary(_:))),
         it("Restore from Backup…", #selector(MainWindowController.restoreLibrary(_:)))].forEach(m.addItem)
        top.submenu = m
        return top
    }

    private func buildMenu() {
        let main = NSMenu()
        let w = mainWindow!

        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command,
                  target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            top.submenu = m
            main.addItem(top)
            return top
        }
        let arrowRight = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
        let arrowLeft = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
        let arrowUp = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
        let arrowDown = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))

        _ = submenu("Glir", [
            item("About Glir", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Settings…", #selector(MainWindowController.showSettings(_:)), ",", target: w),
            .separator(),
            item("Hide Glir", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Glir", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = submenu("File", [
            item("New Playlist", #selector(MainWindowController.newPlaylist(_:)), "n", target: w),
            item("New Smart Playlist…", #selector(MainWindowController.newSmartPlaylist(_:)), "n", [.command, .option], target: w),
            item("New Playlist Folder", #selector(MainWindowController.newPlaylistFolder(_:)), "n", [.command, .option, .shift], target: w),
            item("New Playlist from Selection", #selector(MainWindowController.newPlaylistFromSelection(_:)), "n", [.command, .shift], target: w),
            .separator(),
            item("Add to Library…", #selector(MainWindowController.addToLibrary(_:)), "o", target: w),
            item("Add Audiobooks…", #selector(MainWindowController.addAudiobooks(_:)), "o", [.command, .shift], target: w),
            .separator(),
            item("Connect to Shared Library…", #selector(MainWindowController.connectToSharedLibrary(_:)), target: w),
            item("Copy to Library", #selector(MainWindowController.copySelectionToLibrary(_:)), target: w),
            .separator(),
            convertMenu(w),
            item("Burn Playlist to Disc…", #selector(MainWindowController.burnPlaylist(_:)), target: w),
            item("Sync All Devices", #selector(AppDelegate.syncAllDevices(_:)), "s", [.command, .option, .shift], target: self),
            .separator(),
            item("Get Info", #selector(MainWindowController.getInfo(_:)), "i", target: w),
            item("Show in Finder", #selector(MainWindowController.showInFinder(_:)), "r", [.command, .shift], target: w),
            .separator(),
            item("Show Duplicates", #selector(MainWindowController.showDuplicates(_:)), target: w).tagged(0),
            { let i = item("Show Exact Duplicates", #selector(MainWindowController.showDuplicates(_:)), "", [.option], target: w).tagged(1); i.isAlternate = true; return i }(),
            libraryMenu(w),
            .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
            .separator(),
            item("Print…", #selector(MainWindowController.printList(_:)), "p", target: w),
        ])
        _ = submenu("Edit", [
            item("Undo", #selector(undoAction(_:)), "z", target: self),
            item("Redo", #selector(redoAction(_:)), "z", [.command, .shift], target: self),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Delete", #selector(NSText.delete(_:)), ""),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Find", #selector(MainWindowController.focusSearch(_:)), "f", target: w),
        ])
        _ = submenu("View", [
            item("as Songs", #selector(MainWindowController.setViewMode(_:)), "3", [.command, .option], target: w).tagged(0),
            item("as Album List", #selector(MainWindowController.setViewMode(_:)), "4", [.command, .option], target: w).tagged(1),
            item("as Grid", #selector(MainWindowController.setViewMode(_:)), "5", [.command, .option], target: w).tagged(2),
            item("as Artists", #selector(MainWindowController.setViewMode(_:)), "6", [.command, .option], target: w).tagged(3),
            item("as Genres", #selector(MainWindowController.setViewMode(_:)), "7", [.command, .option], target: w).tagged(4),
            item("as Composers", #selector(MainWindowController.setViewMode(_:)), "8", [.command, .option], target: w).tagged(5),
            .separator(),
            item("Column Browser", #selector(MainWindowController.toggleColumnBrowser(_:)), "b", target: w),
            item("Show Genius Sidebar", #selector(MainWindowController.toggleGeniusSidebar(_:)), "g", [.command, .control], target: w),
            .separator(),
            item("View Options…", #selector(MainWindowController.showViewOptions(_:)), "j", target: w),
            .separator(),
            item("Show Equalizer", #selector(MainWindowController.showEqualizer(_:)), "e", [.command, .option], target: w),
            .separator(),
            item("Switch to MiniPlayer", #selector(toggleMiniPlayer(_:)), "m", [.command, .option], target: self),
            item("Show Artwork in MiniPlayer", #selector(toggleMiniArtwork(_:)), target: self),
            item("Keep MiniPlayer on Top", #selector(toggleMiniOnTop(_:)), target: self),
            .separator(),
            item("Show Now Playing", #selector(showNowPlaying(_:)), "f", [.command, .option], target: self),
            item("Show Visualizer", #selector(showVisualizer(_:)), "t", target: self),
            {
                let top = NSMenuItem(title: "Visualizer", action: nil, keyEquivalent: "")
                top.submenu = NSMenu(title: "Visualizer")
                for k in VisualizerKind.allCases {
                    let i = item(k.title, #selector(selectVisualizer(_:)), target: self)
                    i.representedObject = k.rawValue
                    top.submenu!.addItem(i)
                }
                return top
            }(),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        let output = NSMenuItem(title: "Output Device", action: nil, keyEquivalent: "")
        output.submenu = NSMenu(title: "Output Device")
        output.submenu!.delegate = outputMenu
        let speed = NSMenuItem(title: "Spoken Word Speed", action: nil, keyEquivalent: "")
        speed.submenu = NSMenu(title: "Spoken Word Speed")
        for r in MainWindowController.speeds {
            speed.submenu!.addItem(item(MainWindowController.speedLabel(r), #selector(MainWindowController.setSpeed(_:)), target: w)
                .tagged(Int((r * 100).rounded())))
        }
        _ = submenu("Controls", [
            item("Play/Pause", #selector(MainWindowController.playPause(_:)), "p", [.command, .control], target: w),   // ⌘P is Print; Space also plays/pauses
            item("Next Song", #selector(MainWindowController.nextTrack(_:)), arrowRight, target: w),
            item("Previous Song", #selector(MainWindowController.previousTrack(_:)), arrowLeft, target: w),
            item("Next Chapter", #selector(AppDelegate.nextChapter(_:)), arrowRight, [.command, .option], target: self),
            item("Previous Chapter", #selector(AppDelegate.previousChapter(_:)), arrowLeft, [.command, .option], target: self),
            item("Chapters…", #selector(AppDelegate.showChapters(_:)), "c", [.command, .option], target: self),
            .separator(),
            item("Play Next", #selector(MainWindowController.playSelectionNext(_:)), "", target: w),
            item("Add to Up Next", #selector(MainWindowController.addSelectionToUpNext(_:)), "", target: w),
            item("Clear Up Next", #selector(MainWindowController.clearUpNext(_:)), "", target: w),
            item("Show Up Next", #selector(MainWindowController.showUpNext(_:)), "u", [.command, .option], target: w),
            .separator(),
            item("Start Genius", #selector(MainWindowController.startGenius(_:)), "g", [.command, .option], target: w),
            item("Genius Uses Online Hints", #selector(MainWindowController.toggleGeniusOnlineHints(_:)), "", target: w),
            .separator(),
            item("Shuffle", #selector(MainWindowController.toggleShuffle(_:)), "s", [.command, .option], target: w),
            item("Repeat (Off / All / One)", #selector(MainWindowController.cycleRepeat(_:)), "r", [.command, .option], target: w),
            speed,
            output,
            .separator(),
            item("Volume Up", #selector(MainWindowController.volumeUp(_:)), arrowUp, target: w),
            item("Volume Down", #selector(MainWindowController.volumeDown(_:)), arrowDown, target: w),
        ])
        _ = submenu("Advanced", [
            item("Look Up Online…", #selector(MainWindowController.lookUpOnline(_:)), "l", target: w),
            item("Look Up Audiobook…", #selector(MainWindowController.lookUpAudiobook(_:)), "", target: w),
            item("Identify by Sound…", #selector(MainWindowController.identifyBySound(_:)), "l", [.command, .shift], target: w),
            item("Get Album Artwork", #selector(MainWindowController.getAlbumArtwork(_:)), "", target: w),
        ])
        let window = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Glir", #selector(showMainWindow(_:)), "1", target: self),
            item("MiniPlayer", #selector(toggleMiniPlayer(_:)), target: self),
        ])
        NSApp.windowsMenu = window.submenu
        NSApp.mainMenu = main
    }
}

func log(_ s: String) {
    FileHandle.standardError.write(Data("[Glir] \(s)\n".utf8))
}

extension NSMenuItem {
    func tagged(_ t: Int) -> NSMenuItem { tag = t; return self }
}
