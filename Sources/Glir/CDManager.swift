import AppKit
import GlirCore

extension Notification.Name {
    static let cdsChanged = Notification.Name("GlirCDsChanged")     // a disc appeared/disappeared
    static let extrasSettingsChanged = Notification.Name("GlirExtrasSettingsChanged")   // notifications / menu-bar item toggled
    static let cdUpdated = Notification.Name("GlirCDUpdated")       // lookup/rip state of a disc changed
}

/// User settings (stored in UserDefaults).
enum Prefs {
    static var encoder: EncoderSetting {
        get { EncoderSetting(rawValue: UserDefaults.standard.string(forKey: "encoder") ?? "") ?? .v0 }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "encoder") }
    }
    /// Read each CD track twice and compare, retrying on mismatch (slower, but catches read errors).
    static var secureRip: Bool {
        get { UserDefaults.standard.object(forKey: "secureRip") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "secureRip") }
    }
    /// Check ripped tracks against the AccurateRip database (needs the network; skipped quietly when offline).
    static var accurateRip: Bool {
        get { UserDefaults.standard.object(forKey: "accurateRip") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "accurateRip") }
    }
    enum CDAction: String, CaseIterable { case show, ask, importAutomatically }
    static var cdAction: CDAction {
        get { CDAction(rawValue: UserDefaults.standard.string(forKey: "cdAction") ?? "") ?? .ask }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "cdAction") }
    }
    static var ejectAfterImport: Bool {
        get { UserDefaults.standard.object(forKey: "ejectAfterImport") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "ejectAfterImport") }
    }
    /// Playback speed for spoken word: audiobooks and podcasts (music always plays at 1×).
    static var audiobookSpeed: Float {
        get { let v = UserDefaults.standard.float(forKey: "audiobookSpeed"); return v > 0 ? v : 1 }
        set { UserDefaults.standard.set(newValue, forKey: "audiobookSpeed") }
    }
    /// Crossfade between songs in seconds (0 = off).
    static var crossfadeSeconds: Int {
        get { min(12, max(0, UserDefaults.standard.integer(forKey: "crossfadeSeconds"))) }
        set { UserDefaults.standard.set(min(12, max(0, newValue)), forKey: "crossfadeSeconds") }
    }
    /// Import whatever is dropped in the "Automatically Add to Glir" folder (default on).
    static var autoAddEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "autoAddEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoAddEnabled") }
    }
    /// Keep "Glir Library.xml" up to date for other apps (default on).
    static var writeLibraryXML: Bool {
        get { UserDefaults.standard.object(forKey: "writeLibraryXML") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "writeLibraryXML") }
    }
    /// MiniPlayer: show the cover beside the text / float above other windows.
    static var miniShowsArtwork: Bool {
        get { UserDefaults.standard.bool(forKey: "miniShowsArtwork") }
        set { UserDefaults.standard.set(newValue, forKey: "miniShowsArtwork") }
    }
    static var miniOnTop: Bool {
        get { UserDefaults.standard.bool(forKey: "miniOnTop") }
        set { UserDefaults.standard.set(newValue, forKey: "miniOnTop") }
    }
    /// A banner (with the cover) when the song changes. Off by default.
    static var songNotifications: Bool {
        get { UserDefaults.standard.bool(forKey: "songNotifications") }
        set { UserDefaults.standard.set(newValue, forKey: "songNotifications") }
    }
    /// A menu-bar item with the current song and transport controls. Off by default.
    static var menuBarItem: Bool {
        get { UserDefaults.standard.bool(forKey: "menuBarItem") }
        set { UserDefaults.standard.set(newValue, forKey: "menuBarItem") }
    }
    /// 0 = spectrum, 1 = waveform, 2 = both
    static var visualizerStyle: Int {
        get { min(2, max(0, UserDefaults.standard.integer(forKey: "visualizerStyle"))) }
        set { UserDefaults.standard.set(newValue, forKey: "visualizerStyle") }
    }
    /// View ▸ Visualizer choice.
    static var visualizerKind: VisualizerKind {
        get { VisualizerKind.from(UserDefaults.standard.string(forKey: "visualizerKind")) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "visualizerKind") }
    }
    static var acoustIDKey: String {
        get { Secrets.store.get(SecretKeys.acoustID) ?? "" }
        set { Secrets.store.set(newValue.trimmingCharacters(in: .whitespaces), for: SecretKeys.acoustID) }
    }
}

/// State for one inserted disc.
final class CDSession {
    let cd: AudioCD
    var releases: [MBRelease] = []
    var selectedRelease: Int?
    var album = RipAlbum()
    var tracks: [RipTrack]
    var status = "Looking up the disc on MusicBrainz…"
    var isLookingUp = false
    var isRipping = false
    var cancelRip = false
    var importedNumbers = Set<Int>()
    var currentNumber: Int?
    var askedToImport = false
    /// Consecutive tracks that are ripped as one file (each entry ≥ 2 numbers).
    var joins: [[Int]] = []
    var ripStatus: [Int: TrackRipStatus] = [:]
    var lastLog: URL?
    var accurateRipNote = ""

    func joinGroup(containing n: Int) -> [Int]? { joins.first { $0.contains(n) } }

    init(cd: AudioCD) {
        self.cd = cd
        tracks = cd.trackNumbers.map { RipTrack(number: $0, title: "Track \($0)", artist: "") }
        album.album = "Unknown Album"
    }

    func duration(of n: Int) -> Double {
        let i = n - cd.toc.firstTrack
        return cd.toc.durations.indices.contains(i) ? cd.toc.durations[i] : 0
    }
}

/// Finds audio CDs, identifies them on MusicBrainz, and rips them into the library.
@MainActor
final class CDManager: NSObject {
    let store: LibraryStore
    private(set) var sessions: [URL: CDSession] = [:]
    var orderedVolumes: [URL] { sessions.keys.sorted { $0.path < $1.path } }
    /// Called when a new disc arrives (the window selects it).
    var onNewDisc: ((URL) -> Void)?
    private let mb = MusicBrainzClient.shared

    init(store: LibraryStore) {
        self.store = store
        super.init()
        let wnc = NSWorkspace.shared.notificationCenter
        wnc.addObserver(self, selector: #selector(volumesChanged), name: NSWorkspace.didMountNotification, object: nil)
        wnc.addObserver(self, selector: #selector(volumesChanged), name: NSWorkspace.didUnmountNotification, object: nil)
        DispatchQueue.main.async { self.rescan(announce: false) }
    }

    func session(_ url: URL) -> CDSession? { sessions[url] }

    @objc private func volumesChanged() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            MainActor.assumeIsolated { self?.rescan(announce: true) }
        }
    }

    func rescan(announce: Bool) {
        var found: [URL] = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent(".TOC.plist").path) }
        // test hook: a folder that looks like a mounted disc
        if let demo = ProcessInfo.processInfo.environment["GLIR_DEMO_CD"] { found.append(URL(fileURLWithPath: demo, isDirectory: true)) }
        var newOnes: [URL] = []
        for url in found where sessions[url] == nil {
            guard let cd = AudioCD.open(url) else { continue }
            sessions[url] = CDSession(cd: cd)
            newOnes.append(url)
        }
        for url in sessions.keys where !found.contains(url) && !(sessions[url]?.isRipping ?? false) { sessions[url] = nil }
        NotificationCenter.default.post(name: .cdsChanged, object: self)
        for url in newOnes {
            lookUp(url)
            if announce || ProcessInfo.processInfo.environment["GLIR_DEMO_CD"] != nil { onNewDisc?(url) }
        }
    }

    private func changed(_ url: URL) {
        NotificationCenter.default.post(name: .cdUpdated, object: self, userInfo: ["volume": url])
    }

    // MARK: Identify

    func lookUp(_ url: URL) {
        guard let s = sessions[url], !s.isLookingUp else { return }
        s.isLookingUp = true
        s.status = "Looking up the disc on MusicBrainz…"
        changed(url)
        Task {
            do {
                let rs = try await mb.releases(forDisc: s.cd.toc)
                s.releases = rs.sorted { a, b in
                    // prefer releases whose track list we already have, then official ones
                    ((a.status == "Official") ? 0 : 1, a.date ?? "9999") < ((b.status == "Official") ? 0 : 1, b.date ?? "9999")
                }
                s.isLookingUp = false
                if s.releases.isEmpty {
                    s.status = "This disc isn't in MusicBrainz. Type the album details below, or use Search."
                    changed(url)
                } else {
                    await select(url, index: 0)
                }
            } catch {
                s.isLookingUp = false
                s.status = "Couldn't reach MusicBrainz (\(error.localizedDescription)). You can type the details yourself."
                changed(url)
            }
            maybeAutoImport(url)
        }
    }

    /// Searches by album/artist name for releases with this disc's track count.
    func search(_ url: URL, artist: String, album: String) {
        guard let s = sessions[url] else { return }
        s.isLookingUp = true
        s.status = "Searching MusicBrainz…"
        changed(url)
        Task {
            let count = s.tracks.count
            let found = (try? await mb.searchReleases(artist: artist, album: album, limit: 25)) ?? []
            let fits = found.filter { r in (r.media ?? []).contains { $0.trackCount == count } }
            s.releases = fits
            s.isLookingUp = false
            if fits.isEmpty {
                s.status = "No releases named “\(album)” with \(count) tracks were found."
                changed(url)
            } else {
                await select(url, index: 0)
            }
        }
    }

    func select(_ url: URL, index: Int) async {
        guard let s = sessions[url], s.releases.indices.contains(index) else { return }
        s.selectedRelease = index
        s.status = "Loading track names…"
        changed(url)
        do {
            let full = try await mb.release(id: s.releases[index].id)
            let (album, named) = RipAlbum.from(release: full, discID: s.cd.toc.musicBrainzDiscID, trackCount: s.tracks.count)
            var a = album
            let byNumber = Dictionary(uniqueKeysWithValues: named.map { ($0.number, $0) })
            s.tracks = s.tracks.map { t in
                var n = byNumber[t.number] ?? t
                n.include = t.include
                return n
            }
            s.status = "Found “\(a.album)” by \(a.albumArtist)" + (s.releases.count > 1 ? " (\(s.releases.count) editions)" : "")
            changed(url)
            if let art = await mb.coverArt(releaseId: full.id, releaseGroupId: full.releaseGroup?.id) {
                a.artwork = ArtworkResizer.deviceJPEG(art, maxPixels: 1200) ?? art
            }
            s.album = a
            changed(url)
        } catch {
            s.status = "Couldn't load that release: \(error.localizedDescription)"
            changed(url)
        }
    }

    private func maybeAutoImport(_ url: URL) {
        guard let s = sessions[url], !s.askedToImport, !s.isRipping else { return }
        s.askedToImport = true
        switch Prefs.cdAction {
        case .show: break
        case .importAutomatically: rip(url)
        case .ask:
            if ProcessInfo.processInfo.environment["GLIR_DEMO_CD"] != nil { return }
            let a = NSAlert()
            a.messageText = "Import “\(s.album.album)” into Glir?"
            a.informativeText = "\(s.tracks.count) songs" + (s.album.albumArtist.isEmpty ? "" : " by \(s.album.albumArtist)")
                + ". Songs are converted to (\(Prefs.encoder.shortName)) and added to your library."
            a.addButton(withTitle: "Import")
            a.addButton(withTitle: "Not Now")
            if a.runModal() == .alertFirstButtonReturn { rip(url) }
        }
    }

    // MARK: Rip

    func rip(_ url: URL) {
        guard let s = sessions[url], !s.isRipping else { return }
        let todo = s.tracks.filter { $0.include }
        guard !todo.isEmpty else { NSSound.beep(); return }
        let existing = store.tracks.filter {
            !s.album.album.isEmpty && $0.album == s.album.album && $0.effectiveAlbumArtist == (s.album.compilation ? "Various Artists" : s.album.albumArtist)
        }
        if !existing.isEmpty && ProcessInfo.processInfo.environment["GLIR_DEMO_CD"] == nil {
            let a = NSAlert()
            a.messageText = "“\(s.album.album)” is already in your library"
            a.informativeText = "\(existing.count) song(s) from this album are already in Glir. Import the CD again anyway?"
            a.addButton(withTitle: "Import Anyway")
            a.addButton(withTitle: "Cancel")
            if a.runModal() != .alertFirstButtonReturn { return }
        }
        s.isRipping = true
        s.cancelRip = false
        s.importedNumbers = []
        s.ripStatus = [:]
        s.lastLog = nil
        s.accurateRipNote = ""
        let album = s.album, total = s.tracks.count, files = s.cd.files, toc = s.cd.toc
        let units = RipPlanner.units(tracks: s.tracks, joins: s.joins)
        let titles = Dictionary(uniqueKeysWithValues: s.tracks.map { ($0.number, $0) })
        let secure = Prefs.secureRip, checkAR = Prefs.accurateRip
        let importer = store.importer
        importer.encoder = Prefs.encoder
        changed(url)
        Task {
            var failures: [String] = []
            // AccurateRip entry for the disc (nil = unreachable or switched off)
            var pressings: [AccurateRipPressing]?
            if checkAR {
                s.status = "Checking AccurateRip…"
                changed(url)
                do {
                    pressings = try await AccurateRip.fetch(toc)
                    s.accurateRipNote = pressings!.isEmpty ? "this disc is not in the database" : "\(pressings!.count) pressing(s) in the database"
                } catch {
                    s.accurateRipNote = "not reachable (\(error.localizedDescription)); tracks were not verified"
                }
            } else { s.accurateRipNote = "turned off in Settings" }
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("glir-rip-" + UUID().uuidString)
            try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            for (i, u) in units.enumerated() {
                if s.cancelRip { break }
                let first = titles[u.first]!
                s.currentNumber = u.first
                s.status = "Importing \(i + 1) of \(units.count): \(first.title)"
                changed(url)
                NotificationCenter.default.post(name: .importProgress, object: nil, userInfo:
                    ["index": i + 1, "total": units.count, "name": first.title, "verb": "Importing"])
                var pcms: [Data] = []
                var unitOK = true
                for n in u.numbers {
                    var st = TrackRipStatus(number: n, title: titles[n]?.title ?? "Track \(n)")
                    guard let file = files[n] else {
                        failures.append("Track \(n): file missing"); st.read = .failed("file missing"); s.ripStatus[n] = st; unitOK = false; continue
                    }
                    let (data, outcome) = await Task.detached { () -> (Data?, ReadOutcome) in
                        func pcm() throws -> Data { try CDAudio.pcm(ofAIFF: try SecureReader.uncachedRead(file)) }
                        if secure { return SecureReader.readSecurely(maxAttempts: 5, pcm) }
                        do { return (try pcm(), .consistent(attempts: 1)) } catch { return (nil, .failed(error.localizedDescription)) }
                    }.value
                    st.read = outcome
                    if let d = data {
                        let c = AccurateRip.checksums(pcm: d, isFirst: n == toc.firstTrack, isLast: n == toc.lastTrack)
                        st.crc1 = c.v1; st.crc2 = c.v2
                        if let p = pressings { st.accurate = AccurateRip.verdict(trackIndex: n - toc.firstTrack, checksums: c, pressings: p) }
                        else if checkAR { st.accurate = .unavailable(s.accurateRipNote) }
                        pcms.append(d)
                    } else {
                        failures.append("\(st.title): \(outcome)"); unitOK = false
                    }
                    s.ripStatus[n] = st
                    changed(url)
                }
                guard unitOK, !pcms.isEmpty else { continue }
                let wav = tmpDir.appendingPathComponent("unit-\(u.first).aiff")
                let tag = album.tag(for: first, trackCount: total)
                do {
                    try CDAudio.aiff(wrappingPCM: RipPlanner.concatenate(pcms)).write(to: wav)
                    _ = try await Task.detached { try await importer.importOne(wav, overrideTag: tag) }.value
                    for n in u.numbers { s.importedNumbers.insert(n) }
                } catch {
                    failures.append("\(first.title): \(error.localizedDescription)")
                }
                try? FileManager.default.removeItem(at: wav)
                store.reloadTracks()
            }
            s.isRipping = false
            s.currentNumber = nil
            let cancelled = s.cancelRip
            // the log, beside the library
            let statuses = s.tracks.compactMap { s.ripStatus[$0.number] }
            if !statuses.isEmpty {
                let text = RipLog.render(album: album.album, artist: album.albumArtist, discID: toc.musicBrainzDiscID, secure: secure,
                                         accurateRipNote: s.accurateRipNote, tracks: statuses)
                s.lastLog = try? RipLog.write(text, album: album.album, to: LibraryPaths.ripLogs)
            }
            let verified = statuses.filter { if case .verified = $0.accurate ?? .mismatch { return true } else { return false } }.count
            let flagged = statuses.filter { !($0.read?.isGood ?? false) || $0.accurate == .mismatch }.count
            var msg = cancelled ? "Import stopped after \(s.importedNumbers.count) song(s)."
                : "Imported \(s.importedNumbers.count) of \(todo.count) songs."
            if !cancelled && checkAR && pressings != nil { msg += " \(verified) verified by AccurateRip." }
            if flagged > 0 { msg += " \(flagged) need a look (see the log)." }
            s.status = msg
            NotificationCenter.default.post(name: .importFinished, object: nil)
            changed(url)
            if !failures.isEmpty {
                let a = NSAlert()
                a.messageText = "Some tracks couldn't be imported"
                a.informativeText = failures.prefix(8).joined(separator: "\n")
                a.runModal()
            } else if !cancelled {
                NSSound(named: "Glass")?.play()
                if Prefs.ejectAfterImport && flagged == 0 { eject(url) }
            }
        }
    }

    func cancelRip(_ url: URL) { sessions[url]?.cancelRip = true }

    func eject(_ url: URL) {
        guard let s = sessions[url], !s.isRipping else { NSSound.beep(); return }
        if ProcessInfo.processInfo.environment["GLIR_DEMO_CD"] == url.path { return }   // test folder: nothing to eject
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    // MARK: Editing

    func update(_ url: URL, _ change: (CDSession) -> Void) {
        guard let s = sessions[url] else { return }
        change(s)
        changed(url)
    }
}

/// The app's secret store: the Keychain, or memory in throwaway test instances. Existing UserDefaults values
/// are migrated on first use.
enum Secrets {
    static let store: SecretStore = {
        if LibraryPaths.isTestMode { return InMemorySecretStore() }
        let k = KeychainSecretStore()
        SecretMigration.migrate(defaults: .standard, into: k)
        return k
    }()
}
