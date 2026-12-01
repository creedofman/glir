import AppKit
import GlirCore

/// Keeps "Glir Library.xml" (iTunes-compatible) up to date, a few seconds after the library changes.
@MainActor
final class LibraryXMLUpdater {
    let store: LibraryStore
    private var timer: Timer?
    private let delay: TimeInterval

    init(store: LibraryStore) {
        self.store = store
        delay = Double(ProcessInfo.processInfo.environment["GLIR_XML_DELAY"] ?? "") ?? 5
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(changed), name: .libraryChanged, object: nil)
        nc.addObserver(self, selector: #selector(changed), name: .playlistsChanged, object: nil)
        nc.addObserver(self, selector: #selector(settingChanged), name: .housekeepingSettingsChanged, object: nil)
    }

    func start() { changed() }

    @objc private func settingChanged() { changed() }

    @objc private func changed() {
        guard Prefs.writeLibraryXML else { timer?.invalidate(); timer = nil; return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeInBackground() }
        }
    }

    private func entries() -> [ITunesXML.PlaylistEntry] {
        store.playlists.compactMap { p in p.id.map { ITunesXML.PlaylistEntry(playlist: p, trackIds: p.isFolder ? [] : store.trackIds(inPlaylist: $0)) } }
    }

    private func writeInBackground() {
        let tracks = store.tracks, playlists = entries(), media = LibraryPaths.media, url = LibraryPaths.libraryXML
        Task.detached(priority: .utility) {
            do { try ITunesXML.write(tracks: tracks, playlists: playlists, mediaRoot: media, to: url); log("library XML written (\(tracks.count) songs)") }
            catch { log("library XML failed: \(error)") }
        }
    }

    func writeNow(to url: URL) throws {
        try ITunesXML.write(tracks: store.tracks, playlists: entries(), mediaRoot: LibraryPaths.media, to: url)
    }
}

/// Watches "Automatically Add to Glir": imports whatever lands there, then clears it.
@MainActor
final class AutoAddWatcher {
    let store: LibraryStore
    private var source: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var scanWork: DispatchWorkItem?
    private var busy = false

    init(store: LibraryStore) {
        self.store = store
        NotificationCenter.default.addObserver(self, selector: #selector(apply), name: .housekeepingSettingsChanged, object: nil)
    }

    @objc func apply() { if Prefs.autoAddEnabled { start() } else { stop() } }

    private func start() {
        stop()
        let folder = LibraryPaths.autoAddFolder
        AutoAddFolder.ensureExists(folder)
        let fd = open(folder.path, O_EVTONLY)
        if fd >= 0 {
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete, .link], queue: .main)
            s.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let src = self.source else { return }
                    if !src.data.intersection([.rename, .delete]).isEmpty { self.start() } else { self.scan(after: 2.5) }
                }
            }
            s.setCancelHandler { close(fd) }
            s.resume()
            source = s
        }
        // Folder events don't cover files dropped into subfolders, so also look every so often.
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan(after: 0.1) }
        }
        scan(after: 1.5)
        log("watching \(folder.path)")
    }

    private func stop() {
        source?.cancel(); source = nil
        timer?.invalidate(); timer = nil
        scanWork?.cancel(); scanWork = nil
    }

    private func scan(after delay: TimeInterval) {
        scanWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.scanNow() } }
        scanWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    private func scanNow() {
        guard Prefs.autoAddEnabled, !busy else { return }
        let folder = LibraryPaths.autoAddFolder
        let (ready, waiting) = AutoAddFolder.scan(folder)
        if waiting { scan(after: 3) }   // something is still being copied in
        guard !ready.isEmpty else { return }
        busy = true
        store.autoAdd(files: ready, folder: folder) { [weak self] in
            self?.busy = false
            self?.scan(after: 1)
        }
    }
}
